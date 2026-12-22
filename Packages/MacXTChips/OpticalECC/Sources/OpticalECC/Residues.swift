// What is wrong with a codeword. Its 36 bytes are a polynomial that has the roots 1, 2, 4 and 8;
// the values it takes there instead of 0 are all there is to know about its errors, and all there
// is to do: the check bytes are those that make the four values 0, and an error of one or two
// bytes can be worked out from them. CLEANROOM_SPEC.md, 3.2.

/// The four values, for eight codewords at once.
struct Residues {
    private(set) var at1: Eight = 0, at2: Eight = 0, at4: Eight = 0, at8: Eight = 0

    /// The next byte of every codeword, the first being that of the highest power.
    @inline(__always) mutating func take(_ bytes: Eight) {
        at1 = at1 ^ bytes
        at2 = at2.doubled ^ bytes
        at4 = at4.doubled.doubled ^ bytes
        at8 = at8.doubled.doubled.doubled ^ bytes
    }

    var areZero: Bool { at1 | at2 | at4 | at8 == 0 }

    subscript(lane: Int) -> Fault.Values { (at1[lane], at2[lane], at4[lane], at8[lane]) }

    /// The four check bytes of every codeword, once its 32 others and four zeros were taken.
    var checkBytes: [Eight] {
        var bytes = [Eight](repeating: 0, count: Codeword.checkCount)
        for (root, value) in [at1, at2, at4, at8].enumerated() {
            // The value times each power of 2 in turn, added wherever a factor has that bit.
            var multiple = value
            for bit in 0..<8 {
                for index in bytes.indices where Codeword.checkFactors[index][root] >> bit & 1 != 0 { bytes[index] ^= multiple }
                multiple = multiple.doubled
            }
        }
        return bytes
    }
}

enum Codeword {
    static let dataCount = 32, checkCount = 4
    static let count = dataCount + checkCount

    /// Check byte i is the sum over the roots r of factor[i][r] times the value at r. The byte
    /// stands at the power x = 2^(3 - i) and adds x^r to root 2^r's value for each unit of it, so
    /// its factors are the coefficients of the polynomial that is 1 at x and 0 at the other three
    /// bytes' places.
    fileprivate static let checkFactors: [[UInt8]] = (0..<checkCount).map { index in
        let places = (0..<checkCount).map { Field.power(checkCount - 1 - $0) }
        var polynomial: [UInt8] = [1]
        for other in places where other != places[index] {
            // Times (z + other) / (place + other), lowest coefficient first.
            let scale = places[index] ^ other
            polynomial = zip([0] + polynomial, polynomial + [0]).map { shifted, kept in
                Field.divide(shifted ^ Field.multiply(kept, other), scale)
            }
        }
        return polynomial
    }
}

/// What a codeword's four values say of it.
enum Fault: Equatable {
    typealias Values = (UInt8, UInt8, UInt8, UInt8)
    /// A byte, by its place in the codeword, and what to add to it.
    struct Repair: Equatable { let place: Int, change: UInt8 }

    case none
    case one(Repair)
    case two(Repair, Repair)
    /// No change of one or two bytes puts it right.
    case beyondRepair

    /// An error e in the byte that stands at the power k adds e, eX, eX^2 and eX^3 to the four
    /// values, X being 2^k.
    init(_ values: Values) {
        let (s0, s1, s2, s3) = values
        if s0 | s1 | s2 | s3 == 0 {
            self = .none
        } else if s0 != 0, s1 != 0, Field.multiply(s1, s1) == Field.multiply(s0, s2), Field.multiply(s1, s2) == Field.multiply(s0, s3) {
            // One ratio all along: one error, and the ratio is its X.
            guard let place = Self.place(of: Field.divide(s1, s0)) else { self = .beyondRepair; return }
            self = .one(Repair(place: place, change: s0))
        } else {
            self = Self.pair(s0, s1, s2, s3)
        }
    }

    /// The place whose X this is; nil if that is before the codeword's first byte.
    private static func place(of x: UInt8) -> Int? {
        let place = Codeword.count - 1 - Field.exponent(x)
        return place >= 0 ? place : nil
    }

    /// Two errors: their X are the roots of X^2 + sum X + product, and that polynomial takes each
    /// two of the values in a row to the next.
    private static func pair(_ s0: UInt8, _ s1: UInt8, _ s2: UInt8, _ s3: UInt8) -> Fault {
        let determinant = Field.multiply(s0, s2) ^ Field.multiply(s1, s1)
        guard determinant != 0 else { return .beyondRepair }
        let sum = Field.divide(Field.multiply(s0, s3) ^ Field.multiply(s1, s2), determinant)
        let product = Field.divide(Field.multiply(s1, s3) ^ Field.multiply(s2, s2), determinant)
        guard sum != 0, product != 0 else { return .beyondRepair }
        for first in 0..<Codeword.count {
            let x = Field.power(Codeword.count - 1 - first), y = x ^ sum
            guard Field.multiply(x, y) == product else { continue }
            guard let second = place(of: y) else { return .beyondRepair }
            let change = Field.divide(s1 ^ Field.multiply(s0, y), sum)
            return .two(Repair(place: first, change: change), Repair(place: second, change: s0 ^ change))
        }
        return .beyondRepair
    }

    /// The bytes to change: none if nothing is wrong or nothing helps.
    var repairs: [Repair] {
        switch self {
        case .none, .beyondRepair: return []
        case let .one(repair): return [repair]
        case let .two(first, second): return [first, second]
        }
    }
}
