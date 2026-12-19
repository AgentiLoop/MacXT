import Foundation
import GuestScreen
import Testing
import NeXTdimension

@Test func screenSizingAndResetBoundary() {
    #expect(ScreenSize(width: 1920, height: 1080) == .hd)
    #expect(DimensionBoard.videoMemoryBytes(.hd) == 16 << 20)
    #expect(DimensionBoard.videoMemoryBytes(.wide1280) == 16 << 20 && DimensionBoard.videoMemoryBytes(.mid1280) == 16 << 20)
    #expect(DimensionBoard.rowPixels(.hd) == 1920)
    let dimension = Dimension(rom: Data(), screen: .hd)
    dimension.board.writeLong(0x12345678, at: 0xF8000000)
    dimension.reset()
    #expect(dimension.board.longRead(at: 0xF8000000) == 0x12345678)
    #expect(dimension.board.csr0 == 0)
    #expect(dimension.advance(nanoseconds: 0) == 0)
    #expect(dimension.nanosecondsToRetrace == 13_705_882)
}
