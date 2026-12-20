import CryptoKit
import Foundation

// The encodings and the cryptography of the Companion protocol, which the Remote in Control Center speaks to an Apple TV:
// OPACK for the messages, TLV8 inside the pairing messages, and HomeKit's pairing (SRP-6a with the 3072-bit group of
// RFC 5054 and SHA-512, Ed25519, X25519, HKDF-SHA512 and ChaCha20-Poly1305). It follows pyatv 0.18, byte for byte where
// the Apple TV could tell a difference, and `--tv-selftest` checks it against values that pyatv computed.

// MARK: - Big integers

/// An unsigned integer of any size, in little-endian 64-bit words, for the SRP arithmetic of the pairing.
struct ATVBigUInt: Comparable {
    /// Little endian, without zero words at the top.
    private(set) var words: [UInt64]

    init(words: [UInt64]) {
        self.words = words
        while self.words.last == 0 { self.words.removeLast() }
    }

    init(_ value: UInt64) { self.init(words: [value]) }

    /// From big-endian bytes.
    init(bytes: some Collection<UInt8>) {
        let array = Array(bytes)
        var words = [UInt64](repeating: 0, count: (array.count + 7) / 8)
        for (index, byte) in array.reversed().enumerated() {
            words[index / 8] |= UInt64(byte) << UInt64((index % 8) * 8)
        }
        self.init(words: words)
    }

    init?(hex: String) {
        let digits = hex.filter { !$0.isWhitespace }
        guard digits.count % 2 == 0, let data = Data(hexString: digits) else { return nil }
        self.init(bytes: data)
    }

    var isZero: Bool { words.isEmpty }

    var bitWidth: Int {
        guard let top = words.last else { return 0 }
        return words.count * 64 - top.leadingZeroBitCount
    }

    func bit(_ index: Int) -> Bool {
        let word = index / 64
        return word < words.count && words[word] >> UInt64(index % 64) & 1 == 1
    }

    /// Big-endian bytes without leading zeros, and one zero byte for zero, as Python's srptools writes them. With
    /// `padded`, zeros in front up to that length.
    func bytes(padded length: Int = 0) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(words.count * 8)
        for word in words.reversed() {
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: word >> UInt64(shift))) }
        }
        var minimal = Array(out.drop { $0 == 0 })
        if minimal.isEmpty { minimal = [0] }
        if minimal.count < length { minimal = [UInt8](repeating: 0, count: length - minimal.count) + minimal }
        return Data(minimal)
    }

    static func < (a: ATVBigUInt, b: ATVBigUInt) -> Bool { less(a.words, b.words) }

    private static func less(_ a: [UInt64], _ b: [UInt64]) -> Bool {
        let a = trimmed(a), b = trimmed(b)
        if a.count != b.count { return a.count < b.count }
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    private static func trimmed(_ words: [UInt64]) -> ArraySlice<UInt64> {
        var end = words.count
        while end > 0, words[end - 1] == 0 { end -= 1 }
        return words[0 ..< end]
    }

    static func + (a: ATVBigUInt, b: ATVBigUInt) -> ATVBigUInt {
        let count = max(a.words.count, b.words.count)
        var result = [UInt64]()
        result.reserveCapacity(count + 1)
        var carry: UInt64 = 0
        for i in 0 ..< count {
            let (s1, o1) = (i < a.words.count ? a.words[i] : 0).addingReportingOverflow(i < b.words.count ? b.words[i] : 0)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            result.append(s2)
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        result.append(carry)
        return ATVBigUInt(words: result)
    }

    /// `a - b`, for `a >= b` only.
    static func - (a: ATVBigUInt, b: ATVBigUInt) -> ATVBigUInt {
        var result = a.words
        var borrow: UInt64 = 0
        for i in 0 ..< result.count {
            let (d1, o1) = result[i].subtractingReportingOverflow(i < b.words.count ? b.words[i] : 0)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            result[i] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        precondition(borrow == 0 && b.words.count <= a.words.count, "negative result")
        return ATVBigUInt(words: result)
    }

    static func * (a: ATVBigUInt, b: ATVBigUInt) -> ATVBigUInt {
        guard !a.isZero, !b.isZero else { return ATVBigUInt(words: []) }
        var result = [UInt64](repeating: 0, count: a.words.count + b.words.count)
        for i in 0 ..< a.words.count {
            var carry: UInt64 = 0
            for j in 0 ..< b.words.count {
                let (hi, lo) = a.words[i].multipliedFullWidth(by: b.words[j])
                let (s1, o1) = result[i + j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                result[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            result[i + b.words.count] = carry
        }
        return ATVBigUInt(words: result)
    }

    /// The remainder, by shifting and subtracting one bit at a time: slow, but only used a few times for each pairing.
    static func % (a: ATVBigUInt, m: ATVBigUInt) -> ATVBigUInt {
        precondition(!m.isZero, "division by zero")
        guard !(a < m) else { return a }
        var remainder = [UInt64](repeating: 0, count: m.words.count + 1)
        for i in stride(from: a.bitWidth - 1, through: 0, by: -1) {
            // remainder = remainder * 2 + bit
            var carry: UInt64 = a.bit(i) ? 1 : 0
            for w in 0 ..< remainder.count {
                let next = remainder[w] >> 63
                remainder[w] = remainder[w] << 1 | carry
                carry = next
            }
            if !less(remainder, m.words) {
                var borrow: UInt64 = 0
                for w in 0 ..< remainder.count {
                    let (d1, o1) = remainder[w].subtractingReportingOverflow(w < m.words.count ? m.words[w] : 0)
                    let (d2, o2) = d1.subtractingReportingOverflow(borrow)
                    remainder[w] = d2
                    borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
                }
            }
        }
        return ATVBigUInt(words: remainder)
    }

    static func ^ (a: ATVBigUInt, b: ATVBigUInt) -> ATVBigUInt {
        ATVBigUInt(words: (0 ..< max(a.words.count, b.words.count)).map {
            ($0 < a.words.count ? a.words[$0] : 0) ^ ($0 < b.words.count ? b.words[$0] : 0)
        })
    }

    /// `self ^ exponent mod modulus` for an odd modulus, with Montgomery multiplication.
    func power(_ exponent: ATVBigUInt, modulus: ATVBigUInt) -> ATVBigUInt {
        precondition(modulus.words.first.map { $0 & 1 == 1 } == true, "the modulus must be odd")
        let n = modulus.words
        let count = n.count
        // -n⁻¹ mod 2⁶⁴, by Newton's iteration: each step doubles the bits that are right.
        var inverse: UInt64 = 1
        for _ in 0 ..< 6 { inverse = inverse &* (2 &- n[0] &* inverse) }
        let n0 = 0 &- inverse

        func padded(_ value: ATVBigUInt) -> [UInt64] { value.words + [UInt64](repeating: 0, count: count - value.words.count) }

        /// a·b·R⁻¹ mod n, for a and b below n (coarsely integrated operand scanning).
        func multiply(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
            var t = [UInt64](repeating: 0, count: count + 2)
            for i in 0 ..< count {
                var carry: UInt64 = 0
                let bi = b[i]
                for j in 0 ..< count {
                    let (hi, lo) = a[j].multipliedFullWidth(by: bi)
                    let (s1, o1) = t[j].addingReportingOverflow(lo)
                    let (s2, o2) = s1.addingReportingOverflow(carry)
                    t[j] = s2
                    carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
                }
                let (top, overflow) = t[count].addingReportingOverflow(carry)
                t[count] = top
                t[count + 1] = overflow ? 1 : 0

                let m = t[0] &* n0
                let (hi0, lo0) = m.multipliedFullWidth(by: n[0])
                carry = hi0 &+ (t[0].addingReportingOverflow(lo0).overflow ? 1 : 0)
                for j in 1 ..< max(count, 1) {
                    let (hi, lo) = m.multipliedFullWidth(by: n[j])
                    let (s1, o1) = t[j].addingReportingOverflow(lo)
                    let (s2, o2) = s1.addingReportingOverflow(carry)
                    t[j - 1] = s2
                    carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
                }
                let (last, o3) = t[count].addingReportingOverflow(carry)
                t[count - 1] = last
                t[count] = t[count + 1] &+ (o3 ? 1 : 0)
            }
            var result = Array(t[0 ..< count])
            if t[count] != 0 || !ATVBigUInt.less(result, n) {
                var borrow: UInt64 = 0
                for j in 0 ..< count {
                    let (d1, o1) = result[j].subtractingReportingOverflow(n[j])
                    let (d2, o2) = d1.subtractingReportingOverflow(borrow)
                    result[j] = d2
                    borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
                }
            }
            return result
        }

        var rr = [UInt64](repeating: 0, count: 2 * count)
        rr.append(1)
        let r2 = padded(ATVBigUInt(words: rr) % modulus)
        let base = multiply(padded(self % modulus), r2)
        var x = multiply(padded(ATVBigUInt(1)), r2)
        for i in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            x = multiply(x, x)
            if exponent.bit(i) { x = multiply(x, base) }
        }
        return ATVBigUInt(words: multiply(x, padded(ATVBigUInt(1))))
    }
}

extension Data {
    init?(hexString: String) {
        var bytes = [UInt8]()
        bytes.reserveCapacity(hexString.count / 2)
        var high: UInt8?
        for character in hexString {
            guard let nibble = character.hexDigitValue else { return nil }
            if let h = high {
                bytes.append(h << 4 | UInt8(nibble))
                high = nil
            } else {
                high = UInt8(nibble)
            }
        }
        guard high == nil else { return nil }
        self.init(bytes)
    }

    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

// MARK: - SRP

/// The client's side of SRP-6a as HomeKit's pair setup uses it: the user is `Pair-Setup`, the password is the PIN on
/// the TV, and the group is the 3072-bit one of RFC 5054 with SHA-512. The values are hashed the way pyatv's srptools
/// hashes them (integers without leading zero bytes), which the Apple TV accepts.
enum HAPSRP {
    static let prime = ATVBigUInt(hex: """
    FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6D\
    F25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D\
    C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08\
    CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510\
    15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E0\
    4A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB31\
    43DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
    """)!
    static let generator = ATVBigUInt(5)
    static let user = "Pair-Setup"
    /// The bytes of a value of the group.
    static let length = 384

    struct Answer {
        /// The client's public value and proof, sent in M3.
        let publicKey: Data
        let proof: Data
        /// The session key, from which the keys of M5 and M6 are derived.
        let sessionKey: Data
        /// The proof that the TV sends back in M4.
        let serverProof: Data
    }

    enum Failure: Error { case badServerKey }

    static func hash(_ parts: Data...) -> Data {
        var sha = SHA512()
        for part in parts { sha.update(data: part) }
        return Data(sha.finalize())
    }

    private static func number(_ data: Data) -> ATVBigUInt { ATVBigUInt(bytes: data) }

    /// The answer to the salt and public value of M2. A random private value is drawn again until the public value and
    /// the shared secret fill all 384 bytes, so that hashing them with or without leading zeros gives the same result
    /// on both sides. A test passes its own `privateKey`.
    static func answer(pin: String, salt: Data, serverPublic: Data, privateKey fixed: Data? = nil) throws -> Answer {
        let b = number(serverPublic)
        guard !(b % prime).isZero else { throw Failure.badServerKey }
        let k = number(hash(prime.bytes(), generator.bytes(padded: length)))
        let x = number(hash(salt, hash(Data("\(user):\(pin)".utf8))))
        let v = generator.power(x, modulus: prime)
        let kv = (k * v) % prime

        for _ in 0 ..< 16 {
            let privateBytes = fixed ?? Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) })
            let a = number(privateBytes)
            let publicKey = generator.power(a, modulus: prime)
            let u = number(hash(publicKey.bytes(padded: length), b.bytes(padded: length)))
            let base = ((b % prime) + prime - kv) % prime
            let secret = base.power(a + u * x, modulus: prime)
            if fixed == nil, publicKey.bytes().count < length || secret.bytes().count < length { continue }

            let sessionKey = hash(secret.bytes())
            let groupHash = number(hash(prime.bytes())) ^ number(hash(generator.bytes()))
            let proof = hash(groupHash.bytes(), number(hash(Data(user.utf8))).bytes(), salt, publicKey.bytes(), b.bytes(), sessionKey)
            let serverProof = hash(publicKey.bytes(), proof, sessionKey)
            return Answer(publicKey: publicKey.bytes(), proof: proof, sessionKey: sessionKey, serverProof: serverProof)
        }
        throw Failure.badServerKey
    }
}

// MARK: - TLV8

/// The type-length-value pairs inside HomeKit's pairing messages. A value longer than 255 bytes is split over several
/// pairs with the same type, which reading joins again.
enum TLV8 {
    enum Tag: UInt8 {
        case method = 0x00, identifier = 0x01, salt = 0x02, publicKey = 0x03, proof = 0x04, encryptedData = 0x05
        case seqNo = 0x06, error = 0x07, backOff = 0x08, signature = 0x0A, name = 0x11
    }

    static func encode(_ items: [(Tag, Data)]) -> Data {
        var out = Data()
        for (tag, value) in items {
            var rest = value[...]
            repeat {
                let chunk = rest.prefix(255)
                out.append(tag.rawValue)
                out.append(UInt8(chunk.count))
                out.append(contentsOf: chunk)
                rest = rest.dropFirst(chunk.count)
            } while !rest.isEmpty
        }
        return out
    }

    static func decode(_ data: Data) -> [UInt8: Data] {
        var result: [UInt8: Data] = [:]
        let bytes = [UInt8](data)
        var i = 0
        while i + 2 <= bytes.count {
            let tag = bytes[i]
            let length = Int(bytes[i + 1])
            let end = min(i + 2 + length, bytes.count)
            result[tag, default: Data()].append(contentsOf: bytes[(i + 2) ..< end])
            i = end
        }
        return result
    }
}

// MARK: - OPACK

/// Apple's binary encoding for the messages of the Companion protocol, as pyatv reads and writes it. Strings, data and
/// numbers that come again in one message are written as a reference to the first time.
indirect enum OPACK: Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case float(Double)
    case string(String)
    case data(Data)
    case uuid(UUID)
    case array([OPACK])
    case dict([Entry])

    struct Entry: Equatable {
        var key: OPACK
        var value: OPACK

        init(_ key: OPACK, _ value: OPACK) {
            self.key = key
            self.value = value
        }

        init(_ key: String, _ value: OPACK) { self.init(.string(key), value) }
    }

    enum Failure: Error { case truncated, unknownTag(UInt8), badReference(Int), notUTF8 }

    subscript(key: String) -> OPACK? {
        guard case let .dict(entries) = self else { return nil }
        return entries.first { $0.key == .string(key) }?.value
    }

    var string: String? { if case let .string(value) = self { value } else { nil } }
    var int: Int? { if case let .int(value) = self { value } else { nil } }
    var data: Data? { if case let .data(value) = self { value } else { nil } }
    var entries: [Entry]? { if case let .dict(value) = self { value } else { nil } }

    // MARK: Writing

    func encoded() -> Data {
        var table: [Data] = []
        return Self.pack(self, &table)
    }

    private static func littleEndian(_ value: UInt64, _ count: Int) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) })
    }

    private static func pack(_ value: OPACK, _ table: inout [Data]) -> Data {
        var bytes: Data
        // Lists and dictionaries never go in the table, as in pyatv's reader. pyatv's writer adds them, so a reference
        // that comes after a list points one entry further than the reader looks.
        var container = false
        switch value {
        case .null: bytes = Data([0x04])
        case let .bool(on): bytes = Data([on ? 0x01 : 0x02])
        case let .uuid(uuid): bytes = Data([0x05]) + withUnsafeBytes(of: uuid.uuid) { Data($0) }
        case let .int(number):
            if number >= 0, number < 0x28 {
                bytes = Data([UInt8(number + 8)])
            } else if number >= 0, number <= 0xFF {
                bytes = Data([0x30]) + littleEndian(UInt64(number), 1)
            } else if number >= 0, number <= 0xFFFF {
                bytes = Data([0x31]) + littleEndian(UInt64(number), 2)
            } else if number >= 0, number <= 0xFFFF_FFFF {
                bytes = Data([0x32]) + littleEndian(UInt64(number), 4)
            } else {
                bytes = Data([0x33]) + littleEndian(UInt64(bitPattern: Int64(number)), 8)
            }
        case let .float(number): bytes = Data([0x36]) + littleEndian(number.bitPattern, 8)
        case let .string(text):
            let utf8 = Data(text.utf8)
            bytes = sized(utf8, small: 0x40, smallLimit: 0x20, tags: [0x61, 0x62, 0x63, 0x64], widths: [1, 2, 3, 4])
        case let .data(data):
            bytes = sized(data, small: 0x70, smallLimit: 0x20, tags: [0x91, 0x92, 0x93, 0x94], widths: [1, 2, 4, 8])
        case let .array(items):
            bytes = Data([0xD0 + UInt8(min(items.count, 0xF))])
            for item in items { bytes += pack(item, &table) }
            if items.count >= 0xF { bytes.append(0x03) }
            container = true
        case let .dict(entries):
            bytes = Data([0xE0 + UInt8(min(entries.count, 0xF))])
            for entry in entries { bytes += pack(entry.key, &table) + pack(entry.value, &table) }
            if entries.count >= 0xF { bytes.append(0x03) }
            container = true
        }

        if container {
            return bytes
        } else if let index = table.firstIndex(of: bytes) {
            if index < 0x21 {
                bytes = Data([0xA0 + UInt8(index)])
            } else if index <= 0xFF {
                bytes = Data([0xC1]) + littleEndian(UInt64(index), 1)
            } else if index <= 0xFFFF {
                bytes = Data([0xC2]) + littleEndian(UInt64(index), 2)
            } else {
                bytes = Data([0xC3]) + littleEndian(UInt64(index), 4)
            }
        } else if bytes.count > 1 {
            table.append(bytes)
        }
        return bytes
    }

    private static func sized(_ payload: Data, small: UInt8, smallLimit: Int, tags: [UInt8], widths: [Int]) -> Data {
        if payload.count <= smallLimit { return Data([small + UInt8(payload.count)]) + payload }
        for (tag, width) in zip(tags, widths) where width >= 8 || payload.count < 1 << (width * 8) {
            return Data([tag]) + littleEndian(UInt64(payload.count), width) + payload
        }
        return Data([tags.last!]) + littleEndian(UInt64(payload.count), widths.last!) + payload
    }

    // MARK: Reading

    static func decode(_ data: Data) throws -> OPACK {
        var reader = Reader(bytes: [UInt8](data))
        return try reader.value()
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0
        var table: [OPACK] = []

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, position + count <= bytes.count else { throw Failure.truncated }
            defer { position += count }
            return bytes[position ..< position + count]
        }

        mutating func integer(_ count: Int) throws -> UInt64 {
            try take(count).enumerated().reduce(0) { $0 | UInt64($1.element) << UInt64($1.offset * 8) }
        }

        mutating func value() throws -> OPACK {
            let tag = try take(1).first!
            var result: OPACK
            var keep = true
            switch tag {
            case 0x01: (result, keep) = (.bool(true), false)
            case 0x02: (result, keep) = (.bool(false), false)
            case 0x04: (result, keep) = (.null, false)
            case 0x05:
                let raw = Array(try take(16))
                result = .uuid(UUID(uuid: (raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
                                           raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15])))
            case 0x06: result = .int(Int(truncatingIfNeeded: try integer(8)))
            case 0x08 ... 0x2F: (result, keep) = (.int(Int(tag) - 8), false)
            case 0x35: result = .float(Double(Float(bitPattern: UInt32(try integer(4)))))
            case 0x36: result = .float(Double(bitPattern: try integer(8)))
            case 0x30 ... 0x33: result = .int(Int(truncatingIfNeeded: try integer(1 << Int(tag & 0xF))))
            case 0x40 ... 0x60:
                guard let text = String(bytes: try take(Int(tag) - 0x40), encoding: .utf8) else { throw Failure.notUTF8 }
                result = .string(text)
            case 0x61 ... 0x64:
                let length = Int(try integer(Int(tag & 0xF)))
                guard let text = String(bytes: try take(length), encoding: .utf8) else { throw Failure.notUTF8 }
                result = .string(text)
            case 0x70 ... 0x90: result = .data(Data(try take(Int(tag) - 0x70)))
            case 0x91 ... 0x94:
                let length = Int(truncatingIfNeeded: try integer(1 << (Int(tag & 0xF) - 1)))
                result = .data(Data(try take(length)))
            case 0xA0 ... 0xC0:
                let index = Int(tag) - 0xA0
                guard index < table.count else { throw Failure.badReference(index) }
                result = table[index]
            case 0xC1 ... 0xC4:
                let index = Int(truncatingIfNeeded: try integer(Int(tag) - 0xC0))
                guard index < table.count else { throw Failure.badReference(index) }
                result = table[index]
            case 0xD0 ... 0xDF:
                var items: [OPACK] = []
                if tag & 0xF == 0xF {
                    while try peek() != 0x03 { items.append(try value()) }
                    position += 1
                } else {
                    for _ in 0 ..< Int(tag & 0xF) { items.append(try value()) }
                }
                (result, keep) = (.array(items), false)
            case 0xE0 ... 0xFF:
                var entries: [Entry] = []
                if tag & 0xF == 0xF {
                    while try peek() != 0x03 {
                        let key = try value()
                        entries.append(Entry(key, try value()))
                    }
                    position += 1
                } else {
                    for _ in 0 ..< Int(tag & 0xF) {
                        let key = try value()
                        entries.append(Entry(key, try value()))
                    }
                }
                (result, keep) = (.dict(entries), false)
            default: throw Failure.unknownTag(tag)
            }
            if keep, !table.contains(result) { table.append(result) }
            return result
        }

        func peek() throws -> UInt8 {
            guard position < bytes.count else { throw Failure.truncated }
            return bytes[position]
        }
    }
}

extension OPACK: CustomStringConvertible {
    /// For tests and the probe: data shows as its length only, so no key ever lands in a log.
    var description: String {
        switch self {
        case .null: "null"
        case let .bool(on): on ? "true" : "false"
        case let .int(number): "\(number)"
        case let .float(number): "\(number)"
        case let .string(text): "\"\(text)\""
        case let .data(data): "<\(data.count) bytes>"
        case let .uuid(uuid): uuid.uuidString
        case let .array(items): "[" + items.map(\.description).joined(separator: ", ") + "]"
        case let .dict(entries): "{" + entries.map { "\($0.key): \($0.value)" }.joined(separator: ", ") + "}"
        }
    }
}

// MARK: - HomeKit pairing

/// The keys and identifiers of a pairing, in pyatv's text form: the TV's long-term public key, our long-term secret key
/// (an Ed25519 seed), the TV's identifier and ours, each in hex, joined by colons.
struct HAPCredentials: Equatable {
    let tvPublicKey: Data
    let secretKey: Data
    let tvID: Data
    let clientID: Data

    init(tvPublicKey: Data, secretKey: Data, tvID: Data, clientID: Data) {
        self.tvPublicKey = tvPublicKey
        self.secretKey = secretKey
        self.tvID = tvID
        self.clientID = clientID
    }

    init?(string: String) {
        let parts = string.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, let ltpk = Data(hexString: String(parts[0])), let ltsk = Data(hexString: String(parts[1])),
              let tv = Data(hexString: String(parts[2])), let client = Data(hexString: String(parts[3])),
              ltpk.count == 32, ltsk.count == 32, !tv.isEmpty, !client.isEmpty
        else { return nil }
        self.init(tvPublicKey: ltpk, secretKey: ltsk, tvID: tv, clientID: client)
    }

    var string: String { [tvPublicKey, secretKey, tvID, clientID].map(\.hexString).joined(separator: ":") }

    /// The TV's identifier as text, the same UUID that it announces as `rpMRtID` on the network.
    var tvIdentifier: String { String(decoding: tvID, as: UTF8.self) }
}

enum HAPCrypto {
    static func hkdf(_ input: Data, salt: String, info: String) -> Data {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: Data(salt.utf8), info: Data(info.utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    /// The nonce of a pairing message, like `PV-Msg02`: four zero bytes and the eight bytes of the label.
    static func nonce(_ label: String) -> Data { Data(count: 4) + Data(label.utf8) }

    static func seal(_ plain: Data, key: Data, nonce: Data, aad: Data = Data()) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: SymmetricKey(data: key), nonce: ChaChaPoly.Nonce(data: nonce), authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: Data, nonce: Data, aad: Data = Data()) throws -> Data {
        guard sealed.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: aad)
    }
}

/// The encryption of Companion frames after pair verify: ChaCha20-Poly1305 with a counter for each direction as the
/// nonce (12 bytes, little endian) and the frame's four-byte header as the authenticated data.
struct CompanionCipher {
    let outKey: Data
    let inKey: Data
    private(set) var outCounter: UInt64 = 0
    private(set) var inCounter: UInt64 = 0

    init(outKey: Data, inKey: Data) {
        self.outKey = outKey
        self.inKey = inKey
    }

    static func nonce(_ counter: UInt64) -> Data { Data((0 ..< 12).map { $0 < 8 ? UInt8(truncatingIfNeeded: counter >> UInt64($0 * 8)) : 0 }) }

    mutating func encrypt(_ payload: Data, header: Data) throws -> Data {
        defer { outCounter += 1 }
        return try HAPCrypto.seal(payload, key: outKey, nonce: Self.nonce(outCounter), aad: header)
    }

    mutating func decrypt(_ payload: Data, header: Data) throws -> Data {
        defer { inCounter += 1 }
        return try HAPCrypto.open(payload, key: inKey, nonce: Self.nonce(inCounter), aad: header)
    }
}

enum HAPPairingError: Error, Equatable {
    case wrongIdentifier, badSignature, decrypt, missing(String), wrongProof
}

/// Pair verify, which starts every connection to a paired TV: an X25519 exchange that each side signs with its
/// long-term Ed25519 key, from which the keys of the session are derived.
struct HAPPairVerify {
    let credentials: HAPCredentials
    let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private(set) var shared: Data?

    init(credentials: HAPCredentials, ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()) {
        self.credentials = credentials
        self.ephemeral = ephemeral
    }

    var publicKey: Data { ephemeral.publicKey.rawRepresentation }

    /// Checks the TV's M2 and makes the encrypted part of M3.
    mutating func respond(tvPublic: Data, encrypted: Data) throws -> Data {
        let tvKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: tvPublic)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: tvKey).withUnsafeBytes { Data($0) }
        self.shared = shared
        let key = HAPCrypto.hkdf(shared, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
        guard let plain = try? HAPCrypto.open(encrypted, key: key, nonce: HAPCrypto.nonce("PV-Msg02")) else { throw HAPPairingError.decrypt }
        let tlv = TLV8.decode(plain)
        guard let identifier = tlv[TLV8.Tag.identifier.rawValue], let signature = tlv[TLV8.Tag.signature.rawValue] else {
            throw HAPPairingError.missing("identifier or signature")
        }
        guard identifier == credentials.tvID else { throw HAPPairingError.wrongIdentifier }
        let tvLongTerm = try Curve25519.Signing.PublicKey(rawRepresentation: credentials.tvPublicKey)
        guard tvLongTerm.isValidSignature(signature, for: tvPublic + identifier + publicKey) else { throw HAPPairingError.badSignature }

        let signing = try Curve25519.Signing.PrivateKey(rawRepresentation: credentials.secretKey)
        let ourSignature = try signing.signature(for: publicKey + credentials.clientID + tvPublic)
        let reply = TLV8.encode([(.identifier, credentials.clientID), (.signature, ourSignature)])
        return try HAPCrypto.seal(reply, key: key, nonce: HAPCrypto.nonce("PV-Msg03"))
    }

    /// The keys of the session: what we send, then what the TV sends.
    func sessionKeys() -> (output: Data, input: Data)? {
        guard let shared else { return nil }
        return (HAPCrypto.hkdf(shared, salt: "", info: "ClientEncrypt-main"), HAPCrypto.hkdf(shared, salt: "", info: "ServerEncrypt-main"))
    }
}

/// Pair setup with the PIN that the TV shows: SRP proves that both sides know the PIN, then each side sends its
/// long-term Ed25519 key, encrypted with a key from SRP's session key.
struct HAPPairSetup {
    /// Our identifier for this pairing, a UUID as text, which the TV keeps with our key.
    let pairingID: Data
    let signing: Curve25519.Signing.PrivateKey
    private(set) var srp: HAPSRP.Answer?

    init(pairingID: Data = Data(UUID().uuidString.utf8), signing: Curve25519.Signing.PrivateKey = .init()) {
        self.pairingID = pairingID
        self.signing = signing
    }

    /// M3: our public value and proof, for the TV's salt and public value of M2.
    mutating func proof(pin: String, salt: Data, tvPublic: Data, privateKey: Data? = nil) throws -> (publicKey: Data, proof: Data) {
        let answer = try HAPSRP.answer(pin: pin, salt: salt, serverPublic: tvPublic, privateKey: privateKey)
        srp = answer
        return (answer.publicKey, answer.proof)
    }

    /// M4: the TV's proof that it knows the PIN too.
    func check(tvProof: Data) throws {
        guard let srp, tvProof == srp.serverProof else { throw HAPPairingError.wrongProof }
    }

    private var encryptKey: Data? { srp.map { HAPCrypto.hkdf($0.sessionKey, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info") } }

    /// M5: our identifier, long-term public key and their signature, with the name that the TV lists the pairing under.
    func exchange(name: String) throws -> Data {
        guard let srp, let key = encryptKey else { throw HAPPairingError.missing("session key") }
        let controllerX = HAPCrypto.hkdf(srp.sessionKey, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info")
        let publicKey = signing.publicKey.rawRepresentation
        let signature = try signing.signature(for: controllerX + pairingID + publicKey)
        let tlv = TLV8.encode([
            (.identifier, pairingID), (.publicKey, publicKey), (.signature, signature),
            (.name, OPACK.dict([.init("name", .string(name))]).encoded()),
        ])
        return try HAPCrypto.seal(tlv, key: key, nonce: HAPCrypto.nonce("PS-Msg05"))
    }

    /// M6: the TV's identifier and long-term public key, which make the credentials with ours. `signatureValid` says
    /// whether the TV signed them the way HomeKit accessories do; pyatv doesn't check it, so a mismatch is logged
    /// rather than refused.
    func credentials(from encrypted: Data) throws -> (credentials: HAPCredentials, signatureValid: Bool) {
        guard let srp, let key = encryptKey else { throw HAPPairingError.missing("session key") }
        guard let plain = try? HAPCrypto.open(encrypted, key: key, nonce: HAPCrypto.nonce("PS-Msg06")) else { throw HAPPairingError.decrypt }
        let tlv = TLV8.decode(plain)
        guard let identifier = tlv[TLV8.Tag.identifier.rawValue], let tvKey = tlv[TLV8.Tag.publicKey.rawValue], tvKey.count == 32 else {
            throw HAPPairingError.missing("identifier or public key")
        }
        var valid = false
        if let signature = tlv[TLV8.Tag.signature.rawValue], let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: tvKey) {
            let accessoryX = HAPCrypto.hkdf(srp.sessionKey, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info")
            valid = publicKey.isValidSignature(signature, for: accessoryX + identifier + tvKey)
        }
        let credentials = HAPCredentials(tvPublicKey: tvKey, secretKey: signing.rawRepresentation, tvID: identifier, clientID: pairingID)
        return (credentials, valid)
    }
}
