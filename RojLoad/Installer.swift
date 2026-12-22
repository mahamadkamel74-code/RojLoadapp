import Foundation

/// Installs a signed IPA on this device, using the pairing file and LocalDevVPN.
enum Installer {
    static let deviceHost = "10.7.0.1"

    static func install(ipa: URL) async throws {
        let pairing = await AppleService.shared.pairingURL

        guard FileManager.default.fileExists(atPath: pairing.path) else {
            throw AppleError.msg("No pairing file. Import it in Tools > Device first.")
        }

        try PairingInfo.requireLockdown(pairing.path)

        guard FileManager.default.fileExists(atPath: ipa.path) else {
            throw AppleError.msg("The signed IPA file was not found.")
        }

        guard VPNMonitor.check() else {
            throw AppleError.msg("LocalDevVPN is not running. Turn it on and try again.")
        }

        let result: (code: Int32, message: String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var buffer = [CChar](repeating: 0, count: 1024)

                let code = rj_install(
                    pairing.path,
                    ipa.path,
                    deviceHost,
                    &buffer,
                    buffer.count
                )

                continuation.resume(returning: (code, String(cString: buffer)))
            }
        }

        guard result.code == 0 else {
            throw AppleError.msg(
                result.message.isEmpty
                ? "Install failed (code \(result.code))."
                : result.message
            )
        }
    }
}
