# Kinglet CI

Nightly, on our own machines, no hosted minutes. Two jobs:

| Job | Machine | What | When |
|---|---|---|---|
| `rust` | Linux | The forks' test suites at the commits Kinglet pins, every suite without network | 02:30 |
| `ios` | Mac, logged in | `bootstrap.sh`, xcodegen, KingletKit tests on simulator `kinglet-ci`, `licenses.py --check`, `strings.sh --check`, app for simulator and Release for devices, unsigned, and `privacy.sh` on the Release binary | 03:15 |

A commit that passed is not tested again for 7 days. Every run, skipped or not, writes
`~/kinglet-ci/reports/<time>-<job>.md` and `latest-<job>.md`; a missing report means CI did
not run (on the Mac: nobody logged in since a restart). Logs are in `~/kinglet-ci/logs/`.

`ios` also runs `HostileServerTests` against `scripts/hostile-server.py`, a local server with
the right certificate that lies. Unlike the live step, a failure there fails the job.

`ios` also runs `LiveServerTests` against your own Electrum server, named in
`~/kinglet-ci/live-server` (one line, e.g. `ssl://192.168.1.10:50002`) or `KINGLET_LIVE_SERVER`: read-only requests, nothing runs on that machine. The
result shows "live server down" when the port does not answer and "live server FAIL" when
the tests fail; neither fails the job, and such a run is tried again the next night.

`privacy.sh` fails when the Release binary uses a required-reason API (file timestamps,
disk space, boot time, keyboards, UserDefaults) that `App/Resources/PrivacyInfo.xcprivacy`
does not declare; a new dependency can start calling one. Run it by hand on any built
`.app`.

## Setting up a machine

1. Clone: `git clone https://github.com/kingletwallet/kinglet-ios ~/kinglet-ci/kinglet`.
   All the repositories are public, so no key is needed.
2. Schedule:
   - Linux (needs `loginctl enable-linger`, rustup, and unprivileged user namespaces):
     `cp scripts/ci/kinglet-ci-rust.{service,timer} ~/.config/systemd/user/ && systemctl --user enable --now kinglet-ci-rust.timer`
   - Mac (needs Xcode, `brew install rustup xcodegen`, `rustup default stable`):
     `sed "s|HOME/|$HOME/|g" scripts/ci/local.kinglet.ci-ios.plist > ~/Library/LaunchAgents/local.kinglet.ci-ios.plist && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.kinglet.ci-ios.plist`

Run now: `systemctl --user start kinglet-ci-rust` or
`launchctl kickstart gui/$(id -u)/local.kinglet.ci-ios`; add `KINGLET_CI_FORCE=1` to
`run.sh` to test a commit that already passed.
