import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum Crypto {
    // MARK: SHA-256 (tool downloads)

    public static func sha256(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        #if canImport(CryptoKit)
        var hash = CryptoKit.SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        var hash = PortableSHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update([UInt8](chunk)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #endif
    }
}

/// Decrypts AES-128-CBC with PKCS#7 padding piece by piece, as used by `#EXT-X-KEY:METHOD=AES-128`.
final class CBCDecryptor {
    #if canImport(CommonCrypto)
    private var cryptor: CCCryptorRef?
    #else
    private let aes: PortableAES
    private var iv: [UInt8]
    private var partial: [UInt8] = []
    #endif
    private var received = 0
    /// The last block, which may be padding, is kept back until the end is known.
    private var tail = Data()

    init(key: Data, iv: Data) throws {
        guard key.count == 16, iv.count == 16 else { throw XDMError(.invalid, "The stream's encryption key is malformed.") }
        #if canImport(CommonCrypto)
        let status = CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, [UInt8](key), key.count, [UInt8](iv), &cryptor)
        guard status == kCCSuccess else { throw XDMError(.invalid, "The stream could not be decrypted.") }
        #else
        aes = PortableAES(key: [UInt8](key))
        self.iv = [UInt8](iv)
        #endif
    }

    #if canImport(CommonCrypto)
    deinit { CCCryptorRelease(cryptor) }
    #endif

    func update(_ data: Data) throws -> Data {
        received += data.count
        var plain = tail
        #if canImport(CommonCrypto)
        var out = Data(count: data.count + 16), moved = 0
        let room = out.count, input = [UInt8](data)
        let status = out.withUnsafeMutableBytes { CCCryptorUpdate(cryptor, input, input.count, $0.baseAddress, room, &moved) }
        guard status == kCCSuccess else { throw XDMError(.invalid, "The stream could not be decrypted.") }
        plain.append(out.prefix(moved))
        #else
        partial += [UInt8](data)
        let whole = partial.count / 16 * 16
        if whole > 0 {
            let blocks = Array(partial[..<whole])
            plain.append(contentsOf: aes.decryptCBC(blocks, iv: iv))
            iv = Array(blocks.suffix(16))
            partial.removeFirst(whole)
        }
        #endif
        let ready = max(0, plain.count - 16)
        tail = Data(plain.suffix(from: plain.startIndex + ready))
        return Data(plain.prefix(ready))
    }

    func finish() throws -> Data {
        guard received % 16 == 0 else { throw XDMError(.invalid, "An encrypted segment arrived incomplete.") }
        defer { tail = Data() }
        // Some packagers omit the padding, so strip it only when it is well formed.
        if let pad = tail.last, pad >= 1, pad <= 16, Int(pad) <= tail.count, tail.suffix(Int(pad)).allSatisfy({ $0 == pad }) {
            return Data(tail.dropLast(Int(pad)))
        }
        return tail
    }
}

#if !canImport(CommonCrypto)
/// Table-free AES-128 block decryption for platforms without CommonCrypto (Linux test runs).
struct PortableAES {
    private static let sbox: [UInt8] = {
        // Generated from the field inverse and affine transform rather than typed in.
        var box = [UInt8](repeating: 0, count: 256)
        var p: UInt8 = 1, q: UInt8 = 1
        repeat {
            p = p ^ (p << 1) ^ (p & 0x80 != 0 ? 0x1b : 0)
            q ^= q << 1; q ^= q << 2; q ^= q << 4
            if q & 0x80 != 0 { q ^= 0x09 }
            let rot = { (v: UInt8, n: UInt8) -> UInt8 in (v << n) | (v >> (8 - n)) }
            box[Int(p)] = q ^ rot(q, 1) ^ rot(q, 2) ^ rot(q, 3) ^ rot(q, 4) ^ 0x63
        } while p != 1
        box[0] = 0x63
        return box
    }()
    private static let inverse: [UInt8] = {
        var inv = [UInt8](repeating: 0, count: 256)
        for (i, v) in sbox.enumerated() { inv[Int(v)] = UInt8(i) }
        return inv
    }()
    private static func table(_ factor: UInt8) -> [UInt8] {
        (0..<256).map { value in
            var a = UInt8(value), b = factor, r: UInt8 = 0
            while b != 0 {
                if b & 1 != 0 { r ^= a }
                a = (a << 1) ^ (a & 0x80 != 0 ? 0x1b : 0)
                b >>= 1
            }
            return r
        }
    }
    private static let m9 = table(9), m11 = table(11), m13 = table(13), m14 = table(14)
    private let round: [UInt8]

    init(key: [UInt8]) {
        var w = key
        var rcon: UInt8 = 1
        while w.count < 176 {
            var t = Array(w.suffix(4))
            if w.count % 16 == 0 {
                t = [t[1], t[2], t[3], t[0]].map { Self.sbox[Int($0)] }
                t[0] ^= rcon
                rcon = (rcon << 1) ^ (rcon & 0x80 != 0 ? 0x1b : 0)
            }
            for i in 0..<4 { w.append(w[w.count - 16] ^ t[i]) }
        }
        round = w
    }

    func decryptCBC(_ data: [UInt8], iv: [UInt8]) -> [UInt8] {
        var out = data
        var previous = iv
        var s = [UInt8](repeating: 0, count: 16), t = s
        for offset in stride(from: 0, to: data.count, by: 16) {
            for i in 0..<16 { s[i] = data[offset + i] ^ round[160 + i] }
            for r in stride(from: 9, through: 0, by: -1) {
                for c in 0..<4 { for row in 0..<4 { t[((c + row) % 4) * 4 + row] = Self.inverse[Int(s[c * 4 + row])] } }
                for i in 0..<16 { t[i] ^= round[r * 16 + i] }
                if r == 0 { s = t; break }
                for c in 0..<4 {
                    let a = Int(t[c * 4]), b = Int(t[c * 4 + 1]), d = Int(t[c * 4 + 2]), e = Int(t[c * 4 + 3])
                    s[c * 4] = Self.m14[a] ^ Self.m11[b] ^ Self.m13[d] ^ Self.m9[e]
                    s[c * 4 + 1] = Self.m9[a] ^ Self.m14[b] ^ Self.m11[d] ^ Self.m13[e]
                    s[c * 4 + 2] = Self.m13[a] ^ Self.m9[b] ^ Self.m14[d] ^ Self.m11[e]
                    s[c * 4 + 3] = Self.m11[a] ^ Self.m13[b] ^ Self.m9[d] ^ Self.m14[e]
                }
            }
            for i in 0..<16 { out[offset + i] = s[i] ^ previous[i]; previous[i] = data[offset + i] }
        }
        return out
    }
}
#endif

#if !canImport(CryptoKit)
struct PortableSHA256 {
    private static func primes(_ n: Int) -> [Int] {
        var found: [Int] = [], c = 2
        while found.count < n { if found.allSatisfy({ c % $0 != 0 }) { found.append(c) }; c += 1 }
        return found
    }
    /// First 32 bits of the fractional part of the n-th root, found by integer search to avoid rounding.
    private static func fraction(_ prime: Int, cube: Bool) -> UInt32 {
        var low: UInt64 = 0, high: UInt64 = 1 << 37
        while low + 1 < high {
            let mid = (low + high) / 2
            let square = mid.multipliedFullWidth(by: mid)
            let over: Bool
            if cube {
                // mid^3 compared with prime * 2^96
                let lowPart = square.low.multipliedFullWidth(by: mid)
                let top = square.high &* mid &+ lowPart.high
                over = top >= UInt64(prime) << 32
            } else {
                over = square.high >= UInt64(prime)
            }
            if over { high = mid } else { low = mid }
        }
        return UInt32(truncatingIfNeeded: low)
    }
    private static let k = primes(64).map { fraction($0, cube: true) }
    private var h = primes(8).map { fraction($0, cube: false) }
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    mutating func update(_ bytes: [UInt8]) {
        length += UInt64(bytes.count)
        pending += bytes
        var offset = 0
        while pending.count - offset >= 64 { compress(offset); offset += 64 }
        pending.removeFirst(offset)
    }

    mutating func finalize() -> [UInt8] {
        let bits = length * 8
        pending.append(0x80)
        while pending.count % 64 != 56 { pending.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { pending.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }
        for offset in stride(from: 0, to: pending.count, by: 64) { compress(offset) }
        return h.flatMap { word in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) } }
    }

    private mutating func compress(_ o: Int) {
        func rotr(_ v: UInt32, _ n: UInt32) -> UInt32 { (v >> n) | (v << (32 - n)) }
        var w = (0..<16).map { i in
            UInt32(pending[o + i * 4]) << 24 | UInt32(pending[o + i * 4 + 1]) << 16
                | UInt32(pending[o + i * 4 + 2]) << 8 | UInt32(pending[o + i * 4 + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w.append(w[i - 16] &+ s0 &+ w[i - 7] &+ s1)
        }
        var v = h
        for i in 0..<64 {
            let s1 = rotr(v[4], 6) ^ rotr(v[4], 11) ^ rotr(v[4], 25)
            let t1 = v[7] &+ s1 &+ ((v[4] & v[5]) ^ (~v[4] & v[6])) &+ Self.k[i] &+ w[i]
            let s0 = rotr(v[0], 2) ^ rotr(v[0], 13) ^ rotr(v[0], 22)
            let t2 = s0 &+ ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]))
            v = [t1 &+ t2, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
        }
        for i in 0..<8 { h[i] = h[i] &+ v[i] }
    }
}
#endif
