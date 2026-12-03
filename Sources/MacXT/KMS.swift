/// Keyboard/mouse/sound monitor interface at $0200E000 (16 bytes, aliased through
/// $0200EFFF). Reference: Previous src/kms.c and src/ioMemTabNEXT.c 205–211 (itomato
/// mirror HEAD 3c34677); this is emulator evidence, not NeXT hardware documentation.
/// Non-turbo chip revision 0. Keyboard/mouse register commands answer with Previous's
/// "no response" or version records. Host key presses arrive through `key` and mouse
/// movement and buttons through `mouse`.
/// Sound output runs its DMA channel at the playback rate and discards the samples: no
/// sound is played. Sound input and CODEC DMA are not modeled and throw `Unsupported`;
/// single analog samples and volume control are accepted without effect.
struct KMS {
    enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32), keyboardReset

        var description: String {
            switch self {
            case .command(let command, let data):
                String(format: "Unimplemented KMS command $%02X (data $%08X)", command, data)
            case .keyboardReset: "Unimplemented keyboard-initiated CPU reset"
            }
        }
    }

    // Interrupt status bits, Previous src/sysReg.h 27–55.
    static let keyMouseInterrupt: UInt32 = 0x0000_0008
    static let monitorInterrupt: UInt32 = 0x0000_0010
    static let soundOverrunInterrupt: UInt32 = 0x0000_0100
    static let nmiInterrupt: UInt32 = 0x8000_0000

    private var sound: UInt8 = 0, keyMouse: UInt8 = 0, transmit: UInt8 = 0, commandStatus: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0
    private var keyMouseData: UInt32 = 0
    private var scratch: UInt32 = 0 // $0200E00C: plain storage in Previous.
    private var deviceAddress: UInt32 = 0
    /// Chip revision: 0 on non-turbo boards, 1 on turbo boards (Previous kms.c 176–178,
    /// 730). Revision 1 keeps device address 0 and reports itself in version records.
    var revision: UInt8 = 0
    private var pollMask: UInt32 = 0
    private var deviceData = [UInt32](repeating: 0, count: 16)
    private(set) var soundOutActive = false
    private var soundOutDoubles = false
    private var soundOutWait = 0

    /// Reads one byte; `interrupts` is the board's interrupt status register.
    mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset & 0xF {
        case 0: return sound
        case 1: return keyMouse
        case 2: return transmit
        case 3: return commandStatus
        case let lane where lane < 8: return byte(of: data, lane: lane)
        case let lane where lane < 12:
            // KMS_KM_Data_Read: reading acknowledges keyboard/mouse data.
            keyMouse &= ~0xC0
            interrupts &= ~Self.keyMouseInterrupt
            return byte(of: keyMouseData, lane: lane)
        case let lane: return byte(of: scratch, lane: lane)
        }
    }

    /// A byte write; a byte written to the data register is replicated to all four lanes
    /// (Previous src/ioMem.c IoMem_bput).
    mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        switch offset & 0xF {
        case 0:
            sound = sound & ~0x88 | value & 0x88
            // KMS_Ctrl_Snd_Write: the underrun clears only while sound output is stopped.
            // Sound input is never active, so its overrun clear always applies.
            if value & 0x20 != 0 && !soundOutActive { sound &= ~0x60; interrupts &= ~Self.soundOverrunInterrupt }
            if value & 0x02 != 0 { sound &= ~0x06; interrupts &= ~Self.soundOverrunInterrupt }
        case 1:
            if value & 0x20 != 0 { keyMouse &= ~0xE0; interrupts &= ~Self.keyMouseInterrupt }
            if value & 0x10 != 0 { keyMouse &= ~0x10; interrupts &= ~Self.nmiInterrupt }
            if value & 0x02 != 0 { keyMouse &= ~0x0E; interrupts &= ~Self.monitorInterrupt }
        case 2:
            if transmit & 2 != 0 && value & 2 == 0 { reset(interrupts: &interrupts) }
            transmit = transmit & ~3 | value & 3
        case 3: command = value
        case 4..<8: try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        case 8..<12: break // Read handler always returns the received record.
        case let lane:
            let shift = (15 - lane) * 8
            scratch = scratch & ~(0xFF << shift) | UInt32(value) << shift
        }
    }

    /// The aligned long write to $0200E004 that sends one command with its data.
    mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        data = value
        if transmit & 1 != 0 {
            try commandOut(command, value, interrupts: &interrupts)
        } else {
            try commandIn(command, value, interrupts: &interrupts)
        }
    }

    /// Board reset: Previous KMS_Reset with revision 0 (non-turbo).
    mutating func reset() {
        var ignored: UInt32 = 0
        reset(interrupts: &ignored)
    }

    private func byte(of word: UInt32, lane: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: word >> ((3 - lane & 3) * 8))
    }

    private mutating func reset(interrupts: inout UInt32) {
        sound = 0; keyMouse = 0; transmit = 0; commandStatus = 0
        soundOutActive = false
        command = 0; data = 0; keyMouseData = 0
        deviceAddress = 0; pollMask = 0
        deviceData = [UInt32](repeating: 0, count: 16)
        interrupts &= ~(Self.keyMouseInterrupt | Self.soundOverrunInterrupt | Self.monitorInterrupt | Self.nmiInterrupt)
    }

    /// Commands from the CPU to the interface (kms_command_in).
    private mutating func commandIn(_ command: UInt8, _ value: UInt32, interrupts: inout UInt32) throws {
        guard transmit & 2 != 0 else { return }
        switch command {
        case 0xFF: if value == 0xFFFF_FFFF { reset(interrupts: &interrupts) }
        case 0xC6: pollMask = value
        case 0xC5: keyMouseAccess(value, interrupts: &interrupts)
        case 0xC7, 0xC4:
            // Analog sound out and the volume control logic (speaker enable, low-pass
            // filter, serially loaded attenuation; Previous src/snd.c 216–316) act on the
            // host's audio output only. No sound is played, so both are accepted and dropped.
            break
        default:
            let kind = command & 0xC7
            if kind == 0x07 {
                if command & 0x08 != 0 {
                    // snd_start_output: the output loop starts (or restarts) 1 µs later.
                    // Bits $10/$20 select 22.05 kHz samples doubled by repetition or zeros.
                    soundOutActive = true
                    soundOutDoubles = command & 0x10 != 0
                    soundOutWait = 1
                } else {
                    sound &= ~0x60
                    soundOutActive = false
                }
            } else if kind == 0x03 {
                guard command & 0x08 == 0 else { throw Unsupported.command(command, value) }
                // Disabling sound input, which never started, only clears its status bits.
                sound &= ~0x06
            }
            // Unknown commands are logged and ignored by Previous; 0xC2 is one on rev 0.
        }
    }

    /// Commands from the interface to the CPU (kms_command_out), reached through loopback.
    private mutating func commandOut(_ command: UInt8, _ value: UInt32, interrupts: inout UInt32) throws {
        guard transmit & 2 != 0 else { return }
        switch command {
        case 0xC6: try receive(value, interrupts: &interrupts)
        case 0x0F:
            commandStatus = command
            sound |= 0x20
            interrupts |= Self.soundOverrunInterrupt
        case 0xC7, 0x07: throw Unsupported.command(command, value) // CODEC in, sound-out DMA
        default: break
        }
    }

    private mutating func receive(_ value: UInt32, interrupts: inout UInt32) throws {
        switch value & 0x7000_FFFF {
        case 0x1000_A825: throw Unsupported.keyboardReset
        case 0x1000_8826, 0x1000_9026, 0x1000_9826:
            interrupts |= Self.nmiInterrupt
            return
        default: break
        }
        keyMouseData = value
        if keyMouse & 0x40 != 0 { keyMouse |= 0x20 }
        keyMouse |= 0xC0
        interrupts |= Self.keyMouseInterrupt
    }

    /// One microsecond of the sound output loop (Previous snd.c SND_Out_Handler without
    /// host audio): request the next DMA buffer, let it "play" for 23 µs a sample frame,
    /// and report an underrun every 100 µs while the channel has nothing to send.
    mutating func soundOutMicrosecond(dma: inout DMAController, ram: [UInt8], interrupts: inout UInt32) {
        guard soundOutActive else { return }
        soundOutWait -= 1
        guard soundOutWait <= 0 else { return }
        soundOutWait = 100
        // kms_command_out: nothing reaches the CPU while the interface is in reset.
        guard transmit & 2 != 0 else { return }
        commandStatus = 0x07 // sound out request
        sound |= 0x40
        let bytes = dma.soundOut(ram: ram, interrupts: &interrupts)
        if bytes > 0 {
            soundOutWait = bytes / 4 * (soundOutDoubles ? 2 : 1) * 23
        } else {
            commandStatus = 0x0F // sound out underrun
            sound |= 0x20
            interrupts |= Self.soundOverrunInterrupt
        }
    }

    /// A host key press or release (kms_keydown/kms_keyup): `keycode` is the 7-bit NeXT
    /// key code and `modifiers` the seven modifier bits of a keyboard record (control,
    /// left/right shift, left/right command, left/right alternate from bit 0 up). The
    /// record is delivered only while the guest polls the keyboard's address
    /// (km_internal_poll); a second record before the guest reads the first overruns it,
    /// as on Previous. The power key ($58) drives the RTC power circuit, which is not
    /// modeled, and is ignored.
    mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        guard keycode != 0x58 else { return }
        let device = Int(deviceAddress & 0x0E)
        deviceData[device] = 0x8000 | UInt32(modifiers & 0x7F) << 8 | (down ? 0 : 0x80) | UInt32(keycode & 0x7F)
        // Previous compares the six address nibbles in bits 31–8 of the poll mask.
        guard transmit & 2 != 0,
              stride(from: 28, to: 4, by: -4).contains(where: { (pollMask >> $0) & 0x0F == UInt32(device) }) else { return }
        // Address byte: master device, internal poll.
        try receive(deviceData[device] | UInt32(0x10 | device) << 24, interrupts: &interrupts)
    }

    /// Host mouse movement and button state (kms_mouse_move/kms_mouse_button). `dx` and `dy`
    /// are host pixels, right and down positive, limited to 63 per record; the mouse
    /// reports them negated as 7-bit two's complement. Like a key record it is delivered
    /// only while the guest polls the mouse's address, the keyboard's address with bit 0 set.
    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        let x = UInt32(truncatingIfNeeded: -max(-63, min(63, dx))) & 0x7F
        let y = UInt32(truncatingIfNeeded: -max(-63, min(63, dy))) & 0x7F
        let device = Int(deviceAddress & 0x0E) | 1
        deviceData[device] = y << 9 | (right ? 0 : 0x100) | x << 1 | (left ? 0 : 1)
        guard transmit & 2 != 0,
              stride(from: 28, to: 4, by: -4).contains(where: { (pollMask >> $0) & 0x0F == UInt32(device) }) else { return }
        // The address byte has no master bit, so no magic key combination can match.
        try? receive(deviceData[device] | UInt32(device) << 24, interrupts: &interrupts)
    }

    /// True while the guest has not yet read the last keyboard or mouse record.
    var recordPending: Bool { keyMouse & 0x40 != 0 }

    /// Keyboard/mouse register access (km_access); every path ends in a response record.
    private mutating func keyMouseAccess(_ value: UInt32, interrupts: inout UInt32) {
        let request = UInt8(value >> 24), argument = UInt8(truncatingIfNeeded: value >> 16)
        let device = request & 0x0F
        if request == 0x0F {
            deviceAddress = 0; pollMask = 0
            deviceData = [UInt32](repeating: 0, count: 16)
        } else if request == 0xEF {
            deviceAddress = revision == 0 ? UInt32(argument & 0x0E) : 0 // Only revision 0 keeps the address.
        } else if request & 0x10 != 0 {
            // Records carry address byte $20 (user poll; km_user_poll/km_version clear
            // the device bits). The magic-key check cannot match them, so try? never drops.
            switch (request & 0xE0) >> 5 {
            case 0: // User poll of the device's latest record, then a no-response record.
                try? receive(deviceData[Int(device)] | 0x2000_0000, interrupts: &interrupts)
            case 7: // Version: revision 0, device revision 1, id 1 (keyboard) or 2 (mouse).
                try? receive((device & 1 != 0 ? 0x0102 : 0x0101) | UInt32(revision) << 16 | 0x2000_0000, interrupts: &interrupts)
                return
            default: break
            }
        }
        // km_no_response: user poll, no response, invalid.
        try? receive(UInt32(0x70) << 24, interrupts: &interrupts)
    }
}
