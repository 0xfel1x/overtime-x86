# Overtime's changes outside its own folder: how they are made, recorded and undone.
# Sourced after lib/common.sh by the scripts that change something.
#
# $OT_HOME (generated, never part of the repository):
#   sdks/<id>/          one prepared set of SDK copies: <platform>.sdk folders and
#                       install.env (SDK version, Swift version, toolchain)
#   current, previous   links to the set in use and to the set used before (rollback)
#   <platform>.sdk      links to current/<platform>.sdk. Xcode, the ot-* tools and
#                       config/local.xcconfig use these, so they follow "current".
#   sdk.env, toolchain.env, patch.env
#                       values of the set in use, and the Xcode Overtime works with
#   manifest.tsv        every change Overtime made outside $OT_HOME: SDK links in Xcode,
#                       simulator runtime pairings, Xcode preferences. Only these are
#                       ever undone, and only while they are unchanged.
#   tx/journal          the change in progress. Each step is written down before it is
#                       taken, and each can be undone whether or not it happened, so an
#                       interrupted change can always be rolled back ("ot-sdk repair").
#   .lock               held by the one process that changes anything

zmodload zsh/system

OT_INSTALLS=$OT_HOME/sdks
OT_MANIFEST=$OT_HOME/manifest.tsv
OT_TX_DIR=$OT_HOME/tx
OT_TAB=$'\t'
# Launch Services tool that picks up a changed app name. Only used to give an Xcode
# back the name Overtime 3.0 and earlier gave it.
OT_LSREGISTER=${OT_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}

# --- Reading Xcode, SDK and SDK set values

ot_platform_sdks() { print -r -- "$1/Contents/Developer/Platforms/$2.platform/Developer/SDKs" }  # <Xcode.app> <platform>
ot_xcode_build() { plutil -extract ProductBuildVersion raw "$1/Contents/version.plist" 2>/dev/null || print -r -- unknown }
ot_xcode_version() { plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist" 2>/dev/null || print -r -- unknown }
ot_sdk_value() { plutil -extract "$2" raw "$1/SDKSettings.plist" 2>/dev/null }  # <sdk> <key>
ot_sdk_build() { plutil -extract ProductBuildVersion raw "$1/System/Library/CoreServices/SystemVersion.plist" 2>/dev/null }

ot_platform_name() {  # <platform>: the name people know it by
    case $1 in
        MacOSX) print macOS ;;
        iPhoneOS) print iOS ;;
        iPhoneSimulator) print "iOS Simulator" ;;
        AppleTVOS) print tvOS ;;
        AppleTVSimulator) print "tvOS Simulator" ;;
        *) print -r -- "$1" ;;
    esac
}

# One value from an env file, read in a subshell so this shell stays unchanged.
ot_env_value() {  # <file> <name>
    [[ -f $1 ]] || return 1
    ( unset "$2"; source "$1" >/dev/null 2>&1; print -r -- "${(P)2-}" )
}

ot_link_id() {  # current|previous: the id of the SDK set the link points to
    local t
    t=$(readlink -- "$OT_HOME/$1" 2>/dev/null) && print -r -- "${t:t}"
    return 0
}
ot_current_id() { ot_link_id current }
ot_previous_id() { ot_link_id previous }

# The values of one SDK set, as globals (OT_SDK_VERSION, OT_TOOLCHAIN, ...).
ot_install_load() {  # <set folder>
    unset OT_INSTALL_ID OT_SDK_VERSION OT_SDK_CANONICAL OT_SDK_BUILD OT_SWIFT_VERSION OT_PLATFORMS OT_TOOLCHAIN OT_TOOLCHAIN_ID
    source "$1/install.env"
}

# The Xcode Overtime works with: the one of the last setup (patch.env), else a
# separate copy made by a version before 3.0 (clone.env).
ot_prepared_xcode() { print -r -- "${OT_PATCHED_XCODE:-${OT_XCODE_CLONE:-}}" }

# Overtime 3.0 and earlier kept a single SDK set directly in $OT_HOME.
ot_is_legacy() { [[ ! -L $OT_HOME/current && -f $OT_HOME/sdk.env ]] }

ot_is_set_up() { [[ -L $OT_HOME/current || -f $OT_HOME/sdk.env ]] }

# KEY=value lines that zsh can source.
ot_env_lines() {  # <KEY> <value> ...
    while (( $# >= 2 )); do
        print -r -- "$1=${(qq)2}"
        shift 2
    done
}

# --- One process at a time

ot_lock() {  # takes the lock for the rest of this process; waits up to OT_LOCK_WAIT seconds
    (( ${+OT_LOCK_FD} )) && return 0
    mkdir -p -- "$OT_HOME" && : >> "$OT_HOME/.lock" || ot_die "cannot write to $OT_HOME"
    local fd
    zsystem flock -t ${OT_LOCK_WAIT:-60} -i 0.2 -f fd "$OT_HOME/.lock" 2>/dev/null \
        || ot_die "another Overtime change is still running; try again when it has finished"
    typeset -g OT_LOCK_FD=$fd
}

ot_lock_busy() {  # true while another process holds the lock
    [[ -e $OT_HOME/.lock ]] && (( ! ${+OT_LOCK_FD} )) || return 1
    local fd
    if zsystem flock -t 0 -r -f fd "$OT_HOME/.lock" 2>/dev/null; then
        zsystem flock -u $fd
        return 1
    fi
    return 0
}

# --- Transactions

ot_tx_pending() {  # true when a change was interrupted and nothing is working on it
    [[ -f $OT_TX_DIR/journal && ! -e $OT_TX_DIR/committed ]] && ! ot_lock_busy
}

ot_tx_steps() {  # number of steps an interrupted change had recorded
    local -a lines
    lines=("${(@f)$(grep -v '^#' "$OT_TX_DIR/journal" 2>/dev/null)}")
    lines=(${lines:#})
    print ${#lines}
}

ot_tx_begin() {  # <what>: opens a transaction; takes the lock first
    ot_lock
    [[ -e $OT_TX_DIR/committed ]] && rm -rf -- "$OT_TX_DIR"
    [[ ! -e $OT_TX_DIR/journal ]] || ot_die "an earlier change was interrupted; run \"ot-sdk repair\" first"
    rm -rf -- "$OT_TX_DIR"
    mkdir -p -- "$OT_TX_DIR" || ot_die "cannot write to $OT_HOME"
    typeset -g OT_TX_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$" OT_TX_N=0
    typeset -gA OT_TX_XCODES=()  # Xcodes whose SDK links or runtime pairings changed
    print -r -- "# overtime journal 1$OT_TAB$OT_TX_ID$OT_TAB$1" > "$OT_TX_DIR/journal.new" \
        && mv -f -- "$OT_TX_DIR/journal.new" "$OT_TX_DIR/journal" \
        || ot_die "cannot write to $OT_HOME"
    trap 'ot_tx_abort "interrupted"' INT TERM HUP
    # Any unexpected failure ends the script (errexit); undo first.
    trap 'ot_tx_abort "unexpected error (status $?)"' ZERR
}

ot_tx() {  # <step> <arguments...>: records a step of the open transaction, then takes it
    local step=$1 arg line=$1
    shift
    for arg in "$@"; do
        [[ $arg != *[$'\t\n']* ]] || ot_tx_abort "unsupported character (tab or line break) in: $arg"
        line+=$OT_TAB$arg
    done
    print -r -- "$line" >> "$OT_TX_DIR/journal" || ot_tx_abort "cannot write the journal"
    (( ++OT_TX_N ))
    "ot_do_$step" "$@" || ot_tx_abort "could not $step ${1:-}"
    case $step in
        link|unlink) [[ $1 == *.app/Contents/* ]] && OT_TX_XCODES[${1%%.app/Contents/*}.app]=1 ;;
        match) OT_TX_XCODES[$1]=1 ;;
    esac
    ot_test_fault
}

# Test hook (tests/state): stop with an error, or die without any chance to clean
# up, right after step number OT_TEST_FAIL_AT.
ot_test_fault() {
    [[ -n ${OT_TEST_FAIL_AT:-} && $OT_TEST_FAIL_AT == "$OT_TX_N" ]] || return 0
    [[ ${OT_TEST_FAIL_MODE:-} == kill ]] && kill -KILL $$
    ot_tx_abort "test failure after step $OT_TX_N"
}

ot_tx_put() {  # <file> <file with the new content>: replaces <file> as a step
    local n=$(( OT_TX_N + 1 )) had=0
    mv -f -- "$2" "$OT_TX_DIR/new.$n" || ot_tx_abort "cannot prepare $1"
    if [[ -e $1 ]]; then
        cp -p -- "$1" "$OT_TX_DIR/old.$n" || ot_tx_abort "cannot keep a copy of $1"
        had=1
    fi
    ot_tx put "$1" "$n" "$had"
}

ot_tx_commit() {
    trap - ZERR INT TERM HUP
    : > "$OT_TX_DIR/committed"
    rm -rf -- "$OT_TX_DIR"
}

ot_tx_abort() {  # <reason>: undoes the open transaction and exits
    trap - ZERR
    trap '' INT TERM HUP
    (( ${OT_TX_N:-0} == 0 )) || print -u2 "overtime: $1; undoing the changes made so far"
    ot_tx_rollback
    trap - INT TERM HUP
    ot_die "$1"
}

ot_tx_rollback() {  # undoes every recorded step, newest first
    local -a lines fields
    local i
    [[ -f $OT_TX_DIR/journal && ! -e $OT_TX_DIR/committed ]] || { rm -rf -- "$OT_TX_DIR"; return 0; }
    lines=("${(@f)$(<"$OT_TX_DIR/journal")}")
    for (( i = ${#lines}; i >= 1; i-- )); do
        [[ -z ${lines[i]} || ${lines[i]} == \#* ]] && continue
        fields=("${(@ps:\t:)lines[i]}")
        if ! (( ${+functions[ot_undo_${fields[1]}]} )) || ! "ot_undo_${fields[1]}" "${(@)fields[2,-1]}"; then
            print -u2 "overtime: could not undo: ${lines[i]//$OT_TAB/ }"
        fi
    done
    rm -rf -- "$OT_TX_DIR"
}

ot_tx_recover() {  # rolls back an interrupted change; true when there was one
    ot_lock
    if [[ -e $OT_TX_DIR/committed || ! -f $OT_TX_DIR/journal ]]; then
        rm -rf -- "$OT_TX_DIR"
        return 1
    fi
    trap '' INT TERM HUP
    ot_tx_rollback
    trap - INT TERM HUP
    return 0
}

# Steps. Each undo is harmless when its step never happened.

ot_do_link() { [[ ! -e $1 && ! -L $1 ]] && ln -s -- "$2" "$1" }  # <link> <target>
ot_undo_link() {
    if [[ -L $1 && $(readlink -- "$1") == "$2" ]]; then rm -f -- "$1"; fi
    return 0
}
ot_do_unlink() { [[ -L $1 && $(readlink -- "$1") == "$2" ]] && rm -f -- "$1" }  # <link> <target>
ot_undo_unlink() {
    if [[ ! -e $1 && ! -L $1 ]]; then ln -s -- "$2" "$1"; fi
    return 0
}
ot_do_retarget() {  # <link> <new target> <old target, empty if none>: in one step
    local tmp="$1.new-$$"
    [[ -L $1 || ! -e $1 ]] || return 1
    rm -f -- "$tmp"
    ln -s -- "$2" "$tmp" && mv -fh -- "$tmp" "$1"
}
ot_undo_retarget() {
    [[ -L $1 && $(readlink -- "$1") == "$2" ]] || return 0
    if [[ -z $3 ]]; then rm -f -- "$1"; else ot_do_retarget "$1" "$3"; fi
    return 0
}
ot_do_mkdir() { mkdir -- "$1" }
ot_undo_mkdir() { rmdir -- "$1" 2>/dev/null; return 0 }
ot_do_move() { [[ -e $1 && ! -e $2 ]] && mv -- "$1" "$2" }  # <from> <to>
ot_undo_move() {
    if [[ -e $2 && ! -e $1 ]]; then mv -- "$2" "$1"; fi
    return 0
}
ot_do_put() { mv -f -- "$OT_TX_DIR/new.$2" "$1" }  # <file> <step number> <existed 1|0>
ot_undo_put() {
    if [[ $3 == 1 ]]; then
        [[ ! -e $OT_TX_DIR/old.$2 ]] || cp -p -- "$OT_TX_DIR/old.$2" "$1"
    else
        rm -f -- "$1"
    fi
    return 0
}
ot_do_match() { ot_match_set "$1" "$2" "$3" "$4" }  # <Xcode.app> <canonical> <SDK build> <to> <from>
ot_undo_match() { ot_match_set "$1" "$2" "$3" "$5"; return 0 }
ot_do_pref() { ot_pref "$@" }  # <key> <value> add|remove
ot_undo_pref() {
    if [[ $3 == add ]]; then ot_pref "$1" "$2" remove; else ot_pref "$1" "$2" add; fi
    return 0
}
ot_do_rename() { ot_set_xcode_name "$1" "$2" "$3" }  # <Xcode.app> <name> <display> <old name> <old display>
ot_undo_rename() { ot_set_xcode_name "$1" "$4" "$5"; return 0 }

# --- What the steps change

# Pairs the SDK build with a simulator runtime ("default" for Xcode's own choice).
ot_match_set() {  # <Xcode.app> <canonical> <SDK build> <runtime build|default>
    local -a which=("$4")
    [[ $4 == default ]] && which=(--default)
    DEVELOPER_DIR="$1/Contents/Developer" xcrun simctl runtime match set "$2" $which --sdkBuild "$3" >/dev/null 2>&1
}

# The runtime Xcode uses for an SDK now and its default: "<chosen> <default>".
ot_match_get() {  # <Xcode.app> <canonical>
    local json key=${2//./\\.} chosen def
    json=$(DEVELOPER_DIR="$1/Contents/Developer" xcrun simctl runtime match list -j 2>/dev/null) || return 1
    chosen=$(print -r -- "$json" | plutil -extract "$key.chosenRuntimeBuild" raw -o - - 2>/dev/null) || return 1
    def=$(print -r -- "$json" | plutil -extract "$key.defaultBuild" raw -o - - 2>/dev/null) || def=none
    print -r -- "$chosen $def"
}

# Newest available simulator runtime of each platform family (iOS, tvOS):
# fills OT_RT_BUILD and OT_RT_VERSION.
ot_runtimes() {  # <Xcode.app>
    typeset -gA OT_RT_BUILD=() OT_RT_VERSION=()
    local json i=0 build plat version avail
    autoload -Uz is-at-least
    json=$(DEVELOPER_DIR="$1/Contents/Developer" xcrun simctl list runtimes -j 2>/dev/null) || return 0
    while build=$(print -r -- "$json" | plutil -extract runtimes.$i.buildversion raw -o - - 2>/dev/null); do
        plat=$(print -r -- "$json" | plutil -extract runtimes.$i.platform raw -o - - 2>/dev/null) || plat=
        version=$(print -r -- "$json" | plutil -extract runtimes.$i.version raw -o - - 2>/dev/null) || version=
        avail=$(print -r -- "$json" | plutil -extract runtimes.$i.isAvailable raw -o - - 2>/dev/null) || avail=
        if [[ $avail == true && -n $plat && -n $version ]]; then
            if [[ -z ${OT_RT_VERSION[$plat]:-} ]] || is-at-least "${OT_RT_VERSION[$plat]}" "$version"; then
                OT_RT_VERSION[$plat]=$version OT_RT_BUILD[$plat]=$build
            fi
        fi
        (( ++i ))
    done
    return 0
}

ot_runtime_family() {  # <platform>
    case $1 in
        iPhoneOS) print iOS ;;
        AppleTVOS) print tvOS ;;
        *) return 1 ;;
    esac
}

# Items of an array in Xcode's preferences, one per line; fails when the key is absent.
ot_pref_values() {  # <key>
    local out line
    out=$(defaults read com.apple.dt.Xcode "$1" 2>/dev/null) || return 1
    for line in "${(@f)out}"; do
        line=${line//[[:space:]]/}
        line=${line%,}
        [[ $line == '(' || $line == ')' || -z $line ]] && continue
        [[ $line == \"*\" ]] && line=${${line#\"}%\"}
        print -r -- "$line"
    done
    return 0
}

ot_pref() {  # <key> <value> add|remove
    local -a values
    if [[ $3 == add ]]; then
        defaults write com.apple.dt.Xcode "$1" -array-add "$2"
        return
    fi
    values=("${(@f)$(ot_pref_values "$1")}")
    values=(${values:#$2})
    values=(${values:#})
    defaults write com.apple.dt.Xcode "$1" -array "${values[@]}"
}

# Xcode's Interface Builder helpers (ibtoold) keep running between builds and keep
# the SDKs and simulator runtimes they found when they started. After the SDKs of
# their Xcode changed, an iOS build with a storyboard or xib then fails with
# "iOS <version> Platform Not Installed". So the helpers of a changed Xcode are
# quit; they start again when needed. Helpers of other Xcodes and users stay.
ot_quit_ib_helpers() {  # <Xcode.app> ...
    local pid cmd exe x n=0
    (( $# )) || return 0
    for pid in ${(f)"$(pgrep -U $UID -x ibtoold 2>/dev/null)"}; do
        cmd=$(ps -o command= -p $pid 2>/dev/null) || continue
        [[ $cmd == /*/ibtoold(| *) ]] || continue
        exe=${${cmd%%/ibtoold*}:A}/ibtoold  # the program, with symlinks resolved
        for x in "$@"; do
            if [[ $exe == "${x:A}/Contents/Developer/usr/bin/ibtoold" ]]; then
                kill -TERM $pid 2>/dev/null && (( ++n ))
                break
            fi
        done
    done
    (( n == 0 )) || ot_info "quit $n Interface Builder helper(s) that still used the SDKs from before; they start again when needed"
    return 0
}

# Sets both name entries of an Xcode's Info.plist (an empty display name removes
# that entry) and lets Launch Services pick up the change.
ot_set_xcode_name() {  # <Xcode.app> <name> <display name>
    local plist="$1/Contents/Info.plist"
    plutil -replace CFBundleName -string "$2" "$plist" || return 1
    if [[ -n $3 ]]; then
        plutil -replace CFBundleDisplayName -string "$3" "$plist" || return 1
    else
        plutil -remove CFBundleDisplayName "$plist" >/dev/null 2>&1 || true
    fi
    "$OT_LSREGISTER" -f "$1" >/dev/null 2>&1 || true
}

# --- The manifest

ot_manifest_load() {  # fills OT_M with its entries
    typeset -ga OT_M=()
    local line
    [[ -f $OT_MANIFEST ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -z $line || $line == \#* ]] && continue
        OT_M+=("$line")
    done < "$OT_MANIFEST"
    return 0
}

ot_manifest_put() {  # writes OT_M as the new manifest, as a step
    local tmp=$OT_TX_DIR/manifest.new
    {
        print -r -- "# overtime manifest 1"
        print -r -- "# Changes Overtime made outside $OT_HOME. Each is undone only while it is unchanged."
        print -r -- "# link <Xcode> <Xcode build> <platform> <link> <target> <change id>"
        print -r -- "# match <Xcode> <platform> <SDK name> <SDK build> <runtime set> <runtime before> <change id>"
        print -r -- "# pref <Xcode preference> <value added> <change id>"
        (( ${#OT_M} )) && print -rl -- "${OT_M[@]}"
    } > "$tmp"
    ot_tx_put "$OT_MANIFEST" "$tmp"
}

# A runtime pairing from the manifest goes back to what it was, unless someone
# changed it since.
ot_match_restore() {  # <match entry>
    local -a f
    local now
    f=("${(@ps:\t:)1}")
    if now=$(ot_match_get "${f[2]}" "${f[4]}") && [[ ${now%% *} != "${f[6]}" ]]; then
        ot_info "left alone: simulator runtime pairing of ${f[4]} (changed outside Overtime)"
        return 0
    fi
    ot_tx match "${f[2]}" "${f[4]}" "${f[5]}" "${f[7]}" "${f[6]}"
}

# --- Taking over the state of Overtime 3.0 and earlier

# Version 3.0 kept SDK copies <platform><version>-x86.sdk directly in $OT_HOME,
# with links <platform>.sdk to them, had no manifest and renamed the prepared Xcode
# to "Xcode SDK <version>". This moves the copies into an SDK set, takes over only
# those links in Xcode that point into $OT_HOME and gives Xcode its name back.
# Steps of the open transaction; OT_M must be loaded.
ot_migrate() {
    ot_is_legacy || return 0
    local version id inst alias t p xcode lnk build canonical sdkbuild now name display
    local -a plats
    version=$(ot_env_value "$OT_HOME/sdk.env" OT_SDK_VERSION) || version=
    id="legacy-${version:-unknown}"
    inst=$OT_INSTALLS/$id
    ot_info "taking over the SDK set of an earlier Overtime version as $id"
    [[ -d $OT_INSTALLS ]] || ot_tx mkdir "$OT_INSTALLS"
    [[ ! -e $inst ]] || ot_tx_abort "cannot take over the earlier SDK set: $inst exists"
    ot_tx mkdir "$inst"
    for alias in "$OT_HOME"/*.sdk(N@); do
        p=${${alias:t}%.sdk}
        t=$(readlink -- "$alias")
        [[ $t != */* && -d $OT_HOME/$t ]] || continue
        ot_tx move "$OT_HOME/$t" "$inst/$p.sdk"
        ot_tx retarget "$alias" "current/$p.sdk" "$t"
        plats+=($p)
    done
    (( ${plats[(Ie)MacOSX]} )) || ot_tx_abort "the SDK set of the earlier version has no macOS SDK; run the setup again"
    ot_env_lines OT_INSTALL_ID "$id" \
        OT_SDK_VERSION "$version" \
        OT_SDK_CANONICAL "$(ot_env_value "$OT_HOME/sdk.env" OT_SDK_CANONICAL)" \
        OT_SDK_BUILD "$(ot_sdk_build "$inst/MacOSX.sdk")" \
        OT_SWIFT_VERSION "$(ot_env_value "$OT_HOME/sdk.env" OT_SWIFT_VERSION)" \
        OT_PLATFORMS "${$(ot_env_value "$OT_HOME/sdk.env" OT_PLATFORMS):-$plats}" \
        OT_TOOLCHAIN "$(ot_env_value "$OT_HOME/toolchain.env" OT_TOOLCHAIN)" \
        OT_TOOLCHAIN_ID "$(ot_env_value "$OT_HOME/toolchain.env" OT_TOOLCHAIN_ID)" \
        > "$OT_TX_DIR/install.env"
    ot_tx_put "$inst/install.env" "$OT_TX_DIR/install.env"
    ot_tx retarget "$OT_HOME/current" "sdks/$id" ""

    xcode=$(ot_prepared_xcode)
    [[ -n $xcode && -d $xcode/Contents/Developer ]] || return 0
    build=$(ot_xcode_build "$xcode")
    for lnk in "$xcode"/Contents/Developer/Platforms/*.platform/Developer/SDKs/*.sdk(N@); do
        t=$(readlink -- "$lnk")
        p=${${lnk:h:h:h}:t:r}
        if [[ $t == "$OT_HOME"/* ]]; then
            OT_M+=("link$OT_TAB$xcode$OT_TAB$build$OT_TAB$p$OT_TAB$lnk$OT_TAB$t$OT_TAB$OT_TX_ID")
            ot_info "taken over: $lnk"
        elif [[ $t == /* ]]; then
            ot_info "left alone: $lnk (points to $t; not made by Overtime)"
        fi
    done
    # Version 3.0 paired runtimes without recording what was there before; the
    # pairing of these SDK builds can only have come from it.
    for p in iPhoneOS AppleTVOS; do
        [[ -d $inst/$p.sdk ]] || continue
        canonical=$(ot_sdk_value "$inst/$p.sdk" CanonicalName) || continue
        sdkbuild=$(ot_sdk_build "$inst/$p.sdk") || continue
        now=$(ot_match_get "$xcode" "$canonical") || continue
        [[ ${now%% *} != "${now##* }" ]] || continue
        OT_M+=("match$OT_TAB$xcode$OT_TAB$p$OT_TAB$canonical$OT_TAB$sdkbuild$OT_TAB${now%% *}${OT_TAB}default$OT_TAB$OT_TX_ID")
    done
    name=$(plutil -extract CFBundleName raw "$xcode/Contents/Info.plist" 2>/dev/null) || name=
    if [[ $name == "Xcode SDK "* ]]; then
        display=$(plutil -extract CFBundleDisplayName raw "$xcode/Contents/Info.plist" 2>/dev/null) || display=
        ot_tx rename "$xcode" "${OT_XCODE_NAME:-Xcode}" "${OT_XCODE_DISPLAY_NAME-Xcode}" "$name" "$display"
        ot_info "${xcode:t} is called \"${OT_XCODE_NAME:-Xcode}\" again"
    fi
    return 0
}

# --- Switching

# Makes an SDK set the one in use and adds its SDKs to Xcode (on), or takes all of
# Overtime's changes out of Xcode again (off; uninstall also removes the
# preferences it added). One transaction: when a step or check fails, everything
# is undone and nothing is left half done.
#
#   ot_apply <Xcode.app> <SDK set id, empty for the current one> on|off|select|uninstall [build]
#
# "select" only makes the set the one in use and leaves Xcode as it is (for a
# rollback while Overtime is switched off). "build" also builds and runs a small
# Swift program before keeping the change.
ot_apply() {
    local xcode=${1:A} id=$2 mode=$3 check=${4:-}
    local e p dir version lnk target canonical sdkbuild family now prev cur_id prev_id inst xbuild listed out key alias t
    local -a f want unlinks matches conflicts linked new_m match_m prefs_rm
    local -A want_path keep_link keep_match unlink_path
    ot_tx_begin "$mode ${id:-current} $xcode"
    ot_manifest_load
    ot_migrate
    cur_id=$(ot_current_id) prev_id=$(ot_previous_id)
    [[ -n $id ]] || id=$cur_id
    inst=$OT_INSTALLS/$id

    if [[ $mode == on || $mode == select ]]; then
        [[ -n $id && -f $inst/install.env ]] || ot_tx_abort "there is no complete SDK set${id:+ $id}; run the setup"
        ot_install_load "$inst"
        [[ -n ${OT_TOOLCHAIN_ID:-} && -x ${OT_TOOLCHAIN:-/nonexistent}/usr/bin/swiftc ]] \
            || ot_tx_abort "the Swift toolchain for the SDK set $id is missing; run scripts/install-toolchain.sh or the setup"
        [[ -r $inst/MacOSX.sdk/SDKSettings.plist ]] || ot_tx_abort "the macOS SDK of the set $id is missing"
    fi
    if [[ $mode == on ]]; then
        [[ -d $xcode/Contents/Developer ]] || ot_tx_abort "Xcode not found: $xcode"
        xbuild=$(ot_xcode_build "$xcode")
        for p in ${=OT_PLATFORMS}; do
            [[ -d $inst/$p.sdk ]] || continue
            dir=$(ot_platform_sdks "$xcode" "$p")
            if [[ ! -d $dir ]]; then
                ot_info "$p: ${xcode:t} has no such platform, left out"
                continue
            fi
            version=$(ot_sdk_value "$inst/$p.sdk" Version) || continue
            want+=($p)
            want_path[$p]=$dir/$p$version.sdk
        done
        (( ${want[(Ie)MacOSX]} )) || ot_tx_abort "the macOS SDK cannot be added to ${xcode:t}"
    fi

    # Links made before: kept when wanted as they are, else taken out. Links that no
    # longer point where Overtime pointed them are someone else's now.
    for e in $OT_M; do
        if [[ $mode == select ]]; then
            new_m+=("$e")
            continue
        fi
        f=("${(@ps:\t:)e}")
        case ${f[1]} in
            link)
                lnk=${f[5]} target=${f[6]}
                if [[ ! -L $lnk || $(readlink -- "$lnk") != "$target" ]]; then
                    [[ -e $lnk || -L $lnk ]] && ot_info "left alone: $lnk (changed outside Overtime)"
                    continue
                fi
                if [[ $mode == on && ${f[2]} == "$xcode" && ${want_path[${f[4]}]-} == "$lnk" && $target == "$OT_HOME/${f[4]}.sdk" ]]; then
                    keep_link[${f[4]}]=1
                else
                    unlinks+=("$e")
                    unlink_path[$lnk]=1
                fi
                ;;
            match) matches+=("$e") ;;
            pref) [[ $mode == uninstall ]] && prefs_rm+=("$e") || new_m+=("$e") ;;
            *) new_m+=("$e") ;;
        esac
    done

    # Nothing in Xcode is replaced. A taken name for the macOS SDK stops the change
    # before anything is changed; another platform whose name is taken is left out.
    for p in $want; do
        (( ${+keep_link[$p]} )) && continue
        lnk=${want_path[$p]}
        [[ -e $lnk || -L $lnk ]] || continue
        (( ${+unlink_path[$lnk]} )) && continue
        if [[ $p == MacOSX ]]; then
            conflicts+=("$lnk")
        else
            ot_info "$p: left out, $lnk exists and was not made by Overtime"
            want=(${want:#$p})
        fi
    done
    (( ${#conflicts} == 0 )) || ot_tx_abort "already present in ${xcode:t} and not made by Overtime, so nothing was changed: ${(j:, :)conflicts}"

    if [[ $mode == on || $mode == select ]]; then
        if [[ $id != "$cur_id" ]]; then
            ot_tx retarget "$OT_HOME/current" "sdks/$id" "${cur_id:+sdks/$cur_id}"
            [[ -z $cur_id ]] || ot_tx retarget "$OT_HOME/previous" "sdks/$cur_id" "${prev_id:+sdks/$prev_id}"
        fi
        for p in ${=OT_PLATFORMS}; do
            [[ -d $inst/$p.sdk ]] || continue
            alias=$OT_HOME/$p.sdk
            if [[ -L $alias ]]; then
                t=$(readlink -- "$alias")
                [[ $t == "current/$p.sdk" ]] || ot_tx retarget "$alias" "current/$p.sdk" "$t"
            elif [[ -e $alias ]]; then
                ot_tx_abort "unexpected item in the way: $alias"
            else
                ot_tx link "$alias" "current/$p.sdk"
            fi
        done
    fi

    for e in $matches; do
        f=("${(@ps:\t:)e}")
        if [[ $mode == on && ${f[2]} == "$xcode" && ${+keep_link[${f[3]}]} == 1 \
              && ${f[5]} == "$(ot_sdk_build "$inst/${f[3]}.sdk")" ]]; then
            keep_match[${f[3]}]=$e
        else
            ot_match_restore "$e"
        fi
    done
    for e in $unlinks; do
        f=("${(@ps:\t:)e}")
        ot_tx unlink "${f[5]}" "${f[6]}"
    done
    for p in $want; do
        (( ${+keep_link[$p]} )) || ot_tx link "${want_path[$p]}" "$OT_HOME/$p.sdk"
    done

    if [[ $mode == on || $mode == select ]]; then
        ot_env_lines OT_SDK "$OT_HOME/MacOSX.sdk" OT_SDK_VERSION "$OT_SDK_VERSION" \
            OT_SDK_CANONICAL "$OT_SDK_CANONICAL" OT_SWIFT_VERSION "$OT_SWIFT_VERSION" \
            OT_PLATFORMS "$OT_PLATFORMS" OT_INSTALL_ID "$id" > "$OT_TX_DIR/sdk.env"
        ot_tx_put "$OT_HOME/sdk.env" "$OT_TX_DIR/sdk.env"
        ot_env_lines OT_TOOLCHAIN "$OT_TOOLCHAIN" OT_TOOLCHAIN_ID "$OT_TOOLCHAIN_ID" > "$OT_TX_DIR/toolchain.env"
        ot_tx_put "$OT_HOME/toolchain.env" "$OT_TX_DIR/toolchain.env"
        {
            ot_env_lines OT_PATCHED_XCODE "$xcode"
            [[ -z ${OT_UNUSED_COPY:-} ]] || ot_env_lines OT_UNUSED_COPY "$OT_UNUSED_COPY"
        } > "$OT_TX_DIR/patch.env"
        ot_tx_put "$OT_HOME/patch.env" "$OT_TX_DIR/patch.env"
    fi

    if [[ $mode == on ]]; then

        # Check that Xcode now lists the SDKs. An SDK it does not accept is taken
        # out again; without the macOS SDK the whole change is undone.
        listed=$(DEVELOPER_DIR="$xcode/Contents/Developer" xcodebuild -showsdks 2>/dev/null) || listed=
        for p in $want; do
            canonical=$(ot_sdk_value "$inst/$p.sdk" CanonicalName) || canonical=
            if [[ -n $canonical && $listed == *"-sdk $canonical"* ]]; then
                linked+=($p)
                continue
            fi
            [[ $p == MacOSX ]] && ot_tx_abort "${xcode:t} does not list ${canonical:-the macOS SDK} after adding it"
            ot_info "$p: ${xcode:t} does not accept ${canonical:-this SDK}, left out"
            ot_tx unlink "${want_path[$p]}" "$OT_HOME/$p.sdk"
            unset "keep_match[$p]"
        done
        if [[ $check == build ]]; then
            ot_info "checking a small Swift build with the SDK $OT_SDK_VERSION"
            out=$(ot_check_swift_build "$xcode" 2>&1) || ot_tx_abort "the test build failed: ${${out//$'\n'/ }[1,300]}"
        fi

        # Xcode uses an iOS or tvOS SDK only together with a simulator runtime of
        # the same version, even for device builds (asset catalogs are compiled with
        # it). There are no runtimes of the newer versions for Intel Macs, so each
        # newer device SDK is paired with the newest runtime of its platform
        # ("simctl runtime match", per user and only for that SDK build).
        ot_runtimes "$xcode"
        autoload -Uz is-at-least
        for p in $linked; do
            family=$(ot_runtime_family "$p") || continue
            canonical=$(ot_sdk_value "$inst/$p.sdk" CanonicalName) || continue
            version=$(ot_sdk_value "$inst/$p.sdk" Version) || continue
            sdkbuild=$(ot_sdk_build "$inst/$p.sdk") || continue
            if [[ -n ${keep_match[$p]-} ]]; then
                f=("${(@ps:\t:)keep_match[$p]}")
                if now=$(ot_match_get "$xcode" "$canonical") && [[ ${now%% *} == "${f[6]}" && ${f[6]} == "${OT_RT_BUILD[$family]-}" ]]; then
                    match_m+=("${keep_match[$p]}")
                    continue
                fi
                ot_match_restore "${keep_match[$p]}"
            fi
            if [[ -z ${OT_RT_BUILD[$family]-} ]]; then
                ot_info "$p: no $family simulator runtime installed; building for it needs one (Xcode > Settings > Components)"
                continue
            fi
            is-at-least "$version" "${OT_RT_VERSION[$family]}" && continue
            prev=default
            if now=$(ot_match_get "$xcode" "$canonical"); then
                [[ ${now%% *} == "${OT_RT_BUILD[$family]}" ]] && continue
                [[ ${now%% *} != "${now##* }" ]] && prev=${now%% *}
            fi
            ot_tx match "$xcode" "$canonical" "$sdkbuild" "${OT_RT_BUILD[$family]}" "$prev"
            match_m+=("match$OT_TAB$xcode$OT_TAB$p$OT_TAB$canonical$OT_TAB$sdkbuild$OT_TAB${OT_RT_BUILD[$family]}$OT_TAB$prev$OT_TAB$OT_TX_ID")
            ot_info "$p: $canonical paired with the $family ${OT_RT_VERSION[$family]} simulator runtime"
        done

        # Xcode shows its platform chooser once for every SDK build it has not
        # presented yet and opens no project until it is dismissed. Marking the SDK
        # as presented in Xcode's preferences lets it open projects straight away.
        for p in $linked; do
            canonical=$(ot_sdk_value "$inst/$p.sdk" CanonicalName) || continue
            sdkbuild=$(ot_sdk_build "$inst/$p.sdk") || continue
            key=IDEPlatformsFirstLaunchPresentedSDKVersions-${canonical%%[0-9]*}
            out=$(ot_pref_values "$key") || continue
            (( ${${(f)out}[(Ie)$sdkbuild]} )) && continue
            ot_tx pref "$key" "$sdkbuild" add
            new_m+=("pref$OT_TAB$key$OT_TAB$sdkbuild$OT_TAB$OT_TX_ID")
        done

        for p in $linked; do
            new_m+=("link$OT_TAB$xcode$OT_TAB$xbuild$OT_TAB$p$OT_TAB${want_path[$p]}$OT_TAB$OT_HOME/$p.sdk$OT_TAB$OT_TX_ID")
        done
        new_m+=($match_m)
    fi

    for e in $prefs_rm; do
        f=("${(@ps:\t:)e}")
        ot_tx pref "${f[2]}" "${f[3]}" remove
    done

    OT_M=($new_m)
    ot_manifest_put
    ot_tx_commit
    ot_quit_ib_helpers ${(k)OT_TX_XCODES}
    if [[ $mode == on || $mode == select ]]; then
        : > "$inst/.activated"
        ot_cleanup
    fi
    return 0
}

# Builds and runs a small Swift program against the SDK set in use, with its
# toolchain and the linker of <Xcode.app>. Prints the SDK version the program records.
ot_check_swift_build() {  # <Xcode.app>
    local work sdk=$OT_HOME/MacOSX.sdk out recorded rc=0
    work=$(mktemp -d) || return 1
    print 'print("overtime-ok")' > "$work/main.swift"
    if ! DEVELOPER_DIR="$1/Contents/Developer" "${OT_TOOLCHAIN:-/nonexistent}/usr/bin/swiftc" -sdk "$sdk" \
            -target x86_64-apple-macos13 -Xclang-linker -isysroot -Xclang-linker "$sdk" \
            "$work/main.swift" -o "$work/check" > "$work/log" 2>&1; then
        tail -5 "$work/log"
        rc=1
    elif ! out=$("$work/check" 2>&1) || [[ $out != overtime-ok ]]; then
        print -r -- "the test program did not run: $out"
        rc=1
    else
        recorded=$(otool -l "$work/check" 2>/dev/null | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "sdk" { print $2; exit }')
        print -r -- "sdk ${recorded:-unknown}"
    fi
    rm -rf -- "$work"
    return $rc
}

# Removes SDK sets that are neither in use nor kept for a rollback, and copies left
# by Overtime 3.0. A set that was never used (prepared by a setup that has not
# finished) stays for a week; an unfinished one (.partial) for a day.
ot_cleanup() {
    local cur prev d
    local -a aged
    cur=$(ot_current_id) prev=$(ot_previous_id)
    for d in "$OT_INSTALLS"/*(N/); do
        [[ ${d:t} == "$cur" || ${d:t} == "$prev" ]] && continue
        if [[ ${d:t} == *.partial ]]; then
            aged=($d(Nmh+24))
        elif [[ -e $d/.activated ]]; then
            aged=($d)
        else
            aged=($d(Nmd+7))
        fi
        (( ${#aged} )) && rm -rf -- "$d"
    done
    for d in "$OT_HOME"/*-x86.sdk(N/); do rm -rf -- "$d"; done
    return 0
}
