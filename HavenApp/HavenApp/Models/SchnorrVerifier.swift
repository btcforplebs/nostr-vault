import CryptoKit
import Foundation

/// Checks a BIP-340 schnorr signature (secp256k1), the kind Nostr uses, in
/// plain Swift: the widget and the tests don't link the Go engine, whose
/// `VerifyEventC` only checks whole events and not a NIP-53 proof.
///
/// Verifying handles no secret, so nothing here needs to run in constant
/// time. Never sign with this code.
enum SchnorrVerifier {
    /// Whether `signature` (64 bytes) is `publicKey`'s (32 bytes) over `message`.
    static func isValid(signature: [UInt8], message: [UInt8], publicKey: [UInt8]) -> Bool {
        guard signature.count == 64, publicKey.count == 32 else { return false }
        let r = U256(signature[0..<32]), s = U256(signature[32..<64])
        guard r < Field.p, s < order, let key = Point(evenYAt: U256(publicKey[...])) else { return false }
        let tag = Array(SHA256.hash(data: Array("BIP0340/challenge".utf8)))
        var e = U256(Array(SHA256.hash(data: tag + tag + signature[0..<32] + publicKey + message))[...])
        if !(e < order) { e = e.minus(order).value }
        // R = s·G - e·P
        guard let found = Point.sum(s, .generator, e.isZero ? e : order.minus(e).value, key).affine else { return false }
        return !found.y.isOdd && found.x == r
    }

    /// The number of points on the curve.
    static let order = U256(0xBFD2_5E8C_D036_4141, 0xBAAE_DCE6_AF48_A03B, 0xFFFF_FFFF_FFFF_FFFE, .max)

    // MARK: - 256-bit numbers

    /// Four 64-bit words, smallest first.
    struct U256: Equatable {
        var a, b, c, d: UInt64

        init(_ a: UInt64, _ b: UInt64 = 0, _ c: UInt64 = 0, _ d: UInt64 = 0) { (self.a, self.b, self.c, self.d) = (a, b, c, d) }

        /// 32 bytes, largest first.
        init(_ bytes: ArraySlice<UInt8>) {
            func word(_ n: Int) -> UInt64 {
                bytes.dropFirst(n * 8).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
            }
            self.init(word(3), word(2), word(1), word(0))
        }

        var isZero: Bool { a | b | c | d == 0 }
        var isOdd: Bool { a & 1 == 1 }

        func bit(_ n: Int) -> Bool {
            let word = n < 64 ? a : n < 128 ? b : n < 192 ? c : d
            return (word >> UInt64(n & 63)) & 1 == 1
        }

        static func < (x: U256, y: U256) -> Bool { x.minus(y).borrow }

        func plus(_ o: U256) -> (value: U256, carry: Bool) {
            var carry: UInt64 = 0
            let w0 = Self.add(a, o.a, &carry), w1 = Self.add(b, o.b, &carry)
            let w2 = Self.add(c, o.c, &carry), w3 = Self.add(d, o.d, &carry)
            return (U256(w0, w1, w2, w3), carry != 0)
        }

        func minus(_ o: U256) -> (value: U256, borrow: Bool) {
            var borrow: UInt64 = 0
            func sub(_ x: UInt64, _ y: UInt64) -> UInt64 {
                let (t, o1) = x.subtractingReportingOverflow(y)
                let (u, o2) = t.subtractingReportingOverflow(borrow)
                borrow = o1 || o2 ? 1 : 0
                return u
            }
            let w0 = sub(a, o.a), w1 = sub(b, o.b), w2 = sub(c, o.c), w3 = sub(d, o.d)
            return (U256(w0, w1, w2, w3), borrow != 0)
        }

        /// x + y + carry, leaving the new carry.
        static func add(_ x: UInt64, _ y: UInt64, _ carry: inout UInt64) -> UInt64 {
            let (t, o1) = x.addingReportingOverflow(y)
            let (u, o2) = t.addingReportingOverflow(carry)
            carry = o1 || o2 ? 1 : 0
            return u
        }

        /// x·y + z + carry, leaving the new high word in `carry`.
        static func mulAdd(_ x: UInt64, _ y: UInt64, _ z: UInt64, _ carry: inout UInt64) -> UInt64 {
            var (high, low) = x.multipliedFullWidth(by: y)
            var over: Bool
            (low, over) = low.addingReportingOverflow(z)
            if over { high &+= 1 }
            (low, over) = low.addingReportingOverflow(carry)
            if over { high &+= 1 }
            carry = high
            return low
        }
    }

    // MARK: - Numbers modulo p

    enum Field {
        /// 2^256 - `fold`.
        static let p = U256(0xFFFF_FFFE_FFFF_FC2F, .max, .max, .max)
        private static let fold: UInt64 = 0x1_0000_03D1

        static func add(_ x: U256, _ y: U256) -> U256 {
            let (sum, carry) = x.plus(y)
            let (less, borrow) = sum.minus(p)
            return carry || !borrow ? less : sum
        }

        static func sub(_ x: U256, _ y: U256) -> U256 {
            let (difference, borrow) = x.minus(y)
            return borrow ? difference.plus(p).value : difference
        }

        static func mul(_ x: U256, _ y: U256) -> U256 {
            // The 512-bit product, one word of `x` at a time.
            func row(_ w: UInt64, _ t0: UInt64, _ t1: UInt64, _ t2: UInt64, _ t3: UInt64)
                -> (UInt64, UInt64, UInt64, UInt64, UInt64) {
                var carry: UInt64 = 0
                let u0 = U256.mulAdd(w, y.a, t0, &carry), u1 = U256.mulAdd(w, y.b, t1, &carry)
                let u2 = U256.mulAdd(w, y.c, t2, &carry), u3 = U256.mulAdd(w, y.d, t3, &carry)
                return (u0, u1, u2, u3, carry)
            }
            let r0 = row(x.a, 0, 0, 0, 0)
            let r1 = row(x.b, r0.1, r0.2, r0.3, r0.4)
            let r2 = row(x.c, r1.1, r1.2, r1.3, r1.4)
            let r3 = row(x.d, r2.1, r2.2, r2.3, r2.4)
            // 2^256 is `fold` modulo p, so the high half folds onto the low one.
            var carry: UInt64 = 0
            let w0 = U256.mulAdd(r3.1, fold, r0.0, &carry), w1 = U256.mulAdd(r3.2, fold, r1.0, &carry)
            let w2 = U256.mulAdd(r3.3, fold, r2.0, &carry), w3 = U256.mulAdd(r3.4, fold, r3.0, &carry)
            // The fifth word is at most 34 bits; its fold fits two words.
            let rest = carry.multipliedFullWidth(by: fold)
            var (sum, over) = U256(w0, w1, w2, w3).plus(U256(rest.low, rest.high))
            if over { sum = sum.plus(U256(fold)).value }
            let (less, borrow) = sum.minus(p)
            return borrow ? sum : less
        }

        static func square(_ x: U256) -> U256 { mul(x, x) }
        static func twice(_ x: U256) -> U256 { add(x, x) }

        static func power(_ x: U256, _ exponent: U256) -> U256 {
            var out = U256(1)
            for n in (0..<256).reversed() {
                out = square(out)
                if exponent.bit(n) { out = mul(out, x) }
            }
            return out
        }

        /// x^(p-2), which is 1/x.
        static func inverse(_ x: U256) -> U256 { power(x, p.minus(U256(2)).value) }

        /// x^((p+1)/4): the square root, when there is one.
        static func root(_ x: U256) -> U256 {
            power(x, U256(0xFFFF_FFFF_BFFF_FF0C, .max, .max, 0x3FFF_FFFF_FFFF_FFFF))
        }
    }

    // MARK: - Points

    /// A point of y² = x³ + 7 as (x/z², y/z³). z is 0 at infinity.
    struct Point {
        var x, y, z: U256

        static let infinity = Point(x: U256(1), y: U256(1), z: U256(0))
        static let generator = Point(
            x: U256(0x59F2_815B_16F8_1798, 0x029B_FCDB_2DCE_28D9, 0x55A0_6295_CE87_0B07, 0x79BE_667E_F9DC_BBAC),
            y: U256(0x9C47_D08F_FB10_D4B8, 0xFD17_B448_A685_5419, 0x5DA4_FBFC_0E11_08A8, 0x483A_DA77_26A3_C465),
            z: U256(1))

        init(x: U256, y: U256, z: U256) { (self.x, self.y, self.z) = (x, y, z) }

        /// The point a 32-byte Nostr key names: that x, with the even y. Nil
        /// when no point has it.
        init?(evenYAt x: U256) {
            guard x < Field.p else { return nil }
            let square = Field.add(Field.mul(Field.square(x), x), U256(7))
            let y = Field.root(square)
            guard Field.square(y) == square else { return nil }
            self.init(x: x, y: y.isOdd ? Field.sub(U256(0), y) : y, z: U256(1))
        }

        /// Plain x and y; nil at infinity.
        var affine: (x: U256, y: U256)? {
            guard !z.isZero else { return nil }
            let inverse = Field.inverse(z), square = Field.square(inverse)
            return (Field.mul(x, square), Field.mul(y, Field.mul(square, inverse)))
        }

        var doubled: Point {
            guard !z.isZero else { return self }
            let yy = Field.square(y), s = Field.twice(Field.twice(Field.mul(x, yy)))
            let xx = Field.square(x), m = Field.add(Field.twice(xx), xx)
            let x3 = Field.sub(Field.square(m), Field.twice(s))
            let yyyy8 = Field.twice(Field.twice(Field.twice(Field.square(yy))))
            return Point(x: x3, y: Field.sub(Field.mul(m, Field.sub(s, x3)), yyyy8), z: Field.twice(Field.mul(y, z)))
        }

        func plus(_ o: Point) -> Point {
            if z.isZero { return o }
            if o.z.isZero { return self }
            let zz = Field.square(z), ozz = Field.square(o.z)
            let u1 = Field.mul(x, ozz), u2 = Field.mul(o.x, zz)
            let s1 = Field.mul(y, Field.mul(ozz, o.z)), s2 = Field.mul(o.y, Field.mul(zz, z))
            if u1 == u2 { return s1 == s2 ? doubled : .infinity }
            let h = Field.sub(u2, u1), r = Field.sub(s2, s1)
            let hh = Field.square(h), hhh = Field.mul(hh, h), v = Field.mul(u1, hh)
            let x3 = Field.sub(Field.sub(Field.square(r), hhh), Field.twice(v))
            return Point(x: x3, y: Field.sub(Field.mul(r, Field.sub(v, x3)), Field.mul(s1, hhh)),
                         z: Field.mul(Field.mul(z, o.z), h))
        }

        /// m·P + n·Q, one pass over the bits of both.
        static func sum(_ m: U256, _ p: Point, _ n: U256, _ q: Point) -> Point {
            let both = p.plus(q)
            var out = Point.infinity
            for i in (0..<256).reversed() {
                out = out.doubled
                switch (m.bit(i), n.bit(i)) {
                case (true, true): out = out.plus(both)
                case (true, false): out = out.plus(p)
                case (false, true): out = out.plus(q)
                case (false, false): break
                }
            }
            return out
        }
    }
}
