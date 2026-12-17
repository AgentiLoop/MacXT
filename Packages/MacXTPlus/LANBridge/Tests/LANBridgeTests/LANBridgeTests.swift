import Darwin
import Foundation
import Testing
@testable import LANBridge

@Test func filterAcceptsTheGuestAndGroupsOnly() {
    let filter = BPFLink.filterProgram(for: [0x00, 0x00, 0x0F, 0x00, 0xF3, 0x02])
    #expect(filter.instructions.count == 8)
    #expect(filter.instructions[3].k == 0x0000)
    #expect(filter.instructions[5].k == 0x0F00_F302)
}

@Test func refusesABadAddressOrInterface() {
    #expect(throws: BPFLink.Failure.self) { try BPFLink(interface: "en0", address: [1, 2, 3]) }
    #expect(throws: BPFLink.Failure.self) { try BPFLink(interface: "", address: [0, 0, 0x0F, 0, 0, 1]) }
}

@Test func listsEthernetInterfaces() {
    #expect(!BPFLink.interfaces().contains("lo0"))
}

/// Opt-in, needs read/write access to /dev/bpf* (or root): MACXT_BRIDGE_IF=en0 names a wired
/// interface on a LAN with a router. An ARP request for the router from a made-up NeXT
/// address must bring back the router's ARP reply through the filter.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BRIDGE_IF"] != nil))
func bridgedARPGetsTheRoutersReply() throws {
    let env = ProcessInfo.processInfo.environment
    let interface = env["MACXT_BRIDGE_IF"]!
    let router = try #require(env["MACXT_BRIDGE_ROUTER"]).split(separator: ".").compactMap { UInt8($0) }
    let me = try #require(env["MACXT_BRIDGE_ADDRESS"]).split(separator: ".").compactMap { UInt8($0) }
    let mac: [UInt8] = [0x00, 0x00, 0x0F, 0x4D, 0x58, 0x54]
    let link = try BPFLink(interface: interface, address: mac)
    defer { link.stop() }
    let arp: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + mac + [0x08, 0x06,
        0, 1, 0x08, 0, 6, 4, 0, 1] + mac + me + [0, 0, 0, 0, 0, 0] + router
    var reply: [UInt8]?
    for _ in 0..<30 where reply == nil {
        link.transmit(arp + [UInt8](repeating: 0, count: 60 - arp.count))
        for _ in 0..<20 where reply == nil {
            Thread.sleep(forTimeInterval: 0.01)
            while let frame = link.receive() {
                if frame.count >= 42, frame[12] == 0x08, frame[13] == 0x06, frame[21] == 2,
                   Array(frame[28..<32]) == router, Array(frame[0..<6]) == mac { reply = frame }
            }
        }
    }
    print("BRIDGE sent \(link.counts.sent), received \(link.counts.received) frames")
    let answer = try #require(reply)
    print("BRIDGE ARP reply from \(answer[22..<28].map { String(format: "%02x", $0) }.joined(separator: ":")), sent \(link.counts.sent), received \(link.counts.received)")
}
