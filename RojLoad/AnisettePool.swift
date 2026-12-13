
import Foundation

/// Anisette servers. The user chooses the server manually.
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

    /// Manual server test.
    static func probe(_ url: String, timeout: TimeInterval = 6) async -> Probe {
        guard let u = URL(string: url),
              u.scheme == "https" || u.scheme == "http" else {
            return Probe(url: url, ok: false, note: "bad URL")
        }

        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (d, resp) = try await URLSession.shared.data(for: req)

            if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                return Probe(url: url, ok: false, note: "HTTP \(h.statusCode)")
            }

            guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  j["X-Apple-I-MD"] != nil,
                  j["X-Apple-I-MD-M"] != nil else {
                return Probe(url: url, ok: false, note: "not anisette JSON")
            }

            return Probe(url: url, ok: true, note: "ok")
        } catch {
            return Probe(url: url, ok: false, note: error.localizedDescription)
        }
    }

    /// Returns ONLY the server manually selected by the user.
    /// No automatic server selection and no fallback to other servers.
    static func candidates() async -> [String] {
        let saved = (UserDefaults.standard.string(forKey: "anisetteURL") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !saved.isEmpty, saved.lowercased() != "auto" else {
            return []
        }

        return [saved]
    }

    /// Save the exact server selected by the user.
    static func remember(_ url: String) {
        UserDefaults.standard.set(
            url.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: "anisetteURL"
        )
    }

    /// Apple said the Apple ID information is wrong (-20970 / -20101).
    static func isAccountError(_ e: Error) -> Bool {
        let m = e.localizedDescription.lowercased()
        return m.contains("-20970")
            || m.contains("-20101")
            || m.contains("entered incorrectly")
    }

    /// Anisette server or identity error.
    static func isAnisetteError(_ e: Error) -> Bool {
        let m = e.localizedDescription.lowercased()

        if m.contains("anisette") {
            return true
        }

        for code in [
            "-80043", "-80044", "-80045", "-80046",
            "(3020)", "(3021)", "503", "429",
            "timed out", "could not connect",
            "network connection",
            "cannot be completed at this time"
        ] {
            if m.contains(code) {
                return true
            }
        }

        return false
    }
}
