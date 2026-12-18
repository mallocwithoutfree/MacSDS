# Captures from sdsctl

Copied 2026-12-15 from github.com/stevenboyd78/sdsctl (commit ebc31d1), `tests/fixtures/replay/`,
under the MIT license in this folder.

| File | What it is |
|---|---|
| `sds100-info.jsonl` | SDS100 over USB: MDL, VER (firmware 1.26.01), VOL, SQL. |
| `sds200-network-recovery-probe.jsonl` | SDS200 over UDP: MDL. Address is the documentation range 192.0.2.25. |

Provenance is not verified: sdsctl does not say whether these are unedited hardware captures. Use them
to test the capture FILE FORMAT, not as evidence of scanner behaviour. `sds100-scanner-info.jsonl` from
the same folder was not copied: it is visibly edited ("Example" names; `Sig="5"` where the spec's range
is 0-4).
