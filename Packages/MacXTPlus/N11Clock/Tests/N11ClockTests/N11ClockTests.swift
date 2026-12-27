import Testing
import N11Clock

@Test(arguments: [25, 33, 50, 66]) func namesTheHostClock(megahertz: Int) {
    #expect(N11Clock.name(megahertz: megahertz) == "i860 XP (\(megahertz) MHz)")
}
