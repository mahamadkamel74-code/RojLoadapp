import Foundation
import Network

/// Asks this device's own lockdownd for its UDID through LocalDevVPN (10.7.0.1).
/// lockdownd answers "UniqueDeviceID" even before a pairing session starts.
private final class LockdownCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard !completed else { return false }
        completed = true
        return true
    }
}

enum Lockdown {
    static func uniqueDeviceID(host: String = "10.7.0.1", port: UInt16 = 62078) async throws -> String {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw AppleError.msg("Bad port") }
        let queue = DispatchQueue(label: "rojload.lockdown")
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        defer { conn.cancel() }

        // 1. connect (6 second limit)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = LockdownCompletionGate()

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard gate.claim() else { return }
                    cont.resume()

                case .failed(let error):
                    guard gate.claim() else { return }
                    cont.resume(throwing: error)

                case .cancelled:
                    guard gate.claim() else { return }
                    cont.resume(throwing: AppleError.msg("Connection cancelled"))

                case .waiting(let error): // no route, e.g. VPN is off
                    guard gate.claim() else { return }
                    conn.cancel()
                    cont.resume(throwing: error)

                default:
                    break
                }
            }

            conn.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 6) {
                guard gate.claim() else { return }
                conn.cancel()
                cont.resume(throwing: AppleError.msg("Timed out"))
            }
        }

        // 2. ask
        let request: [String: Any] = ["Request": "GetValue", "Key": "UniqueDeviceID", "Label": "RojLoad"]
        let body = try PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0)
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: frame, completion: .contentProcessed { e in
                if let e { cont.resume(throwing: e) } else { cont.resume() }
            })
        }

        // 3. read the answer
        let head = try await read(conn, 4)
        let n = Int(head.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard n > 0, n < 1_000_000 else { throw AppleError.msg("Unexpected answer from the device") }
        let data = try await read(conn, n)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppleError.msg("Unreadable answer from the device")
        }
        if let v = plist["Value"] as? String { return v }
        throw AppleError.msg((plist["Error"] as? String) ?? "The device did not give a UDID")
    }

    private static func read(_ conn: NWConnection, _ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { cont.resume(throwing: error) }
                else if let data, data.count == count { cont.resume(returning: data) }
                else { cont.resume(throwing: AppleError.msg("Connection closed early")) }
            }
        }
    }
}
