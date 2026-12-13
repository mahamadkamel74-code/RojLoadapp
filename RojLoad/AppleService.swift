// AppleService.swift
// The ONLY file that imports AltSign (SideStore/AltSign).
// Written against the AltSign API as I know it from the original project.
// The SideStore fork was reworked, so if the build reports "has no member" errors,
// they will all be in this file and are quick to fix: send me the error log.

import Foundation
import Security
import UIKit
import Compression
import SwiftUI
import AltSign

enum AppleError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let s) = self { return s }; return nil }
}

enum Keychain {
    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.rojload.app",
         kSecAttrAccount as String: key]
    }
    static func set(_ key: String, _ value: String) {
        SecItemDelete(base(key) as CFDictionary)
        var q = base(key); q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String) { SecItemDelete(base(key) as CFDictionary) }
}

// Reads CFBundleIdentifier / name from Payload/*.app/Info.plist inside an .ipa (no unzip needed)
struct IPAInfo {
    let bundleID: String
    let name: String

    static func read(_ url: URL) throws -> IPAInfo {
        let bad = AppleError.msg("Could not read this IPA")
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        guard d.count > 22 else { throw bad }
        var e = d.count - 22
        while e >= 0 && u32(e) != 0x06054b50 { e -= 1 }
        guard e >= 0 else { throw bad }
        var p = u32(e + 16)
        for _ in 0..<u16(e + 10) {
            guard p + 46 <= d.count, u32(p) == 0x02014b50 else { break }
            let method = u16(p + 10), csize = u32(p + 20), usize = u32(p + 24)
            let nlen = u16(p + 28), xlen = u16(p + 30), clen = u16(p + 32), lho = u32(p + 42)
            let name = String(decoding: d[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + xlen + clen
            let parts = name.split(separator: "/")
            guard parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app"), parts[2] == "Info.plist" else { continue }
            let start = lho + 30 + u16(lho + 26) + u16(lho + 28)
            guard start + csize <= d.count else { throw bad }
            let raw = d.subdata(in: start..<(start + csize))
            var plistData = raw
            if method == 8 {
                var out = [UInt8](repeating: 0, count: usize)
                let n = raw.withUnsafeBytes { src in
                    compression_decode_buffer(&out, usize, src.bindMemory(to: UInt8.self).baseAddress!, csize, nil, COMPRESSION_ZLIB)
                }
                guard n == usize else { throw bad }
                plistData = Data(out)
            } else if method != 0 { throw bad }
            guard let pl = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  let id = pl["CFBundleIdentifier"] as? String else { throw bad }
            let nm = (pl["CFBundleDisplayName"] as? String) ?? (pl["CFBundleName"] as? String) ?? id
            return IPAInfo(bundleID: id, name: nm)
        }
        throw bad
    }
}

struct CertRow: Identifiable {
    let id: String        // serial number
    let title: String
    let isMine: Bool      // the one RojLoad is using now
}

struct TeamDevice: Identifiable {
    let id: String      // UDID
    let name: String
}

struct SigningBundle {
    let name: String
    let p12: URL
    let password: String
    let profile: URL
    let bundleID: String
}

@MainActor
final class AppleService: ObservableObject {
    static let shared = AppleService()

    @Published var isLoggedIn = false
    @Published var appleID = UserDefaults.standard.string(forKey: "appleID") ?? ""
    @Published var teamName = ""
    @Published var certInfo = ""
    @Published var hasP12 = false
    @Published var udid = UserDefaults.standard.string(forKey: "udid") ?? ""
    @Published var busy = false
    @Published var teamDevices: [TeamDevice] = []
    @Published var certRows: [CertRow] = []
    @Published var status = ""

    // 2FA prompt state
    @Published var askCode = false
    @Published var codeInput = ""
    private var codeCont: CheckedContinuation<String?, Never>?

    private var session: ALTAppleAPISession?
    private var team: ALTTeam?

    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    var p12URL: URL { docs.appendingPathComponent("RojLoad-Certificate.p12") }
    var pairingURL: URL { docs.appendingPathComponent("pairing.plist") }
    var p12Password: String { Keychain.get("p12pw") ?? "" }

    private var lastAuth: Date?

    init() {
        isLoggedIn = Keychain.get("applePassword") != nil && !appleID.isEmpty
        teamName = UserDefaults.standard.string(forKey: "teamName") ?? ""
        hasP12 = FileManager.default.fileExists(atPath: p12URL.path)
        if hasP12 { certInfo = "Saved certificate found" }
    }

    // MARK: 2FA
    private func requestCode() async -> String? {
        await withCheckedContinuation { c in
            codeInput = ""; codeCont = c; askCode = true
        }
    }
    func submitCode() { codeCont?.resume(returning: codeInput); codeCont = nil }
    func cancelCode() { codeCont?.resume(returning: nil); codeCont = nil }

    // MARK: anisette server (you choose it, RojLoad never switches it by itself)
    static let defaultAnisette = "https://ani.sidestore.io"
    // From SideStore's official anisette-servers list (github.com/SideStore/anisette-servers)
    static let presetServers: [(name: String, url: String)] = [
        ("SideStore", "https://ani.sidestore.io"),
        ("SideStore (new, Mac anisette)", "https://new.ani.sidestore.io"),
        ("SideStore (.app)", "https://ani.sidestore.app"),
        ("SideStore (.zip)", "https://ani.sidestore.zip"),
        ("SideStore (.xyz)", "https://ani.846969.xyz"),
        ("SideStore (Windows)", "https://win.ani.sidestore.io"),
        ("jkcoxson", "https://ani.jkcoxson.com"),
        ("nythepegasus", "https://ani.npeg.us"),
        ("Macley / WE. Studio", "https://anisette.wedotstud.io"),
        ("SteX", "https://ani.xu30.top"),
        ("owoellen", "https://ani.owoellen.rocks"),
        ("iDH Server", "https://ani.idevicehacked.com"),
        ("neoarz", "https://ani.neoarz.com"),
        ("Jayden", "https://ani.jaydenha.uk"),
        ("crystall1nedev", "https://anisette.crystall1ne.dev"),
        ("sjwon0368", "https://ani.sjwon0368.dpdns.org"),
        ("uwucloud", "https://ani.uwucloud.fun")
    ]

    // MARK: Mac model (the "client info" Apple sees together with the anisette data)
    static let macModels = [
        "MacBookPro11,5", "MacBookPro13,2", "MacBookPro14,1", "MacBookPro15,1", "MacBookPro16,1",
        "MacBookPro17,1", "MacBookPro18,3", "MacBookAir8,1", "MacBookAir9,1", "MacBookAir10,1",
        "iMac20,1", "iMac21,1", "Macmini8,1", "Macmini9,1", "MacPro7,1"
    ]

    /// The server's own client info is used, unless you set a Mac model or a full client info in the settings.
    static func clientInfo(_ fromServer: String) -> String {
        let d = UserDefaults.standard
        let full = (d.string(forKey: "clientInfoOverride") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !full.isEmpty { return full }
        let model = (d.string(forKey: "macModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty { return fromServer }
        if fromServer.hasPrefix("<"), let end = fromServer.firstIndex(of: ">") {
            return "<\(model)>" + String(fromServer[fromServer.index(after: end)...])
        }
        return "<\(model)> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"
    }

    @Published var anisetteStatus = ""

    func testAnisette(_ text: String) async {
        anisetteStatus = "Testing…"
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" || url.scheme == "http" else { anisetteStatus = "Invalid URL"; return }
        do {
            let (d, _) = try await URLSession.shared.data(from: url)
            if let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], j["X-Apple-I-MD"] != nil {
                anisetteStatus = "Server works"
            } else { anisetteStatus = "Server answered, but not in the format RojLoad expects" }
        } catch { anisetteStatus = "Cannot reach server: \(error.localizedDescription)" }
    }

    // MARK: helpers
    private func call<T>(_ body: (@escaping (T?, Error?) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            body { value, error in
                if let value { cont.resume(returning: value) }
                else { cont.resume(throwing: error ?? AppleError.msg("Empty response from Apple")) }
            }
        }
    }

    private func fetchAnisette() async throws -> ALTAnisetteData {
        let s = (UserDefaults.standard.string(forKey: "anisetteURL") ?? AppleService.defaultAnisette)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s) else { throw AppleError.msg("Bad anisette server URL: \(s)") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let d: Data, resp: URLResponse
        do { (d, resp) = try await URLSession.shared.data(for: req) }
        catch { throw AppleError.msg("Cannot reach the anisette server \(s): \(error.localizedDescription). Try another server (Apple ID screen > Anisette server).") }
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw AppleError.msg("Anisette server \(s) answered HTTP \(h.statusCode). Try another server.")
        }
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let md = j["X-Apple-I-MD"], let mdm = j["X-Apple-I-MD-M"] else {
            throw AppleError.msg("Anisette server \(s) did not give the data RojLoad needs. Try another server.")
        }
        let date = ISO8601DateFormatter().date(from: j["X-Apple-I-Client-Time"] ?? "") ?? Date()
        return ALTAnisetteData(machineID: mdm,
                               oneTimePassword: md,
                               localUserID: j["X-Apple-I-MD-LU"] ?? "",
                               routingInfo: UInt64(j["X-Apple-I-MD-RINFO"] ?? "0") ?? 0,
                               deviceUniqueIdentifier: j["X-Mme-Device-Id"] ?? "",
                               deviceSerialNumber: j["X-Apple-I-SRL-NO"] ?? "0",
                               deviceDescription: AppleService.clientInfo(j["X-MMe-Client-Info"] ?? ""),
                               date: date,
                               locale: .current,
                               timeZone: .current)
    }

    // MARK: sign in / out
    /// Full login (anisette -> Apple -> team) with the server you chose. Asks for the 2FA code when Apple wants one.
    private func authenticate(appleID: String, password: String) async throws {
        status = "Contacting anisette server…"
        let anisette = try await fetchAnisette()
        status = "Contacting Apple…"
        let pair: (ALTAccount, ALTAppleAPISession) = try await withCheckedThrowingContinuation { cont in
            ALTAppleAPI.shared.authenticate(appleID: appleID, password: password, anisetteData: anisette,
                xcodeVersion: "11.2 (11B41)",
                verificationHandler: { [weak self] completion in
                    Task { @MainActor in completion(await self?.requestCode()) }
                },
                completionHandler: { account, session, error in
                    if let account, let session { cont.resume(returning: (account, session)) }
                    else { cont.resume(throwing: error ?? AppleError.msg("Sign in failed")) }
                })
        }
        let teams: [ALTTeam] = try await call {
            ALTAppleAPI.shared.fetchTeams(for: pair.0, session: pair.1, completionHandler: $0)
        }
        guard let t = teams.first else { throw AppleError.msg("This Apple ID has no developer team") }
        session = pair.1; team = t; lastAuth = Date()
        teamName = t.name
        UserDefaults.standard.set(t.name, forKey: "teamName")
    }

    /// Apple sessions go stale quickly ("Your session has expired"), so log in again before every job.
    private func freshSession() async throws {
        if let last = lastAuth, session != nil, Date().timeIntervalSince(last) < 30 { return }
        guard let pw = Keychain.get("applePassword"), !appleID.isEmpty else {
            isLoggedIn = false
            throw AppleError.msg("Sign in with your Apple ID first")
        }
        try await authenticate(appleID: appleID, password: pw)
    }

    private var lastTry: (id: String, pw: String)?

    static func looksLikeLoginProblem(_ e: Error) -> Bool {
        let m = e.localizedDescription.lowercased()
        for k in ["anisette", "-20970", "-20101", "entered incorrectly", "-80043", "-80044", "-80045", "-80046",
                  "cannot be completed at this time"] where m.contains(k) { return true }
        return false
    }

    func signIn(appleID: String, password: String) async {
        busy = true; status = "Signing in…"
        lastTry = (appleID, password)      // only in memory, so you can retry after changing the server / Mac model
        defer { busy = false }
        do {
            try await authenticate(appleID: appleID, password: password)
            self.appleID = appleID
            UserDefaults.standard.set(appleID, forKey: "appleID")
            Keychain.set("applePassword", password)   // lets RojLoad log in again by itself
            isLoggedIn = true; status = "Signed in"
        } catch {
            status = "Error: \(error.localizedDescription)"
            if AppleService.looksLikeLoginProblem(error) { presentAnisetteSettings() }
        }
    }

    /// Tries to sign in again (after you changed the server or the Mac model).
    func testLogin() async {
        busy = true; status = "Trying to sign in…"
        defer { busy = false }
        do {
            lastAuth = nil; session = nil
            if Keychain.get("applePassword") == nil, let t = lastTry {
                try await authenticate(appleID: t.id, password: t.pw)
                self.appleID = t.id
                UserDefaults.standard.set(t.id, forKey: "appleID")
                Keychain.set("applePassword", t.pw)
                isLoggedIn = true
            } else {
                try await freshSession()
                isLoggedIn = true
            }
            status = "Signed in. This server and Mac model work."
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    /// Opens the anisette / Mac model settings on top of whatever is showing.
    func presentAnisetteSettings() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scene?.windows.first?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        if top is UIHostingController<AnisetteSettingsView> { return }
        let vc = UIHostingController(rootView: AnisetteSettingsView())
        vc.overrideUserInterfaceStyle = .dark
        vc.modalPresentationStyle = .pageSheet
        top.present(vc, animated: true)
    }

    func signOut() {
        session = nil; team = nil; lastAuth = nil; isLoggedIn = false; teamName = ""
        UserDefaults.standard.removeObject(forKey: "teamName")
        Keychain.delete("applePassword"); status = "Signed out"
    }

    // MARK: certificates
    private func revokeAll<C>(_ items: [C], _ op: (C, @escaping (Bool, Error?) -> Void) -> Void) async throws {
        for item in items {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                op(item) { ok, error in
                    if ok { cont.resume() } else { cont.resume(throwing: error ?? AppleError.msg("Revoke failed")) }
                }
            }
        }
    }

    func ensureCertificate(force: Bool) async {
        busy = true; status = "Checking certificates…"
        defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            let mine = remote.filter { ($0.machineName ?? "").hasPrefix("RojLoad") }
            let saved = UserDefaults.standard.string(forKey: "certSerial")
            if !force, hasP12, let saved, mine.contains(where: { $0.serialNumber == saved }) {
                certInfo = "Certificate is valid"; status = "Certificate already exists"; return
            }
            status = "Creating certificate…"
            try await revokeAll(mine) { c, done in
                ALTAppleAPI.shared.revoke(c, for: team, session: session, completionHandler: done)
            }
            let name = "RojLoad " + String(UUID().uuidString.prefix(6))
            let cert = try await call {
                ALTAppleAPI.shared.addCertificate(machineName: name, to: team, session: session, completionHandler: $0)
            }
            let pw = String(UUID().uuidString.prefix(12))
            let data = try cert.encryptedP12Data(password: pw)
            try data.write(to: p12URL, options: .atomic)
            Keychain.set("p12pw", pw)
            UserDefaults.standard.set(cert.serialNumber, forKey: "certSerial")
            hasP12 = true; certInfo = "Certificate created"; status = "Done"
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    func revokeSaved() async {
        busy = true; status = "Revoking…"; defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            let mine = remote.filter { ($0.machineName ?? "").hasPrefix("RojLoad") }
            try await revokeAll(mine) { c, done in
                ALTAppleAPI.shared.revoke(c, for: team, session: session, completionHandler: done)
            }
            try? FileManager.default.removeItem(at: p12URL)
            UserDefaults.standard.removeObject(forKey: "certSerial")
            Keychain.delete("p12pw")
            hasP12 = false; certInfo = ""; status = "Certificate revoked"
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    // MARK: UDID typed by hand (signing only needs this, not a pairing file)
    func setUDID(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let okChars = t.allSatisfy { $0.isHexDigit || $0 == "-" }
        guard okChars, t.count == 25 || t.count == 40 else {
            status = "This does not look like a UDID (25 or 40 characters)"; return
        }
        UserDefaults.standard.set(t, forKey: "udid"); udid = t
        status = "UDID saved"
    }

    // MARK: pairing file (the UDID is read from it)
    private static let udidRegex = try! NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40}")

    static func findUDID(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = udidRegex.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return nil }
        return String(text[r]).uppercased()
    }

    func importPairing(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try data.write(to: pairingURL, options: .atomic)
            var found: String?
            var keys = "none"
            if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                keys = plist.keys.sorted().joined(separator: ", ")
                // 1. a UDID key, 2. any text value that looks like a UDID
                found = (plist["UDID"] as? String) ?? (plist["UniqueDeviceID"] as? String)
                if found == nil {
                    for case let v as String in plist.values { if let u = AppleService.findUDID(in: v) { found = u; break } }
                }
            }
            // 3. the file name (pairing files are often called <UDID>.plist)
            if found == nil { found = AppleService.findUDID(in: url.deletingPathExtension().lastPathComponent) }
            if let id = found?.uppercased(), id.count == 25 || id.count == 40 {
                UserDefaults.standard.set(id, forKey: "udid"); udid = id
                status = "Pairing file imported. UDID: \(id)"
            } else {
                status = "Pairing file saved, but it has no UDID inside (it contains: \(keys)). Tap \"Detect UDID\" with LocalDevVPN on, or type the UDID."
            }
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    /// Asks the device itself (through LocalDevVPN) for its UDID.
    func detectUDID() async {
        busy = true; status = "Asking this device for its UDID…"
        defer { busy = false }
        do {
            let id = try await Lockdown.uniqueDeviceID()
            setUDID(id)
        } catch {
            status = "Could not read the UDID (\(error.localizedDescription)). Turn LocalDevVPN on and try again, or type the UDID."
        }
    }

    // MARK: UDID from the devices already registered on this Apple ID
    private func listTeamDevices(_ team: ALTTeam, _ session: ALTAppleAPISession) async throws -> [TeamDevice] {
        let devices: [ALTDevice] = try await call {
            ALTAppleAPI.shared.fetchDevices(for: team, types: .all, session: session, completionHandler: $0)
        }
        return devices.map { TeamDevice(id: $0.identifier, name: $0.name) }
    }

    /// Lists the devices on the Apple ID, so you can pick this one instead of importing a pairing file.
    func loadTeamDevices() async {
        busy = true; status = "Looking up the devices on your Apple ID…"
        defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            teamDevices = try await listTeamDevices(team, session)
            if teamDevices.isEmpty {
                status = "No device is registered on this Apple ID yet. Type the UDID by hand."
            } else if teamDevices.count == 1 {
                setUDID(teamDevices[0].id)
                status = "Found your device: \(teamDevices[0].name). UDID saved."
            } else {
                status = "Found \(teamDevices.count) devices. Tap yours."
            }
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    // MARK: everything needed to sign one IPA with the Apple ID certificate
    func prepareSigning(ipa: URL) async throws -> SigningBundle {
        busy = true; defer { busy = false }
        status = "Connecting to Apple…"
        try await freshSession()
        guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first (button at the top right)") }

        if udid.isEmpty {
            status = "Looking for your device on this Apple ID…"
            let known = try await listTeamDevices(team, session)
            teamDevices = known
            if known.count == 1 { setUDID(known[0].id) }
            else {
                throw AppleError.msg(known.isEmpty
                    ? "RojLoad does not know your device yet. Open Tools > Device and add the UDID."
                    : "More than one device is on this Apple ID. Open Tools > Device and tap yours.")
            }
        }

        status = "Reading IPA…"
        let info = try IPAInfo.read(ipa)

        status = "Preparing certificate…"
        await ensureCertificate(force: false)
        guard hasP12 else { throw AppleError.msg(status.replacingOccurrences(of: "Error: ", with: "")) }

        status = "Registering device…"
        let type: ALTDeviceType = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        let devices: [ALTDevice] = try await call {
            ALTAppleAPI.shared.fetchDevices(for: team, types: .all, session: session, completionHandler: $0)
        }
        let myUDID = udid
        if !devices.contains(where: { $0.identifier == myUDID }) {
            let name = UIDevice.current.name
            let _: ALTDevice = try await call {
                ALTAppleAPI.shared.registerDevice(name: name, identifier: myUDID, type: type, team: team, session: session, completionHandler: $0)
            }
        }

        // Free accounts need a unique bundle id, so the team id is added to the end
        let newID = info.bundleID + "." + team.identifier
        status = "Creating App ID…"
        let appIDs: [ALTAppID] = try await call {
            ALTAppleAPI.shared.fetchAppIDs(for: team, session: session, completionHandler: $0)
        }
        let appID: ALTAppID
        if let found = appIDs.first(where: { $0.bundleIdentifier == newID }) {
            appID = found
        } else {
            appID = try await call {
                ALTAppleAPI.shared.addAppID(withName: info.name, bundleIdentifier: newID, team: team, session: session, completionHandler: $0)
            }
        }

        status = "Downloading profile…"
        let profile: ALTProvisioningProfile = try await call {
            ALTAppleAPI.shared.fetchProvisioningProfile(for: appID, deviceType: type, team: team, session: session, completionHandler: $0)
        }
        let profURL = FileManager.default.temporaryDirectory.appendingPathComponent("RojLoad.mobileprovision")
        try profile.data.write(to: profURL, options: .atomic)
        return SigningBundle(name: info.name, p12: p12URL, password: p12Password, profile: profURL, bundleID: newID)
    }

    // MARK: all certificates on the Apple ID (used by the certificate picker)
    func listCertificates() async {
        busy = true; status = "Loading certificates…"
        defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            let saved = UserDefaults.standard.string(forKey: "certSerial")
            certRows = remote.map { c in
                let machine = (c.machineName ?? "")
                let tail = String(c.serialNumber.suffix(6))
                return CertRow(id: c.serialNumber,
                               title: machine.isEmpty ? "Certificate \(tail)" : "\(machine)  ·  \(tail)",
                               isMine: c.serialNumber == saved)
            }
            status = certRows.isEmpty ? "No certificates on this Apple ID." : "\(certRows.count) certificate(s) on this Apple ID."
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    func revokeCertificate(serial: String) async {
        busy = true; status = "Revoking…"
        defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            let target = remote.filter { $0.serialNumber == serial }
            try await revokeAll(target) { c, done in
                ALTAppleAPI.shared.revoke(c, for: team, session: session, completionHandler: done)
            }
            if serial == UserDefaults.standard.string(forKey: "certSerial") {
                try? FileManager.default.removeItem(at: p12URL)
                UserDefaults.standard.removeObject(forKey: "certSerial")
                Keychain.delete("p12pw")
                hasP12 = false; certInfo = ""
            }
            certRows.removeAll { $0.id == serial }
            status = "Certificate revoked."
        } catch { status = "Error: \(error.localizedDescription)" }
    }
}
