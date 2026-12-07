#!/bin/zsh
# Fast tests of how Overtime changes, records, checks and undoes things in Xcode.
#
#   tests/state/run.sh [test name ...]
#
# They run in a temporary folder with a fake Xcode and stand-ins for xcodebuild,
# xcrun simctl, defaults and the compilers (tests/state/stubs). So they need no
# Apple SDK download, never touch a real Xcode or Xcode's real preferences, and
# also run on Apple silicon. The paths contain spaces and an apostrophe on purpose.
set -uo pipefail
here=${0:A:h}
root=${here:h:h}

unset -m 'OT_*' 'STUB_*'
base=$(mktemp -d)
trap 'rm -rf -- "$base"' EXIT
T="$base/Overtime's tests"
export OT_HOME="$T/home/Overtime"
export OT_ROOT="$T/root"
export OT_TOOLCHAINS_DIR="$T/Toolchains"
export OT_HOST_XCODE="$T/Apps/Felix's Xcode.app"
export OT_NEW_XCODE="$T/Apps/Xcode-27.app"
export OT_SDK_PLATFORMS="MacOSX iPhoneOS AppleTVOS"
export OT_LSREGISTER=/usr/bin/true
export OT_TEST_ARCH=x86_64
export OT_LOCK_WAIT=30
export STUB_STATE="$T/stub-state"
export PATH="$here/stubs/bin:$PATH"
[[ $OT_HOME == "$base"/* ]] || { print -u2 "refusing to run outside the temporary folder"; exit 1; }

passed=0 failed=0 test_name=
fail_test() { (( ++failed )); print -u2 "  FAIL [$test_name] $*"; }
expect() {  # <description> <command...>
    if "${@:2}" >"$T/last.log" 2>&1; then (( ++passed )); return 0; fi
    fail_test "$1"
    sed 's/^/    | /' "$T/last.log" | tail -8 >&2
    return 1
}
expect_not() {  # <description> <command...>
    if "${@:2}" >"$T/last.log" 2>&1; then fail_test "$1 (succeeded)"; else (( ++passed )); fi
}
expect_eq() {  # <description> <expected> <actual>
    if [[ $2 == "$3" ]]; then (( ++passed )); else fail_test "$1: expected [$2], got [$3]"; fi
}
expect_in() {  # <description> <text> <haystack>
    if [[ $3 == *"$2"* ]]; then (( ++passed )); else fail_test "$1: [$2] not in [${3[1,400]}]"; fi
}
expect_same() {  # <description> <snapshot before> <snapshot after>
    if [[ $2 == "$3" ]]; then (( ++passed )); return 0; fi
    fail_test "$1"
    diff <(print -r -- "$2") <(print -r -- "$3") | head -20 | sed 's/^/    | /' >&2
    return 1
}

ot() { "$root/bin/ot-sdk" "$@"; }
state() { ot status --json 2>/dev/null | plutil -extract state raw -o - - 2>/dev/null; }
keep_json() { ot "$@" --json > "$base/json/$test_name-$1-$RANDOM.json" 2>/dev/null; }  # for the app's decoder
sdks_dir() { print -r -- "$OT_HOST_XCODE/Contents/Developer/Platforms/$1.platform/Developer/SDKs"; }
name_of() { plutil -extract CFBundleName raw "$OT_HOST_XCODE/Contents/Info.plist"; }

plist() {  # <file> <key> <value> ...: a property list with string values
    local file=$1
    shift
    mkdir -p -- "${file:h}"
    plutil -create xml1 "$file"
    while (( $# >= 2 )); do
        plutil -insert "$1" -string "$2" "$file"
        shift 2
    done
}

make_host_xcode() {
    local x=$OT_HOST_XCODE p c d bin
    plist "$x/Contents/Info.plist" CFBundleIdentifier com.apple.dt.Xcode CFBundleShortVersionString 26.3 CFBundleName Xcode
    plist "$x/Contents/version.plist" ProductBuildVersion 17C529
    bin=$x/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
    mkdir -p "$bin"
    cp "$here/stubs/tools/clang" "$bin/clang"
    print '#!/bin/sh' > "$bin/ld" && chmod +x "$bin/ld"
    for p c in MacOSX macosx iPhoneOS iphoneos AppleTVOS appletvos; do
        d=$(sdks_dir $p)
        plist "$d/$p.sdk/SDKSettings.plist" Version 26.2 CanonicalName ${c}26.2
        ln -s "$p.sdk" "$d/${p}26.2.sdk"
    done
}

make_new_xcode() {  # <SDK version>
    local v=$1 p c sdk
    rm -rf -- "$OT_NEW_XCODE"
    for p c in MacOSX macosx iPhoneOS iphoneos AppleTVOS appletvos; do
        sdk=$OT_NEW_XCODE/Contents/Developer/Platforms/$p.platform/Developer/SDKs/$p.sdk
        plist "$sdk/SDKSettings.plist" Version "$v" CanonicalName "$c$v"
        plutil -insert DefaultProperties -dictionary "$sdk/SDKSettings.plist"
        plist "$sdk/System/Library/CoreServices/SystemVersion.plist" ProductBuildVersion "25B${v//./}${p[1]}"
        mkdir -p "$sdk/usr/lib/swift/Swift.swiftmodule"
        print '// swift-compiler-version: Apple Swift version 6.3 (swiftlang-6.3.0.1.1 clang-1700.6.1.1)' \
            > "$sdk/usr/lib/swift/Swift.swiftmodule/x86_64-apple-macos.swiftinterface"
        print 'targets: [ x86_64-macos, arm64e-macos, arm64e.x1-macos ]' > "$sdk/usr/lib/libcheck.tbd"
    done
}

make_toolchain() {
    local tc=$OT_TOOLCHAINS_DIR/swift-6.3-RELEASE.xctoolchain
    mkdir -p "$tc/usr/bin"
    cp "$here/stubs/tools/swiftc" "$tc/usr/bin/swiftc"
    : > "$tc/usr/bin/swift-frontend"
    plist "$tc/Info.plist" CFBundleIdentifier org.swift.63
}

reset_fixture() {
    rm -rf -- "$T"
    mkdir -p "$base/json" "$STUB_STATE/defaults" "$T/Other SDKs/Foreign.sdk"
    make_host_xcode
    make_new_xcode 27.2
    make_toolchain
    print '{ "runtimes" : [ { "isAvailable" : true, "version" : "26.3.1", "buildversion" : "23D8133", "platform" : "iOS" } ] }' \
        > "$STUB_STATE/runtimes.json"
    print 24A100 > "$STUB_STATE/defaults/IDEPlatformsFirstLaunchPresentedSDKVersions-macosx"
    mkdir -p "$OT_ROOT"
}

setup_as() {  # <set id>: the whole setup with the fake Xcodes
    OT_RUN_ID=$1 "$root/scripts/setup.sh"
}

stage_as() {  # <set id>: the first two steps only
    OT_RUN_ID=$1 "$root/scripts/make-sdk.sh" && OT_RUN_ID=$1 "$root/scripts/install-toolchain.sh"
}

# Everything Overtime may change: Xcode's SDK folders and name, $OT_HOME, the
# runtime pairings and preferences of the stand-ins.
snapshot() {
    local l x
    local -a items
    for x in "$T"/Apps/*.app(N); do
        [[ $x == "$OT_NEW_XCODE" ]] && continue
        print -r -- "name ${x:t}: $(plutil -extract CFBundleName raw "$x/Contents/Info.plist") / $(plutil -extract CFBundleDisplayName raw "$x/Contents/Info.plist" 2>/dev/null)"
        for l in "$x"/Contents/Developer/Platforms/*.platform/Developer/SDKs/*(N); do
            if [[ -L $l ]]; then print -r -- "${l#$T/} -> $(readlink -- "$l")"; else print -r -- "${l#$T/}"; fi
        done
    done
    for l in "$OT_HOME"/*(N); do
        if [[ -L $l ]]; then
            print -r -- "home ${l:t} -> $(readlink -- "$l")"
        elif [[ -f $l ]]; then
            print -r -- "home ${l:t}:"
            cat -- "$l"
        else
            items=("$l"/*(N:t))
            print -r -- "home ${l:t}/: $items"
        fi
    done
    for l in "$STUB_STATE"/match.*(N) "$STUB_STATE"/defaults/*(N); do
        print -r -- "stub ${l:t}: ${(f)$(<"$l")}"
    done
}

# --- Tests

test_setup() {
    reset_fixture
    expect "setup succeeds" setup_as set1
    expect_eq "state" active "$(state)"
    keep_json status
    expect_eq "macOS SDK link" "$OT_HOME/MacOSX.sdk" "$(readlink -- "$(sdks_dir MacOSX)/MacOSX27.2.sdk")"
    expect_eq "iOS SDK link" "$OT_HOME/iPhoneOS.sdk" "$(readlink -- "$(sdks_dir iPhoneOS)/iPhoneOS27.2.sdk")"
    expect_eq "stable link to the set in use" current/MacOSX.sdk "$(readlink -- "$OT_HOME/MacOSX.sdk")"
    expect_eq "set in use" sdks/set1 "$(readlink -- "$OT_HOME/current")"
    expect_eq "Xcode keeps its name" Xcode "$(name_of)"
    expect_eq "iOS SDK paired with the installed runtime" 23D8133 "$(<"$STUB_STATE/match.iphoneos27.2")"
    expect "no tvOS pairing without a tvOS runtime" test ! -e "$STUB_STATE/match.appletvos27.2"
    expect "SDK marked as presented" grep -qx 25B272M "$STUB_STATE/defaults/IDEPlatformsFirstLaunchPresentedSDKVersions-macosx"
    expect "toolchain recorded in the SDK copy" grep -q org.swift.63 "$OT_HOME/sdks/set1/MacOSX.sdk/SDKSettings.plist"
    expect "xcconfig points at the stable link" grep -q "SDKROOT = $OT_HOME/MacOSX.sdk" "$OT_ROOT/config/local.xcconfig"
    expect "tbd stubs adjusted" grep -q 'i386-macos' "$OT_HOME/sdks/set1/MacOSX.sdk/usr/lib/libcheck.tbd"
    expect "status JSON is valid" zsh -c "$root/bin/ot-sdk status --json | plutil -convert json -o /dev/null -"
    expect_eq "full doctor: missing tvOS runtime is optional" degraded \
        "$(ot doctor --json 2>/dev/null | plutil -extract state raw -o - -)"
    keep_json doctor
    expect "verify builds and runs" ot verify
    expect_eq "last test build recorded" passed "$(plutil -extract result raw "$OT_HOME/verify.json")"
    expect "staged.env removed" test ! -e "$OT_HOME/staged.env"
}

test_foreign_links() {
    reset_fixture
    local d=$(sdks_dir MacOSX) di=$(sdks_dir iPhoneOS) before i
    ln -s "$T/Other SDKs/Foreign.sdk" "$d/MacOSX99.0.sdk"
    ln -s MacOSX.sdk "$d/Custom.sdk"
    mkdir "$d/Real27.9.sdk"
    expect "setup succeeds" setup_as set1
    ln -sfn "$T/Other SDKs/Foreign.sdk" "$di/iPhoneOS27.2.sdk"   # someone points Overtime's link elsewhere
    foreign() { ls -l "$d/MacOSX99.0.sdk" "$d/Custom.sdk" "$di/iPhoneOS27.2.sdk" | awk '{ print $9, $10, $11 }'; ls -d "$d/Real27.9.sdk"; }
    before=$(foreign)
    for i in 1 2; do
        expect "off, cycle $i" ot off
        expect "on, cycle $i" ot on
    done
    expect "off at the end" ot off
    expect_eq "other entries unchanged after two cycles" "$before" "$(foreign)"
    expect "Overtime's own macOS link is gone" test ! -e "$d/MacOSX27.2.sdk"
    expect_in "the re-pointed link is reported" "left out" "$(ot on 2>&1)"
}

test_conflict_stops() {
    reset_fixture
    local before
    expect "preparing a set" stage_as set1
    ln -s "$T/Other SDKs/Foreign.sdk" "$(sdks_dir MacOSX)/MacOSX27.2.sdk"
    before=$(snapshot)
    expect_not "activation stops at a taken name" env OT_RUN_ID=set1 "$root/scripts/patch-xcode.sh"
    expect_in "reason" "not made by Overtime, so nothing was changed" "$(<"$T/last.log")"
    expect_same "nothing changed" "$before" "$(snapshot)"
}

test_status() {
    reset_fixture
    local tc=$OT_TOOLCHAINS_DIR/swift-6.3-RELEASE.xctoolchain
    expect "setup succeeds" setup_as set1
    mv "$OT_HOME/sdks/set1" "$T/moved"
    expect_eq "SDK copy gone" broken "$(state)"
    keep_json status
    expect_not "status exits with 1 when broken" ot status
    mv "$T/moved" "$OT_HOME/sdks/set1"
    ln -sfn "$T/Other SDKs/Foreign.sdk" "$(sdks_dir MacOSX)/MacOSX27.2.sdk"
    expect_eq "link points elsewhere" broken "$(state)"
    ln -sfn "$OT_HOME/MacOSX.sdk" "$(sdks_dir MacOSX)/MacOSX27.2.sdk"
    mv "$tc" "$T/moved-toolchain"
    expect_eq "toolchain missing" broken "$(state)"
    mv "$T/moved-toolchain" "$tc"
    mkdir -p "$OT_HOME/tx" && print '# overtime journal 1' > "$OT_HOME/tx/journal"
    expect_eq "interrupted change" broken "$(state)"
    rm -rf -- "$OT_HOME/tx"
    rm -f -- "$(sdks_dir AppleTVOS)/AppleTVOS27.2.sdk"
    expect_eq "optional platform link missing" degraded "$(state)"
    keep_json status
    expect "repair" ot repair
    expect_eq "repaired" active "$(state)"
    expect "the link is back" test -L "$(sdks_dir AppleTVOS)/AppleTVOS27.2.sdk"
}

test_fault_injection() {
    reset_fixture
    local before n out
    expect "first setup" setup_as set1
    make_new_xcode 27.3
    expect "preparing an update" stage_as set2
    before=$(snapshot)
    for (( n = 1; n <= 80; n++ )); do
        if OT_TEST_FAIL_AT=$n OT_RUN_ID=set2 "$root/scripts/patch-xcode.sh" > "$T/last.log" 2>&1; then
            break
        fi
        expect_same "state restored after a failure at step $n of the update" "$before" "$(snapshot)" || break
    done
    (( n > 12 )) && (( ++passed )) || fail_test "only $n steps were tested"
    expect_eq "update finally in use" sdks/set2 "$(readlink -- "$OT_HOME/current")"
    expect_eq "old set kept for rollback" sdks/set1 "$(readlink -- "$OT_HOME/previous")"
    expect "new link name" test -L "$(sdks_dir MacOSX)/MacOSX27.3.sdk"
    expect "old link name gone" test ! -e "$(sdks_dir MacOSX)/MacOSX27.2.sdk"

    before=$(snapshot)
    for (( n = 1; n <= 40; n++ )); do
        OT_TEST_FAIL_AT=$n ot off > "$T/last.log" 2>&1 && break
        expect_same "state restored after a failure at step $n of switching off" "$before" "$(snapshot)" || break
    done
    (( n > 3 )) && (( ++passed )) || fail_test "switching off: only $n steps were tested"
    expect_eq "off" disabled "$(state)"
    keep_json status
}

test_kill_and_repair() {
    reset_fixture
    local before n
    expect "setup succeeds" setup_as set1
    expect "off" ot off
    before=$(snapshot)
    for n in 1 4 7; do
        OT_TEST_FAIL_AT=$n OT_TEST_FAIL_MODE=kill ot on > "$T/last.log" 2>&1
        expect_eq "killed at step $n" 137 $?
        expect_eq "status after a kill at step $n" broken "$(state)"
        expect_not "no new change before the repair" ot on
        expect_in "dry run explains" "Undo the interrupted change" "$(ot repair --dry-run 2>&1)"
        expect "repair" ot repair
        expect_same "state as before the interrupted change (step $n)" "$before" "$(snapshot)"
    done
    expect "on after the repairs" ot on
    expect_eq "active" active "$(state)"
}

test_concurrent() {
    reset_fixture
    local a b
    expect "setup succeeds" setup_as set1
    expect "off" ot off
    ot on > "$T/a.log" 2>&1 & a=$!
    ot on > "$T/b.log" 2>&1 & b=$!
    wait $a; expect_eq "first switch" 0 $?
    wait $b; expect_eq "second switch" 0 $?
    expect_eq "active" active "$(state)"
    expect_eq "one link entry per platform" 3 "$(grep -c '^link' "$OT_HOME/manifest.tsv")"
    expect "no journal left" test ! -e "$OT_HOME/tx"

    make_new_xcode 27.3
    setup_as set2 > "$T/a.log" 2>&1 & a=$!
    setup_as set3 > "$T/b.log" 2>&1 & b=$!
    wait $a; expect_eq "first of two setups" 0 $?
    wait $b; expect_eq "second of two setups" 0 $?
    expect_eq "active after two setups" active "$(state)"
    expect_in "one of them in use" "$(readlink -- "$OT_HOME/current")" "sdks/set2 sdks/set3"
    expect_in "the other kept" "$(readlink -- "$OT_HOME/previous")" "sdks/set2 sdks/set3"
}

test_failed_update() {
    reset_fixture
    expect "first setup" setup_as set1
    make_new_xcode 27.3
    STUB_SWIFTC_FAIL=1 setup_as set2 > "$T/last.log" 2>&1
    expect_eq "setup with a failing test build" 1 $?
    expect_eq "still active" active "$(state)"
    expect_eq "old set still in use" sdks/set1 "$(readlink -- "$OT_HOME/current")"
    expect "old link still there" test -L "$(sdks_dir MacOSX)/MacOSX27.2.sdk"
    expect "no new link" test ! -e "$(sdks_dir MacOSX)/MacOSX27.3.sdk"
    STUB_REJECT=macosx27.3 setup_as set3 > "$T/last.log" 2>&1
    expect_eq "setup with an SDK Xcode does not accept" 1 $?
    expect_eq "still active after that" active "$(state)"
    expect_eq "old set still in use after that" sdks/set1 "$(readlink -- "$OT_HOME/current")"
}

test_rollback() {
    reset_fixture
    expect "first setup" setup_as set1
    make_new_xcode 27.3
    expect "second setup" setup_as set2
    expect "rollback" ot rollback
    expect_eq "first set in use" sdks/set1 "$(readlink -- "$OT_HOME/current")"
    expect_eq "second set kept" sdks/set2 "$(readlink -- "$OT_HOME/previous")"
    expect "27.2 link back" test -L "$(sdks_dir MacOSX)/MacOSX27.2.sdk"
    expect "27.3 link gone" test ! -e "$(sdks_dir MacOSX)/MacOSX27.3.sdk"
    expect_eq "active" active "$(state)"
    expect_in "list" "* set1" "$(ot list)"
    expect "off" ot off
    expect "rollback while off" ot rollback
    expect_eq "second set in use again" sdks/set2 "$(readlink -- "$OT_HOME/current")"
    expect_eq "still off" disabled "$(state)"
    expect "no link added" test ! -e "$(sdks_dir MacOSX)/MacOSX27.3.sdk"
}

test_legacy() {
    reset_fixture
    local d=$(sdks_dir MacOSX) di=$(sdks_dir iPhoneOS) src=$OT_NEW_XCODE/Contents/Developer/Platforms
    mkdir -p "$OT_HOME"
    cp -R "$src/MacOSX.platform/Developer/SDKs/MacOSX.sdk" "$OT_HOME/MacOSX27.2-x86.sdk"
    cp -R "$src/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk" "$OT_HOME/iPhoneOS27.2-x86.sdk"
    cp -R "$src/MacOSX.platform/Developer/SDKs/MacOSX.sdk" "$OT_HOME/MacOSX27.1-x86.sdk"
    ln -s MacOSX27.2-x86.sdk "$OT_HOME/MacOSX.sdk"
    ln -s iPhoneOS27.2-x86.sdk "$OT_HOME/iPhoneOS.sdk"
    # As version 3.0 wrote them, but quoted: the test paths contain an apostrophe.
    print -r -- "OT_SDK=${(qq):-$OT_HOME/MacOSX.sdk}
OT_SDK_VERSION=27.2
OT_SDK_CANONICAL=macosx27.2
OT_SWIFT_VERSION=6.3
OT_PLATFORMS='MacOSX iPhoneOS'" > "$OT_HOME/sdk.env"
    print -r -- "OT_TOOLCHAIN=${(qq):-$OT_TOOLCHAINS_DIR/swift-6.3-RELEASE.xctoolchain}
OT_TOOLCHAIN_ID=org.swift.63" > "$OT_HOME/toolchain.env"
    print -r -- "OT_PATCHED_XCODE=${(qq)OT_HOST_XCODE}
OT_XCODE_NAME=Xcode
OT_XCODE_DISPLAY_NAME=Xcode" > "$OT_HOME/patch.env"
    ln -s "$OT_HOME/MacOSX.sdk" "$d/MacOSX27.2.sdk"
    ln -s "$OT_HOME/iPhoneOS.sdk" "$di/iPhoneOS27.2.sdk"
    ln -s "$T/Other SDKs/Foreign.sdk" "$d/MacOSX99.0.sdk"
    plutil -replace CFBundleName -string "Xcode SDK 27.2" "$OT_HOST_XCODE/Contents/Info.plist"
    plutil -insert CFBundleDisplayName -string "Xcode SDK 27.2" "$OT_HOST_XCODE/Contents/Info.plist"
    print 23D8133 > "$STUB_STATE/match.iphoneos27.2"

    expect_eq "3.0 state reads as active" active "$(state)"
    expect "off" ot off
    expect_eq "name restored" Xcode "$(name_of)"
    expect_eq "display name restored" Xcode "$(plutil -extract CFBundleDisplayName raw "$OT_HOST_XCODE/Contents/Info.plist")"
    expect "Overtime's macOS link removed" test ! -e "$d/MacOSX27.2.sdk"
    expect "Overtime's iOS link removed" test ! -e "$di/iPhoneOS27.2.sdk"
    expect_eq "foreign link kept" "$T/Other SDKs/Foreign.sdk" "$(readlink -- "$d/MacOSX99.0.sdk")"
    expect "runtime pairing back to the default" test ! -e "$STUB_STATE/match.iphoneos27.2"
    expect_eq "taken over as an SDK set" sdks/legacy-27.2 "$(readlink -- "$OT_HOME/current")"
    expect "copy moved into the set" test -d "$OT_HOME/sdks/legacy-27.2/MacOSX.sdk"
    expect_eq "disabled" disabled "$(state)"
    expect "on" ot on
    expect_eq "active again" active "$(state)"
    expect_eq "name stays" Xcode "$(name_of)"
    expect "copy of an older version cleaned up" test ! -e "$OT_HOME/MacOSX27.1-x86.sdk"
}

test_runtime_pairing() {
    reset_fixture
    expect "setup succeeds" setup_as set1
    print USER1 > "$STUB_STATE/match.iphoneos27.2"
    expect_in "off leaves a changed pairing alone" "left alone" "$(ot off 2>&1)"
    expect_eq "pairing kept" USER1 "$(<"$STUB_STATE/match.iphoneos27.2")"
    expect "on" ot on
    expect_eq "paired again" 23D8133 "$(<"$STUB_STATE/match.iphoneos27.2")"
    expect "off" ot off
    expect_eq "the earlier pairing is restored" USER1 "$(<"$STUB_STATE/match.iphoneos27.2")"
}

test_xcode_update() {
    reset_fixture
    local p
    expect "setup succeeds" setup_as set1
    for p in MacOSX iPhoneOS AppleTVOS; do rm -f -- "$(sdks_dir $p)/${p}27.2.sdk"; done
    plutil -replace ProductBuildVersion -string 17C999 "$OT_HOST_XCODE/Contents/version.plist"
    expect_eq "broken after an Xcode update" broken "$(state)"
    expect_in "explains" "Xcode changed from build 17C529 to 17C999" "$(ot status 2>&1)"
    expect_in "dry run" "Add the missing link again" "$(ot repair --dry-run 2>&1)"
    expect "repair" ot repair
    expect_eq "active" active "$(state)"
    expect "new Xcode build recorded" grep -q 17C999 "$OT_HOME/manifest.tsv"
}

test_busy() {
    reset_fixture
    local holder
    expect "setup succeeds" setup_as set1
    zsh -c 'zmodload zsh/system; zsystem flock -f fd "$OT_HOME/.lock"; sleep 4' & holder=$!
    sleep 1
    mkdir -p "$OT_HOME/tx" && print '# overtime journal 1' > "$OT_HOME/tx/journal"
    expect_eq "busy while a change runs" busy "$(state)"
    keep_json status
    OT_LOCK_WAIT=1 ot off > "$T/last.log" 2>&1
    expect_eq "a second change waits, then gives up" 1 $?
    expect_in "and says why" "still running" "$(<"$T/last.log")"
    wait $holder
    rm -rf -- "$OT_HOME/tx"
    expect_eq "active again" active "$(state)"
}

test_verify_mismatch() {
    reset_fixture
    expect "setup succeeds" setup_as set1
    STUB_SDK_RECORDED=26.2 ot verify > "$T/last.log" 2>&1
    expect_eq "verify fails" 1 $?
    expect_in "names the problem" "records 26.2" "$(<"$T/last.log")"
    expect_eq "recorded" failed "$(plutil -extract result raw "$OT_HOME/verify.json")"
    STUB_XCODEBUILD_FAIL=1 ot verify > "$T/last.log" 2>&1
    expect_eq "an Xcode build failure fails verify" 1 $?
    expect "passes again" ot verify
}

test_report() {
    reset_fixture
    local out
    expect "setup succeeds" setup_as set1
    out=$(ot report 2>&1)
    expect_in "saved" "saved as" "$out"
    [[ $out != *"$HOME"* ]] && (( ++passed )) || fail_test "report contains the home folder"
    [[ $out != *"/$(id -un)/"* ]] && (( ++passed )) || fail_test "report contains the user name"
    expect "report is valid JSON" plutil -convert json -o /dev/null "$OT_HOME"/report-*.json(N[1])
}

test_uninstall() {
    reset_fixture
    local d=$(sdks_dir MacOSX) before
    ln -s "$T/Other SDKs/Foreign.sdk" "$d/MacOSX99.0.sdk"
    before=$(snapshot | grep -vE '^(stub|home)')
    expect "setup succeeds" setup_as set1
    expect_in "dry run lists what stays" "Keep the Swift toolchains" "$(ot uninstall --dry-run 2>&1)"
    expect_not "asks before uninstalling" ot uninstall < /dev/null
    expect "uninstall" ot uninstall --yes
    expect_same "Xcode as before the setup" "$before" "$(snapshot | grep -vE '^(stub|home)')"
    expect "Overtime's folder removed" test ! -e "$OT_HOME"
    expect "toolchain kept" test -x "$OT_TOOLCHAINS_DIR/swift-6.3-RELEASE.xctoolchain/usr/bin/swiftc"
    expect "runtime pairing restored" test ! -e "$STUB_STATE/match.iphoneos27.2"
    expect_not "presented-SDK marker removed" grep -qx 25B272M "$STUB_STATE/defaults/IDEPlatformsFirstLaunchPresentedSDKVersions-macosx"
    expect "xcconfig removed" test ! -e "$OT_ROOT/config/local.xcconfig"
    expect_eq "not set up" disabled "$(state)"
}

test_ib_helpers() {
    reset_fixture
    local own="$OT_HOST_XCODE/Contents/Developer/usr/bin/ibtoold" other="$T/Apps/Other Xcode.app/Contents/Developer/usr/bin/ibtoold" a b
    running() { [[ $(ps -o stat= -p $1 2>/dev/null) == [^Z]* ]]; }
    expect "setup succeeds" setup_as set1
    mkdir -p "${own:h}" "${other:h}"
    cp /bin/sleep "$own"
    cp /bin/sleep "$other"
    "$own" 120 & a=$!
    "$other" 120 & b=$!
    sleep 0.5
    expect_in "off quits the helper of the switched Xcode" "Interface Builder helper" "$(ot off 2>&1)"
    sleep 0.5
    expect_not "helper of the switched Xcode gone after off" running $a
    expect "helper of another Xcode kept" running $b
    "$own" 120 & a=$!
    sleep 0.5
    expect "on" ot on
    sleep 0.5
    expect_not "helper of the switched Xcode gone after on" running $a
    "$own" 120 & a=$!
    sleep 0.5
    [[ $(ot on 2>&1) != *"Interface Builder"* ]] && (( ++passed )) || fail_test "on without a change quit helpers"
    expect "helper kept when nothing changed in Xcode" running $a
    kill $a $b 2>/dev/null
    wait $a $b 2>/dev/null
}

# The app reads "ot-sdk status --json" with App/Diagnosis.swift; decode every JSON
# the tests kept with it, so the app and the command line see the same state.
test_app_decodes() {
    local -a files
    files=("$base"/json/*.json(N))
    if ! command -v swiftc >/dev/null || (( ${#files} == 0 )); then
        print "  (skipped: no swiftc or no JSON kept)"
        return
    fi
    mkdir -p "$T/decode"
    cat > "$T/decode/main.swift" <<'EOF'
import Foundation
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let diagnosis = try JSONDecoder().decode(Diagnosis.self, from: data)
    print(URL(fileURLWithPath: path).lastPathComponent, diagnosis.state.rawValue)
}
EOF
    expect "decoder builds" swiftc -o "$T/decode/decode" "$root/App/Diagnosis.swift" "$T/decode/main.swift" || return
    local line file
    for line in "${(@f)$("$T/decode/decode" $files 2>&1)}"; do
        file=${line%% *}
        expect_eq "app reads $file" "$(plutil -extract state raw "$base/json/$file")" "${line#* }"
    done
}

all=(setup foreign_links conflict_stops status fault_injection kill_and_repair concurrent failed_update
     rollback legacy runtime_pairing xcode_update busy verify_mismatch report uninstall ib_helpers)
selected=(${@:-$all})
mkdir -p "$T"
for test_name in $selected; do
    print "== $test_name"
    "test_$test_name"
done
# Runs last: it decodes the JSON the tests above kept.
if (( ! ${selected[(Ie)app_decodes]} )); then
    test_name=app_decodes
    print "== $test_name"
    test_app_decodes
fi
print "\n$passed passed, $failed failed"
(( failed == 0 ))
