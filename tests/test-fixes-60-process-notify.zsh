#!/bin/zsh
# =============================================================================
# mac-ops: #60 backlog, process safety, parallel runner and notifications
#   item 1  a timed-out parallel module is ended with its child processes
#   item 2  failure notification de-dup: a set of recent fingerprints, run IDs
#           and timestamps taken out
#   item 3  error/warning counts are counted at the logging call
#   item 4  the killers refuse when the ignore rules were not loaded
#   item 5  mac_ops_process_is_protected (0 = protected); old name kept
#   item 7  a [path] ignore rule is for the file modules only (scope pin)
#   item 9  monitor kill without the protected-process helper
#   item 10 orphan-killer's verify-side "|| verify_rc=$?" under ERR_EXIT
#   item 11 a refused item is logged by its own path (symlinks)
# Items 6 and 8 are pinned in tests/test-characterization-process.zsh.
# Everything runs in a mktemp -d fixture (HOME and every MAC_OPS_* root).
# The process modules see synthetic process tables through the
# characterization stubs (kill is recorded, never sent). Item 1 runs in a
# child zsh and signals only processes this test started (each also ends by
# itself within about 20 s); the PIDs it signals are recorded and compared
# with the ones the test started.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Isolation: drop inherited settings, point everything into a fixture ---
for _v in ${(k)parameters[(I)MAC_OPS_*]} ${(k)parameters[(I)_MAC_OPS_*]}; do unset "${_v}"; done
unset _v
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_TMPDIR=$(mktemp -d)
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
    print "[ABORT] cannot create fixture directory"
    exit 1
fi
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${TEST_TMPDIR}/mac-ops-home"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_TMP_DIR="${TEST_TMPDIR}/tmp-root"
export MAC_OPS_VAR_FOLDERS_DIR="${TEST_TMPDIR}/vf"
export MAC_OPS_DRY_RUN=false
export MAC_OPS_VERBOSE=true
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=false
export MAC_OPS_TRASH_RETENTION_HOURS=72

_iso_user=$(id -un 2>/dev/null)
_iso_real_home=""
if [[ "${_iso_user}" =~ '^[A-Za-z0-9._-]+$' ]]; then
    eval "_iso_real_home=~${_iso_user}"
fi
if [[ -z "${_iso_real_home}" || "${_iso_real_home}" != /* ]]; then
    print "[ABORT] cannot determine the real home directory of '${_iso_user}'"
    exit 1
fi
if [[ "${HOME}" == "${_iso_real_home}" || "${HOME:A}" == "${_iso_real_home:A}" ]]; then
    print "[ABORT] HOME is the real home directory (${HOME})"
    exit 1
fi
for _iso_var in HOME MAC_OPS_HOME MAC_OPS_TRASH_DIR MAC_OPS_META_DIR MAC_OPS_LOG_DIR \
    MAC_OPS_LOCK_FILE MAC_OPS_CONFIG_FILE MAC_OPS_TMP_DIR MAC_OPS_VAR_FOLDERS_DIR; do
    if [[ "${(P)_iso_var}" != "${TEST_TMPDIR}/"?* || "${(P)_iso_var}" == *"/../"* ]]; then
        print "[ABORT] ${_iso_var} is not inside the fixture directory: ${(P)_iso_var}"
        exit 1
    fi
done
unset _iso_user _iso_real_home _iso_var
mkdir -p "${HOME}" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"
CHAR_GUARD_OK=1

source "${MAC_OPS_ROOT}/tests/test-characterization-helpers.zsh"
for _lib in core/config core/logger core/safety core/ignore utils/format utils/security-keywords \
    utils/notify modules/zombie-killer modules/orphan-killer; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

# Never the real osascript: record the notifications
OSA_CALLS="${TEST_TMPDIR}/osascript.calls"
osascript() { print -r -- "$*" >> "${OSA_CALLS}"; }

ps_p() { CHAR_PS_P[$1]="$2" }

print "=== mac-ops #60 process safety, parallel runner and notification tests ==="
print ""

# --- Shared process tables: one ordinary zombie parent, one orphan ---
Z_PLAIN=/opt/cz/bin/czplain
CHAR_ZOMBIE_TABLE="9999851 1 S 10:00:00 ${Z_PLAIN}
9999861 9999851 Z 01:00 (defunct)"
ps_p "-o stat= -p 9999861" "Z"
ps_p "-o ppid= -p 9999861" "9999851"
ps_p "-o comm= -p 9999851" "${Z_PLAIN}"
O_PLAIN=/opt/cz/bin/czworker
CHAR_ORPHAN_TABLE="9999951 1 ${UID} ?? 3-00:00:00 2048 ${O_PLAIN}"
ps_p "-o lstart= -p 9999951" "Sat Nov  7 10:00:00 2026"
ps_p "-o comm= -p 9999951" "${O_PLAIN}"
ps_p "-o pid=,ppid=,uid=,tty=,etime=,rss=,comm= -p 9999951" "9999951 1 ${UID} ?? 3-00:00:00 2048 ${O_PLAIN}"
CHAR_LAUNCHCTL="PID	Status	Label"
rm -f -- "${MAC_OPS_HOME}/ignore"

case_zombie() { MAC_OPS_ZOMBIE_ACTION=sigchld; mac_ops_zombie_killer }
case_orphan() { MAC_OPS_ORPHAN_ACTION=term; mac_ops_orphan_killer }

# =============================================================================
# Item 5: mac_ops_process_is_protected returns 0 for a protected process
# =============================================================================
print "[TEST] item5_process_is_protected"
rc=0; mac_ops_process_is_protected Finder >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "0" "item 5: Finder is protected (0)"
rc=0; mac_ops_process_is_protected kernel_task >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "0" "item 5: kernel_task is protected (0)"
rc=0; mac_ops_process_is_protected czplain >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "1" "item 5: an ordinary name is not protected (1)"
rc=0; mac_ops_process_is_protected "" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "0" "item 5: an empty name counts as protected (never signalled)"
rc=0; mac_ops_is_process_protected Finder >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "1" "item 5: the old name keeps its inverted answer for a protected name (1)"
rc=0; mac_ops_is_process_protected czplain >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "0" "item 5: the old name keeps its inverted answer for an ordinary name (0)"
out=$(mac_ops_process_is_protected Finder 2>&1)
assert_contains "${out}" "[WARN] Protected process: Finder" "item 5: the protected WARN is still logged"
rc=$( unfunction mac_ops_process_is_protected; mac_ops_is_process_protected czplain >/dev/null 2>&1; print $? )
assert_eq "${rc}" "1" "item 5: the old name without the new helper answers protected (fails closed)"
out=$( unfunction mac_ops_is_process_protected; mac_ops_ignore_load >/dev/null 2>&1
       mac_ops_process_may_signal zombie Finder /opt/cz/bin/Finder; print -r -- "$?|${REPLY}" )
assert_eq "${out}" "1|protected process" "item 5: the decision uses the new helper (old name removed: still refused)"
print ""

# =============================================================================
# Item 4: the killers refuse when the ignore rules were not loaded
# =============================================================================
print "[TEST] item4_ignore_not_loaded"
case_zombie_unloaded() { _MAC_OPS_IGNORE_STATE=""; case_zombie }
case_orphan_unloaded() { _MAC_OPS_IGNORE_STATE=""; case_orphan }

MAC_OPS_DRY_RUN=false char_case case_zombie
assert_no_unexpected "item 4: zombie, rules loaded"
assert_eq "${CASE_SIGNALS}" "kill -CHLD 9999851" "item 4: rules loaded (no ignore file): the ordinary parent gets SIGCHLD"
MAC_OPS_DRY_RUN=false char_case case_zombie_unloaded
assert_no_unexpected "item 4: zombie, rules not loaded"
assert_eq "${CASE_SIGNALS}" "" "item 4: zombie without mac_ops_ignore_load: no SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999861: parent czplain(9999851) is never signalled (user ignore rules not loaded)" "item 4: zombie says why"
MAC_OPS_DRY_RUN=false char_case case_orphan_unloaded
assert_no_unexpected "item 4: orphan, rules not loaded"
assert_eq "${CASE_SIGNALS}|${CASE_COUNTERS}" "|0 0 0 0" "item 4: orphan without mac_ops_ignore_load: no SIGTERM, nothing counted"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999951 (${O_PLAIN}): user ignore rules not loaded" "item 4: orphan says why"

# An ignore file that cannot be read: loud ERROR, nothing signalled
print -r -- "[process]" > "${MAC_OPS_HOME}/ignore"
chmod 000 "${MAC_OPS_HOME}/ignore"
out=$( mac_ops_ignore_load 2>&1; print -r -- "rc=$? state=${_MAC_OPS_IGNORE_STATE}" )
assert_contains "${out}" "[ERROR] Ignore file cannot be read: ${MAC_OPS_HOME}/ignore" "item 4: an unreadable ignore file is logged as an ERROR"
assert_contains "${out}" "rc=1 state=failed" "item 4: the load fails (rc 1, the run stops under ERR_EXIT) and records the failure"
MAC_OPS_DRY_RUN=false char_case case_zombie
assert_eq "${CASE_SIGNALS}" "" "item 4: unreadable ignore file: zombie sends no SIGCHLD"
MAC_OPS_DRY_RUN=false char_case case_orphan
assert_eq "${CASE_SIGNALS}" "" "item 4: unreadable ignore file: orphan sends no SIGTERM"
assert_contains "${CASE_OUT}" "user ignore rules not loaded" "item 4: unreadable ignore file: orphan says why"
chmod 600 "${MAC_OPS_HOME}/ignore"
rm -f -- "${MAC_OPS_HOME}/ignore"
mkdir -p "${MAC_OPS_HOME}/ignore"
out=$( mac_ops_ignore_load 2>&1; print -r -- "state=${_MAC_OPS_IGNORE_STATE}" )
assert_contains "${out}" "state=failed" "item 4: a directory in place of the ignore file is a failed load, not 'no rules'"
rmdir "${MAC_OPS_HOME}/ignore"
out=$( mac_ops_ignore_load 2>&1; print -r -- "state=${_MAC_OPS_IGNORE_STATE}" )
assert_contains "${out}" "state=loaded" "item 4: no ignore file is a successful load"
print ""

# =============================================================================
# Item 7: a [path] rule is for the file modules; process rules are [process]
# (docs/cleanup-rules.md "Ignore File", config/ignore.example). The reviewer's fixture put
# /opt/ig/bin/tool under [path]: the process modules do not read it. The same
# full path under [process] is honoured by both killers.
# =============================================================================
print "[TEST] item7_path_rule_scope"
_i7_decide() {
    print -r -- "$1" > "${MAC_OPS_HOME}/ignore"
    mac_ops_ignore_load >/dev/null 2>&1
    local p out=""
    for p in zombie orphan-name; do
        mac_ops_process_may_signal "${p}" tool /opt/ig/bin/tool
        out+="${p}=$?:${REPLY} "
    done
    print -r -- "${out% }"
}
assert_eq "$(_i7_decide $'[path]\n/opt/ig/bin/tool')" "zombie=0: orphan-name=0:" "item 7: a [path] rule does not apply to process names (documented scope)"
assert_eq "$(_i7_decide $'[process]\n/opt/ig/bin/tool')" "zombie=1:user ignore rule orphan-name=1:user ignore rule" "item 7: the full path under [process] is honoured by zombie and orphan-killer"
assert_eq "$(_i7_decide $'[process]\ntool')" "zombie=1:user ignore rule orphan-name=1:user ignore rule" "item 7: the bare name under [process] is honoured"
rm -f -- "${MAC_OPS_HOME}/ignore"
unset -f _i7_decide
print ""

# =============================================================================
# Item 10: _mac_ops_orphan_terminate under ERR_EXIT, called as a plain
# statement (its caller's "|| rc=$?" otherwise suspends ERR_EXIT inside it).
# The refusal is logged only because "|| verify_rc=$?" keeps a non-zero
# verify from ending the shell.
# =============================================================================
print "[TEST] item10_verify_rc_under_err_exit"
for _vr in 5 1; do
    : > "${SIGNALS}"
    out=$( exec 2>&1
        setopt ERR_EXIT
        MAC_OPS_ORPHAN_ACTION=term MAC_OPS_DRY_RUN=false
        _mac_ops_orphan_verify() { return ${_vr} }
        _MAC_OPS_ORPHAN_REASON="test reason"
        _mac_ops_orphan_terminate 9999952 "Sat Nov  7 10:00:00 2026" /opt/cz/bin/czgone
        print -r -- "NOT_REACHED"
    )
    if [[ "${_vr}" == 5 ]]; then
        assert_contains "${out}" "Orphan process candidate PID 9999952 (/opt/cz/bin/czgone): refused, it no longer qualifies on a fresh process table row: test reason" "item 10: verify 5 under ERR_EXIT: the refusal is logged"
    else
        assert_contains "${out}" "Orphan process candidate PID 9999952 (/opt/cz/bin/czgone): refused, it is gone or no longer the listed process" "item 10: verify 1 under ERR_EXIT: the refusal is logged"
    fi
    assert_eq "$(cat "${SIGNALS}")" "" "item 10: verify ${_vr}: no signal"
done
unset _vr
print ""

# =============================================================================
# Item 9: monitor kill refuses every PID when the protected-process helper is
# not loaded (it used to pass through the inverted return value)
# =============================================================================
print "[TEST] item9_monitor_kill_protected_helper"
out=$(zsh -f -c '
    MAC_OPS_ROOT="$1"
    for f in core/config core/logger core/safety utils/format utils/security-keywords modules/monitor; do
        source "${MAC_OPS_ROOT}/lib/${f}.zsh" || exit 9
    done
    EXE="/usr/local/bin/my-node-app"
    ps() {
        if [[ "$1" == "-p" && "$2" == 4242 && "$3 $4" == "-o comm=" ]]; then print -r -- "${EXE}"; return 0; fi
        if [[ "$1" == "-p" && "$3 $4" == "-o ppid=" ]]; then print 1; return 0; fi
        if [[ "$1" == "-p" && "$3 $4" == "-o pgid=,tty=" ]]; then
            if [[ "$2" == "$$" ]]; then print -r -- "$$ ttys900"; else print -r -- "$2 ??"; fi
            return 0
        fi
        return 1
    }
    _mac_ops_monitor_kill_allowed 4242; print -r -- "with: rc=$? reason=${REPLY}"
    EXE="/opt/x/bin/Finder"
    _mac_ops_monitor_kill_allowed 4242; print -r -- "protected: rc=$? reason=${REPLY}"
    EXE="/usr/local/bin/my-node-app"
    unfunction mac_ops_process_is_protected
    _mac_ops_monitor_kill_allowed 4242; print -r -- "without: rc=$? reason=${REPLY}"
' _ "${MAC_OPS_ROOT}" 2>&1)
assert_contains "${out}" "with: rc=0 reason=" "item 9: an ordinary process may get SIGTERM"
assert_contains "${out}" "protected: rc=1 reason=protected process" "item 9: a protected name is refused"
assert_contains "${out}" "without: rc=1 reason=protected process check unavailable" "item 9: without the protected-process helper every PID is refused"
print ""

# =============================================================================
# Item 2: failure de-dup keeps a set of recent fingerprints; run IDs and
# timestamps are not part of a fingerprint
# =============================================================================
print "[TEST] item2_notification_dedup_set"
NSTATE="${MAC_OPS_HOME}/.notify-failure.state"
# Notified (1) or not (0) for one failed run with this fingerprint
_i2_fail() {
    : > "${OSA_CALLS}"
    MAC_OPS_SCHEDULED=true mac_ops_notify_completion 0 0 0 "" "" 0 1 0 0 "$1" >/dev/null 2>&1
    grep -c "Mac-Ops Run Had Errors" "${OSA_CALLS}"
}
rm -f -- "${NSTATE}"
got=""
for fp in "disk A failed" "disk B failed" "disk A failed" "disk B failed"; do got+="$(_i2_fail "${fp}")"; done
assert_eq "${got}" "1100" "item 2: two alternating failures are each notified once (A B A B)"
assert_eq "$(grep -cE '^[0-9]+ [0-9a-f]{64}$' "${NSTATE}")" "2" "item 2: the state file holds both fingerprints"

rm -f -- "${NSTATE}"
got="$(_i2_fail $'exit=0\nRun manifest not written: /x/runs/20261129T030000-111.json')"
got+="$(_i2_fail $'exit=0\nRun manifest not written: /x/runs/20261129T040000-222.json')"
assert_eq "${got}" "10" "item 2: an error naming the run ID is the same failure the next hour"
got="$(_i2_fail $'exit=0\nlock held since 2026-11-29T03:00:00Z')"
got+="$(_i2_fail $'exit=0\nlock held since 2026-11-29T04:00:00Z')"
got+="$(_i2_fail $'exit=0\nstale entry from 2026-11-29 03:00:00')"
got+="$(_i2_fail $'exit=0\nstale entry from 2026-11-29 04:10:59')"
assert_eq "${got}" "1010" "item 2: ISO and log timestamps are not part of the fingerprint"
assert_eq "$(_i2_fail $'exit=0\nRun manifest not written: /y/runs/20261129T030000-111.json')" "1" "item 2: a different failure around the run ID is still new"

rm -f -- "${NSTATE}"
for n in {1..9}; do _i2_fail "failure ${n}" >/dev/null; done
assert_eq "$(grep -c . "${NSTATE}")" "8" "item 2: at most 8 fingerprints are kept"
assert_eq "$(_i2_fail "failure 9")$(_i2_fail "failure 2")" "00" "item 2: the 8 newest are remembered"
assert_eq "$(_i2_fail "failure 1")" "1" "item 2: the oldest beyond 8 is notified again"

# A state file written by the previous version (one line) is still honoured
_mac_ops_notify_fingerprint_normalize "old failure"; _mac_ops_notify_hash "${REPLY}"
print -r -- "$(date +%s) ${REPLY}" > "${NSTATE}"
assert_eq "$(_i2_fail "old failure")" "0" "item 2: a one-line state file from 1.5 is read"
# Expired and corrupt lines are dropped when a failure is recorded
_mac_ops_notify_hash "expired"; h_exp="${REPLY}"
print -r -- "$(( $(date +%s) - 30 * 3600 )) ${h_exp}"$'\n'"garbage" > "${NSTATE}"
_i2_fail "fresh failure" >/dev/null
assert_eq "$(grep -c . "${NSTATE}")|$(grep -c "${h_exp}" "${NSTATE}")" "1|0" "item 2: expired and corrupt lines are pruned on write"
rm -f -- "${NSTATE}"
unset -f _i2_fail
print ""

# =============================================================================
# Item 3: ERROR/WARN are counted at the logging call. A child zsh runs a real
# run start/finish (lock, trash, run, notify; osascript recorded). Lines that
# another process writes to the shared log, and a rotation in the middle of
# the run, do not change this run's counts.
# =============================================================================
print "[TEST] item3_counts_at_the_logging_call"
FX3="${TEST_TMPDIR}/fx3"
rm -rf -- "${FX3}"; mkdir -p "${FX3}"
out=$(HOME="${FX3}/home" MAC_OPS_HOME="${FX3}/ops" MAC_OPS_LOG_DIR="${FX3}/ops/.logs" \
    MAC_OPS_TRASH_DIR="${FX3}/ops/.trash" MAC_OPS_META_DIR="${FX3}/ops/.metadata" \
    MAC_OPS_LOCK_FILE="${FX3}/ops/mac-ops.lock" MAC_OPS_SCHEDULED=true MAC_OPS_DRY_RUN=false \
    zsh -f -c '
    setopt ERR_EXIT PIPE_FAIL
    MAC_OPS_ROOT="$1"
    [[ "${HOME}" == "$2"/* ]] || exit 9
    for f in core/config core/logger core/lock core/trash core/safety core/run utils/format utils/notify; do
        source "${MAC_OPS_ROOT}/lib/${f}.zsh"
    done
    osascript() { print -r -- "$*" >> "${MAC_OPS_HOME}/osa.calls"; }
    mac_ops_init_dirs
    mac_ops_run_start
    mac_ops_acquire_lock
    _MAC_OPS_RUN_LOCKED=true
    [[ -n "${MAC_OPS_LOG_EVENTS_FILE}" && -f "${MAC_OPS_LOG_EVENTS_FILE}" ]] && print "EVENTS_FILE_ACTIVE"
    events="${MAC_OPS_LOG_EVENTS_FILE}"
    ( mac_ops_log_error "module failed: boom" ) &
    ( mac_ops_log_warn "module warned: odd" ) &
    wait
    # Another mac-ops process (a manual command) writes to the same log
    zsh -f -c "print -r -- \"[2026-11-29 03:00:00] [ERROR] someone else failed\" >> \"\$1\"" _ "${MAC_OPS_LOG_FILE}"
    print -r -- "[2026-11-29 03:00:01] [WARN] someone else warned" >> "${MAC_OPS_LOG_FILE}"
    mac_ops_log_info "an info line"
    mac_ops_run_finish 0
    [[ -e "${events}" ]] && print "EVENTS_FILE_LEFT" || print "EVENTS_FILE_REMOVED"
    print -r -- "after=${MAC_OPS_LOG_EVENTS_FILE}"
' _ "${MAC_OPS_ROOT}" "${FX3}" 2>&1)
manifest=$(cat "${FX3}"/ops/runs/*.json 2>/dev/null)
assert_contains "${out}" "EVENTS_FILE_ACTIVE" "item 3: the run counts into its own event file"
assert_contains "${manifest}" '"errors": 1,' "item 3: manifest errors: the run's own ERROR only"
assert_contains "${manifest}" '"warnings": 1,' "item 3: manifest warnings: the run's own WARN only"
assert_contains "$(cat "${FX3}/ops/osa.calls" 2>/dev/null)" "1 errors, 1 warnings logged" "item 3: the notification has the same counts"
assert_contains "${out}" "EVENTS_FILE_REMOVED" "item 3: the event file is removed at the end of the run"
assert_contains "${out}" "after=" "item 3: counting stops at the end of the run"
assert_not_contains "${out}" "after=/" "item 3: no event file stays active"

# The fingerprint comes from the run's ERROR messages, not the shared log
rm -rf -- "${FX3}"; mkdir -p "${FX3}"
out=$(HOME="${FX3}/home" MAC_OPS_HOME="${FX3}/ops" MAC_OPS_LOG_DIR="${FX3}/ops/.logs" \
    MAC_OPS_TRASH_DIR="${FX3}/ops/.trash" MAC_OPS_META_DIR="${FX3}/ops/.metadata" \
    MAC_OPS_LOCK_FILE="${FX3}/ops/mac-ops.lock" MAC_OPS_SCHEDULED=true MAC_OPS_DRY_RUN=false \
    zsh -f -c '
    setopt ERR_EXIT PIPE_FAIL
    MAC_OPS_ROOT="$1"
    [[ "${HOME}" == "$2"/* ]] || exit 9
    for f in core/config core/logger core/lock core/trash core/safety core/run utils/format utils/notify; do
        source "${MAC_OPS_ROOT}/lib/${f}.zsh"
    done
    osascript() { print -r -- "$*" >> "${MAC_OPS_HOME}/osa.calls"; }
    mac_ops_init_dirs
    for i in 1 2; do
        mac_ops_run_start
        ( mac_ops_log_error "module failed: boom" )
        print -r -- "[2026-11-29 03:00:0${i}] [ERROR] unrelated ${i}" >> "${MAC_OPS_LOG_FILE}"
        mac_ops_run_finish 0
    done
' _ "${MAC_OPS_ROOT}" "${FX3}" 2>&1)
assert_eq "$(grep -c "Mac-Ops Run Had Errors" "${FX3}/ops/osa.calls" 2>/dev/null)" "1" "item 3: the same run failure is notified once although other ERROR lines differ"

# Without an event file (cannot be created) the counts come from the log
rm -rf -- "${FX3}"; mkdir -p "${FX3}"
out=$(HOME="${FX3}/home" MAC_OPS_HOME="${FX3}/ops" MAC_OPS_LOG_DIR="${FX3}/ops/.logs" \
    zsh -f -c '
    MAC_OPS_ROOT="$1"
    source "${MAC_OPS_ROOT}/lib/core/config.zsh"; source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
    mkdir -p "${MAC_OPS_LOG_DIR}"
    mac_ops_log_events_begin "${MAC_OPS_LOG_DIR}/missing-dir/.events.x"; print -r -- "begin=$? file=${MAC_OPS_LOG_EVENTS_FILE}"
    mac_ops_log_events_count ERROR; print -r -- "count_rc=$?"
' _ "${MAC_OPS_ROOT}" 2>&1)
assert_contains "${out}" "begin=1 file=" "item 3: an event file that cannot be created is not used"
assert_contains "${out}" "count_rc=1" "item 3: callers then fall back to the log"
rm -rf -- "${FX3}"
print ""

# =============================================================================
# Item 1: a timed-out parallel module is ended with its child processes. A
# child zsh (no stubs) starts a "module" subshell with two sleep children, an
# unrelated sleep, and a module whose child ignores SIGTERM. The signal
# function records every PID it is given before sending.
# =============================================================================
print "[TEST] item1_parallel_timeout_ends_the_tree"
REC1="${TEST_TMPDIR}/item1.signals"
: > "${REC1}"
out=$(zsh -f -c '
    source "$1/lib/utils/parallel.zsh"
    rec="$2"
    typeset -a mine
    # Records every PID it is given; sends only to PIDs this test started
    _mac_ops_parallel_signal() {
        local sig="$1" p; shift
        print -r -- "${sig} $*" >> "${rec}"
        for p in "$@"; do
            if (( ${mine[(Ie)${p}]} )); then
                builtin kill "-${sig}" "${p}" 2>/dev/null
            else
                print -r -- "FOREIGN_PID ${p}"
            fi
        done
        return 0
    }
    ( command sleep 20 & command sleep 21 & wait ) &
    mod=$!
    command sleep 22 &
    other=$!
    # Wait (up to 5 s) until the module subshell has started its children
    kids_of() { local want=$2 n=0; reply=(); while (( n++ < 50 )); do reply=($(pgrep -P $1)); (( ${#reply} >= want )) && return 0; command sleep 0.1; done; return 1 }
    kids_of ${mod} 2; kids=(${reply})
    mine=(${mod} ${kids})
    print -r -- "MOD=${mod}"
    print -r -- "KIDS=${(j: :)${(on)kids}}"
    mac_ops_parallel_wait_with_timeout 1 ${mod} 2>/dev/null; print -r -- "rc=$?"
    alive=""
    for k in ${kids}; do kill -0 ${k} 2>/dev/null && alive+="${k} "; done
    print -r -- "ALIVE=${alive}"
    kill -0 ${other} 2>/dev/null && print -r -- "OTHER_ALIVE"
    builtin kill -TERM ${other} 2>/dev/null
    for k in ${kids}; do builtin kill -TERM ${k} 2>/dev/null; done

    # A child that ignores SIGTERM: only SIGKILL ends it
    : > "${rec}.2"; rec="${rec}.2"
    ( zsh -f -c "zmodload zsh/zselect; trap \"\" TERM; zselect -t 2000" & wait ) &
    mod=$!
    kids_of ${mod} 1; kids=(${reply})
    command sleep 0.2
    grand=()
    for k in ${kids}; do grand+=($(pgrep -P ${k})); done
    mine=(${mod} ${kids} ${grand})
    mac_ops_parallel_wait_with_timeout 1 ${mod} 2>/dev/null
    alive=""
    for k in ${kids} ${grand}; do kill -0 ${k} 2>/dev/null && alive+="${k} "; done
    print -r -- "ALIVE2=${alive}"
    print -r -- "TREE2=${(j: :)${(on)mine}}"
' _ "${MAC_OPS_ROOT}" "${REC1}" 2>&1)
mod=$(print -r -- "${out}" | sed -n 's/^MOD=//p')
kids=$(print -r -- "${out}" | sed -n 's/^KIDS=//p')
sent=$(sed -n 's/^TERM //p' "${REC1}" | tr ' ' '\n' | sort -n | tr '\n' ' ')
want=$(print -r -- "${mod} ${kids}" | tr ' ' '\n' | sort -n | tr '\n' ' ')
assert_eq "$(print -r -- "${kids}" | wc -w | tr -d ' ')" "2" "item 1: the module subshell had two children"
assert_eq "${sent}" "${want}" "item 1: SIGTERM went to exactly the module subshell and its children"
assert_contains "${out}" "rc=1" "item 1: the timeout is still reported"
assert_contains "${out}" "ALIVE="$'\n' "item 1: no child of the module survives the timeout"
assert_contains "${out}" "OTHER_ALIVE" "item 1: an unrelated process is not signalled"
assert_not_contains "${out}" "FOREIGN_PID" "item 1: no PID outside the module tree was signalled"
assert_contains "${out}" "ALIVE2="$'\n' "item 1: a child that ignores SIGTERM is ended by SIGKILL"
tree2=$(print -r -- "${out}" | sed -n 's/^TREE2=//p')
killed2=$(sed -n 's/^KILL //p' "${REC1}.2" | tr ' ' '\n' | grep . | sort -n)
extra2=$(comm -23 <(print -r -- "${killed2}") <(print -r -- "${tree2}" | tr ' ' '\n' | sort -n))
assert_eq "$([[ -n "${killed2}" ]] && print sent)|${extra2}" "sent|" "item 1: SIGKILL went only to processes of the module tree"
print ""

# =============================================================================
# Item 11: a refused item is logged by the path it was given, with the
# resolved path or symlink target in addition; the decision is unchanged
# =============================================================================
print "[TEST] item11_protected_path_names_the_item"
mkdir -p "${HOME}/Documents/sub"
print x > "${HOME}/Documents/sub/f"
ln -s "${HOME}/Documents/sub" "${TEST_TMPDIR}/plink"
ln -s "${HOME}/Documents/sub/f" "${TEST_TMPDIR}/flink"
rc=0; out=$(mac_ops_is_path_safe "${TEST_TMPDIR}/plink/f" 2>&1) || rc=$?
assert_eq "${rc}" "1" "item 11: an item below a symlinked protected directory is still refused"
assert_contains "${out}" "[WARN] Protected path: ${TEST_TMPDIR}/plink/f (resolves to ${HOME}/Documents/sub/f; rule: ${HOME}/Documents)" "item 11: the item as given, then the resolved path"
rc=0; out=$(mac_ops_is_path_safe "${TEST_TMPDIR}/flink" 2>&1) || rc=$?
assert_eq "${rc}" "1" "item 11: a symlink to a protected file is still refused"
assert_contains "${out}" "[WARN] Protected path: ${TEST_TMPDIR}/flink (resolves to ${HOME}/Documents/sub/f; rule: ${HOME}/Documents)" "item 11: the symlink item named, with its target"
rc=0; out=$(mac_ops_is_path_safe "${HOME}/Documents/sub/f" 2>&1) || rc=$?
assert_eq "${rc}" "1" "item 11: the protected file itself is refused"
assert_contains "${out}" "[WARN] Protected path: ${HOME}/Documents/sub/f (rule: ${HOME}/Documents)" "item 11: no resolved path when it is the same"
ln -s "${HOME}/Documents/sub/missing" "${TEST_TMPDIR}/dlink"
rc=0; out=$(mac_ops_is_path_safe "${TEST_TMPDIR}/dlink" 2>&1) || rc=$?
assert_eq "${rc}" "1" "item 11: a dangling symlink into a protected directory is refused"
assert_contains "${out}" "[WARN] Protected path: ${TEST_TMPDIR}/dlink (symlink to ${HOME}/Documents/sub/missing, a protected path; rule: ${HOME}/Documents)" "item 11: the symlink-target message names the item and its target"
assert_eq "$(print -r -- "${out}" | grep -c 'Documents/sub/missing')" "2" "item 11: the target is printed once per line (no second readlink line)"
rm -f -- "${TEST_TMPDIR}/plink" "${TEST_TMPDIR}/flink" "${TEST_TMPDIR}/dlink"
print ""

# =============================================================================
# Review of #84, blocking 1: an ignore file that exists but cannot be read
# stops the run before any module (as on main), under ERR_EXIT like
# bin/mac-ops. A child zsh with its own mktemp HOME; the "module" only
# prints that it was reached.
# =============================================================================
print "[TEST] review_unreadable_ignore_stops_the_run"
_rv_ignore_run() {
    local fx; fx=$(mktemp -d) || return 1
    fx="${fx:A}"
    mkdir -p "${fx}/home" "${fx}/ops/.logs"
    case "$1" in
        unreadable)
            printf '[bundle]\ncom.example.keep\n[path]\n%s/home/keep\n' "${fx}" > "${fx}/ops/ignore"
            chmod 000 "${fx}/ops/ignore" ;;
        directory) mkdir -p "${fx}/ops/ignore" ;;
        readable)  printf '[bundle]\ncom.example.keep\n' > "${fx}/ops/ignore" ;;
    esac
    HOME="${fx}/home" MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_DIR="${fx}/ops/.logs" zsh -f -c '
        setopt ERR_EXIT PIPE_FAIL
        [[ "${HOME}" == "$2"/* ]] || exit 9
        for f in core/config core/logger core/safety core/ignore; do source "$1/lib/${f}.zsh"; done
        some_file_module() { print -r -- "MODULE_REACHED bundles=${#_MAC_OPS_IGNORE_BUNDLES[@]}"; }
        mac_ops_ignore_load
        some_file_module
    ' _ "${MAC_OPS_ROOT}" "${fx}" 2>&1
    print -r -- "rc=$?"
    chmod 600 "${fx}/ops/ignore" 2>/dev/null
    mkdir -p "/tmp${fx:h}" && command mv "${fx}" "/tmp${fx}" 2>/dev/null
}
out=$(_rv_ignore_run unreadable)
assert_not_contains "${out}" "MODULE_REACHED" "review 1: unreadable ignore file: no module is reached"
assert_contains "${out}" "[ERROR] Ignore file cannot be read: " "review 1: unreadable ignore file: ERROR names the file"
assert_contains "${out}" "chmod 600" "review 1: the ERROR says how to fix it"
assert_not_contains "${out}" "rc=0" "review 1: the run exits non-zero"
out=$(_rv_ignore_run directory)
assert_not_contains "${out}" "MODULE_REACHED" "review 1: a directory in place of the ignore file: no module is reached"
out=$(_rv_ignore_run readable)
assert_contains "${out}" "MODULE_REACHED bundles=1" "review 1: a readable ignore file: modules run with its rules"
out=$(_rv_ignore_run missing)
assert_contains "${out}" "MODULE_REACHED bundles=0" "review 1: no ignore file: modules run without rules"
unset -f _rv_ignore_run
print ""

# =============================================================================
# Review of #84, blocking 2: logging never aborts a run under ERR_EXIT when
# the event file is lost; the counts then come from the log
# =============================================================================
print "[TEST] review_event_file_lost_logging_survives"
FX5=$(mktemp -d); FX5="${FX5:A}"
mkdir -p "${FX5}/ops/.logs" "${FX5}/home"
out=$(HOME="${FX5}/home" MAC_OPS_HOME="${FX5}/ops" MAC_OPS_LOG_DIR="${FX5}/ops/.logs" zsh -f -c '
    setopt ERR_EXIT PIPE_FAIL
    [[ "${HOME}" == "$2"/* ]] || exit 9
    source "$1/lib/core/config.zsh"; source "$1/lib/core/logger.zsh"
    mac_ops_log_line_count; start="${REPLY}"
    mac_ops_log_events_begin "${MAC_OPS_LOG_DIR}/.events.t1"
    chmod 400 "${MAC_OPS_LOG_DIR}/.events.t1"
    mac_ops_log_warn "warn after the event file became read-only"
    print -r -- "SURVIVED_READONLY file=${MAC_OPS_LOG_EVENTS_FILE}"
    mac_ops_log_events_count WARN || { mac_ops_log_count_since "${start}" WARN; print -r -- "FALLBACK warnings=${REPLY}"; }

    mkdir -p "$2/side"
    mac_ops_log_events_begin "$2/side/.events.t2"
    command mv "$2/side" "$2/side.gone"
    mac_ops_log_error "error after the event directory vanished"
    print -r -- "SURVIVED_VANISHED file=${MAC_OPS_LOG_EVENTS_FILE}"
    ( mac_ops_log_events_begin "$2/side.gone/.events.t3"; chmod 400 "$2/side.gone/.events.t3"
      mac_ops_log_error "from a subshell"; print -r -- "SURVIVED_SUBSHELL" )
    mac_ops_log_events_count ERROR || print -r -- "FALLBACK2"
' _ "${MAC_OPS_ROOT}" "${FX5}" 2>&1)
assert_contains "${out}" "SURVIVED_READONLY file=" "review 2: a read-only event file does not abort logging under ERR_EXIT"
assert_not_contains "${out}" "file=/" "review 2: the lost event file is no longer used"
assert_contains "${out}" "FALLBACK warnings=1" "review 2: the counts fall back to the log"
assert_contains "${out}" "SURVIVED_VANISHED file=" "review 2: a removed event directory does not abort logging"
assert_contains "${out}" "SURVIVED_SUBSHELL" "review 2: a module subshell survives too"
assert_contains "${out}" "FALLBACK2" "review 2: no event file: callers read the log"
chmod -R u+w "${FX5}" 2>/dev/null
mkdir -p "/tmp${FX5:h}" && command mv "${FX5}" "/tmp${FX5}" 2>/dev/null
print ""

# =============================================================================
# Review of #84 (d): stale event files of killed runs are swept at run start:
# regular .events.* files older than 7 days, in the log directory only
# =============================================================================
print "[TEST] review_stale_event_files_swept"
FX6=$(mktemp -d); FX6="${FX6:A}"
mkdir -p "${FX6}/logs/.events.dir" "${FX6}/logs/sub" "${FX6}/other"
old_stamp=$(command date -v-8d +%Y%m%d%H%M)
for f in "${FX6}/logs/.events.old" "${FX6}/logs/.events.new" "${FX6}/logs/mac-ops.log" "${FX6}/logs/sub/.events.deep" "${FX6}/other/.events.old" "${FX6}/other/.events.far"; do print x > "${f}"; done
ln -s "${FX6}/other/.events.far" "${FX6}/logs/.events.link"
for f in "${FX6}/logs/.events.old" "${FX6}/logs/mac-ops.log" "${FX6}/logs/.events.dir" "${FX6}/logs/sub/.events.deep" "${FX6}/other/.events.old" "${FX6}/other/.events.far"; do command touch -t "${old_stamp}" "${f}"; done
command touch -h -t "${old_stamp}" "${FX6}/logs/.events.link"
zsh -f -c 'source "$1/lib/core/logger.zsh"; mac_ops_log_events_sweep "$2"' _ "${MAC_OPS_ROOT}" "${FX6}/logs"
left=$(cd "${FX6}" && command find . -mindepth 2 | LC_ALL=C sort | tr '\n' ' ')
assert_eq "${left}" "./logs/.events.dir ./logs/.events.link ./logs/.events.new ./logs/mac-ops.log ./logs/sub ./logs/sub/.events.deep ./other/.events.far ./other/.events.old " "review d: only old regular .events.* files in the log directory are removed"
assert_contains "${left}" "./logs/.events.link " "review d: an old symlink named .events.* stays (regular files only)"
assert_contains "${left}" "./logs/sub/.events.deep " "review d: an old .events.* in a subdirectory stays (-maxdepth 1)"
# The log directory given as a symlink: nothing is removed through it
ln -s "${FX6}/other" "${FX6}/linkdir"
zsh -f -c 'source "$1/lib/core/logger.zsh"; mac_ops_log_events_sweep "$2"' _ "${MAC_OPS_ROOT}" "${FX6}/linkdir"
assert_eq "$([[ -f "${FX6}/other/.events.old" ]] && print kept)" "kept" "review d: a log directory that is a symlink is not swept"
mkdir -p "/tmp${FX6:h}" && command mv "${FX6}" "/tmp${FX6}" 2>/dev/null
print ""

# =============================================================================
# Review of #84 (a)-(c): the timeout signals only valid PIDs present in one
# ps snapshot, and its helpers survive a bare call under ERR_EXIT
# =============================================================================
print "[TEST] review_parallel_pid_guards"
out=$(zsh -f -c '
    setopt ERR_EXIT
    source "$1/lib/utils/parallel.zsh"
    _mac_ops_parallel_signal_rec() { :; }
    sent=""
    kill() { [[ "$1" == "-0" ]] && { builtin kill "$@"; return; }; sent+="$* "; return 0; }
    for p in "" 0 1 -1 -42 abc 12345678 $$; do
        _mac_ops_parallel_pid_ok "${p}" && print -r -- "ACCEPTED <${p}>"
        _mac_ops_parallel_terminate_tree "${p}" || :
    done
    _mac_ops_parallel_pid_ok 2 && print "ACCEPT_2"
    _mac_ops_parallel_pid_ok 9999999 && print "ACCEPT_MAX"
    _mac_ops_parallel_signal TERM "" 0 1 -1 $$ 12345678
    # A valid PID that is not in the process table: no signal
    _mac_ops_parallel_terminate_tree 9999998
    print -r -- "SURVIVED sent=<${sent}>"
' _ "${MAC_OPS_ROOT}" 2>&1)
assert_not_contains "${out}" "ACCEPTED" "review a: empty, 0, 1, negative, non-numeric, over 7 digits and this shell are rejected"
assert_contains "${out}" "ACCEPT_2" "review a: PID 2 is a valid PID"
assert_contains "${out}" "ACCEPT_MAX" "review a: a 7-digit PID is valid"
assert_contains "${out}" "SURVIVED sent=<>" "review a-c: nothing was signalled, and a bare call under ERR_EXIT returns"
print ""

# =============================================================================
# Review of #84 (1): ps gives no table (a PATH stub that prints nothing):
# the timed-out module's own PID still gets SIGTERM and, after the grace
# period, SIGKILL; nothing else is signalled. The root ignores SIGTERM and
# ends by itself within 20 s.
# =============================================================================
print "[TEST] review_parallel_empty_snapshot"
FX7=$(mktemp -d); FX7="${FX7:A}"
mkdir -p "${FX7}/bin"
printf '#!/bin/sh\nexit 0\n' > "${FX7}/bin/ps"; chmod 755 "${FX7}/bin/ps"
out=$(PATH="${FX7}/bin:${PATH}" zsh -f -c '
    source "$1/lib/utils/parallel.zsh"
    rec="$2"
    [[ "$(command -v ps)" == "$3/bin/ps" ]] || { print "PS_STUB_NOT_USED"; exit 9; }
    typeset -a mine
    _mac_ops_parallel_signal() {
        local sig="$1" p; shift
        print -r -- "${sig} $*" >> "${rec}"
        for p in "$@"; do
            if (( ${mine[(Ie)${p}]} )); then builtin kill "-${sig}" "${p}" 2>/dev/null; else print -r -- "FOREIGN_PID ${p}"; fi
        done
        return 0
    }
    zsh -f -c "zmodload zsh/zselect; trap \"\" TERM; zselect -t 2000" &
    root=$!
    mine=(${root})
    command sleep 0.3
    mac_ops_parallel_wait_with_timeout 1 ${root} 2>/dev/null; print -r -- "rc=$?"
    kill -0 ${root} 2>/dev/null && print -r -- "ROOT_ALIVE" || print -r -- "ROOT_GONE"
    print -r -- "ROOT=${root}"
' _ "${MAC_OPS_ROOT}" "${FX7}/rec" "${FX7}" 2>&1)
root=$(print -r -- "${out}" | sed -n 's/^ROOT=//p')
assert_not_contains "${out}" "PS_STUB_NOT_USED" "review 1: the empty ps stub is used"
assert_eq "$(cat "${FX7}/rec" 2>/dev/null)" "TERM ${root}"$'\n'"KILL ${root}" "review 1: no ps table: the root gets SIGTERM, then SIGKILL, and nothing else"
assert_contains "${out}" "ROOT_GONE" "review 1: no ps table: the stuck module is ended (wait cannot hang)"
assert_contains "${out}" "rc=1" "review 1: the timeout is still reported"
assert_not_contains "${out}" "FOREIGN_PID" "review 1: no other PID is signalled"
mkdir -p "/tmp${FX7:h}" && command mv "${FX7}" "/tmp${FX7}" 2>/dev/null
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
