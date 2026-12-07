#!/bin/zsh
# Step 3: make the Xcode that runs on this Mac build with the newer SDKs.
#
# The Xcode build system only resolves SDKs that sit in its own platform folders.
# This adds a symlink to each SDK of the set make-sdk.sh prepared there; as the
# newest SDK of its platform, each becomes the default. Xcode keeps its name.
#
# It is one transaction (lib/state.sh): the set becomes the one in use, the links
# are added, Xcode must list the new macOS SDK and a small Swift program must build
# and run with it. If anything fails or the script is stopped, every change is
# undone and the set used before stays in use. Names in Xcode that are already
# taken stop the change before it starts; Overtime never replaces them.
# scripts/sdk-switch.sh off (the switch in the app) takes the links out again.
#
# Legal boundaries (see LEGAL.md):
#   * Works only with an Xcode the user installed themselves under Apple's license.
#   * The change stays on this Mac. Never upload, share or redistribute the result.
#   * Nothing from Xcode is contained in this repository.
set -euo pipefail
source "${0:A:h}/../lib/common.sh"
source "${0:A:h}/../lib/state.sh"
ot_require_intel
ot_load
xcode=${OT_HOST_XCODE:A}
[[ -d $xcode/Contents/Developer ]] || ot_die "Xcode not found: $xcode"
set_id=${OT_RUN_ID:-${OT_STAGED_ID:-}}
[[ -n $set_id ]] || set_id=$(ot_current_id)
[[ -n $set_id || -f $OT_HOME/sdk.env ]] || ot_die "run scripts/make-sdk.sh first"

# An Xcode from the App Store belongs to the system; the one from Apple's .xip
# download belongs to the user who unpacked it.
sdks=$(ot_platform_sdks "$xcode" MacOSX)
[[ -w $sdks ]] \
    || ot_die "${xcode:t} cannot be changed by $USER (it belongs to $(stat -f %Su "$xcode")). Use an Xcode unpacked from Apple's .xip download instead."
# macOS can also block changes to other apps ("App Management" privacy setting).
probe="$sdks/.overtime-probe-$$"
ln -s /dev/null "$probe" 2>/dev/null \
    || ot_die "macOS blocked changes to ${xcode:t}. Allow Overtime (or your Terminal app, for the scripts) under System Settings > Privacy & Security > App Management, then try again."
rm -f -- "$probe"

# Earlier versions made a separate copy of Xcode instead (clone.env).
OT_UNUSED_COPY=
if [[ -n ${OT_XCODE_CLONE:-} && ${OT_XCODE_CLONE:A} != "$xcode" && -d $OT_XCODE_CLONE ]]; then
    OT_UNUSED_COPY=$OT_XCODE_CLONE
    ot_info "the Xcode copy made by an earlier Overtime version is no longer needed: $OT_UNUSED_COPY"
fi

ot_apply "$xcode" "$set_id" on build
[[ $(ot_env_value "$OT_HOME/staged.env" OT_STAGED_ID 2>/dev/null) != "$set_id" ]] || rm -f -- "$OT_HOME/staged.env"
rm -f -- "$OT_HOME/clone.env"
ot_load
ot_info "ready: ${xcode:t} builds with the SDKs $OT_SDK_VERSION (restart it if it is open)"
