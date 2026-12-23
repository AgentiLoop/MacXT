// One guest TCP connection, ended at the gateway: opening from either side, segments from the
// guest, sending to it, time and ending. From CLEANROOM_II.md, sections 4.13 and 4.14.
// Manual: RFC 793 (TCP), RFC 1122 4.2.2.17 (probing a closed window), RFC 2001 (fast retransmit).
//   How far the gateway goes in each is specified in 4.13.
import Foundation

/// The guest-facing state of one connection, joined to a peer.
final class Flow: @unchecked Sendable {
    /// The peer is being connected; then the guest is, by answering its call or by calling it.
    enum State { case connecting, opening, calling, established, closed }
    typealias Flags = SegmentHeader.Flags

    private unowned let owner: UserTCP
    let key: UserTCP.Key
    private let peer: any StreamPeer
    private var segmentSize = 536
    /// The guest opened this connection, not the gateway.
    private let guestCalled: Bool
    private(set) var state = State.connecting

    // From the guest
    private var receiveNext: UInt32 = 0
    private var guestFinished = false
    /// Bytes handed to the peer that it has not taken yet: the offered window is less by them.
    private var writesInFlight = 0
    private var windowAdvertised = 65_535

    // To the guest. The number before the outbox's first is the opening's own.
    private let initialSequence: UInt32
    private var outbox: Outbox
    private var guestWindow = 0
    private var reading = false

    // Recovery
    private(set) var deadline: DispatchTime? { didSet { deadline.map(owner.wake(at:)) } }
    private var interval = Flow.firstInterval
    private var retransmissions = 0
    private var duplicates = 0

    private static let firstInterval = 0.5, longestInterval = 8.0, mostRetransmissions = 40
    /// A guest that does not answer a call within half a minute is not there.
    private static let mostCalls = 7
    /// No more is read from the peer while so much waits for the guest.
    private static let readLimit = 128 << 10
    /// The largest segment the guest is told to send.
    private static let offeredSegmentSize: UInt16 = 1460

    /// `opening` is the segment with which the guest called; without one, it is to be called.
    init(owner: UserTCP, key: UserTCP.Key, peer: any StreamPeer, opening: SegmentHeader? = nil, segmentSize: Int = 536,
         initialSequence: UInt32 = .random(in: 0...UInt32.max)) {
        (self.owner, self.key, self.peer, guestCalled) = (owner, key, peer, opening != nil)
        self.initialSequence = initialSequence
        outbox = Outbox(first: initialSequence &+ 1)
        if let opening { meet(opening, segmentSize) }
    }

    /// What the guest's SYN says.
    private func meet(_ opening: SegmentHeader, _ segmentSize: Int) {
        guestWindow = opening.window
        receiveNext = opening.sequence &+ 1
        self.segmentSize = segmentSize
    }

    // MARK: Segments to the guest

    private var offeredWindow: Int { max(0, 65_535 - writesInFlight) }

    private func emit(_ sequence: UInt32, _ flags: Flags, segmentSize: UInt16? = nil, _ payload: ArraySlice<UInt8> = []) {
        windowAdvertised = offeredWindow
        owner.send(key, SegmentHeader(sequence: sequence, acknowledgement: receiveNext, flags: flags, window: windowAdvertised),
                   segmentSize: segmentSize, payload)
    }

    private func acknowledgeGuest() { emit(outbox.next, .ack) }
    /// The gateway's SYN: an answer to the guest's, or a call.
    private func offerConnection() {
        emit(initialSequence, guestCalled ? [.syn, .ack] : .syn, segmentSize: Self.offeredSegmentSize)
    }
    private func armTimer() { deadline = .now() + interval }

    // MARK: Opening

    func connect() {
        peer.open(on: owner.queue) { [weak self] ready in self?.peerReady(ready) }
    }

    private func peerReady(_ ready: Bool) {
        switch (state, ready) {
        case (.connecting, true):
            state = guestCalled ? .opening : .calling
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

    func input(_ header: SegmentHeader, _ payload: ArraySlice<UInt8>, segmentSize: Int) {
        if header.flags.contains(.rst) { return close(reset: false) }
        switch state {
        case .connecting, .closed:
            return
        case .calling:
            guard header.flags.isSuperset(of: [.syn, .ack]), header.acknowledgement == outbox.acknowledged else { return }
            meet(header, segmentSize)
            opened()
            acknowledgeGuest()
            return pump()
        case .opening:
            if header.flags.contains(.syn) { return offerConnection() }
            guard header.flags.contains(.ack), header.acknowledgement == outbox.acknowledged else { return }
            opened()
        case .established:
            // The guest's answer to a call again: it has not heard that it arrived.
            if header.flags.contains(.syn) { return acknowledgeGuest() }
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

    private func opened() {
        state = .established
        deadline = nil
        interval = Self.firstInterval
        retransmissions = 0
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
        guard retransmissions <= (state == .calling ? Self.mostCalls : Self.mostRetransmissions) else { return close(reset: true) }
        interval = min(2 * interval, Self.longestInterval)
        guard state == .opening || state == .calling else { return resend() }
        offerConnection()
        armTimer()
    }

    private func finishIfDone() {
        if guestFinished && outbox.endAcknowledged && writesInFlight == 0 { close(reset: false) }
    }

    func close(reset: Bool) {
        guard state != .closed else { return }
        if reset {
            owner.send(key, SegmentHeader(sequence: state == .connecting && guestCalled ? 0 : outbox.next, acknowledgement: receiveNext,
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
