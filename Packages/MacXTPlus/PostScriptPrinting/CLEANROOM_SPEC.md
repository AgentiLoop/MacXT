# PostScriptPrinting — Behavioural Specification (written again December 2026)

Subject: the module at `Packages/MacXTPlus/PostScriptPrinting/`: the printer that NeXTSTEP finds on
MacXT's private network, and what becomes of its jobs on the Mac: a printer or a folder of files.
It is a network printer, not NeXT's laser printer (`NeXTPrinterInterface`).

Manual: RFC 1179 (the line printer daemon protocol); Apple's Core Printing and `lp(1)`; Adobe's
Document Structuring Conventions for `%!` and `%%Title:`. Printing on port 9100 is a custom without a
manual. Limits, and which part of the protocol is taken, are MacXT's own (**[compat]**).

The protocol of 3.2 and 3.6 is unchanged from the version this replaces, which its author had
read; 60,000 random connections (16,435 jobs) gave the same replies, jobs and hanging up on both.

## Part 1 — File inventory

| File | Responsibility |
|---|---|
| `PrintJob.swift` | `PrintJob`; `Slots`, a limit that turns away and never waits. |
| `LineDaemonDialogue.swift` | `LineDaemonDialogue`: the protocol as a value, bytes in and actions out (3.2). |
| `PrintServices.swift` | `LinePrinterDaemon` (port 515), `RawPrinterPort` (9100), `UserNetwork.attach`. |
| `GuestPrinter.swift` | `GuestPrinter`: the jobs, one after the other, and what became of them (3.3). |
| `PrintDestination.swift` | `PrintDestination`; `MacPrinter`, the Mac's printers (3.4). |
| `PDFMaker.swift` | `PDFMaker` (Ghostscript, if installed), `Tool` (3.5). |
| `Tests/PostScriptPrintingTests` | Part 4. |

## Part 2 — Public interface

```
public enum PrintDestination: Hashable, Sendable, RawRepresentable, Codable {     // "printer:QUEUE", "folder:PATH"
    case printer(String), folder(URL)
    public static var usual: PrintDestination
    public static let traditionalQueue, usualFolder
}
public struct MacPrinter: Identifiable, Hashable, Sendable {
    public let queue: String, name: String, speaksPostScript: Bool
    public var canPrint: Bool
    public static func all() -> [MacPrinter]
}
public final class GuestPrinter: Sendable {
    public static let announcement: NetworkPrinter
    public init(_ destination: PrintDestination, onFailure: @escaping @Sendable (String) -> Void)
    public var destination: PrintDestination                                       // for the next job
}
public extension UserNetwork { func attach(_ printer: GuestPrinter) }              // before the guest starts
```

## Part 3 — Behaviour

### 3.1 A job
The document, unchanged; a title, "NeXT PostScript" if none; 1 to 99 copies; at most 32 MiB. It is
PostScript if it begins with `%!`, Control-Ds in front left aside. Its *name* on the Mac: the title up
to "  --  " (NeXTSTEP's programs add the folder after that); without a title, `%%Title:` within the
first 4096 bytes.

### 3.2 The line printer daemon
"Yes" is one byte 0, "no" one byte 1; "refuse" is no and hanging up. Lines end in LF, hold at most
1024 bytes and are ASCII after the first byte, else refuse.
- *First line*: a number and words separated by blanks. The first is the queue: `lp`, `ps`, `Mac` or
  `HP_Color_Laser_PS`. 1: yes, hang up. 2, no other word, and fewer than 4 jobs coming in over all
  connections: yes. 3 and 4: the report of 3.3, hang up. Else refuse.
- *Then*: 1 alone: forget what was sent, yes. 2 (control file) and 3 (data file) with "SIZE NAME",
  one blank between: size in digits, 1 to 65,536 or 32 MiB; name of 1 to 255 letters, digits, `-._`,
  not `.` or `..`; not a second file of its kind: yes, and SIZE bytes and a 0 follow. Else refuse.
- *A file* that is not followed by 0 is refused, as is a document that is not PostScript (here one
  Control-D may be in front). Yes, unless both files are there now.
- *Both*: the control file ends in LF; in its lines all bytes are 32 to 126; H and P have text; J is
  the title, 99 characters of it; f, l and o name the data file, each a copy, 1 to 99; no other small
  letter. Else refuse. The job is handed on, and the answer comes when it is known what became of it.
- A guest that has not sent its job 120 s after connecting is refused. After that nothing hurries the
  Mac: told no while the job is still being printed, a guest would send it again.

### 3.3 The printer
At most 4 jobs wait; another is answered no. One after the other each is written to a new folder of
mode 0700 in the Mac's temporary folder, which is removed afterwards, and goes to the destination of
the moment it came. Yes if that worked, else no, a line in the log, and `onFailure`.

*Report*: where jobs go, then the last 10, the newest first, with what became of them; ASCII.

*NeXTSTEP finds it by itself.* `attach` has the network's NetInfo domain hold `/printers/Mac`
(`UserModeNetwork/CLEANROOM_II.md`, 4.12), of type "NeXT Generic Color", a description that NEXTSTEP
3.3 and OPENSTEP 4.2 bring along.

### 3.4 Where jobs go
- *Printer that speaks PostScript* (as macOS says, and `HP_Color_Laser_PS`, which is what MacXT used to
  ask its users to make): `lp -h localhost -d QUEUE -o raw -o job-sheets=none -n COPIES -t TITLE --
  FILE`, 30 s at most. No shell: a title is one argument.
- *Any other printer*: PDF (3.5) by the same command without `-o raw`; without a PDF maker the job
  fails, for the printer would print the program's text.
- *Folder*, made if need be: PDF, or the PostScript itself if there is no PDF maker or it fails. The file
  has the job's name, `/`, `:` and control characters replaced by `-`, no dots in front, at most 80
  characters; a number is added if it is taken. Copies make no difference. Nothing is overwritten.
- *Usual* place, when nobody has chosen: the printer `HP_Color_Laser_PS` if the Mac has it, as before;
  else the folder `Documents/NeXT Prints`. No other printer is used unasked.

### 3.5 PDF
macOS lost its own converter in version 14. Ghostscript is used if it is at `/opt/homebrew/bin/gs`,
`/usr/local/bin/gs` or `/opt/local/bin/gs`; it is the user's own and no part of MacXT. It runs with
`-dSAFER`: a document is a program, and must not read or write the Mac's files. 120 s at most.

### 3.6 Port 9100
What comes is the document until a Control-D, which is answered with one if it was PostScript, or until
the connection ends. Control-Ds around it are dropped. Over 32 MiB: hang up. No title, one copy.

## Part 4 — Tests and evidence
`PostScriptPrintingTests` and `LPDLineTests` are those of the version before: the protocol, whole and
in pieces. `GuestPrinterTests`: destinations, names, failures, the report, limits and patience, and
Ghostscript itself where it is installed. None prints: what runs `lp` is replaced.

Tried on 23 December 2026 with untouched disks, `--print-folder`, no window:
- NEXTSTEP 3.3: `nidump printcap ..` shows the printer; `lpq -PMac` is answered; `lpr` prints. In Edit,
  Command-P and Return printed `/etc/disktab`: two pages of PDF with its text.
- A document of 2.3 MB came through: `mx` is 0, no limit; printcap's is 1 MB.
- OPENSTEP 4.2: `nidump`, `lpr` and `lpq`.
- For up to a minute after a start NeXTSTEP's own `lpd` does not listen yet, printer or not; a job
  given to it before then stays in its queue.

Not tried: a job on paper by way of this version.

## Part 5 — Not modelled
Removing jobs from the guest (code 5); formats other than PostScript; the options of the Mac's
printers; paper sizes the guest's description does not have.
