// The guest's screen size: the one value the CPU boards, the NeXTdimension board and the
// Mac-side display all have to agree on. Written from this module's CLEANROOM_SPEC.md (Part 3).
// Manual: none held for NeXT's displays. 1120 × 832 is the size the NeXT boot ROMs store in
//   their display description (MOVE.L #1120,812(A0); MacXTMachine CLEANROOM_SPEC.md 3.9.2) and the
//   NeXTdimension's Window Server driver pushes (PEA 832; PEA 1120; NeXTdimension
//   CLEANROOM_SPEC.md 3.11). 1920 × 1080, 1920 × 1088, 2048 × 1280 and 1680 × 1280 are MacXT's own, not NeXT's: MacXTMachine CLEANROOM_SPEC.md
//   3.9 and NeXTdimension CLEANROOM_SPEC.md 3.11, both marked [compat].

public struct ScreenSize: Hashable, Codable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public static let standard = Self(width: 1120, height: 832)
    public static let hd = Self(width: 1920, height: 1080)
    public static let hd1088 = Self(width: 1920, height: 1088)
    public static let wide1280 = Self(width: 2048, height: 1280)
    public static let mid1280 = Self(width: 1680, height: 1280)
    public static let all: [Self] = [.standard, .hd, .hd1088, .wide1280, .mid1280]
    public var name: String { "\(width) × \(height)" }
    public var option: String { "\(width)x\(height)" }
}
