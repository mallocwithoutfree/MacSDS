# Uniden update server transcript

`homepatrol-2026-12-16.jsonl`: two sessions against `ftp.homepatrol.com:21` (Microsoft FTP Service),
recorded 2026-12-16 from a second Mac by a throwaway Python client (not MacSDS code). Read-only.

Format (`macsds.ftp-transcript` version 1): line 1 is a header; each later line is one event.

- `{"dir": "tx"|"rx", "line": ...}`: one control-channel line, verbatim, without CRLF.
- `{"data": <command>, "text": ...}`: what came over the data connection for `NLST`/`LIST`, verbatim
  (CRLF line ends).
- `{"data": <command>, "bytes": n, "sha256": ...}`: a `RETR`; the file itself is not committed
  (Uniden firmware, copyright). Its hash is recorded so a later download can be compared.
- `{"connection": true|false}`, `{"note": ...}`. Every event has `delay_ms` since the previous one.

**Masked:** the `USER` and `PASS` arguments (`****`). The login is never committed (plan ground rules).

Session 1: a deliberately wrong password (`530 User cannot log in.`).
Session 2: `SYST`, `FEAT`, `TYPE I`, `PWD`, `CWD /BCDx36HP`, `NLST`, `LIST`, `SIZE`/`MDTM` on a real
file and a missing one, `RETR` of `SDS-100-SUB_V1_03_15.firm` (90,464 bytes, equal to `SIZE`),
`RETR` of a missing file, then `PASV` + `NLST <file>`.

What it shows:

- `EPSV` works (`229 ... (|||port|)`). `PASV` advertises the server's public address
  (172.108.246.101, which is what `ftp.homepatrol.com` resolves to).
- The data connection is opened before the command, so the server answers `125 Data connection
  already open` or `150 Opening BINARY mode data connection`, then `226` after the data closes.
- `550` replies end with a trailing space.
- `LIST` is MS-DOS style with two-digit years reaching back to 2013 (`02-06-15  09:08AM`), times in
  the server's unknown local zone. `MDTM` gives a full UTC time (`213 20251017200150`).
- `FEAT` advertises `AUTH TLS`, but a separate probe (not in this file) got `534 Local policy on
  server does not allow TLS secure connections.` Plain FTP is the only option.

## `homepatrol-2026-12-16-downloads.jsonl`

Recorded the same day by the same throwaway client: the same two sessions, plus `SIZE`, `MDTM` and
`RETR` of `SDS-100_V1_26_01.bin` (2,162,688 bytes, MDTM 2026-03-26 15:58:58 UTC) and
`MasterHpdb_12_13_2026.gz` (12,643,053 bytes, MDTM 2026-12-13 20:36:54 UTC). Sizes and SHA-256
hashes only; the files are not committed. The master was read whole by `sdscard db inspect` (705,072
records, every check passed). Used by the update-command tests.
