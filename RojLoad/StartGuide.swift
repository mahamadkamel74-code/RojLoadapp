import SwiftUI

/// A guide for people who are new: what to do, in order, with live status, and what to do when something goes wrong.
struct StartGuideView: View {
    @ObservedObject var apple = AppleService.shared
    @ObservedObject var vpn = VPNMonitor.shared
    @ObservedObject var pairing = PairingManager.shared

    var pairingKind: PairingKind {
        let lockdown = PairingInfo.kind(at: apple.pairingURL)
        if lockdown != .missing { return lockdown }
        return pairing.hasFile ? .remote : .missing
    }

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "Start guide")

                    Text("Follow these steps once. Each one turns green when it is done.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GlassCard {
                        item("Install LocalDevVPN and turn it on",
                             "LocalDevVPN lets RojLoad talk to this device. Get it from the App Store, then switch it on. RojLoad shows a green VPN dot at the top when it works.",
                             done: vpn.on)

                        item("Turn on Developer Mode",
                             "Settings > Privacy & Security > Developer Mode. Your device restarts once. RojLoad cannot check this step for you.",
                             done: false, manual: true)

                        item("Sign in with your Apple ID",
                             "Tap the button at the top right. A free Apple ID is enough. Your password only goes to Apple and is stored in this device's Keychain.",
                             done: apple.isLoggedIn)

                        item("Pair this device",
                             "Pairing is the device's permission for RojLoad to install apps. Open Tools > Pairing and choose “Pair this device” (iOS 27), or import a pairing file.",
                             done: pairingKind != .missing)

                        item("Certificate",
                             "RojLoad makes your free signing certificate by itself the first time you install. Nothing to do here.",
                             done: apple.hasP12)

                        item("Install an app",
                             "Open the Install tab, pick an app and tap Install. Apps from a free Apple ID last 7 days, then sign them again.",
                             done: !SignedStore.shared.items.isEmpty)
                    }

                    GlassCard {
                        Text("What each part does").font(.footnote).foregroundStyle(.secondary)
                        explain("Install", "Downloads an app, signs it with your Apple ID and installs it, step by step.")
                        explain("My apps", "The apps you signed. Install them again, save them to Files, or delete them.")
                        explain("Tools > Pairing", "Gives RojLoad permission to talk to this device.")
                        explain("Tools > JIT", "Turns on JIT for apps that need it (emulators and some games), with StikDebug.")
                        explain("Tools > Certificates", "Create, import, export or revoke your signing certificate.")
                        explain("Tools > Sideloaded apps", "Lists the apps on this device. Enable JIT or uninstall.")
                        explain("Tools > Sources", "Add an app source (AltStore format) and download apps from it.")
                    }

                    GlassCard {
                        Text("If something goes wrong").font(.footnote).foregroundStyle(.secondary)

                        fix("Signing in to Apple fails",
                            "RojLoad already tries three times by itself. If it still fails, open the Anisette screen (top right > Anisette) and pick another server or another Mac model, then try again. Check that you typed the 2-factor code.")

                        fix("“Cannot read the pairing file”",
                            "The file is the wrong kind. Open Tools > Pairing > Check file. A file with the key HostPrivateKey is the classic kind. A file with private_key is the iOS 27 kind (RPPairing).")

                        fix("“LocalDevVPN is not running”",
                            "Open LocalDevVPN, turn it on, and come back. The VPN dot at the top of RojLoad must be green.")

                        fix("Create certificate failed",
                            "Try again after a minute. Then change the Anisette server. Or import a certificate (.p12) of the same Apple ID in Tools > Certificates.")

                        fix("LiveContainer says “Please provide an IPA file to install”",
                            "That message comes from LiveContainer, not from RojLoad. RojLoad cannot hand a file to the app it runs inside. In My apps tap Save to Files, then add the file from LiveContainer with its + button.")

                        fix("The app stopped opening after 7 days",
                            "That is how free Apple IDs work. Sign the app again from the Install tab.")
                    }
                }.padding(20)
            }
        }
    }

    func item(_ title: String, _ detail: String, done: Bool, manual: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : (manual ? "hand.point.right.fill" : "circle.dashed"))
                .font(.title3)
                .foregroundStyle(done ? Color.green : (manual ? Theme.shared.c1 : Color.secondary))
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    func explain(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    func fix(_ problem: String, _ answer: String) -> some View {
        DisclosureGroup {
            Text(answer).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Text(problem).font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 4)
    }
}
