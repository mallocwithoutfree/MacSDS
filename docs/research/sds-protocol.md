# SDS100 / SDS200: what is known

Gathered 2026-12-15 from web sources. Not yet checked against real hardware unless marked.

## Models

- SDS200: base/mobile, released 2019. USB serial control, plus native Ethernet control and network
  audio (RTSP/RTP). [RadioReference wiki](https://wiki.radioreference.com/index.php/SDS200)
- SDS100: handheld. USB serial control. [RadioReference wiki](https://wiki.radioreference.com/index.php/SDS100)
- SDS150 exists and uses the same command family (out of scope for now).

## Protocol

- **Official specs, downloaded 2026-12-15 to `docs/research/specs/` (see its README).** One Remote
  Command Specification covers both models: V1.02, 2023-12-22, 38 pages. History: V0.01 (2018-04-13,
  based on BCD536HP/436HP spec V1.05), V1.01 added Waterfall, V1.02 added GST. The forum threads only
  knew V0.01. [Uniden SDS100 firmware page](https://info.uniden.com/twiki/bin/view/UnidenMan4/SDS100FirmwareUpdate),
  [SDS200 firmware page](https://info.uniden.com/twiki/bin/view/UnidenMan4/SDS200FirmwareUpdate)
- The 30 documented commands (spec p.3): MDL, VER, KEY, QSH, STS, JNT, NXT, PRV, FQK, SQK, DQK, PSI,
  GSI, GLT, HLD, AVD, SVC, JPM, DTM, LCR, AST, APR, URC, MNU, MSI, MSV, MSB, GST, PWF, GWF.
  This list is the upper bound for the command allowlist. Exact syntax per command: read the PDF;
  recording the v1 subset here is still TODO.
- Format: `CMD[,args][\r]` out, `CMD,...[\r]` back; set-type commands answer `CMD,OK`. STS is legacy;
  the spec says PSI is better. Non-ASCII display characters use the Font Data spec.
- Same family as the BCD536HP. Commands include GSI/PSI (status, XML), KEY, and others; there are
  undocumented commands, and `TST,X,UNIDEN_TEST_MODE` reportedly drops the serial port until power cycle.
  Never send undocumented commands to the test scanners without asking.
- USB serial: users report 115200 bps. [RR: SDS100 using PuTTY](https://forums.radioreference.com/threads/sds100-using-putty.385843/post-3099181)
- SDS200 Ethernet control is UDP. sdsctl warns not to expose its UDP port beyond a trusted LAN.
- Favorites lists live on the SD card in Uniden's format; Sentinel manages them. Out of scope unless chosen.

### Network control, from Uniden's Virtual Serial on Network spec V1.00 (confirms sdsctl)

- UDP port 50536 (chosen for BCD536HP compatibility). Send a datagram with a command, get the response.
  No negotiation, no header.
- XML responses are split over several datagrams, each starting `CMD,<XML>,` and ending with
  `<Footer No="n" EOT="0|1"/>`. EOT=1 marks the last. Use No to detect loss; on loss, RE-SEND THE
  REQUEST (spec's instruction). The spec text says "Foot node" but its example shows `Footer`.

### Network audio, from Uniden's RTSP.pdf (confirms sdsctl)

- RTSP/1.0 on TCP 554, `rtsp://<ip>/au:scanner.au`. SDP: `m=audio 0 RTP/AVP 0` (G.711 u-law),
  `a=control:trackID=1`. SETUP goes to `.../au:scanner.au/trackID=1` with
  `Transport: RTP/AVP;unicast;client_port=<one port>`; PLAY, GET_PARAMETER and TEARDOWN go to
  `.../au:scanner.au/` (trailing slash).
- `Session: <id>;timeout=60`: keepalive (GET_PARAMETER) must come well inside 60 s.
- Scanner replies spell the header `Cseq`, not `CSeq`: parse header names case-insensitively.
- Server identifies as `Scanner Audio Server 0.0.1`.

### Transport details from sdsctl source and docs (read 2026-12-15, not verified on real hardware)

Source: github.com/stevenboyd78/sdsctl `docs/transports.md`, `docs/audio.md`, `src/sds200/rtsp.py`,
`src/sds200/transport.py`.

- USB serial: all three models. Default 115200 baud. Lines are CR-terminated. Model check via `MDL`.
- SDS200 Ethernet control: ordinary remote commands as CR-terminated UDP datagrams to scanner port
  50536. No negotiation, no header, no authentication or encryption. XML responses arrive as numbered
  datagrams; reassemble using the `Footer` element's `No` and `EOT` attributes. UDP gives no
  connection state: a command timeout is the only sign the scanner is not answering.
- Status push: sdsctl's `scanner_info_push(500)` makes the scanner send status at an interval
  (PSI family). Pushed lines are unsolicited and must be routed, not taken as replies.
- Network audio (SDS200 only): RTSP over TCP port 554, path `/au:scanner.au`. Methods used: OPTIONS,
  DESCRIBE, SETUP, PLAY, GET_PARAMETER (keepalive, sdsctl sends every 15 s), TEARDOWN. SETUP must use
  `RTP/AVP;unicast;client_port=PORT` with ONE port, not the usual RTP/RTCP pair. RTP payload type 0
  (G.711 mu-law), 8 kHz mono.
- sdsctl capture format: JSON Lines, schema header then connection, transmitted-command and
  received-line events with millisecond timing. Captures hold private channel names and addresses:
  inspect before committing.

## Verified on real hardware

### SDS100, 2026-12-15 (Mac Studio, direct USB)

- USB: vendor **0x1965** (6501, "UNIDEN AMERICA CORP."), product **0x001A** (26), product name
  "SDS100 Serial Port", device class 2 (CDC), full speed. macOS binds its built-in CDC-ACM driver
  (`AppleUSBACMControl`/`AppleUSBACMData`); no driver install. Port: `/dev/cu.usbmodem<location>`
  (here `/dev/cu.usbmodem5101`; the number follows the USB location, so discover by vendor/product,
  never by name).
- The cable was plugged in while the scanner was off or booting. The Mac saw nothing until the
  scanner finished booting; then it appeared as the serial port. **No USB mode prompt was answered**
  (correction: an earlier note said he had). Unknown: whether a prompt appears when the cable is
  plugged into a running scanner, what the default mode is, and how to get mass-storage mode.
- 115200 8N1 raw works. No unsolicited bytes after opening the port.
- `MDL\r` -> `MDL,SDS100\r`; `VER\r` -> `VER,Version 1.10.00\r`. Replies end with CR only, no LF.
  Reply time well under 100 ms.
- Firmware **1.10.00** is old: the server's newest for family `SDS-100` is 1.26.01 (and `SDS100E`
  1.27.00). Which family this unit belongs to is still to be read from its card.

### SDS100 status and levels, 2026-12-15 (recorded with `sdscap`, the owner present)

Captures in `LocalData/captures/` (not committed until the owner reviews them: they hold live system, talkgroup
and unit IDs). Scanner was in Full Database trunk scan on a P25 system.

- Our own stack works end to end: IOKit discovery by vendor ID, raw 115200, CR framing, recording.
  Replies arrive 1-3 ms after the command.
- `GSI` -> `GSI,<XML>,` then the document one element per line, **indented with two spaces**
  (framer keeps leading spaces), ending `</ScannerInfo>`. About 15 lines.
- `PSI,500` -> **`PSI,OK` first** (answers the open question), first document about 37 ms later,
  then one every **~540-560 ms** (500 requested; the interval apparently starts after sending).
  `PSI,0` -> `PSI,OK`, and pushes stop at once.
- **Routing consequence:** `PSI,OK` answers the `PSI` command, but `PSI,<XML>,` lines that follow
  share the token and are unsolicited. Reply matching must look past the token.
- `VOL` -> `VOL,7`, `SQL` -> `SQL,2`; the same values as `Property VOL="7" SQL="2"` in GSI.
- Elements seen that the spec's lists don't show: **`UnitID`** (`Name`, `U_Id` = `UID:…`, present
  while a call was active). `TGID` carries `TGID="TGID:3215"`, `SetSlot`, `RecSlot`, `SvcType`,
  `P_Ch`, `LVL`. `SiteFrequency Freq` has a **leading space** (`" 857.737500MHz"`) and `SAS="NAC
  184h"`. `Property` includes `F`, `Backlight`, `Dir`, `Rssi` (negative dBm, e.g. -107), `Sig` 3.
- `ScannerInfo Mode="Trunk Scan" V_Screen="trunk_scan"`; `MonitorList Name="Full Database"
  Index="4294967295" ListType="FullDb" DB_Counter="0"`.

### SDS200 over Ethernet, 2026-12-15 (recorded with `sdscap --host`, the owner present)

Direct cable from a USB 2.5G Ethernet adapter on the Mac Studio; scanner static `192.168.3.1`, Mac
`192.168.3.2/24`. (First tried an address inside the home network's own range, which hijacked routing for
home devices in that range; moved. The app's setup help should warn about
choosing a subnet that overlaps the home network.) Link came up at 100BASE-TX.

- Our `UDPTransport` works: `MDL` -> `MDL,SDS200`, `VER` -> `VER,Version 1.10.07`, one datagram
  each, CR-terminated, from source port 50536, in 7-30 ms.
- **`GSI` and every `PSI` document arrive as ONE datagram (~1,154-1,156 bytes), with no `Footer`
  element.** The Footer fragmentation in Uniden's network spec applies to large replies (its example
  is `GLT,FL`); none of the v1 commands produced it. Fragment reassembly stays in M2 but needs a
  real fragmented capture before it is built (obtained 2026-12-15 night with `GLT,DEPT`; see below).
- `PSI,500` -> `PSI,OK` in its own datagram, documents every ~520-540 ms; `PSI,0` -> `PSI,OK`, stop.
  Same behaviour as the SDS100 over USB.
- `VOL` -> `VOL,4`, `SQL` -> `SQL,9`, matching `Property` in GSI.
- (The console output in the session log filtered some lines; the captures are complete.)
- `Property P25Status` changed between pushes (`P25`, `None`, `Link`).

### SDS200 lists and network audio, 2026-12-15 night (the owner away; scanner left on for this, volume down)

Read-only only: `GLT` (documented) and RTSP. Captures in `LocalData/captures/` and
`LocalData/audio/sds200-2026-12-15-night/`, not committed (awaiting the owner's review).

**GLT over UDP: Footer fragmentation confirmed.**
- `GLT,FL` -> one datagram: `GLT,<XML>,`, XML declaration, `<GLT>`, two `FL` elements, then
  `<Footer No="1" EOT="1"/>`, then `</GLT>`. **The Footer is inside the root, before its closing
  tag**, and appears even when the reply fits in one datagram. (`GSI`/`PSI` never carry a Footer.)
- The owner has no favorites lists. GLT,FL lists the two built-in monitor lists instead:
  `FL Index="4294967295" Name="Full Database" Monitor="On"` and
  `FL Index="4261412864" Name="Search with Scan" Monitor="Off"` (0xFE000000).
- `GLT,DEPT,55453` (AWIN, index from GSI) -> **12 datagrams, ~1,070-1,160 bytes each**, 124 `DEPT`
  elements, all 12 within ~30 ms. **Every datagram is a complete document**: its own
  `GLT,<XML>,` line, XML declaration, `<GLT>` ... `<Footer No="n" EOT="0|1"/>` `</GLT>`. No="1".."12",
  EOT="1" only on the last. Reassembly = concatenate the element lines between `<GLT>` and the
  Footer, in `No` order; it is not one document cut into pieces.
- `DEPT` attributes are `Index`, `TGroupId`, `Name`, `Avoid`, `Q_Key`. The spec's table says
  `MyId`; the scanner sends the HPDB ID under its own name (`TGroupId`).
- The scanner was in conventional Full Database scan at the time; the AWIN index from the evening's
  GSI was still valid (DB_Counter 0 throughout).

**RTSP/RTP audio (Python throwaway client, `LocalData/audio/rtsp_grab.py`; not our Swift code).**
- Session exactly as Uniden's RTSP.pdf: OPTIONS, DESCRIBE, SETUP (one `client_port`), PLAY,
  GET_PARAMETER every 15 s, TEARDOWN; all 200 OK. `Public: DESCRIBE, SETUP, TEARDOWN, PLAY, OPTIONS,
  GET_PARAMETER`; `Supported: play.basic, con.persistent`; `Content-Base:
  rtsp://<ip>/au:scanner.au/`. SETUP reply: `Transport: RTP/AVP;unicast;client_port=<p>;
  source=<ip>;server_port=5600x;ssrc=<n>` (server port 56002, then 56004 the next session).
  `Session: <10 digits>` **without** `;timeout=` in these replies. PLAY reply
  `RTP-Info: url=.../trackID=1,seq=1,rtptime=0`. DESCRIBE took ~340 ms, SETUP ~500 ms, PLAY ~500 ms.
- RTP: payload type 0, **320-byte payloads (40 ms at 8 kHz)**, **25 packets/s continuously, silence
  included** (7,501 packets in 300 s), one SSRC (as announced in SETUP), sequence numbers without a
  gap, timestamp step 320, marker bit never set. Inter-arrival 18-62 ms (jitter buffer needed).
- Audio energy appears exactly while PSI shows `Property Mute="Unmute"`; muted periods are digital
  silence: 6,632 of 7,501 payloads were 320 bytes of `0xFF` (u-law zero). So "is there audio" can be read from PSI or from the samples.
- **Volume:** with `VOL=2` (of 29) voice peaked at about -10 dBFS (peak 10364, RMS ~500-1200 per
  second). Strongly suggests the stream is fixed-level, independent of the knob. Confirmed
  2026-12-16, below.
- **Volume confirmed fixed-level, 2026-12-16 (the owner present, turning the knob).** 5 min of RTP with
  PSI pushes alongside (`LocalData/audio/sds200-2026-12-16-home/`); PSI logged every VOL change
  (8 -> 4 -> 10 -> 4 -> 8 -> 29 -> 20). Within ONE transmission the knob went from 8 to 29 and back
  to 20: per-second RMS 1186 at VOL 8, 616 at VOL 12/29, 450 at VOL 22. Across the run, voice at
  VOL 4-8 had RMS 100-870 and peaks up to 7676; at VOL 20, RMS up to 1676 and peaks 11388; last
  night at VOL 2, peak 10364. A 2 -> 20 change would be about 20 dB if the stream followed the knob;
  levels vary only with the talker. **The network stream ignores the volume knob.** The app's
  remote-listening volume is app-side gain; `VOL` only sets the scanner's speaker.
- **Firmware 1.26.01 RTSP reconnect bug (verified 2026-12-22 on the test SDS200):** TCP port 554
  accepts only **one** TCP connection per boot. Closing that first connection — even after a bare
  `OPTIONS` with no `SETUP`/`PLAY`/`TEARDOWN`, no `PSI,500`, and no audio — causes the very next
  TCP connection to port 554 to time out and leaves port 554 returning `Connection refused` (while
  ICMP ping and UDP 50536 `MDL`/`VER` stay alive) until a power cycle. Reproduced identically with:
  (a) graceful TCP `FIN`, 0 s gap; (b) graceful TCP `FIN`, 5 s gap; (c) full `TEARDOWN` + `FIN`
  after `PLAY`, 750 ms gap (also wedged UDP 50536 when `PSI,500` was active); (d) TCP `RST`
  (`SO_LINGER` `{1, 0}`), 5 s gap. Workaround in MacSDS: keep the single RTSP TCP connection open
  for the whole scanner session; Stop silences local playback and stops recording without closing
  port 554, and `TEARDOWN` runs only on scanner disconnect or app quit. Not tested:
  VOL 0 (does knob-zero mute the stream?).
- **macOS firewall (probable cause, not proven)**: a first 20 s attempt with Homebrew Python 3.15.3,
  which is not in the application firewall's allow list, got **zero** RTP packets although every RTSP
  reply was 200 OK; the same script under `/usr/bin/python3` (allowed) got them at once. (The scanner
  was also muted in that first 20 s, but RTP flows during silence, so muting does not explain it.)
  The app must report "RTSP fine, no RTP" as a firewall/network problem.

## v1 command subset

Recorded 2026-12-15 from the Remote Command Specification V1.02 (page numbers are the PDF's "n/38").
**Spec** = documented there. **sdsctl** = what sdsctl does where the spec is silent (not verified on
Real hardware). **UNDOCUMENTED** = in no Uniden SDS spec; needs the owner's OK before it goes on the wire. The owner approved
`VOL`/`SQL` and `KEY` mode `P` on 2026-12-15; nothing else undocumented is approved.

### Framing

- Out: `CMD[,arg...]\r`. Back: `CMD,...\r`. Set/action commands answer `CMD,OK\r`. (Spec.)
- Failure replies: spec shows `JPM` answering `NG` in some modes and `URC,ERR,<code>`. The general
  error forms are not listed. Find them in captures; do not assume.
- XML replies (GSI, PSI, GLT, MSI, AST): first line `CMD,<XML>,`, then the document line by line, each
  line `\r`-terminated, starting `<?xml version="1.0" encoding="utf-8"?>`. Over USB the end is the
  root's closing tag; over UDP see the Footer rules above. (Spec p.10, p.15.)
- Field values that contain a comma have it replaced by TAB (`\t`). (Spec p.11, p.12.)

### Identify

| Send | Reply | Source |
|---|---|---|
| `MDL` | `MDL,SDS100` or `MDL,SDS200` | Spec p.4 |
| `VER` | `VER,Version x.xx.xx` | Spec p.4 |

### Status: GSI and PSI (spec p.7, p.16–25)

- `GSI` → one `GSI,<XML>,` document, root `<ScannerInfo Mode="…" V_Screen="…">`.
- `PSI,<interval ms>` → the scanner pushes `PSI,<XML>,` documents at that interval; `PSI,0` stops.
  Spec says only "user can change interval by parameter"; the syntax is sdsctl's (`PSI,500`).
  Whether PSI first answers with an acknowledgement is unknown: check in a capture.
- PSI documents are unsolicited once started. They must go to the unsolicited stream even when
  another command is in flight.
- Elements in every mode: `ScannerInfo`, `Property`, `AGC`, `DispFormat`, plus `ViewDescription`
  (overlay text, popups) and `ReplayDescription` when present. Mode-dependent elements (p.17):
  `MonitorList`, `System`, `Department`, `Site`, `ConvFrequency`, `TGID`, `SiteFrequency`,
  `SrchFrequency`, `DualWatch`, and others for search, weather, discovery, analyze and waterfall.
- Attributes the display mirror and activity log need (p.18–20):
  - `ScannerInfo`: `Mode` (e.g. Scan Mode, Scan Hold, Trunk Scan Hold, Close Call, Menu tree),
    `V_Screen` (e.g. conventional_scan, trunk_scan, menu_selection).
  - `Property`: `VOL` 0–29 or 0–15, `SQL` 0–19 or 0–15 (two ranges, presumably per model: check),
    `Sig` 0–4, `Rssi`, `Mute` Unmute/Mute, `Att`, `Rec`, `KeyLock`, `P25Status`, `Battery` 0.0–3.3,
    `WiFi`, `A_Led`, `Dir`.
  - `System` / `Department` / `Site`: `Name`, `Index`, `Avoid` (Off/T-Avoid/Avoid), `Hold` (Off/On),
    `Q_Key`, `N_Tag`; System also `SystemType` (Conventional, Motorola, P25 Trunk, …).
  - `ConvFrequency`: `Name`, `Index`, `Freq` (`xxxx.xxxxMHz`), `Mod`, `Hold`, `Avoid`, `SvcType`,
    `SAD` (sub-audio detected), `TGID`, `U_Id`.
  - `TGID`: `Name`, `Index`, `TGID`, `Hold`, `Avoid`, `SvcType`, `SetSlot`, `RecSlot`.
  - `SiteFrequency`: `Freq`, `SAS`, `SAD`.
  - `MonitorList`: `DB_Counter`.
- Names are ASCII 0x20–0x7E, max 64 characters (p.25).
- `Index` values are handles for HLD/AVD. They become invalid when `DB_Counter` changes (p.25).
  4294967295 (0xFFFFFFFF) means "none/all" in examples.
- The activity log is built by the app from PSI changes. `AST,ACTIVITY_LOG` is a control-channel
  decoder log, not what v1 needs.

### Keys (spec p.4, p.35)

- `KEY,<code>,<mode>` → `KEY,OK`.
- `<mode>` is **not defined in the spec**. `P` (one press) comes from the spec's popup example
  (`KEY,E,P`, p.23) and older Uniden protocols; sdsctl uses only `P`. Other modes (long press, etc.)
  are unknown: do not send them. **the owner approved `P` 2026-12-15.**
- Key codes. The table's columns are BCD536HP and SDS100; **the SDS200 is not listed**, so SDS200
  behaviour must be checked on hardware.

| Code | SDS100 key | Code | SDS100 key |
|---|---|---|---|
| `M` | Menu | `>` | Knob right |
| `F` | Func | `<` | Knob left |
| `L` | Avoid | `^` | Knob push |
| `0`–`9` | Digits | `V` | Backlight (BCD536HP: volume push) |
| `.` | . / No | `Q` | none on SDS100 (BCD536HP: squelch push) |
| `E` | E / Yes | `Y` | Replay |
| `A` | Soft 1 (System) | `Z` | Zip |
| `B` | Soft 2 (Department) | `T` | none on SDS100 (Service type) |
| `C` | Soft 3 (Channel) | `R` | Range |

### Hold and resume

- `HLD,<tkw>,<x1>,<x2>` → `HLD,OK` (p.7). Holds a system, department, site or channel by index; can't
  hold a favorites list or site frequency. Arguments per target (p.13):
  `SYS,<sys idx>,` · `DEPT,<dept idx>,<parent sys idx>` · `SITE,<site idx>,` ·
  `CFREQ,<chan idx>,` · `TGID,<chan idx>,` · `STGID,<tgid>,<site idx>` (TGID in ID search).
- **No documented release.** sdsctl releases a hold by pressing the soft key again (`A` system,
  `B` department, `F` then `B` site, `C` channel) and confirms with GSI that `Hold` changed.
- Alternative to check: `JPM,SCN_MODE,<index>` (p.8–9); index 0xFFFFFFFF "starts scanning from the
  top channel". Whether the index is written in decimal or hex is not stated.

### Avoid

- `AVD,<tkw>,<x1>,<x2>,<status>` → `AVD,OK` (p.7). Status `1` permanent, `2` temporary, `3` stop
  avoiding. Targets: `SYS,<idx>,`, `DEPT,<idx>,<parent sys idx>`, `SITE,<idx>,`, `CFREQ,<idx>,`,
  `TGID,<idx>,`, `ATGID,<tgid>,<parent sys idx>`, `AFREQ,<freq>,` (search frequencies).
  Spec example: `AVD,AFREQ,4060000,,1` (frequency in 100 Hz units, empty `x2`).
- The spec's syntax line omits the comma before `[STATUS]`; the example has it. Trust the example.
- Read avoid state from GSI or GLT, not AVD (p.8).

### Navigation (front-panel equivalents)

- `NXT,<tkw>,<x1>,<x2>,<count 1-8>` / `PRV,…` → `NXT,OK` / `PRV,OK` (p.5). Same target table as HLD.

### Volume and squelch: UNDOCUMENTED, approved by the owner 2026-12-15

- Not in the SDS spec V1.02 nor the BCDx36HP spec V1.03 command lists. GSI reports `VOL` and `SQL`
  read-only.
- sdsctl sends `VOL` / `VOL,<n>` and `SQL` / `SQL,<n>` (from older Uniden protocols), with a per-model
  maximum (default 29). Approved for v1. First use is at home, with the owner present: read (`VOL`, `SQL`)
  before any write, and check the reply format and range per model before the app sets levels.
- Answered 2026-12-16: the SDS200's RTSP audio does NOT follow the scanner's volume (fixed level;
  see "SDS200 lists and network audio"). App-side volume covers remote listening without VOL.

### Not in v1

QSH, STS (legacy; PSI replaces it), JNT, FQK/SQK/DQK, GLT (except if needed for avoid state), SVC,
DTM, LCR, AST/APR, URC, MNU/MSI/MSV/MSB, GST/PWF/GWF. The Font Data spec is needed only for STS/GST
display codes, which v1 does not use.

## Prior art

- **SDS Remote** (mobiadroit LLC), App Store id 6756685391, closed source. Checked 2026-12-15:
  version 1.6.8 (released that day), first release 2026-07-26, 3.9 stars from 8 ratings, free with a
  Pro tier (subscription or one-time purchase). iPhone, iPad, Apple silicon Mac (iOS/iPadOS 26+),
  Apple TV, Android. Does: SDS200 live display, keypad, volume/squelch and audio over Ethernet;
  SDS150 over Bluetooth; favorites building and editing from the Uniden Database or RadioReference,
  written to the card (Pro); card backups; a "Scanner Health" check. **Does not**: control an SDS100
  live (its site says no app can; that is wrong on a Mac, where the SDS100 is a USB serial port, see
  "Verified on real hardware", but true for iPhone/iPad); **install firmware** ("This app never
  writes firmware to your scanner"; it sends users to Sentinel); **update the master database** (sends
  users to Sentinel's Update Master Database). Sources: App Store lookup API;
  sdsremote.com/help/scanner-firmware-updates, /help/scanner-health, /scanners/sds100, /compare.

- **sdsctl** (PyPI `sds200`), github.com/stevenboyd78/sdsctl. MIT. Alpha by its own README. Created
  2026-07-23; 37 releases to 0.34.0 (2026-11-25); ~2,000 commits, one human author plus bots. 4 stars.
  Author reports SDS200 USB, Ethernet and network audio, and SDS100 USB, validated on firmware 1.26.01.
  CLI, TUI, web UI, MQTT, Home Assistant, recording, and session capture/replay for hardware-free testing.
  Best reference available; check its claims, it has few users.
- **ProScan** (Bob Aune). Commercial, closed source, Windows only, paid with per-computer activations.
  Feature reference for what experienced users expect. [Manual](https://www.scribd.com/document/683494550/ProScan-Manual)
