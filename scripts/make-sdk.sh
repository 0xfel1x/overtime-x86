#!/bin/zsh
# Step 1: make local, Intel-usable copies of the SDKs in the newer Xcode.
#
# The macOS SDK is required. The others (iOS, tvOS, their simulators and DriverKit)
# are copied when the newer Xcode has them and a test link with the older linker
# works. watchOS and visionOS are left out. Each copy gets two changes:
#
#   * The older Intel-capable linker rejects the new architecture token
#     "arm64e.x1" in the .tbd link stubs. The copy renames it to "i386", which no
#     build with these SDKs links. Every symbol listed for arm64e.x1 is also listed
#     for arm64e, and the older linker links arm64 code against the arm64e entries.
#   * SwiftUI's State macro declarations are removed (see below).
#
# The copies are APFS clones on the user's own disk. They must never be committed
# or redistributed (see LEGAL.md); .gitignore excludes them.
#
# The copies form a new SDK set in $OT_HOME/sdks/<id>. The set in use is not
# touched: scripts/patch-xcode.sh switches to the new set only after it checked
# it, and keeps the old one for "ot-sdk rollback".
#
# OT_SDK_PLATFORMS limits the platforms, for example "MacOSX iPhoneOS iPhoneSimulator".
# OT_RUN_ID names the new set (scripts/setup.sh and the app pass one per setup).
set -euo pipefail
source "${0:A:h}/../lib/common.sh"
source "${0:A:h}/../lib/state.sh"
ot_require_intel

[[ -d $OT_HOST_XCODE/Contents/Developer ]] || ot_die "host Xcode not found: $OT_HOST_XCODE (set OT_HOST_XCODE)"
export DEVELOPER_DIR="$OT_HOST_XCODE/Contents/Developer"
xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1 \
    || ot_die "open ${OT_HOST_XCODE:t} once and let it finish its first-launch setup, then try again"
# The older Xcode's own clang and linker, whatever toolchain is selected.
clang="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
new_platforms="$OT_NEW_XCODE/Contents/Developer/Platforms"

# Target for the test link of each platform; empty means no test link.
typeset -A link_targets=(
    MacOSX           x86_64-apple-macos13
    iPhoneOS         arm64-apple-ios17
    iPhoneSimulator  x86_64-apple-ios17-simulator
    AppleTVOS        arm64-apple-tvos17
    AppleTVSimulator x86_64-apple-tvos17-simulator
    DriverKit        ''
)
platforms=(${=OT_SDK_PLATFORMS:-MacOSX iPhoneOS iPhoneSimulator AppleTVOS AppleTVSimulator DriverKit})
(( ${platforms[(Ie)MacOSX]} )) || platforms=(MacOSX $platforms)

# The macOS SDK decides the Swift compiler version for all of them.
src_link="$new_platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
[[ -d $src_link ]] || ot_die "no macOS SDK in $OT_NEW_XCODE (set OT_NEW_XCODE)"
iface="${src_link:A}/usr/lib/swift/Swift.swiftmodule/x86_64-apple-macos.swiftinterface"
[[ -f $iface ]] || ot_die "SDK has no x86_64 Swift interfaces; Intel builds are not possible with it"
swift_version=$(sed -n 's/^\/\/ swift-compiler-version: Apple Swift version \([0-9.]*\).*/\1/p' "$iface" | head -1)
[[ -n $swift_version ]] || ot_die "could not read the Swift compiler version from $iface"

id=${OT_RUN_ID:-$(date +%Y%m%d-%H%M%S)-$$}
[[ $id =~ '^[A-Za-z0-9._-]+$' && $id != *.partial ]] || ot_die "unusable name for an SDK set: $id"
set_dir=$OT_INSTALLS/$id
work=$set_dir.partial
[[ ! -e $set_dir ]] || ot_die "the SDK set $id exists already"
mkdir -p "$OT_INSTALLS"
# Most files are clones that take no space; the adjusted ones are real copies.
free_gb=$(( $(df -k "$OT_INSTALLS" | awk 'NR==2 {print $4}') / 1048576 ))
(( free_gb >= 2 )) || ot_die "not enough free disk space: the SDK copies need about 2 GB, $free_gb GB are free"
rm -rf -- "$work"
mkdir -- "$work"
probe=$(mktemp -d)
trap 'rm -rf -- "$probe" "$work"' EXIT
print 'int main(void){return 0;}' > "$probe/p.c"

# Copies, adjusts and tests the SDK of one platform and adds it to "copied".
# Called outside of conditions so that errexit stays in force inside.
copied=()
copy_sdk() {
    local p=$1 src_link="$new_platforms/$1.platform/Developer/SDKs/$1.sdk"
    if [[ ! -d $src_link ]]; then
        ot_info "$p: not in ${OT_NEW_XCODE:t}, skipped"
        return 0
    fi
    local src=${src_link:A} version files macro
    version=$(plutil -extract Version raw "$src/SDKSettings.plist")
    local copy="$work/$p.sdk"
    cp -Rc -- "$src" "$copy"

    files=("${(@f)$(grep -rl --include='*.tbd' 'arm64e\.x1' "$copy" || true)}")
    files=(${files:#})
    if (( ${#files} )); then
        print -rN -- "${files[@]}" | xargs -0 perl -pi -e 's/arm64e\.x1-/i386-/g'
    fi
    local tbd_count=${#files}

    # SDK 27 also declares SwiftUI's State as a macro. The older Xcode implements
    # that macro in an earlier form whose expansion calls a function the newer SDK
    # no longer has, so every "@State private var" fails to compile. Without the
    # declarations, @State is the property wrapper it has always been.
    macro='type: "StateMacro"'
    files=("${(@f)$(grep -rl --include='*.swiftinterface' "$macro" "$copy" || true)}")
    files=(${files:#})
    if (( ${#files} )); then
        print -rN -- "${files[@]}" | xargs -0 perl -0pi -e \
            's/^[^\n]*\bmacro State\b[^\n]*#externalMacro\(\s*module:\s*"SwiftUIMacros",\s*type:\s*"StateMacro"\s*\)\n//mg'
        if grep -rq --include='*.swiftinterface' "$macro" "$copy"; then
            ot_info "$p: warning: some State macro declarations are left; \"@State private var\" may not compile"
        fi
    fi
    local state_count=${#files}

    # SDK 27 renamed @AssistantIntent/@AssistantEntity/@AssistantEnum(schema:) to
    # @AppIntent/@AppEntity/@AppEnum(schema:), and the member they generate from
    # __assistantSchema... to __appSchema... The older Xcode's implementation still
    # generates the old member, which the newer SDK accepts (the deprecated spellings
    # still compile). Declaring the old member name for the new spellings as well lets
    # them work too.
    files=("${(@f)$(grep -rl --include='*.swiftinterface' 'names: named(__appSchema' "$copy" || true)}")
    files=(${files:#})
    if (( ${#files} )); then
        print -rN -- "${files[@]}" | xargs -0 perl -pi -e \
            's/named\(__appSchema(Intent|Entity|Enum)\)(\) public macro App\1<)/named(__appSchema$1), named(__assistantSchema$1)$2/g'
    fi

    local target=${link_targets[$p]:-} result="no test link"
    if [[ -n $target ]]; then
        if ! "$clang" -isysroot "$copy" -target "$target" "$probe/p.c" -o "$probe/$p" 2>"$probe/$p.log"; then
            ot_info "$p: the older linker cannot use this SDK, skipped: $(head -1 "$probe/$p.log")"
            rm -rf -- "$copy"
            [[ $p == MacOSX ]] && ot_die "the macOS SDK is required"
            return 0
        fi
        [[ $p == MacOSX ]] && "$probe/$p"
        result="test link ok"
    fi

    copied+=($p)
    ot_info "$p $version: $tbd_count .tbd files adjusted, State macro removed from $state_count interfaces, $result"
}

for p in $platforms; do
    (( ${+link_targets[$p]} )) || ot_die "unknown platform: $p"
    copy_sdk "$p"
done

sdk=$work/MacOSX.sdk
ot_env_lines OT_INSTALL_ID "$id" \
    OT_SDK_VERSION "$(plutil -extract Version raw "$sdk/SDKSettings.plist")" \
    OT_SDK_CANONICAL "$(plutil -extract CanonicalName raw "$sdk/SDKSettings.plist")" \
    OT_SDK_BUILD "$(ot_sdk_build "$sdk")" \
    OT_SWIFT_VERSION "$swift_version" \
    OT_PLATFORMS "$copied" > "$work/install.env"
mv -- "$work" "$set_dir"
print -r -- "OT_STAGED_ID=${(qq)id}" > "$OT_HOME/staged.env"
print -r -- "OT_SAVED_HOST_XCODE=${(qq)OT_HOST_XCODE}" > "$OT_HOME/xcode.env"
print -r -- "OT_SAVED_NEW_XCODE=${(qq)OT_NEW_XCODE}" >> "$OT_HOME/xcode.env"
ot_info "ready: ${#copied} SDKs prepared as the set $id (${copied}), need Swift $swift_version"
