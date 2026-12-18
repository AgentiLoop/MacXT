import Foundation
import Testing
@testable import GuestPatches

// What PVKernel and SSDKernelPatch refuse (CLEANROOM_SPEC.md 7.4 step 1, 8.3 step 1). What
// they do to the two kernels they accept needs those files, which are NeXT's: the
// application's opt-in tests run that on a real system disk.

/// A Mach-O header for a 68k executable with no load commands: a kernel-like file whose
/// hash is not one of the two.
private func emptyMachO() -> Data {
    var file = Data()
    for word: UInt32 in [0xFEED_FACE, 6, 1, 2, 0, 0, 0] {
        file.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: word >> (24 - $0 * 8)) })
    }
    return file + Data(repeating: 0, count: 100)
}

@Test func pvKernelNamesWhatItRefuses() {
    for original in [Data(), Data(repeating: 0, count: 4096), emptyMachO()] {
        let copy = original
        do {
            _ = try PVKernel.patched(original)
            Issue.record("a file that is not one of the two kernels was accepted")
        } catch let failure as PVKernel.Failure {
            #expect(failure.message == "This kernel is not supported by the SSD converter. The original HD has not been changed.")
            #expect(failure.errorDescription == failure.message)
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(original == copy)
    }
}

@Test func ssdKernelPatchPassesOnTheKernelGate() {
    for base in [0, 0x0400_0000] {
        #expect(throws: PVKernel.Failure.self) { _ = try SSDKernelPatch(kernel: emptyMachO(), ramBase: base) }
    }
}

@Test func driverIsTheSizeTheSpecificationGives() {
    let code = PVKernel.strategy
    #expect(code.count == 302)
    // link a6 at its start, rts at its end.
    #expect(Array(code.prefix(2)) == [0x4E, 0x56] && Array(code.suffix(2)) == [0x4E, 0x75])
    // The places 7.4 step 5 fills in: six references to the state word (as the compiler left
    // them, the offset of the word after the code), the pmap, and three calls.
    func word(_ offset: Int) -> UInt32 { code[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    for offset in [40, 64, 76, 176, 210, 258] { #expect(word(offset) == 302) }
    #expect(word(132) == 0)
    for offset in [58, 138, 288] { #expect(code[offset - 2] == 0x61 && code[offset - 1] == 0xFF) }
}
