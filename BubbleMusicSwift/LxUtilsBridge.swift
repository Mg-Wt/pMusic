import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto

/// `lx.utils` shim for bundled lx-music source plugins.
/// Real lx-music injects Node's crypto + Buffer into the sandbox; JavaScriptCore
/// has neither, so plugins that sign requests (jiexiang/xinglan/helloworld…)
/// throw TypeError and silently fail. This bridge implements exactly the four
/// utils methods the bundled plugins actually call, using Swift equivalents.
@objc protocol LxUtilsExports: JSExport {
    func md5(_ str: String) -> String
    func aesEncrypt(_ data: String, _ mode: String, _ key: String, _ iv: String) -> String
    func bufferFrom(_ str: String, _ encoding: String) -> [UInt8]
    func bufToString(_ bytes: [UInt8], _ encoding: String) -> String
    func randomBytes(_ size: Int) -> [UInt8]
}

final class LxUtilsBridge: NSObject, LxUtilsExports {
    static let shared = LxUtilsBridge()

    func md5(_ str: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(str.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// AES encrypt. Returns hex string (what plugins expect from buf2hex).
    /// mode is like "aes-128-cbc"/"aes-256-ecb". key/iv may be hex or raw text.
    func aesEncrypt(_ data: String, _ mode: String, _ key: String, _ iv: String) -> String {
        guard let keyData = keyData(from: key, mode: mode),
              let input = data.data(using: .utf8) else { return "" }
        let isECB = mode.uppercased().contains("ECB")
        let out = (try? aesEncrypt(input, key: keyData, iv: iv, ecb: isECB))
            ?? (try? aesEncrypt(Data(base64Encoded: data) ?? Data(), key: keyData, iv: iv, ecb: isECB))
            ?? Data()
        return out.map { String(format: "%02x", $0) }.joined()
    }

    func bufferFrom(_ str: String, _ encoding: String) -> [UInt8] {
        let data: Data?
        switch encoding.lowercased() {
        case "hex": data = Data(hexString: str)
        case "base64", "base64url": data = Data(base64Encoded: str)
        default: data = str.data(using: .utf8)
        }
        return data.map { Array($0) } ?? []
    }

    func bufToString(_ bytes: [UInt8], _ encoding: String) -> String {
        let data = Data(bytes)
        switch encoding.lowercased() {
        case "hex": return data.map { String(format: "%02x", $0) }.joined()
        case "base64": return data.base64EncodedString()
        case "binary", "latin1": return String(bytes: bytes, encoding: .isoLatin1) ?? ""
        default: return String(data: data, encoding: .utf8) ?? ""
        }
    }

    func randomBytes(_ size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(0, size))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes
    }

    // MARK: - helpers

    private func keyData(from key: String, mode: String) -> Data? {
        // plugin keys are usually 16/24/32 hex chars or raw ASCII.
        if let hex = Data(hexString: key), hex.count == 16 || hex.count == 24 || hex.count == 32 {
            return hex
        }
        return key.data(using: .utf8)
    }

    private func aesEncrypt(_ input: Data, key: Data, iv: String, ecb: Bool) throws -> Data {
        let ivData: Data
        if ecb {
            ivData = Data(repeating: 0, count: 16)
        } else if let hex = Data(hexString: iv), hex.count == 16 {
            ivData = hex
        } else {
            ivData = (iv as NSString).data(using: String.Encoding.utf8.rawValue) ?? Data(repeating: 0, count: 16)
        }
        var options: CCOptions = CCOptions(kCCOptionPKCS7Padding)
        if ecb { options = CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode) }

        let outCount = input.count + kCCBlockSizeAES128
        var outBuffer = [UInt8](repeating: 0, count: outCount)
        var outLen = 0
        let status: CCCryptorStatus = outBuffer.withUnsafeMutableBytes { outBytes in
            key.withUnsafeBytes { keyBytes in
                ivData.withUnsafeBytes { ivBytes in
                    input.withUnsafeBytes { inBytes in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                                keyBytes.baseAddress, key.count, ecb ? nil : ivBytes.baseAddress,
                                inBytes.baseAddress, input.count,
                                outBytes.baseAddress, outCount, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw NSError(domain: "AES", code: Int(status)) }
        return Data(outBuffer.prefix(outLen))
    }
}

extension Data {
    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = Self.hexVal(chars[i]), let lo = Self.hexVal(chars[i + 1]) else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        self.init(bytes)
    }

    private static func hexVal(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }
}
