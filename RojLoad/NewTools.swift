import SwiftUI

// MARK: - Device bridge (installed apps, uninstall)

struct DeviceApp: Identifiable, Decodable {
    let bundleID: String
    let name: String
    let version: String
    let jit: Bool
    var id: String { bundleID }

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case name, version, jit
    }
}

enum DeviceBridge {
    static let host = "10.7.0.1"

    private static func pairingPath() async throws -> String {
        let path = await AppleService.shared.pairingURL.path

        guard FileManager.default.fileExists(atPath: path) else {
            throw AppleError.msg("No pairing file. Import it in Tools > Pairing first.")
        }

        try PairingInfo.requireLockdown(path)

        guard VPNMonitor.check() else {
            throw AppleError.msg("LocalDevVPN is not running. Turn it on and try again.")
        }

        return path
    }

    static func listApps() async throws -> [DeviceApp] {
        let pairing = try await pairingPath()

        let result: (code: Int32, out: String, err: String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var out = [CChar](repeating: 0, count: 512 * 1024)
                var err = [CChar](repeating: 0, count: 1024)

                let code = rj_list_apps(
                    pairing,
                    DeviceBridge.host,
                    &out,
                    out.count,
                    &err,
                    err.count
                )

                continuation.resume(returning: (code, String(cString: out), String(cString: err)))
            }
        }

        guard result.code == 0 else {
            throw AppleError.msg(result.err.isEmpty ? "Could not read the apps (code \(result.code))." : result.err)
        }

        do {
            return try JSONDecoder().decode([DeviceApp].self, from: Data(result.out.utf8))
        } catch {
            throw AppleError.msg("The device answer could not be read: \(error.localizedDescription)")
        }
    }

    static func uninstall(_ bundleID: String) async throws {
        let pairing = try await pairingPath()

        let result: (code: Int32, err: String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var err = [CChar](repeating: 0, count: 1024)

                let code = rj_uninstall(
                    pairing,
                    DeviceBridge.host,
                    bundleID,
                    &err,
                    err.count
                )

                continuation.resume(returning: (code, String(cString: err)))
            }
        }

        guard result.code == 0 else {
            throw AppleError.msg(result.err.isEmpty ? "Uninstall failed (code \(result.code))." : result.err)
        }
    }
}

// MARK: - JIT through StikDebug

enum JIT {
    /// Opens StikDebug normally.
    static func openStikDebug(completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: "stikdebug://") else {
            completion(false)
            return
        }

        UIApplication.shared.open(url) { ok in completion(ok) }
    }

    /// Opens StikDebug for one app. If its address scheme is not understood,
    /// StikDebug is opened normally and the app is picked from its list.
    static func enable(bundleID: String, completion: @escaping (Bool) -> Void) {
        guard let direct = URL(string: "stikdebug://enable-jit?bundle-id=\(bundleID)") else {
            completion(false)
            return
        }

        UIApplication.shared.open(direct) { ok in
            if ok {
                completion(true)
            } else {
                openStikDebug(completion: completion)
            }
        }
    }
}

// MARK: - Sideloaded apps and JIT list

struct InstalledAppsView: View {
    var jitMode = false

    @State var apps: [DeviceApp] = []
    @State var loading = false
    @State var message = ""
    @State var onlyJIT = false
    @State var toRemove: DeviceApp?

    var shown: [DeviceApp] {
        onlyJIT ? apps.filter { $0.jit } : apps
    }

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: jitMode ? "JIT" : "Sideloaded apps")

                    Text(jitMode
                         ? "Tap the bolt next to an app to enable JIT for it with StikDebug. Needs LocalDevVPN running."
                         : "Apps on this device, read through LocalDevVPN and your pairing file. Tap the bolt to enable JIT with StikDebug.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if jitMode {
                        PrimaryButton(title: "Open StikDebug") {
                            JIT.openStikDebug { ok in
                                DispatchQueue.main.async {
                                    message = ok ? "" : "Error: StikDebug is not installed, or cannot be opened from here."
                                }
                            }
                        }
                    }

                    PrimaryButton(title: "Refresh", busy: loading) {
                        Task { await load() }
                    }.disabled(loading)

                    Toggle("Only apps that support JIT", isOn: $onlyJIT)
                        .padding(14).inset(18)

                    if !message.isEmpty {
                        Text(message).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(message.hasPrefix("Error") ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }

                    ForEach(shown) { app in row(app) }
                }.padding(20)
            }
        }
        .task {
            onlyJIT = jitMode
            await load()
        }
        .alert("Uninstall?", isPresented: Binding(
            get: { toRemove != nil },
            set: { if !$0 { toRemove = nil } }
        )) {
            Button("Uninstall", role: .destructive) {
                if let app = toRemove { Task { await remove(app) } }
                toRemove = nil
            }
            Button("Cancel", role: .cancel) { toRemove = nil }
        } message: {
            Text("\(toRemove?.name ?? "This app") and its data will be removed from this device.")
        }
    }

    func row(_ app: DeviceApp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "app.fill").font(.title2).frame(width: 46, height: 46)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(app.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(app.version.isEmpty ? (app.jit ? "JIT supported" : "") : (app.jit ? "\(app.version)  ·  JIT supported" : app.version))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                JIT.enable(bundleID: app.bundleID) { ok in
                    DispatchQueue.main.async {
                        message = ok ? "" : "Error: StikDebug is not installed, or cannot be opened from here."
                    }
                }
            } label: {
                Image(systemName: "bolt.fill").font(.title3)
                    .foregroundStyle(app.jit ? Theme.shared.c1 : Color.secondary)
            }
            if !jitMode {
                Button { toRemove = app } label: {
                    Image(systemName: "trash").font(.title3).foregroundStyle(.red)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(14).glass(24)
    }

    @MainActor
    func load() async {
        guard !loading else { return }
        loading = true
        message = "Reading apps from the device…"
        defer { loading = false }

        do {
            apps = try await DeviceBridge.listApps()
            message = apps.isEmpty ? "No sideloaded apps found." : "\(apps.count) app(s)."
        } catch {
            message = "Error: \(error.localizedDescription)"
        }
    }

    @MainActor
    func remove(_ app: DeviceApp) async {
        message = "Removing \(app.name)…"

        do {
            try await DeviceBridge.uninstall(app.bundleID)
            apps.removeAll { $0.bundleID == app.bundleID }
            message = "\(app.name) was removed."
        } catch {
            message = "Error: \(error.localizedDescription)"
        }
    }
}

// MARK: - Sources (AltStore style JSON)

struct AltSource: Decodable {
    let name: String?
    let apps: [AltApp]
}

struct AltVersion: Decodable {
    let version: String?
    let downloadURL: String?
}

struct AltApp: Decodable, Identifiable {
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let version: String?
    let downloadURL: String?
    let versions: [AltVersion]?

    var id: String { bundleIdentifier }
    var link: String? { downloadURL ?? versions?.first?.downloadURL }
    var shownVersion: String { version ?? versions?.first?.version ?? "" }
}

struct SourcesView: View {
    @State var sources: [String] = UserDefaults.standard.stringArray(forKey: "sourceURLs") ?? []
    @State var draft = ""
    @State var current: String?
    @State var apps: [AltApp] = []
    @State var sourceName = ""
    @State var loading = false
    @State var workingID: String?
    @State var message = ""

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Sources")

                    Text("A source is a web address (AltStore JSON format) that lists apps. Add one, pick an app, and RojLoad downloads and signs it. Then install it from My apps.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GlassCard {
                        Text("Add a source").font(.footnote).foregroundStyle(.secondary)
                        TextField("https://…", text: $draft)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL).padding(14).inset(16)
                        PrimaryButton(title: "Add") { add() }.disabled(draft.isEmpty)
                    }

                    ForEach(sources, id: \.self) { url in
                        HStack(spacing: 12) {
                            Button { Task { await open(url) } } label: {
                                HStack {
                                    Image(systemName: "shippingbox.fill").foregroundStyle(Theme.shared.c1)
                                    Text(url).font(.footnote).lineLimit(1)
                                    Spacer()
                                    if current == url { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                }
                            }.buttonStyle(.plain)
                            Button { remove(url) } label: {
                                Image(systemName: "trash").foregroundStyle(.red)
                            }.buttonStyle(.plain)
                        }
                        .padding(14).glass(20)
                    }

                    if loading { ProgressView() }

                    if !message.isEmpty {
                        Text(message).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(message.hasPrefix("Error") ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if !apps.isEmpty {
                        Text(sourceName.isEmpty ? "Apps" : sourceName)
                            .font(.headline).frame(maxWidth: .infinity, alignment: .leading)

                        ForEach(apps) { app in row(app) }
                    }
                }.padding(20)
            }
        }
    }

    func row(_ app: AltApp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "app.fill").font(.title2).frame(width: 46, height: 46)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(app.developerName ?? app.bundleIdentifier).font(.caption)
                    .foregroundStyle(.secondary).lineLimit(1)
                if !app.shownVersion.isEmpty {
                    Text("Version \(app.shownVersion)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if workingID == app.id {
                ProgressView()
            } else {
                Button { Task { await getAndSign(app) } } label: {
                    Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Theme.shared.c1)
                }
                .buttonStyle(.plain)
                .disabled(workingID != nil || app.link == nil)
            }
        }
        .padding(14).glass(24)
    }

    func save() {
        UserDefaults.standard.set(sources, forKey: "sourceURLs")
    }

    func add() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: value), url.scheme?.lowercased() == "https" else {
            message = "Error: the address must start with https://"
            return
        }

        if !sources.contains(value) {
            sources.append(value)
            save()
        }

        draft = ""
        Task { await open(value) }
    }

    func remove(_ url: String) {
        sources.removeAll { $0 == url }
        save()

        if current == url {
            current = nil
            apps = []
            sourceName = ""
        }
    }

    @MainActor
    func open(_ address: String) async {
        guard let url = URL(string: address) else { return }

        loading = true
        message = ""
        defer { loading = false }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let source = try JSONDecoder().decode(AltSource.self, from: data)

            current = address
            sourceName = source.name ?? ""
            apps = source.apps
            message = source.apps.isEmpty ? "This source has no apps." : ""
        } catch {
            apps = []
            message = "Error: this address is not a readable source. \(error.localizedDescription)"
        }
    }

    @MainActor
    func getAndSign(_ app: AltApp) async {
        guard let link = app.link, let url = URL(string: link) else {
            message = "Error: this app has no download link."
            return
        }

        workingID = app.id
        defer { workingID = nil }

        do {
            message = "Downloading \(app.name)…"
            let (tmp, _) = try await URLSession.shared.download(from: url)

            let safeName = app.name.filter { $0.isLetter || $0.isNumber }
            let ipa = FileManager.default.temporaryDirectory
                .appendingPathComponent((safeName.isEmpty ? "app" : safeName) + ".ipa")

            try? FileManager.default.removeItem(at: ipa)
            try FileManager.default.moveItem(at: tmp, to: ipa)

            message = "Signing \(app.name)…"
            _ = try await signIPAWithAppleID(ipa)

            message = "\(app.name) is signed. Open My apps and tap the install button."
        } catch {
            message = "Error: \(error.localizedDescription)"
        }
    }
}

// MARK: - Pairing file check (shows what kind of file was imported, never its secrets)

enum PairingCheck {
    static func describe(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else {
            return "No pairing file is saved yet. Import one first."
        }

        var lines = ["Size: \(data.count) bytes"]

        let normalKeys = [
            "DeviceCertificate", "HostCertificate", "HostID",
            "HostPrivateKey", "RootCertificate", "RootPrivateKey", "SystemBUID"
        ]

        var format = PropertyListSerialization.PropertyListFormat.xml

        if let object = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: &format
        ) {
            lines.append("Format: property list (\(format == .binary ? "binary" : "xml"))")

            if let dict = object as? [String: Any] {
                lines.append("Keys: " + dict.keys.sorted().joined(separator: ", "))

                let missing = normalKeys.filter { dict[$0] == nil }
                lines.append(missing.isEmpty
                    ? "This has every key a normal pairing file needs."
                    : "Missing keys of a normal pairing file: " + missing.joined(separator: ", "))
            } else {
                lines.append("The top level is not a dictionary.")
            }
        } else if let object = try? JSONSerialization.jsonObject(with: data) {
            lines.append("Format: JSON")

            if let dict = object as? [String: Any] {
                lines.append("Keys: " + dict.keys.sorted().joined(separator: ", "))
            }

            lines.append("A normal pairing file is a property list, not JSON.")
        } else {
            lines.append("Format: not a property list and not JSON")

            let bytes = data.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ")
            lines.append("First bytes: \(bytes)")
        }

        return lines.joined(separator: "\n")
    }
}

// MARK: - Tools screen (grid like SideInstaller, RojLoad design)

struct ToolTile: View {
    let icon: String
    let title: String
    let caption: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 66, height: 66)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 21, style: .continuous))

            Text(title).font(.headline).multilineTextAlignment(.center)

            Text(caption).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 176)
        .padding(14)
        .glass(28)
    }
}

enum ToolSheet: String, Identifiable {
    case pairing, jit, certs, apps, sources
    var id: String { rawValue }
}

struct ToolsView: View {
    @ObservedObject var apple = AppleService.shared
    @ObservedObject var vpn = VPNMonitor.shared
    @State var sheet: ToolSheet?
    @State var note = ""

    let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        VStack(spacing: 16) {
            Text("Tools").font(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading)

            LazyVGrid(columns: columns, spacing: 14) {
                Button { sheet = .pairing } label: {
                    ToolTile(icon: "lock.iphone", title: "Pairing",
                             caption: apple.udid.isEmpty ? "Add your UDID and pairing file" : "UDID saved")
                }.buttonStyle(.plain)

                Button { sheet = .jit } label: {
                    ToolTile(icon: "bolt.fill", title: "JIT",
                             caption: vpn.on ? "Enable JIT for your apps" : "Needs LocalDevVPN")
                }.buttonStyle(.plain)

                Button { sheet = .certs } label: {
                    ToolTile(icon: "checkmark.seal.fill", title: "Certificates",
                             caption: apple.isLoggedIn ? "Create, import, export, revoke" : "Sign in first")
                }.buttonStyle(.plain)

                Button { note = "Entitlements editing is coming soon." } label: {
                    ToolTile(icon: "checklist", title: "Entitlements", caption: "Coming soon")
                }.buttonStyle(.plain)

                Button { sheet = .apps } label: {
                    ToolTile(icon: "calendar.badge.clock", title: "Sideloaded apps",
                             caption: vpn.on ? "See, JIT, uninstall" : "Needs LocalDevVPN")
                }.buttonStyle(.plain)

                Button { sheet = .sources } label: {
                    ToolTile(icon: "shippingbox.fill", title: "Sources",
                             caption: "Download apps from a source")
                }.buttonStyle(.plain)
            }

            if !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .pairing: PairingView()
            case .jit: InstalledAppsView(jitMode: true)
            case .certs: CertificatesView()
            case .apps: InstalledAppsView()
            case .sources: SourcesView()
            }
        }
    }
}
