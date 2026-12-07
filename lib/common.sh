# Overtime shared settings. Sourced (zsh) by every script and wrapper.
# Nothing here contains or redistributes Apple software: all inputs come from
# the Xcode installations already present on the user's own Mac.

OT_ROOT=${OT_ROOT:-${${(%):-%x}:A:h:h}}
# Generated local state (SDK copies, *.env files). Never part of the repository.
OT_HOME=${OT_HOME:-$HOME/Library/Developer/Overtime}
# Xcode paths chosen during the last setup; used as defaults so the wrappers keep
# working when the Xcodes are not in the standard places. The environment wins.
[[ -f $OT_HOME/xcode.env ]] && source "$OT_HOME/xcode.env"
# Xcode that runs on this Intel Mac. Provides ld, codesign, actool, ibtool.
OT_HOST_XCODE=${OT_HOST_XCODE:-${OT_SAVED_HOST_XCODE:-/Applications/Xcode.app}}
# Newer, Apple-silicon-only Xcode. Only its SDK (headers, .tbd, .swiftinterface) is used.
OT_NEW_XCODE=${OT_NEW_XCODE:-${OT_SAVED_NEW_XCODE:-/Applications/Xcode-27.app}}
OT_TOOLCHAINS_DIR=${OT_TOOLCHAINS_DIR:-$HOME/Library/Developer/Toolchains}
# Developer ID team of the official swift.org installer packages.
OT_SWIFT_TEAM_ID=V9AUD2URP3

ot_die() { print -u2 "overtime: $*"; exit 1; }
ot_info() { print "overtime: $*"; }

# Load results of earlier steps (sdk.env, toolchain.env, patch.env) if present.
ot_load() {
    local f
    for f in "$OT_HOME"/*.env(N); do source "$f"; done
}

# Fail early on the wrong machine type. OT_TEST_ARCH stands in for the machine type
# in the state tests (tests/state), which also run on Apple silicon.
ot_require_intel() {
    local arch=${OT_TEST_ARCH:-$(uname -m)}
    [[ $arch == x86_64 ]] || ot_die "this tool targets Intel Macs (x86_64); this machine is $arch"
}
