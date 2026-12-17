import EmulatorMedia
import Foundation
import SCSITargetKit
import Testing

private func modeReference(blocks: Int, size: Int, writable: Bool, descriptor: Bool, page: UInt8) -> Data {
    let pages: [UInt8: [UInt8]] = [
        0: [0, 2, 128, 0],
        1: [1, 2, 0, 27],
        3: [3, 22, 0, 0, 0, 0, 0, 0, 0, 0, 0, 32, UInt8(size >> 8), 0, 0, 1,
            0, 0, 0, 0, size == 512 ? 128 : 160, 0, 0, 0],
        4: [4, 18, 0, 0, UInt8((blocks + 127) / 128), 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    ]
    var bytes: [UInt8] = [0, 0, writable ? 0 : 128, descriptor ? 8 : 0]
    if descriptor { bytes += [0, 0, 0, UInt8(blocks), 0, 0, UInt8(size >> 8), 0] }
    for code in page == 63 ? [UInt8(1), 3, 4, 0] : [page] { bytes += pages[code]! }
    bytes[0] = UInt8(bytes.count - 1)
    return Data(bytes)
}

@Test func modeSenseResponseMatrix() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(repeating: 0xA5, count: 129 * 512).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let targets = [try SCSITarget(image: Data(count: 512), medium: .disk),
                   try SCSITarget(image: Data(count: 129 * 512), medium: .disk),
                   try SCSITarget(cdROMDrive: Media(data: Data(count: 129 * 2048))),
                   try SCSITarget(writableDisk: url)]
    for var target in targets {
        for descriptor in [false, true] {
            for page: UInt8 in [0, 1, 3, 4, 63] {
                let expected = modeReference(blocks: target.blockCount, size: target.blockSize,
                                             writable: target.writable, descriptor: descriptor, page: page)
                for control: UInt8 in [0, 128] {
                    for allocation in 0...255 {
                        let result = target.execute([26, descriptor ? 0 : 8, control | page, 0, UInt8(allocation), 0])
                        #expect(result.status == 0 && result.dataOut == 0 && result.message == 0)
                        #expect(result.data == expected.prefix(allocation))
                    }
                }
            }
        }
        for code: UInt8 in 0...63 where ![0, 1, 3, 4, 63].contains(code) {
            #expect(target.execute([26, 0, code, 0, 0, 0]).status == 2)
            #expect(target.execute([3, 0, 0, 0, 18, 0]).data[12] == 0x24)
        }
        for (control, asc): (UInt8, UInt8) in [(64, 0x24), (192, 0x39)] {
            #expect(target.execute([26, 0, control | 63, 0, 255, 0]).status == 2)
            #expect(target.execute([3, 0, 0, 0, 18, 0]).data[12] == asc)
        }
        let retained = target.execute([26, 0, 63, 0, 255, 0]).data
        var copy = target
        _ = copy.execute([26, 8, 3, 0, 2, 0])
        #expect(target.execute([26, 0, 63, 0, 255, 0]).data == retained)
    }
    var empty = try SCSITarget(cdROMDrive: nil)
    for (page, asc): (UInt8, UInt8) in [(63, 4), (2, 4), (127, 0x24), (255, 0x39)] {
        #expect(empty.execute([26, 0, page, 0, 255, 0]).status == 2)
        #expect(empty.execute([3, 0, 0, 0, 18, 0]).data[12] == asc)
    }
    for cdb: [UInt8] in [[26, 1, 63, 0, 255, 0], [26, 0, 63, 1, 255, 0]] {
        #expect(empty.execute(cdb).status == 2)
        #expect(empty.execute([3, 0, 0, 0, 18, 0]).data[12] == 0x24)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_MODE_SENSE_BENCHMARK"] == "1"))
func modeSenseAssemblyBenchmark() throws {
    let rounds = 32_768
    for page: UInt8 in [3, 4, 63] {
        for allocation: UInt8 in [4, 255] {
            let expected = modeReference(blocks: 129, size: 512, writable: false, descriptor: true, page: page).prefix(Int(allocation))
            var samples: [Double] = []
            for sample in 0..<8 {
                var target = try SCSITarget(image: Data(count: 129 * 512), medium: .disk)
                let command: [UInt8] = [26, 0, page, 0, allocation, 0]
                var replies: [Data] = []
                replies.reserveCapacity(rounds)
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<rounds { replies.append(target.execute(command).data) }
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
                #expect(replies.count == rounds)
                #expect(replies.allSatisfy { $0 == expected })
                if sample > 0 { samples.append(elapsed) }
            }
            print("MODE_SENSE page=\(page) allocation=\(allocation) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
        }
    }
}
