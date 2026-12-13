
import Foundation

/// Anisette servers — manual selection only.
/// No automatic server selection and no fallback.
enum AnisettePool {

    struct Server {
        let name: String
        let url: String
    }

    static let servers: [Server] = [
        Server(name: "SideStore (New, Mac)", url: "https://new.ani.sidestore.io"),
        Server(name: "SideStore", url: "https://ani.sidestore.io"),
        Server(name: "SideStore (.app)", url: "https://ani.sidestore.app"),
        Server(name: "SideStore (.zip)", url: "https://ani.sidestore.zip"),
        Server(name: "SideStore (.xyz)", url: "https://ani.846969.xyz"),
        Server(name: "jkcoxson", url: "https://ani.jkcoxson.com"),
        Server(name: "SideStore (Windows)", url: "https://win.ani.sidestore.io"),
        Server(name: "ani.npeg.us", url: "https://ani.npeg.us"),
        Server(name: "Macley / WE. Studio", url: "https://anisette.wedotstud.io"),
        Server(name: "ani.xu30.top", url: "https://ani.xu30.top"),
        Server(name: "ani.owoellen.rocks", url: "https://ani.owoellen.rocks"),
        Server(name: "iDH Server", url: "https://ani.idevicehacked.com"),
        Server(name: "ani.neoarz.com", url: "https://ani.neoarz.com"),
        Server(name: "Jayden's Server", url: "https://ani.jaydenha.uk"),
        Server(name: "crystall1nedev", url: "https://anisette.crystall1ne.dev"),
        Server(name: "ani.sjwon0368", url: "https://ani.sjwon0368.dpdns.org"),
        Server(name: "ani.uwucloud.fun", url: "https://ani.uwucloud.fun"),
        Server(name: "jkcoxson (Mac)", url: "https://mac-ani.jkcoxson.com")
    ]

    struct Probe {
        let url: String
        let ok: Bool
        let note: String
    }

    // MARK: - Current manually selected server

    static var selectedServer: String? {
        let value = (UserDefaults.standard.string(forKey: "anisetteURL") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !value.isEmpty,
              value.lowercased() != "auto",
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }

        return value
    }

    // MARK: - Manual server test

    static func probe(
        _ url: String,
        timeout: TimeInterval = 6
    ) async -> Probe {

        guard let u = URL(string: url),
              let scheme = u.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              u.host != nil else {
            return Probe(url: url, ok: false, note: "Invalid URL")
        }

        var request = URLRequest(url: u)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let http = response as? HTTPURLResponse,
               http.statusCode != 200 {
                return Probe(
                    url: url,
                    ok: false,
                    note: "HTTP \(http.statusCode)"
                )
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["X-Apple-I-MD"] != nil,
                  json["X-Apple-I-MD-M"] != nil else {
                return Probe(
                    url: url,
                    ok: false,
                    note: "Not anisette JSON"
                )
            }

            return Probe(url: url, ok: true, note: "OK")

        } catch {
            return Probe(
                url: url,
                ok: false,
                note: error.localizedDescription
            )
        }
    }

    // MARK: - Manual candidates only

    /// Returns only the server selected by the user.
    /// Never tests or switches to another server automatically.
    static func candidates() async -> [String] {
        guard let selected = selectedServer else {
            return []
        }

        return [selected]
    }

    // MARK: - Save selection

    /// Saves exactly the server selected by the user.
    static func remember(_ url: String) {
        let cleaned = url.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let parsed = URL(string: cleaned),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              parsed.host != nil else {
            return
        }

        UserDefaults.standard.set(cleaned, forKey: "anisetteURL")
    }

    // MARK: - Clear selection

    static func clearSelection() {
        UserDefaults.standard.removeObject(forKey: "anisetteURL")
    }

    // MARK: - Error detection

    static func isAccountError(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()

        return message.contains("-20970")
            || message.contains("-20101")
            || message.contains("entered incorrectly")
    }

    static func isAnisetteError(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()

        if message.contains("anisette") {
            return true
        }

        let codes = [
            "-80043",
            "-80044",
            "-80045",
            "-80046",
            "(3020)",
            "(3021)",
            "503",
            "429",
            "timed out",
            "could not connect",
            "network connection",
            "cannot be completed at this time"
        ]

        return codes.contains { message.contains($0) }
    }
}
