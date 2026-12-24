# GuestBrowserHost — Clean Room II specification

| | |
|---|---|
| Module | `GuestBrowserHost` (target in `Packages/MacXTPlus/Package.swift`, sources in `GuestBrowserHost/Sources/GuestBrowserHost/`, depends on `UserModeNetwork`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the platform facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word — including the internal names listed there, which
   package and app tests reach through `@testable import`. How state is stored, what private
   helpers exist, how the files are organised, what the injected page scripts are called
   internally, and what anything else is called are yours to choose. Do not try to guess the
   earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests and the app tests
   listed in section 5 (several drive real WebKit pages when a display is present) must agree.
4. Items marked **[compat]** are emulator policy (sizes, timings, limits, the home page, the
   behaviour of injected scripts), not part of any standard. Reproduce them.

## 2. What the component is

The guest runs a small NeXTSTEP application, WebBrowser, that has no web engine of its own.
It opens one TCP connection per window to port 3333 on the gateway (10.7.4.1) of the
user-mode network. On the Mac side this module renders the real page with WebKit in a window
nobody sees, photographs it about sixty times a second, converts the picture to the guest's
pixel format, and sends only the rectangles that changed. The guest sends back mouse, wheel,
scroller and key events, addresses to visit, and files the page asked for; the Mac sends
title, address, status, progress, history state, downloads and file requests.

The wire protocol is MacXT's own. Every message starts with one ASCII letter — capitals from
the guest, lower case from the Mac — and numbers are big-endian (16 or 32 bits).

Three pieces:
- `WebBrowserService`, a `GuestService` (UserModeNetwork) that frames the guest's byte stream
  into messages, runs a session on the main thread, and paces pictures by the guest's
  acknowledgements.
- `WebFrameEncoder`, a pure, deterministic picture encoder: pixel conversion with ordered
  dithering, an optional "unsmoothing" filter, PackBits-style run-length coding, and
  difference/scroll encoding into rectangles.
- `WebPage` (internal), the off-screen WebKit page and its injected scripts.

`WebHostServer` serves the same protocol on 127.0.0.1:3333 without an emulator, for
development (`--web-host` on the app's command line).

## 3. Public interface (fixed)

```swift
import AppKit
import Foundation
import UserModeNetwork

public enum WebBrowserProtocol {
    public static let port: UInt16 = 3333
}

public final class WebBrowserService: GuestService, @unchecked Sendable {
    public init()
    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    public func drained()
    public func closed()
    public func received(_ data: Data)

    // Internal, used by tests through @testable import:
    static func messageLength(_ data: [UInt8], at start: Int = 0) -> Int?
    func consume(_ data: Data, deliver: ([UInt8]) -> Void)
}

@MainActor
public enum WebHostServer {
    public static func run() -> Never
}

public struct WebFrameEncoder {
    public enum Depth: UInt8, Sendable { case gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24 }
    public let width: Int
    public let height: Int
    public let depth: Depth
    public init(width: Int, height: Int, depth: Depth)
    public var rowBytes: Int { get }
    public func bytes(_ pixels: Int) -> Int
    public mutating func invalidate()
    public func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8]
    public static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8]
    public static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8]
    public mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8]
}

// Internal, used by app tests through @testable import:
@MainActor
final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    nonisolated static let home = "https://duckduckgo.com/lite/"
    nonisolated static func address(_ typed: String) -> URL?
    let view: WKWebView
    private(set) var nextFonts: Bool                       // false initially
    var onTitle: ((String) -> Void)?
    var onAddress: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?
    var onHistory: ((_ back: Bool, _ forward: Bool) -> Void)?
    var onDownload: ((_ name: String, _ data: Data) -> Void)?
    var onFileRequest: (() -> Void)?
    init(width: Int, height: Int)
    func close()
    func resize(width: Int, height: Int)
    func go(to typed: String)
    func snapshot(_ completion: @escaping (CGImage?) -> Void)
    nonisolated static func pixels(of image: CGImage, width: Int, height: Int) -> [UInt8]?
    func scrollMetrics(_ completion: @escaping ((top: Int, height: Int, view: Int)?) -> Void)
    func scroll(kind: Int, value: Int)
    func scroll(dx: Int, dy: Int, x: Int, y: Int)
    func mouse(kind: Int, x: Int, y: Int, clicks: Int)
    func key(down: Bool, set: Int, character: Int, flags: Int)
    func setNextFonts(_ enabled: Bool)
    func provideFile(name: String, data: Data?)
    // plus the WebKit delegate methods it implements (4.10)
}
```

`WebFrameEncoder` has value semantics; copies are independent (the session relies on
encoding into a copy and keeping it only when the result is sent).

## 4. Behaviour

### 4.1 Messages

From the guest (length includes the letter):

| Letter | Length | Fields after the letter | Meaning |
|---|---|---|---|
| `H` | 6 | width 16, height 16, depth 8 | hello: start a page |
| `S` | 5 | width 16, height 16 | the view was resized |
| `D` | 2 | depth 8 | change pixel format |
| `U` | 3 + n | n 16, n bytes UTF-8 | go to an address or search |
| `B` `F` `R` `X` | 1 | — | back, forward, reload, stop |
| `A` | 1 | — | the picture up to the last `e` is on screen |
| `M` | 7 | kind 8 (0 move, 1 down, 2 up, 3 drag), x 16, y 16, clicks 8 | mouse (left button) |
| `W` | 5 | dx 16, dy 16 (signed) | pixel scroll at the pointer |
| `V` | 4 | kind 8 (0 lines, 1 pages, 2 position), value 16 (signed for 0/1, 0…65535 for 2) | the guest's scroller |
| `K` | 7 | down 8, set 8 (0 ASCII, 1 NeXT symbol set), character 16, flags 16 (1 shift, 2 control, 4 alternate, 8 command) | key |
| `P` | 7 + n + size | n 16, name, size 32, data; size $FFFFFFFF means "no file" and carries no data | answer to a file request |
| `T` | 2 | percent 8 | how much text smoothing to keep (100 = all) |
| `N` | 2 | 0 or 1 | page fonts / NeXT fonts |
| `L` | 12 + 8n | shown 8, NeXTdimension's screen 8, screen width 16, height 16, page's left 16, top 16 (signed, from the screen's top left), n 8, then n times x 16, y 16, width 16, height 16 (signed, from the page's top left) | Live Page: show the page itself there, except in the n rectangles, which other windows cover; with shown 0, pictures only. With shown 1 and a look chosen that is not the Mac's (`T` below 100, `N` 1, or a `D` that is not the most colors the screen has) pictures too, and the glass takes the Mac's wheel for the page there: points of a trackpad, or 40 for a line of a wheel, divided by the Mac's points to a guest pixel, the parts of a pixel kept for the next time, as `scroll(dx:dy:x:y:)` at the pointer's place in the page (`PagePane.swift`; added after this specification) |
| `C` | 1 | — | the guest understands `k` (`WebPage+Copy.swift`; added after this specification) |

To the guest:

| Letter | Fields | Meaning |
|---|---|---|
| `b` | depth 8 | answer to `D`; rectangles after it use the new depth |
| `c` | dy 16 (two's complement) | move what is shown up by dy rows (down if negative) |
| `r` | x 16, y 16, width 16, height 16, encoding 8, length 32, data | a rectangle of pixels (4.6) |
| `e` | — | end of a picture; the guest answers `A` |
| `v` | top 32, page height 32, view height 32 | scroller state |
| `t` `u` `s` | n 16, n bytes | title, address, status text |
| `p` | percent 8 | load progress |
| `n` | back 8, forward 8 (0/1) | history buttons |
| `d` | 0, n 8, name, size 32, data | a downloaded file (the name is at most 255 bytes of UTF-8, so the 16-bit length's high byte is always 0) |
| `f` | — | the page wants a file; the guest answers `P` |
| `k` | n 32, n bytes in NeXTSTEP's encoding | a text the page copied, for the pasteboard; only after `C`, and within 10 s of a click or key |

Text in `t`, `u`, `s`: the first 300 Unicode scalars; every scalar that is not ASCII, or is
below 32, becomes `?`.

### 4.2 Framing

`messageLength(data, at: start)` gives the length of the message beginning at `start`:
- nil when `start` is at or past the end, or more bytes are needed to know;
- the fixed lengths of 4.1 for H S W V M K B F R X A T D N (known from the letter alone, even
  before the rest has arrived);
- `U`: nil until 3 bytes are present, then 3 + n;
- `P`: nil until 3 bytes, nil until 7 + n bytes, then 7 + n + size, or 7 + n when size is
  $FFFFFFFF (a size of $FFFFFFFE really means 7 + n + 4,294,967,294);
- 0 for any other first byte (lower case included): "not the browser talking".

`consume(data, deliver:)` appends `data` to the connection's input and hands every complete
message, in order and as its own array, to `deliver`, keeping a partial message for the next
call. When a message starts with an unknown letter, everything not yet delivered is thrown
away (the messages before it in the same call have already been delivered) and the
connection starts afresh with the next data. A `Data` with a non-zero start index works.
`received(data)` is `consume` with each message handed to the session on the main thread.

### 4.3 The service

- `opened` keeps `send` (the `close` callable is not used); `drained` does nothing.
- `closed` forgets `send` and, on the main thread, ends the session: its timer stops and the
  page is closed and released.
- Sending is possible from any thread; after `closed` nothing is sent.

### 4.4 Handling a message (main thread)

`A` only affects pacing: the picture is no longer in flight, and the next one may not be taken
before now + min(time since the last picture was sent, 0.2 s). **[compat]**

Every other message first records "input happened now" and resets the idle counter (4.5).

| Message | Effect |
|---|---|
| `H` | width and height clamped to 64…2048; depth from its byte, an unknown value meaning `gray`. Any old page is closed; a new page of that size and a new encoder (nothing shown) are made; no picture is in flight or being taken; the shown scroll position and the last scroller state sent are forgotten. The page's callbacks are connected: title → `t`, address → `u`, status → `s`, progress → `p` with the value ×100 clamped to 0…100 and truncated, history → `n`, file request → `f`, download → `d`. The page loads the home page. A repeating 1/60 s timer on the main run loop (replacing any earlier one) drives 4.5. **[compat]** |
| `S` | only with a page: clamp as for `H`, resize the page, new encoder of the same depth (nothing shown), shown scroll position forgotten |
| `D` | only with an encoder and a known depth byte: send `b` + depth, new encoder of the same size with that depth, shown scroll position forgotten (in-flight state unchanged) |
| `T` | smoothing := min(100, byte) (initially 100) |
| `N` | byte 0 or 1 → the page's NeXT fonts off/on; other values ignored |
| `U` | the page goes to the text (UTF-8, invalid bytes replaced) |
| `B` `F` `R` `X` | WebKit go back, go forward, reload, stop loading |
| `M` | remember (x, y) as the pointer; pass kind, x, y, clicks to the page |
| `W` | pixel scroll by (dx, dy) at the remembered pointer |
| `V` | kind 2: remember "scroller knob moved now", value unsigned; other kinds: value signed; pass to the page |
| `K` | pass down ≠ 0, set, character, flags to the page |
| `P` | name from its bytes; "no file" when the message is exactly 7 + n bytes long and its size field's high 16 bits are $FFFF; otherwise the data is everything after the size; pass to the page |

Messages that need a page do nothing before the first `H`.

### 4.5 Picture pacing (each timer tick) **[compat]**

A picture is *in flight* from when it is sent until the guest's `A`. *Large* means more than
8,192 bytes of update. The idle counter counts ticks that found nothing to send.

A tick does nothing when: there is no page; a picture is in flight; a snapshot is already
being taken; it is before the earliest time set by the last `A` *and* the scroller knob was
moved less than 0.3 s ago; the idle counter is above 60 and not a multiple of 6 (then the
counter is advanced — about ten looks a second when idle); or more than 2 s have passed since
the last input, less than 1.5 s since the last large update, and a large update is being held
back (idle counter negative).

**Threads** (since December 2026). WebKit is asked on the main thread, which also draws the
emulator's window. From the image to the bytes of the update (`pixels(of:)` and the encoder's
work) everything is done on a serial queue, one picture at a time, with a copy of the encoder; the
result comes back to the main thread, where it is decided whether it is sent. `H`, `S`, `D` and the
end of the connection begin a new window: a picture still being made for the one before is
dropped when it arrives, and does not hold up the next. (Measured at 1000 × 700 on a page that
moves: main thread busy 32–64% before, 2% now.)

Otherwise the page is asked for its scroll metrics and then for a snapshot. When the snapshot
arrives: give up if it failed, if a picture went in flight meanwhile, or if it is not exactly
width × height × 4 bytes. If smoothing is below 100 the picture is sharpened (4.7). The scroll
distance is metrics.top − the shown scroll position (0 if either is unknown). A copy of the
encoder converts the picture with the page's top as dither offset (0 without metrics) and
computes the update.
- A large update while input has been idle for more than 2 s and the prior large update
  was less than 1.5 s ago is dropped (the copy is discarded) and the idle counter set to −1, so
  it is retried later. Otherwise a large update records the time.
- The copy becomes the encoder; the shown scroll position becomes metrics.top. If metrics exist
  and differ from those last sent, a `v` message is prepared and remembered.
- Empty update: send the `v` message alone if there is one; idle counter + 1. Otherwise idle
  counter := 0, picture in flight, remember the send time, send `v` (if any) followed by the
  update as one piece.

### 4.6 WebFrameEncoder

**Formats** (`bytes(n)` = bytes for n pixels, `rowBytes` = `bytes(width)`; no padding between
rows):

| Depth | Bytes | Pixel |
|---|---|---|
| `gray` (2) | ⌈n / 4⌉ | 2-bit level, first pixel in bits 7–6; 0 black … 3 white |
| `color256` (8) | n | RRRGGGBB |
| `color` (12) | 2n | RRRRGGGG, BBBB1111 |
| `thousands` (16) | 2n | RRRRRGGG GGGBBBBB (big-endian 5-6-5) |
| `trueColor` (24) | 4n | R, G, B, FF |

**`converted(rgba, top:)`** takes width × height pixels of 4 bytes (R, G, B, ignored), top row
first; fewer bytes is a precondition failure (trap). **[compat]** `trueColor` copies R, G, B
and sets the fourth byte to FF. The other depths dither with the 4 × 4 ordered matrix

```
 0  8  2 10
12  4 14  6
 3 11  1  9
15  7 13  5
```

using threshold t = entry at row (y + top) mod 4 (top may be any integer; the low two bits
count), column x mod 4, so the pattern moves with the page when it scrolls. A channel value v
(0…255) reduced to 0…m is min(m, ⌊(v·m + 16t + 8) / 255⌋). Grey uses
L = ⌊(77R + 151G + 28B) / 256⌋ reduced to 0…3; `color256` reduces R and G to 0…7 and B to
0…3; `color` all to 0…15; `thousands` R and B to 0…31, G to 0…63. Unused bits of a partial
grey byte are 0. Zero width or height gives an empty result.

**`sharpened(rgba, width, height, smoothing)`** ("remove anti-aliasing"): pull = 100 −
smoothing. For each pixel and each of R, G, B separately: lo and hi are the smallest and
largest value of that channel among the pixel and its existing neighbours in the 3 × 3 block
around it (borders use fewer neighbours); the target is lo if v − lo < hi − v, else hi (ties go
to hi); the result is v + ⌊(target − v)·pull / 100⌋ with the division truncating toward zero.
The fourth byte of every pixel and any bytes beyond width × height × 4 are copied unchanged.
Width or height 0 returns the input unchanged; otherwise fewer than width × height × 4 bytes
is a precondition failure (trap). The result is a fresh array. **[compat]**

**`runLength(data, unit:)`** codes ⌊count / unit⌋ units of `unit` bytes (trailing bytes are
ignored; nothing to code gives an empty result). From the current unit:
- if the next unit equals it, count the run of equal units (up to 129) and emit one byte
  run + 126 followed by the unit once;
- otherwise collect literal units (up to 128): keep adding units while units remain and the
  unit about to be added does not start three equal units in a row; emit one byte
  (literal count − 1) followed by the literal units.
The guest decodes a byte c < 128 as c + 1 literal units, c ≥ 128 as one unit repeated c − 126
times. Slices with any start index work.

**`update(to: picture, scrolled:)`**: `picture` is in the encoder's format (rowBytes × height).
The comparison unit is one byte for grey (four pixels) and one pixel otherwise.

1. A row y is *changed* when nothing is shown yet, when row y + shift is outside the picture,
   or when its bytes differ from shown row y + shift. Changed rows are found for shift 0. If
   something is shown, `scrolled` ≠ 0 and |`scrolled`| < height, they are also found for
   shift = `scrolled`, and that shift is used if strictly fewer rows change; then the update
   starts with `c` + shift as 16 bits.
2. Bands: from the first changed row r, the band grows over the following rows while the next
   row is less than 48 rows from r and less than 8 rows past the last changed row seen in the
   band; the band ends after its last changed row. The next band starts at the next changed
   row after it.
3. Columns of a band: from the leftmost unit that differs in any changed row of the band to
   just past the rightmost; any changed row without a counterpart row makes it the full width.
   A band with no differing unit sends nothing. Otherwise x = left unit × pixels per unit,
   width = min(right unit × pixels per unit, picture width) − x, and the data are those columns
   of every row of the band (unchanged rows inside the band included).
4. Encoding: raw (0) unless run-length coding is strictly smaller — by one pixel (encoding 1;
   for grey by one byte) or, except for grey, by four pixels (encoding 2), each tried only
   when the data length is a multiple of its unit, the first strictly smallest winning. Emit
   `r`, x, y (band start), width, band height, encoding, data length 32, data.
5. The picture becomes what is shown. A non-empty update ends with `e`; an unchanged picture
   gives an empty result.

`invalidate()` forgets what is shown, so the next update sends everything.

**`update(to: Photograph, scrolled:)`** (internal) sharpens if smoothing is below 100, converts and
updates in one. A photograph whose pixels, top and smoothing are those the shown picture was made
from gives an empty update at once.

### 4.7 WebPage: window, snapshots, addresses

- **Window.** The view is a `WKWebView` of the given size (default persistent website data
  store, light Aqua appearance) as the content of a borderless window placed at
  (−30000, −30000) that can never become key or main but reports itself as key, main and fully
  visible, so WebKit keeps animating and handling keys. It is ordered front without
  activating, the view is made first responder, and a "did become key" notification is posted
  for the window. A process-wide local monitor swallows key-down/up events addressed to any page
  window, so keys WebKit hands back up the responder chain never reach the app's menus.
  **[compat]**
- **Observation.** Changes of title, URL, estimated progress, can-go-back and can-go-forward
  call `onTitle` (title or ""), `onAddress` (absolute URL or ""), `onProgress`, and `onHistory`
  (back, forward).
- **close()**: stop observing, answer a pending file request with nil, stop loading, detach the
  delegates, forget the window for the key monitor, order it out and remove its content.
- **resize**: window content size and view frame.
- **address(typed)**: trim whitespace and newlines; empty → nil. Text containing `://`, or
  starting with `about:` or `data:`, is used as it is (nil if not a valid URL). Text with a
  space or without a dot becomes the home page with a query item `q` = the text (spaces as
  `%20`). Anything else gets `https://` in front. **[compat]** `go(to:)` loads the result; nil
  does nothing.
- **snapshot**: one at a time — a call while one is running gets nil at once. WebKit snapshots
  the view at the page width and hands over the image. `pixels(of:)`, callable on any thread, draws
  it, scaled to fill, with high interpolation, into
  a width × height device-RGB bitmap with the alpha byte skipped, first filled white; the
  result is those bytes (R, G, B, unused), top row first, or nil on failure.

### 4.8 WebPage: scrolling and input

The *scroller* is chosen in the page each time: an open in-page select list (4.9) taller than
its box; else the document's scrolling element if its content is more than 1 px taller than it;
else the nearest ancestor of the element at the middle of the view whose `overflow-y` is
`auto` or `scroll` and whose content is taller; else the document's scrolling element.

- `scrollMetrics`: [scrollTop, scrollHeight, clientHeight] of the scroller as integers, or nil.
  The Mac's scroll bar is hidden on the page and on that scroller (`WebPageScripts.noScrollBar`;
  added after this specification).
- `scroll(kind:value:)`: 0 → by value × 40 px; 1 → by value × max(40, clientHeight − 40);
  2 → to (scrollHeight − clientHeight) × value / 65535; instantly; other kinds ignored.
- `scroll(dx:dy:x:y:)`: a two-axis, pixel-unit scroll-wheel event with vertical delta −dy and
  horizontal −dx, located at window origin + (x, y) measured from the top of the first screen,
  delivered to the view. In the page's own window, which is on no screen, the event is located at
  (x, y) in the window instead, measured the same way: an event made like this belongs to no window,
  and WebKit takes its place on the screen for its place in the window, so only there does what is
  under (x, y) scroll, a box in the page as well as the page (added after this specification).
- `mouse(kind:x:y:clicks:)`: kinds 0–3 make a moved / left-down / left-up / left-dragged event
  at (x, height − y) in the window, click count max(1, clicks), pressure 0 for up and 1
  otherwise, increasing event numbers. Down goes to the view as mouse-down, up as mouse-up, and
  move and drag both as mouse-dragged. Other kinds are ignored.
- `key(down:set:character:flags:)`: flags give shift (1), control (2), option (4), command (8).
  - Set 1: only $AC, $AD, $AE, $AF (left, up, right, down) are known; they become the
    function-key characters for those arrows with Mac key codes 123, 126, 124, 125, adding
    the function and numeric-pad modifiers. With any modifier the key event is sent as is.
    Without modifiers only key-down does anything: a page script checks the focused element —
    if it is editable (`contentEditable`, INPUT, TEXTAREA, SELECT) the arrow is sent as a
    key-down and key-up pair; otherwise the scroller is scrolled instantly by 40 px in that
    direction and no key event is sent.
  - Set 0: 13 and 3 → Return (character 13, key code 36); 127 and 8 → Delete (character $7F,
    code 51); 9 → Tab (48); 25 → back-tab character $19 (48); 27 → Escape (53); 32–126 → that
    character with key code $FF; anything else ignored.
  - Other sets are ignored. Key events carry the text as characters, its lower-case form as
    characters-ignoring-modifiers, no repeat, and go to the view as key-down or key-up.

### 4.9 WebPage: injected scripts **[compat]**

Two user scripts are installed in every frame: the select-menu script at document start, and
the font script at document end followed by a call applying the current font mode. They are
re-installed whenever the font mode changes.

**Select menus.** WebKit would show a native menu beside a window that is on no screen. For a
`select` that is single-choice, enabled and shows one row at a time:
- a left-button press on it opens an in-page list (element `macxt-select-list`, rows
  `macxt-option`) or, if its list is open, closes it; the press's default action is prevented;
- the list is fixed-position, on top, white with a black border, at least as wide as the
  control, kept on screen horizontally, below the control or above it when there is more room
  above, at most that room tall (at least 40 px) and scrolling inside; the current option is
  shown inverted and scrolled to the middle; group labels are bold grey rows; disabled options
  (or options in a disabled group) are grey and cannot be chosen; usable rows invert under the
  pointer;
- releasing the button on a usable row chooses it — firing `input` then `change` (bubbling)
  only if the selection changes — closes the list and swallows the click that follows; presses
  inside the list do not reach the page;
- on a focused such select, Up/Down choose the prior/next usable option (re-showing the list
  if open), Space toggles the list, Return and Escape close it; their default actions and those
  of the matching keypress are suppressed;
- a real loss of focus (checked after the current event), scrolling anywhere outside the list,
  or resizing closes it.

**NeXT fonts.** The script defines a page-global switch once per document. Turned on, every
element (except its own style sheet) gets a data attribute `sans`, `serif` or `mono` from its
computed font family — `mono` for names containing mono, courier, menlo, monaco, consolas or
ohlfs; `sans` for sans, arial, helvetica, system, roboto, inter; `serif` for serif, times,
georgia, palatino, baskerville; `sans` for anything else — except that icon fonts (icon,
awesome, symbol, dingbat, material) and elements whose own text contains private-use
characters (U+E000–U+F8FF) are left alone. A style sheet maps the three marks to Helvetica,
Times and Courier with font smoothing off; elements added or changed later are marked 50 ms
after the change. Turned off, the sheet and all marks are removed. Child frames follow the
parent's setting and ask for it when they load. Sizes, weights and styles are untouched.
`setNextFonts(enabled)` records the mode, re-installs the scripts, applies it to the current
page, and reports status `NeXT fonts applied.` or `Mac fonts restored.`; if applying fails
and the mode is still the requested one, `Could not change fonts. Reload the page and try
again.`

### 4.10 WebPage: files, downloads, navigation

- When the page opens a file chooser: any earlier pending request is answered with nil; with
  no `onFileRequest` the new one is answered nil at once; otherwise it is kept and
  `onFileRequest` called.
- `provideFile(name:data:)`: ignored without a pending request. nil data answers nil.
  Otherwise the data is written to a new temporary folder `MacXT-upload-<UUID>` under the last
  path component of `name` (`file` if empty) and the request is answered with that file; on
  any error, nil.
- Responses WebKit cannot show become downloads, saved as `MacXT-download-<UUID>/<suggested
  name>` (`download` if empty) in the temporary folder, with status `Downloading <name>…`. When
  finished the file is read, `onDownload(name, data)` called and the folder removed; on failure
  the folder is removed and status is `Download failed: <localized description>`.
- Links that want a new window load in this view instead.
- A failed navigation sets status to the error's localized description; a failed provisional
  navigation does the same unless the error is a cancellation (`NSURLErrorCancelled`) or code
  102 (frame load interrupted). A finished navigation sets status "".

### 4.11 WebHostServer

`run()` makes the app an accessory app and listens for TCP on 127.0.0.1:3333 (local endpoint
reuse allowed) on a serial queue. If the port value cannot be made it prints
`MacXT: invalid web browser port 3333`; if the listener cannot be created,
`MacXT: port 3333 is taken`; both exit with status 1. Each connection gets its own
`WebBrowserService`: its `send` queues data on the connection and calls `drained()` whenever
no sent data is outstanding; its `close` cancels the connection. Received bytes (1 to 65,536
at a time) go to `received`; end of stream or an error calls `closed()` and cancels. After
printing `MacXT: serving the web browser on 127.0.0.1:3333` it runs the application loop and
exits with 0 when that ends.

## 5. How MacXT uses it

- `EmulatorSession` registers `gateway.addService(port: WebBrowserProtocol.port) {
  WebBrowserService() }` on the session's `UserNetwork`.
- `MacXTApp` calls `WebHostServer.run()` when started with `--web-host`.
- App tests with `@testable import GuestBrowserHost`: `Tests/MacXTTests/WebBrowserTests.swift`
  (the encoder tests mirrored from the package; `messageLength`; `WebPage.address`; with a
  display: `WebPage(width:height:)`, `view`, `nextFonts`, `onStatus`, `snapshot`,
  `setNextFonts`, `go(to:)`, `mouse`, `key`, `scroll(kind:value:)`, `scrollMetrics`, `close`,
  the select-menu rows `macxt-option`, and a whole session driven through `WebBrowserService`
  expecting `t` messages such as `t 00 05 "start"`, `r` rectangles and `e`), and
  `Tests/MacXTTests/GuestKeyTests.swift` (keys the page does not take never reach the app's
  menu).

## 6. Test vectors

All verified against the checkpoint build. Bytes in hex; pixels given as (R, G, B), the fourth
input byte being arbitrary.

| # | Input | Expected |
|---|---|---|
| 1 | `messageLength` of a lone H S W V M K B F R X A T D N z h | 6 5 5 4 7 7 1 1 1 1 1 2 2 2 0 0 |
| 2 | `messageLength` of `55`; `55 00`; `55 01 02`; `50 00 02 61 62`; `50 00 02 61 62 00 00 01 00`; `50 00 00 FF FF FF FF`; `50 00 00 FF FF FF FE`; empty; `41 55 00 03` at 1; `41` at 1 | nil, nil, 261, nil, 265, 7, 4294967301, nil, 6, nil |
| 3 | `consume`: `48 01 00 02 00 08 55 00 02 68`, then `69 41 00 42`, then `46` | delivers `48 01 00 02 00 08`, `55 00 02 68 69`, `41`; the `00` discards `00 42`; then `46` |
| 4 | `converted`, width 4, pixels red, green, blue, (128,128,128), top 0 / top 1 | gray: `22` / `65`; color256: `E0 1C 03 92` / `E0 1C 03 6D`; color: `F0 0F 0F 0F 00 FF 88 8F` / `F0 0F 0F 0F 00 FF 77 7F`; thousands: `F8 00 07 E0 00 1F 84 10` / `F8 00 07 E0 00 1F 7C 0F`; trueColor: `FF 00 00 FF 00 FF 00 FF 00 00 FF FF 80 80 80 FF` (both) |
| 5 | `rowBytes`, `bytes(1)`, `bytes(5)` for width 4 at gray, color256, color, thousands, trueColor | 1 1 2; 4 1 5; 8 2 10; 8 2 10; 16 4 20 |
| 6 | color256 4 × 4, every pixel (100,100,100) | `49 6D 49 6D 6D 6D 6E 6D 49 6D 49 6D 6E 6D 6E 6D` |
| 7 | gray 8 × 1: (0,0,0) (85,85,85) (170,170,170) (255,255,255) and four (128,128,128) | `1B 66` |
| 8 | `sharpened` of black, (128,128,128), white (alpha bytes 5A), width 3: middle red at smoothing 100, 99, 50, 25, 0; whole result at 0 | 128, 129, 191, 223, 255; `00 00 00 5A FF FF FF 5A FF FF FF 5A` |
| 9 | `sharpened` of (0,0,0,01) (100,100,100,02) (200,200,200,03) at 0; of `01 02 03` with width 0, height 5 | `00 00 00 01 C8 C8 C8 02 C8 C8 C8 03` (tie goes up); `01 02 03` |
| 10 | `runLength`, unit 1: `01 01 01 02 03 04 04`; `01 02 03 03 03`; `01 02 03 03`; unit 2: `09 09 09`; unit 1: 130 × `07`; unit 1: bytes 0…129; unit 4: `05 06 07 08 05 06 07 08` | `81 01 03 02 03 04 04`; `01 01 02 81 03`; `03 01 02 03 03`; `00 09 09`; `FF 07 00 07`; `7F 00 01 …` (132 bytes: 128 literals, then `01 80 81`); `80 05 06 07 08` |
| 11 | color256 encoder 4 × 2: update to `01 02 03 04 05 06 07 08`; same again; byte 6 → `EE`; all `FF`; `invalidate`, all `FF` | `72 00 00 00 00 00 04 00 02 00 00 00 00 08 01 02 03 04 05 06 07 08 65`; empty; `72 00 02 00 01 00 01 00 01 00 00 00 00 01 EE 65`; `72 00 00 00 00 00 04 00 02 01 00 00 00 02 86 FF 65`; the same again |
| 12 | trueColor 1 × 4 with rows R = 0,1,2,3; update to rows 1,2,3,4 scrolled 1; then rows 0,1,2,3 scrolled −1; then rows 1,2,3,4 scrolled 3 | `63 00 01 72 00 00 00 03 00 01 00 01 00 00 00 00 04 04 00 00 FF 65`; `63 FF FF 72 00 00 00 00 00 01 00 01 00 00 00 00 04 00 00 00 FF 65`; `72 00 00 00 00 00 01 00 04 00 00 00 00 10 01 00 00 FF 02 00 00 FF 03 00 00 FF 04 00 00 FF 65` (no move) |
| 13 | gray 9 × 1, `00 00 00` then `00 40 00` | `72 00 04 00 00 00 04 00 01 00 00 00 00 01 40 65` |
| 14 | color256 2 × 60 all zero, then rows 0, 8, 9, 20, 59 changed in column 0 | rectangles (x 0, y 0, 1 × 10, encoding 1, 6 bytes), (0, 20, 1 × 1, raw), (0, 59, 1 × 1, raw), then `65` |
| 15 | `WebPage.address` of `example.com`, ` http://127.0.0.1:8080/a `, `next computer`, `nextstep`, `about:blank`, `data:text/html,x`, `   `, `a.b c`, `ftp://x` | `https://example.com`, `http://127.0.0.1:8080/a`, `https://duckduckgo.com/lite/?q=next%20computer`, `https://duckduckgo.com/lite/?q=nextstep`, `about:blank`, `data:text/html,x`, nil, `https://duckduckgo.com/lite/?q=a.b%20c`, `ftp://x` |
| 16 | `WebBrowserProtocol.port`, `WebPage.home` | 3333, `https://duckduckgo.com/lite/` |

## 7. Not modelled

The guest-side WebBrowser application; sound and video beyond what still snapshots show;
more than one Mac page per connection; right or middle mouse buttons; keyboard input beyond
ASCII and the four arrows; drag and drop; printing; certificate prompts (WebKit defaults
apply); any pacing feedback other than the guest's `A`.
