// Motorola DSP56001 emulation: instruction interpreter, memories, interrupts, host
// interface and SSI registers. Ported to Swift from Previous's dsp_cpu.c and dsp_core.c
// (revision and attribution: DSP_EMULATION.md).
// Original DSP emulation: (C) 2003-2008 ARAnyM developer team.
// SPDX-License-Identifier: GPL-2.0-or-later

/// One DSP56001 with its private memory. The host side is `readHost`/`writeHost`
/// (byte registers 0–7); `run` executes instructions for a number of DSP clocks.
struct DSP56001 {
    // Register numbers: the 6-bit encoding the instructions use.
    static let x0 = 4, x1 = 5, y0 = 6, y1 = 7, a0 = 8, b0 = 9, a2 = 10, b2 = 11, a1 = 12, b1 = 13
    static let a = 14, b = 15, r0 = 16, n0 = 24, m0 = 32
    static let sr = 0x39, omr = 0x3A, sp = 0x3B, ssh = 0x3C, ssl = 0x3D, la = 0x3E, lc = 0x3F
    private static let null = 0

    // SR bits.
    static let srC: UInt32 = 1, srV: UInt32 = 2, srZ: UInt32 = 4, srN: UInt32 = 8
    static let srU: UInt32 = 0x10, srE: UInt32 = 0x20, srL: UInt32 = 0x40
    static let srS0: UInt32 = 0x400, srS1: UInt32 = 0x800, srT: UInt32 = 0x2000, srLF: UInt32 = 0x8000

    // Memory spaces.
    static let spaceX = 0, spaceY = 1, spaceP = 2

    // Peripheral offsets from $FFC0.
    static let pbc = 0x20, pcc = 0x21, pcddr = 0x23, pcd = 0x25, hcr = 0x28, hsr = 0x29, hrx = 0x2B
    static let ssiCRA = 0x2C, ssiCRB = 0x2D, ssiSR = 0x2E, ssiTX = 0x2F, sciSCR = 0x30, sciSSR = 0x31
    static let sciSCCR = 0x32, bcr = 0x3E, ipr = 0x3F

    // Interrupt numbers; the vector is twice the number.
    static let intReset = 0, intStackError = 1, intTrace = 2, intSWI = 3, intIRQA = 4, intIRQB = 5
    static let intSSIReceive = 6, intSSIReceiveE = 7, intSSITransmit = 8, intSSITransmitE = 9
    static let intSCIReceive = 10, intSCIReceiveE = 11, intSCITransmit = 12, intSCIIdle = 13
    static let intSCITimer = 14, intNMI = 15, intHostReceive = 16, intHostTransmit = 17
    static let intHostCommand = 18, intIllegal = 31
    private static let nmiMask: UInt32 = 0x8000_800F, irqaMask: UInt32 = 0x10, irqbMask: UInt32 = 0x20
    private static let ssiMask: UInt32 = 0x3C0, sciMask: UInt32 = 0x7C00, hostMask: UInt32 = 0x7_0000
    private static let edgeMask: UInt32 = 0x8004_C00E
    private static let priorityExit = 32
    private static let priority: [Int] = [
        31, 2, 3, 4, 5, 18, 9, 6, 11, 8, 12, 10, 13, 14, 32, 1,
        17, 7, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 15,
    ]
    private enum InterruptState { case none, disabled, long }

    // Width in bits of each register; 0 reads back zero.
    private static let registerBits: [Int] = [
        0, 0, 0, 0, 24, 24, 24, 24, 24, 24, 8, 8, 24, 24, 24, 24,
        16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
        16, 16, 16, 16, 16, 16, 16, 16, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 16, 8, 6, 16, 16, 16, 16,
    ]
    private static let tccRegisters: [(Int, Int)] = [
        (b, a), (a, b), (null, null), (null, null), (null, null), (null, null), (null, null), (null, null),
        (x0, a), (x0, b), (y0, a), (y0, b), (x1, a), (x1, b), (y1, a), (y1, b),
    ]

    /// External RAM in DSP words when the memory is enabled: 8K (24 KB), or 32K (96 KB)
    /// with the memory expansion the 68040 boards have.
    let externalWords: Int

    // MARK: State

    private(set) var running = false
    private(set) var pc: UInt32 = 0
    private(set) var registers = [UInt32](repeating: 0, count: 64)
    private var lcSave: UInt32 = 0
    private var stack = [[UInt32]](repeating: [UInt32](repeating: 0, count: 16), count: 2)
    private var ramExternal: [UInt32]? = nil
    private var ramInternal = [[UInt32](repeating: 0, count: 256), [UInt32](repeating: 0, count: 256),
                               [UInt32](repeating: 0, count: 512)]
    private var periph = [[UInt32](repeating: 0, count: 64), [UInt32](repeating: 0, count: 64)]
    private var hostTransmitDSP: UInt32 = 0   // HTX, DSP side
    private var hostReceiveDSP: UInt32 = 0    // HRX, DSP side
    private var hostport = [UInt8](repeating: 0, count: 12)
    private var loopRep = false, pcOnRep = false
    private var bootstrapPosition = 0
    private(set) var mode: UInt32 = 0
    private var modeWait = 0
    private var interruptState = InterruptState.none
    private var interruptFetch: UInt32 = 0xFFFF
    private var interruptSavePC: UInt32 = 0xFFFF
    private var interruptIPL: UInt32 = 0
    private var interruptPipeline = 0
    private var interruptStatus: UInt32 = 0
    private var interruptEnable: UInt32 = 0
    private var interruptMask: UInt32 = 0
    private var interruptLevelMask: [UInt32] = [0, 0, 0]
    private var interruptEdge: UInt32 = edgeMask
    private var aguIndirect = false
    private var aguReg: [Int] = [0, 0]
    private var aguVal: [UInt32] = [0, 0]
    private var instruction: UInt32 = 0
    private var instructionLength: UInt32 = 1
    private var externalAccess = 0
    private(set) var instructionCycles = 2
    private var clockDebt = 0

    // SSI: registers only. NeXT records through it; nothing is connected here.
    private var ssiTX: UInt32 = 0, ssiRX: UInt32 = 0

    /// Host DMA: bytes per word (1–3) when nonzero, the ICR request bits, and the byte
    /// position within the current word, as the board's DMA adapter steps it.
    private(set) var dmaMode = 0
    private(set) var dmaDirection: UInt8 = 0
    var dmaAddressCounter = 0
    /// HREQ: an interrupt in programmed I/O, a DMA request in DMA mode.
    private(set) var hostRequest = false
    /// Port C pin PC1, driven low: the NeXT "TXD" interrupt.
    private(set) var transmitInterrupt = false

    var hostInterrupt: Bool { hostRequest && dmaMode == 0 }
    var dmaRequest: Bool { hostRequest && dmaMode != 0 }

    init(externalWords: Int = 8192) {
        self.externalWords = externalWords
        reset()
    }

    // MARK: Reset, start, memory

    mutating func reset() {
        running = false
        periph = [[UInt32](repeating: 0, count: 64), [UInt32](repeating: 0, count: 64)]
        stack = [[UInt32](repeating: 0, count: 16), [UInt32](repeating: 0, count: 16)]
        registers = [UInt32](repeating: 0, count: 64)
        hostReceiveDSP = 0
        hostTransmitDSP = 0
        bootstrapPosition = 0
        pc = 0
        mode = 0
        modeWait = 0
        for i in 0..<8 { registers[Self.m0 + i] = 0xFFFF }
        interruptState = .none
        interruptFetch = 0xFFFF
        interruptSavePC = 0xFFFF
        interruptPipeline = 0
        interruptLevelMask = [0, 0, 0]
        interruptStatus = 0
        interruptMask = Self.irqaMask | Self.irqbMask
        interruptEnable = 0
        interruptEdge = Self.edgeMask
        periph[0][Self.hsr] = 2 // HTDE
        setInterrupt(Self.intHostTransmit, true)
        hostport = [0, 0x12, 0x06, 0x0F, 0, 0, 0, 0, 0, 0, 0, 0]
        dmaMode = 0
        dmaDirection = 0
        dmaAddressCounter = 0
        hostRequest = false
        transmitInterrupt = false
        periph[0][Self.ssiSR] = 0x40 // TDE
        ssiTX = 0
        ssiRX = 0
        periph[0][Self.bcr] = 0xFFFF
        aguReg = [0, 0]
        aguVal = [0, 0]
        loopRep = false
        clockDebt = 0
    }

    /// Releases reset in `mode` (0–3). Mode 1 loads 512 words through the host port before
    /// starting at P:0 (the bootstrap ROM's work, done directly); others start at once.
    mutating func start(mode newMode: UInt32) {
        mode = newMode
        registers[Self.omr] = newMode
        pc = newMode == 2 ? 0xE000 : 0
        modeWait = 0
        running = newMode != 1
        clockDebt = 0
    }

    var memoryEnabled: Bool {
        get { ramExternal != nil }
        set { ramExternal = newValue ? [UInt32](repeating: 0, count: externalWords) : nil }
    }

    // MARK: Execution

    /// Runs instructions for `clocks` DSP clocks (two per instruction cycle), carrying
    /// over the excess of the last instruction.
    mutating func run(clocks: Int) {
        guard running else { return }
        clockDebt += clocks
        while clockDebt > 0 {
            executeInstruction()
            clockDebt -= instructionCycles
        }
    }

    /// One instruction; `instructionCycles` is its length in DSP clocks.
    mutating func executeInstruction() {
        externalAccess = 0
        aguIndirect = false
        if registers[Self.sr] & Self.srT != 0 { setInterrupt(Self.intTrace, true) }
        if modeWait > 0 {
            modeWait -= 1
            if modeWait == 0 { mode = registers[Self.omr] & 3 }
        }
        instruction = readP(pc)
        instructionLength = 1
        instructionCycles = 2
        if instruction < 0x10_0000 {
            let index = Int((instruction >> 11) & (0x3F << 3)) + Int((instruction >> 5) & 7)
            execute8h(Self.opcodes8h[index])
        } else {
            switch (instruction >> 20) & 0xF {
            case 1: pm1()
            case 2: pm2()
            case 3: pm3()
            case 4: pm4()
            case 5, 6, 7: pm5()
            default: pm8()
            }
        }
        let accesses = (externalAccess & 1) + ((externalAccess >> 1) & 1) + ((externalAccess >> 2) & 1)
        if accesses > 1 { instructionCycles += (accesses - 1) * 2 }
        aguReg[0] = 0
        if aguReg[1] != 0 {
            aguReg[0] = aguReg[1]
            aguVal[0] = aguVal[1]
            aguReg[1] = 0
        }
        updatePC()
        serviceInterrupts()
    }

    private mutating func updatePC() {
        if loopRep {
            if !pcOnRep {
                registers[Self.lc] = (registers[Self.lc] &- 1) & 0xFFFF
                if registers[Self.lc] > 0 {
                    instructionLength = 0
                } else {
                    loopRep = false
                    registers[Self.lc] = lcSave
                }
            } else {
                if registers[Self.lc] == 0 { registers[Self.lc] = 0x1_0000 }
                pcOnRep = false
            }
        }
        pc = (pc &+ instructionLength) & 0xFFFF
        if registers[Self.sr] & Self.srLF != 0, pc == registers[Self.la] + 1 {
            if registers[Self.lc] == 1 {
                let (_, savedSR) = stackPop()
                registers[Self.sr] &= 0x7FFF
                registers[Self.sr] |= savedSR & Self.srLF
                let (la, lc) = stackPop()
                registers[Self.la] = la
                registers[Self.lc] = lc
            } else {
                registers[Self.lc] = (registers[Self.lc] &- 1) & 0xFFFF
                pc = registers[Self.ssh]
            }
        }
    }

    // MARK: Interrupts

    mutating func setInterrupt(_ number: Int, _ set: Bool) {
        if set { interruptStatus |= 1 << number } else { interruptStatus &= ~(1 << number) }
    }

    private mutating func setInterruptMask(_ number: Int, _ set: Bool) {
        if set { interruptMask |= 1 << number } else { interruptMask &= ~(1 << number) }
    }

    private mutating func setInterruptIPL(_ value: UInt32) {
        let levels = [(value & 3, Self.irqaMask), ((value >> 3) & 3, Self.irqbMask),
                      ((value >> 10) & 3, Self.hostMask), ((value >> 12) & 3, Self.ssiMask),
                      ((value >> 14) & 3, Self.sciMask)]
        interruptEnable = 0
        interruptLevelMask = [0, 0, 0]
        interruptEdge = Self.edgeMask
        for (level, mask) in levels where level != 0 {
            interruptEnable |= mask
            interruptLevelMask[Int(level) - 1] |= mask
        }
        if value & 4 != 0 { interruptEdge |= Self.irqaMask }
        if value & 0x20 != 0 { interruptEdge |= Self.irqbMask }
    }

    private static func isLongInterruptInstruction(_ word: UInt32) -> Bool {
        word & 0xFFF000 == 0x0D0000 || word & 0xFFC0FF == 0x0BC080
            || word & 0xFFF000 == 0x0C0000 || word & 0xFFC0FF == 0x0AC080
    }

    private mutating func beginLongInterrupt() {
        interruptState = .long
        stackPush(interruptSavePC, registers[Self.sr])
        registers[Self.sr] &= 0xFFFF & ~(Self.srLF | Self.srT | Self.srS1 | Self.srS0 | 0x300)
        registers[Self.sr] |= interruptIPL << 8
    }

    private mutating func serviceInterrupts() {
        if loopRep { return }
        if interruptState == .disabled {
            switch interruptPipeline {
            case 5:
                interruptPipeline -= 1
                return
            case 4:
                interruptSavePC = pc
                pc = interruptFetch
                if Self.isLongInterruptInstruction(readP(interruptFetch)) { beginLongInterrupt() }
                interruptPipeline -= 1
                return
            case 3:
                if pc == interruptFetch + 1 {
                    if Self.isLongInterruptInstruction(readP(pc)) { beginLongInterrupt() }
                    interruptPipeline -= 1
                    return
                }
                interruptPipeline -= 1
                if pc == interruptFetch + 2 { pc = interruptSavePC }
                interruptPipeline -= 1
                return
            case 2:
                if pc == interruptFetch + 2 { pc = interruptSavePC }
                interruptPipeline -= 1
                return
            case 1:
                interruptPipeline -= 1
                return
            default:
                interruptSavePC = 0xFFFF
                interruptFetch = 0xFFFF
                interruptState = .none
            }
        }
        var interrupt: UInt32
        let start: Int
        if interruptStatus & Self.nmiMask != 0 {
            interrupt = interruptStatus & Self.nmiMask
            interruptIPL = 3
            start = Self.intReset
        } else {
            interrupt = 0
            let pending = interruptStatus & interruptEnable & interruptMask
            if pending == 0 { return }
            let level = Int((registers[Self.sr] >> 8) & 3)
            var i = 2
            while i >= level {
                if pending & interruptLevelMask[i] != 0 {
                    interruptIPL = UInt32(i + 1)
                    interrupt = pending & interruptLevelMask[i]
                    break
                }
                i -= 1
            }
            start = Self.intIRQA
        }
        if interrupt == 0 { return }
        var number = start
        while number != Self.priorityExit {
            if interrupt & (1 << UInt32(number)) != 0 { break }
            number = Self.priority[number]
        }
        guard number != Self.priorityExit else { return }
        if (1 << UInt32(number)) & (interruptEdge | Self.irqbMask) != 0 { setInterrupt(number, false) }
        if number == Self.intHostCommand {
            number = Int(hostport[1] & 0x1F)
            periph[0][Self.hsr] &= ~4
            hostport[1] &= ~0x80
        }
        interruptPipeline = 5
        interruptState = .disabled
        interruptFetch = UInt32(number * 2)
    }

    // MARK: Memory

    private mutating func readP(_ fullAddress: UInt32) -> UInt32 {
        let address = fullAddress & 0xFFFF
        if mode == 1 { return Self.pRom[Int(address & 0x1F)] }
        if address < 0x200 { return ramInternal[2][Int(address)] }
        externalAccess |= 4
        guard let ram = ramExternal else { return 0 }
        return ram[Int(address) & (externalWords - 1)]
    }

    private func externalIndex(_ space: Int, _ address: UInt32) -> Int {
        var index = Int(address)
        if address & 0x8000 != 0 {
            index &= externalWords / 2 - 1
            if space == Self.spaceX { index |= externalWords / 2 }
        }
        return index & (externalWords - 1)
    }

    mutating func readMemory(_ space: Int, _ fullAddress: UInt32) -> UInt32 {
        let address = fullAddress & 0xFFFF
        if space == Self.spaceP { return readP(address) }
        if address < 0x100 { return ramInternal[space][Int(address)] }
        if address < 0x200 && registers[Self.omr] & 4 != 0 {
            return (space == Self.spaceX ? Self.xRom : Self.yRom)[Int(address - 0x100)]
        }
        if address >= 0xFFC0 {
            let offset = Int(address - 0xFFC0)
            if space == Self.spaceX {
                if offset == Self.hrx {
                    let value = hostReceiveDSP
                    hostportDSPRead()
                    return value
                }
                if offset == Self.ssiTX {
                    periph[0][Self.ssiSR] &= ~0x80
                    setInterrupt(Self.intSSIReceiveE, false)
                    setInterrupt(Self.intSSIReceive, false)
                    return ssiRX
                }
            }
            return periph[space][offset] & 0xFF_FFFF
        }
        externalAccess |= 1 << space
        guard let ram = ramExternal else { return 0 }
        return ram[externalIndex(space, address)]
    }

    mutating func writeMemory(_ space: Int, _ fullAddress: UInt32, _ word: UInt32) {
        let address = fullAddress & 0xFFFF
        let value = word & 0xFF_FFFF
        if address >= 0xFFC0 && space != Self.spaceP {
            let offset = Int(address - 0xFFC0)
            guard space == Self.spaceX else { periph[1][offset] = value; return }
            switch offset {
            case Self.hrx:
                hostTransmitDSP = value
                hostportDSPWrite()
            case Self.hcr:
                periph[0][Self.hcr] = value & 0x1F
                hostport[2] = (hostport[2] & ~0x18) | UInt8(value & 0x18)
                setInterruptMask(Self.intHostReceive, value & 1 != 0)
                setInterruptMask(Self.intHostTransmit, value & 2 != 0)
                setInterruptMask(Self.intHostCommand, value & 4 != 0)
            case Self.hsr:
                break
            case Self.ssiCRA:
                periph[0][offset] = value
            case Self.ssiCRB:
                periph[0][offset] = value
                setInterruptMask(Self.intSSIReceiveE, value & 0x8000 != 0)
                setInterruptMask(Self.intSSIReceive, value & 0x8000 != 0)
                setInterruptMask(Self.intSSITransmitE, value & 0x4000 != 0)
                setInterruptMask(Self.intSSITransmit, value & 0x4000 != 0)
            case Self.ssiSR: // TSR: a dummy write clears TDE
                periph[0][Self.ssiSR] &= ~0x40
                setInterrupt(Self.intSSITransmitE, false)
                setInterrupt(Self.intSSITransmit, false)
            case Self.ssiTX:
                periph[0][Self.ssiSR] &= ~0x40
                setInterrupt(Self.intSSITransmitE, false)
                setInterrupt(Self.intSSITransmit, false)
                ssiTX = value
            case Self.ipr:
                periph[0][Self.ipr] = value
                setInterruptIPL(value)
            case Self.pcd:
                periph[0][Self.pcd] = value
                if periph[0][Self.pcc] & 2 != 0 && periph[0][Self.pcddr] & 2 != 0 {
                    transmitInterrupt = value & 2 == 0
                }
            case Self.pbc:
                periph[0][Self.pbc] = value
                setInterruptMask(Self.intSCIReceiveE, value & 0x800 != 0)
                setInterruptMask(Self.intSCIReceive, value & 0x800 != 0)
                setInterruptMask(Self.intSCITransmit, value & 0x1000 != 0)
                setInterruptMask(Self.intSCIIdle, value & 0x400 != 0)
                setInterruptMask(Self.intSCITimer, value & 0x2000 != 0)
            default:
                periph[0][offset] = value
            }
            return
        }
        if address < 0x100 {
            ramInternal[space][Int(address)] = value
            return
        }
        if address < 0x200 {
            if space == Self.spaceP {
                ramInternal[2][Int(address)] = value
                return
            }
            if registers[Self.omr] & 4 != 0 { return } // ROM
        }
        externalAccess |= 1 << space
        guard ramExternal != nil else { return }
        if space == Self.spaceP {
            ramExternal![Int(address) & (externalWords - 1)] = value
        } else {
            ramExternal![externalIndex(space, address)] = value
        }
    }

    // MARK: Registers and stack

    mutating func writeRegister(_ number: Int, _ value: UInt32) {
        switch number {
        case Self.a, Self.b:
            let n = number - Self.a
            registers[Self.a0 + n] = 0
            registers[Self.a1 + n] = value & 0xFF_FFFF
            registers[Self.a2 + n] = value & 0x80_0000 != 0 ? 0xFF : 0
        case Self.r0..<Self.m0 + 8:
            if aguIndirect {
                aguReg[1] = number
                aguVal[1] = registers[number]
            }
            registers[number] = value & 0xFFFF
        case Self.omr:
            registers[Self.omr] = value & 0xC7
            modeWait = 3
        case Self.sr:
            registers[Self.sr] = value & 0xAF7F
        case Self.sp:
            let error = registers[Self.sp] & 0x30
            if error == 0 && value & 0x30 != 0 {
                setInterrupt(Self.intStackError, true)
                registers[Self.sp] = value & 0x30
            } else {
                registers[Self.sp] = value & 0x3F
            }
            let index = Int(registers[Self.sp] & 0xF)
            registers[Self.ssh] = stack[0][index]
            registers[Self.ssl] = stack[1][index]
        case Self.ssh:
            stackPush(value, 0, sshOnly: true)
        case Self.ssl:
            let index = Int(registers[Self.sp] & 0xF)
            let word = index == 0 ? 0 : value & 0xFFFF
            stack[1][index] = word
            registers[Self.ssl] = word
        default:
            let bits = Self.registerBits[number]
            registers[number] = bits == 0 ? 0 : value & ((1 << UInt32(bits)) - 1)
        }
    }

    private mutating func stackPush(_ newPC: UInt32, _ newSR: UInt32, sshOnly: Bool = false) {
        let error = registers[Self.sp] & 0x10
        let underflow = registers[Self.sp] & 0x20
        var index = (registers[Self.sp] & 0xF) + 1
        if error == 0 && index & 0x10 != 0 { setInterrupt(Self.intStackError, true) }
        registers[Self.sp] = (underflow | error | index) & 0x3F
        index &= 0xF
        if index != 0 {
            stack[0][Int(index)] = newPC & 0xFFFF
            if !sshOnly { stack[1][Int(index)] = newSR & 0xFFFF }
        } else {
            stack[0][0] = 0
            stack[1][0] = 0
        }
        registers[Self.ssh] = stack[0][Int(index)]
        registers[Self.ssl] = stack[1][Int(index)]
    }

    private mutating func stackPop() -> (UInt32, UInt32) {
        let error = registers[Self.sp] & 0x10
        let underflow = registers[Self.sp] & 0x20
        var index = (registers[Self.sp] & 0xF) &- 1
        if error == 0 && index & 0x10 != 0 { setInterrupt(Self.intStackError, true) }
        registers[Self.sp] = (underflow | error | index) & 0x3F
        index &= 0xF
        let popped = (registers[Self.ssh], registers[Self.ssl])
        registers[Self.ssh] = stack[0][Int(index)]
        registers[Self.ssl] = stack[1][Int(index)]
        return popped
    }

    /// A register's value as a move source: accumulators limited to 24 bits, SSH popped.
    private mutating func readSource(_ number: Int) -> UInt32 {
        if number == Self.a || number == Self.b { return readAccumulator24(number).value }
        if number == Self.ssh { return stackPop().0 }
        return registers[number]
    }

    // MARK: Address generation

    private mutating func updateR(_ n: Int, _ value: UInt32, _ modifier: Int, _ modulo: UInt32) {
        if modulo == 0xFFFF {
            registers[Self.r0 + n] = UInt32(truncatingIfNeeded: Int(value) + modifier) & 0xFFFF
        } else if modulo == 0 {
            updateRBitReverse(n, value, modifier)
        } else if modulo <= 32767 {
            var r = Int(value | 0x1_0000)
            let length = Int(modulo) + 1
            var size = 1
            while size < length { size <<= 1 }
            let mask = size - 1
            let low = r - (r & mask)
            let high = low + length - 1
            let magnitude = abs(modifier) & 0xFFFF
            if magnitude & mask != 0 {
                if magnitude <= length {
                    r += modifier
                    if r > high { r -= length } else if r < low { r += length }
                }
            } else {
                r += modifier
            }
            registers[Self.r0 + n] = UInt32(truncatingIfNeeded: r) & 0xFFFF
        }
    }

    private mutating func updateRBitReverse(_ n: Int, _ value: UInt32, _ modifier: Int) {
        let modifierBits = UInt32(truncatingIfNeeded: modifier)
        var bits: UInt32 = 0
        while bits < 16 && modifierBits & (1 << bits) == 0 { bits += 1 }
        bits += 1
        let high: UInt32 = 0xFFFF & ~((1 << bits) - 1)
        func reversed(_ r: UInt32) -> UInt32 {
            var v = r & high
            for i in 0..<bits where r & (1 << i) != 0 { v |= 1 << (bits - i - 1) }
            return v
        }
        var r = value
        let incremented = (reversed(r) &+ 1) & ((1 << bits) - 1)
        r = (r & high) | incremented
        registers[Self.r0 + n] = reversed(r)
    }

    /// The effective address of a 6-bit mode/register field; `immediate` when the
    /// extension word is the operand itself (#xxxxxx).
    private mutating func effectiveAddress(_ field: UInt32) -> (address: UInt32, immediate: Bool) {
        let kind = (field >> 3) & 7
        let n = Int(field & 7)
        let r = aguReg[0] == Self.r0 + n ? aguVal[0] : registers[Self.r0 + n]
        let nn = aguReg[0] == Self.n0 + n ? aguVal[0] : registers[Self.n0 + n]
        let m = aguReg[0] == Self.m0 + n ? aguVal[0] : registers[Self.m0 + n]
        let offset = Int(Int16(truncatingIfNeeded: nn))
        switch kind {
        case 0:
            updateR(n, r, -offset, m)
            return (r, false)
        case 1:
            updateR(n, r, offset, m)
            return (r, false)
        case 2:
            updateR(n, r, -1, m)
            return (r, false)
        case 3:
            updateR(n, r, 1, m)
            return (r, false)
        case 4:
            return (r, false)
        case 5:
            instructionCycles += 2
            let saved = registers[Self.r0 + n]
            updateR(n, r, offset, m)
            let address = registers[Self.r0 + n]
            registers[Self.r0 + n] = saved
            return (address, false)
        case 6:
            instructionCycles += 2
            let word = readP((pc &+ 1) & 0xFFFF)
            instructionLength += 1
            return (word, n != 0)
        default:
            instructionCycles += 2
            updateR(n, r, -1, m)
            return (registers[Self.r0 + n], false)
        }
    }

    private func condition(_ code: UInt32) -> Bool {
        let s = registers[Self.sr]
        let c = s & 1, v = (s >> 1) & 1, z = (s >> 2) & 1, n = (s >> 3) & 1
        let u = (s >> 4) & 1, e = (s >> 5) & 1, l = (s >> 6) & 1
        switch code {
        case 0: return c == 0
        case 1: return n ^ v == 0
        case 2: return z == 0
        case 3: return n == 0
        case 4: return (z | (~u & ~e & 1)) == 0
        case 5: return e == 0
        case 6: return l == 0
        case 7: return (z | (n ^ v)) == 0
        case 8: return c == 1
        case 9: return n ^ v == 1
        case 10: return z == 1
        case 11: return n == 1
        case 12: return (z | (~u & ~e & 1)) == 1
        case 13: return e == 1
        case 14: return l == 1
        default: return (z | (n ^ v)) == 1
        }
    }

    // MARK: 56-bit arithmetic

    /// An accumulator: e = bits 55–48, h = 47–24, l = 23–0.
    struct Value56: Equatable { var e: UInt32, h: UInt32, l: UInt32 }

    private static func extend(_ word: UInt32) -> Value56 {
        Value56(e: word & 0x80_0000 != 0 ? 0xFF : 0, h: word, l: 0)
    }

    private func accumulator(_ n: Int) -> Value56 {
        Value56(e: registers[Self.a2 + n], h: registers[Self.a1 + n], l: registers[Self.a0 + n])
    }

    private mutating func setAccumulator(_ n: Int, _ v: Value56) {
        registers[Self.a2 + n] = v.e
        registers[Self.a1 + n] = v.h
        registers[Self.a0 + n] = v.l
    }

    private static func abs56(_ d: inout Value56) {
        guard d.e & 0x80 != 0 else { return }
        var zero = Value56(e: 0, h: 0, l: 0)
        _ = sub56(d, &zero)
        d = zero
    }

    private static func asl56(_ d: inout Value56) -> UInt32 {
        let carry = (d.e >> 7) & 1
        d.e = ((d.e << 1) | ((d.h >> 23) & 1)) & 0xFF
        d.h = ((d.h << 1) | ((d.l >> 23) & 1)) & 0xFF_FFFF
        d.l = (d.l << 1) & 0xFF_FFFF
        let overflow: UInt32 = carry != (d.e >> 7) & 1 ? 1 : 0
        return overflow << 6 | overflow << 1 | carry
    }

    private static func asr56(_ d: inout Value56) -> UInt32 {
        let carry = d.l & 1
        d.l = (d.l >> 1) | ((d.h & 1) << 23)
        d.h = (d.h >> 1) | ((d.e & 1) << 23)
        d.e >>= 1
        d.e |= (d.e & 0x40) << 1
        return carry
    }

    private static func add56(_ s: Value56, _ d: inout Value56) -> UInt32 {
        let signS = (s.e >> 7) & 1, signD = (d.e >> 7) & 1
        d.l = d.l &+ s.l
        d.h = d.h &+ s.h &+ ((d.l >> 24) & 1)
        d.e = d.e &+ s.e &+ ((d.h >> 24) & 1)
        let carry = (d.e >> 8) & 1
        d.l &= 0xFF_FFFF
        d.h &= 0xFF_FFFF
        d.e &= 0xFF
        let signR = (d.e >> 7) & 1
        let overflow = (signS ^ signR) & (signD ^ signR)
        return overflow << 6 | overflow << 1 | carry
    }

    private static func sub56(_ s: Value56, _ d: inout Value56) -> UInt32 {
        let saved = d.e
        d.l = d.l &- s.l
        d.h = d.h &- (s.h &+ ((d.l >> 24) & 1))
        d.e = d.e &- (s.e &+ ((d.h >> 24) & 1))
        let carry = (d.e >> 8) & 1
        d.l &= 0xFF_FFFF
        d.h &= 0xFF_FFFF
        d.e &= 0xFF
        let signS = (s.e >> 7) & 1, signD = (saved >> 7) & 1, signR = (d.e >> 7) & 1
        let overflow = (signS ^ signD) & (signR ^ signD)
        return overflow << 6 | overflow << 1 | carry
    }

    private static func mul56(_ first: UInt32, _ second: UInt32, negate: Bool) -> Value56 {
        var sign = negate
        var s1 = first, s2 = second
        if s1 & 0x80_0000 != 0 { sign.toggle(); s1 = (1 << 24) &- s1 }
        if s2 & 0x80_0000 != 0 { sign.toggle(); s2 = (1 << 24) &- s2 }
        let p0 = (s1 & 0xFFF) * (s2 & 0xFFF)
        let p1 = ((s1 >> 12) & 0xFFF) * (s2 & 0xFFF)
        let p2 = (s1 & 0xFFF) * ((s2 >> 12) & 0xFFF)
        let p3 = ((s1 >> 12) & 0xFFF) * ((s2 >> 12) & 0xFFF)
        var d = Value56(e: 0, h: 0, l: 0)
        d.l = p0 &+ ((p1 & 0xFFF) << 12) &+ ((p2 & 0xFFF) << 12)
        d.h = ((p1 >> 12) & 0xFFF) &+ ((p2 >> 12) & 0xFFF) &+ p3
        let low = (d.l >> 24) & 0xFF
        if low != 0 { d.h = d.h &+ low; d.l &= 0xFF_FFFF }
        let high = (d.h >> 24) & 0xFF
        if high != 0 { d.e = d.e &+ high; d.h &= 0xFF_FFFF }
        _ = asl56(&d)
        if sign {
            var zero = Value56(e: 0, h: 0, l: 0)
            _ = sub56(d, &zero)
            d = zero
        }
        return d
    }

    private func round56(_ d: inout Value56) {
        if registers[Self.sr] & Self.srS0 != 0 {
            _ = Self.add56(Value56(e: 0, h: 1, l: 0), &d)
            if d.l == 0 && d.h & 1 == 0 { d.h &= 0xFF_FFFF - 3 }
            d.h &= 0xFF_FFFE
            d.l = 0
        } else if registers[Self.sr] & Self.srS1 != 0 {
            _ = Self.add56(Value56(e: 0, h: 0, l: 1 << 22), &d)
            if d.l & 0x7F_FFFF == 0 { d.l = 0 }
            d.l &= 0x80_0000
        } else {
            _ = Self.add56(Value56(e: 0, h: 0, l: 1 << 23), &d)
            if d.l == 0 { d.h &= 0xFF_FFFE }
            d.l = 0
        }
    }

    private mutating func updateEUNZ(_ d: Value56) {
        var s = registers[Self.sr] & ~(Self.srE | Self.srU | Self.srN | Self.srZ)
        switch (s >> 10) & 3 {
        case 0:
            let e = (d.e << 1) + (d.h >> 23)
            if e != 0 && e != 0x1FF { s |= Self.srE }
            if d.h & 0xC0_0000 == 0 || d.h & 0xC0_0000 == 0xC0_0000 { s |= Self.srU }
        case 1:
            if d.e != 0 && d.e != 0xFF { s |= Self.srE }
            let u = ((d.e << 1) + (d.h >> 23)) & 3
            if u == 0 || u == 3 { s |= Self.srU }
        case 2:
            let e = (d.e << 2) + (d.h >> 22)
            if e != 0 && e != 0x3FF { s |= Self.srE }
            if d.h & 0x60_0000 == 0 || d.h & 0x60_0000 == 0x60_0000 { s |= Self.srU }
        default:
            registers[Self.sr] = s
            return
        }
        if d.h == 0 && d.l == 0 && d.e == 0 { s |= Self.srZ }
        s |= (d.e >> 4) & 8
        registers[Self.sr] = s
    }

    private mutating func setVC(_ flags: UInt32) {
        registers[Self.sr] = (registers[Self.sr] & ~(Self.srV | Self.srC)) | flags
    }

    /// An accumulator read as a 24-bit move source, with scaling and limiting.
    private mutating func readAccumulator24(_ number: Int) -> (value: UInt32, limited: Bool) {
        let n = number & 1
        var value = (registers[Self.a2 + n] << 24) &+ registers[Self.a1 + n]
        switch (registers[Self.sr] >> 10) & 3 {
        case 1: value >>= 1
        case 2: value = (value << 1) | ((registers[Self.a0 + n] >> 23) & 1)
        default: break
        }
        value &= 0xFF_FFFF
        let extensionBits = registers[Self.a2 + n]
        if extensionBits == 0 && value <= 0x7F_FFFF { return (value, false) }
        if extensionBits == 0xFF && value >= 0x80_0000 { return (value, false) }
        registers[Self.sr] |= Self.srL
        return (extensionBits & 0x80 != 0 ? 0x80_0000 : 0x7F_FFFF, true)
    }

    // MARK: Data ALU

    /// The data ALU operation in the low byte of a parallel-move instruction.
    private mutating func executeALU(_ op: UInt32) {
        if op & 0x80 != 0 { return multiply(op) }
        let d = Int((op >> 3) & 1)
        let column = op & 7
        if op < 0x40 {
            let other = accumulator(1 - d)
            switch (op >> 4, column) {
            case (0, 0): return d == 0 ? () : undefined() // move
            case (0, 1): setAccumulator(d, other)                          // tfr
            case (0, 2): addShifted(d, other, left: false)                 // addr
            case (0, 3):                                                   // tst
                updateEUNZ(accumulator(d))
                registers[Self.sr] &= ~Self.srV
            case (0, 4), (1, 5): undefined()
            case (0, 5): compare(d, other)
            case (0, 6): subShifted(d, other, left: false)                 // subr
            case (0, 7): compare(d, magnitude: other)                      // cmpm
            case (1, 0): add(d, other)
            case (1, 1): roundAccumulator(d)
            case (1, 2): addShifted(d, other, left: true)                  // addl
            case (1, 3): clear(d)
            case (1, 4): subtract(d, other)
            case (1, 6): subShifted(d, other, left: true)                  // subl
            case (1, 7): logical(d) { ~$0 }                           // not
            case (2, _), (3, _):
                let pairIsY = op >= 0x30
                let pair = Value56(e: registers[pairIsY ? Self.y1 : Self.x1] & 0x80_0000 != 0 ? 0xFF : 0,
                                   h: registers[pairIsY ? Self.y1 : Self.x1],
                                   l: registers[pairIsY ? Self.y0 : Self.x0])
                switch column {
                case 0: add(d, pair)
                case 1: add(d, pair, carry: true)                          // adc
                case 2: pairIsY ? shiftLeft(d) : shiftRight(d)             // asl / asr
                case 3: pairIsY ? logicalShiftLeft(d) : logicalShiftRight(d)
                case 4: subtract(d, pair)
                case 5: subtract(d, pair, carry: true)                     // sbc
                case 6: pairIsY ? negate(d) : absolute(d)                  // neg / abs
                default: pairIsY ? rotateLeft(d) : rotateRight(d)          // rol / ror
                }
            default: undefined()
            }
            return
        }
        let source = registers[[Self.x0, Self.y0, Self.x1, Self.y1][Int((op >> 4) & 3)]]
        switch column {
        case 0: add(d, Self.extend(source))
        case 1: writeRegister(Self.a + d, source)                          // tfr
        case 2: logical(d) { $0 | source }
        case 3: logical(d) { $0 ^ source }
        case 4: subtract(d, Self.extend(source))
        case 5: compare(d, Self.extend(source))
        case 6: logical(d) { $0 & source }
        default: compare(d, magnitude: Self.extend(source))
        }
    }

    private static let multiplyPairs: [(Int, Int)] = [
        (x0, x0), (y0, y0), (x1, x0), (y1, y0), (x0, y1), (y0, x0), (x1, y0), (y1, x1),
    ]

    private mutating func multiply(_ op: UInt32) {
        let (s1, s2) = Self.multiplyPairs[Int((op >> 4) & 7)]
        let d = Int((op >> 3) & 1)
        let kind = op & 3 // mpy, mpyr, mac, macr
        let product = Self.mul56(registers[s1], registers[s2], negate: op & 4 != 0)
        if kind < 2 {
            var result = product
            if kind == 1 { round56(&result) }
            setAccumulator(d, result)
            updateEUNZ(result)
            registers[Self.sr] &= ~Self.srV
        } else {
            var result = accumulator(d)
            let flags = Self.add56(product, &result)
            if kind == 3 { round56(&result) }
            setAccumulator(d, result)
            updateEUNZ(result)
            registers[Self.sr] &= ~Self.srV
            registers[Self.sr] |= flags & 0xFE
        }
    }

    private mutating func add(_ d: Int, _ source: Value56, carry: Bool = false) {
        let carryIn = registers[Self.sr] & Self.srC
        var result = accumulator(d)
        var flags = Self.add56(source, &result)
        if carry && carryIn != 0 { flags |= Self.add56(Value56(e: 0, h: 0, l: 1), &result) }
        setAccumulator(d, result)
        updateEUNZ(result)
        setVC(flags)
    }

    private mutating func subtract(_ d: Int, _ source: Value56, carry: Bool = false) {
        let carryIn = registers[Self.sr] & Self.srC
        var result = accumulator(d)
        var flags = Self.sub56(source, &result)
        if carry && carryIn != 0 { flags |= Self.sub56(Value56(e: 0, h: 0, l: 1), &result) }
        setAccumulator(d, result)
        updateEUNZ(result)
        setVC(flags)
    }

    /// addl (left) / addr (right): D = 2D + S or D/2 + S.
    private mutating func addShifted(_ d: Int, _ source: Value56, left: Bool) {
        var result = accumulator(d)
        var flags = left ? Self.asl56(&result) : Self.asr56(&result)
        flags |= Self.add56(source, &result)
        setAccumulator(d, result)
        updateEUNZ(result)
        setVC(flags)
    }

    private mutating func subShifted(_ d: Int, _ source: Value56, left: Bool) {
        var result = accumulator(d)
        var flags = left ? Self.asl56(&result) : Self.asr56(&result)
        flags |= Self.sub56(source, &result)
        setAccumulator(d, result)
        updateEUNZ(result)
        setVC(flags)
    }

    private mutating func compare(_ d: Int, _ source: Value56) {
        var result = accumulator(d)
        let flags = Self.sub56(source, &result)
        updateEUNZ(result)
        setVC(flags)
    }

    private mutating func compare(_ d: Int, magnitude source: Value56) {
        var result = accumulator(d)
        Self.abs56(&result)
        var s = source
        Self.abs56(&s)
        let flags = Self.sub56(s, &result)
        updateEUNZ(result)
        setVC(flags)
    }

    private mutating func clear(_ d: Int) {
        setAccumulator(d, Value56(e: 0, h: 0, l: 0))
        registers[Self.sr] &= ~(Self.srE | Self.srN | Self.srV)
        registers[Self.sr] |= Self.srU | Self.srZ
    }

    private mutating func roundAccumulator(_ d: Int) {
        var result = accumulator(d)
        round56(&result)
        setAccumulator(d, result)
        updateEUNZ(result)
    }

    private mutating func absolute(_ d: Int) {
        var result = accumulator(d)
        let overflow: UInt32 = result == Value56(e: 0x80, h: 0, l: 0) ? 1 : 0
        Self.abs56(&result)
        setAccumulator(d, result)
        registers[Self.sr] &= ~Self.srV
        registers[Self.sr] |= overflow << 6 | overflow << 1
        updateEUNZ(result)
    }

    private mutating func negate(_ d: Int) {
        let source = accumulator(d)
        let overflow: UInt32 = source == Value56(e: 0x80, h: 0, l: 0) ? 1 : 0
        var result = Value56(e: 0, h: 0, l: 0)
        _ = Self.sub56(source, &result)
        setAccumulator(d, result)
        registers[Self.sr] &= ~Self.srV
        registers[Self.sr] |= overflow << 6 | overflow << 1
        updateEUNZ(result)
    }

    private mutating func shiftLeft(_ d: Int) {
        var result = accumulator(d)
        let flags = Self.asl56(&result)
        setAccumulator(d, result)
        setVC(flags)
        updateEUNZ(result)
    }

    private mutating func shiftRight(_ d: Int) {
        var result = accumulator(d)
        let flags = Self.asr56(&result)
        setAccumulator(d, result)
        setVC(flags)
        updateEUNZ(result)
    }

    /// and/or/eor/not on A1 or B1: N and Z from the result, V cleared.
    private mutating func logical(_ d: Int, _ operation: (UInt32) -> UInt32) {
        let result = operation(registers[Self.a1 + d]) & 0xFF_FFFF
        registers[Self.a1 + d] = result
        setLogicalFlags(result, carry: nil)
    }

    private mutating func setLogicalFlags(_ result: UInt32, carry: UInt32?) {
        var s = registers[Self.sr] & ~(Self.srN | Self.srZ | Self.srV)
        if let carry { s = (s & ~Self.srC) | carry }
        if result & 0x80_0000 != 0 { s |= Self.srN }
        if result == 0 { s |= Self.srZ }
        registers[Self.sr] = s
    }

    private mutating func logicalShiftLeft(_ d: Int) {
        let value = registers[Self.a1 + d]
        registers[Self.a1 + d] = (value << 1) & 0xFF_FFFF
        setLogicalFlags(registers[Self.a1 + d], carry: (value >> 23) & 1)
    }

    private mutating func logicalShiftRight(_ d: Int) {
        let value = registers[Self.a1 + d]
        registers[Self.a1 + d] = value >> 1
        setLogicalFlags(registers[Self.a1 + d], carry: value & 1)
    }

    private mutating func rotateLeft(_ d: Int) {
        let value = registers[Self.a1 + d]
        registers[Self.a1 + d] = ((value << 1) | (registers[Self.sr] & 1)) & 0xFF_FFFF
        setLogicalFlags(registers[Self.a1 + d], carry: (value >> 23) & 1)
    }

    private mutating func rotateRight(_ d: Int) {
        let value = registers[Self.a1 + d]
        registers[Self.a1 + d] = (value >> 1) | ((registers[Self.sr] & 1) << 23)
        setLogicalFlags(registers[Self.a1 + d], carry: value & 1)
    }

    private mutating func undefined() {
        instructionLength = 0
        instructionCycles += 100
    }

    // MARK: Parallel moves

    private mutating func pm0() {
        let space = Int((instruction >> 15) & 1)
        let n = Int((instruction >> 16) & 1)
        let address = effectiveAddress((instruction >> 8) & 0x3F).address
        let saved = readAccumulator24(Self.a + n).value
        let savedXY = registers[Self.x0 + (space << 1)]
        executeALU(instruction & 0xFF)
        writeMemory(space, address, saved)
        setAccumulator(n, Self.extend(savedXY))
    }

    private mutating func pm1() {
        let (address, immediate) = effectiveAddress((instruction >> 8) & 0x3F)
        let space = Int((instruction >> 14) & 1)
        let register1 = space == 1
            ? [Self.y0, Self.y1, Self.a, Self.b][Int((instruction >> 16) & 3)]
            : [Self.x0, Self.x1, Self.a, Self.b][Int((instruction >> 18) & 3)]
        let write = instruction & 0x8000 != 0
        let value1 = write ? (immediate ? address : readMemory(space, address)) : readSource(register1)
        let source2 = Self.a + Int(space == 1 ? (instruction >> 19) & 1 : (instruction >> 17) & 1)
        let value2 = readAccumulator24(source2).value
        executeALU(instruction & 0xFF)
        if write { writeRegister(register1, value1) } else { writeMemory(space, address, value1) }
        let destination2 = space == 1 ? Self.x0 + Int((instruction >> 18) & 1) : Self.y0 + Int((instruction >> 16) & 1)
        registers[destination2] = value2
    }

    private mutating func pm2() {
        if instruction & 0xFFFF00 == 0x20_0000 { return executeALU(instruction & 0xFF) }
        if instruction & 0xFFE000 == 0x20_4000 {
            _ = effectiveAddress((instruction >> 8) & 0x1F)
            return executeALU(instruction & 0xFF)
        }
        if instruction & 0xFC0000 == 0x20_0000 {
            let source = Int((instruction >> 13) & 0x1F)
            let destination = Int((instruction >> 8) & 0x1F)
            let value = source == Self.a || source == Self.b ? readAccumulator24(source).value : registers[source]
            executeALU(instruction & 0xFF)
            aguIndirect = true
            writeRegister(destination, value)
            return
        }
        pm3()
    }

    private mutating func pm3() {
        executeALU(instruction & 0xFF)
        let destination = Int((instruction >> 16) & 0x1F)
        var value = (instruction >> 8) & 0xFF
        if [Self.x0, Self.x1, Self.y0, Self.y1, Self.a, Self.b].contains(destination) { value <<= 16 }
        aguIndirect = true
        writeRegister(destination, value)
    }

    private mutating func pm4() {
        if instruction & 0xF40000 == 0x40_0000 { return pm4x() }
        pm5()
    }

    private mutating func pm4x() {
        let field = (instruction >> 8) & 0x3F
        let address = instruction & 0x4000 != 0 ? effectiveAddress(field).address : field
        let n = Int(((instruction >> 16) & 3) | ((instruction >> 17) & 4))
        let write = instruction & 0x8000 != 0
        var lx: UInt32 = 0, ly: UInt32 = 0
        if write {
            lx = readMemory(Self.spaceX, address)
            ly = readMemory(Self.spaceY, address)
        } else {
            switch n {
            case 0: (lx, ly) = (registers[Self.a1], registers[Self.a0])
            case 1: (lx, ly) = (registers[Self.b1], registers[Self.b0])
            case 2: (lx, ly) = (registers[Self.x1], registers[Self.x0])
            case 3: (lx, ly) = (registers[Self.y1], registers[Self.y0])
            case 4, 5:
                let (value, limited) = readAccumulator24(n == 4 ? Self.a : Self.b)
                lx = value
                ly = limited ? (value & 0x80_0000 != 0 ? 0 : 0xFF_FFFF) : registers[n == 4 ? Self.a0 : Self.b0]
            case 6:
                lx = readAccumulator24(Self.a).value
                ly = readAccumulator24(Self.b).value
            default:
                lx = readAccumulator24(Self.b).value
                ly = readAccumulator24(Self.a).value
            }
        }
        executeALU(instruction & 0xFF)
        if write {
            switch n {
            case 0: (registers[Self.a1], registers[Self.a0]) = (lx, ly)
            case 1: (registers[Self.b1], registers[Self.b0]) = (lx, ly)
            case 2: (registers[Self.x1], registers[Self.x0]) = (lx, ly)
            case 3: (registers[Self.y1], registers[Self.y0]) = (lx, ly)
            case 4, 5:
                var value = Self.extend(lx)
                value.l = ly
                setAccumulator(n - 4, value)
            case 6:
                setAccumulator(0, Self.extend(lx))
                setAccumulator(1, Self.extend(ly))
            default:
                setAccumulator(1, Self.extend(lx))
                setAccumulator(0, Self.extend(ly))
            }
        } else {
            writeMemory(Self.spaceX, address, lx)
            writeMemory(Self.spaceY, address, ly)
        }
    }

    private mutating func pm5() {
        let field = (instruction >> 8) & 0x3F
        var address = field
        var immediate = false
        if instruction & 0x4000 != 0 { (address, immediate) = effectiveAddress(field) }
        let space = Int((instruction >> 19) & 1)
        let n = Int(((instruction >> 16) & 7) | ((instruction >> 17) & 0x18))
        let write = instruction & 0x8000 != 0
        let value: UInt32
        if write {
            value = immediate ? address : readMemory(space, address)
        } else {
            value = n == Self.a || n == Self.b ? readAccumulator24(n).value : registers[n]
        }
        executeALU(instruction & 0xFF)
        if write {
            aguIndirect = true
            writeRegister(n, value)
        } else {
            writeMemory(space, address, value)
        }
    }

    private mutating func pm8() {
        var ea1 = (instruction >> 8) & 0x1F
        if ea1 >> 3 == 0 { ea1 |= 0x20 }
        var ea2 = ((instruction >> 13) & 3) | ((instruction >> 17) & 0x18)
        if ea1 & 4 == 0 { ea2 |= 4 }
        if ea2 >> 3 == 0 { ea2 |= 0x20 }
        let xAddress = effectiveAddress(ea1).address
        let yAddress = effectiveAddress(ea2).address
        let register1 = [Self.x0, Self.x1, Self.a, Self.b][Int((instruction >> 18) & 3)]
        let register2 = [Self.y0, Self.y1, Self.a, Self.b][Int((instruction >> 16) & 3)]
        let write1 = instruction & 0x8000 != 0, write2 = instruction & 0x40_0000 != 0
        let value1 = write1 ? readMemory(Self.spaceX, xAddress)
            : (register1 >= Self.a ? readAccumulator24(register1).value : registers[register1])
        let value2 = write2 ? readMemory(Self.spaceY, yAddress)
            : (register2 >= Self.a ? readAccumulator24(register2).value : registers[register2])
        executeALU(instruction & 0xFF)
        if write1 {
            if register1 >= Self.a { setAccumulator(register1 - Self.a, Self.extend(value1)) } else { registers[register1] = value1 }
        } else {
            writeMemory(Self.spaceX, xAddress, value1)
        }
        if write2 {
            if register2 >= Self.a { setAccumulator(register2 - Self.a, Self.extend(value2)) } else { registers[register2] = value2 }
        } else {
            writeMemory(Self.spaceY, yAddress, value2)
        }
    }

    // MARK: Instructions without parallel moves

    enum Op8h: UInt8 {
        case andi, bchgAa, bchgEa, bchgPp, bchgReg, bclrAa, bclrEa, bclrPp, bclrReg, bsetAa, bsetEa
        case bsetPp, bsetReg, btstAa, btstEa, btstPp, btstReg, div, doAa, doEa, doImm, doReg, group0
        case jccEa, jccImm, jclrAa, jclrEa, jclrPp, jclrReg, jmpEa, jmpImm, jsccEa, jsccImm, jsclrAa
        case jsclrEa, jsclrPp, jsclrReg, jsetAa, jsetEa, jsetPp, jsetReg, jsrEa, jsrImm, jssetAa
        case jssetEa, jssetPp, jssetReg, lua, movecAa, movecEa, movecImm, movecReg, movemAa, movemEa
        case movep0, movep1, movep23, norm, ori, pm0, repAa, repEa, repImm, repReg, tcc, undefined
    }

    private var bitNumber: UInt32 { instruction & 0x1F }
    private var memorySpace: Int { Int((instruction >> 6) & 1) }
    private var field6: UInt32 { (instruction >> 8) & 0x3F }

    /// The bit-operation operand: memory (space, address) or a register.
    private enum Operand { case memory(Int, UInt32), register(Int) }

    private mutating func operand(_ op: Op8h) -> Operand {
        switch op {
        case .bchgAa, .bclrAa, .bsetAa, .btstAa, .jclrAa, .jsetAa, .jsclrAa, .jssetAa:
            return .memory(memorySpace, field6)
        case .bchgEa, .bclrEa, .bsetEa, .btstEa, .jclrEa, .jsetEa, .jsclrEa, .jssetEa:
            return .memory(memorySpace, effectiveAddress(field6).address)
        case .bchgPp, .bclrPp, .bsetPp, .btstPp, .jclrPp, .jsetPp, .jsclrPp, .jssetPp:
            return .memory(memorySpace, 0xFFC0 + field6)
        default:
            return .register(Int(field6))
        }
    }

    private mutating func read(_ operand: Operand) -> UInt32 {
        switch operand {
        case .memory(let space, let address): return readMemory(space, address)
        case .register(let n): return n == Self.a || n == Self.b ? readAccumulator24(n).value : registers[n]
        }
    }

    private mutating func write(_ operand: Operand, _ value: UInt32) {
        switch operand {
        case .memory(let space, let address): writeMemory(space, address, value)
        case .register(let n): writeRegister(n, value)
        }
    }

    private mutating func execute8h(_ op: Op8h) {
        switch op {
        case .group0: group0()
        case .undefined: undefined()
        case .andi, .ori:
            let value = (instruction >> 8) & 0xFF
            switch instruction & 3 {
            case 0: registers[Self.sr] = op == .andi ? registers[Self.sr] & (value << 8 | 0xFF) : registers[Self.sr] | value << 8
            case 1: registers[Self.sr] = op == .andi ? registers[Self.sr] & (0xFF00 | value) : registers[Self.sr] | value
            case 2:
                registers[Self.omr] = op == .andi ? registers[Self.omr] & value : registers[Self.omr] | value
                modeWait = 3
            default: break
            }
        case .bchgAa, .bchgEa, .bchgPp, .bchgReg, .bclrAa, .bclrEa, .bclrPp, .bclrReg,
             .bsetAa, .bsetEa, .bsetPp, .bsetReg, .btstAa, .btstEa, .btstPp, .btstReg:
            let target = operand(op)
            var value = read(target)
            let bit: UInt32 = 1 << bitNumber
            let carry: UInt32 = value & bit != 0 ? 1 : 0
            switch op {
            case .bchgAa, .bchgEa, .bchgPp, .bchgReg: value = carry != 0 ? value &- bit : value &+ bit
            case .bclrAa, .bclrEa, .bclrPp, .bclrReg: value &= ~bit
            case .bsetAa, .bsetEa, .bsetPp, .bsetReg: value |= bit
            default: break
            }
            if ![.btstAa, .btstEa, .btstPp, .btstReg].contains(op) { write(target, value) }
            registers[Self.sr] = (registers[Self.sr] & ~Self.srC) | carry
            instructionCycles += 2
        case .jclrAa, .jclrEa, .jclrPp, .jclrReg, .jsetAa, .jsetEa, .jsetPp, .jsetReg,
             .jsclrAa, .jsclrEa, .jsclrPp, .jsclrReg, .jssetAa, .jssetEa, .jssetPp, .jssetReg:
            let isRegister = [.jclrReg, .jsetReg, .jsclrReg, .jssetReg].contains(op)
            // Register forms read the target address first, as the reference does.
            var target: UInt32 = 0
            if isRegister { target = readP((pc &+ 1) & 0xFFFF) }
            let source = operand(op)
            let value = read(source)
            if !isRegister { target = readP((pc &+ 1) & 0xFFFF) }
            instructionCycles += 4
            let set = value & (1 << bitNumber) != 0
            let wantsSet = [.jsetAa, .jsetEa, .jsetPp, .jsetReg, .jssetAa, .jssetEa, .jssetPp, .jssetReg].contains(op)
            if set == wantsSet {
                if [.jsclrAa, .jsclrEa, .jsclrPp, .jsclrReg, .jssetAa, .jssetEa, .jssetPp, .jssetReg].contains(op) {
                    stackPush((pc &+ 2) & 0xFFFF, registers[Self.sr])
                }
                pc = target & 0xFFFF
                instructionLength = 0
            } else {
                instructionLength += 1
            }
        case .div: divide()
        case .doAa, .doImm, .doEa, .doReg: startLoop(op)
        case .jccImm, .jsccImm:
            if condition((instruction >> 12) & 0xF) {
                if op == .jsccImm { stackPush((pc &+ instructionLength) & 0xFFFF, registers[Self.sr]) }
                pc = instruction & 0xFFF
                instructionLength = 0
            }
            instructionCycles += 2
        case .jccEa, .jsccEa:
            let target = effectiveAddress(field6).address
            if condition(instruction & 0xF) {
                if op == .jsccEa { stackPush((pc &+ instructionLength) & 0xFFFF, registers[Self.sr]) }
                pc = target & 0xFFFF
                instructionLength = 0
            }
            instructionCycles += 2
        case .jmpEa, .jmpImm:
            pc = op == .jmpImm ? instruction & 0xFFF : effectiveAddress(field6).address & 0xFFFF
            instructionLength = 0
            instructionCycles += 2
        case .jsrImm, .jsrEa:
            let target = op == .jsrImm ? instruction & 0xFFF : effectiveAddress(field6).address & 0xFFFF
            if interruptState != .long {
                stackPush((pc &+ instructionLength) & 0xFFFF, registers[Self.sr])
            } else {
                interruptState = .disabled
            }
            pc = target
            instructionLength = 0
            instructionCycles += 2
        case .lua:
            let n = Int((instruction >> 8) & 7)
            let saved = registers[Self.r0 + n]
            _ = effectiveAddress((instruction >> 8) & 0x1F)
            let updated = registers[Self.r0 + n]
            registers[Self.r0 + n] = saved
            aguIndirect = true
            writeRegister((instruction & 8 != 0 ? Self.n0 : Self.r0) + Int(instruction & 7), updated)
            instructionCycles += 2
        case .movecReg:
            let general = Int(field6), control = Int(instruction & 0x3F)
            aguIndirect = true
            if instruction & 0x8000 != 0 {
                writeRegister(control, general == Self.a || general == Self.b ? readAccumulator24(general).value : registers[general])
            } else {
                writeRegister(general, control == Self.ssh ? stackPop().0 : registers[control])
            }
        case .movecAa, .movecEa:
            let control = Int(instruction & 0x3F)
            if instruction & 0x8000 != 0 {
                var value: UInt32
                if op == .movecAa {
                    value = readMemory(memorySpace, field6)
                } else {
                    let (address, immediate) = effectiveAddress(field6)
                    value = immediate ? address : readMemory(memorySpace, address)
                }
                aguIndirect = true
                writeRegister(control, value)
            } else {
                let address = op == .movecAa ? field6 : effectiveAddress(field6).address
                let value = control == Self.ssh ? stackPop().0 : registers[control]
                writeMemory(memorySpace, address, value)
            }
        case .movecImm:
            aguIndirect = true
            writeRegister(Int(instruction & 0x3F), (instruction >> 8) & 0xFF)
        case .movemAa, .movemEa:
            let n = Int(instruction & 0x3F)
            let address = op == .movemAa ? field6 : effectiveAddress(field6).address
            if instruction & 0x8000 != 0 {
                writeRegister(n, readP(address & 0xFFFF))
            } else {
                writeMemory(Self.spaceP, address & 0xFFFF, readSource(n))
            }
            instructionCycles += 4
        case .movep0:
            let address = 0xFFC0 + (instruction & 0x3F)
            let space = Int((instruction >> 16) & 1)
            let n = Int(field6)
            if instruction & 0x8000 != 0 {
                writeMemory(space, address, readSource(n))
            } else {
                let value = readMemory(space, address)
                aguIndirect = true
                writeRegister(n, value)
            }
            instructionCycles += 2
        case .movep1:
            let peripheral = 0xFFC0 + (instruction & 0x3F)
            let programAddress = effectiveAddress(field6).address & 0xFFFF
            let space = Int((instruction >> 16) & 1)
            if instruction & 0x8000 != 0 {
                writeMemory(space, peripheral, readP(programAddress))
            } else {
                writeMemory(Self.spaceP, programAddress, readMemory(space, peripheral))
            }
            instructionCycles += 4
        case .movep23:
            let peripheral = 0xFFC0 + (instruction & 0x3F)
            let peripheralSpace = Int((instruction >> 16) & 1)
            let (address, immediate) = effectiveAddress(field6)
            if instruction & 0x8000 != 0 {
                writeMemory(peripheralSpace, peripheral, immediate ? address : readMemory(memorySpace, address))
            } else {
                writeMemory(memorySpace, address, readMemory(peripheralSpace, peripheral))
            }
            instructionCycles += 2
        case .norm: normalize()
        case .pm0: pm0()
        case .repAa, .repImm, .repEa, .repReg:
            lcSave = registers[Self.lc]
            pcOnRep = true
            loopRep = true
            switch op {
            // As in the reference, a memory count keeps all 24 bits until the first decrement.
            case .repAa: registers[Self.lc] = readMemory(memorySpace, field6)
            case .repImm: registers[Self.lc] = ((instruction >> 8) & 0xFF) + ((instruction & 0xF) << 8)
            case .repEa: registers[Self.lc] = readMemory(memorySpace, effectiveAddress(field6).address)
            default:
                let n = Int(field6)
                registers[Self.lc] = (n == Self.a || n == Self.b ? readAccumulator24(n).value : registers[n]) & 0xFFFF
            }
            instructionCycles += 2
        case .tcc:
            guard condition((instruction >> 12) & 0xF) else { return }
            // Reserved encodings (no registers) clear B, as in the reference.
            let (source, destination) = Self.tccRegisters[Int((instruction >> 3) & 0xF)]
            let value = source == Self.a || source == Self.b ? accumulator(source - Self.a) : Value56(
                e: registers[source] & 0x80_0000 != 0 ? 0xFF : 0, h: registers[source], l: 0)
            setAccumulator(destination == Self.a ? 0 : 1, value)
            if instruction & 0x1_0000 != 0 {
                aguIndirect = true
                writeRegister(Self.r0 + Int(instruction & 7), registers[Self.r0 + Int((instruction >> 8) & 7)])
            }
        }
    }

    private mutating func group0() {
        switch instruction {
        case 0x000000: break // nop
        case 0x000004: // rti
            let (newPC, newSR) = stackPop()
            pc = newPC
            registers[Self.sr] = newSR
            instructionLength = 0
            instructionCycles += 2
        case 0x000005: setInterrupt(Self.intIllegal, true)
        case 0x000006: instructionCycles += 6 // swi
        case 0x00000C: // rts
            pc = stackPop().0
            instructionLength = 0
            instructionCycles += 2
        case 0x000084: softwareReset()
        case 0x000086, 0x000087: break // wait, stop
        case 0x00008C: // enddo
            let (_, savedSR) = stackPop()
            registers[Self.sr] &= 0x7F
            registers[Self.sr] |= savedSR & Self.srLF
            let (la, lc) = stackPop()
            registers[Self.la] = la
            registers[Self.lc] = lc
        default: undefined()
        }
    }

    private mutating func softwareReset() {
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.ipr), 0)
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.hcr), 0)
        writeHost(0, register: 0)
        writeHost(0x12, register: 1)
        hostport[2] = 0x06
        writeHost(0x0F, register: 3)
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.ssiCRA), 0)
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.ssiCRB), 0)
        periph[0][Self.ssiSR] = 0x40
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.sciSCR), 0)
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.sciSSR), 3)
        writeMemory(Self.spaceX, 0xFFC0 + UInt32(Self.sciSCCR), 0)
        instructionCycles += 2
    }

    private mutating func startLoop(_ op: Op8h) {
        stackPush(registers[Self.la], registers[Self.lc])
        registers[Self.la] = readP((pc &+ 1) & 0xFFFF) & 0xFFFF
        instructionLength += 1
        // As in the reference, the register form takes its count before the second push
        // and the others after it (an absolute address then adds to the pushed PC).
        if op == .doReg {
            let n = Int(field6)
            registers[Self.lc] = (n == Self.a || n == Self.b ? readAccumulator24(n).value : registers[n]) & 0xFFFF
        }
        stackPush((pc &+ instructionLength) & 0xFFFF, registers[Self.sr])
        registers[Self.sr] |= Self.srLF
        switch op {
        case .doAa: registers[Self.lc] = readMemory(memorySpace, field6) & 0xFFFF
        case .doImm: registers[Self.lc] = ((instruction >> 8) & 0xFF) + ((instruction & 0xF) << 8)
        case .doEa: registers[Self.lc] = readMemory(memorySpace, effectiveAddress(field6).address) & 0xFFFF
        default: break
        }
        instructionCycles += 4
    }

    private mutating func divide() {
        let source = registers[[Self.x0, Self.y0, Self.x1, Self.y1][Int((instruction >> 4) & 3)]]
        let d = Int((instruction >> 3) & 1)
        var result = accumulator(d)
        let s = Value56(e: source & 0x80_0000 != 0 ? 0xFF : 0, h: source, l: 0)
        let flags: UInt32
        if ((result.e >> 7) & 1) ^ ((source >> 23) & 1) != 0 {
            flags = Self.asl56(&result)
            _ = Self.add56(s, &result)
        } else {
            flags = Self.asl56(&result)
            _ = Self.sub56(s, &result)
        }
        // The quotient bit is the carry of the add or subtract, which those leave in SR.
        // As in the reference, SR's carry before this instruction is what is shifted in.
        result.l |= registers[Self.sr] & 1
        setAccumulator(d, result)
        registers[Self.sr] &= ~(Self.srC | Self.srV)
        registers[Self.sr] |= 1 - ((result.e >> 7) & 1)
        registers[Self.sr] |= flags & (Self.srL | Self.srV)
    }

    private mutating func normalize() {
        let s = registers[Self.sr]
        let e = (s >> 5) & 1
        let euz = ~e & (s >> 4) & ~(s >> 2) & 1
        let d = Int((instruction >> 3) & 1)
        var result = accumulator(d)
        let r = Self.r0 + Int((instruction >> 8) & 7)
        var flags: UInt32 = 0
        if euz != 0 {
            flags = Self.asl56(&result)
            registers[r] = (registers[r] &- 1) & 0xFFFF
        } else if e != 0 {
            flags = Self.asr56(&result)
            registers[r] = (registers[r] &+ 1) & 0xFFFF
        }
        setAccumulator(d, result)
        updateEUNZ(result)
        setVC(flags)
    }

    // MARK: Host interface

    private mutating func updateTRDY() {
        let trdy = (hostport[2] >> 1) & ~UInt8(truncatingIfNeeded: periph[0][Self.hsr]) & 1
        hostport[2] = (hostport[2] & ~4) | trdy << 2
    }

    private mutating func updateHREQ() {
        if hostport[0] & hostport[2] & 3 != 0 {
            hostport[2] |= 0x80
            hostRequest = true
        } else {
            hostport[2] &= 0x7F
            hostRequest = false
        }
    }

    private mutating func dspToHost() {
        guard hostport[2] & 1 == 0, periph[0][Self.hsr] & 2 == 0 else { return }
        hostport[7] = UInt8(truncatingIfNeeded: hostTransmitDSP)
        hostport[6] = UInt8(truncatingIfNeeded: hostTransmitDSP >> 8)
        hostport[5] = UInt8(truncatingIfNeeded: hostTransmitDSP >> 16)
        periph[0][Self.hsr] |= 2
        setInterrupt(Self.intHostTransmit, true)
        hostport[2] |= 1
        updateHREQ()
    }

    private mutating func hostToDSP() {
        guard hostport[2] & 2 == 0, periph[0][Self.hsr] & 1 == 0 else { return }
        hostReceiveDSP = UInt32(hostport[11]) | UInt32(hostport[10]) << 8 | UInt32(hostport[9]) << 16
        periph[0][Self.hsr] |= 1
        setInterrupt(Self.intHostReceive, true)
        hostport[2] |= 2
        updateHREQ()
        updateTRDY()
    }

    private mutating func hostportDSPRead() {
        periph[0][Self.hsr] &= ~1
        setInterrupt(Self.intHostReceive, false)
        updateTRDY()
        hostToDSP()
    }

    private mutating func hostportDSPWrite() {
        periph[0][Self.hsr] &= ~2
        setInterrupt(Self.intHostTransmit, false)
        dspToHost()
    }

    /// A host read of register 0–7: ICR, CVR, ISR, IVR, unused, RXH, RXM, RXL.
    mutating func readHost(_ register: Int) -> UInt8 {
        let value = hostport[register & 7]
        if register & 7 == 7 {
            hostport[2] &= ~1
            dspToHost()
            updateHREQ()
        }
        return value
    }

    /// A host write of register 0–7: ICR, CVR, ISR (read-only), IVR, unused, TXH, TXM, TXL.
    mutating func writeHost(_ value: UInt8, register: Int) {
        switch register & 7 {
        case 0:
            hostport[0] = value & 0xFB
            periph[0][Self.hsr] = (periph[0][Self.hsr] & ~0x18) | UInt32(hostport[0] & 0x18)
            dmaMode = Int((hostport[0] & 0x60) >> 5)
            if dmaMode == 0 {
                hostport[2] &= ~0x40
            } else {
                hostport[2] |= 0x40
                dmaDirection = hostport[0] & 3
            }
            if hostport[0] & 0x80 != 0 {
                if hostport[0] & 1 != 0 {
                    hostport[2] &= ~1
                    periph[0][Self.hsr] |= 2
                    setInterrupt(Self.intHostTransmit, true)
                }
                if hostport[0] & 2 != 0 {
                    hostport[2] |= 2
                    periph[0][Self.hsr] &= ~1
                    setInterrupt(Self.intHostReceive, false)
                }
                dmaAddressCounter = 0
                hostport[0] &= 0x7F
            }
            if !running && mode == 1 && hostport[0] & 8 != 0 { finishBootstrap() }
            updateHREQ()
        case 1:
            hostport[1] = value & 0x9F
            if value & 0x80 != 0 {
                periph[0][Self.hsr] |= 4
                setInterrupt(Self.intHostCommand, true)
            } else {
                periph[0][Self.hsr] &= ~4
                setInterrupt(Self.intHostCommand, false)
            }
        case 2, 4: break
        case 3: hostport[3] = value
        case 5: hostport[9] = value
        case 6: hostport[10] = value
        default:
            hostport[11] = value
            if !running && mode == 1 {
                ramInternal[2][bootstrapPosition] = UInt32(hostport[9]) << 16 | UInt32(hostport[10]) << 8 | UInt32(value)
                bootstrapPosition += 1
                if bootstrapPosition == 0x200 { finishBootstrap() }
            } else {
                if hostport[2] & 4 != 0 {
                    hostReceiveDSP = UInt32(hostport[11]) | UInt32(hostport[10]) << 8 | UInt32(hostport[9]) << 16
                    periph[0][Self.hsr] |= 1
                    setInterrupt(Self.intHostReceive, true)
                } else {
                    hostport[2] &= ~2
                    updateHREQ()
                }
                updateTRDY()
                hostToDSP()
            }
        }
    }

    private mutating func finishBootstrap() {
        registers[Self.r0] = UInt32(bootstrapPosition)
        registers[Self.omr] = 2
        mode = 2
        running = true
    }

    /// P memory as the host sees it after loading, for tests and diagnostics.
    func programWord(_ address: Int) -> UInt32 {
        address < 0x200 ? ramInternal[2][address] : ramExternal?[address & (externalWords - 1)] ?? 0
    }

    // MARK: Tables

    static let opcodes8h: [Op8h] = [
        .group0, .undefined, .undefined, .undefined, .group0, .andi, .undefined, .ori,
        .undefined, .undefined, .undefined, .undefined, .undefined, .andi, .undefined, .ori,
        .undefined, .undefined, .undefined, .undefined, .undefined, .andi, .undefined, .ori,
        .undefined, .undefined, .undefined, .undefined, .undefined, .andi, .undefined, .ori,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .div, .div, .undefined, .undefined, .undefined, .undefined,
        .norm, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .tcc, .tcc, .tcc, .tcc, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .lua, .undefined, .undefined, .undefined, .undefined, .movecReg, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .movecReg, .undefined, .undefined,
        .undefined, .movecAa, .undefined, .movecAa, .undefined, .movecImm, .undefined, .undefined,
        .undefined, .movecEa, .undefined, .movecEa, .undefined, .movecImm, .undefined, .undefined,
        .undefined, .movecAa, .undefined, .movecAa, .undefined, .movecImm, .undefined, .undefined,
        .undefined, .movecEa, .undefined, .movecEa, .undefined, .movecImm, .undefined, .undefined,
        .doAa, .repAa, .doAa, .repAa, .doImm, .repImm, .undefined, .undefined,
        .doEa, .repEa, .doEa, .repEa, .doImm, .repImm, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .doImm, .repImm, .undefined, .undefined,
        .doReg, .repReg, .undefined, .undefined, .doImm, .repImm, .undefined, .undefined,
        .movemAa, .movemAa, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .movemEa, .movemEa, .undefined, .undefined,
        .movemAa, .movemAa, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .movemEa, .movemEa, .undefined, .undefined,
        .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0,
        .movep0, .movep0, .movep1, .movep1, .movep23, .movep23, .movep23, .movep23,
        .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0,
        .movep0, .movep0, .movep1, .movep1, .movep23, .movep23, .movep23, .movep23,
        .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0,
        .movep0, .movep0, .movep1, .movep1, .movep23, .movep23, .movep23, .movep23,
        .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0, .pm0,
        .movep0, .movep0, .movep1, .movep1, .movep23, .movep23, .movep23, .movep23,
        .bclrAa, .bsetAa, .bclrAa, .bsetAa, .jclrAa, .jsetAa, .jclrAa, .jsetAa,
        .bclrEa, .bsetEa, .bclrEa, .bsetEa, .jclrEa, .jsetEa, .jclrEa, .jsetEa,
        .bclrPp, .bsetPp, .bclrPp, .bsetPp, .jclrPp, .jsetPp, .jclrPp, .jsetPp,
        .jclrReg, .jsetReg, .bclrReg, .bsetReg, .jmpEa, .jccEa, .undefined, .undefined,
        .bchgAa, .btstAa, .bchgAa, .btstAa, .jsclrAa, .jssetAa, .jsclrAa, .jssetAa,
        .bchgEa, .btstEa, .bchgEa, .btstEa, .jsclrEa, .jssetEa, .jsclrEa, .jssetEa,
        .bchgPp, .btstPp, .bchgPp, .btstPp, .jsclrPp, .jssetPp, .jsclrPp, .jssetPp,
        .jsclrReg, .jssetReg, .bchgReg, .btstReg, .jsrEa, .jsccEa, .undefined, .undefined,
        .jmpImm, .jmpImm, .jmpImm, .jmpImm, .jmpImm, .jmpImm, .jmpImm, .jmpImm,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .jsrImm, .jsrImm, .jsrImm, .jsrImm, .jsrImm, .jsrImm, .jsrImm, .jsrImm,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined, .undefined,
        .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm,
        .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm,
        .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm,
        .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm, .jccImm,
        .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm,
        .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm,
        .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm,
        .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm, .jsccImm,
    ]

    static let xRom: [UInt32] = [
        0x7D7C00, 0x797C00, 0x757C00, 0x717C00, 0x6D7C00, 0x697C00, 0x657C00, 0x617C00,
        0x5D7C00, 0x597C00, 0x557C00, 0x517C00, 0x4D7C00, 0x497C00, 0x457C00, 0x417C00,
        0x3E7C00, 0x3C7C00, 0x3A7C00, 0x387C00, 0x367C00, 0x347C00, 0x327C00, 0x307C00,
        0x2E7C00, 0x2C7C00, 0x2A7C00, 0x287C00, 0x267C00, 0x247C00, 0x227C00, 0x207C00,
        0x1EFC00, 0x1DFC00, 0x1CFC00, 0x1BFC00, 0x1AFC00, 0x19FC00, 0x18FC00, 0x17FC00,
        0x16FC00, 0x15FC00, 0x14FC00, 0x13FC00, 0x12FC00, 0x11FC00, 0x10FC00, 0x0FFC00,
        0x0F3C00, 0x0EBC00, 0x0E3C00, 0x0DBC00, 0x0D3C00, 0x0CBC00, 0x0C3C00, 0x0BBC00,
        0x0B3C00, 0x0ABC00, 0x0A3C00, 0x09BC00, 0x093C00, 0x08BC00, 0x083C00, 0x07BC00,
        0x075C00, 0x071C00, 0x06DC00, 0x069C00, 0x065C00, 0x061C00, 0x05DC00, 0x059C00,
        0x055C00, 0x051C00, 0x04DC00, 0x049C00, 0x045C00, 0x041C00, 0x03DC00, 0x039C00,
        0x036C00, 0x034C00, 0x032C00, 0x030C00, 0x02EC00, 0x02CC00, 0x02AC00, 0x028C00,
        0x026C00, 0x024C00, 0x022C00, 0x020C00, 0x01EC00, 0x01CC00, 0x01AC00, 0x018C00,
        0x017400, 0x016400, 0x015400, 0x014400, 0x013400, 0x012400, 0x011400, 0x010400,
        0x00F400, 0x00E400, 0x00D400, 0x00C400, 0x00B400, 0x00A400, 0x009400, 0x008400,
        0x007800, 0x007000, 0x006800, 0x006000, 0x005800, 0x005000, 0x004800, 0x004000,
        0x003800, 0x003000, 0x002800, 0x002000, 0x001800, 0x001000, 0x000800, 0x000000,
        0x158000, 0x148000, 0x178000, 0x168000, 0x118000, 0x108000, 0x138000, 0x128000,
        0x1D8000, 0x1C8000, 0x1F8000, 0x1E8000, 0x198000, 0x188000, 0x1B8000, 0x1A8000,
        0x0AC000, 0x0A4000, 0x0BC000, 0x0B4000, 0x08C000, 0x084000, 0x09C000, 0x094000,
        0x0EC000, 0x0E4000, 0x0FC000, 0x0F4000, 0x0CC000, 0x0C4000, 0x0DC000, 0x0D4000,
        0x560000, 0x520000, 0x5E0000, 0x5A0000, 0x460000, 0x420000, 0x4E0000, 0x4A0000,
        0x760000, 0x720000, 0x7E0000, 0x7A0000, 0x660000, 0x620000, 0x6E0000, 0x6A0000,
        0x2B0000, 0x290000, 0x2F0000, 0x2D0000, 0x230000, 0x210000, 0x270000, 0x250000,
        0x3B0000, 0x390000, 0x3F0000, 0x3D0000, 0x330000, 0x310000, 0x370000, 0x350000,
        0x015800, 0x014800, 0x017800, 0x016800, 0x011800, 0x010800, 0x013800, 0x012800,
        0x01D800, 0x01C800, 0x01F800, 0x01E800, 0x019800, 0x018800, 0x01B800, 0x01A800,
        0x005800, 0x004800, 0x007800, 0x006800, 0x001800, 0x000800, 0x003800, 0x002800,
        0x00D800, 0x00C800, 0x00F800, 0x00E800, 0x009800, 0x008800, 0x00B800, 0x00A800,
        0x056000, 0x052000, 0x05E000, 0x05A000, 0x046000, 0x042000, 0x04E000, 0x04A000,
        0x076000, 0x072000, 0x07E000, 0x07A000, 0x066000, 0x062000, 0x06E000, 0x06A000,
        0x02B000, 0x029000, 0x02F000, 0x02D000, 0x023000, 0x021000, 0x027000, 0x025000,
        0x03B000, 0x039000, 0x03F000, 0x03D000, 0x033000, 0x031000, 0x037000, 0x035000,
    ]
    static let yRom: [UInt32] = [
        0x000000, 0x03242B, 0x0647D9, 0x096A90, 0x0C8BD3, 0x0FAB27, 0x12C810, 0x15E214,
        0x18F8B8, 0x1C0B82, 0x1F19F9, 0x2223A5, 0x25280C, 0x2826B9, 0x2B1F35, 0x2E110A,
        0x30FBC5, 0x33DEF3, 0x36BA20, 0x398CDD, 0x3C56BA, 0x3F174A, 0x41CE1E, 0x447ACD,
        0x471CED, 0x49B415, 0x4C3FE0, 0x4EBFE9, 0x5133CD, 0x539B2B, 0x55F5A5, 0x5842DD,
        0x5A827A, 0x5CB421, 0x5ED77D, 0x60EC38, 0x62F202, 0x64E889, 0x66CF81, 0x68A69F,
        0x6A6D99, 0x6C2429, 0x6DCA0D, 0x6F5F03, 0x70E2CC, 0x72552D, 0x73B5EC, 0x7504D3,
        0x7641AF, 0x776C4F, 0x788484, 0x798A24, 0x7A7D05, 0x7B5D04, 0x7C29FC, 0x7CE3CF,
        0x7D8A5F, 0x7E1D94, 0x7E9D56, 0x7F0992, 0x7F6237, 0x7FA737, 0x7FD888, 0x7FF622,
        0x7FFFFF, 0x7FF622, 0x7FD888, 0x7FA737, 0x7F6237, 0x7F0992, 0x7E9D56, 0x7E1D94,
        0x7D8A5F, 0x7CE3CF, 0x7C29FC, 0x7B5D04, 0x7A7D05, 0x798A24, 0x788484, 0x776C4F,
        0x7641AF, 0x7504D3, 0x73B5EC, 0x72552D, 0x70E2CC, 0x6F5F03, 0x6DCA0D, 0x6C2429,
        0x6A6D99, 0x68A69F, 0x66CF81, 0x64E889, 0x62F202, 0x60EC38, 0x5ED77D, 0x5CB421,
        0x5A827A, 0x5842DD, 0x55F5A5, 0x539B2B, 0x5133CD, 0x4EBFE9, 0x4C3FE0, 0x49B415,
        0x471CED, 0x447ACD, 0x41CE1E, 0x3F174A, 0x3C56BA, 0x398CDD, 0x36BA20, 0x33DEF3,
        0x30FBC5, 0x2E110A, 0x2B1F35, 0x2826B9, 0x25280C, 0x2223A5, 0x1F19F9, 0x1C0B82,
        0x18F8B8, 0x15E214, 0x12C810, 0x0FAB27, 0x0C8BD3, 0x096A90, 0x0647D9, 0x03242B,
        0x000000, 0xFCDBD5, 0xF9B827, 0xF69570, 0xF3742D, 0xF054D9, 0xED37F0, 0xEA1DEC,
        0xE70748, 0xE3F47E, 0xE0E607, 0xDDDC5B, 0xDAD7F4, 0xD7D947, 0xD4E0CB, 0xD1EEF6,
        0xCF043B, 0xCC210D, 0xC945E0, 0xC67323, 0xC3A946, 0xC0E8B6, 0xBE31E2, 0xBB8533,
        0xB8E313, 0xB64BEB, 0xB3C020, 0xB14017, 0xAECC33, 0xAC64D5, 0xAA0A5B, 0xA7BD23,
        0xA57D86, 0xA34BDF, 0xA12883, 0x9F13C8, 0x9D0DFE, 0x9B1777, 0x99307F, 0x975961,
        0x959267, 0x93DBD7, 0x9235F3, 0x90A0FD, 0x8F1D34, 0x8DAAD3, 0x8C4A14, 0x8AFB2D,
        0x89BE51, 0x8893B1, 0x877B7C, 0x8675DC, 0x8582FB, 0x84A2FC, 0x83D604, 0x831C31,
        0x8275A1, 0x81E26C, 0x8162AA, 0x80F66E, 0x809DC9, 0x8058C9, 0x802778, 0x8009DE,
        0x800000, 0x8009DE, 0x802778, 0x8058C9, 0x809DC9, 0x80F66E, 0x8162AA, 0x81E26C,
        0x8275A1, 0x831C31, 0x83D604, 0x84A2FC, 0x8582FB, 0x8675DC, 0x877B7C, 0x8893B1,
        0x89BE51, 0x8AFB2D, 0x8C4A14, 0x8DAAD3, 0x8F1D34, 0x90A0FD, 0x9235F3, 0x93DBD7,
        0x959267, 0x975961, 0x99307F, 0x9B1777, 0x9D0DFE, 0x9F13C8, 0xA12883, 0xA34BDF,
        0xA57D86, 0xA7BD23, 0xAA0A5B, 0xAC64D5, 0xAECC33, 0xB14017, 0xB3C020, 0xB64BEB,
        0xB8E313, 0xBB8533, 0xBE31E2, 0xC0E8B6, 0xC3A946, 0xC67323, 0xC945E0, 0xCC210D,
        0xCF043B, 0xD1EEF6, 0xD4E0CB, 0xD7D947, 0xDAD7F4, 0xDDDC5B, 0xE0E607, 0xE3F47E,
        0xE70748, 0xEA1DEC, 0xED37F0, 0xF054D9, 0xF3742D, 0xF69570, 0xF9B827, 0xFCDBD5,
    ]
    static let pRom: [UInt32] = [
        0x62F400, 0x00FFE9, 0x61F400, 0x00C000, 0x300000, 0x07E18C, 0x200037, 0x0E0009,
        0x0040F9, 0x060082, 0x00001B, 0x0E6012, 0x060380, 0x000010, 0x07D98A, 0x0608A0,
        0x200022, 0x0C001B, 0x0AA020, 0x0AA983, 0x000017, 0x00008C, 0x0C001C, 0x0A6280,
        0x000013, 0x54F000, 0x00FFEB, 0x07588C, 0x0502BA, 0x0000B9, 0x0C0000, 0x000000,
    ]
}
