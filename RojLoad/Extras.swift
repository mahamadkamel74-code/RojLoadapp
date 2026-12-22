import SwiftUI
import UIKit
import CFNetwork
import Darwin

// MARK: - Theme (colors)
struct ThemePreset: Identifiable {
    let id: String
    let c1: String
    let c2: String
    let iconName: String?      // alternate app icon that matches this preset (nil = main icon)
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

final class Theme: ObservableObject {
    static let shared = Theme()
    static let presets: [ThemePreset] = [
        ThemePreset(id: "Sunset", c1: "FFB833", c2: "FF5940", iconName: nil),
        ThemePreset(id: "Ocean",  c1: "38BDF8", c2: "6366F1", iconName: "IconOcean"),
        ThemePreset(id: "Mint",   c1: "34D399", c2: "059669", iconName: "IconMint"),
        ThemePreset(id: "Rose",   c1: "F472B6", c2: "E11D48", iconName: "IconRose"),
        ThemePreset(id: "Violet", c1: "A78BFA", c2: "7C3AED", iconName: "IconViolet"),
        ThemePreset(id: "Mono",   c1: "E5E7EB", c2: "6B7280", iconName: "IconMono")
    ]

    @Published var rev = 0
    @Published var presetID: String
    @Published var customOn: Bool
    @Published var custom1: Color
    @Published var custom2: Color

    init() {
        let d = UserDefaults.standard
        presetID = d.string(forKey: "themePreset") ?? "Sunset"
        customOn = d.bool(forKey: "themeCustomOn")
        custom1 = Color(hex: d.string(forKey: "themeC1") ?? "FFB833")
        custom2 = Color(hex: d.string(forKey: "themeC2") ?? "FF5940")
    }

    var preset: ThemePreset { Theme.presets.first { $0.id == presetID } ?? Theme.presets[0] }
    var c1: Color { customOn ? custom1 : Color(hex: preset.c1) }
    var c2: Color { customOn ? custom2 : Color(hex: preset.c2) }
    var gradient: LinearGradient {
        LinearGradient(colors: [c1, c2], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func choose(_ id: String) { presetID = id; customOn = false; save() }
    func setCustom(_ a: Color, _ b: Color) { custom1 = a; custom2 = b; customOn = true; save() }
    private func save() {
        let d = UserDefaults.standard
        d.set(presetID, forKey: "themePreset"); d.set(customOn, forKey: "themeCustomOn")
        d.set(custom1.hexString, forKey: "themeC1"); d.set(custom2.hexString, forKey: "themeC2")
        rev += 1
    }
}

/// Used everywhere instead of a fixed gradient, so the whole app follows the chosen colors.
var sunGradient: LinearGradient { Theme.shared.gradient }

// MARK: - VPN status (LocalDevVPN shows up as a tunnel interface)
final class VPNMonitor: ObservableObject {
    static let shared = VPNMonitor()
    @Published var on = VPNMonitor.check()
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            let now = VPNMonitor.check()
            if self?.on != now { self?.on = now }
        }
    }

    /// A running VPN (like LocalDevVPN) adds a tunnel interface (utunX) with an IPv4 address.
    /// iOS always has some utun interfaces, but only with IPv6, so the IPv4 address tells them apart.
    static func check() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let name = String(cString: cur.pointee.ifa_name)
            let up = (cur.pointee.ifa_flags & UInt32(IFF_UP)) != 0
            if up, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: { name.hasPrefix($0) }) { return true }
            p = cur.pointee.ifa_next
        }
        return false
    }
}

struct VPNPill: View {
    @ObservedObject var vpn = VPNMonitor.shared
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(vpn.on ? Color.green : Color.gray).frame(width: 8, height: 8)
            Text("VPN").font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 12).padding(.vertical, 10).glass(22)
    }
}

// MARK: - Signed IPA library (the "My apps" tab)
struct SignedItem: Codable, Identifiable {
    var id = UUID()
    let file: String
    let name: String
    let bundleID: String
    let date: Date
    let viaAppleID: Bool
}

final class SignedStore: ObservableObject {
    static let shared = SignedStore()
    @Published var items: [SignedItem] = []

    private var dir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Signed")
    }
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    init() {
        if let d = try? Data(contentsOf: indexURL),
           let list = try? JSONDecoder().decode([SignedItem].self, from: d) { items = list }
    }

    func url(_ i: SignedItem) -> URL { dir.appendingPathComponent(i.file) }

    func add(from tmp: URL, name: String, bundleID: String, viaAppleID: Bool) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = String(UUID().uuidString.prefix(6)) + "-" + tmp.lastPathComponent
        do { try FileManager.default.copyItem(at: tmp, to: dir.appendingPathComponent(file)) } catch { return }
        items.insert(SignedItem(file: file, name: name, bundleID: bundleID, date: Date(), viaAppleID: viaAppleID), at: 0)
        save()
    }

    func remove(_ i: SignedItem) {
        try? FileManager.default.removeItem(at: url(i))
        items.removeAll { $0.id == i.id }
        save()
    }

    func removeAll() { for i in items { try? FileManager.default.removeItem(at: url(i)) }; items = []; save() }

    /// Free Apple ID certificates last 7 days.
    func daysLeft(_ i: SignedItem) -> Int? {
        guard i.viaAppleID else { return nil }
        let used = Calendar.current.dateComponents([.day], from: i.date, to: Date()).day ?? 0
        return max(7 - used, 0)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: indexURL, options: .atomic) }
    }
}

// MARK: - My apps (with the Install button)
struct AppsView: View {
    @ObservedObject var store = SignedStore.shared
    @State var installingID: UUID?
    @State var message = ""

    var body: some View {
        if store.items.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "square.grid.2x2").font(.system(size: 44)).foregroundStyle(Theme.shared.c1)
                Text("No signed apps yet").font(.title3.bold())
                Text("Apps you sign with RojLoad are kept here, with a 7-day countdown for Apple ID signing.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(30).glass(28)
        } else {
            VStack(spacing: 12) {
                if !message.isEmpty {
                    Text(message).font(.footnote).textSelection(.enabled)
                        .foregroundStyle(message.hasPrefix("Error") ? Color.red : Color.secondary)
                        .multilineTextAlignment(.center)
                }
                ForEach(store.items) { item in row(item) }
            }
        }
    }

    func install(_ item: SignedItem) {
        guard installingID == nil else { return }
        installingID = item.id
        message = "Installing \(item.name)… keep RojLoad open."

        Task { @MainActor in
            do {
                try await Installer.install(ipa: store.url(item))
                message = "Installed \(item.name). Look for it on your Home Screen."
            } catch {
                message = "Error: \(error.localizedDescription)"
            }
            installingID = nil
        }
    }

    func row(_ item: SignedItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "app.fill").font(.title2).frame(width: 48, height: 48)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let d = store.daysLeft(item) {
                    Text(d == 0 ? "Expired, sign again" : "Expires in \(d) day\(d == 1 ? "" : "s")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(d <= 1 ? Color.red : Color.green)
                } else {
                    Text(item.date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if installingID == item.id {
                ProgressView()
            } else {
                Button { install(item) } label: {
                    Image(systemName: "arrow.down.app.fill").font(.title3).foregroundStyle(Theme.shared.c1)
                }
                .disabled(installingID != nil)
            }
            Button { FileSaver.present(store.url(item)) } label: { Image(systemName: "folder.badge.plus").font(.title3) }
            Button { FileShare.present(store.url(item)) } label: { Image(systemName: "square.and.arrow.up").font(.title3) }
            Button { store.remove(item) } label: { Image(systemName: "trash").font(.title3).foregroundStyle(.red) }
        }
        .buttonStyle(.plain)
        .padding(14).glass(24)
    }
}

// MARK: - Settings
struct IconPreview: View {
    let c1: Color, c2: Color
    var size: CGFloat = 64
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [c1, c2], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "sun.max.fill").font(.system(size: size * 0.5)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

struct SettingsView: View {
    @ObservedObject var theme = Theme.shared
    @ObservedObject var vpn = VPNMonitor.shared
    @ObservedObject var store = SignedStore.shared
    @State var currentIcon: String? = UIApplication.shared.alternateIconName
    @State var message = ""
    @State var showAnisette = false

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Settings")

                    card("Colors") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 12) {
                            ForEach(Theme.presets) { p in
                                Button { theme.choose(p.id) } label: {
                                    VStack(spacing: 6) {
                                        Circle()
                                            .fill(LinearGradient(colors: [Color(hex: p.c1), Color(hex: p.c2)],
                                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                                            .frame(width: 46, height: 46)
                                            .overlay(Image(systemName: "checkmark").font(.headline)
                                                .opacity(!theme.customOn && theme.presetID == p.id ? 1 : 0))
                                        Text(p.id).font(.caption2)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                        Divider().opacity(0.3)
                        HStack {
                            ColorPicker("Custom color 1", selection: Binding(get: { theme.custom1 },
                                                                             set: { theme.setCustom($0, theme.custom2) }))
                        }
                        ColorPicker("Custom color 2", selection: Binding(get: { theme.custom2 },
                                                                         set: { theme.setCustom(theme.custom1, $0) }))
                    }

                    card("App icon") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 12) {
                            ForEach(Theme.presets) { p in
                                Button { setIcon(p) } label: {
                                    VStack(spacing: 6) {
                                        IconPreview(c1: Color(hex: p.c1), c2: Color(hex: p.c2))
                                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .stroke(Color.white, lineWidth: currentIcon == p.iconName ? 3 : 0))
                                        Text(p.id).font(.caption2)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                    }

                    card("Apple ID") {
                        Button { showAnisette = true } label: {
                            HStack {
                                Text("Anisette server")
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }

                    card("LocalDevVPN") {
                        HStack {
                            Circle().fill(vpn.on ? Color.green : Color.gray).frame(width: 10, height: 10)
                            Text(vpn.on ? "A VPN is running" : "No VPN running")
                            Spacer()
                        }
                        Text("Signing and certificates do not need it. Installing and JIT will, once they are added.")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    card("Storage") {
                        Button(role: .destructive) { store.removeAll() } label: {
                            Label("Delete all signed IPAs (\(store.items.count))", systemImage: "trash")
                        }
                        .disabled(store.items.isEmpty)
                        Button { clearTemp() } label: { Label("Clear temporary files", systemImage: "wind") }
                    }
                }.padding(20)
            }
        }
        .sheet(isPresented: $showAnisette) { AnisetteView() }
    }

    func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18).glass()
    }

    func setIcon(_ p: ThemePreset) {
        theme.choose(p.id)
        guard UIApplication.shared.supportsAlternateIcons else { message = "This build has no alternate icons"; return }
        UIApplication.shared.setAlternateIconName(p.iconName) { err in
            DispatchQueue.main.async {
                if let err { message = "Icon not changed: \(err.localizedDescription)" }
                else { currentIcon = p.iconName; message = "" }
            }
        }
    }

    func clearTemp() {
        let t = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: t, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        message = "Temporary files cleared"
    }
}


// MARK: - Sign one IPA with the Apple ID certificate (used by Install and Sign IPA)
@MainActor
func signIPAWithAppleID(_ ipa: URL) async throws -> URL {
    let b = try await AppleService.shared.prepareSigning(ipa: ipa)
    AppleService.shared.status = "Signing…"
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("signed-" + ipa.lastPathComponent)
    try? FileManager.default.removeItem(at: out)
    let args = ["zsign", "-k", b.p12.path, "-p", b.password, "-m", b.profile.path,
                "-b", b.bundleID, "-o", out.path, ipa.path]
    let result: (code: Int32, log: String) = await withCheckedContinuation { c in
        DispatchQueue.global().async { c.resume(returning: runZsignLogged(args)) }
    }
    guard result.code == 0, FileManager.default.fileExists(atPath: out.path) else {
        throw AppleError.msg("Signing failed (zsign code \(result.code)). \(result.log)")
    }
    let size = ((try? FileManager.default.attributesOfItem(atPath: out.path)[.size]) as? NSNumber)?.intValue ?? 0
    guard size > 50_000 else { throw AppleError.msg("The signed file is empty or broken. Try signing again.") }
    _ = try IPAInfo.read(out)   // must still be a readable IPA

    if case .missing(let what) = IPACheck.signature(out) {
        throw AppleError.msg("zsign finished, but the file has no signature: \(what).")
    }
    SignedStore.shared.add(from: out, name: b.name, bundleID: b.bundleID, viaAppleID: true)
    return out
}


// MARK: - Setup checklist (Install tab)
struct SetupCard: View {
    @ObservedObject var apple = AppleService.shared
    @ObservedObject var vpn = VPNMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Setup").font(.footnote).foregroundStyle(.secondary)
            row("Apple ID", apple.isLoggedIn ? apple.appleID : "Tap the button at the top right", apple.isLoggedIn)
            row("Device", apple.udid.isEmpty ? "Found by itself when you sign, or use Tools > Device" : "UDID saved", !apple.udid.isEmpty)
            row("Certificate", apple.hasP12 ? "Ready" : "Made automatically when you sign", apple.hasP12)
            row("LocalDevVPN", vpn.on ? "A VPN is running" : "Only needed for JIT and installing", vpn.on)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18).glass()
    }

    func row(_ title: String, _ detail: String, _ ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title3).foregroundStyle(ok ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
        }
    }
}
