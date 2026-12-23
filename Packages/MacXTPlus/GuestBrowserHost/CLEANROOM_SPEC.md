# GuestBrowserHost — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTPlus/GuestBrowserHost/` (library product `GuestBrowserHost`):
the Mac side of the guest's WebBrowser application. A WebKit page is rendered off-screen on the
Mac; its picture is converted to the guest's pixel format and sent as changed rectangles; the
guest's mouse, keys, scrolling and file transfers come back. Transport is one TCP connection
per guest browser window to gateway port 3333 (a `GuestService` of UserModeNetwork), or a
stand-alone loopback listener (`WebHostServer`).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
d08317d) and the `GuestService` protocol of UserModeNetwork (see its `CLEANROOM_SPEC.md`).
The wire protocol is MacXT's own (no external standard). Pacing intervals, size clamps, the
home page and the injected page behaviours are policy, marked **[compat]**.

Notation: numbers on the wire are big-endian; "16" / "32" = field widths in bits; letters are
ASCII. Pixel buffers are row-major, top row first.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `GuestBrowserHost` and test target `GuestBrowserHostTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on `UserModeNetwork`. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/GuestBrowserHost/WebBrowserService.swift` | 102 | Protocol documentation, `WebBrowserProtocol.port`; `WebBrowserService`: message framing and dispatch. |
| `Sources/GuestBrowserHost/WebBrowserSession.swift` | 226 | `Session`: what each message does, when pictures are taken and sent. |
| `Sources/GuestBrowserHost/WebHostServer.swift` | 62 | `WebHostServer` (stand-alone). |
| `Sources/GuestBrowserHost/WebFrameEncoder.swift` | 230 | `WebFrameEncoder`: what the guest has to be sent from one picture to the next. |
| `Sources/GuestBrowserHost/PagePixels.swift` | 123 | `Dither`: the guest's pixel formats; `Sharpener`. |
| `Sources/GuestBrowserHost/RunLength.swift` | 106 | `RunLength`: the run-length coding. |
| `Sources/GuestBrowserHost/WebPage.swift` | 424 | Internal `WebPage`: off-screen WKWebView in a never-visible window; address parsing; snapshots; synthetic mouse/scroll/key events; NeXT-font mode script; scroll metrics; uploads/downloads; navigation delegate callbacks. |
| `Sources/GuestBrowserHost/WebPageScripts.swift` | 126 | Internal `WebPageScripts.selectMenus`: a page script replacing native `<select>` pop-up menus with an in-page list. |
| `Tests/GuestBrowserHostTests/WebBrowserTests.swift` | 224 | Encoder, framing, address and sharpening tests; see Part 6. |
| `Tests/GuestBrowserHostTests/PictureWorkTests.swift` | 98 | Every dithered value; photographs seen before; a window that changes while pictures are made. |
| `Tests/GuestBrowserHostTests/PublicServiceTests.swift` | 11 | Registering the service on a `UserNetwork`. |
| `Tests/GuestBrowserHostTests/WebFrameEncoderReferenceTests.swift` | 157 | Per-pixel reference versions of conversion, sharpening and run-length coding that the encoder must match byte for byte; opt-in benchmark; see Part 6. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public enum WebBrowserProtocol` — `static let port: UInt16 = 3333` | |
| `public final class WebBrowserService: GuestService, @unchecked Sendable` | `public init()`; `opened` stores `send` (the `close` callback is unused); `drained()` does nothing (pacing is by the guest's "A"); `received(_:)` (3.2); `closed()` (3.1). Internal `static func messageLength(_ data: [UInt8]) -> Int?` (3.2). |
| `@MainActor public enum WebHostServer` — `public static func run() -> Never` | 3.6. |
| `public struct WebFrameEncoder` | Part 4. |
| `public enum WebFrameEncoder.Depth: UInt8, Sendable` | gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24. |
| `let width, height: Int`, `let depth: Depth`, `var rowBytes: Int`, `func bytes(_ pixels: Int) -> Int` | 4.1. |
| `init(width:height:depth:)` | Nothing shown yet. |
| `func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8]` | 4.2. |
| `static func sharpened(_ rgba: [UInt8], width:, height:, smoothing:) -> [UInt8]` | 4.3. |
| `static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8]` | 4.4. |
| `mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8]` | 4.5. |
| `mutating func invalidate()` | Forget what is shown (next update sends everything). |

Internal `WebPage` (`@MainActor`, NSObject, WebKit navigation/UI/download delegate): Part 5.

---

## Part 3 — WebBrowserService and the wire protocol

### 3.1 Messages

Guest → Mac (length in bytes including the letter):

| Letter | Len | Fields | Meaning |
|---|---|---|---|
| H | 6 | width 16, height 16, depth 8 | Hello: start a page (3.3). |
| D | 2 | depth 8 | Change pixel format. |
| S | 5 | width 16, height 16 | View resized. |
| U | 3 + n | length 16, text | Go to address / search. |
| B, F, R, X | 1 | — | Back, forward, reload, stop. |
| A | 1 | — | The picture up to the last "e" is on screen. |
| M | 7 | kind 8 (0 move, 1 down, 2 up, 3 drag), x 16, y 16, clicks 8 | Mouse. |
| W | 5 | dx, dy (signed 16) | Scroll by pixels at the pointer. |
| V | 4 | kind 8 (0 lines, 1 pages, 2 absolute), value 16 (signed for 0/1; 0–65535 fraction for 2) | Scroller. |
| K | 7 | down 8, set 8 (0 ASCII, 1 symbol), character 16, flags 16 (1 shift, 2 control, 4 alternate, 8 command) | Key. |
| P | 7 + n + size | name length 16, name, size 32, data (size $FFFFFFFF = none, no data) | File for the page's request. |
| T | 2 | percent 8 | Text smoothing kept (100 = all). |
| N | 2 | 0/1 | Page fonts / NeXT-style fonts. |

Mac → guest:

| Letter | Fields |
|---|---|
| b | depth 8 — answer to D; following rectangles use it |
| c | dy (signed 16) — move what is shown up by dy rows |
| r | x 16, y 16, width 16, height 16, encoding 8 (0 raw, 1 RLE by pixel — for gray by byte —, 2 RLE by four pixels), length 32, data |
| e | picture complete; guest answers A |
| v | top 32, page height 32, view height 32 |
| t / u / s | length 16, text: title / address / status |
| p | percent 8 |
| n | can go back 8, can go forward 8 |
| d | name length 16 (high byte always 0; ≤ 255 bytes of UTF-8), name, size 32, data |
| f | page wants a file; guest answers P |

Text messages (t, u, s): first 300 Unicode scalars; each non-ASCII or < 32 scalar becomes '?';
length 16 then the bytes.

### 3.2 Framing (network queue)
messageLength(data): nil if empty; H 6; S, W 5; B F R X A 1; T D N 2; V 4; M, K 7; U → nil
until 3 bytes, then 3 + length; P → nil until 3 bytes, nil until 7 + name bytes, then 7 + name +
(size unless size = $FFFFFFFF); any other letter → 0.
received(data): append to the input buffer; loop: length nil → wait; 0 → discard the whole
buffer and stop (not a browser); buffer shorter than length → wait; else remove the message and
handle it on the main actor (in order).

### 3.3 Handling (main actor)
- A: in flight := false; notBefore := now + min(now − last send time, 0.2 s). Nothing else.
- Every other message first sets quiet frames := 0 and last input := now.
- H: depth from byte 5 (unknown → gray); width, height clamped to 64…2048. Start: close any
  page; new page of that size; new encoder; in flight, taking false; shown top unknown; told
  metrics empty. Wire page callbacks: title → t, address → u, status → s, progress → p with
  clamp(progress × 100, 0, 100) truncated, history → n, file request → f, download → d. Load the
  home page https://duckduckgo.com/lite/. Replace the frame timer with a repeating 1/60 s
  main-run-loop timer calling frame (3.4). **[compat]**
- S: needs a page and encoder; clamp as H; resize the page; new encoder same depth (nothing
  shown); shown top unknown.
- T: smoothing := min(100, byte). N: only 0 or 1 → page.setNextFonts(byte = 1).
- D: needs an encoder and a known depth; send b + depth; new encoder same size, new depth;
  shown top unknown. (In-flight state unchanged.)
- U: page.go(text decoded as UTF-8). B/F/R/X: WebKit back, forward, reload, stop loading.
- M: pointer := (x, y); page.mouse(kind, x, y, clicks). W: page.scroll(dx, dy) at the pointer.
- V: kind 2 → last knob := now, value unsigned; else signed; page.scroll(kind, value).
- K: page.key(down ≠ 0, set, character, flags).
- P: name; none if the message is exactly 7 + name bytes and the size high word is $FFFF;
  page.provideFile(name, data or nil).
- closed(): drop `send`; on the main actor invalidate the timer, close and drop the page.

### 3.4 Frame pacing (each timer tick) **[compat]**
Constants: large update = more than 8,192 bytes.
1. Skip if no page, a picture is in flight, or one is being taken.
2. Skip if now < notBefore and the scroller knob was moved less than 0.3 s ago.
3. If quiet frames > 60 and quiet frames mod 6 ≠ 0: quiet frames += 1; skip (≈10 Hz when idle).
4. Skip if more than 2 s since input, less than 1.5 s since the last large update, and quiet
   frames < 0 (a large update is being held back).
5. taking := true. Ask the page for scroll metrics (top, height, view, or none), then for a
   snapshot. When it arrives: taking := false; give up if no picture, no encoder, a picture
   went in flight, or the window has changed since (`CLEANROOM_II.md` 4.5). What follows, up to the
   update's bytes, is done on a queue; the decisions of 7 and after on the main thread again.
6. If smoothing < 100, sharpen (4.3). scrolled := metrics.top − shown top (0 if either
   unknown). Update a copy of the encoder with converted(picture, top: metrics.top or 0).
7. If the update is large: if > 2 s since input and < 1.5 s since the last large update, set
   quiet frames := −1 and drop it (the encoder copy is discarded, so it is retried later);
   else last large := now.
8. Keep the encoder; shown top := metrics.top. If metrics exist and differ from those last
   told, prepare v + the three values (32 bits each) and remember them.
9. Empty update: send the v message alone if any; quiet frames += 1. Otherwise quiet frames :=
   0, in flight := true, last send := now, send v (if any) + update in one piece.

### 3.5 Downloads message
d, 0, name length (UTF-8 name truncated to 255 bytes), name, size 32, then the data, in one send.

### 3.6 WebHostServer.run()
Make the application an accessory app. Listen on TCP 127.0.0.1:3333 with local endpoint reuse
on a serial queue; if the port can't be made or the listener can't be created print "MacXT:
invalid web browser port 3333" / "MacXT: port 3333 is taken" and exit(1). For each connection:
a new WebBrowserService; opened with send = (on the queue) outstanding += 1, send the data, on
completion outstanding −= 1 and call drained() at zero; close = cancel the connection. Start
the connection and receive repeatedly (1–65,536 bytes): data → received; completion or error →
closed() and cancel. Print "MacXT: serving the web browser on 127.0.0.1:3333", run the
application loop, exit(0) afterwards.

---

## Part 4 — WebFrameEncoder

### 4.1 Formats
bytes(pixels): gray ⌈pixels / 4⌉ (2 bits a pixel, first pixel in bits 7–6); color256 1 a pixel
(RGB 3-3-2); color 2 (RGBA 4-4-4-4, alpha nibble $F); thousands 2 (RGB 5-6-5, big-endian);
trueColor 4 (R, G, B, $FF). rowBytes = bytes(width).

### 4.2 converted(rgba, top)
Input: width × height RGBX pixels. trueColor: copy R, G, B, alpha := $FF, no dithering.
Otherwise ordered 4×4 Bayer dithering, matrix (row-major) 0 8 2 10 / 12 4 14 6 / 3 11 1 9 /
15 7 13 5; threshold t = matrix[((y + top) AND 3)][x AND 3] (dither follows the page when
scrolled). Integer arithmetic:
- gray: g = (77R + 151G + 28B) >> 8; level = min(3, (3g + 16t + 8) / 255).
- color256: level(v, m) = min(m, (v·m + 16t + 8) / 255); byte = level(R,7) << 5 | level(G,7)
  << 2 | level(B,3).
- thousands: level(R,31) << 11 | level(G,63) << 5 | level(B,31).
- color: nibble(v) = min(15, (15v + 16t + 8) / 255); bytes (R << 4 | G), (B << 4 | $F).

### 4.3 sharpened(rgba, width, height, smoothing)
pull = 100 − smoothing. For each pixel and channel R, G, B (the fourth byte is copied): low/high
= min/max of that channel over the pixel and its in-bounds 8 neighbours (from the input);
target = low if value − low < high − value, else high; output = value + (target − value) × pull
/ 100 (integer division truncating toward zero).
Performance: the 3×3 minimum and maximum may be found in two passes (across each row's three
pixels, then down three rows of those); the results are identical to looking at all nine.

### 4.4 runLength(data, unit)
Units = ⌊count / unit⌋ (trailing bytes ignored). Repeat until all units consumed:
- run = number of identical consecutive units from here, up to 129. If ≥ 2: emit run + 126 and
  one unit.
- Else literal: extend from 1 while more units remain and literal < 128, stopping before a
  position where three identical units begin (that unit and the next two equal, with the third
  inside the data). Emit literal − 1 then the units.
Decoding: count < 128 → count + 1 literal units; ≥ 128 → one unit repeated count − 126 times.
Performance: units are compared in place (one 16- or 32-bit load for 2- and 4-byte units), never
through a slice per comparison. Conversion (4.2) decides the depth once per picture and runs one
loop per depth over raw pointers.

### 4.5 update(to picture, scrolled)
picture is in the encoder's format (rowBytes × height). Compare unit = 1 byte for gray (4
pixels), else one pixel. A row of the picture is compared with shown row y + shift; it is
"changed" if nothing is shown, that row is out of range, or its bytes differ.
1. shift := 0, changed rows for 0. If something is shown, scrolled ≠ 0 and |scrolled| < height:
   compute changed rows for shift = scrolled; use it if strictly fewer rows change. If shift ≠
   0 emit c + (shift as 16 bits two's complement).
2. Bands: from the first changed row r, extend: next from r + 1 while next < height, next − r <
   48 and next − end < 8; a changed next sets end := next + 1. Band = r..<end.
3. Column extent over the band's rows: left = leading unchanged units common to all rows, right
   = end of the last changed unit; if any row has no comparison row, the whole row width. If
   right > left: x = left × unit pixels, width = min(right × unit pixels, picture width) − x,
   raw = for each row the bytes left×unitBytes ..< right×unitBytes. Candidate encodings: gray
   → (1, unit 1 byte); others → (1, bytes of one pixel), (2, bytes of four pixels), each only if
   raw length is a multiple of the unit; pick the strictly smallest result, else raw (0). Emit r
   x y width height encoding, length as 32 bits, data.
4. Continue from end. Afterwards the picture counts as shown; a non-empty output gets e
   appended. Unchanged picture → empty output.

---

## Part 5 — WebPage (off-screen WebKit)

### 5.1 Window and setup
- A borderless window at (−30000, −30000) of the given size that cannot become key or main but
  reports itself key, main and visible; content = a WKWebView with the default persistent
  website data store and the light (Aqua) appearance. Ordered front regardless; view first
  responder; a did-become-key notification posted for it.
- A process-wide local monitor for key down/up swallows any event whose window number belongs
  to a page window (keys WebKit hands back never reach menus or other windows).
- Observes title, URL, estimated progress, can-go-back/forward → onTitle (title or ""),
  onAddress (absolute URL or ""), onProgress, onHistory(back, forward).
- User scripts (re-installed whenever fonts change): selectMenus at document start in all
  frames; font mode script at document end in all frames followed by a call setting the
  current mode. Both run in the default content world.
- close(): drop observers; answer a pending file request with nil; stop loading; remove
  delegates; forget the window number; order out; remove the content view.
- resize: content size and view frame.

### 5.2 Addresses
address(typed): trim whitespace/newlines; empty → nil. Contains "://" or starts "about:" or
"data:" → URL as is. Contains a space or no "." → https://duckduckgo.com/lite/ with query item
q = text (percent-encoded, spaces as %20). Else "https://" + text. go(to:) loads it (nil → no-op).

### 5.3 Snapshot
Only one at a time (else completion(nil)). WebKit snapshot with width = page width; draw into a
width × height RGBX device-RGB bitmap filled white first, high interpolation, image scaled to
the full rectangle; return the bytes, or nil on failure.

### 5.4 Scrolling
"Scroller" (page script): an open select list longer than its box; else the document scrolling
element if scrollable (scrollHeight > clientHeight + 1); else the nearest scrollable (overflow-y
auto/scroll) ancestor of the element at the view centre; else the root.
- scrollMetrics: [scrollTop, scrollHeight, clientHeight] of the scroller, or nil.
- scroll(kind, value): 0 → by value × 40 px; 1 → by value × max(40, clientHeight − 40); 2 → to
  (scrollHeight − clientHeight) × value / 65535; instant.
- scroll(dx, dy, x, y): a two-wheel pixel scroll-wheel event, wheel1 = −dy, wheel2 = −dx,
  located at the window origin + (x, y) in flipped global coordinates (top of the first
  screen), delivered to the view.

### 5.5 Mouse and keys
- mouse(kind 0–3, x, y, clicks): event types moved, left down, left up, left dragged at (x,
  height − y), click count max(1, clicks), pressure 0 for up else 1, increasing event numbers.
  Move and drag are both delivered as mouseDragged; others ignored.
- key: flags → shift, control, option, command.
  - Symbol set: $AC/$AD/$AE/$AF = left/up/right/down arrow function keys, key codes
    123/126/124/125, adding function and numeric-pad flags; other symbols ignored. With no
    modifier flags: only on key down, run a page script — if the focused element is editable
    (contentEditable, INPUT, TEXTAREA, SELECT) return true, else scroll the scroller by 40 px
    in that direction instantly and return false; if true, send arrow down and up events. Key
    up is ignored. With modifiers: send the event as is.
  - ASCII: 13, 3 → Return (code 36); 127, 8 → Delete $7F (51); 9 → Tab (48); 25 → $19 back-tab
    (48); 27 → Escape (53); 32–126 → that character (code $FF); others ignored.
  - Events: key down/up with characters = text, ignoring modifiers = lowercased text, not
    repeat, sent to the view.

### 5.6 Fonts mode (N) **[compat]**
A page script defines a global setter. Enabled: every element (except the injected style) gets
a data attribute "sans", "serif" or "mono" from its computed font family (mono for monospace/
courier/menlo/monaco/consolas/ohlfs; sans for sans/arial/helvetica/system/roboto/inter; serif
for serif/times/georgia/palatino/baskerville; else sans), or none for icon fonts (icon/awesome/
symbol/dingbat/material) or text with private-use characters; a style sheet maps them to
Helvetica / Times / Courier with font smoothing off; a mutation observer re-applies 50 ms after
changes. Disabled: remove the sheet and attributes. The setting is posted to child frames and
child frames ask their parent on load. setNextFonts re-installs scripts, evaluates the setter
(defining it first if missing) and reports status "NeXT fonts applied." / "Mac fonts
restored." or "Could not change fonts. Reload the page and try again." (only if still current).

### 5.7 Select menus script **[compat]**
Native pop-up menus are replaced for single, enabled, non-multiple selects with size ≤ 1: a
left mouse press opens (or, on the open select, closes) a fixed-position list below the
control, or above when there is more room there (minimum 40 px, scrolls if longer, at least
the control's width, kept on screen, current option centred), showing group labels bold and
disabled options grey; hover highlights usable rows; releasing on a usable row chooses it
(firing input and change only if the index changes) and the subsequent click is swallowed.
Up/down arrows choose the prior/next usable option (re-showing an open list), space
toggles, Return/Escape close; these keys' default actions (and matching keypress) are
suppressed. Blur of the select, scrolling elsewhere, or resize closes it.

### 5.8 Files and navigation
- Open panel: a prior request gets nil; without a file-request handler answer nil; else
  remember the completion and call onFileRequest.
- provideFile(name, data): only with a pending request (cleared). nil data → nil. Else write to
  a new temporary folder "MacXT-upload-UUID" using the last path component of the name ("file"
  if empty) and answer with that URL; on error nil.
- Responses WebKit cannot show become downloads, saved in "MacXT-download-UUID/" + suggested
  name ("download" if empty), status "Downloading NAME…"; on finish read the file, onDownload
  (name, data), delete the folder; on failure delete the folder and status "Download failed:
  MESSAGE".
- Links wanting a new window load in this view. Navigation failure → status = error
  description; provisional failure likewise unless cancelled (NSURLErrorCancelled or code
  102). Finished navigation → empty status.

---

## Part 6 — Test files

| Test | Behaviour pinned |
|---|---|
| `webFramesAreConvertedToTheMachinesPixels` | 0/85/170/255 grays → bytes $05 $AF per row; flat 128 gray dithers to 16 pixels each of levels 1 and 2, identically every time; colour R/G/B/white → F0 0F 0F 0F 00 FF FF FF; trueColor copies with alpha $FF; color256 → E0 1C 03 FF; thousands → F800 07E0 001F FFFF; rowBytes per depth. |
| `webRunLengthCodingRoundTrips` | Units 1, 2, 8 decode back and shrink; empty → empty; [5,6] unit 2 → [0,5,6]; 129 repeats of a 2-byte unit → [255,3,3]. |
| `webFramesSendOnlyWhatChanged` (all depths, 96×70) | First picture: bands y 0 (48 rows) and 48 (22 rows), full width, small for flat white; same picture → empty; one pixel at (70,40) → one rectangle x 70 (gray 68, width 4) width 1, height 1; changes across a band → one 64×32 rectangle at (32,0); invalidate resends everything. |
| `webScrolledPagesMoveWhatIsShown` (all depths, 64×70) | Scroll 10 → "c 00 0A" + only rows 60–69; scroll −3 → "c FF FD" + rows 0–2; a wrong scroll guess sends rectangles only (no c). |
| `webLowerColorModesReduceScrollingPayload` | 256×96 noisy page scrolled 13 rows: c + exactly 13 new rows; color256 less than a third of trueColor, color and thousands less than two thirds. |
| `webMessagesAreTakenWhenComplete` | messageLength per letter; U needs its length; P with a 3-byte name and size 65,536 → 65,546; P with size $FFFFFFFF → 7; "z" and "G" → 0. |
| `webAddressesComeFromWhatIsTyped` | example.com → https; trimmed full URL kept; "next computer" and "nextstep" → DuckDuckGo Lite query; about:blank kept; blank → nil. |
| `webTextSmoothingIsTakenAwayInPart` | Black/128/white row: middle 128 at 100, 129 at 99, 191 at 50, 255 at 0; ends unchanged. |
| `webConversionsMatchThePerPixelReference` | For sizes 1×1 to 130×33, every depth and dither offsets 0–3 and 17, conversion equals a per-pixel reference; sharpening at smoothing 0, 1, 50, 99, 100 equals a nine-pixel reference. |
| `webRunLengthMatchesTheReference` | Lengths 0–4,099, alphabets 1–256, units 1, 2, 4, 8, slices starting at 0 and 1: output equals a slice-comparing reference. |
| `webEncoderBenchmark` | Opt-in (`MACXT_WEB_BENCHMARK=1`): four 1120 × 832 pages. Reference (release, same checksum): conversion gray/256/4,096/thousands/true colour 7.4/9.2/10.1/10.3/8.5 → 7.1/7.4/8.0/8.2/2.4 ms; sharpening 114 → 39 ms; run-length 126 → 52 ms; update 64 → 37 ms. |
| `publicServiceRegistration` | The service registers on a UserNetwork at port 3333. |

## Part 7 — Not modelled
The guest-side WebBrowser application; audio/video playback fidelity beyond still snapshots;
multiple Mac windows per connection; right mouse button; IME/Unicode keyboard input beyond
ASCII; drag and drop; printing; TLS/certificate prompts (WebKit defaults apply).
