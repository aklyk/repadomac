import CommonCrypto
import CryptoKit
import Foundation
import Security

enum H264Wire {
    static let usbPort: UInt16 = 19777
    static let wifiPort: UInt16 = 19778
    static let service = "_ips-h264._tcp"
    static let maxVideoBytes = 1_000_005

    static func be<T: FixedWidthInteger>(_ number: T) -> Data {
        var value = number.bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    static func packet(_ type: UInt8, _ body: Data = Data()) -> Data {
        Data([type]) + be(UInt32(body.count)) + body
    }

    static func number(_ bytes: Data) -> UInt32 {
        bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    static func fields(_ data: Data, count: Int) -> [String]? {
        guard data.count <= 256, let text = String(data: data, encoding: .ascii) else { return nil }
        let parts = text.components(separatedBy: " ")
        return parts.count == count ? parts : nil
    }

    static func isHex(_ text: String, size: Int) -> Bool {
        text.utf8.count == size && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// The USB pairing key authenticates both sides. Fresh connection nonces
/// derive four independent keys for AES-CBC plus HMAC-SHA256. Each record
/// uses a random IV and includes its implicit per-direction counter in the
/// MAC, so changing or replaying frames or input closes the connection.
final class H264Channel {
    private let sendKey: Data, receiveKey: Data
    private let sendMAC: SymmetricKey, receiveMAC: SymmetricKey
    private var outgoing: UInt64 = 0, incoming: UInt64 = 0

    init(key: Data, clientNonce: String, serverNonce: String) {
        func derive(_ label: String) -> Data {
            let text = Data("ips-h264/2/\(label):\(clientNonce):\(serverNonce)".utf8)
            return Data(HMAC<SHA256>.authenticationCode(for: text, using: SymmetricKey(data: key)))
        }
        sendKey = derive("mac-aes")
        receiveKey = derive("ipad-aes")
        sendMAC = SymmetricKey(data: derive("mac-mac"))
        receiveMAC = SymmetricKey(data: derive("ipad-mac"))
    }

    func seal(_ type: UInt8, _ body: Data) -> Data? {
        var iv = Data(count: 16)
        let random = iv.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard random == errSecSuccess,
              let encrypted = crypt(Data([type]) + body, key: sendKey, iv: iv, operation: CCOperation(kCCEncrypt)) else { return nil }
        let record = iv + encrypted
        let tag = HMAC<SHA256>.authenticationCode(for: H264Wire.be(outgoing) + record, using: sendMAC)
        outgoing &+= 1
        return H264Wire.packet(0x45, record + Data(tag))
    }

    func open(_ sealed: Data) -> (UInt8, Data)? {
        guard sealed.count >= 64, sealed.count.isMultiple(of: 16) else { return nil }
        let record = Data(sealed.dropLast(32))
        guard HMAC<SHA256>.isValidAuthenticationCode(Data(sealed.suffix(32)),
                authenticating: H264Wire.be(incoming) + record, using: receiveMAC),
              let plaintext = crypt(Data(record.dropFirst(16)), key: receiveKey, iv: Data(record.prefix(16)),
                                    operation: CCOperation(kCCDecrypt)),
              let type = plaintext.first else { return nil }
        incoming &+= 1
        return (type, Data(plaintext.dropFirst()))
    }

    private func crypt(_ data: Data, key: Data, iv: Data, operation: CCOperation) -> Data? {
        var result = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                data.withUnsafeBytes { input in
                    result.withUnsafeMutableBytes { output in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, keyBytes.count, ivBytes.baseAddress, input.baseAddress,
                                input.count, output.baseAddress, output.count, &written)
                    }
                }
            }
        }
        return status == kCCSuccess ? Data(result.prefix(written)) : nil
    }
}
