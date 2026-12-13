import Foundation

/// Anisette servers + automatic choice of the one that works for this device.
/// The list is SideStore's official list (github.com/SideStore/anisette-servers).
/// This file only needs Foundation and does not touch any other file.
enum AnisettePool {
    struct Server { let name: String; let url: String }

    // "SideStore (New)" gives a Mac identity. GitHub issues from Sep-Nov 2026 say the older
    // ani.sidestore.* servers still report an Xcode identity that Apple blocks, so the new one goes first.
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
        // Apple refused this one from 2026-11-05 (SideStore/anisette-servers issue #31), so it is tried last.
        Server(name: "jkcoxson (Mac)", url: "https://mac-ani.jkcoxson.com")
    ]

    struct Probe { let url: String; let ok: Bool; let note: String }

    /// Cheap test: does the server answer with the anisette headers? (It cannot know if Apple will accept them.)
    static func probe(_ url: String, timeout: TimeInterval = 6) async -> Probe {
        guard let u = URL(string: url), u.scheme == "https" || u.scheme == "http" else {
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
                  j["X-Apple-I-MD"] != nil, j["X-Apple-I-MD-M"] != nil else {
                return Probe(url: url, ok: false, note: "not anisette JSON")
            }
            return Probe(url: url, ok: true, note: "ok")
        } catch {
            return Probe(url: url, ok: false, note: error.localizedDescription)
        }
    }

    private static var cache: (date: Date, urls: [String])?

    /// The server you picked first, then the official list. Servers that answer come before servers that do not.
    static func candidates() async -> [String] {
        if let c = cache, Date().timeIntervalSince(c.date) < 600 { return c.urls }
        let saved = (UserDefaults.standard.string(forKey: "anisetteURL") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = []
        if !saved.isEmpty, saved.lowercased() != "auto" { order.append(saved) }
        for s in servers where !order.contains(s.url) { order.append(s.url) }

        var results: [Probe] = []
        await withTaskGroup(of: Probe.self) { group in
            for u in order { group.addTask { await AnisettePool.probe(u) } }
            for await p in group { results.append(p) }
        }
        let good = order.filter { u in results.contains(where: { $0.url == u && $0.ok }) }
        let bad = order.filter { !good.contains($0) }
        let all = good + bad
        cache = (Date(), all)
        return all
    }

    /// Remember the server that worked (the Apple ID screen shows it as the chosen server).
    static func remember(_ url: String) {
        UserDefaults.standard.set(url, forKey: "anisetteURL")
        cache = nil
    }

    /// Apple said the Apple ID information is wrong (-20970 / -20101).
    static func isAccountError(_ e: Error) -> Bool {
        let m = e.localizedDescription.lowercased()
        return m.contains("-20970") || m.contains("-20101") || m.contains("entered incorrectly")
    }

    /// The server or the identity it gave was the problem, so another server may work.
    static func isAnisetteError(_ e: Error) -> Bool {
        let m = e.localizedDescription.lowercased()
        if m.contains("anisette") { return true }
        for code in ["-80043", "-80044", "-80045", "-80046", "(3020)", "(3021)", "503", "429",
                     "timed out", "could not connect", "network connection", "cannot be completed at this time"] {
            if m.contains(code) { return true }
        }
        return false
    }
}
