import Foundation
import CryptoKit

/// QQ Music web (y.qq.com) request signing: `zzc` signature + `ag-1` AES-GCM
/// payload encryption + XOR response decryption.
///
/// Ported from `@jixun/qmweb-sign` (the npm package the RN app uses). This is
/// the transport behind `music.musicasset.PlaylistDetailWrite/AddSonglist` —
/// the only write endpoint verified to actually add a song to 我喜欢 (code=0).
enum AG1Signer {
    private static let part1Indexes = [23, 14, 6, 36, 16, 40, 7, 19]
    private static let part2Indexes = [16, 1, 32, 12, 19, 27, 8, 5]
    private static let scrambleValues: [UInt8] = [
        89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
        186, 123, 120, 64, 242, 133, 143, 161, 121, 179
    ]
    private static let requestKey = SymmetricKey(data: [
        UInt8(189), 48, 95, 16, 208, 255, 116, 182,
        239, 84, 218, 184, 53, 181, 225, 207
    ])
    private static let responseKey: [UInt8] = [
        122, 63, 140, 29, 94, 155, 47, 10, 108, 77, 126, 139,
        31, 58, 92, 157, 14, 43, 111, 74, 129
    ]

    // MARK: - zzc signature

    /// SHA-1 hex (uppercase), matching node's `digest('hex').toUpperCase()`.
    private static func sha1Hex(_ text: String) -> String {
        Insecure.SHA1.hash(data: Data(text.utf8))
            .map { String(format: "%02X", $0) }.joined()
    }

    static func sign(_ text: String) -> String {
        let hash = sha1Hex(text)
        let chars = Array(hash)
        // JS 里 hash[40] 是 undefined，join 后变空串；Swift 数组会越界，
        // 所以越界索引必须跳过（PART_1_INDEXES 含 40，而 SHA-1 hex 只有 40 位）。
        func pick(_ indexes: [Int]) -> String {
            indexes.compactMap { $0 < chars.count ? String(chars[$0]) : nil }.joined()
        }
        let p1 = pick(part1Indexes)
        let p2 = pick(part2Indexes)
        var scrambled = [UInt8]()
        scrambled.reserveCapacity(20)
        for i in 0..<20 {
            let hi = hexVal(UInt8(chars[i * 2].asciiValue ?? 48))
            let lo = hexVal(UInt8(chars[i * 2 + 1].asciiValue ?? 48))
            let byte = (hi << 4) | lo
            scrambled.append(scrambleValues[i] ^ byte)
        }
        let b64 = Data(scrambled).base64EncodedString()
            .replacingOccurrences(of: "[\\/+=]", with: "", options: .regularExpression)
        return ("zzc" + p1 + b64 + p2).lowercased()
    }

    private static func hexVal(_ c: UInt8) -> UInt8 {
        switch c {
        case 48...57: return c - 48        // 0-9
        case 65...70: return c - 55        // A-F
        case 97...102: return c - 87       // a-f
        default: return 0
        }
    }

    // MARK: - ag-1 payload encryption

    /// AES-256-GCM encrypt; returns `iv(12) || ciphertext || tag(16)` bytes,
    /// exactly what `@noble/ciphers/gcm` produces (auth tag appended).
    static func encodeRequest(_ json: String) -> Data {
        let plaintext = Data(json.utf8)
        let sealed = try! AES.GCM.seal(plaintext, using: requestKey)
        return sealed.combined!
    }

    /// Decrypt an ag-1 response by XOR-ing each byte with the repeating key.
    static func decodeResponse(_ data: Data) -> String? {
        var bytes = [UInt8](data)
        for i in 0..<bytes.count {
            bytes[i] ^= responseKey[i % responseKey.count]
        }
        return String(data: Data(bytes), encoding: .utf8)
    }
}
