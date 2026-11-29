#!/bin/zsh
# =============================================================================
# mac-ops #89: monitor kill refuses the rest of the caller's session
# (same process group, or same controlling terminal), fail-closed when the
# session cannot be read. macOS ps reports sess= as 0 for every process, so
# the terminal stands in for the session ID.
# Everything runs against a mktemp -d fixture (HOME and every MAC_OPS_* root).
# ps and kill are shell functions over a fake process table in a child zsh;
# kill only records its arguments, no real process is listed or signalled.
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
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_SCHEDULED=false MAC_OPS_DRY_RUN=false
if [[ "${HOME}" == "${_real_home}" || "${HOME}" != "${TEST_TMPDIR}/"* ]]; then
    print "[FAIL] HOME is not inside the fixture (${HOME}); aborting"
    exit 1
fi
mkdir -p "${HOME}" "${MAC_OPS_HOME}"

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

MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

print "=== mac-ops #89 monitor kill session tests ==="
print ""

# -----------------------------------------------------------------------------
# Fake table (all high-memory candidates, parent PID 1):
#   202 other terminal (ttys009), own group       -> may get SIGTERM
#   303 no terminal, own group                     -> may get SIGTERM
#   606 this shell's terminal (ttys900)            -> refused (session)
#   707 this shell's process group, no terminal    -> refused (group)
#   909 group/terminal unreadable                  -> refused
# This shell ($$) is in group $$ on ttys900; its parent is PID 1.
# Usage: _session_fx <input> <kills_file> <mode: normal|selfnotty|selfunread>
# -----------------------------------------------------------------------------
_session_fx() {
    print -r -- "$1" | zsh -f -c '
        setopt ERR_EXIT
        MAC_OPS_ROOT="$1"; kills="$2"; mode="$3"
        for f in core/config core/logger core/safety utils/format utils/security-keywords modules/monitor; do
            source "${MAC_OPS_ROOT}/lib/${f}.zsh" || exit 9
        done
        typeset -A EXE SESS
        EXE=( 202 /usr/local/bin/other-tab-app 303 /usr/local/bin/bg-daemon
              606 /usr/local/bin/sibling-job 707 /usr/local/bin/group-member
              909 /usr/local/bin/unreadable-session )
        SESS=( 202 "202 ttys009" 303 "303 ??" 606 "606 ttys900" 707 "$$ ??" 909 "" )
        case "${mode}" in
            normal)     SESS[$$]="$$ ttys900" ;;
            selfnotty)  SESS[$$]="$$ ??" ;;
            selfunread) SESS[$$]="" ;;
        esac
        ps() {
            if [[ "$1" == "-p" && "$3 $4" == "-o ppid=" ]]; then print 1; return 0; fi
            if [[ "$1" == "-p" && "$3 $4" == "-o comm=" ]]; then
                [[ -n "${EXE[$2]}" ]] && print -r -- "${EXE[$2]}"
                return 0
            fi
            if [[ "$1" == "-p" && "$3 $4" == "-o pgid=,tty=" ]]; then
                [[ -n "${SESS[$2]}" ]] && print -r -- "${SESS[$2]}"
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
        mac_ops_monitor_kill 500
    ' _ "${MAC_OPS_ROOT}" "$2" "$3" 2>&1
}

print "[TEST] monitor_kill_session_all"
fx="${TEST_TMPDIR}/fx"
mkdir -p "${fx}"
: > "${fx}/kills"
out=$(_session_fx all "${fx}/kills" normal)
assert_output_not_contains "${out}" "REAL_KILL_OR_PS" "kill and ps are test functions"
assert_output_not_contains "${out}" "UNEXPECTED_PS" "every ps call matches the fake table"
assert_eq "$(sort "${fx}/kills" | tr '\n' ' ')" "-15 202 -15 303 " "all: only processes outside this shell's session get SIGTERM"
assert_output_contains "${out}" "sibling-job (PID 606): in the terminal session of this shell (ttys900)" "all: same terminal refused, reason shown"
assert_output_contains "${out}" "group-member (PID 707): in the process group of this shell" "all: same process group refused, reason shown"
assert_output_contains "${out}" "unreadable-session (PID 909): cannot read the session of this process" "all: unreadable target session refused"
print ""

print "[TEST] monitor_kill_session_typed_pid"
for input in 606 707 909; do
    : > "${fx}/kills"
    out=$(_session_fx "${input}" "${fx}/kills" normal)
    assert_eq "$(grep -c . "${fx}/kills")" "0" "typed PID ${input}: nothing signalled"
    assert_output_contains "${out}" "Skipping protected process:" "typed PID ${input}: reported as skipped"
done
for input in 202 303; do
    : > "${fx}/kills"
    out=$(_session_fx "${input}" "${fx}/kills" normal)
    assert_eq "$(cat "${fx}/kills")" "-15 ${input}" "typed PID ${input}: outside the session, gets SIGTERM (not broadened)"
done
print ""

print "[TEST] monitor_kill_session_fail_closed"
: > "${fx}/kills"
out=$(_session_fx all "${fx}/kills" selfunread)
assert_eq "$(grep -c . "${fx}/kills")" "0" "this shell's session unreadable: nothing signalled"
assert_output_contains "${out}" "other-tab-app (PID 202): cannot read the session of this shell" "this shell's session unreadable: reason shown"
: > "${fx}/kills"
out=$(_session_fx all "${fx}/kills" selfnotty)
assert_eq "$(grep -c . "${fx}/kills")" "0" "this shell has no terminal: nothing signalled"
assert_output_contains "${out}" "other-tab-app (PID 202): this shell has no controlling terminal" "this shell has no terminal: reason shown"
: > "${fx}/kills"
out=$(_session_fx 202 "${fx}/kills" selfnotty)
assert_eq "$(grep -c . "${fx}/kills")" "0" "this shell has no terminal, typed PID 202: nothing signalled"
print ""

# --- Teardown (no rm -rf: move the fixture under /tmp) ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

[[ ${TESTS_FAILED} -eq 0 ]]
