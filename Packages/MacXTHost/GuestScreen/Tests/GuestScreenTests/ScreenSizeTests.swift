import Foundation
import Testing
import GuestScreen

@Test func screenSizesAndTheirNames() {
    #expect(ScreenSize.standard == ScreenSize(width: 1120, height: 832))
    #expect(ScreenSize.hd == ScreenSize(width: 1920, height: 1080))
    #expect(ScreenSize.all == [.standard, .hd])
    #expect(ScreenSize.all.map(\.name) == ["1120 × 832", "1920 × 1080"])
    #expect(ScreenSize.all.map(\.option) == ["1120x832", "1920x1080"])
    #expect(ScreenSize(width: 2048, height: 1100).option == "2048x1100")
}

@Test func screenSizeIsStoredAsWidthAndHeight() throws {
    let stored = try JSONEncoder().encode(ScreenSize.hd)
    let fields = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Int])
    #expect(fields == ["width": 1920, "height": 1080])
    #expect(try JSONDecoder().decode(ScreenSize.self, from: Data(#"{"width":1120,"height":832}"#.utf8)) == .standard)
}

@Test func screenSizesHashByValue() {
    #expect(Set([ScreenSize.standard, .hd, ScreenSize(width: 1120, height: 832)]).count == 2)
}
