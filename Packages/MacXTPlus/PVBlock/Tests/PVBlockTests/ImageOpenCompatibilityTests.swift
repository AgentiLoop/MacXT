import Darwin
import Foundation
import Testing
@testable import PVBlock

@Test func aNamedPipeIsRejectedWithoutWaitingForAWriter() throws {
    let pipe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #expect(mkfifo(pipe.path, 0o600) == 0)
    defer { try? FileManager.default.removeItem(at: pipe) }
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        defer { finished.signal() }
        do {
            _ = try ImageFile(url: pipe, writable: false, locking: false)
            Issue.record("A named pipe was accepted as a disk image")
        } catch PVBlockDevice.Failure.invalidImage {
        } catch {
            Issue.record("Unexpected pipe rejection: \(error)")
        }
    }
    let immediate = finished.wait(timeout: .now() + 1) == .success
    if !immediate {
        // Release an old blocking implementation so the regression never strands a worker.
        let rescue = open(pipe.path, O_RDWR | O_NONBLOCK)
        defer { if rescue >= 0 { close(rescue) } }
        #expect(finished.wait(timeout: .now() + 2) == .success)
    }
    #expect(immediate)
}
