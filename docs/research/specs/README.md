# Uniden specifications

The PDFs are Uniden's copyrighted documents and are NOT committed (`.gitignore` excludes them). After a
clone, download them into this folder and check the SHA-256 values below:

```sh
cd docs/research/specs
B=https://info.uniden.com/twiki/pub/UnidenMan4
curl -fLO $B/SDS100FirmwareUpdate/SDS100_RemoteCommand_Specification_V1_02.pdf
curl -fLO $B/SDS200FirmwareUpdate/SDS200_Virtual_Serial_on_Network_Specification_V1_00.pdf
curl -fLO $B/SDS200FirmwareUpdate/RTSP.pdf
curl -fLO $B/SDS200FirmwareUpdate/SDS200_FontData_V1_00.pdf
curl -fLO $B/SDS200FirmwareUpdate/SDSx00_File_Specification_V1_08.pdf
shasum -a 256 *.pdf
```

Downloaded 2026-12-15 from Uniden's firmware pages (info.uniden.com/twiki/bin/view/UnidenMan4/
SDS100FirmwareUpdate and .../SDS200FirmwareUpdate). Uniden marks the command spec "For Internal Use
Only" in its footer but publishes it openly on those pages.

| File | Version | Date | SHA-256 |
|---|---|---|---|
| SDS100_RemoteCommand_Specification_V1_02.pdf | 1.02 | 2023-12-22 | 404db1674d487902461603de1aaeccec4516f0c8627fdf2fc714a15994411668 |
| SDS200_Virtual_Serial_on_Network_Specification_V1_00.pdf | 1.00 | 2019-01-23 | 0c303440635309c8e135f3e45452bfcb003fab31565d7ef30526835d388156f1 |
| RTSP.pdf | (none) | (none) | e078916bba0596fbd28011cac856081cba4c5f31acf992cc5b33224fe4f58def |
| SDS200_FontData_V1_00.pdf | 1.00 | | be350600d11aa25c374147ce53b0af0644fed6eadc5de1295197cdc138a7ea3a |
| SDSx00_File_Specification_V1_08.pdf | 1.08 | 2025-10-16 | 25055c42760671ba6e0c727ea4e8015e9db908987ad730746c2c3820f58e04e1 |

Notes:
- The command spec covers BOTH models. Uniden also posts it as
  `SDS200FirmwareUpdate/SDS200_RemoteCommand_Specification_V1_02.pdf`; that file is byte-identical, so
  only one copy is kept.
- FontData: character codes for non-ASCII display characters (needed by the display mirror).
- File Specification: microSD layout and the text formats of HPDB, favorites, profile and other files.
  Needed for database updates (added to scope 2026-12-15).
