#!/bin/zsh
# ot-sdk: switches Overtime's changes in the prepared Xcode on or off, checks them
# and puts them right.
#
#   ot-sdk on | off                add the SDKs to the prepared Xcode, or take them out
#   ot-sdk status [--json]         quick check: active, disabled, degraded, broken or busy
#   ot-sdk doctor [--json] [--build]
#                                  full check; --build also builds and runs test programs
#   ot-sdk verify [--json]         the same as doctor --build
#   ot-sdk repair [--dry-run]      undo an interrupted change and add Overtime's own
#                                  missing links again; never touches what others made
#   ot-sdk rollback                go back to the SDK set used before the last setup
#   ot-sdk list                    the prepared SDK sets
#   ot-sdk report                  diagnosis for a bug report, without personal paths
#   ot-sdk uninstall [--dry-run] [--yes]
#                                  take every change out of Xcode and delete Overtime's
#                                  files; the Swift toolchains stay
#
# "off" makes Xcode behave exactly as without Overtime, including plain swiftc, swift
# build and xcodebuild in the Terminal, which otherwise pick the newer SDK with a
# compiler that cannot read it. Restart Xcode after switching. status, doctor and
# verify exit with status 1 when the state is broken.
set -euo pipefail
here=${0:A:h}
source "$here/../lib/common.sh"
source "$here/../lib/state.sh"
source "$here/../lib/doctor.sh"
ot_load

cmd=${1:-status}
(( $# )) && shift
json=0 dry=0 yes=0 build=0
for arg; do
    case $arg in
        --json) json=1 ;;
        --dry-run) dry=1 ;;
        --yes) yes=1 ;;
        --build) build=1 ;;
        *) ot_die "unknown option: $arg (see the top of ${0:t})" ;;
    esac
done
xcode=$(ot_prepared_xcode)

report() {  # quick|full|build
    ot_diagnose "$1"
    if (( json )); then ot_print_json; else ot_print_human; fi
    [[ $OT_STATE != broken ]]
}

need_setup() {
    ot_is_set_up || ot_die "nothing prepared yet: run the setup first"
    [[ -n $xcode ]] || ot_die "no prepared Xcode: run the setup first"
    return 0
}

has_entries() {  # <kind>: true when the manifest records changes of that kind
    local e
    ot_manifest_load
    for e in $OT_M; do
        [[ $e == $1$OT_TAB* ]] && return 0
    done
    return 1
}

# What "repair" would do now: fills "plan" and sets "relink" when Overtime's own
# links in Xcode need to be added again.
repair_plan() {
    local e lnk target
    local -a f
    plan=() relink=0
    if ot_tx_pending; then
        plan+=("Undo the interrupted change ($(ot_tx_steps) recorded steps), then check again.")
        return 0
    fi
    ot_manifest_load
    for e in $OT_M; do
        f=("${(@ps:\t:)e}")
        [[ ${f[1]} == link ]] || continue
        lnk=${f[5]} target=${f[6]}
        if [[ ! -e $lnk && ! -L $lnk ]]; then
            relink=1
            plan+=("Add the missing link again: $lnk")
        elif [[ -L $lnk && $(readlink -- "$lnk") == "$target" && ! -r $lnk/SDKSettings.plist ]]; then
            relink=1
            plan+=("Point the SDK set in use at a complete set again: $lnk")
        elif [[ ! -L $lnk || $(readlink -- "$lnk") != "$target" ]]; then
            plan+=("Leave alone (changed outside Overtime): $lnk")
        fi
    done
    if ot_is_legacy; then
        plan+=("Take over the state of Overtime 3.0: move its SDK copies into an SDK set, record its links in Xcode and give Xcode its name back.")
        has_entries link || relink=1
    fi
    if (( relink )); then
        if [[ ! -r $OT_HOME/current/MacOSX.sdk/SDKSettings.plist ]] && ! ot_is_legacy; then
            plan+=("The SDK set in use is incomplete; \"ot-sdk rollback\" goes back to the one before, or run the setup again.")
            relink=0
        else
            plan+=("Check the result with xcodebuild; if Xcode does not accept the SDK, nothing is changed.")
        fi
    fi
    return 0
}

case $cmd in
    on)
        need_setup
        [[ -d $xcode ]] || ot_die "the prepared Xcode is missing: $xcode (run the setup again)"
        ot_apply "$xcode" "" on
        ot_info "on: ${xcode:t} builds with the SDK $(ot_env_value "$OT_HOME/sdk.env" OT_SDK_VERSION) (restart Xcode if it is open)"
        ;;
    off)
        need_setup
        ot_apply "$xcode" "" off
        ot_info "off: ${xcode:t} uses its own SDKs again (restart Xcode if it is open)"
        ;;
    status) report quick || exit 1 ;;
    doctor)
        level=full
        (( build )) && level=build
        report $level || exit 1
        ;;
    verify) report build || exit 1 ;;
    repair)
        ! ot_lock_busy || ot_die "a change is running right now; try again when it has finished"
        repair_plan
        if (( dry )); then
            (( ${#plan} )) && print -rl -- "${plan[@]/#/- }" || print "Nothing to repair."
            exit 0
        fi
        did=0
        if ot_tx_pending; then
            ot_tx_recover
            ot_info "the interrupted change was undone"
            did=1
            ot_load
            repair_plan
        fi
        if (( relink )); then
            [[ -n $xcode && -d $xcode ]] || ot_die "the prepared Xcode is missing: $xcode (run the setup again)"
            ot_apply "$xcode" "" on
            ot_info "the SDK links in ${xcode:t} are complete again"
            did=1
        fi
        (( did )) || ot_info "nothing to repair"
        ot_load
        report quick || exit 1
        ;;
    rollback)
        need_setup
        ot_lock
        ot_is_legacy && ot_die "there is no earlier SDK set to go back to"
        prev=$(ot_previous_id)
        [[ -n $prev && -f $OT_INSTALLS/$prev/install.env ]] || ot_die "there is no earlier SDK set to go back to"
        if has_entries link; then
            [[ -d $xcode ]] || ot_die "the prepared Xcode is missing: $xcode"
            ot_apply "$xcode" "$prev" on build
        else
            ot_apply "$xcode" "$prev" select
        fi
        ot_info "rolled back to the SDK set $prev (SDK $(ot_env_value "$OT_HOME/sdk.env" OT_SDK_VERSION)); restart Xcode if it is open"
        ;;
    list)
        cur=$(ot_current_id) prev=$(ot_previous_id)
        found=0
        for d in "$OT_INSTALLS"/*(N/); do
            [[ ${d:t} == *.partial ]] && continue
            found=1
            mark=' '
            [[ ${d:t} == "$cur" ]] && mark='*'
            [[ ${d:t} == "$prev" ]] && mark='-'
            tc=$(ot_env_value "$d/install.env" OT_TOOLCHAIN) || tc=
            note=
            [[ -x $tc/usr/bin/swiftc ]] || note=" (no Swift toolchain)"
            print -r -- "$mark ${d:t}  SDK $(ot_env_value "$d/install.env" OT_SDK_VERSION) · Swift $(ot_env_value "$d/install.env" OT_SWIFT_VERSION) · $(ot_env_value "$d/install.env" OT_PLATFORMS)$note"
        done
        if (( found )); then
            print "\n* in use   - used before (ot-sdk rollback)"
        elif ot_is_legacy; then
            print "One SDK set of an earlier Overtime version (SDK ${OT_SDK_VERSION:-?}); it is taken over at the next switch."
        else
            print "No SDK sets prepared yet."
        fi
        ;;
    report)
        ot_diagnose full
        out=$(ot_print_json)
        out=${out//${(b)HOME}/\~}
        out=${out//\/${(b)$(id -un)}\//\/<user>\/}
        out=$(print -r -- "$out" | sed -E 's/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/<id>/g')
        out=$(print -r -- "$out" | plutil -convert json -r -o - - 2>/dev/null) || true
        mkdir -p "$OT_HOME"
        file=$OT_HOME/report-$(date +%Y%m%d-%H%M%S).json
        print -r -- "$out" > "$file"
        print -r -- "$out"
        print
        ot_info "saved as $file"
        ot_info "it contains no user name, home folder or device IDs; read it before you share it"
        ;;
    uninstall)
        ! ot_lock_busy || ot_die "a change is running right now; try again when it has finished"
        plan=()
        ot_tx_pending && plan+=("Undo the interrupted change first.")
        if has_entries link || has_entries match || ot_is_legacy; then
            plan+=("Take Overtime's SDK links out of ${xcode:-Xcode} and restore the simulator runtime pairings it set.")
        fi
        has_entries pref && plan+=("Remove the SDK builds Overtime marked as presented in Xcode's preferences.")
        plan+=("Delete Overtime's files in $OT_HOME: SDK sets, settings, journal, reports, the Xcode download folder.")
        if [[ ${OT_ROOT:A} == ${OT_HOME:A} ]]; then
            plan+=("Delete the installed tools there (bin, lib, scripts, config).")
        else
            plan+=("Delete $OT_ROOT/config/local.xcconfig. Projects that include it need another SDK setting.")
        fi
        toolchains=()
        for d in "$OT_INSTALLS"/*(N/); do
            tc=$(ot_env_value "$d/install.env" OT_TOOLCHAIN 2>/dev/null) || tc=
            [[ -n $tc && -d $tc ]] && toolchains+=("$tc")
        done
        [[ -n ${OT_TOOLCHAIN:-} && -d $OT_TOOLCHAIN ]] && toolchains+=("$OT_TOOLCHAIN")
        toolchains=(${(u)toolchains})
        (( ${#toolchains} )) && plan+=("Keep the Swift toolchains, which other tools may use: ${(j:, :)toolchains}")
        print -rl -- "${plan[@]/#/- }"
        (( dry )) && exit 0
        if (( ! yes )); then
            [[ -t 0 ]] || ot_die "pass --yes to uninstall without asking"
            read -q "?Remove Overtime as listed above? [y/N] " || { print; ot_die "nothing was changed"; }
            print
        fi
        ot_tx_pending && ot_tx_recover
        if ot_is_set_up || [[ -f $OT_MANIFEST ]]; then
            ot_apply "${xcode:-$OT_HOST_XCODE}" "" uninstall
        fi
        ot_lock
        rm -rf -- "$OT_INSTALLS" "$OT_TX_DIR" "$OT_HOME/Xcode-download"
        rm -f -- "$OT_HOME"/{current,previous,manifest.tsv,verify.json,verify.json.new,.toolchain.lock}(N) \
            "$OT_HOME"/*.sdk(N@) "$OT_HOME"/*.env(N) "$OT_HOME"/report-*.json(N)
        rm -rf -- "$OT_HOME"/*-x86.sdk(N/)
        if [[ ${OT_ROOT:A} == ${OT_HOME:A} ]]; then
            rm -rf -- "$OT_HOME"/{bin,lib,scripts,config}(N)
        else
            rm -f -- "$OT_ROOT/config/local.xcconfig"
        fi
        rm -f -- "$OT_HOME/.lock"
        rmdir -- "$OT_HOME" 2>/dev/null || true
        ot_info "Overtime's changes and files are removed${toolchains:+; the Swift toolchains in $OT_TOOLCHAINS_DIR stay}"
        ;;
    *) ot_die "usage: ot-sdk on|off|status|doctor|verify|repair|rollback|list|report|uninstall (see ${0:t})" ;;
esac
