#!/bin/zsh
# =============================================================================
# mac-ops: tests for the isolated follow-up fixes of #68 (refs #60)
# Everything runs against a mktemp -d fixture: HOME and every MAC_OPS_* root
# are exported into it before anything is sourced, and the file aborts if
# HOME is still the real home directory. launchctl, crontab, ps and kill are
# shell functions or PATH stubs; no real agent is touched, no real process is
# listed or signalled, and no cleaning command runs.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Fixture (before sourcing anything) ---
TEST_TMPDIR=$(mktemp -d) || { print "[FAIL] mktemp -d failed"; exit 1; }
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
    print "[FAIL] cannot create fixture directory"
    exit 1
fi
_real_home=$(print -r -- ~"$(id -un)")
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_TMP_DIR="${TEST_TMPDIR}/scan-tmp"
export MAC_OPS_VAR_FOLDERS_DIR="${TEST_TMPDIR}/scan-var-folders"
export MAC_OPS_AERIALS_SYSTEM_DIR="${TEST_TMPDIR}/scan-aerials-system"
export MAC_OPS_SCHEDULED=false MAC_OPS_DRY_RUN=false
if [[ "${HOME}" == "${_real_home}" || "${HOME}" != "${TEST_TMPDIR}/"* ]]; then
    print "[FAIL] HOME is not inside the fixture (${HOME}); aborting"
    exit 1
fi
mkdir -p "${HOME}" "${MAC_OPS_HOME}" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"

# --- Test framework ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

assert_eq() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (expected: '$2', got: '$1')"
    fi
}

assert_output_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output does not contain: '$2')"
        print -r -- "$1" | sed 's/^/         | /' | head -20
    fi
}

assert_output_not_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" != *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output contains: '$2')"
    fi
}

# --- Project root ---
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

print "=== mac-ops #68 follow-up fix tests ==="
print ""

# =============================================================================
# Fix 6: run --dry-run while another run holds the lock
# _mac_ops_cmd_run is extracted from bin/mac-ops into a child zsh (ERR_EXIT,
# real lock.zsh and run.zsh). The lock is held by this test shell's PID.
# Everything after the lock step is a tripwire.
# =============================================================================
test_dry_run_lock_held() {
    print "[TEST] test_dry_run_lock_held"
    local fx="${TEST_TMPDIR}/lockfx" mode rc out err lock before dry sched
    for mode in interactive-dry scheduled-dry interactive-real; do
        rm -rf -- "${fx}"
        mkdir -p "${fx}/ops/.tmp" "${fx}/ops/.logs"
        lock="${fx}/ops/mac-ops.lock"
        zsh -f -c '
            MAC_OPS_ROOT="$1"
            source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
            _mac_ops_lock_pid_start "$2" && print -r -- "$2 ${REPLY}" > "$3"
        ' _ "${MAC_OPS_ROOT}" "$$" "${lock}"
        touch -t "$(date -v-10M +%Y%m%d%H%M.%S)" "${lock}"
        before=$(cat "${lock}")
        dry=true sched=false
        case "${mode}" in
            scheduled-dry) sched=true ;;
            interactive-real) dry=false ;;
        esac
        MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_DIR="${fx}/ops/.logs" MAC_OPS_LOCK_FILE="${lock}" \
        MAC_OPS_TRASH_DIR="${fx}/ops/.trash" MAC_OPS_META_DIR="${fx}/ops/.metadata" \
        MAC_OPS_DRY_RUN="${dry}" MAC_OPS_SCHEDULED="${sched}" \
        zsh -f -c '
            setopt ERR_EXIT PIPE_FAIL
            MAC_OPS_ROOT="$1"
            launchctl() { return 1; }
            for f in core/config core/logger core/lock core/schedule core/run core/trash; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
            source <(sed -n -e "/^_mac_ops_cmd_run() {/,/^}/p" "${MAC_OPS_ROOT}/bin/mac-ops")
            trip() { print -r -- "TRIPWIRE $1"; exit 97; }
            mac_ops_load_config() { return 0; }
            mac_ops_log_rotate() { return 0; }
            mac_ops_notify_run_end() { trip notify; }
            mac_ops_emergency_purge() { trip purge; }
            mac_ops_take_snapshot() { trip snapshot; }
            mac_ops_run_modules() { trip modules; }
            [[ "$(whence -w launchctl)" == "launchctl: function" ]] || { print REAL_LAUNCHCTL; exit 9; }
            _mac_ops_cmd_run ""
        ' _ "${MAC_OPS_ROOT}" >"${fx}/out" 2>"${fx}/err"
        rc=$?
        out=$(cat "${fx}/out"); err=$(cat "${fx}/err")
        assert_output_not_contains "${out}${err}" "TRIPWIRE" "${mode}: nothing after the lock step runs"
        assert_output_not_contains "${out}${err}" "REAL_LAUNCHCTL" "${mode}: launchctl is a test function"
        assert_eq "$(cat "${lock}")" "${before}" "${mode}: the holder's lock file is untouched"
        assert_eq "$(print -r -- "${fx}"/ops/runs/*.json(N) | wc -w | tr -d ' ')" "0" "${mode}: no run manifest written"
        case "${mode}" in
            interactive-dry)
                assert_eq "${rc}" "1" "interactive --dry-run with the lock held exits non-zero"
                assert_output_contains "${err}" "Nothing was previewed: run PID $$ holds the run lock (started 10m ago)" "interactive --dry-run says on stderr that nothing was previewed, with holder PID and age"
                ;;
            *)
                assert_eq "${rc}" "0" "${mode}: lock held still exits 0"
                assert_output_not_contains "${out}${err}" "Nothing was previewed" "${mode}: no 'nothing was previewed' line"
                ;;
        esac
    done
    rm -rf -- "${fx}"
}
test_dry_run_lock_held

# =============================================================================
# Fix 4: monitor kill skips security software and the calling shell's own
# process chain, fail-closed. ps and kill are shell functions over a fake
# process table (the child shell's $$ and a fake parent 555 are listed as
# high-memory candidates); kill only records its arguments.
# Usage: _monitor_kill_fx <input> <kills_file> <mode: normal|nohelper|nochain>
# =============================================================================
_monitor_kill_fx() {
    print -r -- "$1" | zsh -f -c '
        setopt ERR_EXIT
        MAC_OPS_ROOT="$1"; kills="$2"; mode="$3"
        for f in core/config core/logger core/safety utils/format; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
        [[ "${mode}" == nohelper ]] || source "${MAC_OPS_ROOT}/lib/utils/security-keywords.zsh"
        source "${MAC_OPS_ROOT}/lib/modules/monitor.zsh"
        typeset -A EXE PPID_OF
        EXE=(
            101 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
            202 /usr/local/bin/my-node-app
            303 /Applications/FortiClient.app/Contents/MacOS/FortiClient
            404 /opt/AhnLab/bin/v3daemon
            555 /usr/local/bin/my-terminal-helper
            $$ /bin/zsh
        )
        PPID_OF=( 101 1 202 1 303 1 404 1 555 1 $$ 555 )
        [[ "${mode}" == nochain ]] && PPID_OF[$$]=""
        ps() {
            if [[ "$1" == "-p" && "$3 $4" == "-o ppid=" ]]; then
                print -r -- "${PPID_OF[$2]}"; return 0
            fi
            # Session (#89): this shell has its own group and a terminal, the
            # fake processes are in other groups without a terminal
            if [[ "$1" == "-p" && "$3 $4" == "-o pgid=,tty=" ]]; then
                if [[ "$2" == "$$" ]]; then print -r -- "$$ ttys900"; else print -r -- "$2 ??"; fi
                return 0
            fi
            if [[ "$1" == "-p" && "$3 $4" == "-o comm=" ]]; then
                [[ -n "${EXE[$2]}" ]] && print -r -- "${EXE[$2]}"
                return 0
            fi
            if [[ "$1" == "-eo" ]]; then
                print -r -- "  PID    RSS  %CPU COMM"
                local k
                for k in "${(@k)EXE}"; do print -r -- "  ${k} 2097152  1.0 ${EXE[$k]}"; done
                return 0
            fi
            print -r -- "UNEXPECTED_PS $*"; return 1
        }
        kill() { print -r -- "$*" >> "${kills}"; return 0; }
        [[ "$(whence -w kill)" == "kill: function" && "$(whence -w ps)" == "ps: function" ]] || { print REAL_KILL_OR_PS; exit 9; }
        print -r -- "SELF=$$"
        mac_ops_monitor_kill 500
    ' _ "${MAC_OPS_ROOT}" "$2" "$3" 2>&1
}

test_monitor_kill_guards() {
    print "[TEST] test_monitor_kill_guards"
    local fx="${TEST_TMPDIR}/killfx" out self input
    mkdir -p "${fx}"
    : > "${fx}/kills"
    out=$(_monitor_kill_fx all "${fx}/kills" normal)
    self="${${out#*SELF=}%%$'\n'*}"
    assert_output_not_contains "${out}" "REAL_KILL_OR_PS" "kill and ps are test functions"
    assert_output_not_contains "${out}" "UNEXPECTED_PS" "every ps call matches the fake table"
    assert_eq "$(cat "${fx}/kills")" "-15 202" "all: only the ordinary process (202) gets SIGTERM"
    assert_output_contains "${out}" "FortiClient (PID 303): security software" "all: FortiClient skipped as security software (name)"
    assert_output_contains "${out}" "v3daemon (PID 404): security software" "all: /opt/AhnLab/... skipped as security software (path)"
    assert_output_contains "${out}" "zsh (PID ${self}): this shell or one of its parent processes" "all: the calling shell is skipped"
    assert_output_contains "${out}" "my-terminal-helper (PID 555): this shell or one of its parent processes" "all: the calling shell's parent is skipped"
    assert_output_contains "${out}" "WindowServer (PID 101): protected process" "all: protected name still skipped"

    for input in 303 404 555 101; do
        : > "${fx}/kills"
        out=$(_monitor_kill_fx "${input}" "${fx}/kills" normal)
        assert_eq "$(grep -c . "${fx}/kills")" "0" "typed PID ${input}: nothing signalled"
    done
    : > "${fx}/kills"
    out=$(_monitor_kill_fx 202 "${fx}/kills" normal)
    assert_eq "$(cat "${fx}/kills")" "-15 202" "typed PID 202: ordinary process gets SIGTERM"

    : > "${fx}/kills"
    out=$(_monitor_kill_fx all "${fx}/kills" nohelper)
    assert_eq "$(grep -c . "${fx}/kills")" "0" "security helper missing: nothing signalled (fail-closed)"
    assert_output_contains "${out}" "my-node-app (PID 202): security software check unavailable" "security helper missing: reason shown"

    : > "${fx}/kills"
    out=$(_monitor_kill_fx all "${fx}/kills" nochain)
    assert_eq "$(grep -c . "${fx}/kills")" "0" "parent chain unreadable: nothing signalled (fail-closed)"
    assert_output_contains "${out}" "cannot read the parent processes of this shell" "parent chain unreadable: reason shown"
    rm -rf -- "${fx}"
}
test_monitor_kill_guards

# =============================================================================
# Fix 5: help text lists what the parser accepts
# =============================================================================
test_help_text() {
    print "[TEST] test_help_text"
    local out want
    out=$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" help 2>&1)
    for want in "monitor, monitor show" "monitor -h is the same" "runs [N]" \
        "help, -h, --help" "version, -v, --version" "restore --run=<run-id>" \
        'ask
                   for a PID or "all", and send SIGTERM'; do
        assert_output_contains "${out}" "${want}" "help lists: ${want%%$'\n'*}"
    done
    assert_output_not_contains "${out}" "Kill processes using" "help no longer says 'Kill processes using'"
    assert_eq "$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" -h 2>&1)" "${out}" "-h prints the help"
    assert_eq "$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" -v 2>&1)" "$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" version 2>&1)" "-v prints the version"
}
test_help_text

# =============================================================================
# Fix 3: analyze counts /private/var/folders once and leaves APFS clones out
# of "Reclaimable". Fixture layout: <vf>/ab/cd/{T,X} like the real
# <xx>/<id>/{C,T,X,0}; every level is owned by the test user, so the old
# code added the same blocks once per level. brew and docker are shell
# functions that fail (category N/A).
# =============================================================================
test_analyze_var_folders() {
    print "[TEST] test_analyze_var_folders"
    local fx="${TEST_TMPDIR}/analyzefx" out before after
    mkdir -p "${fx}/home" "${fx}/tmp" "${fx}/vf/ab/cd/T/work" "${fx}/vf/ab/cd/X/com.example.app.code_sign_clone/inner"
    dd if=/dev/zero of="${fx}/vf/ab/cd/T/work/data" bs=1024 count=3072 2>/dev/null
    dd if=/dev/zero of="${fx}/vf/ab/cd/X/com.example.app.code_sign_clone/inner/blob" bs=1024 count=2048 2>/dev/null
    before=$(cd "${fx}" && find . -exec stat -f '%N %z %m' {} + | LC_ALL=C sort)
    out=$(HOME="${fx}/home" MAC_OPS_HOME="${fx}/home/.mac-ops" MAC_OPS_LOG_DIR="${fx}/home/.mac-ops/.logs" \
        MAC_OPS_TRASH_DIR="${fx}/home/.mac-ops/.trash" MAC_OPS_TMP_DIR="${fx}/tmp" MAC_OPS_VAR_FOLDERS_DIR="${fx}/vf" MAC_OPS_AERIALS_SYSTEM_DIR="${fx}/aerials-system" \
        zsh -f -c '
        setopt ERR_EXIT
        MAC_OPS_ROOT="$1"; fx="$2"
        for f in core/config core/logger core/disk utils/format; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
        source "${MAC_OPS_ROOT}/lib/modules/analyze.zsh"
        brew() { return 1; }
        docker() { return 1; }
        clone=$(mac_ops_get_dir_size "${fx}/vf/ab/cd/X/com.example.app.code_sign_clone")
        all=$(mac_ops_get_dir_size "${fx}/vf")
        print -r -- "EXPECT_VF=$(mac_ops_format_bytes $((all - clone)))"
        print -r -- "EXPECT_CLONE=$(mac_ops_format_bytes ${clone})"
        mac_ops_analyze
    ' _ "${MAC_OPS_ROOT}" "${fx}" 2>&1)
    local exp_vf="${${out#*EXPECT_VF=}%%$'\n'*}" exp_clone="${${out#*EXPECT_CLONE=}%%$'\n'*}"
    assert_output_contains "${out}" "System Temp Folders: ${exp_vf}" "var/folders counted once, without the clone (${exp_vf})"
    assert_output_contains "${out}" "APFS clones (not reclaimable: shares blocks with the original): ${exp_clone}" "clone directory reported separately (${exp_clone})"
    after=$(cd "${fx}" && find . -path ./home -prune -o -exec stat -f '%N %z %m' {} + | LC_ALL=C sort)
    before=$(print -r -- "${before}" | grep -v '^\./home')
    assert_eq "${after}" "${before}" "analyze changed nothing in the scanned fixture"
    rm -rf -- "${fx}"
}
test_analyze_var_folders

# Directories owned by another user (simulated: find is a function that drops
# the listed "foreign" paths from -user results): a user directory under a
# foreign one is its own root, a foreign child of a user root is not a root,
# and nothing is counted twice
test_analyze_var_folders_foreign() {
    print "[TEST] test_analyze_var_folders_foreign"
    local fx="${TEST_TMPDIR}/analyzeforeignfx" out f
    mkdir -p "${fx}/home" "${fx}/tmp" "${fx}/vf/ab/mine/T" "${fx}/vf/ab/mine/Z" "${fx}/vf/cd/theirs/T" "${fx}/vf/cd/theirs/C"
    for f in ab/mine/T/a ab/mine/Z/b cd/theirs/T/c cd/theirs/C/d; do
        dd if=/dev/zero of="${fx}/vf/${f}" bs=1024 count=1024 2>/dev/null
    done
    print -l "${fx}/vf" "${fx}/vf/ab" "${fx}/vf/cd" "${fx}/vf/ab/mine/Z" "${fx}/vf/cd/theirs" "${fx}/vf/cd/theirs/C" > "${fx}/foreign"
    out=$(HOME="${fx}/home" MAC_OPS_HOME="${fx}/home/.mac-ops" MAC_OPS_LOG_DIR="${fx}/home/.mac-ops/.logs" \
        MAC_OPS_TRASH_DIR="${fx}/home/.mac-ops/.trash" MAC_OPS_TMP_DIR="${fx}/tmp" MAC_OPS_VAR_FOLDERS_DIR="${fx}/vf" MAC_OPS_AERIALS_SYSTEM_DIR="${fx}/aerials-system" \
        zsh -f -c '
        MAC_OPS_ROOT="$1"; fx="$2"
        for f in core/config core/logger core/disk utils/format; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
        source "${MAC_OPS_ROOT}/lib/modules/analyze.zsh"
        brew() { return 1; }
        docker() { return 1; }
        find() {
            if [[ " $* " == *" -user "* ]]; then command find "$@" | grep -vxF -f "${fx}/foreign"
            else command find "$@"; fi
        }
        print -r -- "EXPECT_VF=$(mac_ops_format_bytes $(( $(mac_ops_get_dir_size "${fx}/vf/ab/mine") + $(mac_ops_get_dir_size "${fx}/vf/cd/theirs/T") )))"
        mac_ops_analyze
    ' _ "${MAC_OPS_ROOT}" "${fx}" 2>&1)
    local exp_vf="${${out#*EXPECT_VF=}%%$'\n'*}"
    assert_output_contains "${out}" "System Temp Folders: ${exp_vf}" "foreign parent and child: each user root counted once (${exp_vf})"
    rm -rf -- "${fx}"
}
test_analyze_var_folders_foreign

# =============================================================================
# Fix 2b: the rendered plist's log paths follow MAC_OPS_HOME. With the
# default MAC_OPS_HOME the bytes are identical to the template rendered with
# ${HOME}/.mac-ops (what install wrote before). launchctl is a function.
# Usage: _schedule_install_fx <home> <mac_ops_home or ""> [package_root]
# launchctl calls are recorded in <home>/launchctl.log; TMPDIR is <home>/tmp
# =============================================================================
_schedule_install_fx() {
    mkdir -p "$1/tmp"
    HOME="$1" TMPDIR="$1/tmp" zsh -f -c '
        MAC_OPS_ROOT="$1"
        unset MAC_OPS_HOME MAC_OPS_LOG_DIR
        [[ -n "$2" ]] && export MAC_OPS_HOME="$2"
        export MAC_OPS_DRY_RUN=false
        launchctl() { print -r -- "launchctl $*" >> "${HOME}/launchctl.log"; return 0; }
        [[ "$(whence -w launchctl)" == "launchctl: function" ]] || { print REAL_LAUNCHCTL; exit 9; }
        source "${MAC_OPS_ROOT}/lib/core/config.zsh"; source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
        source "${MAC_OPS_ROOT}/lib/core/schedule.zsh"
        # Optional fixture package root (its launchd/ templates are used)
        [[ -n "$3" ]] && MAC_OPS_ROOT="$3"
        mac_ops_schedule_install cleanup && mac_ops_schedule_install monitor && print INSTALLED
    ' _ "${MAC_OPS_ROOT}" "$2" "${3:-}" 2>&1
}

test_schedule_plist_home() {
    print "[TEST] test_schedule_plist_home"
    local fx="${TEST_TMPDIR}/schedfx" out agent bin
    mkdir -p "${fx}/a" "${fx}/b"
    out=$(_schedule_install_fx "${fx}/a" "")
    assert_output_contains "${out}" "INSTALLED" "default MAC_OPS_HOME: both agents rendered"
    assert_output_not_contains "${out}" "REAL_LAUNCHCTL" "launchctl is a test function"
    bin="${MAC_OPS_ROOT}/bin/mac-ops"
    for agent in cleanup monitor; do
        sed -e "s|REPLACEME_MAC_OPS_BIN|${bin}|g" -e "s|REPLACEME_MAC_OPS_HOME|${fx}/a/.mac-ops|g" \
            "${MAC_OPS_ROOT}/launchd/com.mac-ops.${agent}.plist" > "${fx}/expected-${agent}.plist"
        assert_eq "$(cmp -s "${fx}/expected-${agent}.plist" "${fx}/a/Library/LaunchAgents/com.mac-ops.${agent}.plist" && print same)" "same" \
            "default MAC_OPS_HOME: ${agent} plist bytes identical to the \${HOME}/.mac-ops rendering"
    done
    out=$(_schedule_install_fx "${fx}/b" "${fx}/custom-ops")
    local logname
    for agent in cleanup monitor; do
        logname=launchd; [[ "${agent}" == monitor ]] && logname=monitor
        out=$(plutil -extract StandardOutPath raw -o - "${fx}/b/Library/LaunchAgents/com.mac-ops.${agent}.plist" 2>&1)
        assert_eq "${out}" "${fx}/custom-ops/.logs/${logname}-stdout.log" "custom MAC_OPS_HOME: ${agent} stdout log under MAC_OPS_HOME"
        out=$(plutil -extract StandardErrorPath raw -o - "${fx}/b/Library/LaunchAgents/com.mac-ops.${agent}.plist" 2>&1)
        assert_eq "${out}" "${fx}/custom-ops/.logs/${logname}-stderr.log" "custom MAC_OPS_HOME: ${agent} stderr log under MAC_OPS_HOME"
        out=$(plutil -extract EnvironmentVariables.MAC_OPS_HOME raw -o - "${fx}/b/Library/LaunchAgents/com.mac-ops.${agent}.plist" 2>&1)
        assert_eq "${out}" "${fx}/custom-ops" "custom MAC_OPS_HOME: ${agent} agent gets MAC_OPS_HOME in EnvironmentVariables"
        out=$(plutil -extract EnvironmentVariables.PATH raw -o - "${fx}/b/Library/LaunchAgents/com.mac-ops.${agent}.plist" 2>&1)
        assert_eq "${out}" "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin" "custom MAC_OPS_HOME: ${agent} PATH kept"
        out=$(plutil -extract EnvironmentVariables.MAC_OPS_HOME raw -o - "${fx}/a/Library/LaunchAgents/com.mac-ops.${agent}.plist" >/dev/null 2>&1 && print present)
        assert_eq "${out}" "" "default MAC_OPS_HOME: ${agent} plist has no MAC_OPS_HOME key"
    done
    assert_eq "$([[ -d "${fx}/custom-ops/.logs" ]] && print yes)" "yes" "custom MAC_OPS_HOME: log directory created for launchd"
    rm -rf -- "${fx}"
}
test_schedule_plist_home

# =============================================================================
# Review of #70, finding 1: MAC_OPS_HOME is rendered literally and safely.
# &, <, >, | and backslashes come through unchanged in a valid plist; a
# render that is not a valid plist (fixture template) or a relative
# MAC_OPS_HOME leaves the installed plist and the loaded agent untouched.
# =============================================================================
test_schedule_plist_render_safe() {
    print "[TEST] test_schedule_plist_render_safe"
    local fx="${TEST_TMPDIR}/renderfx" v i=0 out p agent n
    for v in 'a&b' '<x>' 'p|q' 'z\1y' 'q"u'"'"'o'; do
        i=$((i + 1)); n="${v//\\/<backslash>}"
        mkdir -p "${fx}/${i}"
        out=$(_schedule_install_fx "${fx}/${i}" "${fx}/h/${v}")
        assert_output_contains "${out}" "INSTALLED" "MAC_OPS_HOME '${n}': install succeeds"
        for agent in cleanup monitor; do
            p="${fx}/${i}/Library/LaunchAgents/com.mac-ops.${agent}.plist"
            assert_eq "$(plutil -lint -s "${p}" >/dev/null 2>&1 && print valid)" "valid" "MAC_OPS_HOME '${n}': ${agent} plist is valid"
            out=$(plutil -extract StandardErrorPath raw -o - "${p}" 2>&1)
            assert_output_contains "${out}" "${fx}/h/${v}/.logs/" "MAC_OPS_HOME '${n}': ${agent} log path is the literal value"
            out=$(plutil -extract EnvironmentVariables.MAC_OPS_HOME raw -o - "${p}" 2>&1)
            assert_eq "${out}" "${fx}/h/${v}" "MAC_OPS_HOME '${n}': ${agent} agent home is the literal value"
        done
        assert_eq "$(print -l "${fx}/${i}/tmp"/*(N) | grep -c .)" "0" "MAC_OPS_HOME '${n}': no temp file left"
    done

    # A template that does not render to a valid plist: old agent untouched
    local pkg="${fx}/pkg" old="${fx}/bad/Library/LaunchAgents"
    mkdir -p "${pkg}/launchd" "${pkg}/bin" "${old}"
    for agent in cleanup monitor; do
        print -r -- "<plist><dict><key>broken" > "${pkg}/launchd/com.mac-ops.${agent}.plist"
    done
    print -r -- "OLD-PLIST" > "${old}/com.mac-ops.cleanup.plist"
    out=$(_schedule_install_fx "${fx}/bad" "" "${pkg}")
    assert_output_not_contains "${out}" "INSTALLED" "invalid render: install fails"
    assert_output_contains "${out}" "did not give a valid plist" "invalid render: says the plist is not valid"
    assert_eq "$(cat "${old}/com.mac-ops.cleanup.plist")" "OLD-PLIST" "invalid render: installed plist unchanged"
    assert_eq "$(cat "${fx}/bad/launchctl.log" 2>/dev/null)" "" "invalid render: no launchctl unload or load"
    assert_eq "$(print -l "${fx}/bad/tmp"/*(N) | grep -c .)" "0" "invalid render: no temp file left"

    # A relative MAC_OPS_HOME is refused before anything is touched
    mkdir -p "${fx}/rel/Library/LaunchAgents"
    print -r -- "OLD-PLIST" > "${fx}/rel/Library/LaunchAgents/com.mac-ops.cleanup.plist"
    out=$(_schedule_install_fx "${fx}/rel" "relative/ops")
    assert_output_contains "${out}" "MAC_OPS_HOME must be an absolute path" "relative MAC_OPS_HOME: refused"
    assert_eq "$(cat "${fx}/rel/Library/LaunchAgents/com.mac-ops.cleanup.plist")" "OLD-PLIST" "relative MAC_OPS_HOME: installed plist unchanged"
    assert_eq "$(cat "${fx}/rel/launchctl.log" 2>/dev/null)" "" "relative MAC_OPS_HOME: no launchctl call"
    rm -rf -- "${fx}"
}
test_schedule_plist_render_safe

# =============================================================================
# Fix 2a: a program path that exists but is not executable is BROKEN with
# program_problem=not-executable (not reported as a missing file)
# =============================================================================
test_schedule_program_problem() {
    print "[TEST] test_schedule_program_problem"
    local fx="${TEST_TMPDIR}/progfx" kind prog out
    mkdir -p "${fx}/agents" "${fx}/bin"
    print '#!/bin/sh' > "${fx}/bin/noexec"; chmod 644 "${fx}/bin/noexec"
    print '#!/bin/sh' > "${fx}/bin/exec"; chmod 755 "${fx}/bin/exec"
    for kind in noexec missing exec unreadable; do
        prog="${fx}/bin/${kind}"
        if [[ "${kind}" == unreadable ]]; then
            plutil -create xml1 "${fx}/agents/com.mac-ops.cleanup.plist"
        else
            sed -e "s|REPLACEME_MAC_OPS_BIN|${prog}|g" -e "s|REPLACEME_MAC_OPS_HOME|${fx}/ops|g" \
                "${MAC_OPS_ROOT}/launchd/com.mac-ops.cleanup.plist" > "${fx}/agents/com.mac-ops.cleanup.plist"
        fi
        out=$(zsh -f -c '
            setopt ERR_EXIT
            source "$1/lib/core/schedule.zsh"
            mac_ops_schedule_state cleanup "$2" program
            print -r -- "${MAC_OPS_SCHEDULE[program_state]}:${MAC_OPS_SCHEDULE[program_problem]}"
            source <(sed -n -e "/^_mac_ops_report_agents() {/,/^}/p" "$1/bin/mac-ops")
            _mac_ops_report_agents "$2"
        ' _ "${MAC_OPS_ROOT}" "${fx}/agents" 2>&1)
        case "${kind}" in
            noexec)
                assert_output_contains "${out}" "BROKEN:not-executable" "existing non-executable program: BROKEN, not-executable"
                assert_output_contains "${out}" "BROKEN - plist points at a file that is not executable:" "existing non-executable program: reported as not executable"
                assert_output_not_contains "${out}" "does not exist" "existing non-executable program: not reported as missing" ;;
            missing)
                assert_output_contains "${out}" "BROKEN:missing" "missing program: BROKEN, missing"
                assert_output_contains "${out}" "com.mac-ops.cleanup: BROKEN - plist points at a file that does not exist:
  ${prog}
  The agent fails silently on every run. Fix: mac-ops uninstall && mac-ops install" "missing program: message unchanged" ;;
            exec)
                assert_output_contains "${out}" "OK:" "executable program: OK, no problem" ;;
            unreadable)
                assert_output_contains "${out}" "BROKEN:unreadable" "no program path: BROKEN, unreadable"
                assert_output_contains "${out}" "BROKEN - cannot read the program path from" "no program path: message unchanged" ;;
        esac
    done
    rm -rf -- "${fx}"
}
test_schedule_program_problem

# =============================================================================
# Fix 1: uninstall.sh removes both agents through mac-ops itself
# A copy of the script runs from a mktemp package dir next to a fake
# bin/mac-ops that only records its arguments. HOME is its own mktemp dir;
# PATH is the stub dir plus /usr/bin:/bin, and launchctl, crontab, rm, brew
# and mac-ops on PATH are stubs that only record. Before the copy starts the
# child shell checks all of that and aborts otherwise. The repository's
# uninstall.sh and the real mac-ops are never executed. (The script writes,
# deletes or unloads no absolute path outside HOME.)
# Usage: _uninstall_fx <pkg_dir>
#            <bin: ok|fail-monitor|none|dryrun-config|dryrun-env|keep-plist>
# Leaves <pkg>.home (path of the fake HOME), <pkg>/bin.log, <pkg>/tools.log
# =============================================================================
# Parent directory that mktemp -d uses (the fixture was made the same way)
_UNINST_TMP_ROOT="${TEST_TMPDIR:h}"
_uninstall_fx() {
    local pkg="$1" mode="$2" stubs="$1/stubs" fhome tool
    fhome=$(mktemp -d) || return 9
    fhome="${fhome:A}"
    print -r -- "${fhome}" > "${pkg}.home"
    mkdir -p "${pkg}/bin" "${stubs}" "${fhome}/.mac-ops/.trash" "${fhome}/Library/LaunchAgents"
    : > "${pkg}/bin.log"; : > "${pkg}/tools.log"
    print -r -- "keep" > "${fhome}/.mac-ops/data"
    print -r -- "keep" > "${fhome}/.mac-ops/.trash/item"
    for tool in cleanup monitor; do
        print -r -- "<plist/>" > "${fhome}/Library/LaunchAgents/com.mac-ops.${tool}.plist"
    done
    cp "${MAC_OPS_ROOT}/uninstall.sh" "${pkg}/uninstall.sh"
    for tool in launchctl crontab rm brew mac-ops; do
        printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit 0\n' "${tool}" "${pkg}/tools.log" > "${stubs}/${tool}"
        chmod 755 "${stubs}/${tool}"
    done
    [[ "${mode}" == dryrun-config ]] && print -r -- "<plist>DryRunTrue</plist>" > "${fhome}/.mac-ops/config.plist"
    if [[ "${mode}" != none ]]; then
        # Fake mac-ops: records MAC_OPS_DRY_RUN and its arguments, honours a
        # dry run (env true, or env unset and the config marker) like the
        # real one, otherwise deletes the fixture plist of that agent with
        # an absolute /bin/rm inside the fake HOME (rm on PATH is a stub)
        cat > "${pkg}/bin/mac-ops" <<FAKE
#!/bin/sh
echo "MAC_OPS_DRY_RUN=\${MAC_OPS_DRY_RUN-unset} mac-ops \$*" >> "${pkg}/bin.log"
[ "${mode}" = fail-monitor ] && [ "\$1" = monitor ] && exit 3
dry="\${MAC_OPS_DRY_RUN:-}"
if [ -z "\${dry}" ] && grep -q DryRunTrue "\${HOME}/.mac-ops/config.plist" 2>/dev/null; then dry=true; fi
if [ "\${dry}" = true ]; then echo "[DRY_RUN] Will unload and remove"; exit 0; fi
[ "${mode}" = keep-plist ] && exit 0
case "\$1" in
    uninstall) /bin/rm -f "\${HOME}/Library/LaunchAgents/com.mac-ops.cleanup.plist" ;;
    monitor) /bin/rm -f "\${HOME}/Library/LaunchAgents/com.mac-ops.monitor.plist" ;;
esac
exit 0
FAKE
        chmod 755 "${pkg}/bin/mac-ops"
    fi
    HOME="${fhome}" PATH="${stubs}:/usr/bin:/bin" zsh -f -c '
        pkg="$1" stubs="$2" fixture="$3" mode="$4" tmproot="$5"
        real_home=$(print -r -- ~"$(id -un)")
        [[ "${HOME}" != "${real_home}" && "${HOME}" == "${tmproot}"/* ]] || { print "GUARD: HOME is not a mktemp dir"; exit 9; }
        [[ "${pkg}" == "${fixture}"/* ]] || { print "GUARD: package not in the fixture"; exit 9; }
        [[ "${PATH}" == "${stubs}:/usr/bin:/bin" ]] || { print "GUARD: PATH"; exit 9; }
        for t in launchctl crontab rm brew mac-ops; do
            [[ "$(command -v "${t}")" == "${stubs}/${t}" ]] || { print "GUARD: ${t} is not the stub"; exit 9; }
        done
        if [[ "${mode}" != none ]]; then
            [[ -x "${pkg}/bin/mac-ops" ]] && grep -q "bin.log" "${pkg}/bin/mac-ops" || { print "GUARD: fake bin/mac-ops"; exit 9; }
        fi
        if [[ "${mode}" == dryrun-env ]]; then export MAC_OPS_DRY_RUN=true; else unset MAC_OPS_DRY_RUN; fi
        exec zsh "${pkg}/uninstall.sh"
    ' _ "${pkg}" "${stubs}" "${TEST_TMPDIR}" "${mode}" "${_UNINST_TMP_ROOT}" 2>&1
}

test_uninstall_script() {
    print "[TEST] test_uninstall_script"
    local fx="${TEST_TMPDIR}/uninstfx" out rc mode fhome
    local la
    for mode in ok fail-monitor none dryrun-config dryrun-env keep-plist; do
        mkdir -p "${fx}/${mode}"
        out=$(_uninstall_fx "${fx}/${mode}" "${mode}"); rc=$?
        fhome=$(cat "${fx}/${mode}.home")
        la="${fhome}/Library/LaunchAgents"
        assert_output_not_contains "${out}" "GUARD:" "${mode}: isolation guards hold before the copy starts"
        assert_eq "$(grep -v '^crontab -l' "${fx}/${mode}/tools.log")" "" "${mode}: no launchctl, rm, brew or PATH mac-ops call (only crontab -l)"
        assert_eq "$(cat "${fhome}/.mac-ops/data" "${fhome}/.mac-ops/.trash/item" 2>/dev/null)" "keep
keep" "${mode}: nothing under ~/.mac-ops removed"
        case "${mode}" in
            ok)
                assert_eq "${rc}" "0" "ok: exits 0"
                assert_eq "$(cat "${fx}/ok/bin.log")" "MAC_OPS_DRY_RUN=false mac-ops uninstall
MAC_OPS_DRY_RUN=false mac-ops monitor unsetup" "ok: exactly mac-ops uninstall and mac-ops monitor unsetup, dry run off"
                assert_eq "$(print -l "${la}"/*(N))" "" "ok: both agent plists removed" ;;
            dryrun-config|dryrun-env)
                assert_eq "${rc}" "0" "${mode}: exits 0"
                assert_eq "$(cat "${fx}/${mode}/bin.log")" "MAC_OPS_DRY_RUN=false mac-ops uninstall
MAC_OPS_DRY_RUN=false mac-ops monitor unsetup" "${mode}: both commands run with MAC_OPS_DRY_RUN=false"
                assert_eq "$(print -l "${la}"/*(N))" "" "${mode}: both agent plists really removed"
                assert_output_not_contains "${out}" "[DRY_RUN]" "${mode}: no dry-run preview" ;;
            keep-plist)
                assert_eq "${rc}" "1" "plist still there after exit 0: exits 1"
                assert_output_contains "${out}" "NOT removed: cleanup agent com.mac-ops.cleanup (${la}/com.mac-ops.cleanup.plist is still there)" "plist still there: cleanup named"
                assert_output_contains "${out}" "NOT removed: monitor agent com.mac-ops.monitor (${la}/com.mac-ops.monitor.plist is still there)" "plist still there: monitor named"
                assert_output_not_contains "${out}" "mac-ops uninstalled" "plist still there: no success banner" ;;
            fail-monitor)
                assert_eq "${rc}" "1" "monitor unsetup fails: exits 1"
                assert_output_contains "${out}" "NOT removed: monitor agent com.mac-ops.monitor" "monitor unsetup fails: says what was not removed"
                assert_eq "$(grep -c . "${fx}/fail-monitor/bin.log")" "2" "monitor unsetup fails: both commands still ran"
                assert_eq "$(print -l "${la}"/*(N:t))" "com.mac-ops.monitor.plist" "monitor unsetup fails: cleanup plist removed, monitor plist kept" ;;
            none)
                assert_eq "${rc}" "1" "no mac-ops binary: exits 1"
                assert_output_contains "${out}" "NOT removed: launchd agents com.mac-ops.cleanup and com.mac-ops.monitor" "no mac-ops binary: says what was not removed" ;;
        esac
        if [[ -n "${fhome}" && "${fhome}" == "${_UNINST_TMP_ROOT}"/* && "${fhome}" != "${_real_home}" ]]; then
            rm -rf -- "${fhome}"
        fi
    done
    rm -rf -- "${fx}"
}
test_uninstall_script

# --- Teardown ---
rm -rf -- "${TEST_TMPDIR}"

# --- Result summary ---
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

if [[ ${TESTS_FAILED} -gt 0 ]]; then
    exit 1
fi
exit 0
