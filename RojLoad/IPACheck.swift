import Foundation

enum SignatureCheck {
    case ok
    case missing(String)
    case unreadable
}

/// Looks inside a finished IPA and checks that the signature files are really there.
/// It reads only the list of files in the zip, so it is fast even for very large apps.
enum IPACheck {
    static func signature(_ url: URL) -> SignatureCheck {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 22 else {
            return .unreadable
        }

        func u16(_ offset: Int) -> Int {
            guard offset >= 0, offset + 2 <= data.count else { return 0 }
            return Int(data[offset]) | (Int(data[offset + 1]) << 8)
        }

        func u32(_ offset: Int) -> Int {
            u16(offset) | (u16(offset + 2) << 16)
        }

        var end = data.count - 22

        while end >= 0 {
            if u32(end) == 0x06054b50 { break }
            end -= 1
        }

        guard end >= 0 else { return .unreadable }

        let count = u16(end + 10)
        var position = u32(end + 16)

        // Very large zip files (zip64) store these numbers somewhere else.
        if count == 0xFFFF || position == 0xFFFF_FFFF || position >= data.count {
            return .unreadable
        }

        var hasCodeResources = false
        var hasProfile = false
        var seen = 0

        while seen < count,
              position + 46 <= data.count,
              u32(position) == 0x02014b50 {

            let nameLength = u16(position + 28)
            let extraLength = u16(position + 30)
            let commentLength = u16(position + 32)

            let nameStart = position + 46
            let nameEnd = nameStart + nameLength

            guard nameEnd <= data.count else { return .unreadable }

            let name = String(decoding: data[nameStart..<nameEnd], as: UTF8.self)
            let parts = name.split(separator: "/")

            if parts.count >= 3, parts[0] == "Payload", parts[1].hasSuffix(".app") {
                if parts.count == 4, parts[2] == "_CodeSignature", parts[3] == "CodeResources" {
                    hasCodeResources = true
                }

                if parts.count == 3, parts[2] == "embedded.mobileprovision" {
                    hasProfile = true
                }
            }

            position += 46 + nameLength + extraLength + commentLength
            seen += 1
        }

        if seen < count { return .unreadable }
        if !hasCodeResources { return .missing("the _CodeSignature folder is not inside the app") }
        if !hasProfile { return .missing("the provisioning profile is not inside the app") }

        return .ok
    }
}
