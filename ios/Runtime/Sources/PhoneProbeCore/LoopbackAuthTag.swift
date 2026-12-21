import Foundation

/// Computes the 6-byte SipHash-2-4 discovery authentication tag expected by
/// Apple's Remote Pairing protocol (`idevice::remote_pairing::compute_auth_tag`).
///
/// Using the saved peer alternate IRK from Keychain lets PhoneDive authenticate
/// directly against `10.7.0.1:49152` over the embedded loopback tunnel without
/// blocking on Wi-Fi mDNS / Bonjour resolution. Pair Verify remains the full
/// cryptographic authentication boundary.
public enum LoopbackAuthTag {
    public static func compute(
        alternateIRK: Data,
        serviceIdentifier: String
    ) -> Data {
        precondition(alternateIRK.count == 16)
        let k0 = loadLittleEndianUInt64(Data(alternateIRK.prefix(8)))
        let k1 = loadLittleEndianUInt64(Data(alternateIRK.dropFirst(8).prefix(8)))
        let output = sipHash24(key0: k0, key1: k1, message: Data(serviceIdentifier.utf8)).littleEndian
        let bytes = withUnsafeBytes(of: output) { Data($0) }
        return Data(bytes.prefix(6).reversed())
    }

    public static func sipHash24(key0: UInt64, key1: UInt64, message: Data) -> UInt64 {
        var v0 = 0x736f_6d65_7073_6575 ^ key0
        var v1 = 0x646f_7261_6e64_6f6d ^ key1
        var v2 = 0x6c79_6765_6e65_7261 ^ key0
        var v3 = 0x7465_6462_7974_6573 ^ key1

        func round() {
            v0 &+= v1
            v1 = (v1 << 13) | (v1 >> 51)
            v1 ^= v0
            v0 = (v0 << 32) | (v0 >> 32)
            v2 &+= v3
            v3 = (v3 << 16) | (v3 >> 48)
            v3 ^= v2
            v0 &+= v3
            v3 = (v3 << 21) | (v3 >> 43)
            v3 ^= v0
            v2 &+= v1
            v1 = (v1 << 17) | (v1 >> 47)
            v1 ^= v2
            v2 = (v2 << 32) | (v2 >> 32)
        }

        func compress(_ word: UInt64) {
            v3 ^= word
            round()
            round()
            v0 ^= word
        }

        var index = message.startIndex
        while message.distance(from: index, to: message.endIndex) >= 8 {
            let end = message.index(index, offsetBy: 8)
            var word: UInt64 = 0
            for (offset, byte) in message[index..<end].enumerated() {
                word |= UInt64(byte) << UInt64(offset * 8)
            }
            compress(word)
            index = end
        }

        var finalWord = UInt64(message.count & 0xff) << 56
        for (offset, byte) in message[index...].enumerated() {
            finalWord |= UInt64(byte) << UInt64(offset * 8)
        }
        compress(finalWord)

        v2 ^= 0xff
        round()
        round()
        round()
        round()
        return v0 ^ v1 ^ v2 ^ v3
    }

    private static func loadLittleEndianUInt64(_ bytes: Data) -> UInt64 {
        bytes.enumerated().reduce(into: UInt64.zero) { result, item in
            result |= UInt64(item.element) << UInt64(item.offset * 8)
        }
    }
}
