#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): process modules (zombie-killer, orphan-killer)
# Which parents / candidates are signalled, what happens when the protected-
# process, user-ignore or security-path helper is not defined, and the run
# counters in dry-run and real mode. A second pair of tables pins the order of
# the checks (fixtures matching two at once), ignore rules given as a full
# executable path, and what happens when mac_ops_process_may_signal itself is
# not defined. ps, kill, pgrep and launchctl are stubs:
# the process tables are synthetic (PIDs that cannot exist) and every kill
# other than "kill -0" is recorded, never sent.
# This records what the code does today, right or wrong; lines marked
#   # characterization: current behaviour, see #60
# pin behaviour that looks like a defect and is not a requirement.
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
export MAC_OPS_DRY_RUN=true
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
    modules/zombie-killer modules/orphan-killer; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

cat > "${MAC_OPS_HOME}/ignore" <<IGN
[process]
cxignored
IGN

# Answer of the stubbed "ps <args>" for one -p lookup
ps_p() { CHAR_PS_P[$1]="$2" }

print "=== mac-ops characterization: process modules ==="
print ""

# =============================================================================
# zombie-killer
# Parents: an ordinary tool, a protected name (Finder), a user-ignored name,
# security software. Each has one zombie child.
# =============================================================================
Z_NORMAL=/opt/cx/bin/cxnormal
Z_FINDER=/opt/cx/bin/Finder
Z_IGNORED=/opt/cx/bin/cxignored
Z_SECURITY=/opt/AhnLab/bin/cxagent
CHAR_ZOMBIE_TABLE="9999801 1 S 10:00:00 ${Z_NORMAL}
9999802 1 S 10:00:00 ${Z_FINDER}
9999803 1 S 10:00:00 ${Z_IGNORED}
9999804 1 S 10:00:00 ${Z_SECURITY}
9999811 9999801 Z 01:00 (defunct)
9999812 9999802 Z 01:00 (defunct)
9999813 9999803 Z 01:00 (defunct)
9999814 9999804 Z 01:00 (defunct)"
for _z in 1 2 3 4; do
    ps_p "-o stat= -p 999981${_z}" "Z"
    ps_p "-o ppid= -p 999981${_z}" "999980${_z}"
done
ps_p "-o comm= -p 9999801" "${Z_NORMAL}"
ps_p "-o comm= -p 9999802" "${Z_FINDER}"
ps_p "-o comm= -p 9999803" "${Z_IGNORED}"
ps_p "-o comm= -p 9999804" "${Z_SECURITY}"
unset _z

case_zombie()            { MAC_OPS_ZOMBIE_ACTION=sigchld; mac_ops_zombie_killer }
case_zombie_report()     { MAC_OPS_ZOMBIE_ACTION=report;  mac_ops_zombie_killer }
case_zombie_no_security(){ unfunction _mac_ops_fc_is_security_path; case_zombie }
case_zombie_no_protect() { unfunction mac_ops_process_is_protected; case_zombie }
case_zombie_no_ignore()  { unfunction mac_ops_ignore_check_process; case_zombie }

print "[TEST] zombie_signals_and_counters"
MAC_OPS_DRY_RUN=false char_case case_zombie
assert_no_unexpected "zombie sigchld real"
assert_eq "${CASE_SIGNALS}" "kill -CHLD 9999801" "zombie sigchld real: only the ordinary parent gets SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999812: parent Finder(9999802) is never signalled (protected process)" "zombie: protected parent reason"
assert_contains "${CASE_OUT}" "Zombie PID 9999813: parent cxignored(9999803) is never signalled (user ignore rule)" "zombie: ignored parent reason"
assert_contains "${CASE_OUT}" "Zombie PID 9999814: parent cxagent(9999804) is never signalled (security software)" "zombie: security parent reason"
# characterization: current behaviour, see #60 (a sent SIGCHLD is not counted anywhere)
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "zombie sigchld real: counters (cleaned bytes killed data)"

MAC_OPS_DRY_RUN=true char_case case_zombie
assert_no_unexpected "zombie sigchld dry-run"
assert_eq "${CASE_SIGNALS}" "" "zombie sigchld dry-run: no signal"
assert_contains "${CASE_OUT}" "[DRY_RUN] Would send SIGCHLD to parent PID 9999801(cxnormal)" "zombie sigchld dry-run: would-send line"
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "zombie sigchld dry-run: counters"

MAC_OPS_DRY_RUN=false char_case case_zombie_report
assert_no_unexpected "zombie report real"
assert_eq "${CASE_SIGNALS}" "" "zombie report real: no signal"
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "zombie report real: counters"
print ""

print "[TEST] zombie_missing_helpers"
MAC_OPS_DRY_RUN=false char_case case_zombie_no_security
assert_no_unexpected "zombie without the security check"
assert_eq "${CASE_SIGNALS}" "" "zombie without the security check: fails closed, no signal"
assert_contains "${CASE_OUT}" "Zombie PID 9999811: parent cxnormal(9999801) is never signalled (security software check unavailable)" "zombie without the security check: reason"

MAC_OPS_DRY_RUN=false char_case case_zombie_no_protect
assert_no_unexpected "zombie without the protected-process check"
# Fails closed (#77): without the protected-process check no parent is signalled
assert_set "${CASE_SIGNALS}" "" "zombie without the protected-process check: no parent gets SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999812: parent Finder(9999802) is never signalled (protected process check unavailable)" "zombie without the protected-process check: reason"

MAC_OPS_DRY_RUN=false char_case case_zombie_no_ignore
assert_no_unexpected "zombie without the ignore check"
# Fails closed (#77): without the ignore check no parent is signalled
assert_set "${CASE_SIGNALS}" "" "zombie without the ignore check: no parent gets SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999813: parent cxignored(9999803) is never signalled (user ignore check unavailable)" "zombie without the ignore check: reason"
print ""

# =============================================================================
# orphan-killer
# Parent-1 processes: an ordinary long-running tool (the only candidate), a
# protected name, a user-ignored name, security software, one too young.
# =============================================================================
O_WORKER=/opt/cx/bin/cxworker
O_FINDER=/opt/cx/bin/Finder
O_IGNORED=/opt/cx/bin/cxignored
O_SECURITY=/opt/AhnLab/bin/cxagent
O_YOUNG=/opt/cx/bin/cxyoung
CHAR_ORPHAN_TABLE="9999901 1 ${UID} ?? 3-00:00:00 2048 ${O_WORKER}
9999902 1 ${UID} ?? 3-00:00:00 2048 ${O_FINDER}
9999903 1 ${UID} ?? 3-00:00:00 2048 ${O_IGNORED}
9999904 1 ${UID} ?? 3-00:00:00 2048 ${O_SECURITY}
9999905 1 ${UID} ?? 01:00 2048 ${O_YOUNG}"
_i=0
for _exe in "${O_WORKER}" "${O_FINDER}" "${O_IGNORED}" "${O_SECURITY}" "${O_YOUNG}"; do
    _i=$((_i + 1))
    ps_p "-o lstart= -p 999990${_i}" "Sat Nov  7 10:00:00 2026"
    ps_p "-o comm= -p 999990${_i}" "${_exe}"
    ps_p "-o pid=,ppid=,uid=,tty=,etime=,rss=,comm= -p 999990${_i}" "999990${_i} 1 ${UID} ?? 3-00:00:00 2048 ${_exe}"
done
unset _i _exe
CHAR_LAUNCHCTL="PID	Status	Label
-	0	com.example.cxagent"

case_orphan()             { MAC_OPS_ORPHAN_ACTION=term;   mac_ops_orphan_killer }
case_orphan_report()      { MAC_OPS_ORPHAN_ACTION=report; mac_ops_orphan_killer }
case_orphan_no_security() { unfunction _mac_ops_fc_is_security_path; case_orphan }
case_orphan_no_protect()  { unfunction mac_ops_process_is_protected; case_orphan }
case_orphan_no_ignore()   { unfunction mac_ops_ignore_check_process; case_orphan }

print "[TEST] orphan_killer_signals_and_counters"
MAC_OPS_DRY_RUN=false char_case case_orphan
assert_no_unexpected "orphan term real"
assert_eq "${CASE_SIGNALS}" "kill -TERM 9999901" "orphan term real: only the ordinary tool gets SIGTERM"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999902 (${O_FINDER}): protected process" "orphan: protected name reason"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999903 (${O_IGNORED}): user ignore rule" "orphan: ignored name reason"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999904 (${O_SECURITY}): security software" "orphan: security reason"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999905 (${O_YOUNG}): running 0h, below the 24h threshold" "orphan: young process reason"
assert_eq "${CASE_COUNTERS}" "0 0 1 0" "orphan term real: counters (cleaned bytes killed data)"

MAC_OPS_DRY_RUN=true char_case case_orphan
assert_no_unexpected "orphan term dry-run"
assert_eq "${CASE_SIGNALS}" "" "orphan term dry-run: no signal"
# characterization: current behaviour, see #60 (dry-run counts the would-be SIGTERM as killed)
assert_eq "${CASE_COUNTERS}" "0 0 1 0" "orphan term dry-run: counters"

MAC_OPS_DRY_RUN=false char_case case_orphan_report
assert_no_unexpected "orphan report real"
assert_eq "${CASE_SIGNALS}" "" "orphan report real: no signal"
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "orphan report real: counters"
assert_contains "${CASE_OUT}" "Orphan process candidate: PID 9999901 | uptime 3d 0h | memory 2.0 MB | executable ${O_WORKER}" "orphan report: the candidate is listed"
print ""

print "[TEST] orphan_killer_missing_helpers"
MAC_OPS_DRY_RUN=false char_case case_orphan_no_security
assert_no_unexpected "orphan without the security check"
assert_eq "${CASE_SIGNALS}|${CASE_COUNTERS}" "|0 0 0 0" "orphan without the security check: fails closed, no signal, nothing counted"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999901 (${O_WORKER}): security software check unavailable" "orphan without the security check: reason"

MAC_OPS_DRY_RUN=false char_case case_orphan_no_protect
assert_no_unexpected "orphan without the protected-process check"
# Fails closed (#77), and says why: the check is unavailable, the process is not protected
assert_eq "${CASE_SIGNALS}|${CASE_COUNTERS}" "|0 0 0 0" "orphan without the protected-process check: no signal, nothing counted"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999901 (${O_WORKER}): protected process check unavailable" "orphan without the protected-process check: every candidate is refused as 'check unavailable'"
assert_not_contains "${CASE_OUT}"$'\n' "PID 9999901 (${O_WORKER}): protected process"$'\n' "orphan without the protected-process check: the reason is not the match reason"

MAC_OPS_DRY_RUN=false char_case case_orphan_no_ignore
assert_no_unexpected "orphan without the ignore check"
# Fails closed (#77): without the ignore check no process is signalled
assert_set "${CASE_SIGNALS}" "" "orphan without the ignore check: no process gets SIGTERM"
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "orphan without the ignore check: counters"
print ""

# =============================================================================
# Check order, full-path ignore rules, decision function not loaded
# A second pair of tables, so the cases above keep their fixtures. Parents and
# candidates that match two checks at once pin which reason is logged first;
# an ignore rule given as a full executable path pins which module honours it.
# =============================================================================
cat > "${MAC_OPS_HOME}/ignore" <<IGN
[process]
cxignored
Dock
/opt/cy/bin/cypath
IGN

Z2_SEC_PROT=/opt/AhnLab/bin/Finder
Z2_PROT_IGN=/opt/cx/bin/Dock
Z2_SEC_IGN=/opt/AhnLab/bin/cxignored
Z2_PATH_IGN=/opt/cy/bin/cypath
Z2_NORMAL=/opt/cx/bin/cxplain
CHAR_ZOMBIE_TABLE="9999821 1 S 10:00:00 ${Z2_SEC_PROT}
9999822 1 S 10:00:00 ${Z2_PROT_IGN}
9999823 1 S 10:00:00 ${Z2_SEC_IGN}
9999824 1 S 10:00:00 ${Z2_PATH_IGN}
9999825 1 S 10:00:00 ${Z2_NORMAL}
9999831 9999821 Z 01:00 (defunct)
9999832 9999822 Z 01:00 (defunct)
9999833 9999823 Z 01:00 (defunct)
9999834 9999824 Z 01:00 (defunct)
9999835 9999825 Z 01:00 (defunct)"
_i=0
for _exe in "${Z2_SEC_PROT}" "${Z2_PROT_IGN}" "${Z2_SEC_IGN}" "${Z2_PATH_IGN}" "${Z2_NORMAL}"; do
    _i=$((_i + 1))
    ps_p "-o stat= -p 999983${_i}" "Z"
    ps_p "-o ppid= -p 999983${_i}" "999982${_i}"
    ps_p "-o comm= -p 999982${_i}" "${_exe}"
done
unset _i _exe

case_zombie_no_decision() { unfunction mac_ops_process_may_signal; case_zombie }

print "[TEST] zombie_check_order_and_path_rules"
MAC_OPS_DRY_RUN=false char_case case_zombie
assert_no_unexpected "zombie second table"
# #60: zombie-killer matches ignore rules against the executable name and the full
# executable path (like orphan-killer); it used to signal 9999824 (ignored by full path only)
assert_set "${CASE_SIGNALS}" "kill -CHLD 9999825" "zombie second table: only the ordinary parent gets SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999834: parent cypath(9999824) is never signalled (user ignore rule)" "zombie: an ignore rule given as the full executable path is honoured"
assert_contains "${CASE_OUT}" "Zombie PID 9999831: parent Finder(9999821) is never signalled (security software)" "zombie: security path with a protected name reads as security software (security is checked first)"
assert_contains "${CASE_OUT}" "Zombie PID 9999832: parent Dock(9999822) is never signalled (protected process)" "zombie: protected and ignored name reads as protected (protected before ignore)"
assert_contains "${CASE_OUT}" "Zombie PID 9999833: parent cxignored(9999823) is never signalled (security software)" "zombie: security path with an ignored name reads as security software (security before ignore)"
print ""

print "[TEST] zombie_without_the_decision_function"
MAC_OPS_DRY_RUN=false char_case case_zombie_no_decision
assert_no_unexpected "zombie without mac_ops_process_may_signal"
assert_eq "${CASE_SIGNALS}" "" "zombie without mac_ops_process_may_signal: fails closed, no parent gets SIGCHLD"
assert_contains "${CASE_OUT}" "Zombie PID 9999835: parent cxplain(9999825) is never signalled (process safety check unavailable)" "zombie without mac_ops_process_may_signal: ordinary parent refused"
assert_contains "${CASE_OUT}" "Zombie PID 9999832: parent Dock(9999822) is never signalled (process safety check unavailable)" "zombie without mac_ops_process_may_signal: protected parent refused"
assert_contains "${CASE_OUT}" "Zombie PID 9999831: parent Finder(9999821) is never signalled (process safety check unavailable)" "zombie without mac_ops_process_may_signal: security parent refused"
print ""

O2_SEC_PROT=/opt/AhnLab/bin/Finder
O2_PROT_IGN=/opt/cx/bin/Dock
O2_PATH_IGN=/opt/cy/bin/cypath
O2_WORKER=/opt/cx/bin/cxplain
CHAR_ORPHAN_TABLE="9999921 1 ${UID} ?? 3-00:00:00 2048 ${O2_SEC_PROT}
9999922 1 ${UID} ?? 3-00:00:00 2048 ${O2_PROT_IGN}
9999923 1 ${UID} ?? 3-00:00:00 2048 ${O2_PATH_IGN}
9999924 1 ${UID} ?? 3-00:00:00 2048 ${O2_WORKER}"
_i=0
for _exe in "${O2_SEC_PROT}" "${O2_PROT_IGN}" "${O2_PATH_IGN}" "${O2_WORKER}"; do
    _i=$((_i + 1))
    ps_p "-o lstart= -p 999992${_i}" "Sat Nov  7 10:00:00 2026"
    ps_p "-o comm= -p 999992${_i}" "${_exe}"
    ps_p "-o pid=,ppid=,uid=,tty=,etime=,rss=,comm= -p 999992${_i}" "999992${_i} 1 ${UID} ?? 3-00:00:00 2048 ${_exe}"
done
unset _i _exe

case_orphan_no_decision() { unfunction mac_ops_process_may_signal; case_orphan }

print "[TEST] orphan_killer_check_order_and_path_rules"
MAC_OPS_DRY_RUN=false char_case case_orphan
assert_no_unexpected "orphan second table"
assert_eq "${CASE_SIGNALS}" "kill -TERM 9999924" "orphan second table: only the ordinary tool gets SIGTERM"
assert_eq "${CASE_COUNTERS}" "0 0 1 0" "orphan second table: counters"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999921 (${O2_SEC_PROT}): security software" "orphan: security path with a protected name reads as security software (security is checked first)"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999922 (${O2_PROT_IGN}): protected process" "orphan: protected and ignored name reads as protected (protected before ignore)"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999923 (${O2_PATH_IGN}): user ignore rule" "orphan: an ignore rule given as the full executable path is honoured"
print ""

print "[TEST] orphan_killer_without_the_decision_function"
MAC_OPS_DRY_RUN=false char_case case_orphan_no_decision
assert_no_unexpected "orphan without mac_ops_process_may_signal"
assert_eq "${CASE_SIGNALS}|${CASE_COUNTERS}" "|0 0 0 0" "orphan without mac_ops_process_may_signal: fails closed, no signal, nothing counted"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999924 (${O2_WORKER}): process safety check unavailable" "orphan without mac_ops_process_may_signal: ordinary candidate refused"
print ""

# =============================================================================
# orphan-killer under ERR_EXIT (#77)
# Two candidates. The first no longer qualifies on the fresh row read right
# before the signal (it was re-parented: verify returns 5); the second does.
# A non-zero terminate/verify return is a per-candidate outcome: the loop goes
# on, the counter and the summary line survive.
# =============================================================================
O3_STALE=/opt/cx/bin/cxstale
O3_GOOD=/opt/cx/bin/cxgood
CHAR_ORPHAN_TABLE="9999941 1 ${UID} ?? 3-00:00:00 2048 ${O3_STALE}
9999942 1 ${UID} ?? 3-00:00:00 2048 ${O3_GOOD}"
ps_p "-o lstart= -p 9999941" "Sat Nov  7 10:00:00 2026"
ps_p "-o comm= -p 9999941" "${O3_STALE}"
ps_p "-o pid=,ppid=,uid=,tty=,etime=,rss=,comm= -p 9999941" "9999941 4242 ${UID} ?? 3-00:00:00 2048 ${O3_STALE}"
ps_p "-o lstart= -p 9999942" "Sat Nov  7 10:00:00 2026"
ps_p "-o comm= -p 9999942" "${O3_GOOD}"
ps_p "-o pid=,ppid=,uid=,tty=,etime=,rss=,comm= -p 9999942" "9999942 1 ${UID} ?? 3-00:00:00 2048 ${O3_GOOD}"

case_orphan_err_exit() { setopt ERR_EXIT; case_orphan }

print "[TEST] orphan_killer_under_err_exit"
MAC_OPS_DRY_RUN=false char_case case_orphan_err_exit
assert_no_unexpected "orphan term real under ERR_EXIT"
assert_eq "${CASE_SIGNALS}" "kill -TERM 9999942" "orphan term real under ERR_EXIT: the stale candidate is refused, the next one still gets SIGTERM"
assert_eq "${CASE_COUNTERS}" "0 0 1 0" "orphan term real under ERR_EXIT: counters"
assert_contains "${CASE_OUT}" "Orphan process candidate PID 9999941 (${O3_STALE}): refused, it no longer qualifies on a fresh process table row" "orphan term real under ERR_EXIT: refusal logged"
assert_contains "${CASE_OUT}" "Orphan process handling completed: 2 candidates out of 2 parent-1 processes, 1 sent SIGTERM" "orphan term real under ERR_EXIT: summary line"

MAC_OPS_DRY_RUN=true char_case case_orphan_err_exit
assert_no_unexpected "orphan term dry-run under ERR_EXIT"
assert_eq "${CASE_SIGNALS}" "" "orphan term dry-run under ERR_EXIT: no signal"
# characterization: current behaviour, see #60 (dry-run counts the would-be SIGTERM as killed)
assert_eq "${CASE_COUNTERS}" "0 0 2 0" "orphan term dry-run under ERR_EXIT: counters"
assert_contains "${CASE_OUT}" "Orphan process handling completed: 2 candidates out of 2 parent-1 processes, 2 would be sent SIGTERM (dry-run, no signal sent)" "orphan term dry-run under ERR_EXIT: summary line"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
