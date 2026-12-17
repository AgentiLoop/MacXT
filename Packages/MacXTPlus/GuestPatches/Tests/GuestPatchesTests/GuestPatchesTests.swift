import Foundation
import Testing
@testable import GuestPatches

@Test func hdScreenVideoMemoryIsAPowerOfTwoThatHoldsTheScreen() {
    for (color, turbo) in [(false, false), (false, true), (true, false), (true, true)] {
        let bytes = HDScreen.videoMemoryBytes(width: 1920, height: 1080, color: color, turbo: turbo)
        #expect(bytes & (bytes - 1) == 0)
        #expect(bytes >= (color ? 1920 * 2 : 1920 / 4) * 1080)
    }
}

@Test func hdScreenRefusesARomWithoutADisplayDescription() {
    #expect(throws: HDScreen.Unsupported.self) {
        try HDScreen.describing(width: 1920, height: 1080, rom: [UInt8](repeating: 0, count: 0x2_0000), turbo: true, color: true)
    }
}

@Test func pvKernelRefusesAnUnknownKernel() {
    #expect(throws: PVKernel.Failure.self) { try PVKernel.patched(Data(repeating: 0, count: 4096)) }
    #expect(throws: (any Error).self) { try SSDKernelPatch(kernel: Data(repeating: 0, count: 4096), ramBase: 0x0400_0000) }
}

@Test func stringTableFixLeavesOtherBytesAlone() {
    var data = Data(repeating: 0x4E, count: 64)
    StringTableFix.apply(to: &data)
    #expect(data == Data(repeating: 0x4E, count: 64))
}
