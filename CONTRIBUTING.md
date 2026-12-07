# Contributing to Overtime

Thanks for helping. The most useful contribution needs no code at all: try Overtime on
your Intel Mac and [report the result](https://github.com/0xfel1x/overtime-x86/issues/new?template=working-setup.yml),
including whether your original build still worked after switching back. `ot-sdk report`
prints most of what the form asks for, without personal paths.

## Ground rules

- **No Apple software in the repository.** No SDK files, `.tbd` or `.swiftinterface`
  files, Xcode components or Apple artwork, not even in tests or screenshots. See
  [LEGAL.md](LEGAL.md); `.gitignore` keeps the usual ones out.
- **Never change what Overtime did not make.** Every change outside
  `~/Library/Developer/Overtime` goes through a transaction step in
  [lib/state.sh](lib/state.sh) (`ot_tx`) and is recorded in the manifest, and it is only
  undone while it is unchanged. A new kind of change needs a step with an undo that is
  harmless when the step never happened.
- **The scripts decide the state, the app shows it.** New checks belong in
  [lib/doctor.sh](lib/doctor.sh); the app reads `ot-sdk status --json` through
  [App/Diagnosis.swift](App/Diagnosis.swift).
- Scripts are zsh with `set -euo pipefail`. Comments explain why, in plain English.

## Tests

| Command | When |
| --- | --- |
| `tests/state/run.sh` | Every change to the scripts. Runs anywhere, without Apple SDKs, in a fake Xcode. `tests/state/run.sh rollback legacy` runs single tests. |
| `scripts/build-app.sh` | Every change to the app. |
| `tests/tools/run.sh`, `tests/macros/run.sh` | Before a release, on a real Intel Mac with Overtime set up, followed by `ot-sdk off` and a build of a project with the original SDK. |

A change to the way Overtime changes Xcode needs a test in `tests/state/run.sh`: the
change, its undo, and the state after a failure at every step (`OT_TEST_FAIL_AT`).

GitHub Actions runs the state tests, a syntax check and the app build for every pull
request on GitHub's own runners. The workflow "Intel release check" runs the real build
tests on the maintainer's Intel Mac; it is started by hand for reviewed code only, never
for pull requests.

## Releases

1. Update `CHANGELOG.md` and the version in `App/Info.plist`.
2. Run all tests above on an Intel Mac, including switching back.
3. `scripts/build-app.sh --zip` packs the app and writes a SHA-256 checksum with the
   commit it was built from. Publish both, together with the result of the Intel tests.

## Good first contributions

- A clearer message when a simulator runtime is missing, with the exact component to
  install in Xcode > Settings > Components.
- A documented test on another macOS or Xcode version from the table in the README.
- A test in `tests/state` for a situation that is not covered yet.

Each should say what result is expected and which local command shows it.
