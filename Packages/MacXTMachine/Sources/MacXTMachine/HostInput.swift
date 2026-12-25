// Host input on its way to the guest: keys, buttons and pointer movement, queued until the
// guest has read what went before, and movement sent in records that land where the pointer
// should be in spite of NeXTSTEP's acceleration. From CLEANROOM_SPEC.md 3.8.2.
// Manual: none; the queue is MacXT's own, the acceleration bands are NeXTSTEP's ([compat]).

// MARK: - Mouse records

/// One keyboard/mouse-interface movement record and the multiplier NeXTSTEP applies to it.
struct MouseRecord: Equatable {
    var dx: Int, dy: Int, factor: Int

    /// The size NeXTSTEP uses to pick its acceleration: the sum of the absolute axes.
    static func size(_ a: Int, _ b: Int) -> Int { a + b }

    /// Every small record worth considering, largest acceleration band first.
    static let ladder: [MouseRecord] = [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)].flatMap { band in
        (0 ... band.0).flatMap { x in
            (0 ... band.0).compactMap { y in size(x, y) == band.0 ? MouseRecord(dx: x, dy: y, factor: band.1) : nil }
        }
    }

    var reach: Int { (dx + dy) * factor }

    func fits(_ width: Int, _ height: Int) -> Bool { dx * factor <= width && dy * factor <= height }

    /// Small records never move either axis more than 48 pixels. Preserve ladder order for ties.
    private static let smallRecords: [MouseRecord] = (0..<49 * 49).map { index in
        ladder.reduce(MouseRecord(dx: 0, dy: 0, factor: 1)) { held, next in
            next.fits(index / 49, index % 49) && next.reach > held.reach ? next : held
        }
    }

    /// The record whose accelerated movement gets furthest toward (x, y) without passing it.
    static func toward(_ x: Int, _ y: Int) -> MouseRecord {
        let width = abs(x), height = abs(y)
        let coarse = MouseRecord(dx: Swift.min(63, width / 10), dy: Swift.min(63, height / 10), factor: 10)
        // A valid coarse record reaches at least 70 pixels; the small ladder reaches at most 64.
        let pick = size(coarse.dx, coarse.dy) >= 7 ? coarse
            : smallRecords[Swift.min(width, 48) * 49 + Swift.min(height, 48)]
        return MouseRecord(dx: pick.dx * x.signum(), dy: pick.dy * y.signum(), factor: pick.factor)
    }
}

// MARK: - Host input waiting for the guest

struct InputDesk {
    enum Event {
        case press(UInt8, modifiers: UInt8, down: Bool)
        case buttons(left: Bool, right: Bool)
        /// Movement made before the button change that follows it: it lands first.
        case motion(dx: Int, dy: Int)
    }

    private var events: [Event] = []
    private var eventHead = 0
    var driftX = 0, driftY = 0
    /// Movement that must be delivered before any further queued event.
    var owedX = 0, owedY = 0
    var nextMotionAt = 0
    /// Where the guest's kernel has the mouse speed, and when to look for it again.
    var scalingAt: Int?
    var nextScalingSearch = 0
    var heldLeft = false, heldRight = false
    var sentLeft = false, sentRight = false

    var hasEvents: Bool { eventHead < events.count }
    var hasOwed: Bool { owedX != 0 || owedY != 0 }
    var hasDrift: Bool { driftX != 0 || driftY != 0 || hasOwed }
    var hasWork: Bool { hasEvents || hasDrift }

    mutating func append(_ event: Event) { events.append(event) }

    mutating func takeEvent() -> Event {
        if events.count == 1 { return events.removeLast() }
        let event = events[eventHead]
        eventHead += 1
        if eventHead == events.count {
            events.removeAll(keepingCapacity: true)
            eventHead = 0
        } else if eventHead >= 1024, eventHead >= events.count - eventHead {
            // Compact only after consuming at least half: amortized constant-time dequeue.
            events.removeFirst(eventHead)
            eventHead = 0
        }
        return event
    }

    mutating func clear() {
        events = []
        eventHead = 0
        driftX = 0; driftY = 0
        owedX = 0; owedY = 0
        nextMotionAt = 0
        scalingAt = nil
        nextScalingSearch = 0
    }
}

// MARK: Input

extension NeXTMachine {
    public func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) {
        desk.append(.press(keycode, modifiers: modifiers, down: down))
    }

    /// The keyboard's Power key. It has a line of its own, past the keyboard's queue.
    public func pressPowerKey() { bus.pressPowerKey() }

    /// Whether the guest listens for it, nil while that cannot be told: a kernel lets its interrupt
    /// through, the ROM never does. While a kernel asks on its console whether the key was meant, it
    /// keeps the interrupt out, but not all others.
    public var hearsPowerKey: Bool? {
        let mask = bus.board.irqMask
        return mask & BoardRegisters.powerIRQ != 0 ? true : mask == 0 ? false : nil
    }

    public func mouseMove(dx: Int, dy: Int) {
        desk.driftX += dx
        desk.driftY += dy
    }

    /// Moves the pointer by `dx`, `dy` in full, apart from any motion before or after it:
    /// a move far past the screen's edge stops there, so this puts the pointer into a corner
    /// (motion merely added up would let a later move back cancel part of it).
    public func mouseMoveAlone(dx: Int, dy: Int) {
        queuePendingMotion()
        desk.append(.motion(dx: dx, dy: dy))
    }
    /// Queues the motion added up so far, so that it lands before what is queued next.
    private func queuePendingMotion() {
        guard desk.driftX != 0 || desk.driftY != 0 else { return }
        desk.append(.motion(dx: desk.driftX, dy: desk.driftY))
        (desk.driftX, desk.driftY) = (0, 0)
    }
    public func mouseButton(left: Bool, down: Bool) {
        // The click lands where the pointer was moved to before it, not where it still is.
        queuePendingMotion()
        if left { desk.heldLeft = down } else { desk.heldRight = down }
        desk.append(.buttons(left: desk.heldLeft, right: desk.heldRight))
    }

    /// Gives the guest the next thing that waits, if it has read the last.
    func handOverInput() throws {
        // Movement that is not due yet is the usual case while the pointer moves, and it
        // is settled without asking the bus (which costs a copy of the bus).
        if !desk.hasEvents, instructions < desk.nextMotionAt { return }
        if bus.kmsRecordPending { return }
        if desk.hasOwed {
            if instructions < desk.nextMotionAt { return }
            desk.nextMotionAt = instructions + bus.instructions(forMicroseconds: 16_000)
            let record = MouseRecord.toward(desk.owedX, desk.owedY, at: mouseScaling())
            desk.owedX -= record.dx * record.factor
            desk.owedY -= record.dy * record.factor
            bus.mouse(dx: record.dx, dy: record.dy, left: desk.sentLeft, right: desk.sentRight)
            return
        }
        if desk.hasEvents {
            switch desk.takeEvent() {
            case let .press(code, modifiers, down):
                try bus.key(code, modifiers: modifiers, down: down)
            case let .buttons(left, right):
                (desk.sentLeft, desk.sentRight) = (left, right)
                bus.mouse(dx: 0, dy: 0, left: left, right: right)
            case let .motion(dx, dy):
                (desk.owedX, desk.owedY) = (dx, dy)
                return try handOverInput()
            }
            return
        }
        if instructions < desk.nextMotionAt || (desk.driftX == 0 && desk.driftY == 0) { return }
        desk.nextMotionAt = instructions + bus.instructions(forMicroseconds: 16_000)
        let record = MouseRecord.toward(desk.driftX, desk.driftY, at: mouseScaling())
        desk.driftX -= record.dx * record.factor
        desk.driftY -= record.dy * record.factor
        bus.mouse(dx: record.dx, dy: record.dy, left: desk.sentLeft, right: desk.sentRight)
    }
}
