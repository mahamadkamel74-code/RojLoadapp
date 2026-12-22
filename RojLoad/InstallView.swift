import SwiftUI

/// The Install tab: pick an app, tap Install, and RojLoad runs every step by itself.
struct InstallView: View {
    enum StepState { case waiting, running, done, failed }

    struct Step: Identifiable {
        let id: Int
        let title: String
        var state: StepState
    }

    @ObservedObject var apple = AppleService.shared
    @ObservedObject var vpn = VPNMonitor.shared

    @State var choice: AppChoice = .sidestore
    @State var steps: [Step] = []
    @State var running = false
    @State var failure = ""
    @State var finished = ""
    @State var worker: Task<Void, Never>?
    @State var showAdvanced = false
    @State var showGuide = false

    var titles: [String] {
        [
            "Connect the VPN",
            "Get pairing file",
            "Open the device link",
            "Sign in to Apple ID",
            "Download \(choice.rawValue)",
            "Sign the app",
            "Install \(choice.rawValue)",
            "Finish setup"
        ]
    }

    var progress: Double {
        guard !steps.isEmpty else { return 0 }
        let done = steps.filter { $0.state == .done }.count
        return Double(done) / Double(steps.count)
    }

    var body: some View {
        VStack(spacing: 16) {
            heading

            Button { showGuide = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "questionmark.circle.fill").font(.title2).foregroundStyle(Theme.shared.c1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New here? Start guide").font(.headline)
                        Text("What to do first, step by step, and what to do when something fails.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .buttonStyle(.plain)
            .glassButton(26)

            GlassCard {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(Theme.shared.c1)
                    Text("Install").font(.headline)
                }

                Menu {
                    ForEach(AppChoice.allCases, id: \.self) { c in
                        Button(c.rawValue) { choice = c }
                    }
                } label: {
                    HStack {
                        Image(systemName: "app.fill").foregroundStyle(Theme.shared.c1)
                        Text(choice.rawValue).font(.headline)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary)
                    }
                    .padding(14).inset(16)
                }
                .disabled(running)

                if !running {
                    PrimaryButton(title: "Install \(choice.rawValue)") { start() }
                }
            }

            if running || !steps.isEmpty {
                GlassCard {
                    HStack {
                        Text(running ? "Installing \(choice.rawValue)" : "Install \(choice.rawValue)")
                            .font(.headline)
                        Spacer()
                        if running {
                            Button("Cancel") { worker?.cancel() }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .inset(14)
                                .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(steps) { step in
                            HStack(spacing: 12) {
                                icon(step.state).frame(width: 26, height: 26)
                                Text(step.title)
                                    .foregroundStyle(step.state == .waiting ? Color.secondary : Color.primary)
                                    .fontWeight(step.state == .running ? .semibold : .regular)
                                Spacer()
                            }
                            .padding(.vertical, 9)
                        }
                    }

                    ProgressView(value: progress).tint(Theme.shared.c1)

                    if running && !apple.status.isEmpty {
                        Text(apple.status).font(.footnote).foregroundStyle(.secondary)
                    }

                    if !failure.isEmpty {
                        Text(failure).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(Color.red)
                    }

                    if !finished.isEmpty {
                        Text(finished).font(.footnote).foregroundStyle(Color.green)
                    }
                }
            }

            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showAdvanced.toggle() }
            } label: {
                HStack {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.shared.c1)
                    Text("Advanced").font(.headline)
                    Spacer()
                    Image(systemName: showAdvanced ? "chevron.up" : "chevron.right").foregroundStyle(.secondary)
                }
                .padding(18)
            }
            .buttonStyle(.plain)
            .glassButton(26)

            if showAdvanced {
                SignView()
            }
        }
        .sheet(isPresented: $showGuide) { StartGuideView() }
    }

    // MARK: header

    var heading: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(sunGradient)
                Image(systemName: "sun.max.fill").font(.system(size: 40)).foregroundStyle(.white)
            }
            .frame(width: 82, height: 82)
            .shadow(color: Theme.shared.c1.opacity(0.45), radius: 18)

            Text("RojLoad").font(.largeTitle.bold())

            HStack(spacing: 6) {
                Circle().fill(vpn.on ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text("\(UIDevice.current.name) · iOS \(UIDevice.current.systemVersion)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    @ViewBuilder
    func icon(_ state: StepState) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .running:
            ProgressView()
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Color.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.red)
        }
    }

    // MARK: running the steps

    func set(_ index: Int, _ state: StepState) {
        guard steps.indices.contains(index) else { return }
        steps[index].state = state
    }

    @MainActor
    func run(_ index: Int, _ work: () async throws -> Void) async throws {
        try Task.checkCancellation()
        set(index, .running)

        do {
            try await work()
            try Task.checkCancellation()
            set(index, .done)
        } catch {
            set(index, .failed)
            throw error
        }
    }

    func start() {
        guard !running else { return }

        running = true
        failure = ""
        finished = ""
        steps = titles.enumerated().map { Step(id: $0.offset, title: $0.element, state: .waiting) }

        worker = Task { @MainActor in
            do {
                try await run(0) {
                    guard VPNMonitor.check() else {
                        throw AppleError.msg("LocalDevVPN is not running. Turn it on, then try again.")
                    }
                }

                try await run(1) {
                    try PairingInfo.requireLockdown(apple.pairingURL.path)
                }

                try await run(2) {
                    do {
                        let id = try await Lockdown.uniqueDeviceID()
                        if apple.udid.isEmpty { apple.setUDID(id) }
                    } catch {
                        throw AppleError.msg("Cannot reach this device through LocalDevVPN. \(error.localizedDescription)")
                    }
                }

                try await run(3) {
                    guard apple.isLoggedIn else {
                        throw AppleError.msg("Sign in with your Apple ID first (button at the top right).")
                    }

                    await apple.testLogin()

                    guard apple.status.hasPrefix("Signed in") else {
                        throw AppleError.msg(apple.status)
                    }
                }

                var ipa: URL?
                try await run(4) {
                    ipa = try await downloadApp()
                }

                var signed: URL?
                try await run(5) {
                    guard let ipa else { throw AppleError.msg("The download is missing.") }

                    if !apple.hasP12 {
                        await apple.ensureCertificate(force: false)

                        guard apple.hasP12 else {
                            throw AppleError.msg(apple.status)
                        }
                    }

                    signed = try await signIPAWithAppleID(ipa)
                }

                try await run(6) {
                    guard let signed else { throw AppleError.msg("The signed file is missing.") }
                    try await Installer.install(ipa: signed)
                }

                try await run(7) { }

                finished = "Done. Look for \(choice.rawValue) on your Home Screen."

            } catch is CancellationError {
                failure = "Cancelled."
            } catch {
                failure = error.localizedDescription
            }

            running = false
        }
    }

    // MARK: download from GitHub

    func downloadApp() async throws -> URL {
        guard let api = URL(string: "https://api.github.com/repos/\(choice.repo)/releases/latest") else {
            throw AppleError.msg("Bad download address.")
        }

        let (data, _) = try await URLSession.shared.data(from: api)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]],
              let asset = assets.first(where: { ($0["name"] as? String ?? "").hasSuffix(".ipa") }),
              let link = asset["browser_download_url"] as? String,
              let url = URL(string: link) else {
            throw AppleError.msg("No IPA was found for \(choice.rawValue).")
        }

        let (tmp, _) = try await URLSession.shared.download(from: url)

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(url.lastPathComponent)

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)

        return destination
    }
}
