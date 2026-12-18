import Foundation
import Security
import UIKit
import Compression
import SwiftUI
import AltSign

// MARK: - Errors

enum AppleError: LocalizedError {
    case msg(String)

    var errorDescription: String? {
        if case .msg(let message) = self {
            return message
        }
        return nil
    }
}

// MARK: - Keychain

enum Keychain {
    private static func base(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.rojload.app",
            kSecAttrAccount as String: key
        ]
    }

    @discardableResult
    static func set(_ key: String, _ value: String) -> Bool {
        delete(key)

        var query = base(key)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] =
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ key: String) -> String? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?

        guard SecItemCopyMatching(
            query as CFDictionary,
            &result
        ) == errSecSuccess,
        let data = result as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        SecItemDelete(base(key) as CFDictionary)
    }
}

// MARK: - IPA Information

struct IPAInfo {
    let bundleID: String
    let name: String

    static func read(_ url: URL) throws -> IPAInfo {
        let bad = AppleError.msg("Could not read this IPA.")

        let data = try Data(
            contentsOf: url,
            options: .mappedIfSafe
        )

        func u16(_ offset: Int) -> Int {
            guard offset >= 0, offset + 2 <= data.count else {
                return 0
            }

            return Int(data[offset]) |
                (Int(data[offset + 1]) << 8)
        }

        func u32(_ offset: Int) -> Int {
            u16(offset) | (u16(offset + 2) << 16)
        }

        guard data.count >= 22 else {
            throw bad
        }

        var end = data.count - 22

        while end >= 0 {
            if u32(end) == 0x06054b50 {
                break
            }
            end -= 1
        }

        guard end >= 0,
              end + 22 <= data.count else {
            throw bad
        }

        var position = u32(end + 16)
        let entryCount = u16(end + 10)

        guard position >= 0,
              position < data.count else {
            throw bad
        }

        for _ in 0..<entryCount {
            guard position + 46 <= data.count,
                  u32(position) == 0x02014b50 else {
                break
            }

            let method = u16(position + 10)
            let compressedSize = u32(position + 20)
            let uncompressedSize = u32(position + 24)

            let nameLength = u16(position + 28)
            let extraLength = u16(position + 30)
            let commentLength = u16(position + 32)
            let localHeaderOffset = u32(position + 42)

            let nameStart = position + 46
            let nameEnd = nameStart + nameLength

            guard nameEnd <= data.count else {
                throw bad
            }

            let fileName = String(
                decoding: data[nameStart..<nameEnd],
                as: UTF8.self
            )

            position += 46 + nameLength + extraLength + commentLength

            let parts = fileName.split(separator: "/")

            guard parts.count == 3,
                  parts[0] == "Payload",
                  parts[1].hasSuffix(".app"),
                  parts[2] == "Info.plist" else {
                continue
            }

            guard localHeaderOffset + 30 <= data.count,
                  u32(localHeaderOffset) == 0x04034b50 else {
                throw bad
            }

            let localNameLength = u16(localHeaderOffset + 26)
            let localExtraLength = u16(localHeaderOffset + 28)

            let start = localHeaderOffset + 30 +
                localNameLength + localExtraLength

            guard compressedSize >= 0,
                  uncompressedSize > 0,
                  start >= 0,
                  start + compressedSize <= data.count else {
                throw bad
            }

            let raw = data.subdata(
                in: start..<(start + compressedSize)
            )

            let plistData: Data

            if method == 0 {
                plistData = raw
            } else if method == 8 {
                var output = [UInt8](
                    repeating: 0,
                    count: uncompressedSize
                )

                let decoded = raw.withUnsafeBytes { source in
                    guard let base = source.bindMemory(
                        to: UInt8.self
                    ).baseAddress else {
                        return 0
                    }

                    return compression_decode_buffer(
                        &output,
                        uncompressedSize,
                        base,
                        compressedSize,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }

                guard decoded == uncompressedSize else {
                    throw bad
                }

                plistData = Data(output)
            } else {
                throw bad
            }

            guard let plist = try PropertyListSerialization.propertyList(
                from: plistData,
                format: nil
            ) as? [String: Any],
            let bundleID = plist["CFBundleIdentifier"] as? String else {
                throw bad
            }

            let appName =
                plist["CFBundleDisplayName"] as? String ??
                plist["CFBundleName"] as? String ??
                bundleID

            return IPAInfo(
                bundleID: bundleID,
                name: appName
            )
        }

        throw bad
    }
}

// MARK: - Models

struct CertRow: Identifiable {
    let id: String
    let title: String
    let isMine: Bool
}

struct TeamDevice: Identifiable {
    let id: String
    let name: String
}

struct SigningBundle {
    let name: String
    let p12: URL
    let password: String
    let profile: URL
    let bundleID: String
}

// MARK: - Apple Service

@MainActor
final class AppleService: ObservableObject {

    static let shared = AppleService()

    @Published var isLoggedIn = false
    @Published var appleID =
        UserDefaults.standard.string(forKey: "appleID") ?? ""

    @Published var teamName = ""
    @Published var certInfo = ""
    @Published var hasP12 = false

    @Published var udid =
        UserDefaults.standard.string(forKey: "udid") ?? ""

    @Published var busy = false
    @Published var teamDevices: [TeamDevice] = []
    @Published var certRows: [CertRow] = []
    @Published var status = ""

    @Published var askCode = false
    @Published var codeInput = ""

    @Published var anisetteStatus = ""

    @Published var createFailed = false
    @Published var certImported =
        UserDefaults.standard.bool(forKey: "certImported")

    private var codeCont: CheckedContinuation<String?, Never>?

    private var session: ALTAppleAPISession?
    private var team: ALTTeam?
    private var lastAuth: Date?

    private var lastTry: (id: String, pw: String)?

    private var docs: URL {
        FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        )[0]
    }

    var p12URL: URL {
        docs.appendingPathComponent("RojLoad-Certificate.p12")
    }

    var pairingURL: URL {
        docs.appendingPathComponent("pairing.plist")
    }

    var p12Password: String {
        Keychain.get("p12pw") ?? ""
    }

    // MARK: Initialization

    init() {
        isLoggedIn =
            Keychain.get("applePassword") != nil &&
            !appleID.isEmpty

        teamName =
            UserDefaults.standard.string(forKey: "teamName") ?? ""

        hasP12 = FileManager.default.fileExists(
            atPath: p12URL.path
        )

        if hasP12 {
            certInfo = UserDefaults.standard.bool(forKey: "certImported")
                ? "Imported certificate found"
                : "Saved certificate found"
        }
    }

    // MARK: Two Factor Authentication

    private func requestCode() async -> String? {
        await withCheckedContinuation { continuation in
            codeInput = ""
            codeCont = continuation
            askCode = true
        }
    }

    func submitCode() {
        guard let continuation = codeCont else {
            return
        }

        codeCont = nil
        askCode = false
        continuation.resume(returning: codeInput)
    }

    func cancelCode() {
        guard let continuation = codeCont else {
            return
        }

        codeCont = nil
        askCode = false
        continuation.resume(returning: nil)
    }

    // MARK: Anisette Server (any HTTPS server can be used)

    static let defaultAnisette =
        "https://ani.sidestore.io"

    static let presetServers: [(name: String, url: String)] = [
        (
            "SideStore Official",
            "https://ani.sidestore.io"
        )
    ]

    /// Accepts any https address. You choose the server in the Anisette screen.
    static func validAnisetteURL(_ text: String) -> URL? {
        let value = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }

        return url
    }

    private func anisetteURL() throws -> URL {
        let value =
            UserDefaults.standard.string(forKey: "anisetteURL")
            ?? Self.defaultAnisette

        guard let url = Self.validAnisetteURL(value) else {
            throw AppleError.msg(
                "The Anisette server address is not valid. It must start with https://"
            )
        }

        return url
    }

    // MARK: Client Information

    static let macModels = [
        "MacBookPro11,5",
        "MacBookPro13,2",
        "MacBookPro14,1",
        "MacBookPro15,1",
        "MacBookPro16,1",
        "MacBookPro17,1",
        "MacBookPro18,3",
        "MacBookAir8,1",
        "MacBookAir9,1",
        "MacBookAir10,1",
        "iMac20,1",
        "iMac21,1",
        "Macmini8,1",
        "Macmini9,1",
        "MacPro7,1"
    ]

    static func clientInfo(_ fromServer: String) -> String {
        let defaults = UserDefaults.standard

        let full = (
            defaults.string(forKey: "clientInfoOverride") ?? ""
        ).trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        if !full.isEmpty {
            return full
        }

        let model = (
            defaults.string(forKey: "macModel") ?? ""
        ).trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        if model.isEmpty {
            return fromServer
        }

        if fromServer.hasPrefix("<"),
           let end = fromServer.firstIndex(of: ">") {
            return "<\(model)>" +
                String(fromServer[fromServer.index(after: end)...])
        }

        return "<\(model)> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"
    }

    // MARK: Test Anisette

    func testAnisette(_ text: String) async {
        guard let url = Self.validAnisetteURL(text) else {
            anisetteStatus = "Invalid address. It must start with https://"
            return
        }

        anisetteStatus = "Testing \(url.host ?? "server")…"

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue(
                "application/json",
                forHTTPHeaderField: "Accept"
            )

            let (data, response) =
                try await URLSession.shared.data(for: request)

            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else {
                let code =
                    (response as? HTTPURLResponse)?.statusCode ?? 0
                anisetteStatus = "Server returned an error (code \(code))"
                return
            }

            guard let json = try JSONSerialization.jsonObject(
                with: data
            ) as? [String: Any],
            json["X-Apple-I-MD"] != nil,
            json["X-Apple-I-MD-M"] != nil else {
                anisetteStatus =
                    "Server answered, but not in the format RojLoad needs"
                return
            }

            anisetteStatus = "Server is reachable and compatible"

        } catch {
            anisetteStatus =
                "Connection failed: \(error.localizedDescription)"
        }
    }

    // MARK: Anisette Data

    private func fetchAnisette() async throws -> ALTAnisetteData {
        let url = try anisetteURL()

        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Accept"
        )

        let data: Data
        let response: URLResponse

        do {
            (data, response) =
                try await URLSession.shared.data(for: request)
        } catch {
            throw AppleError.msg(
                "Cannot connect to the Anisette server: \(error.localizedDescription)"
            )
        }

        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200 else {
            throw AppleError.msg(
                "The Anisette server returned an invalid response."
            )
        }

        guard let json = try JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any],
        let md = json["X-Apple-I-MD"] as? String,
        let mdm = json["X-Apple-I-MD-M"] as? String,
        !md.isEmpty,
        !mdm.isEmpty else {
            throw AppleError.msg(
                "The server did not return valid Anisette data."
            )
        }

        let dateString =
            json["X-Apple-I-Client-Time"] as? String ?? ""

        let date =
            ISO8601DateFormatter().date(from: dateString) ?? Date()

        return ALTAnisetteData(
            machineID: mdm,
            oneTimePassword: md,
            localUserID:
                json["X-Apple-I-MD-LU"] as? String ?? "",
            routingInfo:
                UInt64(
                    json["X-Apple-I-MD-RINFO"] as? String ?? "0"
                ) ?? 0,
            deviceUniqueIdentifier:
                json["X-Mme-Device-Id"] as? String ?? "",
            deviceSerialNumber:
                json["X-Apple-I-SRL-NO"] as? String ?? "0",
            deviceDescription: Self.clientInfo(
                json["X-MMe-Client-Info"] as? String ?? ""
            ),
            date: date,
            locale: .current,
            timeZone: .current
        )
    }

    // MARK: Async Callback Helper

    private func call<T>(
        _ body: (@escaping (T?, Error?) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<T, Error>) in

            body { value, error in
                if let value {
                    continuation.resume(returning: value)
                } else {
                    continuation.resume(
                        throwing: error ??
                            AppleError.msg("Empty response from Apple.")
                    )
                }
            }
        }
    }

    // MARK: Authentication

    /// Apple sign-in often fails the first time because of the Anisette data.
    /// Try again with fresh data a few times before giving up (SideInstaller does the same).
    /// A wrong password is NOT retried.
    private func authenticate(
        appleID: String,
        password: String
    ) async throws {
        var lastError: Error?

        for attempt in 1...3 {
            do {
                if attempt > 1 {
                    status = "Signing in to Apple (attempt \(attempt))…"
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }

                try await authenticateOnce(
                    appleID: appleID,
                    password: password
                )
                return

            } catch {
                lastError = error

                let message = error.localizedDescription.lowercased()
                let retryTerms = [
                    "anisette",
                    "-20970",
                    "-80043",
                    "-80044",
                    "-80045",
                    "-80046",
                    "cannot be completed at this time",
                    "timed out",
                    "network connection"
                ]

                let retryable =
                    error is URLError ||
                    retryTerms.contains { message.contains($0) }

                if !retryable { break }
            }
        }

        throw lastError ?? AppleError.msg("Sign in failed.")
    }

    private func authenticateOnce(
        appleID: String,
        password: String
    ) async throws {

        status = "Contacting Anisette server…"

        let anisette = try await fetchAnisette()

        status = "Contacting Apple…"

        let pair: (ALTAccount, ALTAppleAPISession) =
            try await withCheckedThrowingContinuation {
                continuation in

                ALTAppleAPI.shared.authenticate(
                    appleID: appleID,
                    password: password,
                    anisetteData: anisette,
                    xcodeVersion: "11.2 (11B41)",
                    verificationHandler: { [weak self] completion in
                        Task { @MainActor in
                            guard let self else {
                                completion(nil)
                                return
                            }

                            completion(await self.requestCode())
                        }
                    },
                    completionHandler: {
                        account,
                        session,
                        error in

                        if let account, let session {
                            continuation.resume(
                                returning: (account, session)
                            )
                        } else {
                            continuation.resume(
                                throwing: error ??
                                    AppleError.msg("Sign in failed.")
                            )
                        }
                    }
                )
            }

        let teams: [ALTTeam] = try await call {
            ALTAppleAPI.shared.fetchTeams(
                for: pair.0,
                session: pair.1,
                completionHandler: $0
            )
        }

        guard let selectedTeam = teams.first else {
            throw AppleError.msg(
                "This Apple ID has no developer team."
            )
        }

        session = pair.1
        team = selectedTeam
        lastAuth = Date()

        teamName = selectedTeam.name

        UserDefaults.standard.set(
            selectedTeam.name,
            forKey: "teamName"
        )
    }

    private func freshSession() async throws {
        if let last = lastAuth,
           session != nil,
           Date().timeIntervalSince(last) < 30 {
            return
        }

        guard let password = Keychain.get("applePassword"),
              !appleID.isEmpty else {
            isLoggedIn = false
            throw AppleError.msg(
                "Sign in with your Apple ID first."
            )
        }

        try await authenticate(
            appleID: appleID,
            password: password
        )
    }

    static func looksLikeLoginProblem(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()

        let terms = [
            "anisette",
            "-20970",
            "-20101",
            "entered incorrectly",
            "-80043",
            "-80044",
            "-80045",
            "-80046",
            "cannot be completed at this time"
        ]

        return terms.contains {
            message.contains($0)
        }
    }

    // MARK: Sign In

    func signIn(
        appleID: String,
        password: String
    ) async {
        guard !busy else { return }

        busy = true
        status = "Signing in…"

        lastTry = (appleID, password)

        defer {
            busy = false
        }

        do {
            try await authenticate(
                appleID: appleID,
                password: password
            )

            self.appleID = appleID

            UserDefaults.standard.set(
                appleID,
                forKey: "appleID"
            )

            guard Keychain.set(
                "applePassword",
                password
            ) else {
                throw AppleError.msg(
                    "Could not save the Apple ID password securely."
                )
            }

            isLoggedIn = true
            status = "Signed in"

        } catch {
            status = "Error: \(error.localizedDescription)"

            if Self.looksLikeLoginProblem(error) {
                presentAnisetteSettings()
            }
        }
    }

    // MARK: Retry Login

    func testLogin() async {
        guard !busy else { return }

        busy = true
        status = "Trying to sign in…"

        defer {
            busy = false
        }

        do {
            lastAuth = nil
            session = nil

            if Keychain.get("applePassword") == nil,
               let attempt = lastTry {

                try await authenticate(
                    appleID: attempt.id,
                    password: attempt.pw
                )

                self.appleID = attempt.id

                UserDefaults.standard.set(
                    attempt.id,
                    forKey: "appleID"
                )

                guard Keychain.set(
                    "applePassword",
                    attempt.pw
                ) else {
                    throw AppleError.msg(
                        "Could not save password securely."
                    )
                }

                isLoggedIn = true

            } else {
                try await freshSession()
                isLoggedIn = true
            }

            status = "Signed in successfully."

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Anisette Settings

    func presentAnisetteSettings() {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }

        let scene = scenes.first {
            $0.activationState == .foregroundActive
        } ?? scenes.first

        guard var top =
            scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene?.windows.first?.rootViewController else {
            return
        }

        while let presented = top.presentedViewController {
            top = presented
        }

        if top is UIHostingController<AnisetteView> {
            return
        }

        let controller = UIHostingController(
            rootView: AnisetteView()
        )

        controller.overrideUserInterfaceStyle = .dark
        controller.modalPresentationStyle = .pageSheet

        top.present(controller, animated: true)
    }

    // MARK: Sign Out

    func signOut() {
        session = nil
        team = nil
        lastAuth = nil
        lastTry = nil

        isLoggedIn = false
        teamName = ""

        UserDefaults.standard.removeObject(
            forKey: "teamName"
        )

        Keychain.delete("applePassword")

        status = "Signed out"
    }

    // MARK: Certificate Helpers

    private func revokeAll<C>(
        _ items: [C],
        _ operation: (
            C,
            @escaping (Bool, Error?) -> Void
        ) -> Void
    ) async throws {

        for item in items {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in

                operation(item) { success, error in
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: error ??
                                AppleError.msg("Revoke failed.")
                        )
                    }
                }
            }
        }
    }

    /// If a create attempt fails half way (Apple made the certificate but the
    /// p12 could not be built), the certificate stays on the Apple ID and
    /// uses up the free-account limit. This removes it again.
    private func cleanupHalfCreated(machineName: String) async {
        guard let team = self.team,
              let session = self.session else {
            return
        }

        do {
            let remote: [ALTX509Certificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(
                    for: team,
                    session: session,
                    completionHandler: $0
                )
            }

            let leftovers = remote.filter {
                ($0.machineName ?? "") == machineName
            }

            try await revokeAll(leftovers) { certificate, done in
                ALTAppleAPI.shared.revoke(
                    certificate,
                    for: team,
                    session: session,
                    completionHandler: done
                )
            }
        } catch {
            // Cleanup is best effort. The next create also removes
            // every certificate whose name starts with "RojLoad".
        }
    }

    // MARK: Ensure Certificate

    func ensureCertificate(force: Bool) async {
        guard !busy else { return }

        busy = true
        createFailed = false
        status = "Checking certificates…"

        defer {
            busy = false
        }

        do {
            try await freshSession()

            guard let team, let session else {
                throw AppleError.msg(
                    "Sign in with your Apple ID first."
                )
            }

            let remote: [ALTX509Certificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(
                    for: team,
                    session: session,
                    completionHandler: $0
                )
            }

            let imported =
                UserDefaults.standard.bool(forKey: "certImported")

            let savedSerial =
                UserDefaults.standard.string(forKey: "certSerial")

            // An imported certificate is never replaced automatically.
            if imported, hasP12, let savedSerial {
                let there = remote.contains {
                    Self.normSerial($0.serialNumber) ==
                        Self.normSerial(savedSerial)
                }

                if there {
                    certInfo = "Imported certificate is valid"
                    status = "The imported certificate is on this Apple ID."
                } else {
                    status =
                        "The imported certificate is not on this Apple ID. It may be revoked, or it belongs to another Apple ID. Remove it first if you want to create a new one."
                }
                return
            }

            let mine = remote.filter {
                ($0.machineName ?? "").hasPrefix("RojLoad")
            }

            if !force,
               hasP12,
               let savedSerial,
               mine.contains(where: {
                   Self.normSerial($0.serialNumber) ==
                       Self.normSerial(savedSerial)
               }) {

                certInfo = "Certificate is valid"
                status = "Certificate already exists"
                return
            }

            status = "Creating certificate…"

            try await revokeAll(mine) { certificate, done in
                ALTAppleAPI.shared.revoke(
                    certificate,
                    for: team,
                    session: session,
                    completionHandler: done
                )
            }

            // Create the certificate. If Apple answers without usable
            // certificate data ("Certificate PEM data is missing"), remove
            // the half-created certificate, sign in again with fresh
            // Anisette data, and try once more.
            var serial = ""
            var p12Data = Data()
            var password = ""
            var lastError: Error?
            var succeeded = false

            for attempt in 1...2 {
                guard let currentTeam = self.team,
                      let currentSession = self.session else {
                    throw AppleError.msg(
                        "Sign in with your Apple ID first."
                    )
                }

                let name = "RojLoad " +
                    String(UUID().uuidString.prefix(6))

                do {
                    let certificate: ALTCertificate = try await call {
                        ALTAppleAPI.shared.addCertificate(
                            machineName: name,
                            to: currentTeam,
                            session: currentSession,
                            completionHandler: $0
                        )
                    }

                    let newPassword = String(
                        UUID().uuidString.prefix(12)
                    )

                    let data = try certificate.encryptedP12Data(
                        password: newPassword
                    )

                    serial = certificate.serialNumber
                    p12Data = data
                    password = newPassword
                    succeeded = true
                    break

                } catch {
                    lastError = error

                    status = "Create failed, cleaning up…"
                    await cleanupHalfCreated(machineName: name)

                    if attempt == 1 {
                        status = "Trying again with a fresh sign in…"

                        lastAuth = nil
                        self.session = nil

                        try? await Task.sleep(
                            nanoseconds: 2_000_000_000
                        )

                        try await freshSession()
                    }
                }
            }

            guard succeeded else {
                throw lastError ??
                    AppleError.msg("Could not create the certificate.")
            }

            try p12Data.write(
                to: p12URL,
                options: .atomic
            )

            guard Keychain.set("p12pw", password) else {
                try? FileManager.default.removeItem(at: p12URL)

                throw AppleError.msg(
                    "Could not save certificate password securely."
                )
            }

            UserDefaults.standard.set(
                serial,
                forKey: "certSerial"
            )

            UserDefaults.standard.removeObject(forKey: "certImported")
            certImported = false

            hasP12 = true
            certInfo = "Certificate created"
            status = "Done"

        } catch {
            createFailed = true
            status =
                "Error: \(error.localizedDescription)\n\nIf this keeps failing, import your SideStore certificate (.p12) with the Import button below, or change the Anisette server."
        }
    }

    // MARK: Revoke Saved Certificates

    func revokeSaved() async {
        guard !busy else { return }

        // An imported certificate may be used by other apps (SideStore),
        // so it is only removed from RojLoad and never revoked on Apple.
        if UserDefaults.standard.bool(forKey: "certImported") {
            removeImported()
            return
        }

        busy = true
        status = "Revoking…"

        defer {
            busy = false
        }

        do {
            try await freshSession()

            guard let team, let session else {
                throw AppleError.msg(
                    "Sign in with your Apple ID first."
                )
            }

            let remote: [ALTX509Certificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(
                    for: team,
                    session: session,
                    completionHandler: $0
                )
            }

            let mine = remote.filter {
                ($0.machineName ?? "").hasPrefix("RojLoad")
            }

            try await revokeAll(mine) { certificate, done in
                ALTAppleAPI.shared.revoke(
                    certificate,
                    for: team,
                    session: session,
                    completionHandler: done
                )
            }

            try? FileManager.default.removeItem(at: p12URL)

            UserDefaults.standard.removeObject(
                forKey: "certSerial"
            )

            Keychain.delete("p12pw")

            hasP12 = false
            certInfo = ""
            status = "Certificate revoked"

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Import Certificate (.p12 from SideStore or another sideloader)

    /// Makes serial numbers comparable: upper case, no leading zeros.
    static func normSerial(_ text: String) -> String {
        let hex = text.uppercased().filter { $0.isHexDigit }
        return String(hex.drop(while: { $0 == "0" }))
    }

    private static func serialOfP12(
        _ data: Data,
        password: String
    ) throws -> String {

        var items: CFArray?

        let result = SecPKCS12Import(
            data as CFData,
            [kSecImportExportPassphrase as String: password] as CFDictionary,
            &items
        )

        if result == errSecAuthFailed || result == -26275 {
            throw AppleError.msg("Wrong p12 password.")
        }

        guard result == errSecSuccess,
              let list = items as? [[String: Any]],
              let first = list.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            throw AppleError.msg(
                "This .p12 file could not be read (code \(result))."
            )
        }

        let identity = identityRef as! SecIdentity

        var certificate: SecCertificate?

        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate,
              let serialData =
                SecCertificateCopySerialNumberData(certificate, nil) as Data? else {
            throw AppleError.msg(
                "This .p12 has no usable certificate and private key."
            )
        }

        return serialData.map { String(format: "%02X", $0) }.joined()
    }

    func importCertificate(
        p12 url: URL,
        password: String
    ) async {
        guard !busy else { return }

        busy = true
        createFailed = false
        status = "Reading certificate…"

        let access = url.startAccessingSecurityScopedResource()

        defer {
            if access {
                url.stopAccessingSecurityScopedResource()
            }
            busy = false
        }

        do {
            let data = try Data(contentsOf: url)

            let serial = try Self.serialOfP12(
                data,
                password: password
            )

            try data.write(
                to: p12URL,
                options: .atomic
            )

            guard Keychain.set("p12pw", password) else {
                try? FileManager.default.removeItem(at: p12URL)

                throw AppleError.msg(
                    "Could not save the p12 password securely."
                )
            }

            UserDefaults.standard.set(serial, forKey: "certSerial")
            UserDefaults.standard.set(true, forKey: "certImported")

            certImported = true
            hasP12 = true
            certInfo = "Imported certificate (…\(serial.suffix(6)))"
            status =
                "Certificate imported. It must belong to the Apple ID you are signed in with."

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    func removeImported() {
        try? FileManager.default.removeItem(at: p12URL)

        UserDefaults.standard.removeObject(forKey: "certSerial")
        UserDefaults.standard.removeObject(forKey: "certImported")

        Keychain.delete("p12pw")

        certImported = false
        hasP12 = false
        certInfo = ""
        createFailed = false

        status =
            "Imported certificate removed from RojLoad. It was not revoked on Apple."
    }

    // MARK: UDID

    func setUDID(_ text: String) {
        let value = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).uppercased()

        let validCharacters = value.allSatisfy {
            $0.isHexDigit || $0 == "-"
        }

        guard validCharacters,
              value.count == 25 || value.count == 40 else {
            status =
                "This does not look like a UDID (25 or 40 characters)"
            return
        }

        UserDefaults.standard.set(
            value,
            forKey: "udid"
        )

        udid = value
        status = "UDID saved"
    }

    private static let udidRegex = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40}"
    )

    static func findUDID(in text: String) -> String? {
        let range = NSRange(
            text.startIndex...,
            in: text
        )

        guard let match = udidRegex.firstMatch(
            in: text,
            range: range
        ),
        let result = Range(match.range, in: text) else {
            return nil
        }

        return String(text[result]).uppercased()
    }

    // MARK: Import Pairing File

    func importPairing(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()

        defer {
            if access {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: url)

            try data.write(
                to: pairingURL,
                options: .atomic
            )

            var found: String?
            var keys = "none"

            if let plist = try? PropertyListSerialization.propertyList(
                from: data,
                format: nil
            ) as? [String: Any] {

                keys = plist.keys.sorted().joined(
                    separator: ", "
                )

                found =
                    (plist["UDID"] as? String) ??
                    (plist["UniqueDeviceID"] as? String)

                if found == nil {
                    for case let value as String in plist.values {
                        if let id = Self.findUDID(in: value) {
                            found = id
                            break
                        }
                    }
                }
            }

            if found == nil {
                found = Self.findUDID(
                    in: url.deletingPathExtension().lastPathComponent
                )
            }

            if let id = found?.uppercased(),
               id.count == 25 || id.count == 40 {

                UserDefaults.standard.set(
                    id,
                    forKey: "udid"
                )

                udid = id
                status = "Pairing file imported. UDID: \(id)"

            } else {
                status =
                    "Pairing file saved, but no UDID was found. File keys: \(keys)"
            }

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Detect UDID

    func detectUDID() async {
        guard !busy else { return }

        busy = true
        status = "Asking this device for its UDID…"

        defer {
            busy = false
        }

        do {
            let id = try await Lockdown.uniqueDeviceID()
            setUDID(id)
        } catch {
            status =
                "Could not read UDID. Turn LocalDevVPN on or enter it manually. \(error.localizedDescription)"
        }
    }

    // MARK: Team Devices

    private func listTeamDevices(
        _ team: ALTTeam,
        _ session: ALTAppleAPISession
    ) async throws -> [TeamDevice] {

        let devices: [ALTDevice] = try await call {
            ALTAppleAPI.shared.fetchDevices(
                for: team,
                types: .all,
                session: session,
                completionHandler: $0
            )
        }

        return devices.map {
            TeamDevice(
                id: $0.identifier,
                name: $0.name
            )
        }
    }

    func loadTeamDevices() async {
        guard !busy else { return }

        busy = true
        status = "Looking up devices…"

        defer {
            busy = false
        }

        do {
            try await freshSession()

            guard let team, let session else {
                throw AppleError.msg(
                    "Sign in with your Apple ID first."
                )
            }

            teamDevices = try await listTeamDevices(
                team,
                session
            )

            if teamDevices.isEmpty {
                status =
                    "No registered devices. Enter your UDID manually."
            } else if teamDevices.count == 1 {
                setUDID(teamDevices[0].id)

                status =
                    "Found device: \(teamDevices[0].name)"
            } else {
                status =
                    "Found \(teamDevices.count) devices. Select yours."
            }

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Prepare IPA Signing

    func prepareSigning(ipa: URL) async throws -> SigningBundle {
        guard !busy else {
            throw AppleError.msg("Another operation is running.")
        }

        busy = true

        defer {
            busy = false
        }

        status = "Connecting to Apple…"

        try await freshSession()

        guard let team, let session else {
            throw AppleError.msg(
                "Sign in with your Apple ID first."
            )
        }

        if udid.isEmpty {
            status = "Looking for your device…"

            let known = try await listTeamDevices(
                team,
                session
            )

            teamDevices = known

            if known.count == 1 {
                setUDID(known[0].id)
            } else {
                throw AppleError.msg(
                    known.isEmpty
                    ? "No device registered. Open Tools > Device and add your UDID."
                    : "Multiple devices found. Open Tools > Device and select yours."
                )
            }
        }

        status = "Reading IPA…"

        let info = try IPAInfo.read(ipa)

        // Check that the saved certificate (created here or imported)
        // is still on this Apple ID.
        status = "Checking certificate…"

        let remote: [ALTX509Certificate] = try await call {
            ALTAppleAPI.shared.fetchCertificates(
                for: team,
                session: session,
                completionHandler: $0
            )
        }

        let savedSerial =
            UserDefaults.standard.string(forKey: "certSerial")

        let wasImported =
            UserDefaults.standard.bool(forKey: "certImported")

        let haveLocal =
            hasP12 &&
            !p12Password.isEmpty &&
            FileManager.default.fileExists(atPath: p12URL.path) &&
            savedSerial != nil

        guard haveLocal, let wanted = savedSerial else {
            throw AppleError.msg(
                "No certificate saved. Open Tools > Certificates and create or import one."
            )
        }

        let onApple = remote.contains { (c: ALTX509Certificate) -> Bool in
            guard Self.normSerial(c.serialNumber) ==
                    Self.normSerial(wanted) else {
                return false
            }

            return wasImported ||
                (c.machineName ?? "").hasPrefix("RojLoad")
        }

        if !onApple {
            throw AppleError.msg(
                wasImported
                ? "The imported certificate is not on this Apple ID (revoked, or from another Apple ID). Import the certificate of this Apple ID, or use the My p12 + profile mode with the matching profile."
                : "Your RojLoad certificate is missing or expired. Use the certificate screen to create or import one, then try again."
            )
        }

        status = "Registering device…"

        let deviceType: ALTDeviceType =
            UIDevice.current.userInterfaceIdiom == .pad
            ? .ipad
            : .iphone

        let devices: [ALTDevice] = try await call {
            ALTAppleAPI.shared.fetchDevices(
                for: team,
                types: .all,
                session: session,
                completionHandler: $0
            )
        }

        let myUDID = udid

        if !devices.contains(where: {
            $0.identifier == myUDID
        }) {
            let deviceName = UIDevice.current.name

            let _: ALTDevice = try await call {
                ALTAppleAPI.shared.registerDevice(
                    name: deviceName,
                    identifier: myUDID,
                    type: deviceType,
                    team: team,
                    session: session,
                    completionHandler: $0
                )
            }
        }

        let newBundleID =
            info.bundleID + "." + team.identifier

        status = "Checking App ID…"

        let appIDs: [ALTAppID] = try await call {
            ALTAppleAPI.shared.fetchAppIDs(
                for: team,
                session: session,
                completionHandler: $0
            )
        }

        let appID: ALTAppID

        if let existing = appIDs.first(where: {
            $0.bundleIdentifier == newBundleID
        }) {
            appID = existing
        } else {
            status = "Creating App ID…"

            appID = try await call {
                ALTAppleAPI.shared.addAppID(
                    withName: info.name,
                    bundleIdentifier: newBundleID,
                    team: team,
                    session: session,
                    completionHandler: $0
                )
            }
        }

        status = "Downloading provisioning profile…"

        let profile: ALTProvisioningProfile = try await call {
            ALTAppleAPI.shared.fetchProvisioningProfile(
                for: appID,
                deviceType: deviceType,
                team: team,
                session: session,
                completionHandler: $0
            )
        }

        let profileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RojLoad.mobileprovision")

        try profile.data.write(
            to: profileURL,
            options: .atomic
        )

        status = "Signing files prepared"

        return SigningBundle(
            name: info.name,
            p12: p12URL,
            password: p12Password,
            profile: profileURL,
            bundleID: newBundleID
        )
    }

    // MARK: List Certificates

    func listCertificates() async {
        guard !busy else { return }

        busy = true
        status = "Loading certificates…"

        defer {
            busy = false
        }

        do {
            try await freshSession()

            guard let team, let session else {
                throw AppleError.msg(
                    "Sign in with your Apple ID first."
                )
            }

            let remote: [ALTX509Certificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(
                    for: team,
                    session: session,
                    completionHandler: $0
                )
            }

            let saved =
                UserDefaults.standard.string(forKey: "certSerial")

            certRows = remote.map { certificate in
                let machine = certificate.machineName ?? ""
                let tail = String(
                    certificate.serialNumber.suffix(6)
                )

                return CertRow(
                    id: certificate.serialNumber,
                    title: machine.isEmpty
                        ? "Certificate \(tail)"
                        : "\(machine) · \(tail)",
                    isMine: saved.map { Self.normSerial($0) == Self.normSerial(certificate.serialNumber) } ?? false
                )
            }

            status = certRows.isEmpty
                ? "No certificates on this Apple ID."
                : "\(certRows.count) certificate(s) found."

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Revoke Selected Certificate

    func revokeCertificate(serial: String) async {
        guard !busy else { return }

        busy = true
        status = "Revoking certificate…"

        defer {
            busy = false
        }

        do {
            try await freshSession()

            guard let team, let session else {
                throw AppleError.msg(
                    "Sign in with your Apple ID first."
                )
            }

            let remote: [ALTX509Certificate] = try await call {
                ALTAppleAPI.shared.fetchCertificates(
                    for: team,
                    session: session,
                    completionHandler: $0
                )
            }

            let target = remote.filter {
                $0.serialNumber == serial
            }

            guard !target.isEmpty else {
                throw AppleError.msg(
                    "Certificate was not found."
                )
            }

            try await revokeAll(target) { certificate, done in
                ALTAppleAPI.shared.revoke(
                    certificate,
                    for: team,
                    session: session,
                    completionHandler: done
                )
            }

            if let savedSerial =
                UserDefaults.standard.string(forKey: "certSerial"),
               Self.normSerial(serial) == Self.normSerial(savedSerial) {

                UserDefaults.standard.removeObject(forKey: "certImported")
                certImported = false

                try? FileManager.default.removeItem(at: p12URL)

                UserDefaults.standard.removeObject(
                    forKey: "certSerial"
                )

                Keychain.delete("p12pw")

                hasP12 = false
                certInfo = ""
            }

            certRows.removeAll {
                $0.id == serial
            }

            status = "Certificate revoked."

        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }
}
