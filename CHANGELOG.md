# Changelog

## 3.1.1 – 2026-12-07

- After switching on or off, iOS builds with a storyboard or xib could fail with "iOS 26.2
  Platform Not Installed" until Xcode's Interface Builder helpers (`ibtoold`) were
  restarted, because they keep the SDKs they started with. Overtime now quits the helpers
  of the Xcode it changed; they start again with the next build. Helpers of other Xcodes
  stay.

## 3.1 – 2026-12-07

### Safer changes to Xcode

- Overtime no longer removes SDK links it did not make. Every change it makes outside its
  own folder is recorded in `manifest.tsv`, and only changes that are still as Overtime
  made them are undone. A link that someone pointed elsewhere stays as it is.
- Nothing in Xcode is replaced: if the name of the new macOS SDK is already taken, the
  setup stops before anything is changed; another platform whose name is taken is left out.
- Setup, switching, rollback and repair are transactions. Each step is written to a journal
  before it is taken, one lock lets only one change run at a time, and a failure, a stop
  from the window or Ctrl-C undoes every step. A process that was killed is reported, and
  `ot-sdk repair` rolls its change back.
- A setup prepares the new SDKs as a separate SDK set. The set in use stays until Xcode
  lists the new SDK and a small Swift program built with it runs; the set used before is
  kept for `ot-sdk rollback`.
- Xcode is no longer renamed to "Xcode SDK <version>". Setups made with 3.0 are taken over
  at the first switch, and Xcode gets its name back.
- Simulator runtime pairings: the pairing Overtime replaces is recorded and restored when
  switching off; a pairing changed since is left alone.

### Status and diagnosis

- `ot-sdk status` reports `active`, `disabled`, `degraded`, `broken` or `busy` and checks
  link targets, SDK copies, the toolchain and interrupted changes. Version 3.0 reported
  "on" for a link to a missing SDK. `--json` gives the same result to scripts and the app.
  **Changed:** `status` no longer prints `on`/`off`, and it exits with 1 when broken.
- New commands: `ot-sdk doctor [--build]`, `verify`, `repair [--dry-run]`, `rollback`,
  `list`, `report` (without user name, home folder or device IDs) and
  `uninstall [--dry-run]`, which keeps the Swift toolchains.

### App

- Switching runs in the background; the window stays usable and offers to stop a change
  that takes long. It shows the combination in use (for example "Xcode 26.3 + macOS SDK
  27.2"), its state, the last test build, a Test Build button and, when something is
  wrong, a repair to review before anything changes.
- An Xcode with SDK links to other places is no longer taken for one Overtime prepared.

### Setup

- The Swift download retries once with a fresh cache key after a cached HTTP 404 from
  swift.org's download servers, which happens shortly after a Swift release.
- The project settings (`config/local.xcconfig`) are written after the new SDKs are in use.

### Repository

- `tests/state`: fast tests of switching, foreign links, conflicts, a failure after every
  single step, killed processes, two changes at once, rollback, the 3.0 takeover, status
  and repair, in a fake Xcode without any Apple SDK.
- GitHub Actions, `CONTRIBUTING.md`, issue forms for problems and working setups, release
  checksums from `scripts/build-app.sh --zip`.
- README: what was tested, how to switch back, the new commands; `x86_64` instead of the
  typo `x64_x86`.

## 3.0

See the [release notes on GitHub](https://github.com/0xfel1x/overtime-x86/releases).
