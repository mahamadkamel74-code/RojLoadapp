import SwiftUI
import UniformTypeIdentifiers

@main
struct RojLoadApp: App {
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark) }
    }
}

// MARK: - Liquid Glass design system
// iOS 26 / 27: real Liquid Glass (glassEffect, GlassEffectContainer, glass button styles).
// Older iOS: the same layout with a blur material.

/// A calm glass surface for cards (not tappable).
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

/// Glass that reacts to touch (buttons).
struct GlassButtonModifier: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: radius))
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
    func glassButton(_ radius: CGFloat = 22) -> some View { modifier(GlassButtonModifier(radius: radius)) }
    /// A quiet filled row for things INSIDE a glass card (never glass on glass).
    func inset(_ radius: CGFloat = 16) -> some View {
        background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Glass shapes inside one container blend and morph together (iOS 26+).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    let content: Content
    init(spacing: CGFloat = 12, @ViewBuilder _ content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct GlassCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .glass(28)
    }
}

struct StepHeader: View {
    let n: Int, title: String, icon: String
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(sunGradient)
                Text("\(n)").font(.caption.bold()).foregroundStyle(.white)
            }.frame(width: 26, height: 26)
            Text(title).font(.headline)
            Spacer()
            Image(systemName: icon).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Background (glass needs something colorful behind it)
struct BackgroundView: View {
    @ObservedObject var theme = Theme.shared
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.05, blue: 0.14),
                                    Color(red: 0.13, green: 0.06, blue: 0.20),
                                    Color(red: 0.03, green: 0.03, blue: 0.08)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(theme.c1).frame(width: 340, height: 340)
                .blur(radius: 95).opacity(0.50).offset(x: 140, y: -270)
            Circle().fill(theme.c2).frame(width: 300, height: 300)
                .blur(radius: 105).opacity(0.38).offset(x: -150, y: 40)
            Circle().fill(Color.blue).frame(width: 300, height: 300)
                .blur(radius: 115).opacity(0.30).offset(x: 110, y: 330)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Tabs
enum AppTab: String, CaseIterable {
    case sign = "Install", apps = "My apps", tools = "Tools", about = "About"
    var icon: String {
        switch self {
        case .sign: return "arrow.down.circle.fill"
        case .apps: return "square.grid.2x2.fill"
        case .tools: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }
}

struct RootView: View {
    @State var tab: AppTab = .sign
    @State var showAccount = false
    @State var showSettings = false
    @StateObject var apple = AppleService.shared
    @StateObject var theme = Theme.shared

    var body: some View {
        ZStack { content.id(theme.rev) }
            .sheet(isPresented: $showAccount) { AccountView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .alert("Verification code", isPresented: $apple.askCode) {
                TextField("6 digits", text: $apple.codeInput).keyboardType(.numberPad)
                Button("Verify") { apple.submitCode() }
                Button("Cancel", role: .cancel) { apple.cancelCode() }
            } message: { Text("Apple sent a code to your other devices.") }
    }

    var content: some View {
        ZStack {
            BackgroundView()
            VStack(spacing: 0) {
                header
                ScrollView {
                    screen.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 130)
                }
            }
            VStack { Spacer(); TabBarView(tab: $tab) }
        }
    }

    var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(sunGradient)
                Image(systemName: "sun.max.fill").font(.subheadline).foregroundStyle(.white)
            }.frame(width: 34, height: 34)
            Text("RojLoad").font(.title2.bold())
            Spacer()
            GlassGroup(spacing: 10) {
                HStack(spacing: 8) {
                    VPNPill()
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").font(.title3)
                            .frame(width: 44, height: 40).glassButton(22)
                    }.buttonStyle(.plain)
                    Button { showAccount = true } label: {
                        HStack(spacing: 8) {
                            Circle().fill(apple.isLoggedIn ? Color.green : Color.orange).frame(width: 8, height: 8)
                            Text(apple.isLoggedIn ? apple.appleID : "Sign in")
                                .font(.footnote.weight(.semibold)).lineLimit(1).frame(maxWidth: 130)
                            Image(systemName: "person.crop.circle.fill").font(.title3)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10).glassButton(22)
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 6)
    }

    @ViewBuilder var screen: some View {
        switch tab {
        case .sign: InstallView()
        case .apps: AppsView()
        case .tools: ToolsView()
        case .about: AboutView()
        }
    }
}

/// Floating glass tab bar with a sliding highlight.
struct TabBarView: View {
    @Binding var tab: AppTab
    @Namespace private var pill

    var body: some View {
        bar
            .padding(.horizontal, 20).padding(.bottom, 8)
    }

    @ViewBuilder var bar: some View {
        let items = HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = t }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.title3)
                        Text(t.rawValue).font(.caption2.weight(.medium))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .foregroundStyle(tab == t ? Theme.shared.c1 : Color.white.opacity(0.7))
                    .background {
                        if tab == t {
                            Capsule().fill(Color.white.opacity(0.14)).matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                }.buttonStyle(.plain)
            }
        }
        .padding(6)
        if #available(iOS 26.0, *) {
            items.glassEffect(.regular, in: .capsule)
        } else {
            items
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        }
    }
}

// MARK: - Apps you can download from inside the Install tab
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

// MARK: - Shared pieces
struct SheetHeader: View {
    let title: String
    @Environment(\.dismiss) var dismiss
    var body: some View {
        HStack {
            Text(title).font(.title2.bold())
            Spacer()
            if #available(iOS 26.0, *) {
                Button("Done") { dismiss() }.buttonStyle(.glass)
            } else {
                Button("Done") { dismiss() }
            }
        }
    }
}

struct PrimaryButton: View {
    let title: String
    var busy = false
    let action: () -> Void

    var label: some View {
        HStack(spacing: 8) {
            if busy { ProgressView() }
            Text(title).font(.headline)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) { label }
                .buttonStyle(.glassProminent)
                .tint(Theme.shared.c1)
                .controlSize(.large)
        } else {
            Button(action: action) {
                label.padding(.vertical, 8)
                    .background(sunGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }.buttonStyle(.plain)
        }
    }
}

struct InfoCard: View {
    let title: String, value: String
    var note: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.headline).textSelection(.enabled)
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18).glass(26)
    }
}

/// A tappable row inside a card.
struct ActionRow: View {
    let icon: String, title: String
    var detail: String = ""
    var done = false
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 34)
                .foregroundStyle(Theme.shared.c1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Image(systemName: done ? "checkmark.circle.fill" : "plus.circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
        }
        .padding(14).inset(18)
    }
}

// MARK: - Tools (the Tools screen itself is in NewTools.swift)
struct ToolCard: View {
    let icon: String, title: String, text: String
    var badge: String = "Soon"
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 52, height: 52)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            Spacer()
            Text(badge).font(.caption2.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 5)
                .background(badge == "Ready" ? Color.green.opacity(0.28) : Color.white.opacity(0.1), in: Capsule())
        }
        .padding(16).glass(28)
    }
}

struct CertificatesView: View {
    @ObservedObject var apple = AppleService.shared
    @State var showAll = false
    @State var importPassword = ""
    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Certificates")
                    InfoCard(title: "Developer team", value: apple.isLoggedIn ? apple.teamName : "Not signed in",
                             note: apple.certInfo.isEmpty ? "No certificate yet" : apple.certInfo)
                    PrimaryButton(title: apple.hasP12 ? "Check certificate" : "Create certificate", busy: apple.busy) {
                        Task { await apple.ensureCertificate(force: false) }
                    }.disabled(!apple.isLoggedIn || apple.busy)

                    if apple.createFailed {
                        Text("Create certificate failed. Import your SideStore certificate (.p12) below, or change the Anisette server.")
                            .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    }

                    // Import a certificate made by SideStore / another sideloader
                    GlassCard {
                        Text("Import a certificate").font(.footnote).foregroundStyle(.secondary)
                        Text("Choose the .p12 exported from SideStore (or another sideloader) and type its password. Leave the password empty if it has none. The certificate must belong to the same Apple ID you are signed in with.")
                            .font(.caption).foregroundStyle(.secondary)
                        SecureField("p12 password", text: $importPassword, prompt: Text("p12 password").foregroundColor(Color.secondary))
                            .padding(14).inset(16)
                        Button {
                            let pw = importPassword
                            DocPicker.present { url in
                                Task { await apple.importCertificate(p12: url, password: pw) }
                            }
                        } label: {
                            Label("Choose .p12 file", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity).padding(.vertical, 14).inset(18)
                        }.buttonStyle(.plain).disabled(apple.busy)
                    }

                    Button { apple.presentAnisetteSettings() } label: {
                        ActionRow(icon: "gearshape", title: "Anisette server & Mac model",
                                  detail: "Change them if Create certificate fails", done: true)
                    }.buttonStyle(.plain)

                    Button { showAll = true } label: {
                        Label("All certificates on my Apple ID", systemImage: "list.bullet.rectangle")
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                    }.buttonStyle(.plain).glassButton(22).disabled(!apple.isLoggedIn)
                    if apple.hasP12 {
                        InfoCard(title: "p12 password", value: apple.p12Password)
                        Button { FileShare.present(apple.p12URL) } label: {
                            Label("Export .p12", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }.buttonStyle(.plain).glassButton(22)
                        Button { Task { await apple.revokeSaved() } } label: {
                            Label(apple.certImported ? "Remove imported certificate" : "Revoke certificate",
                                  systemImage: "trash")
                                .foregroundStyle(.red).frame(maxWidth: .infinity).padding(.vertical, 14)
                        }.buttonStyle(.plain).glassButton(22)
                            .disabled(apple.busy || (!apple.certImported && !apple.isLoggedIn))
                    }
                    if !apple.status.isEmpty {
                        Text(apple.status).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(apple.status.hasPrefix("Error") ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Text(apple.certImported
                         ? "Removing an imported certificate only deletes it from RojLoad. It is not revoked on Apple, so SideStore keeps working."
                         : "Revoking a certificate stops every app signed with it from opening.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(20)
            }
        }
        .sheet(isPresented: $showAll) { CertificatePicker() }
    }
}

struct PairingView: View {
    @ObservedObject var apple = AppleService.shared
    @State var typed = ""
    @State var report = ""
    @State var showWizard = false
    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Pairing")
                    GlassCard {
                        Text("Pair this device (iOS 27)").font(.footnote).foregroundStyle(.secondary)
                        Text("No file to import. RojLoad pairs this iPad with itself. In Settings > Privacy & Security > Developer Mode you tap “Pair with RojLoad” and type a code.")
                            .font(.caption).foregroundStyle(.secondary)
                        PrimaryButton(title: PairingManager.shared.hasFile ? "Pair again" : "Pair this device") {
                            showWizard = true
                        }
                    }
                    .sheet(isPresented: $showWizard) { PairWizardView() }
                    InfoCard(title: "Device UDID", value: apple.udid.isEmpty ? "Not set yet" : apple.udid,
                             note: "Apple needs the UDID to make a profile. Import the same pairing file SideInstaller uses and the UDID is filled in for you.")
                    GlassCard {
                        Text("Type or paste your UDID").font(.footnote).foregroundStyle(.secondary)
                        TextField("00008110-001234567890401E", text: $typed)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .padding(14).inset(16)
                        PrimaryButton(title: "Save UDID") { apple.setUDID(typed); typed = "" }
                            .disabled(typed.isEmpty)
                    }
                    GlassCard {
                        Text("Find it on my Apple ID").font(.footnote).foregroundStyle(.secondary)
                        Text("If this device was ever signed in with your Apple ID (for example in SideInstaller), Apple already knows its UDID. No pairing file needed.")
                            .font(.caption).foregroundStyle(.secondary)
                        PrimaryButton(title: "Find my device", busy: apple.busy) {
                            Task { await apple.loadTeamDevices() }
                        }.disabled(apple.busy || !apple.isLoggedIn)
                        ForEach(apple.teamDevices) { d in
                            Button { apple.setUDID(d.id) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(d.name).font(.subheadline.weight(.semibold))
                                        Text(d.id).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if apple.udid == d.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                }.padding(12).inset(16)
                            }.buttonStyle(.plain)
                        }
                    }
                    GlassCard {
                        Text("Detect automatically").font(.footnote).foregroundStyle(.secondary)
                        Text("With LocalDevVPN on, RojLoad asks this device for its UDID. It may not work on every setup.")
                            .font(.caption).foregroundStyle(.secondary)
                        PrimaryButton(title: "Detect UDID", busy: apple.busy) {
                            Task { await apple.detectUDID() }
                        }.disabled(apple.busy)
                    }
                    GlassCard {
                        Text("Pairing file").font(.footnote).foregroundStyle(.secondary)
                        Text("Import the pairing file you already use in SideInstaller. RojLoad reads your UDID from it by itself, and uses it to install apps and list them. iOS cannot make a pairing file on the device.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button { DocPicker.present { apple.importPairing($0) } } label: {
                            Label("Import pairing file", systemImage: "doc.badge.plus")
                                .frame(maxWidth: .infinity).padding(.vertical, 14).inset(18)
                        }.buttonStyle(.plain)
                    }
                    GlassCard {
                        Text("Check the pairing file").font(.footnote).foregroundStyle(.secondary)
                        Text("Shows what kind of file was imported, without showing any secret. Use it if installing says it cannot read the pairing file.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button { report = PairingCheck.describe(apple.pairingURL) } label: {
                            Label("Check file", systemImage: "checkmark.shield")
                                .frame(maxWidth: .infinity).padding(.vertical, 14).inset(18)
                        }.buttonStyle(.plain)
                        if !report.isEmpty {
                            Text(report).font(.footnote).textSelection(.enabled)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !apple.status.isEmpty { Text(apple.status).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                }.padding(20)
            }
        }
    }
}

// MARK: - zsign
func runZsign(_ args: [String]) -> Int32 {
    var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
    cargs.append(nil)
    defer { for p in cargs { free(p) } }
    return rj_zsign(Int32(args.count), &cargs)
}

/// Runs zsign and also returns what it printed, so a failure says WHY instead of just "code -1".
func runZsignLogged(_ args: [String]) -> (code: Int32, log: String) {
    let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("zsign.log")
    try? FileManager.default.removeItem(at: logURL)
    fflush(stdout); fflush(stderr)
    let savedOut = dup(1), savedErr = dup(2)
    let fd = open(logURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    if fd >= 0 { dup2(fd, 1); dup2(fd, 2); close(fd) }
    let code = runZsign(args)
    fflush(stdout); fflush(stderr)
    dup2(savedOut, 1); dup2(savedErr, 2); close(savedOut); close(savedErr)
    let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    let tail = text.split(separator: "\n").suffix(8).joined(separator: "\n")
    return (code, String(tail.prefix(700)))
}

// MARK: - Sign (shown under Advanced in the Install tab)
struct SignView: View {
    enum Kind { case ipa, p12, prov }
    @State var ipa: URL?
    @State var p12: URL?
    @State var prov: URL?
    @State var password = ""
    @State var status = ""
    @State var busy = false
    @State var out: URL?
    @State var useAppleID = true
    @State var showDownload = false
    @State var choice: AppChoice = .sidestore
    @State var channel = 0
    @State var downloading = false
    @ObservedObject var apple = AppleService.shared

    var canSign: Bool {
        if busy || ipa == nil { return false }
        return useAppleID ? apple.isLoggedIn : (p12 != nil && prov != nil)
    }

    var body: some View {
        VStack(spacing: 16) {
            // title
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign your own IPA").font(.title2.bold())
                Text("Pick an IPA, choose how to sign it, then tap Sign.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 1
            GlassCard {
                StepHeader(n: 1, title: "Choose an IPA", icon: "doc.zipper")
                pickRow("IPA file", ipa, .ipa, icon: "doc.zipper")
                downloadSection
            }

            // 2
            GlassCard {
                StepHeader(n: 2, title: "How to sign", icon: "key.horizontal")
                Picker("Mode", selection: $useAppleID) {
                    Text("Apple ID").tag(true); Text("My p12 + profile").tag(false)
                }.pickerStyle(.segmented)
                if useAppleID {
                    HStack(spacing: 10) {
                        Image(systemName: apple.isLoggedIn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(apple.isLoggedIn ? Color.green : Color.orange)
                        Text(apple.isLoggedIn
                             ? "Uses the certificate and profile from \(apple.appleID). The team ID is added to the end of the bundle ID."
                             : "Sign in with your Apple ID first (button at the top right).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button { apple.presentAnisetteSettings() } label: {
                        ActionRow(icon: "gearshape", title: "Anisette server & Mac model",
                                  detail: "Change them if sign-in fails", done: true)
                    }.buttonStyle(.plain)
                } else {
                    pickRow("Certificate (.p12)", p12, .p12, icon: "key.fill")
                    pickRow("Profile (.mobileprovision)", prov, .prov, icon: "doc.text.fill")
                    SecureField("p12 password", text: $password, prompt: Text("p12 password").foregroundColor(Color.secondary))
                        .padding(14).inset(18)
                }
            }

            // 3
            GlassCard {
                StepHeader(n: 3, title: "Sign", icon: "signature")
                PrimaryButton(title: busy ? "Signing…" : "Sign", busy: busy) { sign() }
                    .disabled(!canSign)
                let shown = (busy && useAppleID) ? apple.status : status
                if !shown.isEmpty {
                    Text(shown).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let o = out {
                    Button { FileShare.present(o) } label: {
                        Label("Open signed IPA in… / Share", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity).padding(.vertical, 14).inset(18)
                    }.buttonStyle(.plain)
                    Text("Signed IPAs are kept in My apps. To install one, tap Save to Files there, then install the file with SideInstaller or LiveContainer. Installing from inside RojLoad is not available yet for the iOS 27 pairing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            SetupCard()
        }
    }

    // MARK: download
    var downloadSection: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showDownload.toggle() }
            } label: {
                HStack {
                    Label("Or download an app", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: showDownload ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .padding(14).inset(18)
            }.buttonStyle(.plain)
            if showDownload {
                HStack(spacing: 8) {
                    ForEach(AppChoice.allCases, id: \.self) { c in
                        Button { choice = c } label: {
                            Text(c.rawValue).font(.footnote.weight(.semibold)).lineLimit(1)
                                .padding(.vertical, 10).frame(maxWidth: .infinity)
                                .background(choice == c ? Theme.shared.c1.opacity(0.35) : Color.white.opacity(0.07), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                Picker("Channel", selection: $channel) {
                    Text("Stable").tag(0); Text("Nightly").tag(1); Text("Alpha").tag(2)
                }.pickerStyle(.segmented)
                PrimaryButton(title: downloading ? "Downloading…" : "Get \(choice.rawValue) IPA", busy: downloading) {
                    Task { await fetchApp() }
                }.disabled(downloading)
            }
        }
    }

    @MainActor
    func fetchApp() async {
        downloading = true; status = "Searching…"
        defer { downloading = false }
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
            ipa = dst; out = nil
            status = "Ready: \(u.lastPathComponent). Now tap Sign."
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    // MARK: file rows
    func pickRow(_ title: String, _ url: URL?, _ k: Kind, icon: String) -> some View {
        Button {
            DocPicker.present { u in
                if let c = copyIn(u) {
                    switch k {
                    case .ipa: ipa = c; out = nil
                    case .p12: p12 = c
                    case .prov: prov = c
                    }
                }
            }
        } label: {
            ActionRow(icon: icon, title: title, detail: url?.lastPathComponent ?? "Tap to choose", done: url != nil)
        }.buttonStyle(.plain)
    }

    func copyIn(_ u: URL) -> URL? {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
        if dst == u { return u }
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.copyItem(at: u, to: dst); return dst }
        catch { status = "Error: \(error.localizedDescription)"; return nil }
    }

    // MARK: signing
    func sign() {
        guard let ipa = ipa else { return }
        busy = true; status = "Signing…"; out = nil
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("signed-" + ipa.lastPathComponent)
        try? FileManager.default.removeItem(at: outURL)
        if useAppleID {
            Task { @MainActor in
                do {
                    let b = try await AppleService.shared.prepareSigning(ipa: ipa)
                    busy = true; status = "Signing…"
                    run(["zsign", "-k", b.p12.path, "-p", b.password, "-m", b.profile.path,
                         "-b", b.bundleID, "-o", outURL.path, ipa.path], outURL,
                        name: b.name, bundle: b.bundleID, apple: true)
                } catch {
                    busy = false; status = "Error: \(error.localizedDescription)"
                    // -20970 / anisette problems: open the server + Mac model screen
                    if AppleService.looksLikeLoginProblem(error) { apple.presentAnisetteSettings() }
                }
            }
        } else {
            guard let p12 = p12, let prov = prov else { busy = false; return }
            let info = try? IPAInfo.read(ipa)
            run(["zsign", "-k", p12.path, "-p", password, "-m", prov.path, "-o", outURL.path, ipa.path], outURL,
                name: info?.name ?? ipa.deletingPathExtension().lastPathComponent,
                bundle: info?.bundleID ?? "", apple: false)
        }
    }

    func run(_ args: [String], _ outURL: URL, name: String, bundle: String, apple: Bool) {
        DispatchQueue.global().async {
            let result = runZsignLogged(args)
            let produced = result.code == 0 && FileManager.default.fileExists(atPath: outURL.path)
            let check = produced ? IPACheck.signature(outURL) : SignatureCheck.unreadable
            DispatchQueue.main.async {
                busy = false
                if produced {
                    switch check {
                    case .missing(let what):
                        status = "Failed. zsign finished, but the file has no signature: \(what). It was not saved."
                        return
                    case .ok:
                        status = "Signed and checked: the signature is inside the file. Saved in My apps."
                    case .unreadable:
                        status = "Signed. The file is very large, so RojLoad could not check it. Saved in My apps."
                    }
                    out = outURL
                    SignedStore.shared.add(from: outURL, name: name, bundleID: bundle, viaAppleID: apple)
                } else {
                    status = "Failed (code \(result.code)). " + (result.log.isEmpty ? "zsign gave no message. Check the p12 password, and that the profile matches the certificate." : result.log)
                }
            }
        }
    }
}

// MARK: - About
struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(sunGradient)
                Image(systemName: "sun.max.fill").font(.system(size: 44)).foregroundStyle(.white)
            }
            .frame(width: 88, height: 88).shadow(color: Theme.shared.c1.opacity(0.5), radius: 20)
            Text("RojLoad").font(.largeTitle.bold())
            Text("Version 1.0").foregroundStyle(.secondary)
            Text("A sideloader with a Liquid Glass design. Sign in with your Apple ID, get a certificate and sign your apps.")
                .multilineTextAlignment(.center).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(30).glass(32)
    }
}

// MARK: - Account
struct AccountView: View {
    @ObservedObject var apple = AppleService.shared
    @AppStorage("appleID") var appleID = ""
    @AppStorage("anisetteURL") var anisetteURL = AppleService.defaultAnisette
    @AppStorage("macModel") var macModel = ""
    @State var password = ""
    @State var showAnisette = false

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Apple ID")
                    if apple.isLoggedIn {
                        InfoCard(title: "Signed in as", value: apple.appleID, note: "Team: \(apple.teamName)")
                        Button { apple.signOut() } label: {
                            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }.buttonStyle(.plain).glassButton(22)
                    } else {
                        GlassCard {
                            TextField("Apple ID email", text: $appleID)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .keyboardType(.emailAddress).padding(14).inset(16)
                            SecureField("Password", text: $password).padding(14).inset(16)
                            Text("Your password goes only to Apple and is kept in this device's Keychain.")
                                .font(.caption).foregroundStyle(.secondary)
                            PrimaryButton(title: "Sign in", busy: apple.busy) {
                                Task { await apple.signIn(appleID: appleID, password: password); password = "" }
                            }.disabled(appleID.isEmpty || password.isEmpty || apple.busy)
                        }
                    }
                    Button { showAnisette = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Anisette server & Mac model").font(.headline)
                                Text(anisetteURL).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                Text(macModel.isEmpty ? "Mac model: default" : "Mac model: \(macModel)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.padding(16)
                    }.buttonStyle(.plain).glassButton(26)
                    if !apple.status.isEmpty {
                        Text(apple.status).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(apple.status.hasPrefix("Error") ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }
                }.padding(20)
            }
        }
        .sheet(isPresented: $showAnisette) { AnisetteView() }
    }
}


// MARK: - Anisette server + Mac model
struct AnisetteView: View {
    @ObservedObject var apple = AppleService.shared
    @AppStorage("anisetteURL") var current = AppleService.defaultAnisette
    @AppStorage("macModel") var macModel = ""
    @AppStorage("clientInfoOverride") var clientInfo = ""
    @State var draft = ""
    @State var saved: [String] = UserDefaults.standard.stringArray(forKey: "anisetteSaved") ?? []

    var all: [String] {
        var l = AppleService.presetServers.map { $0.url }
        for s in saved where !l.contains(s) { l.append(s) }
        return l
    }
    func label(_ url: String) -> String {
        AppleService.presetServers.first { $0.url == url }.map { "\($0.name)  ·  \($0.url)" } ?? url
    }

    func persist() { UserDefaults.standard.set(saved, forKey: "anisetteSaved") }

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Anisette & Mac model")
                    Text("Used when you sign in to your Apple ID. RojLoad uses exactly the server you pick here and never switches by itself.")
                        .font(.footnote).foregroundStyle(.secondary)

                    GlassCard {
                        Text("Server").font(.footnote).foregroundStyle(.secondary)
                        VStack(spacing: 6) {
                            ForEach(all, id: \.self) { url in
                                Button { current = url } label: {
                                    HStack {
                                        Text(label(url)).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                                        Spacer()
                                        if current == url { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                    }.padding(14).inset(16)
                                }.buttonStyle(.plain)
                                .contextMenu {
                                    if !AppleService.presetServers.contains(where: { $0.url == url }) {
                                        Button("Remove", role: .destructive) {
                                            saved.removeAll { $0 == url }; persist()
                                            if current == url { current = AppleService.defaultAnisette }
                                        }
                                    }
                                }
                            }
                        }
                        Text("Long-press a saved server to remove it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    GlassCard {
                        Text("Add a server").font(.footnote).foregroundStyle(.secondary)
                        TextField("https://…", text: $draft)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL).padding(14).inset(16)
                        HStack(spacing: 10) {
                            Button { Task { await apple.testAnisette(draft.isEmpty ? current : draft) } } label: {
                                Text("Test").frame(maxWidth: .infinity).padding(.vertical, 12).inset(18)
                            }.buttonStyle(.plain)
                            Button {
                                let u = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !u.isEmpty else { return }
                                guard AppleService.validAnisetteURL(u) != nil else {
                                    apple.anisetteStatus = "Invalid address. It must start with https://"
                                    return
                                }
                                if !all.contains(u) { saved.append(u); persist() }
                                current = u; draft = ""
                            } label: {
                                Text("Save and use").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .background(sunGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }.buttonStyle(.plain).disabled(draft.isEmpty)
                        }
                        if !apple.anisetteStatus.isEmpty {
                            Text(apple.anisetteStatus).font(.footnote).foregroundStyle(.secondary)
                        }
                    }

                    GlassCard {
                        Text("Mac model").font(.footnote).foregroundStyle(.secondary)
                        Text("Apple sees this model together with the anisette data. Leave it on Default to use what the server says. If sign-in fails with -20970, try another model.")
                            .font(.caption).foregroundStyle(.secondary)
                        Menu {
                            Button("Default (what the server says)") { macModel = "" }
                            ForEach(AppleService.macModels, id: \.self) { m in
                                Button(m) { macModel = m }
                            }
                        } label: {
                            HStack {
                                Text(macModel.isEmpty ? "Default (what the server says)" : macModel)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary)
                            }.padding(14).inset(16)
                        }.buttonStyle(.plain)
                        TextField("or type a model, e.g. MacBookPro15,1", text: $macModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(14).inset(16)
                        TextField("Full client info (advanced, replaces the model)", text: $clientInfo, axis: .vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .lineLimit(1...4).padding(14).inset(16)
                        PrimaryButton(title: "Try to sign in", busy: apple.busy) {
                            Task { await apple.testLogin() }
                        }.disabled(apple.busy)
                        if !apple.status.isEmpty {
                            Text(apple.status).font(.footnote).textSelection(.enabled)
                                .foregroundStyle(apple.status.hasPrefix("Error") ? Color.red : Color.secondary)
                        }
                    }
                }.padding(20)
            }
        }
    }
}
