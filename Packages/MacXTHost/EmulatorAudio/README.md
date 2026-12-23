# EmulatorAudio

## Bounded silence accounting — cycle 45

`PlaybackRule` (since December 2026 in `SoundBuffer.swift`) uses one bounded transition for both the first
silent tail after playback and later silent callbacks. A pending gap is either
absent or at most `SoundBuffer.longestGap` frames. The transition compares the
new silence against the remaining budget before adding, rather than accepting
an unrestricted first tail and limiting only subsequent callbacks.

Earlier, a single callback that exhausted playback and supplied more than
`longestGap` silent frames left that entire tail pending. Resuming sound on the
next callback counted the tail as missing audio, contrary to the documented
quarter-second limit (`SoundBuffer.longestGap`). Splitting the same silence
across callbacks could produce a different tally.

`Tests/EmulatorAudioTests/SoundBufferTests.swift:197–217` checks silence lengths
0, 1, limit−1, limit, limit+1 and twice the limit, with first tails of zero, one,
half and all the silence (duplicates removed). It verifies the resumed stereo
sample, pending frames and all tally fields. The focused test failed with four
expectation issues before the implementation change and passed afterward.
An initial malformed test insertion failed compilation and was repaired before
that behavioral reproduction.

Validation:
- Full MacXTHost Debug and Release test commands passed, including the audio
  samplewise reference, ring wrap and existing tally tests.
- All 397 reported root Release tests passed.
- Release MacXT product build passed (17.70 seconds).
- Swift analysis reported no issues in either changed Swift file.
- Implementation and regression commit: `46e3829`.
- Logs: `/tmp/macxt-c45-{reproduction,debug,release,root,app}.log`.

This is a tally-state correctness fix, not a measured performance optimization
or a comprehensive audio redesign. No audio hardware, real-guest playback,
callback-size distribution, CPU/power or allocation measurements were performed.
The ring, sample conversion, playback lead, mute behavior and public API were
not changed. Negative frame-count validation and extremely long-lived cumulative
tally overflow are outside this step.
