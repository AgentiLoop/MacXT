import Foundation
import Testing
@testable import UserModeNetwork

private func long(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: $0 >= 0 ? value >> UInt32($0) : 0) } }
private func string(_ text: String) -> [UInt8] {
    long(UInt32(text.utf8.count)) + text.utf8 + [UInt8](repeating: 0, count: (4 - text.utf8.count % 4) % 4)
}

/// A Sun RPC call with no credentials.
func rpcCall(_ transaction: UInt32 = 0x1234_5678, program: UInt32, version: UInt32 = 1, procedure: UInt32, _ arguments: [UInt8] = []) -> [UInt8] {
    long(transaction) + long(0) + long(2) + long(program) + long(version) + long(procedure) + long(0) + long(0) + long(0) + long(0) + arguments
}

private let server = NetInfoServer(machine: "next", address: 0x0A07_0414, gatewayName: "mac", gateway: 0x0A07_0401, nameServer: 0x0A07_0435)
// What every accepted reply to transaction $12345678 starts with, and "success" after it.
private let accepted = long(0x1234_5678) + long(1) + long(0) + long(0) + long(0)
private let success = accepted + long(0)

private func netInfo(_ procedure: UInt32, _ arguments: [UInt8] = []) -> [UInt8]? {
    server.reply(to: rpcCall(program: 200_100_000, version: 2, procedure: procedure, arguments)).map { Array($0.dropFirst(success.count)) }
}
/// A directory by its number; the instance is 0 for all of them.
private func id(_ index: UInt32) -> [UInt8] { long(index) + long(0) }

@Test func netInfoIsFoundTheWayNeXTSTEPLooksForIt() {
    // "Who am I?", by broadcast through the port mapper's indirect call.
    let whoAmI = rpcCall(program: 100_000, version: 2, procedure: 5,
                         long(100_026) + long(1) + long(1) + long(20) + long(1) + long(10) + long(0) + long(2) + long(15))
    #expect(server.reply(to: whoAmI) == success + long(111) + long(32) + string("next") + string("") + long(1) + long(10) + long(7) + long(4) + long(1))
    // "Is my parent domain here?", the same way: yes for "network", silence for another.
    func bind(_ tag: String) -> [UInt8] {
        rpcCall(program: 100_000, version: 2, procedure: 5,
                long(200_100_001) + long(1) + long(8) + long(UInt32(4 + 12 + 4 + (tag.utf8.count + 3) / 4 * 4)) + long(0x0A07_0414) + string("local") + string(tag))
    }
    #expect(server.reply(to: bind("network")) == success + long(986) + long(0))
    #expect(server.reply(to: bind("elsewhere")) == nil)
    // An indirect call to a program that is not here goes unanswered, as a broadcast must.
    #expect(server.reply(to: rpcCall(program: 100_000, version: 2, procedure: 5, long(100_005) + long(1) + long(1) + long(0))) == nil)
    // Where the binding program is, and where it says the domain is.
    #expect(server.reply(to: rpcCall(program: 100_000, version: 2, procedure: 3, long(200_100_001) + long(1) + long(17) + long(0))) == success + long(986))
    #expect(server.reply(to: rpcCall(program: 100_000, version: 2, procedure: 3, long(100_003) + long(2) + long(17) + long(0))) == success + long(0))
    #expect(server.reply(to: rpcCall(program: 200_100_001, procedure: 3, string("network"))) == success + long(0) + long(987) + long(987))
    #expect(server.reply(to: rpcCall(program: 200_100_001, procedure: 3, string("local"))) == success + long(19))
    // What is not a call, not this program, or not a procedure it has.
    #expect(server.reply(to: [1, 2, 3]) == nil)
    #expect(server.reply(to: long(1) + long(1) + long(0)) == nil)
    #expect(server.reply(to: rpcCall(program: 100_003, procedure: 1)) == accepted + long(1))
    #expect(server.reply(to: rpcCall(program: 200_100_001, procedure: 9)) == accepted + long(3))
    // The binder's list of domains, and its answer to making or unmaking one: nothing is written here.
    #expect(server.reply(to: rpcCall(program: 200_100_001, procedure: 4)) == success + long(0) + long(1) + string("network") + long(987) + long(987))
    for procedure: UInt32 in [1, 2, 5, 6, 7] { #expect(server.reply(to: rpcCall(program: 200_100_001, procedure: procedure, string("x"))) == success + long(13)) }
    #expect(server.reply(to: rpcCall(program: 200_100_000, version: 2, procedure: 7, [0, 0])) == accepted + long(4))
}

@Test func netInfoDomainCanBeRead() throws {
    #expect(netInfo(0) == [])
    #expect(netInfo(2) == long(0) + id(0)) // the root
    #expect(netInfo(22) == long(11))        // which has no parent domain
    #expect(netInfo(4, id(0)) == long(0) + long(0) + id(0)) // and is its own parent
    // The root's properties and children.
    #expect(netInfo(7, id(0)) == long(0) + id(0) + long(1) + string("master") + long(1) + string("mac/network"))
    #expect(netInfo(9, id(0)) == long(0) + long(2) + long(1) + long(4) + id(0))
    #expect(netInfo(17, id(0)) == long(0) + long(1) + string("master") + id(0))
    // /machines, by name; the machine in it, by name and by address.
    #expect(netInfo(10, id(0) + string("name") + string("machines")) == long(0) + long(1) + long(1) + id(0))
    #expect(netInfo(10, id(1) + string("ip_address") + string("10.7.4.20")) == long(0) + long(1) + long(3) + id(1))
    #expect(netInfo(4, id(3)) == long(0) + long(1) + id(3))
    let machine = long(3) + string("name") + long(1) + string("next") + string("ip_address") + long(1) + string("10.7.4.20")
        + string("serves") + long(1) + string("next/local")
    let gateway = long(3) + string("name") + long(1) + string("mac") + string("ip_address") + long(1) + string("10.7.4.1")
        + string("serves") + long(1) + string("./network")
    #expect(netInfo(28, id(1) + string("name") + string("next")) == long(0) + id(3) + machine)
    #expect(netInfo(14, id(3) + long(2)) == long(0) + long(1) + string("next/local") + id(3))
    #expect(netInfo(14, id(3) + long(3)) == long(6))
    // One value of a property, by its place.
    #expect(netInfo(20, id(3) + long(1) + long(0)) == long(0) + id(3) + string("10.7.4.20"))
    #expect(netInfo(20, id(3) + long(1) + long(1)) == long(7) && netInfo(20, id(3) + long(9) + long(0)) == long(6))
    // Every machine with what it serves, and with all it has.
    #expect(netInfo(11, id(1) + string("serves")) == long(0) + long(2) + long(2) + long(1) + long(1) + string("./network")
            + long(3) + long(1) + long(1) + string("next/local") + id(1))
    #expect(netInfo(23, id(1)) == long(0) + id(1) + long(2) + gateway + machine)
    // The name server NeXTSTEP is to ask, and the two properties its ntp and ntpd read.
    #expect(netInfo(28, id(4) + string("name") + string("resolver")) == long(0) + id(5) + long(2) + string("name") + long(1) + string("resolver")
            + string("nameserver") + long(1) + string("10.7.4.53"))
    #expect(netInfo(28, id(4) + string("name") + string("ntp")) == long(0) + id(6) + long(3) + string("name") + long(1) + string("ntp")
            + string("server") + long(1) + string("mac") + string("host") + long(1) + string("mac"))
    // What is not there: no such directory, no such ID.
    #expect(netInfo(10, id(0) + string("name") + string("users")) == long(5))
    #expect(netInfo(7, id(99)) == long(1))
    // Nothing can be written: every procedure that would change the domain says so.
    for procedure: UInt32 in [5, 6, 8, 12, 13, 15, 16, 18, 19, 21, 27] { #expect(netInfo(procedure, id(0)) == long(13)) }
    // "Answers only if the given binding is served": the domain by its tag, and silence for another.
    #expect(netInfo(24, string("network") + long(0x0A07_0401)) == [])
    #expect(server.reply(to: rpcCall(program: 200_100_000, version: 2, procedure: 24, string("local") + long(0x0A07_0401))) == nil)
    // A clone's news of its master is taken; the whole database is not handed out.
    #expect(netInfo(26, long(0)) == [])
    #expect(server.reply(to: rpcCall(program: 200_100_000, version: 2, procedure: 25, long(0))) == accepted + long(3))
    // The statistics: the domain's tag, and the checksum of a domain that never changes.
    let statistics = try #require(netInfo(1))
    #expect(statistics == long(2) + string("tag") + long(1) + string("network") + string("checksum") + long(1) + string("0"))
    let renamed = NetInfoServer(machine: "other", address: 0xC0A8_0709,
                                gatewayName: "router", gateway: 0xC0A8_0701, nameServer: 0xC0A8_0735)
    #expect(renamed.reply(to: rpcCall(program: 200_100_000, version: 2, procedure: 1)) == success + statistics)
}

@Test func netInfoDomainRelationshipsAndConfiguration() throws {
    let custom = NetInfoServer(machine: "workstation", address: 0xC0A8_0709,
                               gatewayName: "router", gateway: 0xC0A8_0701, nameServer: 0xC0A8_0735)
    #expect(custom.directories.count == 7)
    #expect(custom.directories[0].parent == 0)
    #expect(custom.directories.map(\.children) == [[1, 4], [2, 3], [], [], [5, 6], [], []])
    for (index, directory) in custom.directories.enumerated() {
        for child in directory.children { #expect(custom.directories[child].parent == index) }
        if index != 0 { #expect(custom.directories[directory.parent].children.contains(index)) }
    }
    func values(_ index: Int, _ key: String) -> [String]? {
        custom.directories[index].properties.first { $0.key == key }?.values
    }
    #expect(values(0, "master") == ["router/network"] && custom.directories[0].properties.count == 1)
    #expect(values(2, "name") == ["router"] && values(2, "ip_address") == ["192.168.7.1"] && values(2, "serves") == ["./network"])
    #expect(values(3, "name") == ["workstation"])
    #expect(values(3, "serves") == ["workstation/local"])
    #expect(values(5, "nameserver") == ["192.168.7.53"])
    #expect(values(6, "server") == ["router"] && values(6, "host") == ["router"])
    // A folder to mount comes last, in /mounts, as autonfsmount(8) looks for it.
    let sharing = NetInfoServer(machine: "next", address: 0x0A07_0414, gatewayName: "mac", gateway: 0x0A07_0401, nameServer: 0x0A07_0435, folder: "/Shared")
    #expect(sharing.directories.count == 9 && sharing.directories[0].children == [1, 4, 7] && sharing.directories[7].children == [8])
    #expect(sharing.directories[8].values("name") == ["mac:/Shared"] && sharing.directories[8].values("dir") == ["/Net"])
    #expect(sharing.directories[8].values("opts") == ["rw", "net", "intr"] && sharing.directories[8].values("type") == ["nfs"])
}

@Test func netInfoAnswersCallsOverAConnection() {
    let first = rpcCall(program: 200_100_000, version: 2, procedure: 2)
    let second = rpcCall(0xAABB_CCDD, program: 200_100_000, version: 2, procedure: 22)
    var buffer = long(0x8000_0000 | UInt32(first.count)) + first + long(0x8000_0000 | UInt32(second.count)) + second.dropLast(3)
    // The first call is whole, the second not yet.
    var replies = server.replies(in: &buffer)
    #expect(replies == long(0x8000_0000 | 36) + success + long(0) + id(0))
    #expect(buffer.count == 4 + second.count - 3)
    buffer += second.suffix(3)
    replies = server.replies(in: &buffer)
    #expect(replies == long(0x8000_0000 | 28) + long(0xAABB_CCDD) + long(1) + long(0) + long(0) + long(0) + long(0) + long(11))
    #expect(buffer.isEmpty)
    // A record that is not one whole call is dropped with the rest.
    buffer = long(100) + [1, 2, 3]
    #expect(server.replies(in: &buffer).isEmpty && buffer.isEmpty)
}

@Test func netInfoBatchedRecordsPreserveRepliesAndPartialInput() throws {
    var records: [UInt8] = []
    var expected: [UInt8] = []
    for transaction in 0..<256 {
        let call = rpcCall(UInt32(transaction), program: 200_100_000, version: 2, procedure: 2)
        records += long(0x8000_0000 | UInt32(call.count)) + call
        let reply = try #require(server.reply(to: call))
        expected += long(0x8000_0000 | UInt32(reply.count)) + reply
    }
    let call = rpcCall(program: 200_100_000, version: 2, procedure: 22)
    let final = long(0x8000_0000 | UInt32(call.count)) + call
    for split in 0..<final.count {
        var buffer = records + final.prefix(split)
        #expect(server.replies(in: &buffer) == expected)
        #expect(buffer == Array(final.prefix(split)))
        buffer += final.dropFirst(split)
        let reply = try #require(server.reply(to: call))
        #expect(server.replies(in: &buffer) == long(0x8000_0000 | UInt32(reply.count)) + reply)
        #expect(buffer.isEmpty)
    }
    for mark: UInt32 in [0, 100, 0x8001_0001] {
        var buffer = records + long(mark) + final
        #expect(server.replies(in: &buffer) == expected)
        #expect(buffer.isEmpty)
    }
    var buffer = long(0x8000_0000) + long(0x8000_0003) + [1, 2, 3] + records
    #expect(server.replies(in: &buffer) == expected)
    #expect(buffer.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NETINFO_BENCHMARK"] == "1"))
func netInfoBatchedRecordBenchmark() {
    let call = rpcCall(program: 200_100_000, version: 2, procedure: 0)
    let record = long(0x8000_0000 | UInt32(call.count)) + call
    let records = Array(repeating: record, count: 10_000).flatMap { $0 }
    let start = ProcessInfo.processInfo.systemUptime
    var bytes = 0
    for _ in 0..<10 {
        var buffer = records
        bytes += server.replies(in: &buffer).count
        #expect(buffer.isEmpty)
    }
    #expect(bytes == 2_800_000)
    print("NETINFO BENCH 100000 calls: \(ProcessInfo.processInfo.systemUptime - start) seconds")
}
