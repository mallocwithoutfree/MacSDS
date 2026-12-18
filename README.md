<p align="center"><img src="docs/images/macsds-icon.png" width="128" height="128" alt="MacSDS icon: a radar scope with an amber sweep"></p>

# MacSDS

Native macOS app for the Uniden SDS100 and SDS200 scanners: live control over USB or Ethernet,
SDS200 network audio, and database and firmware updates without Uniden's Windows-only Sentinel.

Download (macOS 27, Apple silicon): https://bigjim.tv/code/macsds

Version 0.1.0. Tried on an SDS100 and an SDS200 (firmware 1.26.01). What is known about the
scanners and their protocol, with sources, is in `docs/research/`.

## Build

Requires macOS 27 or later and Xcode 27 (Swift 6.4).

```sh
swift build
swift test
```

The app: `cd App && xcodegen generate`, then build the `MacSDS` scheme. A release disk image
(app, `sdscard`, `sdscap`, read-me, licenses): `tools/release/make-dmg.sh` writes
`dist/MacSDS-<version>.dmg`.

## License

GPL-3.0-or-later. See `LICENSE`. Test fixtures in `Tests/Fixtures/third_party/` keep their own
licenses.

Not affiliated with Uniden. Uniden, SDS100, SDS200 and Sentinel are Uniden's trademarks.
