import SwiftUI
import UserNotifications

// MARK: - What kind of pairing file is this?

enum PairingKind {
    case missing      // no file
    case lockdown     // the classic pairing file (jitterbugpair, SideStore, ...)
    case remote       // RPPairing, the iOS 27 kind (rp_pairing_file.plist)
    case unknown
}

enum PairingInfo {
    static func kind(at url: URL) -> PairingKind {
        guard let data = try? Data(contentsOf: url) else { return .missing }

        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            return .unknown
        }

        if dict["HostPrivateKey"] != nil || dict["HostCertificate"] != nil {
            return .lockdown
        }

        if dict["private_key"] != nil && dict["identifier"] != nil {
            return .remote
        }

        return .unknown
    }

    /// Lists and installs need the classic (lockdown) pairing file.
    /// This turns a cryptic Rust error into a clear sentence.
    static func requireLockdown(_ path: String) throws {
        switch kind(at: URL(fileURLWithPath: path)) {
        case .lockdown:
            return

        case .missing:
            throw AppleError.msg("No pairing file yet. Open Tools > Pairing and import or create one.")

        case .remote:
            throw AppleError.msg("This is an RPPairing file (the iOS 27 kind). Installing and listing apps through it is the next step and is not built yet. For now, use the Save to Files button on a signed app and install it with SideInstaller or LiveContainer.")

        case .unknown:
            throw AppleError.msg("RojLoad does not recognise this pairing file. Open Tools > Pairing > Check file to see what it is.")
        }
    }
}

// MARK: - Save to Files (works when Share cannot reach another app)

enum FileSaver {
    static func present(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }

        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first

        guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scene?.windows.first?.rootViewController else {
            return
        }

        while let presented = top.presentedViewController {
            top = presented
        }

        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        top.present(picker, animated: true)
    }
}

// MARK: - Pair this device with itself (iOS 27)

struct PairPrepare: Decodable {
    struct Entry: Decodable {
        let key: String
        let value: String
    }

    let port: Int
    let identifier: String
    let name: String
    let txt: [Entry]
}

final class BonjourDelegate: NSObject, NetServiceDelegate {
    var onFail: ((String) -> Void)?

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        onFail?("Could not announce this device on the network (\(errorDict)). Allow Local Network for RojLoad in Settings, and turn Wi-Fi on.")
    }
}

@MainActor
final class PairingManager: ObservableObject {
    static let shared = PairingManager()

    enum Phase {
        case idle, preparing, waiting, enterCode, done, failed
    }

    @Published var phase: Phase = .idle
    @Published var pin = ""
    @Published var message = ""

    private var service: NetService?
    private let delegate = BonjourDelegate()
    private var timer: Timer?
    private var background: UIBackgroundTaskIdentifier = .invalid

    var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rp_pairing_file.plist")
    }

    var hasFile: Bool {
        PairingInfo.kind(at: fileURL) == .remote
    }

    var isBusy: Bool {
        phase == .preparing || phase == .waiting || phase == .enterCode
    }

    // MARK: start and stop

    func start() {
        guard !isBusy else { return }

        cleanup()
        pin = ""
        message = ""
        phase = .preparing

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        background = UIApplication.shared.beginBackgroundTask(withName: "RojLoad pairing") { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }

        delegate.onFail = { [weak self] text in
            Task { @MainActor in self?.message = text }
        }

        Task { @MainActor in
            do {
                let prepared = try await prepare()
                announce(prepared)

                phase = .waiting
                startPolling()

                try await waitForDevice()

                phase = .done
                message = "Paired. The file was saved as rp_pairing_file.plist."

            } catch {
                let text = error.localizedDescription

                if text == "Cancelled" {
                    phase = .idle
                    message = ""
                } else {
                    phase = .failed
                    message = text
                }
            }

            cleanup()
        }
    }

    func cancel() {
        rj_pair_cancel()
    }

    private func cleanup() {
        timer?.invalidate()
        timer = nil

        service?.stop()
        service = nil

        endBackground()
    }

    private func endBackground() {
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    // MARK: Rust calls

    private func prepare() async throws -> PairPrepare {
        let result: (code: Int32, out: String, err: String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var out = [CChar](repeating: 0, count: 8192)
                var err = [CChar](repeating: 0, count: 1024)

                let code = rj_pair_prepare(&out, out.count, &err, err.count)

                continuation.resume(returning: (code, String(cString: out), String(cString: err)))
            }
        }

        guard result.code == 0 else {
            throw AppleError.msg(result.err.isEmpty ? "Could not start pairing (code \(result.code))." : result.err)
        }

        do {
            return try JSONDecoder().decode(PairPrepare.self, from: Data(result.out.utf8))
        } catch {
            throw AppleError.msg("Could not read the pairing setup: \(error.localizedDescription)")
        }
    }

    private func waitForDevice() async throws {
        let path = fileURL.path

        let result: (code: Int32, err: String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var err = [CChar](repeating: 0, count: 1024)

                let code = rj_pair_wait(path, 240, &err, err.count)

                continuation.resume(returning: (code, String(cString: err)))
            }
        }

        guard result.code == 0 else {
            throw AppleError.msg(result.err.isEmpty ? "Pairing failed (code \(result.code))." : result.err)
        }
    }

    // MARK: Bonjour

    private func announce(_ prepared: PairPrepare) {
        let service = NetService(
            domain: "",
            type: "_remotepairing-pairable-host._tcp.",
            name: prepared.identifier,
            port: Int32(prepared.port)
        )

        var records: [String: Data] = [:]
        for entry in prepared.txt {
            records[entry.key] = Data(entry.value.utf8)
        }

        service.setTXTRecord(NetService.data(fromTXTRecord: records))
        service.delegate = delegate
        service.publish()

        self.service = service
    }

    // MARK: the code

    private func startPolling() {
        timer?.invalidate()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkPin() }
        }
    }

    private func checkPin() {
        guard phase == .waiting else { return }

        var buffer = [CChar](repeating: 0, count: 32)

        if rj_pair_pin(&buffer, buffer.count) == 0 {
            pin = String(cString: buffer)
            phase = .enterCode
            notify(pin)
        }
    }

    private func notify(_ code: String) {
        let content = UNMutableNotificationContent()
        content.title = "RojLoad pairing code"
        content.body = "Type \(code) in Settings."
        content.sound = .default

        let request = UNNotificationRequest(identifier: "rojload.pairing.code", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

struct PairWizardView: View {
    @ObservedObject var manager = PairingManager.shared
    @ObservedObject var vpn = VPNMonitor.shared

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Pair this device")

                    Text("RojLoad pairs this iPad with itself. No computer and no file to import. This needs iOS 27 or later.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    stepsCard

                    switch manager.phase {
                    case .idle, .failed:
                        PrimaryButton(title: manager.phase == .failed ? "Try again" : "Start pairing") {
                            manager.start()
                        }

                    case .preparing:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Getting ready…").foregroundStyle(.secondary)
                        }

                    case .waiting:
                        GlassCard {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Waiting for you in Settings").font(.headline)
                            }
                            Text("Open Settings > Privacy & Security > Developer Mode. Under “Other Devices” tap “Pair with RojLoad”. Keep RojLoad visible next to Settings (Split View) so you can read the code.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        cancelButton

                    case .enterCode:
                        GlassCard {
                            Text("Type this code in Settings").font(.footnote).foregroundStyle(.secondary)
                            Text(manager.pin)
                                .font(.system(size: 52, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .textSelection(.enabled)
                            Text("A notification with the code was also sent, in case RojLoad goes to the background.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        cancelButton

                    case .done:
                        GlassCard {
                            Label("Paired", systemImage: "checkmark.seal.fill")
                                .font(.headline).foregroundStyle(Color.green)
                            Text("The pairing file is saved. You can export it for apps that use this kind of file, for example StikDebug.")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button { FileSaver.present(manager.fileURL) } label: {
                                Label("Save to Files", systemImage: "folder.badge.plus")
                                    .frame(maxWidth: .infinity).padding(.vertical, 14).inset(18)
                            }.buttonStyle(.plain)
                        }
                    }

                    if !manager.message.isEmpty {
                        Text(manager.message).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(manager.phase == .failed ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }

                    GlassCard {
                        Text("Good to know").font(.footnote).foregroundStyle(.secondary)
                        Text("• Wi-Fi must be on. Pairing does not work over mobile data.\n• Developer Mode must be on.\n• If “Pair with RojLoad” never appears, open RojLoad outside of LiveContainer, and allow Local Network when asked.\n• Installing apps through this kind of file is the next step. It is not built yet.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(20)
            }
        }
    }

    var cancelButton: some View {
        Button { manager.cancel() } label: {
            Text("Cancel").frame(maxWidth: .infinity).padding(.vertical, 14)
        }
        .buttonStyle(.plain).glassButton(22)
    }

    var stepsCard: some View {
        GlassCard {
            step(1, "Turn on Developer Mode", "Settings > Privacy & Security > Developer Mode.")
            step(2, "Tap Start pairing", "RojLoad shows up in Settings as a device you can pair with.")
            step(3, "Choose “Pair with RojLoad”", "In the same Developer Mode screen, under Other Devices.")
            step(4, "Type the code", "RojLoad shows a 6-digit code. Type it in Settings.")
        }
    }

    func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(sunGradient)
                Text("\(number)").font(.caption.bold()).foregroundStyle(.white)
            }.frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
