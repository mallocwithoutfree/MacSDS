# Captures from the test scanners

Format: JSON Lines, sdsctl-compatible (`sds200.capture` version 1). Name:
`<model>-fw<firmware>-<transport>-<what>.jsonl`.

All recorded 2026-12-15 (GLT ones that night, the owner away, scanner left on for it) with `sdscap run` (MacSDS's own transports + RecordingTransport), the owner present.
SDS100: Mac Studio USB. SDS200: Ethernet, direct cable, scanner at 192.168.3.1. Both scanners were in
Full Database trunk scan on AWIN (P25) during the status and push captures.

**Masked:** the three radio unit IDs heard (`UnitID Name`/`U_Id`, `UID:<n>`) are replaced by `UID:1`,
`UID:2`, `UID:3`, one placeholder per real unit, so tests can still see the unit change between
pushes. Numeric placeholders keep the XML valid (`<redacted:N>` would not be legal in an attribute).
Everything else (system, department, talkgroup, site, frequency, NAC) is public RadioReference data.
Approved by the owner 2026-12-15. The unmasked originals stay in `LocalData/captures/`.

| File | Script | What it shows |
|---|---|---|
| `sds100-fw1.10.00-usb-identify.jsonl` | identify | `MDL`, `VER` |
| `sds100-fw1.10.00-usb-status.jsonl` | status | One `GSI` document, two-space indented, `UnitID` element |
| `sds100-fw1.10.00-usb-push.jsonl` | push | `PSI,500` -> `PSI,OK`, documents every ~550 ms, `PSI,0` -> `PSI,OK` |
| `sds100-fw1.10.00-usb-levels.jsonl` | levels | `VOL` -> `VOL,7`, `SQL` -> `SQL,2` |
| `sds200-fw1.10.07-udp-identify.jsonl` | identify | Same over UDP; one datagram per reply |
| `sds200-fw1.10.07-udp-status.jsonl` | status | `GSI` in ONE datagram, no `Footer` |
| `sds200-fw1.10.07-udp-push.jsonl` | push | As USB; each document one datagram; unit changes between pushes |
| `sds200-fw1.10.07-udp-levels.jsonl` | levels | `VOL,4`, `SQL,9` |
| `sds200-fw1.10.07-udp-favorites.jsonl` | favorites | `GLT,FL`: one datagram, the two built-in lists (the owner has no favorites); `Footer No="1" EOT="1"` inside `<GLT>` |
| `sds200-fw1.10.07-udp-departments.jsonl` | departments | `GLT,DEPT,55453` (AWIN): 12 datagrams, each a whole document with its own `Footer`; EOT=1 on the last |

The GLT captures hold no unit IDs: only public AWIN department names. Added with the owner's approval 2026-12-16.

## `../rtsp/sds200-fw1.10.07-rtsp-session.txt`

The RTSP exchange of a 5-minute audio session (2026-12-15 night), verbatim with times, recorded by a
throwaway Python client (not MacSDS code): OPTIONS, DESCRIBE (SDP), SETUP, PLAY, GET_PARAMETER every
15 s, TEARDOWN. Evidence for M3's RTSP client. The RTP audio itself is not committed (live police traffic).
