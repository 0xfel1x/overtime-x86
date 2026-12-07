# Diagnosis of Overtime's state, shared by "ot-sdk status/doctor/verify/report" and
# the app, which reads the JSON form. Sourced after lib/common.sh and lib/state.sh.
#
# States:
#   active    the SDKs are in Xcode and everything they need is there
#   disabled  Overtime has no SDKs in Xcode (switched off, or not set up yet)
#   degraded  active, but an optional part (another platform, a runtime) needs attention
#   broken    something required is missing, or a change was interrupted
#   busy      a change is running right now

typeset -ga OT_CHECKS

ot_check() {  # <id> ok|warn|fail|info <title> <detail> [next step]
    local -a v
    v=("$@")
    v=("${(@)v//[$'\t\n']/ }")
    OT_CHECKS+=("${v[1]}$OT_TAB${v[2]}$OT_TAB${v[3]}$OT_TAB${v[4]-}$OT_TAB${v[5]-}")
}

ot_version() {  # version of these scripts
    cat "$OT_ROOT/lib/VERSION" 2>/dev/null \
        || plutil -extract CFBundleShortVersionString raw "$OT_ROOT/App/Info.plist" 2>/dev/null \
        || print unknown
}

# quick: files and links only (the app runs this often). full: also asks Xcode, the
# compiler and the simulator. build: also builds and runs test programs and records
# the result for "Last test build".
ot_diagnose() {  # quick|full|build
    local level=$1 arch xcode xv= xb= e p lnk target problem name listed out family sdkv result detail
    local -a f links required_bad optional_bad ok_names other_ok other_bad
    local fails=0 warns=0 c first_fail=
    OT_CHECKS=()
    typeset -g OT_STATE= OT_SUMMARY= OT_D_XCODE= OT_D_XCODE_VERSION= OT_D_XCODE_BUILD=
    typeset -gi OT_D_LINKED=0 OT_D_SETUP=0

    arch=${OT_TEST_ARCH:-$(uname -m)}
    if [[ $arch == x86_64 ]]; then
        ot_check arch ok "Intel architecture" "$arch"
    else
        ot_check arch fail "Intel architecture" "$arch" "Overtime is made for Intel Macs; on Apple silicon the newest Xcode runs directly"
    fi

    if [[ -f $OT_TX_DIR/journal && ! -e $OT_TX_DIR/committed ]]; then
        if ot_lock_busy; then
            ot_check change info "Change" "in progress"
            OT_STATE=busy OT_SUMMARY="A change is in progress."
            return 0
        fi
        ot_check change fail "Last change" "interrupted after $(ot_tx_steps) recorded steps" "ot-sdk repair"
    fi

    if ot_is_set_up; then
        OT_D_SETUP=1
    else
        ot_check setup info "Setup" "not set up yet" "run the setup (Overtime app or scripts/setup.sh)"
    fi

    if (( OT_D_SETUP )); then
        xcode=$(ot_prepared_xcode)
        [[ -n $xcode ]] || xcode=$OT_HOST_XCODE
        OT_D_XCODE=$xcode
        if [[ -d $xcode/Contents/Developer ]]; then
            xv=$(ot_xcode_version "$xcode") xb=$(ot_xcode_build "$xcode")
            OT_D_XCODE_VERSION=$xv OT_D_XCODE_BUILD=$xb
            ot_check xcode ok "Host Xcode" "$xv ($xb)"
        else
            ot_check xcode fail "Host Xcode" "not found: $xcode" "run the setup again with the Xcode you use"
        fi

        for p in ${=OT_PLATFORMS:-MacOSX}; do
            name=$(ot_platform_name "$p")
            if [[ $p == MacOSX ]]; then
                if [[ -r $OT_HOME/$p.sdk/SDKSettings.plist ]]; then
                    ot_check sdk ok "macOS SDK" "$(ot_sdk_value "$OT_HOME/$p.sdk" Version)"
                else
                    ot_check sdk fail "macOS SDK" "the copy is missing" "ot-sdk rollback, or run the setup again"
                fi
            elif [[ -r $OT_HOME/$p.sdk/SDKSettings.plist ]]; then
                other_ok+=("$name")
            else
                other_bad+=("$name")
            fi
        done
        if (( ${#other_bad} )); then
            ot_check other-sdks warn "Other SDKs" "missing: ${(j:, :)other_bad}" "run the setup again"
        elif (( ${#other_ok} )); then
            ot_check other-sdks ok "Other SDKs" "${(j:, :)other_ok}"
        fi

        if [[ -x ${OT_TOOLCHAIN:-/nonexistent}/usr/bin/swiftc ]]; then
            if [[ $level == quick ]]; then
                ot_check swift ok "Swift compiler" "${OT_SWIFT_VERSION:-?} (${OT_TOOLCHAIN:t})"
            else
                out=$("$OT_TOOLCHAIN/usr/bin/swiftc" --version 2>&1 | head -1) || out=
                if [[ $out == *"Swift version ${OT_SWIFT_VERSION:-?}"* ]]; then
                    ot_check swift ok "Swift compiler" "${OT_SWIFT_VERSION}, compatible"
                else
                    ot_check swift fail "Swift compiler" "${out:-does not run}; the SDK needs Swift ${OT_SWIFT_VERSION:-?}" "scripts/install-toolchain.sh, or run the setup again"
                fi
            fi
        else
            ot_check swift fail "Swift compiler" "missing: ${OT_TOOLCHAIN:-not installed}" "scripts/install-toolchain.sh, or run the setup again"
        fi

        ot_manifest_load
        for e in $OT_M; do
            [[ $e == link$OT_TAB* ]] && links+=("$e")
        done
        if ot_is_legacy && [[ -d $xcode/Contents/Developer ]]; then
            # Overtime 3.0 left no manifest; its links are the ones into $OT_HOME.
            for lnk in "$xcode"/Contents/Developer/Platforms/*.platform/Developer/SDKs/*.sdk(N@); do
                target=$(readlink -- "$lnk")
                [[ $target == "$OT_HOME"/* ]] || continue
                links+=("link$OT_TAB$xcode$OT_TAB$xb$OT_TAB${${lnk:h:h:h}:t:r}$OT_TAB$lnk$OT_TAB$target$OT_TAB-")
            done
        fi
        if (( ${#links} == 0 )); then
            ot_check links ok "SDK links" "none; Overtime is switched off"
        else
            OT_D_LINKED=1
            for e in $links; do
                f=("${(@ps:\t:)e}")
                p=${f[4]} lnk=${f[5]} target=${f[6]} problem=
                name=$(ot_platform_name "$p")
                if [[ ! -L $lnk ]]; then
                    [[ -e $lnk ]] && problem="replaced by something else" || problem="missing"
                    if [[ -n $xb && ${f[3]} != "$xb" && ${f[3]} != unknown ]]; then
                        problem+=" (Xcode changed from build ${f[3]} to $xb)"
                    fi
                elif [[ $(readlink -- "$lnk") != "$target" ]]; then
                    problem="changed outside Overtime"
                elif [[ ! -r $lnk/SDKSettings.plist ]]; then
                    problem="points to a missing SDK"
                fi
                if [[ -z $problem ]]; then
                    ok_names+=("$name")
                elif [[ $p == MacOSX ]]; then
                    required_bad+=("$name $problem")
                else
                    optional_bad+=("$name $problem")
                fi
            done
            if (( ${#required_bad} )); then
                ot_check links fail "SDK links" "${(j:; :)required_bad}${optional_bad:+; ${(j:; :)optional_bad}}" "ot-sdk repair --dry-run shows what can be put right"
            elif (( ${#optional_bad} )); then
                ot_check links warn "SDK links" "${(j:; :)optional_bad}; working: ${(j:, :)ok_names}" "ot-sdk repair --dry-run shows what can be put right"
            else
                ot_check links ok "SDK links" "healthy (${(j:, :)ok_names})"
            fi
        fi

        if [[ -d $xcode/Contents/Developer ]]; then
            if [[ -x $xcode/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld ]]; then
                ot_check linker ok "Linker" "available"
            else
                ot_check linker fail "Linker" "missing in ${xcode:t}" "install Xcode again"
            fi
        fi

        if [[ $level != quick ]] && (( OT_D_LINKED )) && [[ -d $xcode/Contents/Developer ]]; then
            listed=$(DEVELOPER_DIR="$xcode/Contents/Developer" xcodebuild -showsdks 2>/dev/null) || listed=
            if [[ $listed == *"-sdk ${OT_SDK_CANONICAL:-?}"* ]]; then
                ot_check xcode-sdk ok "Xcode lists the SDK" "${OT_SDK_CANONICAL}"
            else
                ot_check xcode-sdk fail "Xcode lists the SDK" "${OT_SDK_CANONICAL:-the SDK} is missing in xcodebuild -showsdks" "ot-sdk repair"
            fi
            ot_runtimes "$xcode"
            for p in iPhoneOS AppleTVOS; do
                (( ${ok_names[(Ie)$(ot_platform_name $p)]} )) || continue
                family=$(ot_runtime_family "$p")
                if [[ -n ${OT_RT_BUILD[$family]-} ]]; then
                    ot_check "runtime-$p" ok "$family runtime" "${OT_RT_VERSION[$family]}"
                else
                    ot_check "runtime-$p" warn "$family runtime" "missing, needed only to build for $family" "Xcode > Settings > Components"
                fi
            done
        fi

        if [[ $level == build ]]; then
            result=passed detail=
            if out=$(ot_check_swift_build "$xcode" 2>&1); then
                ot_check build ok "Swift build and run" "passed"
                sdkv=${${out##*sdk }%%$'\n'*}
                if [[ $sdkv == "${OT_SDK_VERSION:-?}"* ]]; then
                    ot_check binary-sdk ok "SDK in the program" "$sdkv"
                else
                    ot_check binary-sdk fail "SDK in the program" "records $sdkv instead of ${OT_SDK_VERSION:-?}" "ot-sdk repair"
                    result=failed detail="the program records SDK $sdkv"
                fi
            else
                ot_check build fail "Swift build and run" "${out[1,300]}" "fix the problems above, then ot-sdk verify"
                result=failed detail="Swift build: ${out[1,200]}"
            fi
            if out=$(ot_check_swiftui "$xcode" 2>&1); then
                ot_check swiftui ok "SwiftUI compilation" "passed"
            else
                ot_check swiftui fail "SwiftUI compilation" "${out[1,300]}" "ot-sdk doctor --build"
                [[ $result == failed ]] || { result=failed detail="SwiftUI: ${out[1,200]}"; }
            fi
            if (( OT_D_LINKED )); then
                if out=$(ot_check_xcode_build "$xcode" 2>&1); then
                    ot_check xcode-build ok "Xcode build" "passed (xcodebuild, SDK ${${out##*sdk }%%$'\n'*})"
                else
                    ot_check xcode-build fail "Xcode build" "${out[1,300]}" "ot-sdk doctor --build"
                    [[ $result == failed ]] || { result=failed detail="Xcode build: ${out[1,200]}"; }
                fi
            else
                ot_check xcode-build info "Xcode build" "skipped; Overtime is switched off"
            fi
            ot_verify_record "$result" "$detail"
        fi
    fi

    if [[ -f $OT_HOME/verify.json ]]; then
        result=$(plutil -extract result raw "$OT_HOME/verify.json" 2>/dev/null) || result=
        detail=$(plutil -extract time raw "$OT_HOME/verify.json" 2>/dev/null) || detail=
        sdkv=$(plutil -extract sdk raw "$OT_HOME/verify.json" 2>/dev/null) || sdkv=
        [[ -z $result ]] || ot_check last-build info "Last test build" "$result, $detail (SDK $sdkv)"
    fi

    for c in $OT_CHECKS; do
        f=("${(@ps:\t:)c}")
        case ${f[2]} in
            fail) (( ++fails )); [[ -n $first_fail ]] || first_fail="${f[3]}: ${f[4]}" ;;
            warn) (( ++warns )) ;;
        esac
    done
    if (( fails )); then
        OT_STATE=broken OT_SUMMARY=$first_fail
    elif (( ! OT_D_SETUP )); then
        OT_STATE=disabled OT_SUMMARY="Overtime is not set up yet."
    elif (( OT_D_LINKED )); then
        if (( warns )); then
            OT_STATE=degraded OT_SUMMARY="Xcode $xv builds with the macOS SDK ${OT_SDK_VERSION:-?}; some optional parts need attention."
        else
            OT_STATE=active OT_SUMMARY="Xcode $xv builds with the macOS SDK ${OT_SDK_VERSION:-?}."
        fi
    else
        OT_STATE=disabled OT_SUMMARY="Overtime is switched off; Xcode $xv uses its own SDKs. The SDK ${OT_SDK_VERSION:-?} is ready to switch on."
    fi
    return 0
}

ot_verify_record() {  # <passed|failed> <detail>
    {
        print -n '{"time":'; ot_json_str "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        print -n ',"result":'; ot_json_str "$1"
        print -n ',"sdk":'; ot_json_str "${OT_SDK_VERSION:-}"
        print -n ',"xcode":'; ot_json_str "${OT_D_XCODE_VERSION:-}"
        print -n ',"detail":'; ot_json_str "$2"
        print '}'
    } > "$OT_HOME/verify.json.new" && mv -f -- "$OT_HOME/verify.json.new" "$OT_HOME/verify.json"
}

# Type-checks a small SwiftUI view, with the State property wrapper the SDK copies
# keep, against the SDK in use.
ot_check_swiftui() {  # <Xcode.app>
    local work sdk=$OT_HOME/MacOSX.sdk rc=0
    work=$(mktemp -d) || return 1
    cat > "$work/view.swift" <<'EOF'
import SwiftUI
struct CheckView: View {
    @State private var count = 0
    var body: some View { Button("Count \(count)") { count += 1 } }
}
EOF
    if ! DEVELOPER_DIR="$1/Contents/Developer" "${OT_TOOLCHAIN:-/nonexistent}/usr/bin/swiftc" -typecheck -sdk "$sdk" \
            -target x86_64-apple-macos13 "$work/view.swift" > "$work/log" 2>&1; then
        grep -m3 'error:' "$work/log" || tail -3 "$work/log"
        rc=1
    fi
    rm -rf -- "$work"
    return $rc
}

# Builds a small Swift package with xcodebuild, as Xcode would, and runs it. Prints
# the SDK version the program records.
ot_check_xcode_build() {  # <Xcode.app>
    local work out recorded bin rc=0
    work=$(mktemp -d) || return 1
    mkdir -p "$work/pkg/Sources/OvertimeCheck"
    cat > "$work/pkg/Package.swift" <<'EOF'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OvertimeCheck",
    platforms: [.macOS(.v13)],
    targets: [.executableTarget(name: "OvertimeCheck")]
)
EOF
    print 'print("overtime-ok")' > "$work/pkg/Sources/OvertimeCheck/main.swift"
    if ! ( cd "$work/pkg" && DEVELOPER_DIR="$1/Contents/Developer" xcodebuild -scheme OvertimeCheck \
            -destination "platform=macOS,arch=x86_64" -derivedDataPath "$work/dd" build ) > "$work/log" 2>&1; then
        grep -m3 'error:' "$work/log" || tail -3 "$work/log"
        rc=1
    else
        bin=$work/dd/Build/Products/Debug/OvertimeCheck
        if ! out=$("$bin" 2>&1) || [[ $out != overtime-ok ]]; then
            print -r -- "the built program did not run: $out"
            rc=1
        else
            recorded=$(otool -l "$bin" 2>/dev/null | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "sdk" { print $2; exit }')
            print -r -- "sdk ${recorded:-unknown}"
        fi
    fi
    rm -rf -- "$work"
    return $rc
}

# --- Output

ot_json_str() {  # <text>: as a JSON string
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\t'/\\t}
    s=${s//[[:cntrl:]]/}
    print -rn -- "\"$s\""
}

ot_print_human() {
    local c sym
    local -a f
    for c in $OT_CHECKS; do
        f=("${(@ps:\t:)c}")
        case ${f[2]} in
            ok) sym='✓' ;;
            warn) sym='!' ;;
            fail) sym='✗' ;;
            *) sym='·' ;;
        esac
        printf '%s %-24s %s\n' "$sym" "${f[3]}" "${f[4]}"
        if [[ -n ${f[5]} && ${f[2]} != ok ]]; then
            printf '  %-24s → %s\n' "" "${f[5]}"
        fi
    done
    print
    print -r -- "${(C)OT_STATE}: $OT_SUMMARY"
}

ot_print_json() {
    local c sep= p psep=
    local -a f
    print -n '{"schema":1,"state":'; ot_json_str "$OT_STATE"
    print -n ',"summary":'; ot_json_str "$OT_SUMMARY"
    print -n ',"setUp":'; (( OT_D_SETUP )) && print -n true || print -n false
    print -n ',"linked":'; (( OT_D_LINKED )) && print -n true || print -n false
    print -n ',"overtime":'; ot_json_str "$(ot_version)"
    print -n ',"host":{"macOS":'; ot_json_str "$(sw_vers -productVersion 2>/dev/null) ($(sw_vers -buildVersion 2>/dev/null))"
    print -n ',"arch":'; ot_json_str "${OT_TEST_ARCH:-$(uname -m)}"
    print -n '},"xcode":{"path":'; ot_json_str "$OT_D_XCODE"
    print -n ',"version":'; ot_json_str "$OT_D_XCODE_VERSION"
    print -n ',"build":'; ot_json_str "$OT_D_XCODE_BUILD"
    print -n '},"sdk":{"version":'; ot_json_str "${OT_SDK_VERSION:-}"
    print -n ',"canonical":'; ot_json_str "${OT_SDK_CANONICAL:-}"
    print -n ',"set":'; ot_json_str "$(ot_current_id)"
    print -n ',"previousSet":'; ot_json_str "$(ot_previous_id)"
    print -n ',"platforms":['
    for p in ${=OT_PLATFORMS:-}; do
        print -n "$psep"; ot_json_str "$p"; psep=,
    done
    print -n ']},"swift":{"version":'; ot_json_str "${OT_SWIFT_VERSION:-}"
    print -n ',"toolchain":'; ot_json_str "${OT_TOOLCHAIN:-}"
    print -n '},"checks":['
    for c in $OT_CHECKS; do
        f=("${(@ps:\t:)c}")
        print -n "$sep{\"id\":"; ot_json_str "${f[1]}"
        print -n ',"status":'; ot_json_str "${f[2]}"
        print -n ',"title":'; ot_json_str "${f[3]}"
        print -n ',"detail":'; ot_json_str "${f[4]}"
        print -n ',"action":'; ot_json_str "${f[5]}"
        print -n '}'
        sep=,
    done
    print -n '],"lastVerify":'
    if [[ -s $OT_HOME/verify.json ]]; then
        print -rn -- "$(<"$OT_HOME/verify.json")"
    else
        print -n null
    fi
    print '}'
}
