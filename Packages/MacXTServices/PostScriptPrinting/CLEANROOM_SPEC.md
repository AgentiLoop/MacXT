# PostScriptPrinting — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTServices/PostScriptPrinting/` (library product
`PostScriptPrinting`): two guest-network print services that accept PostScript jobs from the
emulated machine on the private user-mode network gateway and hand them, unchanged, to the
host's CUPS queue `HP_Color_Laser_PS` with `/usr/bin/lp -o raw`. An RFC 1179 (LPD) receive-job
subset on port 515 and an HP JetDirect raw socket on port 9100.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/PostScriptPrinting/PostScriptPrinting.swift`,
`README.md` and the test file (MacXT HEAD cfb55bb), plus the `GuestService` protocol in the
UserModeNetwork package. This is a network printer, not emulation of NeXT printer hardware.
Limits (sizes, slots, timeouts) and the accepted LPD subset are policy, marked **[compat]**
where they shape guest-visible behaviour.

Notation: LPD codes are the first byte of a line ending in LF (10). "ack" = send one byte 0;
"nak" = send one byte 1.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `PostScriptPrinting` and test target `PostScriptPrintingTests` of `Packages/MacXTServices/Package.swift` (tools 6.0, macOS 14+). Depends on `UserModeNetwork`. |
| `README.md` | 69 | User documentation: guest printer setup (remote host 10.0.2.2, queue `lp`, LPD/515), host queue requirement. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/PostScriptPrinting/PostScriptPrinting.swift` | 299 | `PostScriptJob` (internal), `PostScriptPrintService` (LPD), `RawPostScriptPrintService` (JetDirect), `HostPostScriptPrinter` (internal, runs `lp`). |
| `Tests/PostScriptPrintingTests/PostScriptPrintingTests.swift` | 207 | Swift Testing, using `@testable` access to the internal submit hook; see Part 4. |

`GuestService` (UserModeNetwork, class-bound protocol): `opened(send:close:)` (send queues bytes
for the guest, close ends the connection after delivery; both callable from any thread),
`received(_ data:)` (guest bytes in order), `drained()`, `closed()` (guest closed or gone).

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `struct PostScriptJob: Sendable` (internal) | `data: Data`, `title: String`, `copies: Int`. |
| `public final class PostScriptPrintService: GuestService, @unchecked Sendable` | One LPD connection. |
| `static let port: UInt16 = 515` | |
| `static let printer = "HP_Color_Laser_PS"` (internal) | Host queue name. |
| `static let maximumJobBytes = 33_554_432` (internal) | 32 MiB. |
| `typealias Submit = @Sendable (PostScriptJob, @escaping @Sendable (Bool) -> Void) -> Void` (internal) | Hands a job on; calls back with accepted or not. |
| `public convenience init()` | Uses the host submitter (3.4). |
| `init(submit: Submit)` (internal) | Test hook. |
| `opened`, `received`, `drained` (no-op), `closed` | 3.1–3.2. |
| `public final class RawPostScriptPrintService: GuestService, @unchecked Sendable` | One JetDirect connection. `static let port: UInt16 = 9100`; `public convenience init()`; internal `init(submit:)`. 3.3. |
| `enum HostPostScriptPrinter` (internal) | `static func arguments(file: URL, job:) -> [String]`; `static func submit(_ job:, completion:)`. 3.4. |

Each service object serialises all its work on its own serial queue.

---

## Part 3 — Detailed behaviour

### 3.1 LPD service — connection and line handling

State: command → header → body ↔ header → submitting → finished. Also: line buffer, body
buffer, bytes remaining, which file kind the body is (control or data), filename, received
control file, received data file and its name, slot ownership.

- A process-wide pool of 4 job slots (non-blocking semaphore) bounds concurrent receive-jobs.
  **[compat]**
- opened(send, close): store them. Schedule a check 120 s later: if the connection is not
  finished by then, finish with nak (abandoned transfer, including no command at all).
  **[compat]**
- received(data): process bytes in order:
  - submitting or finished: ignore the rest of the data.
  - command or header: LF ends a line → handle it (3.2). Any other byte: if the line already
    holds 1,024 bytes → finish with nak; else append.
  - body with bytes remaining: take as many as available (up to remaining).
  - body with none remaining: the next byte is the file terminator; ≠ 0 → finish with nak.
    Control file: store it. Data file: must begin with "%!" or with $04 then "%!", else finish
    with nak; store it and its filename. Back to header state. If both files are now present
    → complete the job (3.2.3, no ack yet); else ack.
- finish(result?): once only. state := finished; if a result was given send ack (success) or
  nak (failure); call close; clear buffers/files, drop send/close, release the slot if owned.
- closed(): state := finished; clear (no reply, no close call). A job already handed to the
  submitter stays submitted; its later callback finds the connection finished and does
  nothing.
- Deallocation releases an owned slot.

### 3.2 LPD service — commands

#### 3.2.1 Command state (first line)
Line = code byte + text; text must be ASCII, else nak-finish. Fields = text split on spaces
and tabs (empty fields dropped). The first field must be "lp", "ps" or "HP_Color_Laser_PS",
else nak-finish.
- 1 (print waiting jobs): finish with ack.
- 2 (receive job): exactly one field and a free slot, else nak-finish. Take the slot; state
  header; ack.
- 3, 4 (queue state short/long): send the text "MacXT forwards PostScript to
  HP_Color_Laser_PS. Check the macOS print queue for job status." followed by LF, then finish
  with no result byte.
- other: nak-finish.

#### 3.2.2 Header state (receive-job subcommands)
Text must be ASCII else nak-finish.
- Code 1 with empty text (abort job): drop any received control/data file; ack.
- Code 2 (control file) or 3 (data file) with text "COUNT NAME": split on single spaces
  keeping empty fields — exactly two fields; COUNT non-empty, only digits 0–9, parses as an
  integer, > 0 and ≤ 65,536 (control) or ≤ 33,554,432 (data); NAME valid (1–255 characters,
  only 0–9 A–Z a–z '-' '.' '_', not "." or ".."); no file of that kind received yet. Then:
  remember kind and name, remaining := COUNT, empty body, state body, ack.
- Anything else: nak-finish.

#### 3.2.3 Completing a job
1. The control file must end with LF and be ASCII, else nak-finish.
2. Defaults: copies 0, title "NeXT PostScript", host and user not seen.
3. For each non-empty LF-separated line: every byte must be 32–126, else nak-finish. By first
   character: 'H' → host seen if the rest is non-empty; 'P' → user seen likewise; 'J' → title
   := first 99 characters of the rest; a lowercase letter → must be 'f', 'l' or 'o' and the
   rest must equal the data file's name, else nak-finish; each such line adds one copy.
   Everything else is ignored (never interpreted as paths, options or commands).
4. Require host, user and 1 ≤ copies ≤ 99, else nak-finish.
5. state := submitting; drop the stored files; submit PostScriptJob(data file bytes exactly as
   received — including a leading $04 —, title, copies). When the submitter calls back, on the
   service's queue: if still submitting, finish with ack (accepted) or nak (refused). The last
   file's ack is thus delayed until the host accepts the job.

### 3.3 JetDirect service (port 9100)

State: job buffer, failed flag, send/close.
- received(data): ignored once failed. If buffer + data would exceed 33,554,432 bytes: failed,
  drop the buffer, call close. Else append; if the buffer's last byte is $04 (Control-D) and
  flush succeeds, send one byte $04.
- flush: take the buffer (clearing it); strip all leading and trailing $04 bytes; if the rest
  doesn't start with "%!": log "MacXT JetDirect: discarded N bytes that are not PostScript"
  when non-empty, return false. Else submit (title "NeXT PostScript", copies 1, result
  ignored) and return true.
- closed(): if not failed, flush; then failed := true; drop send/close.
- opened stores send/close; drained does nothing.

### 3.4 Host submitter

- arguments(file, job) = ["-h", "localhost", "-d", "HP_Color_Laser_PS", "-o", "raw", "-o",
  "job-sheets=none", "-n", copies as decimal, "-t", title, "--", file path]. Title is a
  single argument; no shell is ever used.
- submit(job, completion): a second process-wide pool of 4 slots (non-blocking); none free →
  completion(false). Otherwise on a background utility queue (slot released at the end):
  1. Create a new directory "MacXT-print-" + UUID in the temporary directory with mode 0700
     (no intermediate directories); it is removed afterwards.
  2. Write the data to "job.ps" inside it.
  3. Run /usr/bin/lp with those arguments, stdin from the null device, stdout/stderr
     inherited (CUPS job ids reach the app log).
  4. Wait up to 30 s. On timeout: terminate; wait 2 s more; if still running, SIGKILL and wait
     for exit; log "MacXT PostScript submission timed out; check the host queue before
     retrying"; completion(false).
  5. Exited: accepted = normal exit with status 0; if not, log "MacXT PostScript submission
     failed: STATUS". completion(accepted).
  6. Any thrown error: log it; completion(false).

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `fragmentedAndCoalescedJobs` (control first or data first; byte-by-byte or whole) | Four acks before submission, exact data and title "Color test", copies 1; acceptance sends a fifth ack and closes; further data after finishing submits nothing. |
| `submissionFailureRejectsFinalFile` | A refused submission ends with nak. |
| `truncatedJobsNeverSubmit` | Every prefix of a transfer followed by close submits nothing. |
| `rejectsBadCommandsSizesAndPaths` | Zero, negative, too large, overflowing counts; path-like or extra-field names; unknown subcommand; 1,025-byte line → nak. Unknown queue, unknown command, extra field → single nak. |
| `rejectsInvalidContentsAndReferences` | Missing H/P, references to other files, unknown format letter, missing final LF, control characters, 100 copies, PDF/text data, non-zero terminator → nak, nothing submitted. |
| `duplicateFilesAndAbort` | A second data file naks; an abort subcommand discards the data file so the job never completes. |
| `copiesAndBSDFormats` | 'f', 'l', 'o' lines each count a copy; a leading $04 is kept in the data. |
| `disconnectDoesNotResubmitOrReply` | Closing during submission: no reply after acceptance, one submission. |
| `boundsConcurrentTransfersAndReleasesSlots` | Five concurrent receive-jobs: four ack, the fifth naks; closing frees the slots. |
| `hostArgumentsKeepPSRawAndDoNotInterpretTitle` | Exact `lp` argument list with a hostile title passed verbatim. |
| `jetDirectRawSubmitsOnControlDAndOnClose` | Ctrl-D-delimited job split over two reads submits once and replies $04; the remainder submits on close; non-PostScript is discarded. |

## Part 5 — Not modelled
LPD queue listing, job removal (code 5), banner pages, text/other formats (only PostScript is
accepted), PDF conversion, NeXT printer hardware (see NeXTPrinterInterface), status read-back
from the host queue.
