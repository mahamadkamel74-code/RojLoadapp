// AppleService.swift
// The ONLY file that imports AltSign (SideStore/AltSign).
// Written against the AltSign API as I know it from the original project.
// The SideStore fork was reworked, so if the build reports "has no member" errors,
// they will all be in this file and are quick to fix: send me the error log.

import Foundation
import Security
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

    init() {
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
        guard let url = URL(string: s) else { throw AppleError.msg("Bad anisette server URL") }
        let (d, _) = try await URLSession.shared.data(from: url)
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: String],
              let md = j["X-Apple-I-MD"], let mdm = j["X-Apple-I-MD-M"] else {
            throw AppleError.msg("Anisette server gave an unexpected answer")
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
    func signIn(appleID: String, password: String) async {
        busy = true; status = "Signing in…"
        defer { busy = false }
        do {
            let anisette = try await fetchAnisette()
            let pair: (ALTAccount, ALTAppleAPISession) = try await withCheckedThrowingContinuation { cont in
                ALTAppleAPI.shared.authenticate(appleID: appleID, password: password, anisetteData: anisette,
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
            session = pair.1; team = t
            teamName = t.name; self.appleID = appleID
            UserDefaults.standard.set(appleID, forKey: "appleID")
            Keychain.set("applePassword", password)   // used later for background refresh
            isLoggedIn = true; status = "Signed in"
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    func signOut() {
        session = nil; team = nil; isLoggedIn = false; teamName = ""
        Keychain.delete("applePassword"); status = "Signed out"
    }

    // MARK: certificates
    private func revoke(_ c: ALTCertificate) async throws {
        guard let team, let session else { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            ALTAppleAPI.shared.revoke(c, for: team, session: session) { ok, error in
                if ok { cont.resume() } else { cont.resume(throwing: error ?? AppleError.msg("Revoke failed")) }
            }
        }
    }

    func ensureCertificate(force: Bool) async {
        guard let team, let session else { status = "Sign in first"; return }
        busy = true; status = "Checking certificates…"
        defer { busy = false }
        do {
            let remote: [ALTCertificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            let mine = remote.filter { ($0.machineName ?? "").hasPrefix("RojLoad") }
            let saved = UserDefaults.standard.string(forKey: "certSerial")
            if !force, hasP12, let saved, mine.contains(where: { $0.serialNumber == saved }) {
                certInfo = "Certificate is valid"; status = "Certificate already exists"; return
            }
            status = "Creating certificate…"
            for c in mine { try await revoke(c) }
            let name = "RojLoad " + String(UUID().uuidString.prefix(6))
            let cert: ALTCertificate = try await call {
                ALTAppleAPI.shared.addCertificate(machineName: name, to: team, session: session, completionHandler: $0)
            }
            let pw = String(UUID().uuidString.prefix(12))
            guard let data = cert.encryptedP12Data(withPassword: pw) else { throw AppleError.msg("Could not export the p12") }
            try data.write(to: p12URL, options: .atomic)
            Keychain.set("p12pw", pw)
            UserDefaults.standard.set(cert.serialNumber, forKey: "certSerial")
            hasP12 = true; certInfo = "Certificate created"; status = "Done"
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    func revokeSaved() async {
        guard let team, let session else { status = "Sign in first"; return }
        busy = true; defer { busy = false }
        do {
            let remote: [ALTCertificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
            }
            for c in remote where (c.machineName ?? "").hasPrefix("RojLoad") { try await revoke(c) }
            try? FileManager.default.removeItem(at: p12URL)
            UserDefaults.standard.removeObject(forKey: "certSerial")
            Keychain.delete("p12pw")
            hasP12 = false; certInfo = ""; status = "Certificate revoked"
        } catch { status = "Error: \(error.localizedDescription)" }
    }

    // MARK: pairing file (needed for the device UDID, later for JIT)
    func importPairing(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = plist["UDID"] as? String else { throw AppleError.msg("No UDID found in this file") }
            try data.write(to: pairingURL, options: .atomic)
            UserDefaults.standard.set(id, forKey: "udid"); udid = id
            status = "Pairing file imported"
        } catch { status = "Error: \(error.localizedDescription)" }
    }
}
