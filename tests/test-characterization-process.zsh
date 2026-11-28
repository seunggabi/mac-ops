#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): process modules (zombie-killer, orphan-killer)
# Which parents / candidates are signalled, what happens when the protected-
# process, user-ignore or security-path helper is not defined, and the run
# counters in dry-run and real mode. ps, kill, pgrep and launchctl are stubs:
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
case_zombie_no_protect() { unfunction mac_ops_is_process_protected; case_zombie }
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
# characterization: current behaviour, see #60 (fails open: the protected parent is signalled)
assert_set "${CASE_SIGNALS}" "kill -CHLD 9999801
kill -CHLD 9999802" "zombie without the protected-process check: Finder parent gets SIGCHLD too"

MAC_OPS_DRY_RUN=false char_case case_zombie_no_ignore
assert_no_unexpected "zombie without the ignore check"
# characterization: current behaviour, see #60 (fails open: the user-ignored parent is signalled)
assert_set "${CASE_SIGNALS}" "kill -CHLD 9999801
kill -CHLD 9999803" "zombie without the ignore check: ignored parent gets SIGCHLD too"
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
case_orphan_no_protect()  { unfunction mac_ops_is_process_protected; case_orphan }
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
# characterization: current behaviour, see #60 (fails closed only because "! <missing command>" is true)
assert_eq "${CASE_SIGNALS}|${CASE_COUNTERS}" "|0 0 0 0" "orphan without the protected-process check: no signal, nothing counted"
assert_contains "${CASE_OUT}" "Orphan process candidate rejected: PID 9999901 (${O_WORKER}): protected process" "orphan without the protected-process check: every candidate reads as protected"

MAC_OPS_DRY_RUN=false char_case case_orphan_no_ignore
assert_no_unexpected "orphan without the ignore check"
# characterization: current behaviour, see #60 (fails open: the user-ignored process is signalled)
assert_set "${CASE_SIGNALS}" "kill -TERM 9999901
kill -TERM 9999903" "orphan without the ignore check: ignored process gets SIGTERM too"
assert_eq "${CASE_COUNTERS}" "0 0 2 0" "orphan without the ignore check: counters"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
