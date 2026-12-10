# Five-section rewrite: verification and limits

This is a specification-based rewrite effort, not an unexposed clean-room
implementation. Earlier implementation comparisons were available to the
implementer. Four sections were changed; the audio replacement remains blocked.

## Scope and remaining compatibility policy

- SCC reset: register reset masks, channel-local interrupt clearing, and separate
  physical/software WR9 reset handling (`Sources/MacXT/SCC.swift:67–99,179–191`).
  Source references are Zilog SCC/ESCC User's Manual Table 2-7 and Z8530 Technical
  Manual section 7.1.10. WR14 hardware reset retains the compatibility value 0x20;
  the code explicitly notes the later table's different loopback setting.
- Bt463: shared register transfer decoding and byte sequencing, two cursor colors,
  read-only identification registers, and three-byte window transfers
  (`Sources/MacXT/Bt463.swift:14–85`). Source reference: Brooktree 1991 Product
  Databook pp. 4-281–4-282. Zero initialization and invalid-access handling remain
  explicit emulator policy. This did not replace the renderer.
- Virtual network: BOOTP field construction and bounded DHCP option parsing
  (`Sources/MacXT/UserNetwork.swift:368–416`), referencing RFC 951 and RFC 2132.
  Addresses, MAC policy and the NeXT vendor response remain compatibility choices.
  This is not a rewrite of the entire network stack or a claim of full DHCP compliance.
- NetInfo: explicit read-only directory records and parent-derived child lists
  (`Sources/MacXT/NetInfo.swift:43–64`); record-identity checksum
  (`Sources/MacXT/NetInfo.swift:94–95,167–171`). Domain contents remain configuration
  policy, and the procedure subset is not fully verified against NeXT documentation.
- Audio: no replacement filter was shipped. The unsupported 50/15 microsecond
  explanation was removed; the legacy coefficients remain
  (`Sources/MacXT/KMS.swift:286–296`). Independent hardware-response evidence is
  still required before replacing them. Passing boots do not validate that response.

## NetInfo checksum evidence

Apple's published netinfo-208 sources were directly retrieved during final review:

- `apple-oss-distributions/netinfo`, tag `netinfo-208`, `common/dsstore.c`,
  lines 530–534: checksum accumulation uses (record ID + 1) times record serial.
  Lines 1903–1910 expose that value as the checksum statistics property.
- Same tag, `common/nistore.c`, lines 292–293: the record serial is assigned
  from the NetInfo instance number.

With IDs 0 through 8 and instance 1 for each record, this server returns 45.
This is first-party implementation evidence, not a claim that a formal NeXTSTEP
protocol specification was obtained. No Apple source bodies were copied into this note.

## Final verification

- Release regression suite: 365 tests passed in 4.005 seconds.
  Command: `swift test -c release --scratch-path .build/spec-rewrite`.
  Session log: `/tmp/macxt-spec-final-tests.log`.
- Board/speed boot matrix: all 12 cases passed in 700.471 seconds, exit 0.
  Four boards at 1x, 2x and 4x; disposable copies of the supplied NeXTSTEP 3.3 disk.
  Session log: `/tmp/macxt-spec-final-boots.log`.
- Network-attached disposable guest smoke check after the NetInfo checksum change:
  passed in 31.585 seconds; File Viewer appeared and clock checks passed.
  Session log: `/tmp/macxt-spec-netinfo-guest.log`.
- The normal matrix does not enable networking. The standalone boot hook accepts
  `MACXT_SC_NETWORK=1` (`Tests/MacXTTests/ZZSuperChargerBootTests.swift:37–48,88–91`).
  Guest boot success does not demonstrate execution of every NetInfo RPC.

The matrix ran before the final comment-only NetInfo header update; the release
suite ran again after that update. These checks found no regression within their
coverage, not proof that every guest, peripheral path or audio response is correct.
Temporary logs are session artifacts and are not committed. Changes were locally
checkpointed; unrelated untracked files were left alone.

## Follow-up audit and RTC checkpoints (December 10, 2026)

This follow-up is partial, not a completed whole-project audit or replacement.
Comparison baseline: MacXT `f8e20fe6c673526c0debe1277275d7931e87e99b`;
Previous `3c34677e95daecf4d7bfbbfc016d0e19717988ea`, at
`/tmp/macxt-audit-previous`. Reference paths below are relative to that checkout.
These remain specification-based replacements, not clean-room provenance evidence.

### Completed RTC replacements

1. Original hour conversion (`Sources/MacXT/RTCSerial.swift` at baseline,
   lines 173–184) shared special handling of multiples of twelve and clearing
   twelve-hour digits with `src/rtcnvram.c:91–119`. Commit `3d9f387` replaces
   those branches with dial-hour/half-day arithmetic. Tests cover all valid hours
   in both modes, writes and next-day rollover
   (`Tests/MacXTTests/RTCSerialTests.swift:90–122`, commit `e1d4850`).
   Invalid BCD values are not a verified hardware contract.
2. Original serial engine (baseline `Sources/MacXT/RTCSerial.swift:103–131`)
   shared an address/data phase counter with `src/rtcnvram.c:389–439`.
   Commit `7a61146` replaces it with explicit address/read/write states and
   byte-local shifts (`Sources/MacXT/RTCSerial.swift:52–57,95–151`).
   Clock write-wrap coverage is at `Tests/MacXTTests/RTCSerialTests.swift:124–137`.
3. Independent specification: Motorola MC68HC68T1/D, Rev. 2, February 1996,
   Table 1 on PDF page 10 and address/transfer descriptions on PDF page 18.
   Both pages were retrieved and visually checked during this continuation:
   `https://pdf.dzsc.com/68T/MC68HC68T1.pdf`.
   Unavailable-RAM rejection and input echo remain emulator policy. Year overflow,
   NVRAM defaults, clock latching and unimplemented alarms were not replaced.

### Outstanding findings and coverage gaps

Audio is still blocked: `Sources/MacXT/KMS.swift:286–293` retains the same three
coefficients and recurrence as `src/snd.c:120–139`. The reference's recipe is not
independent evidence of the NeXT analog response. No audio replacement was made.

Delegated storage review inspected DMA.swift, SCSIDMA.swift and Floppy.swift
against dma.c and floppy.c. Outstanding leads include video completion value
`0xEA` (`Sources/MacXT/DMA.swift:409–417` versus `src/dma.c:1046–1060`), turbo
receive-pointer rounding (`Sources/MacXT/DMA.swift:237–245` versus
`src/dma.c:853–861`), and floppy non-format completion status
(`Sources/MacXT/Floppy.swift:394–395` versus `src/floppy.c:939–943,969–973`).
These are delegated review leads, not independently confirmed hardware facts or
completed replacements. Temporary report: `/tmp/macxt-storage-audit-report.md`.

Delegated network review identified retained addressing policy
(`Sources/MacXT/UserNetwork.swift:40–43` versus `src/slirp/ctl.h:2–22` and
`src/slirp/slirp.c:17–18`) and NetInfo directory configuration
(`Sources/MacXT/NetInfo.swift:49–60` versus `src/slirp/rpc/netinfo.c:485–532`).
Changing configuration merely to look different is not a justified rewrite.
Temporary report: `/tmp/macxt-network-audit-report.md`. Reference TCP, DNS,
most NetInfo procedure bodies and CPU cores were not compared by that report.

No complete new comparison was delivered for ESP, SCSITarget, Optical, board
registers, ADB, Printer, Ethernet, DSPBoard or Dimension. Sibling CPU/DSP
repositories were not audited. The broader audit/replacement plan remains open.

### Verification before each implementation checkpoint

1. Fresh baseline: 365 release tests passed (4.306 s), and all 12 board/speed
   boot cases passed (714.588 s). Logs: `/tmp/macxt-audit-baseline.log` and
   `/tmp/macxt-audit-baseline-boots.log`.
2. Added tests before implementation changes: 367 release tests passed (4.412 s).
   Log: `/tmp/macxt-audit-rtc-tests-before.log`.
3. Hour replacement: 367 release tests passed (4.114 s), then a disposable-disk
   guest boot passed (32.447 s). Logs: `/tmp/macxt-audit-rtc-hours.log` and
   `/tmp/macxt-audit-rtc-hours-boot.log`.
4. Serial replacement: 367 release tests passed (3.917 s), then all 12
   board/speed boot cases passed (721.315 s; process exit 0).
   Logs: `/tmp/macxt-audit-rtc-serial.log` and
   `/tmp/macxt-audit-rtc-final-boots.log`.

Boot checks used disposable disks and checked File Viewer appearance and elapsed
clock assertions. They did not enable networking or validate analog audio.
Only these two additional RTC sections are complete; the full request is unfinished.
