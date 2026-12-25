// How long a frame is on the wire, in microseconds. The speeds above the 10 megabits of the real
// boards are MacXT's own. CLEANROOM_SPEC.md, 3.8.

struct WireTime {
    var megabitsPerSecond = 10

    /// A frame of so many bytes, with the eight bytes before it and the twelve byte times of
    /// silence after it (IEEE 802.3: preamble and start delimiter; the interpacket gap of 96 bits).
    func time(ofFrameBytes count: Int) -> Int { max(1, (count + 20) * 8 / megabitsPerSecond) }
}
