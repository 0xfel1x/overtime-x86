#!/bin/zsh
# Runs all steps in order. The new SDK set becomes the one in use only in the third
# step, after Xcode accepted it and a test build worked; until then the set used
# before stays in place. scripts/sdk-switch.sh off (ot-sdk off) takes the SDKs out
# of Xcode again, ot-sdk rollback goes back to the set used before.
# build/Overtime.app (scripts/build-app.sh) does the same from a window.
set -euo pipefail
here=${0:A:h}
export OT_RUN_ID=${OT_RUN_ID:-$(date +%Y%m%d-%H%M%S)-$$}
"$here/make-sdk.sh"
"$here/install-toolchain.sh"
"$here/patch-xcode.sh"
"$here/make-xcconfig.sh"
print "\nDone. Add $here:h/bin to PATH, then try: ot-sdk doctor --build"
