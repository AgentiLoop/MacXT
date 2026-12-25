import Darwin
import Foundation
import Testing
@testable import LANBridge

// The link on one end of a pair of datagram sockets, the test on the other in place of the
// packet filter device: a datagram is what one read of the device gives, or a frame sent.

private func pair() throws -> (link: Int32, far: Int32) {
    var ends: [Int32] = [0, 0]
    try #require(socketpair(AF_UNIX, SOCK_DGRAM, 0, &ends) == 0)
    for end in ends { _ = fcntl(end, F_SETFL, O_NONBLOCK) }
    var size: Int32 = 1 << 20
    for end in ends { setsockopt(end, SOL_SOCKET, SO_SNDBUF, &size, 4); setsockopt(end, SOL_SOCKET, SO_RCVBUF, &size, 4) }
    return (ends[0], ends[1])
}

/// A frame as the device gives it, padded for the next one.
private func record(_ frame: [UInt8], header: Int = 18) -> [UInt8] {
    var bytes = [UInt8](repeating: 0xEE, count: header)
    withUnsafeBytes(of: UInt32(frame.count)) { bytes.replaceSubrange(8..<12, with: $0) }
    withUnsafeBytes(of: UInt16(header)) { bytes.replaceSubrange(16..<18, with: $0) }
    bytes += frame
    return bytes + [UInt8](repeating: 0xDD, count: (4 - bytes.count % 4) % 4)
}

private func frames(in bytes: [UInt8]) -> [[UInt8]] {
    var all: [[UInt8]] = []
    bytes.withUnsafeBytes { PacketFilter.forEachFrame(in: $0) { all.append($0) } }
    return all
}

/// What `take` gives, waiting up to two seconds for it.
private func soon<T>(_ take: () -> T?) -> T? {
    for _ in 0..<2000 {
        if let value = take() { return value }
        usleep(1000)
    }
    return nil
}

@Test func framesAreFoundInWhatIsRead() {
    let three: [[UInt8]] = [[1, 2, 3], [], [UInt8](repeating: 7, count: 1514)]
    #expect(frames(in: three.flatMap { record($0) }) == three)
    #expect(frames(in: three.flatMap { record($0, header: 20) }) == three)
    // Cut short anywhere, the frames before the cut are all there is, and nothing is read past it.
    let whole = record([1, 2, 3, 4, 5]) + record([6, 7])
    for count in 0..<whole.count {
        #expect(frames(in: Array(whole[..<count])) == (count < 23 ? [] : count < 24 + 20 ? [[1, 2, 3, 4, 5]] : [[1, 2, 3, 4, 5], [6, 7]]))
    }
    // A header that cannot be, and a length past the end.
    var bad = record([1, 2, 3])
    bad[16] = 17
    #expect(frames(in: record([9]) + bad) == [[9]])
    bad = record([1, 2, 3])
    bad.replaceSubrange(8..<12, with: [255, 255, 255, 255])
    #expect(frames(in: record([9]) + bad) == [[9]])
}

/// The filter's program run by hand on frames: classic BPF as far as this one goes.
@Test func theFilterPassesTheGuestsFramesAndGroups() {
    let guest: [UInt8] = [0x00, 0x80, 0x0F, 0xFF, 0xF3, 0x02], program = Filter(for: guest).instructions
    func accepts(_ frame: [UInt8]) -> Bool {
        var a: UInt32 = 0, at = 0
        while true {
            let step = program[at], k = Int(step.k)
            at += 1
            switch step.code {
            case 0x30: a = UInt32(frame[k])
            case 0x28: a = UInt32(frame[k]) << 8 | UInt32(frame[k + 1])
            case 0x20: a = frame[k..<k + 4].reduce(0) { $0 << 8 | UInt32($1) }
            case 0x45: at += Int(a & step.k != 0 ? step.jt : step.jf)
            case 0x15: at += Int(a == step.k ? step.jt : step.jf)
            default: return step.k != 0
            }
        }
    }
    let rest = [UInt8](repeating: 0, count: 54)
    #expect(accepts(guest + rest) && accepts([255, 255, 255, 255, 255, 255] + rest) && accepts([1, 0, 0x5E, 0, 0, 1] + rest))
    for byte in 0..<6 {
        for bit in 0..<8 where !(byte == 0 && bit == 0) {
            var other = guest
            other[byte] ^= 1 << UInt8(bit)
            #expect(!accepts(other + rest))
        }
    }
}

@Test func framesGoBothWaysThroughALink() throws {
    let (end, far) = try pair()
    defer { close(far) }
    let link = BPFLink(interface: "test", descriptor: end, readSize: 1 << 16)
    link.transmit([1, 2, 3])
    var buffer = [UInt8](repeating: 0, count: 100)
    #expect(read(far, &buffer, 100) == 3 && buffer[..<3] == [1, 2, 3])
    let two = record([4, 5]) + record([6])
    #expect(write(far, two, two.count) == two.count)
    #expect(soon { link.receive() } == [4, 5] && soon { link.receive() } == [6] && link.receive() == nil)
    #expect(link.counts == (1, 2))
    // A guest that takes nothing: the first 512 frames wait, the others are lost.
    for number in 0..<600 {
        let one = record([UInt8(number >> 8), UInt8(number & 255)])
        #expect(soon { write(far, one, one.count) == one.count ? true : nil } == true)
    }
    usleep(200_000)
    for number in 0..<512 { #expect(link.receive() == [UInt8(number >> 8), UInt8(number & 255)]) }
    #expect(link.receive() == nil)
    link.stop()
    #expect(link.counts == (1, 514))
}

/// After `stop` the descriptor is closed and its number may be given to another file: a frame the
/// guest still sends must not land in it.
@Test func aFrameSentAfterStopGoesNowhere() throws {
    for _ in 0..<50 {
        let (end, far) = try pair()
        let link = BPFLink(interface: "test", descriptor: end, readSize: 4096)
        // The guest goes on sending from its own thread while the link is stopped.
        let sending = DispatchGroup()
        DispatchQueue.global().async(group: sending) { for _ in 0..<3000 { link.transmit([0xBA, 0xD0]) } }
        usleep(100)
        link.stop()
        let sent = link.counts.sent
        // Files opened now: soon one of them has the number.
        var files: [(number: Int32, path: String)] = []
        for _ in 0..<8 {
            var path = Array((NSTemporaryDirectory() + "macxt-bridge-XXXXXX").utf8CString)
            files.append((mkstemp(&path), String(decoding: path.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)))
            usleep(50)
        }
        sending.wait()
        #expect(link.counts.sent == sent)
        for file in files {
            #expect(lseek(file.number, 0, SEEK_END) == 0)
            close(file.number)
            unlink(file.path)
        }
        close(far)
    }
}

/// Let go of without `stop`, a link closes its device all the same.
@Test func aLinkLetGoOfClosesItsDevice() throws {
    let (end, far) = try pair()
    defer { close(far) }
    weak var gone: BPFLink?
    do {
        let link = BPFLink(interface: "test", descriptor: end, readSize: 4096)
        gone = link
        link.transmit([1])
    }
    #expect(gone == nil)
    // Nobody is at the other end any more.
    #expect(soon { write(far, [1], 1) < 0 && errno != ENOBUFS && errno != EAGAIN ? true : nil } == true)
}
