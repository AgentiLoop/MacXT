// A status register, its mask register and the interrupt pin they drive between them. The chip
// has two such sets, one for each direction. Manual: Fujitsu MB8795B data sheet, addresses 00H to
// 03H. CLEANROOM_SPEC.md, 3.1 and 3.3.

struct StatusPin {
    var status: UInt8 = 0
    private(set) var mask: UInt8 = 0
    /// The status bits a written 1 clears, and the mask bits there are, on the MB8795B. The turbo
    /// boards' controller has all eight of each.
    private let clearable: UInt8
    private let maskable: UInt8

    init(status: UInt8 = 0, clearable: UInt8, maskable: UInt8) {
        self.status = status
        self.clearable = clearable
        self.maskable = maskable
    }

    var isAsserted: Bool { status & mask != 0 }

    mutating func clear(_ written: UInt8, turbo: Bool) { status &= ~(turbo ? written : written & clearable) }
    mutating func setMask(_ written: UInt8, turbo: Bool) { mask = turbo ? written : written & maskable }
}
