// One guest TCP connection, ended at the gateway: opening, segments from the guest, sending to it, time and ending.
// From CLEANROOM_II.md, section 4.13.
// Manual: none named; the TCP the gateway speaks to the guest is specified in 4.13.
import Foundation

// MARK: - One connection

/// The guest-facing TCP state of one connection. Sequence arithmetic is modulo 2^32.
final class Flow: @unchecked Sendable {
    enum State { case connecting, opening, established, closed }
    typealias Flags = UserTCP.Flags

    private unowned let owner: UserTCP
    let key: UserTCP.Key
    private let peer: any StreamPeer
    private let initialSequence = UInt32.random(in: 0...UInt32.max)
    private let segmentSize: Int
    private(set) var state = State.connecting
    private(set) var deadline: DispatchTime?

    // Guest → host
    private var receiveNext: UInt32
    private var guestFinished = false
    private var writesInFlight = 0
    private var windowAdvertised = 65_535
    // Host → guest
    private var outgoing: ArraySlice<UInt8> = []
    private var sendUnacknowledged: UInt32
    private var sendNext: UInt32
    private var sendHighest: UInt32
    private var guestWindow: Int
    private var hostFinished = false
    private var finSent = false
    private var finAcknowledged = false
    private var reading = false
    // Recovery
    private var interval = Flow.firstInterval
    private var retransmissions = 0
    private var duplicates = 0

    private static let firstInterval = 0.5, longestInterval = 8.0, mostRetransmissions = 40
    private static let readLimit = 128 << 10

    init(owner: UserTCP, key: UserTCP.Key, peer: any StreamPeer, guestSequence: UInt32, segmentSize: Int, window: Int) {
        self.owner = owner
        self.key = key
        self.peer = peer
        self.segmentSize = segmentSize
        guestWindow = window
        receiveNext = guestSequence &+ 1
        sendUnacknowledged = initialSequence &+ 1
        sendNext = sendUnacknowledged
        sendHighest = sendUnacknowledged
    }

    private var offeredWindow: Int { max(0, 65_535 - writesInFlight) }
    private var network: UserNetwork { owner.network }

    private func emit(_ sequence: UInt32, _ flags: Flags, options: [UInt8] = [], _ payload: ArraySlice<UInt8> = []) {
        windowAdvertised = offeredWindow
        owner.send(key, sequence: sequence, acknowledgement: receiveNext, flags: flags, window: windowAdvertised,
                   options: options, payload)
    }

    private func acknowledgeGuest() { emit(sendNext, .ack) }

    private func offerConnection() {
        emit(initialSequence, [.syn, .ack], options: [2, 4] + UserNetwork.bytes(UInt16(1460)))
    }

    private func armTimer() { deadline = .now() + interval }

    // MARK: Opening

    func connect() {
        state = .connecting
        peer.open(on: network.queue) { [weak self] ready in self?.peerReady(ready) }
    }

    private func peerReady(_ ready: Bool) {
        guard state != .closed else { return }
        if ready {
            guard state == .connecting else { return }
            state = .opening
            offerConnection()
            armTimer()
        } else if !hostFinished {
            if guestFinished && state == .established {
                hostFinished = true
                pump()
            } else {
                close(reset: true)
            }
        }
    }

    // MARK: Segments from the guest

    func input(sequence: UInt32, acknowledgement: UInt32, flags: Flags, window: UInt16, _ payload: ArraySlice<UInt8>) {
        if flags.contains(.rst) { return close(reset: false) }
        switch state {
        case .connecting, .closed:
            return
        case .opening:
            if flags.contains(.syn) { return offerConnection() }
            guard flags.contains(.ack), acknowledgement == initialSequence &+ 1 else { return }
            state = .established
            (sendUnacknowledged, sendNext, sendHighest) = (acknowledgement, acknowledgement, acknowledgement)
            deadline = nil
            retransmissions = 0
        case .established:
            break
        }

        let fin = flags.contains(.fin)
        if flags.contains(.ack) {
            acknowledged(acknowledgement, window: Int(window), plain: payload.isEmpty && !fin)
        }
        if state == .established {
            if sequence == receiveNext {
                if !payload.isEmpty && !guestFinished {
                    receiveNext &+= UInt32(payload.count)
                    forward(Data(payload), final: false)
                }
                if fin && !guestFinished {
                    guestFinished = true
                    receiveNext &+= 1
                    forward(nil, final: true)
                }
                if !payload.isEmpty || fin { acknowledgeGuest() }
            } else if !payload.isEmpty || fin {
                acknowledgeGuest()          // out of order: say where we are
            }
        }
        finishIfDone()
    }

    private func forward(_ data: Data?, final: Bool) {
        let weight = max(data?.count ?? 0, 1)
        writesInFlight += weight
        peer.write(data, final: final) { [weak self] ok in self?.forwarded(weight, ok) }
    }

    private func forwarded(_ weight: Int, _ ok: Bool) {
        guard state != .closed else { return }
        writesInFlight -= weight
        if !ok && !hostFinished { return close(reset: true) }
        if windowAdvertised < segmentSize && offeredWindow >= segmentSize { acknowledgeGuest() }
        finishIfDone()
    }

    // MARK: Sending to the guest

    private static func ahead(_ a: UInt32, of b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

    private func acknowledged(_ acknowledgement: UInt32, window: Int, plain: Bool) {
        var newly = Self.ahead(acknowledgement, of: sendUnacknowledged)
        if newly > 0 && Self.ahead(acknowledgement, of: sendHighest) <= 0 {
            if hostFinished && newly == outgoing.count + 1 {
                finSent = true
                finAcknowledged = true
                newly -= 1
            }
            // Advancing the slice avoids shifting every outstanding byte on each ACK.
            outgoing.removeFirst(min(newly, outgoing.count))
            if outgoing.isEmpty {
                outgoing = []
            } else if outgoing.startIndex >= Self.readLimit / 2 && outgoing.startIndex >= outgoing.count {
                outgoing = Array(outgoing)[...]
            }
            sendUnacknowledged = acknowledgement
            if Self.ahead(acknowledgement, of: sendNext) > 0 { sendNext = acknowledgement }
            duplicates = 0
            retransmissions = 0
            interval = Self.firstInterval
            deadline = nil
            if outgoing.isEmpty && !hostFinished { peer.drained() }
        } else if newly == 0 && plain && sendNext != sendUnacknowledged && window == guestWindow {
            duplicates += 1
            if duplicates == 3 { resend() }      // fast retransmit
        }
        guestWindow = window
        pump()
    }

    private func pump(probing: Bool = false) {
        guard state == .established else { return }
        var offset = Self.ahead(sendNext, of: sendUnacknowledged)
        while offset < outgoing.count {
            let room = max(guestWindow, probing ? 1 : 0) - offset
            guard room > 0 else { break }
            let count = min(segmentSize, outgoing.count - offset, room)
            let end = offset + count == outgoing.count
            let start = outgoing.startIndex + offset
            emit(sendNext, end ? [.ack, .psh] : .ack, outgoing[start..<start + count])
            sendNext &+= UInt32(count)
            offset += count
        }
        if offset == outgoing.count && hostFinished && !finSent {
            emit(sendNext, [.fin, .ack])
            finSent = true
            sendNext &+= 1
        }
        if Self.ahead(sendNext, of: sendHighest) > 0 { sendHighest = sendNext }
        if sendNext == sendUnacknowledged && !(guestWindow == 0 && !outgoing.isEmpty) {
            deadline = nil
        } else if deadline == nil {
            armTimer()
        }
        fill()
    }

    private func fill() {
        guard !reading, !hostFinished, state == .established, outgoing.count < Self.readLimit else { return }
        reading = true
        peer.read { [weak self] data, complete, failed in self?.filled(data, complete, failed) }
    }

    private func filled(_ data: Data?, _ complete: Bool, _ failed: Bool) {
        guard state != .closed else { return }
        reading = false
        if let data { outgoing += data }
        if failed && !guestFinished { return close(reset: true) }
        if complete || failed { hostFinished = true }
        pump()
    }

    /// Go back to the oldest unacknowledged byte and send again, a byte into a closed window.
    private func resend() {
        sendNext = sendUnacknowledged
        if finSent && !finAcknowledged { finSent = false }
        deadline = nil
        pump(probing: true)
    }

    // MARK: Time and ending

    func timedOut() {
        retransmissions += 1
        guard retransmissions <= Self.mostRetransmissions else { return close(reset: true) }
        interval = min(2 * interval, Self.longestInterval)
        if state == .opening {
            offerConnection()
            armTimer()
            return
        }
        resend()
        let waiting = sendNext != sendUnacknowledged || (guestWindow == 0 && !outgoing.isEmpty)
        if deadline == nil && state == .established && waiting { armTimer() }
    }

    private func finishIfDone() {
        if guestFinished && finAcknowledged && writesInFlight == 0 { close(reset: false) }
    }

    func close(reset: Bool) {
        guard state != .closed else { return }
        if reset {
            owner.send(key, sequence: state == .connecting ? 0 : sendNext, acknowledgement: receiveNext,
                       flags: [.rst, .ack], window: 0)
        }
        state = .closed
        deadline = nil
        peer.close()
        if owner.flows[key] === self { owner.flows[key] = nil }
    }

    /// The network is stopping: let the peer go without a word to the guest.
    func abandon() {
        state = .closed
        deadline = nil
        peer.close()
    }
}
