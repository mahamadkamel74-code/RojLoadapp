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
    let id: String
    let name: String
    let serial: String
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

    // MARK: anisette server (user can change it any time)
    static let defaultAnisette = "https://ani.sidestore.io"
    // From SideStore's official anisette-servers list (github.com/SideStore/anisette-servers)
    static let presetServers: [(name: String, url: String)] = [
        ("SideStore", "https://ani.sidestore.io"),
        ("SideStore (.app)", "https://ani.sidestore.app"),
        ("SideStore (.zip)", "https://ani.sidestore.zip"),
        ("SideStore (.xyz)", "https://ani.846969.xyz"),
        ("nythepegasus", "https://ani.npeg.us"),
        ("WE. Studio", "https://anisette.wedotstud.io"),
        ("SteX", "https://ani.xu30.top"),
        ("owoellen", "https://ani.owoellen.rocks"),
        ("iDH Server", "https://ani.idevicehacked.com"),
        ("Jayden", "https://ani.jaydenha.uk"),
        ("crystall1nedev", "https://anisette.crystall1ne.dev"),
        ("SideStore (new, Mac anisette)", "https://new.ani.sidestore.io")
    ]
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
                               deviceDescription: j["X-MMe-Client-Info"] ?? "",
                               date: date,
                               locale: .current,
                               timeZone: .current)
    }

    // MARK: sign in / out
    /// Full login (anisette -> Apple -> team). Asks for the 2FA code when Apple wants one.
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

    func signIn(appleID: String, password: String) async {
        busy = true; status = "Signing in…"
        defer { busy = false }
        do {
            try await authenticate(appleID: appleID, password: password)
            self.appleID = appleID
            UserDefaults.standard.set(appleID, forKey: "appleID")
            Keychain.set("applePassword", password)   // lets RojLoad log in again by itself
            isLoggedIn = true; status = "Signed in"
        } catch { status = "Error: \(error.localizedDescription)" }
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
        } catch {
            let m = error.localizedDescription
            if m.lowercased().contains("maximum number of certificates") {
                status = "Error: a free Apple ID can only have 2 certificates and both are in use. Choose one to revoke, or import the p12 exported from SideInstaller."
                presentCertPicker()
            } else { status = "Error: \(m)" }
        }
    }

    // MARK: certificate list + revoke (used by the certificate limit screen)
    func listCertificates() async -> [CertRow] {
        do {
            try await freshSession()
            guard let team, let session else { return [] }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            return remote.map { CertRow(id: $0.serialNumber, name: $0.machineName ?? "Unnamed certificate", serial: $0.serialNumber) }
        } catch { status = "Error: \(error.localizedDescription)"; return [] }
    }

    func revokeCertificate(serial: String) async -> Bool {
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let remote = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            guard let target = remote.first(where: { $0.serialNumber == serial }) else {
                throw AppleError.msg("This certificate was not found any more")
            }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                ALTAppleAPI.shared.revoke(target, for: team, session: session, completionHandler: { ok, error in
                    if ok { cont.resume() } else { cont.resume(throwing: error ?? AppleError.msg("Revoke failed")) }
                })
            }
            if UserDefaults.standard.string(forKey: "certSerial") == serial {
                try? FileManager.default.removeItem(at: p12URL)
                UserDefaults.standard.removeObject(forKey: "certSerial")
                Keychain.delete("p12pw")
                hasP12 = false; certInfo = ""
            }
            status = "Certificate revoked"
            return true
        } catch { status = "Error: \(error.localizedDescription)"; return false }
    }

    /// Opens the "certificate limit" screen on top of whatever is showing.
    func presentCertPicker() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene?.windows.first?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        if top is UIHostingController<CertificatePickerView> { return }
        let vc = UIHostingController(rootView: CertificatePickerView())
        vc.modalPresentationStyle = .pageSheet
        top.present(vc, animated: true)
    }

    /// Use a certificate you already have (for example the one exported from SideInstaller).
    func importP12(_ url: URL, password: String) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try data.write(to: p12URL, options: .atomic)
            Keychain.set("p12pw", password)
            UserDefaults.standard.removeObject(forKey: "certSerial")
            hasP12 = true; certInfo = "Imported certificate: \(url.lastPathComponent)"
            status = "Certificate imported"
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

    // MARK: Prepare Apple ID signing
    /// Certificate (created or imported) + device + App ID + provisioning profile, all from your Apple ID.
    func prepareSigning(ipa: URL) async throws -> SigningBundle {
        guard isLoggedIn else { throw AppleError.msg("Sign in with your Apple ID first") }
        guard !udid.isEmpty else { throw AppleError.msg("Add your device UDID first (Tools > Device)") }

        status = "Reading IPA…"
        let info = try IPAInfo.read(ipa)

        if !hasP12 || !FileManager.default.fileExists(atPath: p12URL.path) {
            await ensureCertificate(force: false)
        }
        guard hasP12, FileManager.default.fileExists(atPath: p12URL.path), !p12Password.isEmpty else {
            throw AppleError.msg(status.hasPrefix("Error") ? status : "The signing certificate is not ready. Open Certificates and create or import one first.")
        }

        status = "Contacting Apple…"
        try await freshSession()
        guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
        let type: ALTDeviceType = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone

        status = "Registering device…"
        let devices: [ALTDevice] = try await call {
            ALTAppleAPI.shared.fetchDevices(for: team, types: .all, session: session, completionHandler: $0)
        }
        let myUDID = udid
        if !devices.contains(where: { $0.identifier == myUDID }) {
            let devName = UIDevice.current.name
            let _: ALTDevice = try await call {
                ALTAppleAPI.shared.registerDevice(name: devName, identifier: myUDID, type: type, team: team, session: session, completionHandler: $0)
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
            } else if isLoggedIn {
                // 4. the devices that are already registered on your Apple ID
                status = "Pairing file saved. No UDID inside it, asking your Apple ID…"
                Task { await udidFromAppleAccount() }
            } else {
                status = "Pairing file saved, but it has no UDID inside (it contains: \(keys)). Sign in with your Apple ID and import again, tap \"Detect UDID\" with LocalDevVPN on, or type the UDID."
            }
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    /// Looks in the devices already registered on this Apple ID (SideStore / SideInstaller did that).
    func udidFromAppleAccount() async {
        busy = true; defer { busy = false }
        do {
            try await freshSession()
            guard let team, let session else { throw AppleError.msg("Sign in with your Apple ID first") }
            let devices: [ALTDevice] = try await call {
                ALTAppleAPI.shared.fetchDevices(for: team, types: .all, session: session, completionHandler: $0)
            }
            if devices.isEmpty {
                status = "No device is registered on this Apple ID yet. Tap \"Detect UDID\" or type the UDID."
                return
            }
            let word = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            let same = devices.filter { $0.name.lowercased().contains(word) }
            let pick = devices.count == 1 ? devices.first : (same.count == 1 ? same.first : nil)
            if let p = pick {
                setUDID(p.identifier)
                status = "UDID taken from your Apple ID device: \(p.name)"
            } else {
                let list = devices.map { "\($0.name): \($0.identifier)" }.joined(separator: "\n")
                status = "Several devices on this Apple ID. Type the right UDID:\n" + list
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
}
