import Foundation
import Testing
@testable import UserModeNetwork

private let printer = NetworkPrinter(name: "Mac", note: "A note", type: "NeXT Generic Color", queue: "lp")

/// NeXTSTEP looks for /printers and reads the entry's properties, by the names of printcap(5).
@Test func aPrinterIsInTheDirectory() throws {
    let plain = Gateway(queue: DispatchQueue(label: "test"), line: .init(), gatewayHost: "127.0.0.1", hostNameServer: "127.0.0.1")
    #expect(plain.netInfo.directories.count == 8 && !plain.netInfo.directories.contains { $0.values("name") == ["printers"] })
    let before = plain.netInfo.directories.map { $0.properties.map(\.key) }
    plain.announce(printer)
    let directories = plain.netInfo.directories
    #expect(directories.count == 10 && Array(directories.map { $0.properties.map(\.key) }.prefix(8)) == before)
    #expect(directories[0].children == [1, 4, 7, 8] && directories[8].parent == 0 && directories[8].children == [9] && directories[9].parent == 8)
    let entry = directories[9]
    #expect(entry.values("name") == ["Mac"] && entry.values("rm") == ["mac"] && entry.values("rp") == ["lp"] && entry.values("lp") == [""])
    #expect(entry.values("sd") == ["/usr/spool/NeXT/Mac"] && entry.values("ty") == ["NeXT Generic Color"] && entry.values("mx") == ["0"])
    // Over the network it is the same directory: LOOKUP of name=printers in the root answers 8.
    var pending: [UInt8] = []
    let call = rpcCall(program: 200_100_000, procedure: 10, [0, 0, 0, 0, 0, 0, 0, 1] + [0, 0, 0, 4] + Array("name".utf8) + [0, 0, 0, 8] + Array("printers".utf8))
    pending = [0x80, 0, UInt8(call.count >> 8), UInt8(call.count & 255)] + call
    let answer = plain.netInfo.replies(in: &pending)
    #expect(Array(answer.suffix(16)) == [0, 0, 0, 1, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 1])
    plain.stop()
}
