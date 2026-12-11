import SwiftUI
import UniformTypeIdentifiers

@main
struct RojLoadApp: App {
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark) }
    }
}

// MARK: - Glass helper (iOS 26 Liquid Glass, with blur fallback)
struct GlassModifier: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1))
        }
    }
}
extension View {
    func glass(_ radius: CGFloat = 24) -> some View { modifier(GlassModifier(radius: radius)) }
}

let sunGradient = LinearGradient(colors: [Color(red: 1, green: 0.72, blue: 0.2),
                                          Color(red: 1, green: 0.35, blue: 0.25)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)

// MARK: - Background
struct BackgroundView: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.05, blue: 0.14),
                                    Color(red: 0.16, green: 0.07, blue: 0.22),
                                    Color(red: 0.03, green: 0.03, blue: 0.08)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(sunGradient).frame(width: 340, height: 340)
                .blur(radius: 90).opacity(0.55).offset(x: 130, y: -260)
            Circle().fill(Color.blue).frame(width: 300, height: 300)
                .blur(radius: 110).opacity(0.35).offset(x: -150, y: 300)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Tabs
enum AppTab: String, CaseIterable {
    case install = "Install", apps = "My apps", tools = "Tools", about = "About"
    var icon: String {
        switch self {
        case .install: return "arrow.down.circle.fill"
        case .apps: return "square.grid.2x2.fill"
        case .tools: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }
}

struct RootView: View {
    @State var tab: AppTab = .install
    @State var showSettings = false

    var body: some View {
        ZStack {
            BackgroundView()
            VStack(spacing: 0) {
                HStack {
                    Text("RojLoad").font(.title2.bold())
                    Spacer()
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").font(.title3).padding(12).glass(22)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.top, 8)
                ScrollView {
                    screen.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 130)
                }
            }
            VStack { Spacer(); TabBarView(tab: $tab) }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    @ViewBuilder var screen: some View {
        switch tab {
        case .install: InstallView()
        case .apps: AppsView()
        case .tools: ToolsView()
        case .about: AboutView()
        }
    }
}

struct TabBarView: View {
    @Binding var tab: AppTab
    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { withAnimation(.snappy) { tab = t } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.title3)
                        Text(t.rawValue).font(.caption2)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .foregroundStyle(tab == t ? Color.orange : Color.white.opacity(0.7))
                    .background(tab == t ? Color.white.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
        .padding(8).glass(32)
        .padding(.horizontal, 20).padding(.bottom, 8)
    }
}

// MARK: - Install
enum AppChoice: String, CaseIterable {
    case sidestore = "SideStore", livecontainer = "LiveContainer", altstore = "AltStore"
    var repo: String {
        switch self {
        case .sidestore: return "SideStore/SideStore"
        case .livecontainer: return "LiveContainer/LiveContainer"
        case .altstore: return "altstoreio/AltStore"
        }
    }
}

struct InstallView: View {
    @State var choice: AppChoice = .sidestore
    @State var channel = 0
    @State var status = ""
    @State var busy = false
    @State var fileURL: URL?
    @State var picking = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous).fill(sunGradient)
                Image(systemName: "sun.max.fill").font(.system(size: 52)).foregroundStyle(.white)
            }.frame(width: 100, height: 100).shadow(color: .orange.opacity(0.5), radius: 24)

            Text("Sideload anything").font(.title.bold())

            VStack(alignment: .leading, spacing: 14) {
                Text("App").font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(AppChoice.allCases, id: \.self) { c in
                        Button { choice = c } label: {
                            Text(c.rawValue).font(.subheadline.weight(.medium))
                                .padding(.vertical, 10).frame(maxWidth: .infinity)
                                .background(choice == c ? Color.orange.opacity(0.35) : Color.white.opacity(0.06),
                                            in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                Picker("Channel", selection: $channel) {
                    Text("Stable").tag(0); Text("Nightly").tag(1); Text("Alpha").tag(2)
                }.pickerStyle(.segmented)
            }
            .padding(18).glass()

            Button { Task { await fetch() } } label: {
                HStack {
                    if busy { ProgressView().tint(.white) }
                    Text(busy ? "Working…" : "Get \(choice.rawValue) IPA").font(.headline)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }.buttonStyle(.plain).disabled(busy)

            Button { picking = true } label: {
                Label("Choose my own .ipa", systemImage: "doc.badge.plus")
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }.buttonStyle(.plain).glass(22)

            if let u = fileURL {
                ShareLink(item: u) {
                    Label("Share \(u.lastPathComponent)", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                }.buttonStyle(.plain).glass(22)
            }

            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }

            Text("Engine: not connected yet. Signing and installing come in the next step.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { r in
            if case .success(let u) = r {
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                do {
                    try FileManager.default.copyItem(at: u, to: dst)
                    fileURL = dst; status = "Ready: \(u.lastPathComponent)"
                } catch { status = "Error: \(error.localizedDescription)" }
            }
        }
    }

    @MainActor
    func fetch() async {
        busy = true; status = "Searching…"; fileURL = nil
        defer { busy = false }
        let tag = channel == 0 ? "latest" : (channel == 1 ? "tags/nightly" : "tags/alpha")
        guard let api = URL(string: "https://api.github.com/repos/\(choice.repo)/releases/\(tag)") else { return }
        do {
            let (d, _) = try await URLSession.shared.data(from: api)
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let assets = j["assets"] as? [[String: Any]],
                  let a = assets.first(where: { ($0["name"] as? String ?? "").hasSuffix(".ipa") }),
                  let s = a["browser_download_url"] as? String,
                  let u = URL(string: s) else {
                status = "No IPA found for this channel"; return
            }
            status = "Downloading…"
            let (tmp, _) = try await URLSession.shared.download(from: u)
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: tmp, to: dst)
            fileURL = dst; status = "Ready: \(u.lastPathComponent)"
        } catch { status = "Error: \(error.localizedDescription)" }
    }
}

// MARK: - My apps
struct AppsView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2").font(.system(size: 44)).foregroundStyle(.orange)
            Text("No apps yet").font(.title3.bold())
            Text("Apps installed by RojLoad and their 7-day timers will show here.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(30).glass(28)
    }
}

// MARK: - Tools
struct ToolCard: View {
    let icon: String, title: String, text: String
    var badge: String = "Soon"
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 52, height: 52)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text(badge).font(.caption2).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.white.opacity(0.1), in: Capsule())
        }
        .padding(16).glass()
    }
}

struct ToolsView: View {
    @State var showSign = false
    var body: some View {
        VStack(spacing: 14) {
            Button { showSign = true } label: {
                ToolCard(icon: "signature", title: "Sign IPA", text: "Sign with your own p12 and profile", badge: "Ready")
            }.buttonStyle(.plain)
            ToolCard(icon: "iphone.and.arrow.forward", title: "Pairing", text: "Create, import and export the pairing file")
            ToolCard(icon: "checkmark.seal.fill", title: "Certificates", text: "See, export (p12) and revoke certificates")
            ToolCard(icon: "bolt.fill", title: "JIT", text: "Enable JIT for your apps")
        }
        .sheet(isPresented: $showSign) { SignView() }
    }
}

// MARK: - zsign
func runZsign(_ args: [String]) -> Int32 {
    var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
    cargs.append(nil)
    defer { for p in cargs { free(p) } }
    return rj_zsign(Int32(args.count), &cargs)
}

struct SignView: View {
    enum Kind { case ipa, p12, prov }
    @State var ipa: URL?
    @State var p12: URL?
    @State var prov: URL?
    @State var password = ""
    @State var status = ""
    @State var busy = false
    @State var out: URL?
    @State var showPicker = false
    @State var kind: Kind = .ipa
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    HStack {
                        Text("Sign IPA").font(.title2.bold())
                        Spacer()
                        Button("Done") { dismiss() }
                    }
                    pickRow("IPA file", ipa, .ipa)
                    pickRow("Certificate (.p12)", p12, .p12)
                    pickRow("Profile (.mobileprovision)", prov, .prov)
                    SecureField("p12 password", text: $password)
                        .padding(16).glass(20)
                    Button { sign() } label: {
                        HStack {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "Signing…" : "Sign").font(.headline)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(sunGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }.buttonStyle(.plain).disabled(busy || ipa == nil || p12 == nil || prov == nil)
                    if let o = out {
                        ShareLink(item: o) {
                            Label("Share signed IPA", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }.buttonStyle(.plain).glass(22)
                    }
                    if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(20)
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data]) { r in
            if case .success(let u) = r, let c = copyIn(u) {
                switch kind {
                case .ipa: ipa = c
                case .p12: p12 = c
                case .prov: prov = c
                }
            }
        }
    }

    func pickRow(_ title: String, _ url: URL?, _ k: Kind) -> some View {
        Button { kind = k; showPicker = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(url?.lastPathComponent ?? "Tap to choose").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: url == nil ? "plus.circle" : "checkmark.circle.fill")
                    .foregroundStyle(url == nil ? Color.white : Color.green)
            }
            .padding(16)
        }.buttonStyle(.plain).glass(20)
    }

    func copyIn(_ u: URL) -> URL? {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.copyItem(at: u, to: dst); return dst } catch { status = "Error: \(error.localizedDescription)"; return nil }
    }

    func sign() {
        guard let ipa = ipa, let p12 = p12, let prov = prov else { return }
        busy = true; status = "Signing…"; out = nil
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("signed-" + ipa.lastPathComponent)
        try? FileManager.default.removeItem(at: outURL)
        let args = ["zsign", "-k", p12.path, "-p", password, "-m", prov.path, "-o", outURL.path, ipa.path]
        DispatchQueue.global().async {
            let code = runZsign(args)
            DispatchQueue.main.async {
                busy = false
                if code == 0 && FileManager.default.fileExists(atPath: outURL.path) {
                    out = outURL; status = "Signed"
                } else { status = "Failed (code \(code))" }
            }
        }
    }
}

// MARK: - About
struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            Text("RojLoad").font(.largeTitle.bold())
            Text("Version 1.0").foregroundStyle(.secondary)
            Text("A sideloader with a glass design. The signing engine is being connected step by step.")
                .multilineTextAlignment(.center).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(30).glass(28)
    }
}

// MARK: - Settings
struct SettingsView: View {
    @AppStorage("appleID") var appleID = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        ZStack {
            BackgroundView()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Settings").font(.title2.bold())
                    Spacer()
                    Button("Done") { dismiss() }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple ID email").font(.footnote).foregroundStyle(.secondary)
                    TextField("name@example.com", text: $appleID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    Text("Email only. The password is never stored by this screen.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(18).glass()
                Spacer()
            }
            .padding(20)
        }
    }
}
