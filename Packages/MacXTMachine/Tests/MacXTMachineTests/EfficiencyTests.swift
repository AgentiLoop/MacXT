import Testing
@testable import MacXTMachine

@Test func efficiencyModeAppliesToTheProcessorsItNames() {
    #expect(!EfficiencyMode.off.applies(to: .m68040) && !EfficiencyMode.off.applies(to: .m68060))
    #expect(!EfficiencyMode.mc68060.applies(to: .m68040) && EfficiencyMode.mc68060.applies(to: .m68060))
    #expect(EfficiencyMode.all.applies(to: .m68040) && EfficiencyMode.all.applies(to: .m68060))
    #expect(EfficiencyMode(rawValue: "060") == .mc68060 && EfficiencyMode(rawValue: "040") == nil)
}

@Test func delayLoopGoesRoundUntilItsTimeHasPassed() {
    // Started at 1,000 microseconds, waiting 100: round again until 1,101.
    #expect(DelayLoop.continues(counter: 1_000, high: 0, start: 1_000, limit: 100))
    #expect(DelayLoop.continues(counter: 1_100, high: 0, start: 1_000, limit: 100))
    #expect(!DelayLoop.continues(counter: 1_101, high: 0, start: 1_000, limit: 100))
    // The kernel's high part has bit 19 clear while the counter has it set: the carry fix-up
    // adds $80000 to the high part before the two are combined (OR); here that gives
    // $80000 | $80010 = $80010, which has waited past the start of $70000 by more than 100.
    #expect(!DelayLoop.continues(counter: 0x8_0010, high: 0, start: 0x7_0000, limit: 100))
    #expect(DelayLoop.words.count == 36 && DelayLoop.words.last == 0x62B8)
}
