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
assert_contains "${out}" "rc=0 state=failed" "item 4: the load returns 0 (the run goes on) and records the failure"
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
# (README "Ignore File", config/ignore.example). The reviewer's fixture put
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
rm -f -- "${TEST_TMPDIR}/plink" "${TEST_TMPDIR}/flink"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
