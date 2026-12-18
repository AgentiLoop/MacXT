# SystemInfoHost — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/SystemInfoHost/` (library product
`SystemInfoHost`): the Mac's side of the guest program System Info — two services on the
guest's gateway. One sends a report about the machine; the other puts a report on the Mac's
clipboard and tells the guest the Mac's time. The module sends and receives text; the
report about the machine is built by the application (`SystemInfoReport`, MacXTCore;
specified in the repository's top-level `CLEANROOM_SPEC.md`, 3.10).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the two source files and `SystemInfoHostTests.swift` (MacXT e66237c),
the application's extension that makes the services, and the guest program's requests
(`Guest/SystemInfo/SystemInfo.m`).
Manual: none. Both services, their port numbers and every word of the protocol are MacXT's
own; this document is their definition, and the guest program is written against it.
What a replacement must reproduce because the guest program relies on it is marked
**[compat]**. For the clipboard service this document replaces the older text in the
top-level specification's 3.10, which describes a grammar without a guest report.

Notation: LF is the byte 10. Text is UTF-8.

---

## Part 1 — File inventory

| File | Lines | Responsibility | Specified in |
|---|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `SystemInfoHost` and test target `SystemInfoHostTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on `UserModeNetwork` (package `MacXTServices`), Foundation and AppKit. | — |
| `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | MIT licence; where the code came from. | — |
| `Sources/SystemInfoHost/SystemInfoServices.swift` | 90 | `SystemInfoService`, `SystemInfoClipboardService`. | 2.1, 2.2, 3.1, 3.3 |
| `Sources/SystemInfoHost/ClipboardRequest.swift` | 82 | `ClipboardRequest` and its `Parser`: the requests of port 3335. | 2.3, 3.2 |
| `Tests/SystemInfoHostTests/SystemInfoHostTests.swift` | 61 | Swift Testing; see Part 4. | — |

## Part 2 — Public interface (must match exactly)

Both services conform to `GuestService` (`UserModeNetwork`): `opened(send:close:)` when the
guest connects, `received(_:)` for its bytes in order, `drained()`, `closed()`. One object
serves one connection.

### 2.1 `public final class SystemInfoService: GuestService`

| Member | Behaviour |
|---|---|
| `public static let port: UInt16 = 3334` | **[compat]** |
| `public init(text: String)` | The report to send. |
| `opened`, `received`, `drained`, `closed` | 3.1. |

### 2.2 `public final class SystemInfoClipboardService: GuestService`

| Member | Behaviour |
|---|---|
| `public static let port: UInt16 = 3335` | **[compat]** |
| `public init(text: String, copy: @escaping @MainActor @Sendable (String) -> Bool = …)` | `text`: the Mac's report. `copy`: puts a text on the clipboard and answers whether it did; by default it clears the general pasteboard and sets the text as its string. |
| `opened`, `received`, `drained`, `closed` | 3.3. |

### 2.3 `public enum ClipboardRequest: Equatable, Sendable`

Cases `time`, `copyHostReport`, `copyGuestReport(String)`.

| Member | Behaviour |
|---|---|
| `public static let maximumReport = 8192` | The most bytes a guest report may have. |
| `public enum Progress: Equatable, Sendable` | `incomplete`, `complete(ClipboardRequest)`, `rejected`. |
| `public struct Parser: Sendable` | `public init()`; `public private(set) var progress` (`incomplete` at first); `@discardableResult public mutating func feed(_ data: Data) -> Progress` (3.2). |

Internal: the longest command without a report, 15 bytes; the first line every guest report
must begin with, "MacXT System Info" and LF.

## Part 3 — Detailed behaviour

### 3.1 Port 3334: the report
When the guest connects, the service sends the whole text and closes the connection.
Whatever the guest sends is ignored.

### 3.2 Port 3335: the requests **[compat]**
One request for each connection, in one of three forms:

| Bytes from the guest | Request |
|---|---|
| `TIME` LF | `time` |
| `COPY` LF | `copyHostReport` |
| `COPY ` n LF, then exactly n bytes | `copyGuestReport(those bytes as text)` |

The bytes may arrive in any number of pieces. `feed(data)` takes the next piece and
answers how far the request has come; once it has answered `complete` or `rejected` it
answers the same for ever and looks at nothing more. In order:

1. If the piece has more bytes than 8208 less the bytes already held: `rejected`.
2. The piece is added to the bytes held.
3. While no report is expected yet:
   - No LF among the bytes held: `rejected` if there are more than 15 of them, else
     `incomplete`.
   - The command is the bytes before the first LF; if they are not valid UTF-8: `rejected`.
   - A command that begins `COPY ` (with the space): what follows must be one or more
     decimal digits and nothing else, and their value n must be from 1 to 8192, else
     `rejected`. A report of n bytes is now expected, and the bytes after the LF are its
     beginning.
   - Any other command: bytes after the LF → `rejected`. `TIME` → `complete(time)`. `COPY` →
     `complete(copyHostReport)`. Anything else → `rejected`.
4. With a report of n bytes expected: fewer than n held → `incomplete`. Then the bytes held
   must be exactly n (not more), be valid UTF-8, begin with the line "MacXT System Info" LF
   and contain no zero byte; if so `complete(copyGuestReport(text))`, else `rejected`.

(The limit of 15 applies only while no LF has come; a longer line that arrives whole with
its LF is judged by the rules for its command.)

### 3.3 Port 3335: the service
When the guest connects the service waits for bytes. Each piece goes to a `Parser`:
- `incomplete`: wait for more.
- `rejected`: close the connection; nothing is sent.
- `time`: send `TIME `, the seconds the Mac has been up with nine decimal places, LF; close.
- `copyHostReport`: copy the Mac's report (the `text` the service was made with).
- `copyGuestReport(text)`: copy the guest's text.

To copy: on the main thread call `copy` with the text, send `OK` LF if it answered true and
`ERROR` LF if not, and close. After a request has been answered or rejected, further bytes
are ignored. `closed()` ends the service's interest in the connection: later bytes are
ignored and the two callbacks are let go. `drained()` does nothing.

### 3.4 How the application and the guest use them
The application registers both services on its user-mode gateway when the network is on
and not bridged, each made with the text of `SystemInfoReport` for the machine being
started. The guest program (`Guest/SystemInfo/SystemInfo.m`) reads port 3334 for the Mac's
report, asks port 3335 `TIME` for the Mac's clock (its `hostTime`), and sends `COPY n` with
its finished report when the user copies it; an answer other than `OK` LF makes it say that
the Mac's clipboard was not updated.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `reportServiceSendsTheTextOnceAndCloses` | 3.1; the two port numbers. |
| `clipboardServiceRejectsAnUnknownCommand` | `NOPE` LF: nothing sent, connection closed. |
| `clipboardParserAcceptsTheThreeRequests` | The three forms of 3.2, each in one piece. |
| `clipboardParserAssemblesPieces` | A guest report fed a byte at a time is `incomplete` until its last byte. |
| `clipboardParserRejectsBadInput` | `NOPE`; `TIME` with bytes after it; `COPY 0`, `COPY 8193`, `COPY -1`; a report without the first line; one with a zero byte; 16 bytes without LF; a report one byte longer than announced. A rejected parser stays rejected. |

The application's `Tests/MacXTTests/SystemInfoTests.swift` covers the report's text and the
services as the application makes them.

## Part 5 — Not modelled
More than one request on a connection; a report of more than 8192 bytes; anything but
plain text on the clipboard; the same services on a bridged network.
