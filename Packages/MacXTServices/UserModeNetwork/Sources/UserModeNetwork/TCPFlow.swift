// One guest TCP connection, ended at the gateway: opening, segments from the guest, sending to
// it, time and ending. From CLEANROOM_II.md, section 4.13.
// Manual: RFC 793 (TCP), RFC 1122 4.2.2.17 (probing a closed window), RFC 2001 (fast retransmit).
//   How far the gateway goes in each is specified in 4.13.
import Foundation

/// The guest-facing state of one connection, joined to a peer.
final class Flow: @unchecked Sendable {
    enum State { case connecting, opening, established, closed }
    typealias Flags = SegmentHeader.Flags

    private unowned let owner: UserTCP
    let key: UserTCP.Key
    private let peer: any StreamPeer
    private let segmentSize: Int
    private(set) var state = State.connecting

    // From the guest
    private var receiveNext: UInt32
    private var guestFinished = false
    /// Bytes handed to the peer that it has not taken yet: the offered window is less by them.
    private var writesInFlight = 0
    private var windowAdvertised = 65_535

    // To the guest. The number before the outbox's first is the opening's own.
    private let initialSequence: UInt32
    private var outbox: Outbox
    private var guestWindow: Int
    private var reading = false

    // Recovery
    private(set) var deadline: DispatchTime? { didSet { deadline.map(owner.wake(at:)) } }
    private var interval = Flow.firstInterval
    private var retransmissions = 0
    private var duplicates = 0

    private static let firstInterval = 0.5, longestInterval = 8.0, mostRetransmissions = 40
    /// No more is read from the peer while so much waits for the guest.
    private static let readLimit = 128 << 10
    /// The largest segment the guest is told to send.
    private static let offeredSegmentSize: UInt16 = 1460

    init(owner: UserTCP, key: UserTCP.Key, peer: any StreamPeer, opening: SegmentHeader, segmentSize: Int,
         initialSequence: UInt32 = .random(in: 0...UInt32.max)) {
        (self.owner, self.key, self.peer, self.segmentSize) = (owner, key, peer, segmentSize)
        self.initialSequence = initialSequence
        outbox = Outbox(first: initialSequence &+ 1)
        guestWindow = opening.window
        receiveNext = opening.sequence &+ 1
    }

    // MARK: Segments to the guest

    private var offeredWindow: Int { max(0, 65_535 - writesInFlight) }

    private func emit(_ sequence: UInt32, _ flags: Flags, segmentSize: UInt16? = nil, _ payload: ArraySlice<UInt8> = []) {
        windowAdvertised = offeredWindow
        owner.send(key, SegmentHeader(sequence: sequence, acknowledgement: receiveNext, flags: flags, window: windowAdvertised),
                   segmentSize: segmentSize, payload)
    }

    private func acknowledgeGuest() { emit(outbox.next, .ack) }
    private func offerConnection() { emit(initialSequence, [.syn, .ack], segmentSize: Self.offeredSegmentSize) }
    private func armTimer() { deadline = .now() + interval }

    // MARK: Opening

    func connect() {
        peer.open(on: owner.queue) { [weak self] ready in self?.peerReady(ready) }
    }

    private func peerReady(_ ready: Bool) {
        switch (state, ready) {
        case (.connecting, true):
            state = .opening
            offerConnection()
            armTimer()
        case (.closed, _), (_, true):
            break
        case (_, false) where outbox.ended:
            break
        case (.established, false) where guestFinished:
            outbox.end()
            pump()
        case (_, false):
            close(reset: true)
        }
    }

    // MARK: Segments from the guest

    func input(_ header: SegmentHeader, _ payload: ArraySlice<UInt8>) {
        if header.flags.contains(.rst) { return close(reset: false) }
        switch state {
        case .connecting, .closed:
            return
        case .opening:
            if header.flags.contains(.syn) { return offerConnection() }
            guard header.flags.contains(.ack), header.acknowledgement == outbox.acknowledged else { return }
            state = .established
            deadline = nil
            retransmissions = 0
        case .established:
            break
        }

        let finishes = header.flags.contains(.fin), carries = !payload.isEmpty || finishes
        if header.flags.contains(.ack) { acknowledged(header, alone: !carries) }
        if state == .established, carries {
            // Out of order it is not taken; the acknowledgement says where we are.
            if header.sequence == receiveNext, !guestFinished {
                if !payload.isEmpty { hand(Data(payload)) }
                if finishes { hand(nil) }
            }
            acknowledgeGuest()
        }
        finishIfDone()
    }

    /// Gives the peer the guest's next bytes, or (nil) the end of them, which counts as one.
    private func hand(_ data: Data?) {
        let weight = data?.count ?? 1
        receiveNext &+= UInt32(weight)
        guestFinished = data == nil
        writesInFlight += weight
        peer.write(data, final: data == nil) { [weak self] ok in self?.handed(weight, ok) }
    }

    private func handed(_ weight: Int, _ ok: Bool) {
        guard state != .closed else { return }
        writesInFlight -= weight
        if !ok && !outbox.ended { return close(reset: true) }
        if windowAdvertised < segmentSize && offeredWindow >= segmentSize { acknowledgeGuest() }
        finishIfDone()
    }

    // MARK: Sending

    private func acknowledged(_ header: SegmentHeader, alone: Bool) {
        switch outbox.acknowledge(header.acknowledgement) {
        case .new:
            duplicates = 0
            retransmissions = 0
            interval = Self.firstInterval
            deadline = nil
            if outbox.isEmpty && !outbox.ended { peer.drained() }
        case .repeated where alone && outbox.hasUnacknowledged && header.window == guestWindow:
            duplicates += 1
            if duplicates == 3 { resend() }
        case .repeated, .meaningless:
            break
        }
        guestWindow = header.window
        pump()
    }

    /// Data waits and the guest takes none.
    private var windowClosed: Bool { guestWindow == 0 && !outbox.isEmpty }

    /// Sends what the window lets, then asks the peer for more.
    private func pump(probing: Bool = false) {
        guard state == .established else { return }
        while case let sequence = outbox.next,
              let (bytes, last) = outbox.take(atMost: segmentSize, window: max(guestWindow, probing ? 1 : 0)) {
            emit(sequence, last ? [.ack, .psh] : .ack, bytes)
        }
        let sequence = outbox.next
        if outbox.takeEnd() { emit(sequence, [.fin, .ack]) }
        if !outbox.hasUnacknowledged && !windowClosed {
            deadline = nil
        } else if deadline == nil {
            armTimer()
        }
        guard !reading, !outbox.ended, outbox.count < Self.readLimit else { return }
        reading = true
        peer.read { [weak self] data, complete, failed in self?.filled(data, complete, failed) }
    }

    private func filled(_ data: Data?, _ complete: Bool, _ failed: Bool) {
        guard state != .closed else { return }
        reading = false
        if let data { outbox.append(data) }
        if failed && !guestFinished { return close(reset: true) }
        if complete || failed { outbox.end() }
        pump()
    }

    /// Go back to the oldest unacknowledged byte and send again, a byte into a closed window.
    private func resend() {
        outbox.goBack()
        deadline = nil
        pump(probing: true)
    }

    // MARK: Time and ending

    func timedOut() {
        retransmissions += 1
        guard retransmissions <= Self.mostRetransmissions else { return close(reset: true) }
        interval = min(2 * interval, Self.longestInterval)
        guard state == .opening else { return resend() }
        offerConnection()
        armTimer()
    }

    private func finishIfDone() {
        if guestFinished && outbox.endAcknowledged && writesInFlight == 0 { close(reset: false) }
    }

    func close(reset: Bool) {
        guard state != .closed else { return }
        if reset {
            owner.send(key, SegmentHeader(sequence: state == .connecting ? 0 : outbox.next, acknowledgement: receiveNext,
                                          flags: [.rst, .ack], window: 0))
        }
        abandon()
        owner.forget(self)
    }

    /// The network is stopping: let the peer go without a word to the guest.
    func abandon() {
        state = .closed
        deadline = nil
        peer.close()
    }
}
