# Updating the scanner database without Sentinel

Research started 2026-12-15, when the owner added this requirement ("really important"). Nothing here is
verified on real hardware.

## What Sentinel does

Source: disturbedkh/scanner-manager (MIT, Python, 4 stars, created 2026-04), wiki pages
`RE-Sentinel.md` and `RE-Update-Endpoints.md`. They reverse-engineered Sentinel for the BCDx36HP /
SDS100 family by capturing its USB traffic and reading strings in the shipped .NET installer.

- Sentinel talks to the scanner ONLY as a USB mass-storage disk (the microSD card). No serial
  commands, no private protocol. Everything it does is reading and writing files on the card.
- "Update Master HPDB" downloads `MasterHpdb_MM_DD_YYYY.gz` from Uniden's **plain FTP** server
  (`ftp.homepatrol.com`, model directory), using a login embedded in the Sentinel installer.
  The newest file is found by listing the directory and parsing dates from file names. Installed
  version: `HPDB/hpdb.cfg` `DateModified`.
- Firmware updates come from the same FTP directory (`<MODEL>_V*.bin`, `<MODEL>-SUB_V*.firm`).
- OPEN in their work: what exactly Sentinel writes to the card when an update is applied (how the
  one `.gz` becomes `hpdb.cfg` + `s_*.hpd` + `s_*.avd`). They have no capture of a real update.
- Their work is on BCDx36HP/BT885 paths. The SDS100/SDS200 server directory is not confirmed.

The FTP login is deliberately NOT recorded in this repo. See the source above if it is needed.

## Card layout (Uniden File Specification V1.08, `docs/research/specs/`)

- `HPDB/hpdb.cfg` (states, counties, locate-me info), `HPDB/s_NNNNNN.hpd` (channels, per state),
  `HPDB/s_NNNNNN.avd` (avoid list, per state: user data, must survive an update).
- `favorites_lists/f_list.cfg` + `f_NNNNNN.hpd`: user data.
- `app_data.cfg`: "PC application must delete this file when it writes program data to scanner."
- Files are ASCII, one record per line, tab-separated, each file carrying target model, file type
  and format version. Frequencies in Hz.
- The directory image in the spec still shows the BCDx36HP folder name; the SDS folder name must be
  read from a real card.

## The test SDS100 card, copied 2026-12-15 (verified on hardware)

Copy: `LocalData/cards/sds100-2026-12-15/` (git-ignored) with SHA-256 manifest
`LocalData/cards/sds100-2026-12-15.sha256` (76 files); hashes checked against the card after copying.

- **Mass-storage mode:** with the scanner running, unplug and replug USB; the scanner asks for the
  USB mode; `E` = Mass Storage. Then USB product ID is **0x001C** ("SDS100"), vendor 0x1965; serial
  mode is 0x001A. macOS mounts it as `/Volumes/NO NAME`, FAT32, 8 GB card (7,864,320,000 bytes).
- **macOS writes to the card on mount.** Before we could remount read-only it had created
  `.fseventsd/` and `.Spotlight-V100/` at the card root. The app must mount scanner cards read-only
  (`diskutil mount readOnly`) except during a write, or stop Spotlight first; and it should offer to
  remove those folders. They are still on the test card (harmless as far as known).
- Card root: `BCDx36HP/` (the SDS100 uses the BCDx36HP folder name and `TargetModel BCDx36HP` in
  every file), plus `System Volume Information/` from Windows (April 2022, presumably Sentinel).
- `BCDx36HP/`: `scanner.inf`, `profile.cfg`, `app_data.cfg` (all three rewritten by the scanner today,
  i.e. on boot or use), `discvery.cfg`, `HPDB/`, `favorites_lists/`, `firmware/`, `audio/`,
  `alert/`, `discovery/`, `activity_log/`. Recording and log folders are empty.
- `scanner.inf`: `TargetModel BCDx36HP`, `FormatVersion 1.00`, then one tab-separated `Scanner` line:
  `SDS100`, the serial number (`NNNNN-NNNNNNNNN-NNN` form), `1.10.00 ` (main firmware with a trailing space,
  matches `VER`), `01`, empty, `1.00.00`, `1.00.00`, `0`, `1.02.01`. The File Specification names
  them `Model ESN F_Ver R_Ver Reserve Zip_Ver City_Ver WiFi_Ver SCPU_Ver`, so `1.02.01` is the SUB
  CPU version (settled 2026-12-15).
- **Firmware family is NOT on this card**: `firmware/` holds only `CityTable_V1_00_00.dat` and
  `ZipTable_V1_00_00.dat`, no `.bin`/`.firm`. Neither `MDL` (`SDS100`) nor `scanner.inf` says
  `SDS-100` vs `SDS100E` vs `USDS100`. Open question; the app must not guess (see design).
- **Database:** `HPDB/hpdb.cfg` `DateModified 03/06/2022 17:00:01`: nearly five years old.
  `hpdb.cfg` holds `StateInfo` (68), `CountyInfo` (3,846), `LM` (13,250), `LM_Frequency` (4,786).
  68 files `s_000000.hpd` … `s_000113.hpd`; each starts `TargetModel`/`FormatVersion` and holds that
  state's `Conventional`, `AreaState`, `AreaCounty`, `C-Group`, … records. Consistent with "master
  file split by state". **No `s_*.avd` files** (no avoids).
- **Favorites: none on this card.** `favorites_lists/f_list.cfg` is only the two header lines; no
  `f_*.hpd` files. (The owner's favorites, if any, may be on the SDS200.)
- All text files use **CRLF** line endings.
- **Exact-match oracle not available for this card:** the server keeps masters only from 2023-04-02;
  `BCDx36HP/archive/` holds only old Sentinel installers. Options: the SDS200's card if its database
  is 2023-04 or newer; or the first update on the spare card, compared with a Sentinel-written card
  of the same date (would need Sentinel once).

## The test SDS200 card, copied 2026-12-15 (verified on hardware)

Read in the Mac Studio's SD slot (card out of the scanner): `Protocol: Secure Digital`, internal,
8 GB FAT32, `/Volumes/NO NAME`. macOS created `.fseventsd/` on mount; `.Spotlight-V100/` dates from
2021 (the card was in a Mac before). Copy: `LocalData/cards/sds200-2026-12-15/`, manifest
`LocalData/cards/sds200-2026-12-15.sha256` (76 files), hash-verified.

- Same layout and file names as the SDS100 card (identical file list).
- `scanner.inf`: `SDS200`, serial `38426-…-128` form, main firmware **1.10.07**, `1.02.01` in the
  same last field as the SDS100. Last written by the scanner 2023-09-07.
- Database `DateModified 03/14/2021 17:00:02`. 68 `s_*.hpd`, no `s_*.avd`.
- **No favorites lists** (header-only `f_list.cfg`), same as the SDS100.
- `firmware/`: only City/Zip tables, so no family evidence here either.
- **No exact-match oracle from either card**: both databases (2021-03-14, 2022-03-06) predate the
  server's oldest master (2023-04-02).

### Conversion oracle, revised

1. Structural, on both cards: join the card's `hpdb.cfg` + `s_*.hpd` back into one master-shaped file,
   split it again with our splitter, and require byte equality with the card. This pins the split
   rules (which record types go where, order, headers, CRLF, file numbering by StateId).
2. Compare record types and ordering with the 2026 masters from the server.
3. Hardware: the first real update on the spare card; the scanner must boot, show the new database
   date and scan.
4. Only if 1-3 leave doubt: run Sentinel once (Windows VM or borrowed PC) on a spare card; Sentinel
   downloads the newest master, which the server also has, so our output for that same master must
   match Sentinel's byte for byte.
   **Not available (2026-12-16): no Windows machine.** Steps 1-3 are the oracle. System order
   inside a state file follows the master's order (stable split); the hardware test (step 3)
   decides whether the scanner accepts it.

## Master vs card, measured 2026-12-15 night (no hardware; card copies + Sentinel 3.02.00's bundled master)

Master: `LocalData/master/MasterHpdb_10_05_2025-sentinel-3.02.00.gz` (the data file from the MSI,
extracted again with 7z; SHA-256 85f2ba42…e87f0; never committed). 689,184 records, CRLF.

**The card is not the master merely split by state. Records are also normalised.**

- Master layout: `TargetModel`, `FormatVersion`, `DateModified`, `StateInfo` x68, `CountyInfo`
  x3849, then every Conventional system (with its `AreaState`, `AreaCounty`, `C-Group`, `C-Freq`,
  `Rectangle` records), then every Trunk system (`Site`, `T-Freq`, `T-Group`, `TGID`, `FleetMap`,
  `BandPlan_*`, ...), then `LM` x16414, `LM_Frequency` x5207, and a last record
  `File	HomePatrol Database`. Systems of different states are interleaved (11,770 state runs).
- Card `hpdb.cfg` = header + `DateModified` + `StateInfo` + `CountyInfo` + `LM` + `LM_Frequency`, in
  that order (same as the master's non-system records, minus `File`).
- Card `s_NNNNNN.hpd`: NNNNNN is the StateId; every `Conventional`/`Trunk` record in it carries
  `StateId=NNNNNN` (checked: all 68 files on both cards). Conventional systems come before trunk
  systems, as in the master.
- **Field counts differ by type** (master -> card, constant over every record on both cards):
  `Conventional` 7 -> 15, `C-Group` 9 -> 11, `C-Freq` 9 -> 18, `Site` 18 -> 19, `T-Group` 9 -> 10;
  `Trunk` 22, `TGID` 17, `T-Freq` 8, `FleetMap` 10, `BandPlan_Mot` 26, `BandPlan_P25` 34,
  `Rectangle` 6, `AreaState`/`AreaCounty` 3 unchanged. The master leaves off trailing optional
  fields; the card has the full field set of the File Specification, filled with constants:
  - `C-Group` +`Off` (Quick Key) +`Global` (Filter); `Site` +`Global` (Filter);
  - `C-Freq` +9 empty (Audio Option ... Priority Channel); `Conventional` +8 empty; `T-Group` +1 empty.
- **Date field blanked:** field 5 of `Conventional` and `Trunk` holds a timestamp in the master
  (`09/03/2025 11:44:42`) and is empty in **every** system record on both cards.
- Unknown and cannot be settled from these files: (1) whether the 2021/2022 masters already had
  the long form (then the scanner or Sentinel did nothing but split); (2) system order inside a
  state file. Cards and the 2025 master disagree on relative order for the systems they share, but
  the data are 3-4 years apart, so this proves nothing. (3) Name differences (`EMS` vs `Abbeville
  Co. EMS`) and small coordinate changes are most likely data updates, not conversion.
- Consequence for plan M1b task 4: the conversion is "split by StateId + normalise each record to
  the spec's field set". Normalising is defined by the File Specification and confirmed by the cards
  for every record type present. Ordering is the only part without an oracle. The join-then-split
  test (revised oracle step 1) checks the split only, not the normalisation, so oracle step 4 (one
  Sentinel-written card from a known master) is worth more than it looked. Decision for the owner.
  **Decided 2026-12-16: no Sentinel card (no Windows machine available).** Keep the master's order and
  let the scanner be the judge on the spare card.

### Master layout, enforced by the parser (M1b task 3, 2026-12-16)

`MasterDatabase` (`Sources/SDSCard/Database/`) reads the whole 2025 master in 2.7 s (release
build; `sdscard db inspect FILE`), writes it back byte for byte, and refuses any master that breaks
these rules, all of which hold for every record of the 2025 master:
- Sections in this order: header (`TargetModel BCDx36HP`, `FormatVersion 1.00`, `DateModified`),
  `StateInfo`, `CountyInfo`, systems, `LM`, `LM_Frequency`, `File HomePatrol Database`.
- Each system's records follow it; every record's parent ID is the nearest parent above it
  (system, `C-Group`/`T-Group`, `Site`).
- Only the 22 record types listed in `MasterDatabase.swift`; an unknown type is refused.
- gzip CRC-32 and length checked (zlib).

**New finding: states with systems but no `StateInfo`.** The 2025 master's systems name 71 states;
only 68 have a `StateInfo`. The other three are 57 (Puerto Rico, 4 trunk systems), 181 (US Virgin
Islands, 2) and 184 (Guam, 4). Both cards have exactly the 68 `StateInfo` states as `s_*.hpd`
files and no system in 57/181/184. Whether Sentinel drops these systems, or the 2021/2022 masters
simply had none, cannot be told from the files. Decision for task 4 (splitter): write them to
`s_000057.hpd` etc. (the scanner may not look there without a `StateInfo`) or leave them out
(what the cards look like). Leaving them out matches the cards.

### Master -> card conversion, as built (M1b task 4, 2026-12-16, home Mac)

Code: `CardRecordNormaliser` and `HPDBSplitter` (`Sources/SDSCard/Database/`); `sdscard db split
MASTER FOLDER` (3.0 s for the 2025 master, release build). Principle: **make the master look like
The test cards**, a form proven to run on both scanners; where the spec and the cards disagree, the
cards win.

- Files: `hpdb.cfg` = master header (3 records) + `StateInfo`, `CountyInfo`, `LM`, `LM_Frequency`
  in master order. `s_NNNNNN.hpd` (StateId, 6 digits) = `TargetModel`, `FormatVersion`, then that
  state's systems in master order. One state file per `StateInfo`.
- **States with systems but no `StateInfo` are left out** (owner's decision, 2026-12-16; 10 systems in 57, 181,
  184 in the 2025 master). A `StateInfo` without systems is refused (never seen; not guessed).
- Padding to the card's field counts: `Conventional` +8 empty, `C-Group` +`Off`+`Global`, `C-Freq`
  +9 empty, `Site` +`Global`, `T-Group` +1 empty. Every other type has the same count on both sides;
  any other count is refused (a new master format is investigated, not written).
- Blanked (every card record empty, every master record set; found by checking every field of every
  type): `Conventional`/`Trunk` field 5 (date of last change), `T-Freq` field 4 (Reserve(Avoid):
  the spec says "always Off" and the master writes `Off`, but every card has it empty),
  **`Rectangle` field 1 (MyId)**. With the ID gone, position is the only link, so the parser now
  also requires every `Rectangle` to follow its group or site directly (true for all 828 in the
  2025 master).
- Spelling: `SRCH` -> `Srch` in `Site` field 17 (NAC) and `NAC=SRCH` -> `NAC=Srch` in `C-Freq`
  field 7 (Audio Option). The cards never contain `SRCH`; the spec spells it `Srch`. Hex NACs are
  kept: the cards have them too (`140`, `2A0`, ...), so master hex vs card `Srch` pairs are data.
- Checked and found to be data, not conversion: modulation `NFM` vs `AUTO`/`FM` (both spellings on
  both sides), coordinates (5 decimals in 2025, 6 on the cards), names, ranges, `Rectangle`
  longitude `-170.5` vs `170.5`, BandPlan/FleetMap values.
- **Not on either card, passed through as the spec allows:** `T-Group` location type `Rectangles`
  with `Rectangle` records after the T-Group (470 groups, 476 rectangles in the 2025 master; the
  cards have rectangles after C-Groups only). Untested on a scanner until Home session 2.

**Oracle step 1 passes:** both cards' `hpdb.cfg` + state files, joined back into one master-shaped
file (Rectangle IDs restored from the group above), read by the master parser and split again,
come back byte for byte, all 69 files on each card (`JoinThenSplitTests`). The real master splits
into card-shaped files with the card's field counts and no master-only spellings
(`RealMasterSplitTests`). Oracle step 2 done 2026-12-16 (home Mac): the newest master, `MasterHpdb_12_13_2026.gz`
(705,072 records; 9,379 conventional and 5,632 trunk systems), reads back byte for byte and
splits with no new record type, field count or spelling: 69 files, 704,958 records, 9 systems left
out in 57/181/184; 477 talkgroups with `Rectangles`. Remaining: step 3, the spare-card hardware
test in Home session 2.

### Writing the database to a card (M1b task 6, 2026-12-16, home Mac)

`DatabaseWriter` (`Sources/SDSCard/Database/`), `CardUpdate.applyDatabase` (backup first) and
`sdscard db apply CARD [--master FILE] [--yes]`. The whole `HPDB` folder is replaced at once:
- every refusal before the card is touched: unknown file in `HPDB` (only `hpdb.cfg`, `s_NNNNNN.hpd`,
  `s_NNNNNN.avd`, `._*`/`.DS_Store` debris are known), split folder changed since the split, too
  little free space (new files + 64 KB per file + 1 MB);
- `HPDB.macsds-staging`: new files written with F_FULLFSYNC, extended attributes stripped, avoid
  lists (`s_*.avd`) copied unchanged; everything read back (size, SHA-256, record count; avoid
  lists against the originals; exact readdir listing); renamed `HPDB.macsds-ready` only then;
- swap `HPDB` -> `HPDB.macsds-old`, `ready` -> `HPDB`; delete `app_data.cfg` (File Specification:
  "PC application must delete this file, when it writes program data to scanner") and the old folder;
- final check: exact listing, new `DateModified`, no working folder or `._HPDB` left.
- Recovery (every run starts with it): staging or unused ready folder deleted; old + ready -> the
  swap is finished; old + HPDB -> clean-up finished; only old -> put back. Tested by stopping at
  every step (`SimulatedInterruption`), on APFS and FAT32 images.
- **Found on FAT32: macOS tags a new FOLDER too.** The staging folder's AppleDouble `._` companion
  followed it through both renames and ended up as `._HPDB` beside the database. Fixed by stripping
  the folder's attributes when it is made; clean-up also removes any `._HPDB*`. (Confirmed: without
  the fix the FAT32 test fails.)
- Full run on copies of both cards with the 2026-12-13 master: backup, install, new date, every
  file outside `HPDB` unchanged except `app_data.cfg`; restoring the backup brings the old database
  back (`DatabaseUpdateCardTests`).

## Constraints

- On the SDS100 the USB cable is either a serial port or a mass-storage disk (the scanner asks when
  the cable is plugged in). Database update and serial control can't run at the same time over USB.
  The SDS200's card is also reachable over USB mass storage; its Ethernet control is unaffected.
- Uniden's master database is RadioReference data licensed to Uniden.

## Alternative data source: RadioReference SOAP API

Documented and sanctioned, but: each user needs a RadioReference Premium account, the application
needs an RR-issued app key, and RR says mirroring the database is outside the standard use. Suited to
building favorites lists for an area, not to rebuilding the full nationwide master database.
(Source: sdsctl `docs/radioreference-interface-research.md`.)

## What the Sentinel 3.02.00 installer contains (inspected 2026-12-15)

The owner's download `Sentinel_Version_3_02_00.zip` (SHA-256
2e54492dd6a891a292018fbd146a5d49e9da855f89e73d54f1d5d12cceb44afd) holds
`BCDx36HP_Sentinel_Version_3_02_00/setup.exe` and `Setup_BCDx36HP.msi`. Unpacking the MSI (7-Zip, no
code run) gives the .NET program, a license (RTF), ZIP and Canadian postal-code tables, and **a
bundled master database**: one gzip file, 12 MB, 55 MB unpacked.

- The master database is ONE ASCII text file, tab-separated, same record style as the File
  Specification. Header: `TargetModel BCDx36HP`, `FormatVersion 1.00`,
  `DateModified 10/05/2025 17:00:01`.
- Record counts in that copy: TGID 212,699; C-Freq 203,436; T-Freq 101,477; C-Group 49,963;
  Site 23,648; AreaCounty 21,442; T-Group 19,555; LM 16,414; AreaState 15,442; Conventional 9,300;
  Trunk 5,541; LM_Frequency 5,207; CountyInfo 3,849; Rectangle 828; BandPlan_Mot 290; StateInfo 68;
  FleetMap 17; BandPlan_P25 4.
- Likely conclusion (to verify against a real card): the card's `hpdb.cfg` + per-state
  `s_NNNNNN.hpd` are this file split by state, which the File Specification describes record by
  record. If so, the conversion can be built from the spec and checked against the test card, with no
  need to study Sentinel's code.
- The bundled copy is a year old; it is not a substitute for the weekly updates.

### License

Sentinel's EULA, section (B): "You may not alter, merge, modify, adapt or translate the Software, or
decompile, reverse engineer, disassemble, or otherwise reduce the Software to a human-perceivable
form." Policy for this project: do not decompile, disassemble or string-mine Sentinel's program.
Work from Uniden's published specs, the data files, and observing what is on the card. (The FTP
login that scanner-manager published was found by mining the installer's strings.)

## Uniden FTP server, listed 2026-12-15 (the owner approved; read-only listing, nothing downloaded)

- `ftp.homepatrol.com` exists and accepts the Sentinel login. Top level: `BCDx36HP/`, `Extreme/`,
  `HomePatrol/`. **There is no SDS directory: SDS files live in `BCDx36HP/`** (348 entries, plus an
  `archive/` directory). Listing dates use two-digit years (`11-16-26` = 2026-11-16).
- Master database: `MasterHpdb_MM_DD_YYYY.gz`, weekly, 186 files from 04/02/2023 to 12/13/2026,
  about 12.6 MB each. The whole history is there, so the master matching a card's `DateModified` can
  be fetched (test oracle for the conversion).
- Firmware families (latest as of the listing). MAIN images are `.bin` (2,162,688 bytes; SDS150
  2,097,152), SUB images are `.firm` (about 90 KB):

| Family | Latest MAIN | Latest SUB |
|---|---|---|
| `SDS-100` | `SDS-100_V1_26_01.bin` (2026-03-26) | `SDS-100-SUB_V1_03_15.firm` |
| `SDS200` | `SDS200_V1_26_01.bin` (2026-03-26) | `SDS200-SUB_V1_03_15.firm` |
| `SDS100E` | `SDS100E_V1_27_00.bin` (2026-11-16) | `SDS100E-SUB_V1_03_15.firm` |
| `SDS200E` | `SDS200E_V1_27_00.bin` (2026-11-16) | `SDS200E-SUB_V1_03_15.firm` |
| `USDS100` | `USDS100_V1_23_15.bin` (2025-03-28) | `USDS100-SUB_V1_03_06.firm` |
| `SDS150` | `SDS150_V1_02_01.bin` (2026-10-06) | (none listed) |

- What the `E` and `U` variants are is NOT known. Older SUB files use inconsistent names
  (`SDS-100-SUB` vs `SDS200-SUB`). **The app must take the firmware family from the card itself
  (`scanner.inf`, existing `firmware/` file names), never from `MDL` alone or from a guess.** The test
  cards decide which family each scanner is.
- Also present: `SDS_Sentinel_V2_06_00.app` and `USDS_Sentinel_V2_05_03.app` (0-byte version markers
  for a separate "SDS Sentinel" product), `CityTable_V1_00_00.dat`, `ZipTable_V1_00_00.dat`,
  `hpdb.hp1`, BCD436HP/536HP and BC-WF1 files.

## Uniden FTP server, recorded 2026-12-16 (a second network, not home; read-only)

Transcript: `Tests/Fixtures/ftp/homepatrol-2026-12-16.jsonl` (see its README). One 90 KB download.

- Banner `220 Microsoft FTP Service`, `SYST` -> `215 Windows_NT`. Control and passive data ports
  pass a corporate firewall.
- **No TLS:** `FEAT` advertises `AUTH TLS`, but `AUTH TLS` gets `534 Local policy on server does not
  allow TLS secure connections.` The shared login and every byte go in clear; integrity rests on the
  `SIZE` check (and, for the master, on the parser refusing malformed files).
- `EPSV` works. `PASV` names the server's public address (172.108.246.101, the DNS answer). Our
  client ignores the address and uses the control host either way.
- `LIST` is MS-DOS style (`MM-DD-YY  hh:mmAM  <DIR>|size  name`), two-digit years back to 2013,
  local time of an unknown zone. `MDTM` gives UTC (`213 20251017200150`). Use names and `MDTM` for
  dates, `LIST` only for sizes and display.
- `550` replies end with a trailing space. Transfers answer `125` or `150`, then `226`.

## Firmware families (researched 2026-12-16; forum and retailer sources, not Uniden documentation)

- No suffix (`SDS-100`, `SDS200`): US models, FCC-certified, US Sentinel (`BCDx36HP` card layout).
- `E` (`SDS100E`, `SDS200E`): European models, distributed by Avera. Separate firmware branch, open
  bandplan, dPMR option, not FCC-certified; a separate non-US Sentinel that does not work with US
  units. [RR: SDS100E basic support](https://forums.radioreference.com/threads/sds100e-basic-support-information.420835/),
  [RR: SDS200 vs SDS200E](https://forums.radioreference.com/threads/sds200-vs-sds200e.443350/latest)
- `USDS100`: the Australian SDS100. [Uniden Australia](https://uniden.com.au/products/usds100)
- Cross-flashing between branches: no known way; possibly hardware differences. Never offer it.
- Staging (scanner-manager wiki `RE-Firmware.md`, `Firmware-Updater.md`): MAIN `.bin` is copied into
  `BCDx36HP/firmware/` and the bootloader installs it on the next power cycle, then removes it; never two
  `.bin` files at once. MAIN is encrypted (no content check possible). SUB `.firm` is a plain
  container marked `SDS-100-SUB\0` (see below: the mark is the same for every family); its folder is
  given as `firmware/` on one page and `firmware/sub/` on another: unverified. **Answered
  2026-12-16 by Uniden's own readmes: `firmware/`**, below.

## Manual firmware install, from Uniden's readmes (read 2026-12-16)

Uniden's TWiki firmware pages (UnidenMan4/SDS100FirmwareUpdate, SDS200FirmwareUpdate) attach
manual-install zips, each with a readme: e.g. `SDS200_V1.23.15_Main_V1.03.06_Sub.zip` (a `.bin`, a
`.firm` and `Readme SDS200 V1_23_15.txt`), `SDS200 V1.03.05 Sub.zip` and `SDS100 V1.03.05 Sub.zip`.
Read in the scratchpad, not kept. What the readmes say (SDS100 and SDS200 alike):

- Both MAIN (`SDS200_V1_23_15.bin`) and SUB (`SDS200-SUB_V1_03_06.firm`) are copied into
  `BCDx36HP/firmware/`, next to the two `.dat` files. **No subfolder.** A MAIN and a SUB may go in
  together; the combined zip does exactly that.
- "Do not upload multiple main firmware." "Do not upload multiple sub firmware." "Do not put different
  firmware versions on the SD card at the same time ... the upload will not start or will not be
  uploaded correctly."
- Do not delete the two `.dat` files: without them the scanner "will not start properly"; only
  Sentinel's "Clear User Data..." restores them, losing all user data.
- "After the copy is complete, reset the power, update will start automatically. !!! Do not turn
  off the power until the upload is complete !!!" (The SDS100 readme adds: battery fully charged.)
- "After the process is finished, these firmware files will be automatically deleted from the
  'firmware' folder." (Home session 2 item (c), from Uniden; still to see on hardware.)
- Pairing: the 1.23.15 readme says a MAIN downgrade must take its SUB down "at the same time"; the
  1.03.05 SUB readme says it "is compatible with main V1.23.05 and above".
- The same SUB version is the same bytes under both names: `SDS-100-SUB_V1_03_05.firm` and
  `SDS200-SUB_V1_03_05.firm` both have SHA-256 `38f4a3bb…0f189f0`, matching what the FTP server
  showed for 1.03.15.


## Firmware pins (recorded 2026-12-16 from a second network, not home)

Uniden's server is plain FTP (AUTH TLS answered `534`) and publishes no hashes or signatures, so
MacSDS trusts a firmware image only if its SHA-256 matches a pin (`PinnedFirmware`, the owner's choice
2026-12-16 over an HTTPS lookup or accepting the risk). Pinned, from downloads on 2026-12-16:

| File | Bytes | SHA-256 |
|---|---|---|
| `SDS-100_V1_26_01.bin` | 2,162,688 | `cfb07e720b37f88e58a738d3bd81d25b5d1f4484711167e653be301fbdac7d9a` |
| `SDS200_V1_26_01.bin` | 2,162,688 | `40df3820f6a669add0980953a48ca7b5f95785b2e02dc3fd3a80be930197d40d` |
| `SDS-100-SUB_V1_03_15.firm` | 90,464 | `c8fbee4370589ee801ee8bdf97f4476f7cf5d6362add850a13810b0750520909` |
| `SDS200-SUB_V1_03_15.firm` | 90,464 | same as `SDS-100-SUB_V1_03_15.firm` |

All were fetched from the same network, so the pins still need a second fetch from home (another
network path) before the first real install. Every MAIN image is 2,162,688 bytes whatever its family,
so name and size alone cannot tell a renamed image of another family; the pin can.

**SUB images are the same bytes for every family.** `SDS-100-SUB`, `SDS200-SUB`, `SDS200E-SUB` and
`SDS100E-SUB` 1.03.15 all hash to `c8fbee43…0909`; `SDS-100-SUB`, `SDS200-SUB` and `USDS100-SUB`
1.03.06 all hash to `8fdc06fe…` (90,000 bytes). Every one is marked `SDS-100-SUB\0` at offset 0 and
at the start of its last 32 bytes. So the mark proves the container format, not the family (the
task 8 check assumed it named the family and would have rejected the genuine SDS200 SUB).
