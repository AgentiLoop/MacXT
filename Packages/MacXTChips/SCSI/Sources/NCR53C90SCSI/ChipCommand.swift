// The chip's command set. Manual: NCR 53C90A/53C90B data manual, "Command Register", "Command
// Set" and Table 19. CLEANROOM_SPEC.md, 3.5.

/// What the low seven bits of the command register ask for.
enum ChipCommand {
    case nothing, flushFIFO, resetChip, resetBus
    case select(withAttention: Bool), enableSelection
    case transfer, pad, complete, acceptMessage
    /// A command of the manual's, of the group it belongs to, that no guest was seen to give.
    case unmodelled(Group)
    /// No command, or one for a chip that is itself a target, which this one never is.
    case illegal

    /// When the manual allows a command: with the bus free, with a target on it, or always.
    enum Group { case disconnected, initiator, miscellaneous }

    init(code: UInt8) {
        switch code {
        case 0x00, 0x07: self = .nothing
        case 0x01: self = .flushFIFO
        case 0x02: self = .resetChip
        case 0x03: self = .resetBus
        case 0x04: self = .unmodelled(.miscellaneous)
        case 0x10: self = .transfer
        case 0x11: self = .complete
        case 0x12: self = .acceptMessage
        case 0x18: self = .pad
        case 0x1A, 0x1B: self = .unmodelled(.initiator)
        case 0x41: self = .select(withAttention: false)
        case 0x42: self = .select(withAttention: true)
        case 0x44: self = .enableSelection
        case 0x40, 0x43, 0x45, 0x46: self = .unmodelled(.disconnected)
        default: self = .illegal
        }
    }

    func isLegal(withTargetOnBus connected: Bool) -> Bool {
        switch self {
        case .illegal: return false
        case .select, .enableSelection, .unmodelled(.disconnected): return !connected
        case .transfer, .pad, .complete, .acceptMessage, .unmodelled(.initiator): return connected
        case .nothing, .flushFIFO, .resetChip, .resetBus, .unmodelled(.miscellaneous): return true
        }
    }
}
