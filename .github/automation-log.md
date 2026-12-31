# Automation audit log

One row per automation event, appended by `scripts/ci/automation-log.sh` and never rewritten.

- `upstream` - the daily watch detected a new upstream release and built it.
- `release` - that build was published as a release.
- `platform` - a push to `main` changed `platform/`, `initramfs/`, `VERSION` or the upstream pin.
- `failure` - a stage of the automatic release failed.

The table header is fixed: a reader parses this file, and a column that moves breaks the reader.
The keepalive line lives in `keepalive.log` next to this file: a monthly heartbeat is not an event.

| time | event | detail | result | link |
| --- | --- | --- | --- | --- |
| 2026-12-31T02:02:47Z | upstream | version 25.12.3 (pin 25.12.3 -> 25.12.3) | released | https://github.com/planetarium1001/n5105-btrfs-ab-firmware/releases/tag/25.12.3 |
| 2026-12-31T02:02:47Z | release | version 25.12.3, 4 asset(s) | published | https://github.com/planetarium1001/n5105-btrfs-ab-firmware/releases/tag/25.12.3 |
