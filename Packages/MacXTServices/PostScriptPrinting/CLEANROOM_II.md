# PostScriptPrinting — Clean Room II specification

| | |
|---|---|
| Module | `PostScriptPrinting` (target in `Packages/MacXTServices/Package.swift`, sources in `PostScriptPrinting/Sources/PostScriptPrinting/`, depends on `UserModeNetwork`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the protocol facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word (including the internal names listed there, which
   the package tests reach through `@testable import`). How state is stored, what private
   helpers exist, how the file is organised, and what things are called inside it are yours
   to choose. Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests and the app build
   must agree.
4. Items marked **[compat]** are emulator policy, not part of RFC 1179 or of the JetDirect
   convention. Reproduce them.

## 2. What the component is

The guest (NeXTSTEP or OPENSTEP) can print to a network printer. MacXT offers two print
servers on the private user-mode network's gateway address and forwards what they receive,
byte for byte, to one CUPS queue on the Mac (`HP_Color_Laser_PS`) with `lp -o raw`. Only
PostScript is accepted; nothing is converted.

**LPD (RFC 1179), TCP port 515.** A client connects and sends a one-line command: a command
byte, the queue name, optional operands, LF. Code 01 asks the server to print waiting jobs,
02 opens a "receive job" exchange, 03 and 04 ask for a short or long queue state, 05 removes
jobs. Inside a receive-job exchange the client sends subcommand lines: 01 aborts the job, 02
announces a control file (`02<count> <name>LF`), 03 announces a data file; after each
announcement the server answers one byte (0 = acknowledged, anything else = refused), the
client sends exactly `<count>` bytes followed by one 0 byte, and the server answers again.
The control file is text, one entry per LF-terminated line, its first character the entry
type: `H` host, `P` user, `J` job title, `N` source name, and lowercase letters that print a
named data file in a format (`f` formatted text, `l` raw with control characters, `o`
PostScript, among others); one such line is one copy. The order of the two files is free.

**JetDirect ("raw" printing), TCP port 9100.** The client simply streams the document; HP
printers treat Control‑D (04) as an end-of-job marker and answer it with 04.

Both servers are `GuestService`s (from UserModeNetwork): the network calls `opened(send:close:)`
when the guest connects, `received(_:)` with the guest's bytes in order, `drained()` when the
guest has acknowledged everything, and `closed()` when the connection ends. `send` queues bytes
to the guest; `close` ends the connection after queued bytes are delivered.

## 3. Public interface (fixed)

```swift
import Foundation
import UserModeNetwork

public final class PostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 515
    public convenience init()                      // submits to the host printer (4.4)
    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    public func received(_ data: Data)
    public func drained()
    public func closed()

    // Internal, used by the tests through @testable import:
    static let printer = "HP_Color_Laser_PS"
    static let maximumJobBytes = 33_554_432
    typealias Submit = @Sendable (PostScriptJob, @escaping @Sendable (Bool) -> Void) -> Void
    init(submit: @escaping Submit)
}

public final class RawPostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 9100
    public convenience init()                      // submits to the host printer (4.4)
    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    public func received(_ data: Data)
    public func drained()
    public func closed()

    // Internal, used by the tests through @testable import:
    init(submit: @escaping PostScriptPrintService.Submit)
}

// Internal, used by the tests through @testable import:
struct PostScriptJob: Sendable {
    let data: Data
    let title: String
    let copies: Int
    // memberwise init(data:title:copies:)
}

enum HostPostScriptPrinter {
    static func arguments(file: URL, job: PostScriptJob) -> [String]
    static func submit(_ job: PostScriptJob, completion: @escaping @Sendable (Bool) -> Void)
}
```

A `Submit` closure receives a job and must eventually call its completion with true
(accepted by the host) or false. It may call the completion on any thread, synchronously or
later.

## 4. Behaviour

Notation: "ack" sends the single byte 00 to the guest, "nak" the single byte 01. "Finish with
X" means: if the connection is not already finished, mark it finished, send X (if any), call
`close`, discard every buffer and file, forget `send`/`close`, and give back the receive slot
if this connection holds one. A finished connection ignores everything it receives.

Each service object does all its work on its own serial queue, so the public methods may be
called from any thread; `opened`, `received` and `closed` complete their work before
returning.

### 4.1 LPD: connection life

- **Receive slots.** At most four LPD connections in the whole process may be inside a
  receive-job exchange at once. A slot is taken when a 02 command is accepted and returned
  when that connection finishes, is closed by the guest, or is deallocated. **[compat]**
- **Abandonment.** 120 seconds after `opened`, a connection that has not finished is finished
  with nak — whatever phase it is in, including waiting for the host to accept a submitted
  job. **[compat]**
- `closed()` marks the connection finished without sending anything or calling `close`, and
  discards everything. A job already handed to the submitter stays submitted; when its
  completion arrives later nothing is sent.
- `drained()` does nothing.

### 4.2 LPD: reading lines and files

Bytes are consumed in order across any fragmentation (a message split at any byte, or many
messages in one call, behave the same).

- Outside a file body, bytes accumulate into a line until LF (the LF is not part of the line).
  If a byte other than LF arrives when the line already holds 1,024 bytes, finish with nak.
  **[compat]** A line of exactly 1,024 bytes plus LF is fine.
- Inside a file body, the next `count` bytes are the file. The byte after them must be 00;
  anything else finishes with nak.

Every complete line is checked: an empty line finishes with nak; so does a line whose bytes
after the first include one ≥ $80. The first byte is the code, the rest (decoded as text) the
operand text.

### 4.3 LPD: commands and subcommands

**First line (command).** The operand text is split into fields on spaces and tabs, runs of
separators counting as one. The first field must be `lp`, `ps` or `HP_Color_Laser_PS`
**[compat]**, else finish with nak. Then by code:

| Code | Action |
|---|---|
| 01 | finish with ack |
| 02 | requires exactly one field and a free receive slot, else finish with nak; take the slot, ack, and move to the receive-job phase |
| 03, 04 | send the text `MacXT forwards PostScript to HP_Color_Laser_PS. Check the macOS print queue for job status.` followed by LF, then finish with no reply byte |
| other (05 included) | finish with nak |

**Receive-job phase (subcommands).**

- `01` with empty operand text (abort): forget any control file and data file received so far
  (the slot is kept); ack. `01` with any operand text finishes with nak.
- `02` (control file) or `03` (data file): the operand text must be exactly two fields split
  on single spaces (an empty field counts, so two spaces fail): COUNT and NAME.
  - COUNT: one or more ASCII digits (leading zeros allowed), a value that fits an `Int`, at
    least 1, and at most 65,536 for a control file or 33,554,432 for a data file.
    **[compat]**
  - NAME: 1–255 bytes, each one of `0-9 A-Z a-z - . _`, and not `.` or `..`.
  - A file of the same kind must not already be held.
  Any failure finishes with nak. Otherwise ack and read the body (4.2).
- Any other code finishes with nak.

**When a file body has been read** (and its terminating 00 seen):
- a control file is stored as is;
- a data file must start with `%!`, or with 04 followed by `%!`; otherwise finish with nak. It
  is stored, unchanged (a leading 04 stays), together with its NAME.
- If both files are now held, the job is completed (below) and no ack is sent yet; otherwise
  ack.

**Completing a job.** All of these must hold, else finish with nak:
1. The control file ends with LF and contains no byte ≥ $80.
2. Splitting it at LF and ignoring empty pieces, every line contains only bytes 32–126.
3. Read line by line, by its first character: `H` with non-empty text after it means a host
   was given; `P` likewise a user; `J` sets the title to the first 99 characters of the text
   after it (the last `J` wins); any lowercase letter must be `f`, `l` or `o` and the rest of
   the line must equal the data file's NAME, and each such line adds one copy; every other
   line is ignored and never interpreted. **[compat]**
4. A host and a user were given, and the copy count is 1–99.

Then both files are forgotten, the connection waits for the host, and the submitter receives a
job: the data file bytes exactly as received, the title (default `NeXT PostScript`), and the
copy count. When the submitter's completion arrives (on the service's queue), and the
connection is still waiting for it, finish with ack if accepted, nak if not. So the final file
of a job is answered only once the Mac's print system has the job.

### 4.4 Host submission

`HostPostScriptPrinter.arguments(file:job:)` is exactly
`["-h", "localhost", "-d", "HP_Color_Laser_PS", "-o", "raw", "-o", "job-sheets=none", "-n",
<copies in decimal>, "-t", <title>, "--", <file path>]`. The title is one argument however it
is spelled; no shell is ever involved.

`submit(_:completion:)`: at most four submissions run at once in the process; when all four
are busy, the completion is called at once with false. **[compat]** Otherwise, on a background
utility-priority queue:
1. create a new directory `MacXT-print-<UUID>` in the temporary directory with permissions
   0700 (parents are not created), write the data to `job.ps` in it;
2. run `/usr/bin/lp` with those arguments, standard input from the null device, standard
   output and error inherited;
3. wait up to 30 seconds. If it has not ended: terminate it, wait up to 2 more seconds, then
   SIGKILL it and wait; log `MacXT PostScript submission timed out; check the host queue
   before retrying`; completion false. **[compat]**
4. If it ended normally with status 0, completion true; otherwise log
   `MacXT PostScript submission failed: <status>` and completion false;
5. any thrown error is logged (`MacXT PostScript submission failed: <error>`) and gives false.
The directory is removed afterwards in every case, and the slot is released after the
completion has been called.

`PostScriptPrintService()` and `RawPostScriptPrintService()` use this submitter.

### 4.5 JetDirect

The service keeps a job buffer and a "failed" flag.

- `received(data)`: ignored once failed. If the buffer plus `data` would be more than
  33,554,432 bytes, the connection fails: the buffer is dropped and `close` is called, with no
  reply (exactly 33,554,432 is allowed). **[compat]** Otherwise append; if the buffer now ends
  with 04, *flush*, and if the flush submitted a job, send the single byte 04.
- *Flush*: take the whole buffer (it becomes empty either way); strip every leading and every
  trailing 04 byte; if what remains starts with `%!`, submit it with title `NeXT PostScript`
  and 1 copy (the completion's answer is ignored) and report success; otherwise log
  `MacXT JetDirect: discarded <n> bytes that are not PostScript` (only when n > 0) and report
  failure. A buffer of nothing but 04 bytes is no job and logs nothing.
- `closed()`: unless failed, flush (no reply is possible); then the connection counts as
  failed and `send`/`close` are forgotten.
- `opened` stores `send` and `close`; `drained()` does nothing. There is no idle timeout and
  no slot limit for receiving.

## 5. How MacXT uses it

`EmulatorSession` registers both services on the session's `UserNetwork`:
`gateway.addService(port: PostScriptPrintService.port) { PostScriptPrintService() }` and
`gateway.addService(port: RawPostScriptPrintService.port) { RawPostScriptPrintService() }`.
Each guest TCP connection to 10.0.2.2:515 or :9100 gets a fresh service object. The guest is
configured (see the package README) to print to remote host 10.0.2.2, queue `lp`. No app test
reaches into the module; the package tests use the internal `init(submit:)`,
`PostScriptJob`, `printer`, `maximumJobBytes` and `HostPostScriptPrinter.arguments`.

## 6. Test vectors

All verified against the checkpoint build with a recording submitter. Replies are hex bytes
sent to the guest; "closes" counts calls of `close`. `C(n,name)` is the line
`02 "<n> <name>" 0A`, `D(n,name)` the same with 03; each body is followed by a 00 byte.
PS = `%!PS\nshowpage\n` (14 bytes).

| # | Guest sends | Expected |
|---|---|---|
| 1 | `02 "lp" 0A`, `D(14,dfA001next)` PS, `C(..,cfA001next)` with `Hnext\nPme\nJTitle here\nldfA001next\n`; submitter accepts | replies `00 00 00 00`, job (14 bytes, title "Title here", 1 copy), then `00`; closes 1 |
| 2 | `03 "lp" 0A` | the status text + `0A`, no reply byte; closes 1 |
| 3 | `01 "ps" 0A` | `00`; closes 1 |
| 4 | `02 "queue" 0A`; `02 "lp extra" 0A`; a lone `0A`; `02 6C 70 C3 0A` | each: `01`, closes 1 |
| 5 | `02 "HP_Color_Laser_PS" 0A`; `02 "lp" 09 0A` | each: `00`, still open |
| 6 | `02 "lp" 0A`, `03 "0 dfA" 0A` | `00 01`; closes 1 |
| 7 | `02 "lp" 0A`, `D(5,dfA)` `hello` | `00 00 01` (data not PostScript) |
| 8 | `02 "lp" 0A`, `D(15,dfA)` `04`+PS, control `Hh\nPu\nfdfA\nodfA\nodfA\n` | `00 00 00 00`; job of 15 bytes starting `04`, title "NeXT PostScript", 3 copies |
| 9 | `02 "lp" 0A`, control first: `Hh\nPu\nJfirst\nJ`+120×`x`+`\nNname\nXstuff\n5\n\nfdfA\n`, then data PS | `00 00 00 00`; title = 99×`x`, 1 copy |
| 10 | `02 "lp" 0A`, data PS, `01 0A` (abort), then control `Hh\nPu\nfdfA\n` | `00 00 00 00 00 00`, no job, still open |
| 11 | as 10 without the abort but control `Hh\nPu\nfdfA` (no final LF) | `00 00 00 00 01`; closes 1 |
| 12 | valid job, submitter refuses | `00 00 00 00`, job submitted, then `01`; closes 1 |
| 13 | control `Hh\nPu\nfother\n`; control `H\nPu\nfdfA\n`; control `Hh\nPu\npdfA\n` | each: `00 00 00 00 01`, no job |
| 14 | `02 "lp" 0A` then `02` + 1,024 × `1` with no LF | `00 01` (the 1,025th line byte) |
| 15 | `02 "lp" 0A`, `01 "x" 0A` | `00 01` |
| 16 | `02 "lp" 0A`, `D(14,a/b)` | `00 01` |
| 17 | `02 "lp" 0A`, `03 "0002 f" 0A`, `%!` `00` | `00 00 00` (leading zeros accepted; job still incomplete) |
| 18 | five connections each send `02 "lp" 0A`; then the first is closed and a sixth sends it | `00`, `00`, `00`, `00`, `01`; sixth: `00` |
| 19 | JetDirect: `04 04` PS `04 04` in one piece | one job: 14 bytes from `%` to `0A`, title "NeXT PostScript", 1 copy; reply `04` |
| 20 | JetDirect: PS `04`, then PS, then guest closes | two jobs, one reply `04` |
| 21 | JetDirect: `text` `04` | no job, no reply, connection stays open, log line |
| 22 | JetDirect: 33,554,432 zero bytes, then 1 more byte | no job, no reply, `close` called once |
| 23 | JetDirect: PS, then 33,554,418 more bytes, then close | one job of exactly 33,554,432 bytes |
| 24 | `arguments(file: /tmp/d/job.ps, job: (title "A b", copies 3))` | `-h localhost -d HP_Color_Laser_PS -o raw -o job-sheets=none -n 3 -t "A b" -- /tmp/d/job.ps` (14 elements) |

## 7. Not modelled

LPD queue listing beyond the fixed status text, job removal (05), banner pages, any format
other than PostScript, conversion of any kind, status read back from the Mac's queue, and the
NeXT printer hardware itself (that is `NeXTPrinterInterface`).
