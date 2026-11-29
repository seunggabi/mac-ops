#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): candidate sets and refusal reasons of the
# six file modules (browser, cache, dev/Xcode, log, orphan-app, tmp)
#
# For each module one fixture tree holds an item of every protection type the
# module can meet. mac_ops_trash_move is replaced by a recorder, so the test
# pins (a) the exact set of paths a module hands to the trash and (b) the
# first log line that names each refused item. This records what the code
# does today, right or wrong; lines marked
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
for _lib in core/config core/logger core/lock core/trash core/safety core/ignore core/disk \
    utils/format utils/security-keywords utils/running \
    modules/tmp-cleanup modules/log-cleanup modules/cache-cleanup modules/browser-cleanup \
    modules/dev-cleanup modules/orphan-app-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

# Size guard limit for every case: 64 KiB (oversized fixtures are 200 KiB)
MAC_OPS_MAX_SINGLE_FILE_BYTES=65536

# User ignore rules shared by every module (the case runner loads them)
cat > "${MAC_OPS_HOME}/ignore" <<EOF
[path]
${HOME}/Library/Logs/App/cx_ign.log
${HOME}/Library/Caches/cx_ign
${HOME}/Library/Caches/Google/Chrome/Default/Cache/cx_ign
${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches/cx_safign
${HOME}/Library/Caches/Firefox/Profiles/x.default-release/cache2/cx_ffign
${HOME}/Library/Developer/Xcode/DerivedData/cx_ign
${HOME}/Library/Developer/CoreSimulator/Caches/cx_simign
${HOME}/Library/Caches/com.cxv.ignpath
${MAC_OPS_TMP_DIR}/cx_ign.tmp
${MAC_OPS_TMP_DIR}/cxdir_nign/cx_nign.tmp
${HOME}/Library/Caches/cx_topign
${HOME}/Library/Logs/App/ahnlab_o4.log
${HOME}/Library/Logs/App/cx_o3.log
${HOME}/Library/Logs/App/cx_o2.log
${MAC_OPS_TMP_DIR}/cxdir_o4/ahnlab_o4.tmp
${MAC_OPS_TMP_DIR}/cxdir_o3/cx_o3.tmp
${MAC_OPS_TMP_DIR}/cxdir_o2/cx_o2.tmp
${MAC_OPS_TMP_DIR}/cx_to3.tmp
${MAC_OPS_TMP_DIR}/cx_to2.tmp
${HOME}/Library/Caches/ahnlab_o4
${HOME}/Library/Caches/cx_o3
${HOME}/Library/Caches/cx_o2
${HOME}/Library/Caches/ahnlab_to4
${HOME}/Library/Caches/cx_to3
${HOME}/Library/Caches/cx_to2
${HOME}/Library/Caches/JetBrains/Toolbox/download/ahnlab_do4.dmg
${HOME}/Library/Caches/JetBrains/Toolbox/download/cx_do3.dmg
${HOME}/Library/Caches/JetBrains/Toolbox/download/cx_do2.dmg
${HOME}/Library/Caches/Google/Chrome/Default/Cache/ahnlab_o4
${HOME}/Library/Caches/Google/Chrome/Default/Cache/cx_o3
${HOME}/Library/Caches/Google/Chrome/Default/Cache/cx_o2
${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches/ahnlab_so4
${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches/cx_so3
${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches/cx_so2
${HOME}/Library/Caches/Firefox/Profiles/x.default-release/cache2/ahnlab_fo4
${HOME}/Library/Caches/Firefox/Profiles/x.default-release/cache2/cx_fo3
${HOME}/Library/Caches/Firefox/Profiles/x.default-release/cache2/cx_fo2
${HOME}/Library/Developer/Xcode/DerivedData/ahnlab_o4
${HOME}/Library/Developer/Xcode/DerivedData/cx_o3
${HOME}/Library/Developer/Xcode/DerivedData/cx_o2
[bundle]
com.cxv.ignbundle
EOF

print "=== mac-ops characterization: candidate sets and refusal reasons ==="
print ""

# Reason checks: a log line names the item and carries the reason token; the
# level is pinned only where it is the behaviour (WARN for size guard and
# whitelist). Order of unrelated lines and exact wording are not pinned.
#
# Age fixtures sit a full day clear of each threshold on both sides, relative
# to the pinned clock (CHAR_NOW). Each module's comparison is named where its
# fixture is built.

# =============================================================================
# log-cleanup
# Age: stat mtime arithmetic, moved when now - mtime >= N * 86400
# (~/Library/Logs N=7; DiagnosticReports N=30, never less)
# =============================================================================
LOGS="${HOME}/Library/Logs"
DIAG="${LOGS}/DiagnosticReports"

build_log_fixture() {
    char_discard "${LOGS}"
    make_file "${LOGS}/App/cx_plain.log"                  # old: moved
    make_file "${LOGS}/App/cx_toonew.log"                 # fresh: not a candidate
    make_file "${LOGS}/App/cx_age6.log"                   # 6 days (< 7): kept
    make_file "${LOGS}/App/cx_age8.log"                   # 8 days (>= 7): moved
    make_file "${LOGS}/App/cx_note.txt"                   # old, not a log extension
    make_file "${LOGS}/Fortinet/cx_sec.log"               # security software keyword
    make_file "${LOGS}/App/cx_ign.log"                    # user ignore rule
    make_file "${LOGS}/App/cx_open.log"                   # held open
    make_file "${LOGS}/App/cx_big.log" 200                # over the size guard
    make_file "${LOGS}/App/cx_wl.log"                     # whitelisted path
    make_file "${LOGS}/com.example.running/cx_runapp.log" # owned by a running app
    make_file "${LOGS}/a/b/c/d/e/cx_deep.log"             # depth 6, beyond -maxdepth 5
    make_file "${DIAG}/cx_diagold.crash"                  # old diagnostic report
    make_file "${DIAG}/cx_diag29.crash"                   # 29 days (< 30): kept
    make_file "${DIAG}/cx_diag31.crash"                   # 31 days (>= 30): moved
    make_file "${LOGS}/App/ahnlab_o4.log" 200             # order: fails every check
    make_file "${LOGS}/App/cx_o3.log" 200                 # order: whitelisted, oversized, ignored
    make_file "${LOGS}/App/cx_o2.log" 200                 # order: oversized, ignored
    make_old "${LOGS}"
    touch "${LOGS}/App/cx_toonew.log"
    make_age "${LOGS}/App/cx_age6.log" 6
    make_age "${LOGS}/App/cx_age8.log" 8
    make_age "${DIAG}/cx_diag29.crash" 29
    make_age "${DIAG}/cx_diag31.crash" 31
}

case_log() {
    char_record_trash
    CHAR_LSOF_OPEN="${LOGS}/App/cx_open.log"
    CHAR_BUNDLES="com.example.running"
    MAC_OPS_WHITELIST+=("${LOGS}/App/cx_wl.log" "${LOGS}/App/ahnlab_o4.log" "${LOGS}/App/cx_o3.log")
    mac_ops_log_cleanup
}

check_log_reasons() {
    local m="log (dry-run=$1)"
    assert_reason cx_sec.log "reason: security software path" "${m}: security item reason"
    assert_reason cx_open.log "reason: open by a running process" "${m}: open item reason"
    assert_reason cx_wl.log "Protected path: ${LOGS}/App/cx_wl.log" "${m}: whitelisted item reason" WARN
    assert_reason cx_big.log "Size guard: skipped ${LOGS}/App/cx_big.log" "${m}: oversized item reason" WARN
    assert_reason cx_ign.log "User ignore (path)" "${m}: user-ignored item reason"
    assert_no_line cx_toonew.log "${m}: fresh item, no line"
    assert_no_line cx_age6.log "${m}: 6-day log, no line"
    assert_no_line cx_note.txt "${m}: non-log extension, no line"
    assert_no_line cx_deep.log "${m}: item below depth 5, no line"
    assert_no_line cx_diag29.crash "${m}: 29-day diagnostic report, no line"
    assert_check_order "${m}" "${LOGS}/App/ahnlab_o4.log" "${LOGS}/App/cx_o3.log" "${LOGS}/App/cx_o2.log"
}

print "[TEST] log_candidates"
for mode in true false; do
    build_log_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_log
    assert_no_unexpected "log (dry-run=${mode})"
    # A log folder of a running app is protected (#60: cx_runapp.log was moved)
    assert_set "${CASE_MOVES}" "${LOGS}/App/cx_plain.log|log-expired|log-cleanup
${LOGS}/App/cx_age8.log|log-expired|log-cleanup
${DIAG}/cx_diagold.crash|diagnostic-report-expired|log-cleanup
${DIAG}/cx_diag31.crash|diagnostic-report-expired|log-cleanup" "log (dry-run=${mode}): exact candidate set"
    check_log_reasons "${mode}"
    assert_reason cx_runapp.log "reason: owning app is running: com.example.running" "log (dry-run=${mode}): running app's log reason"
done

print ""

# =============================================================================
# tmp-cleanup (/tmp, /private/var/folders, CrashReporter)
# Age: find -mtime +N selects the candidates (N = 3 for /tmp, 7 for
# var-folders, 14 for CrashReporter). BSD find reads it as "more than N days",
# GNU/bfs as "at least N+1 days"; the fixtures (N-1 and N+2 days) are a full
# day clear of both readings. The guard then checks -newermt/-newerat against
# an N-day cutoff.
# =============================================================================
TMPR="${MAC_OPS_TMP_DIR}"
VFU="${MAC_OPS_VAR_FOLDERS_DIR}/ab/cd"
CRASH="${HOME}/Library/Application Support/CrashReporter"

build_tmp_fixture() {
    char_discard "${TMPR}"; char_discard "${MAC_OPS_VAR_FOLDERS_DIR}"; char_discard "${CRASH}"
    make_file "${TMPR}/cx_plain.tmp"                          # old top-level file: moved
    make_file "${TMPR}/cx_toonew.tmp"                         # fresh: not a candidate
    make_file "${TMPR}/cx_age2.tmp"                           # 2 days: kept
    make_file "${TMPR}/cx_age5.tmp"                           # 5 days: moved
    make_file "${TMPR}/cxdir_plain/cx_inner.tmp"              # old file in an old folder: moved
    make_file "${TMPR}/AhnLab-cx/cx_secfile.tmp"              # security keyword in the top-level item
    make_file "${TMPR}/cx_ign.tmp"                            # user ignore rule
    make_file "${TMPR}/cx_open.tmp"                           # held open
    make_file "${TMPR}/cx_big.tmp" 200                        # over the size guard
    make_file "${TMPR}/cx_wl.tmp"                             # whitelisted path
    make_file "${TMPR}/claude-cx/scratch/cx_agent.tmp"        # agent scratch directory
    make_file "${TMPR}/com.apple.cx/cx_apple.tmp"             # com.apple.* item
    make_file "${TMPR}/com.example.running/cx_runfile.tmp"    # folder named after a running app
    make_file "${TMPR}/cxdir_mixed/cx_mixold.tmp"             # old file next to a fresh one
    make_file "${TMPR}/cxdir_mixed/cx_mixnew.tmp"
    # A file below an unprotected top-level item meets the file-level checks
    make_file "${TMPR}/cxdir_nsec/ahnlab_cx_nsec.tmp"         # nested: security keyword in its own name
    make_file "${TMPR}/cxdir_nwl/cx_nwl.tmp"                  # nested: whitelisted path
    make_file "${TMPR}/cxdir_nbig/cx_nbig.tmp" 200            # nested: over the size guard
    make_file "${TMPR}/cxdir_nign/cx_nign.tmp"                # nested: user ignore rule
    make_file "${TMPR}/cxdir_o4/ahnlab_o4.tmp" 200            # order, nested: fails every check
    make_file "${TMPR}/cxdir_o3/cx_o3.tmp" 200                # order, nested: whitelisted, oversized, ignored
    make_file "${TMPR}/cxdir_o2/cx_o2.tmp" 200                # order, nested: oversized, ignored
    make_file "${TMPR}/cx_to3.tmp" 200                        # order, top-level: whitelisted, oversized, ignored
    make_file "${TMPR}/cx_to2.tmp" 200                        # order, top-level: oversized, ignored
    make_file "${VFU}/T/cx_vfplain.tmp"                     # old var-folders file: moved
    make_file "${VFU}/T/cx_vf6.tmp"                           # 6 days: kept
    make_file "${VFU}/T/cx_vf9.tmp"                           # 9 days: moved
    make_file "${VFU}/C/com.example.running/cx_vfrun.tmp"     # running app's per-app folder
    make_file "${CRASH}/cx_crash.plist"                       # old crash report (data area)
    make_file "${CRASH}/cx_crash13.plist"                     # 13 days: kept
    make_file "${CRASH}/cx_crash16.plist"                     # 16 days: moved
    make_old "${TMPR}"; make_old "${MAC_OPS_VAR_FOLDERS_DIR}"; make_old "${CRASH}"
    touch "${TMPR}/cx_toonew.tmp" "${TMPR}/cxdir_mixed/cx_mixnew.tmp"
    make_age "${TMPR}/cx_age2.tmp" 2;      make_age "${TMPR}/cx_age5.tmp" 5
    make_age "${VFU}/T/cx_vf6.tmp" 6;      make_age "${VFU}/T/cx_vf9.tmp" 9
    make_age "${CRASH}/cx_crash13.plist" 13; make_age "${CRASH}/cx_crash16.plist" 16
}

case_tmp() {
    char_record_trash
    CHAR_LSOF_OPEN="${TMPR}/cx_open.tmp"
    CHAR_BUNDLES="com.example.running"
    MAC_OPS_WHITELIST+=("${TMPR}/cx_wl.tmp" "${TMPR}/cxdir_nwl/cx_nwl.tmp" "${TMPR}/cxdir_o4/ahnlab_o4.tmp" \
        "${TMPR}/cxdir_o3/cx_o3.tmp" "${TMPR}/cx_to3.tmp")
    mac_ops_tmp_cleanup
}

check_tmp_reasons() {
    local m="tmp (dry-run=$1)"
    assert_reason cx_secfile.tmp "reason: top-level item ${TMPR}/AhnLab-cx" "${m}: file in a security item reason"
    assert_reason AhnLab-cx "reason: security software path" "${m}: security top-level item reason"
    assert_reason cx_open.tmp "reason: open by a running process" "${m}: open item reason"
    # One line for the refusal: the in-use check's, no second "top-level item" line (#132)
    assert_eq "$(print -r -- "${CASE_OUT}" | grep -cF -- "${TMPR}/cx_open.tmp")" "1" "${m}: open top-level file, one line"
    assert_reason cx_wl.tmp "Protected path: ${TMPR}/cx_wl.tmp" "${m}: whitelisted item reason" WARN
    assert_reason cx_big.tmp "Size guard: skipped ${TMPR}/cx_big.tmp" "${m}: oversized item reason" WARN
    assert_reason cx_ign.tmp "User ignore (path)" "${m}: user-ignored item reason"
    assert_reason cx_agent.tmp "reason: agent scratch directory" "${m}: agent scratch file reason"
    assert_reason cx_apple.tmp "reason: com.apple.* item" "${m}: com.apple.* file reason"
    assert_reason cx_runfile.tmp "owning app is running" "${m}: running app's file reason"
    assert_reason cx_vfrun.tmp "owning app is running" "${m}: running app's var-folders file reason"
    assert_reason cx_mixold.tmp "reason: top-level item ${TMPR}/cxdir_mixed" "${m}: old file next to a fresh one reason"
    assert_reason cxdir_mixed "${TMPR}/cxdir_mixed/cx_mixnew.tmp" "${m}: its top-level item names the fresh file"
    assert_reason ahnlab_cx_nsec.tmp "reason: security software path" "${m}: nested security file reason"
    assert_not_contains "${CASE_OUT}" "top-level item ${TMPR}/cxdir_nsec" "${m}: its top-level item is not protected"
    assert_reason cx_nwl.tmp "Protected path: ${TMPR}/cxdir_nwl/cx_nwl.tmp" "${m}: nested whitelisted file reason" WARN
    assert_reason cx_nbig.tmp "Size guard: skipped ${TMPR}/cxdir_nbig/cx_nbig.tmp" "${m}: nested oversized file reason" WARN
    assert_reason cx_nign.tmp "User ignore (path)" "${m}: nested user-ignored file reason"
    assert_check_order "${m} nested" "${TMPR}/cxdir_o4/ahnlab_o4.tmp" "${TMPR}/cxdir_o3/cx_o3.tmp" "${TMPR}/cxdir_o2/cx_o2.tmp"
    assert_check_order "${m} top-level" "" "${TMPR}/cx_to3.tmp" "${TMPR}/cx_to2.tmp"
    assert_no_line cx_toonew.tmp "${m}: fresh file, no line"
    assert_no_line cx_age2.tmp "${m}: 2-day /tmp file, no line"
    assert_no_line cx_vf6.tmp "${m}: 6-day var-folders file, no line"
    assert_no_line cx_crash13.plist "${m}: 13-day crash report, no line"
}

print "[TEST] tmp_candidates"
for mode in true false; do
    build_tmp_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_tmp
    assert_no_unexpected "tmp (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "${TMPR}/cx_plain.tmp|tmp-expired|tmp-cleanup
${TMPR}/cx_age5.tmp|tmp-expired|tmp-cleanup
${TMPR}/cxdir_plain/cx_inner.tmp|tmp-expired|tmp-cleanup
${VFU}/T/cx_vfplain.tmp|var-folders-expired|tmp-cleanup
${VFU}/T/cx_vf9.tmp|var-folders-expired|tmp-cleanup
${CRASH}/cx_crash.plist|crash-report-expired|tmp-cleanup
${CRASH}/cx_crash16.plist|crash-report-expired|tmp-cleanup" "tmp (dry-run=${mode}): exact candidate set"
    check_tmp_reasons "${mode}"
done

# MAC_OPS_TMP_DIR is a symbolic link to a fixture directory full of old files
case_tmp_symlink_root() {
    char_record_trash
    MAC_OPS_TMP_DIR="${TEST_TMPDIR}/tmp-link"
    mac_ops_tmp_cleanup
}
build_tmp_fixture
char_discard "${MAC_OPS_VAR_FOLDERS_DIR}"; char_discard "${CRASH}"
ln -s "${TMPR}" "${TEST_TMPDIR}/tmp-link"
char_case case_tmp_symlink_root
assert_no_unexpected "tmp symlinked root"
# intended behaviour (#89): /tmp is not scanned by decision; find does not follow a symlinked scan root, so nothing in it is a candidate
assert_eq "${CASE_MOVES}" "" "tmp symlinked root: nothing is a candidate"
char_discard "${TEST_TMPDIR}/tmp-link"

print ""

# =============================================================================
# cache-cleanup (~/Library/Caches)
# Age: stat mtime arithmetic on the newest file inside each directory:
# age < RecentDays (7) -> protected as recently used; age >= MaxAgeDays (30)
# -> moved; in between -> deferred (kept)
# =============================================================================
CACHES="${HOME}/Library/Caches"

build_cache_fixture() {
    char_discard "${CACHES}"; char_discard "${HOME}/Applications"
    make_file "${CACHES}/cx_plain/a"; make_file "${CACHES}/cx_plain/sub/b"   # old: moved
    make_file "${CACHES}/cx_toonew/a"                    # fresh
    make_file "${CACHES}/cx_age6/a"                      # 6 days (< RecentDays 7): recently used
    make_file "${CACHES}/cx_age8/a"                      # 8 days: deferred
    make_file "${CACHES}/cx_age29/a"                     # 29 days (< MaxAgeDays 30): deferred
    make_file "${CACHES}/cx_age31/a"                     # 31 days: moved
    make_file "${CACHES}/com.wizvera.cx/a"               # security keyword
    make_file "${CACHES}/cx_ign/a"                       # user ignore rule
    make_file "${CACHES}/cx_open/a"                      # held open
    make_file "${CACHES}/cx_big/a" 200                   # over the size guard
    make_file "${CACHES}/cx_wl/a"                        # whitelisted path
    make_file "${CACHES}/com.example.running/a"          # running app
    make_file "${CACHES}/org.cxinst.installed/a"         # installed app (own vendor, #60)
    make_file "${CACHES}/uv/a"                           # package manager running
    make_file "${CACHES}/pnpm/a"                         # package manager idle
    make_file "${CACHES}/JetBrains/a"                    # not a disposable cache
    make_file "${CACHES}/com.apple.cx/a"                 # Apple cache
    make_file "${CACHES}/cx_topfile"                     # old top-level file: moved
    make_file "${CACHES}/cx_topwl"                       # old top-level file, whitelisted
    make_file "${CACHES}/cx_topnew"                      # fresh top-level file
    make_file "${CACHES}/ahnlab_cxtop"                   # old top-level file, security keyword
    make_file "${CACHES}/cx_topopen"                     # old top-level file, held open
    make_file "${CACHES}/cx_topbig" 200                  # old top-level file, over the size guard
    make_file "${CACHES}/cx_topign"                      # old top-level file, user ignore rule
    make_file "${CACHES}/ahnlab_o4/a" 200                # order, directory: fails every check
    make_file "${CACHES}/cx_o3/a" 200                    # order, directory: whitelisted, oversized, ignored
    make_file "${CACHES}/cx_o2/a" 200                    # order, directory: oversized, ignored
    make_file "${CACHES}/ahnlab_to4" 200                 # order, top-level file: fails every check
    make_file "${CACHES}/cx_to3" 200                     # order, top-level file: whitelisted, oversized, ignored
    make_file "${CACHES}/cx_to2" 200                     # order, top-level file: oversized, ignored
    mkdir -p "${HOME}/Applications/CxInstalled.app/Contents"
    make_old "${CACHES}"
    local d
    for d in 6 8 29 31; do make_age "${CACHES}/cx_age${d}" "${d}"; done
    touch "${CACHES}/cx_toonew/a" "${CACHES}/cx_toonew" "${CACHES}/cx_topnew"
}

case_cache() {
    char_record_trash
    CHAR_LSOF_OPEN="${CACHES}/cx_open/a
${CACHES}/cx_topopen"
    CHAR_BUNDLES="com.example.running"
    CHAR_EXECS="${CHAR_IDLE_EXECS}
/opt/homebrew/bin/uv"
    CHAR_DEFAULTS[${HOME}/Applications/CxInstalled.app]="org.cxinst.installed"
    MAC_OPS_WHITELIST+=("${CACHES}/cx_wl" "${CACHES}/cx_topwl" "${CACHES}/ahnlab_o4" "${CACHES}/cx_o3" \
        "${CACHES}/ahnlab_to4" "${CACHES}/cx_to3")
    # The cache module also asks Spotlight for installed apps (#60): no answer here
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }
    mac_ops_cache_cleanup
}

check_cache_reasons() {
    local m="cache (dry-run=$1)"
    assert_reason com.wizvera.cx "reason: security software path" "${m}: security item reason"
    assert_reason cx_open "reason: open by a running process" "${m}: open item reason"
    assert_reason cx_big "Size guard: skipped ${CACHES}/cx_big" "${m}: oversized item reason" WARN
    assert_reason cx_ign "User ignore (path)" "${m}: user-ignored item reason"
    # The ignore rules are checked before the clean is announced (#71)
    assert_not_contains "${CASE_OUT}" "Cache directory cleanup: cx_ign" "${m}: user-ignored item is not announced as cleaned"
    assert_reason cx_wl "Protected path: ${CACHES}/cx_wl" "${m}: whitelisted bundle directory reason" WARN
    assert_reason cx_topwl "Protected path: ${CACHES}/cx_topwl" "${m}: whitelisted top-level file reason" WARN
    assert_reason com.example.running "Running app cache protected" "${m}: running app reason"
    assert_reason org.cxinst.installed "Installed app cache protected" "${m}: installed app reason"
    assert_reason uv "reason: uv is running" "${m}: running package manager reason"
    assert_reason JetBrains "reason: not a disposable cache" "${m}: protected name reason"
    assert_reason com.apple.cx "Apple cache skipped" "${m}: Apple cache reason"
    assert_reason cx_toonew "Recently used cache protected" "${m}: fresh item reason"
    assert_reason cx_age6 "Recently used cache protected" "${m}: 6-day item reason"
    assert_no_line cx_age8 "${m}: 8-day item, no line"
    assert_no_line cx_age29 "${m}: 29-day item, no line"
    assert_no_line cx_topnew "${m}: fresh top-level file, no line"
    assert_reason ahnlab_cxtop "reason: security software path" "${m}: security top-level file reason"
    assert_reason cx_topopen "reason: open by a running process" "${m}: open top-level file reason"
    assert_reason cx_topbig "Size guard: skipped ${CACHES}/cx_topbig" "${m}: oversized top-level file reason" WARN
    # Logged like every other module's ignored item (#132)
    assert_reason cx_topign "User ignore (path): ${CACHES}/cx_topign" "${m}: user-ignored top-level file reason"
    assert_check_order "${m} directory" "${CACHES}/ahnlab_o4" "${CACHES}/cx_o3" "${CACHES}/cx_o2"
    assert_check_order "${m} top-level file" "${CACHES}/ahnlab_to4" "${CACHES}/cx_to3" "${CACHES}/cx_to2"
    assert_reason cx_plain "(2 files" "${m}: moved directory is announced with its file count"
}

print "[TEST] cache_candidates"
for mode in true false; do
    build_cache_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_cache
    assert_no_unexpected "cache (dry-run=${mode})"
    # A whitelisted bundle directory (cx_wl) is not a candidate (#71)
    assert_set "${CASE_MOVES}" "${CACHES}/cx_plain|cache-expired|cache-cleanup
${CACHES}/cx_age31|cache-expired|cache-cleanup
${CACHES}/pnpm|cache-expired|cache-cleanup
${CACHES}/cx_topfile|cache-expired|cache-cleanup" "cache (dry-run=${mode}): exact candidate set"
    check_cache_reasons "${mode}"
done

print ""

# -----------------------------------------------------------------------------
# cache-cleanup, JetBrains Toolbox installer DMGs (#114)
# Age: a DMG moves when now - max(mtime, ctime) >= RecentDays * 86400. A
# fixture's ctime is the real time it was built and cannot be set back, so
# this case runs with the pinned clock 10 days after the build.
# -----------------------------------------------------------------------------
TBDL="${CACHES}/JetBrains/Toolbox/download"

build_toolbox_fixture() {
    char_discard "${CACHES}"
    make_file "${TBDL}/cx_dmg.dmg"                       # old installer DMG: moved
    make_file "${TBDL}/ahnlab_do4.dmg" 200               # order, Toolbox DMG: fails every check
    make_file "${TBDL}/cx_do3.dmg" 200                   # order, Toolbox DMG: whitelisted, oversized, ignored
    make_file "${TBDL}/cx_do2.dmg" 200                   # order, Toolbox DMG: oversized, ignored
    make_old "${CACHES}"
}

case_toolbox() {
    char_record_trash
    CHAR_BUNDLES="com.example.running"
    MAC_OPS_WHITELIST+=("${TBDL}/ahnlab_do4.dmg" "${TBDL}/cx_do3.dmg")
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }
    mac_ops_cache_cleanup
}

print "[TEST] cache_toolbox_dmg_candidates"
_char_real_now="${CHAR_NOW}"
for mode in true false; do
    CHAR_NOW="${_char_real_now}"
    build_toolbox_fixture
    CHAR_NOW=$((_char_real_now + 10 * 86400))
    MAC_OPS_DRY_RUN=${mode} char_case case_toolbox
    m="cache Toolbox DMG (dry-run=${mode})"
    assert_no_unexpected "${m}"
    assert_set "${CASE_MOVES}" "${TBDL}/cx_dmg.dmg|toolbox-installer-dmg|cache-cleanup" "${m}: exact candidate set"
    assert_check_order "${m}" "${TBDL}/ahnlab_do4.dmg" "${TBDL}/cx_do3.dmg" "${TBDL}/cx_do2.dmg"
done
CHAR_NOW="${_char_real_now}"
unset _char_real_now

print ""

# =============================================================================
# browser-cleanup (Safari, Chrome, Firefox)
# Age: an item is kept when anything inside is modified or read after the
# MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS (30) cutoff (_mac_ops_fc_guard, #60)
# =============================================================================
CHROME="${CACHES}/Google/Chrome/Default"
SAFARI="${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches"
FIREFOX="${CACHES}/Firefox/Profiles"

build_browser_fixture() {
    char_discard "${CACHES}"; char_discard "${HOME}/Library/Containers"
    make_file "${CHROME}/Cache/cx_plain"                 # old: moved
    make_file "${CHROME}/Cache/cx_toonew"                # fresh
    make_file "${CHROME}/Cache/ahnlab_cx"                # security keyword
    make_file "${CHROME}/Cache/cx_ign"                   # user ignore rule
    make_file "${CHROME}/Cache/cx_open"                  # held open
    make_file "${CHROME}/Cache/cx_big" 200               # over the size guard
    make_file "${CHROME}/Cache/cx_wl"                    # whitelisted path
    make_file "${CHROME}/Cache/com.example.installed/a"  # installed app's name
    make_file "${CHROME}/Code Cache/cx_code"             # Code Cache item
    make_file "${SAFARI}/cx_safari"                      # Safari item (data area)
    make_file "${SAFARI}/cx_safwl"                       # Safari item, whitelisted path
    make_file "${SAFARI}/cx_safign"                      # Safari item, user ignore rule
    make_file "${SAFARI}/cx_safbig" 200                  # Safari item, over the size guard
    make_file "${CHROME}/Cache/ahnlab_o4" 200            # order, Chrome: fails every check
    make_file "${CHROME}/Cache/cx_o3" 200                # order, Chrome: whitelisted, oversized, ignored
    make_file "${CHROME}/Cache/cx_o2" 200                # order, Chrome: oversized, ignored
    make_file "${SAFARI}/ahnlab_so4" 200                 # order, Safari: fails every check
    make_file "${SAFARI}/cx_so3" 200                     # order, Safari: whitelisted, oversized, ignored
    make_file "${SAFARI}/cx_so2" 200                     # order, Safari: oversized, ignored
    make_file "${FIREFOX}/x.default-release/cache2/ahnlab_fo4" 200 # order, Firefox: fails every check
    make_file "${FIREFOX}/x.default-release/cache2/cx_fo3" 200     # order, Firefox: whitelisted, oversized, ignored
    make_file "${FIREFOX}/x.default-release/cache2/cx_fo2" 200     # order, Firefox: oversized, ignored
    make_file "${FIREFOX}/x.default-release/cache2/cx_ff" # Firefox item
    make_file "${FIREFOX}/x.default-release/cache2/cx_ffwl"  # Firefox item, whitelisted path
    make_file "${FIREFOX}/x.default-release/cache2/cx_ffign" # Firefox item, user ignore rule
    make_file "${FIREFOX}/x.default-release/cache2/cx_ffbig" 200 # Firefox item, over the size guard
    make_old "${CACHES}"; make_old "${HOME}/Library/Containers"
    touch "${CHROME}/Cache/cx_toonew"
}

case_browser() {
    char_record_trash
    CHAR_LSOF_OPEN="${CHROME}/Cache/cx_open"
    CHAR_EXECS="${CHAR_IDLE_EXECS}
$(app_exec Firefox)"
    MAC_OPS_WHITELIST+=("${CHROME}/Cache/cx_wl" "${SAFARI}/cx_safwl" "${FIREFOX}/x.default-release/cache2/cx_ffwl" \
        "${CHROME}/Cache/ahnlab_o4" "${CHROME}/Cache/cx_o3" "${SAFARI}/ahnlab_so4" "${SAFARI}/cx_so3" \
        "${FIREFOX}/x.default-release/cache2/ahnlab_fo4" "${FIREFOX}/x.default-release/cache2/cx_fo3")
    mac_ops_browser_cleanup
}

# Same fixture with no browser running: the Firefox items are reached too
case_browser_idle() {
    char_record_trash
    MAC_OPS_WHITELIST+=("${CHROME}/Cache/cx_wl" "${SAFARI}/cx_safwl" "${FIREFOX}/x.default-release/cache2/cx_ffwl" \
        "${CHROME}/Cache/ahnlab_o4" "${CHROME}/Cache/cx_o3" "${SAFARI}/ahnlab_so4" "${SAFARI}/cx_so3" \
        "${FIREFOX}/x.default-release/cache2/ahnlab_fo4" "${FIREFOX}/x.default-release/cache2/cx_fo3")
    mac_ops_browser_cleanup
}

check_browser_reasons() {
    local m="browser (dry-run=$1)"
    assert_reason ahnlab_cx "reason: security software path" "${m}: security item reason"
    assert_reason cx_open "reason: open by a running process" "${m}: open item reason"
    assert_reason cx_big "Size guard: skipped ${CHROME}/Cache/cx_big" "${m}: oversized item reason" WARN
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Chrome/Cache/cx_big" "${m}: oversized item, no second warning (#132)"
    assert_reason cx_ign "User ignore (path)" "${m}: user-ignored item reason"
    # The ignore rules and the whitelist are checked item by item, before the clean is announced (#71)
    assert_not_contains "${CASE_OUT}" "Cleaning Chrome cache item: Cache/cx_ign" "${m}: user-ignored item is not announced as cleaned"
    assert_reason cx_wl "Protected path: ${CHROME}/Cache/cx_wl" "${m}: whitelisted Chrome item reason" WARN
    assert_reason cx_safwl "Protected path: ${SAFARI}/cx_safwl" "${m}: whitelisted Safari item reason" WARN
    assert_reason cx_safign "User ignore (path)" "${m}: user-ignored Safari item reason"
    assert_not_contains "${CASE_OUT}" "Cleaning Safari cache item: cx_safign" "${m}: user-ignored Safari item is not announced as cleaned"
    assert_reason cx_safbig "Size guard: skipped ${SAFARI}/cx_safbig" "${m}: oversized Safari item reason" WARN
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Safari/cx_safbig" "${m}: oversized Safari item, no second warning (#132)"
    assert_check_order "${m} Chrome" "${CHROME}/Cache/ahnlab_o4" "${CHROME}/Cache/cx_o3" "${CHROME}/Cache/cx_o2"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Chrome/Cache/cx_o3" "${m} Chrome: whitelisted, oversized item, no second warning"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Chrome/Cache/cx_o2" "${m} Chrome: oversized and ignored item, no second warning (#132)"
    assert_check_order "${m} Safari" "${SAFARI}/ahnlab_so4" "${SAFARI}/cx_so3" "${SAFARI}/cx_so2"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Safari/cx_so3" "${m} Safari: whitelisted, oversized item, no second warning"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Safari/cx_so2" "${m} Safari: oversized and ignored item, no second warning (#132)"
    # One WARN line per size refusal: the size guard's, for every browser (#132)
    assert_eq "$(print -r -- "${CASE_OUT}" | grep -F "[WARN]" | grep -cF -- "/cx_big ")" "1" "${m}: oversized Chrome item, one WARN line"
    assert_eq "$(print -r -- "${CASE_OUT}" | grep -F "[WARN]" | grep -cF -- "/cx_safbig ")" "1" "${m}: oversized Safari item, one WARN line"
    assert_reason Profiles "reason: Firefox is running" "${m}: running browser reason"
    assert_no_line cx_ff "${m}: running browser's item, no line"
}

print "[TEST] browser_candidates"
for mode in true false; do
    build_browser_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_browser
    assert_no_unexpected "browser (dry-run=${mode})"
    # A fresh item (cx_toonew) is kept by the age limit (#60)
    # A whitelisted or ignored item (cx_wl, cx_safwl, cx_safign) is not a candidate (#71)
    assert_set "${CASE_MOVES}" "${CHROME}/Cache/cx_plain|browser-cache|chrome
${CHROME}/Cache/com.example.installed|browser-cache|chrome
${CHROME}/Code Cache/cx_code|browser-cache|chrome
${SAFARI}/cx_safari|browser-cache|safari" "browser (dry-run=${mode}): exact candidate set"
    check_browser_reasons "${mode}"
    assert_reason cx_toonew "reason: used after" "browser (dry-run=${mode}): fresh item reason"
done

for mode in true false; do
    build_browser_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_browser_idle
    assert_no_unexpected "browser idle (dry-run=${mode})"
    assert_set "$(print -r -- "${CASE_MOVES}" | grep -F "|firefox")" "${FIREFOX}/x.default-release/cache2/cx_ff|browser-cache|firefox" "browser idle (dry-run=${mode}): exact Firefox candidate set"
    assert_reason cx_ffwl "Protected path: ${FIREFOX}/x.default-release/cache2/cx_ffwl" "browser idle (dry-run=${mode}): whitelisted Firefox item reason" WARN
    assert_reason cx_ffign "User ignore (path)" "browser idle (dry-run=${mode}): user-ignored Firefox item reason"
    assert_not_contains "${CASE_OUT}" "Cleaning Firefox cache item: x.default-release/cx_ffign" "browser idle (dry-run=${mode}): user-ignored Firefox item is not announced as cleaned"
    assert_reason cx_ffbig "Size guard: skipped ${FIREFOX}/x.default-release/cache2/cx_ffbig" "browser idle (dry-run=${mode}): oversized Firefox item reason" WARN
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Firefox/x.default-release/cx_ffbig" "browser idle (dry-run=${mode}): oversized Firefox item, no second warning (#132)"
    assert_eq "$(print -r -- "${CASE_OUT}" | grep -F "[WARN]" | grep -cF -- "/cx_ffbig ")" "1" "browser idle (dry-run=${mode}): oversized Firefox item, one WARN line (#132)"
    assert_check_order "browser idle (dry-run=${mode}) Firefox" "${FIREFOX}/x.default-release/cache2/ahnlab_fo4" \
        "${FIREFOX}/x.default-release/cache2/cx_fo3" "${FIREFOX}/x.default-release/cache2/cx_fo2"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Firefox/x.default-release/cx_fo3" "browser idle (dry-run=${mode}) Firefox: whitelisted, oversized item, no second warning"
    assert_not_contains "${CASE_OUT}" "Skipping due to size guard exceeded: Firefox/x.default-release/cx_fo2" "browser idle (dry-run=${mode}) Firefox: oversized and ignored item, no second warning (#132)"
done

print ""

# =============================================================================
# dev-cleanup, Xcode part (DerivedData, CoreSimulator, Archives)
# Age: DerivedData items are kept when anything inside is modified or read
# after the MAC_OPS_DEV_CACHE_MAX_AGE_DAYS (30) cutoff (find -newermt /
# -newerat); CoreSimulator items have the same age check (#71).
# The npm/yarn/pnpm/pip/gradle functions: tests/test-characterization-dev.zsh
# =============================================================================
DERIVED="${HOME}/Library/Developer/Xcode/DerivedData"
SIM="${HOME}/Library/Developer/CoreSimulator/Caches"
ARCHIVES="${HOME}/Library/Developer/Xcode/Archives"

build_xcode_fixture() {
    char_discard "${HOME}/Library/Developer"
    make_file "${DERIVED}/cx_plain/a"                    # old: moved
    make_file "${DERIVED}/cx_toonew/a"                   # used now
    make_file "${DERIVED}/cx_age29/a"                    # 29 days (inside 30): kept
    make_file "${DERIVED}/cx_age31/a"                    # 31 days: moved
    make_file "${DERIVED}/cx_ahnlab/a"                   # security keyword
    make_file "${DERIVED}/cx_ign/a"                      # user ignore rule
    make_file "${DERIVED}/cx_open/a"                     # held open
    make_file "${DERIVED}/cx_big/a" 200                  # over the size guard
    make_file "${DERIVED}/cx_wl/a"                       # whitelisted path
    make_file "${DERIVED}/ahnlab_o4/a" 200               # order: fails every check
    make_file "${DERIVED}/cx_o3/a" 200                   # order: whitelisted, oversized, ignored
    make_file "${DERIVED}/cx_o2/a" 200                   # order: oversized, ignored
    make_file "${SIM}/cx_simold/a"                       # old simulator cache
    make_file "${SIM}/cx_simnew/a"                       # fresh simulator cache
    make_file "${SIM}/cx_simign/a"                       # simulator cache with an ignore rule
    make_file "${SIM}/cx_simopen/a"                      # simulator cache held open
    make_file "${ARCHIVES}/2020-01-01/cx_app.xcarchive/Info.plist" # archive: reported only
    make_old "${HOME}/Library/Developer"
    touch "${DERIVED}/cx_toonew/a" "${SIM}/cx_simnew/a"
    make_age "${DERIVED}/cx_age29" 29; make_age "${DERIVED}/cx_age31" 31
}

case_xcode() {
    char_record_trash
    CHAR_LSOF_OPEN="${DERIVED}/cx_open/a
${SIM}/cx_simopen/a"
    MAC_OPS_WHITELIST+=("${DERIVED}/cx_wl" "${DERIVED}/ahnlab_o4" "${DERIVED}/cx_o3")
    _mac_ops_dev_xcode
}

case_xcode_running() {
    char_record_trash
    CHAR_EXECS="${CHAR_IDLE_EXECS}
$(app_exec Xcode)"
    _mac_ops_dev_xcode
}

check_xcode_reasons() {
    local m="xcode (dry-run=$1)"
    assert_reason cx_toonew "reason: used after" "${m}: recently used item reason"
    assert_reason cx_age29 "reason: used after" "${m}: 29-day item reason"
    assert_reason cx_ahnlab "reason: security software path" "${m}: security item reason"
    assert_reason cx_ign "User ignore (path)" "${m}: user-ignored item reason"
    assert_reason cx_open "reason: open by a running process" "${m}: open item reason"
    assert_reason cx_big "Size guard: skipped ${DERIVED}/cx_big" "${m}: oversized item reason" WARN
    assert_reason cx_wl "Protected path: ${DERIVED}/cx_wl" "${m}: whitelisted item reason" WARN
    assert_reason cx_simopen "reason: open by a running process" "${m}: open simulator item reason"
    assert_reason cx_simnew "reason: used after" "${m}: recently used simulator item reason"
    assert_reason cx_simign "User ignore (path)" "${m}: user-ignored simulator item reason"
    assert_reason Archives "Xcode Archives: 1 archives" "${m}: archives are reported"
    assert_check_order "${m}" "${DERIVED}/ahnlab_o4" "${DERIVED}/cx_o3" "${DERIVED}/cx_o2"
}

print "[TEST] dev_xcode_candidates"
for mode in true false; do
    build_xcode_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_xcode
    assert_no_unexpected "xcode (dry-run=${mode})"
    # DerivedData items pass the size guard and the whitelist (cx_big, cx_wl are not candidates);
    # CoreSimulator items have the same age limit and ignore check (cx_simnew, cx_simign are not candidates) (#71)
    assert_set "${CASE_MOVES}" "${DERIVED}/cx_plain|Xcode DerivedData cleanup|dev-cleanup
${DERIVED}/cx_age31|Xcode DerivedData cleanup|dev-cleanup
${SIM}/cx_simold|Xcode Simulator cache cleanup|dev-cleanup" "xcode (dry-run=${mode}): exact candidate set"
    check_xcode_reasons "${mode}"
done

build_xcode_fixture
char_case case_xcode_running
assert_no_unexpected "xcode running"
assert_eq "${CASE_MOVES}" "" "xcode running: nothing is a candidate"
assert_contains "${CASE_OUT}" "Xcode caches (reason: Xcode is running)" "xcode running: reason line"

print ""

# =============================================================================
# orphan-app-cleanup, driven through mac_ops_orphan_app_cleanup
# Installed apps: the real app directories are read (read-only), mdfind is
# stubbed to report the same apps plus a fixture app in ${HOME}/Applications,
# so the Spotlight cross-check passes. Fixture bundle IDs use invented vendors.
# Age: stat mtime of the entry against the GraceDays (7) cutoff epoch (kept
# when mtime >= cutoff), then find -newermt for files inside the entry.
# =============================================================================
OA_CACHES="${HOME}/Library/Caches"
OA_SUPPORT="${HOME}/Library/Application Support"
OA_PREFS="${HOME}/Library/Preferences"
OA_INSTALLED_APP="${HOME}/Applications/CxInstalled.app"
OA_REAL_APPS=$(command find /Applications /System/Applications -maxdepth 3 -name "*.app" -type d 2>/dev/null)

build_orphan_app_fixture() {
    local d
    for d in "${OA_CACHES}" "${OA_SUPPORT}" "${OA_PREFS}" "${HOME}/Applications" \
        "${HOME}/Library/Containers" "${HOME}/Library/Saved Application State"; do
        char_discard "${d}"
    done
    mkdir -p "${OA_INSTALLED_APP}/Contents"
    cat > "${OA_INSTALLED_APP}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.cxinstalled.app</string></dict></plist>
PLIST
    make_file "${OA_CACHES}/com.cxv.plain/a"             # orphan in a cache location: moved
    make_file "${OA_CACHES}/com.cxv.toonew/a"            # modified within the grace period
    make_file "${OA_CACHES}/com.cxv.age6/a"              # 6 days (inside 7): kept
    make_file "${OA_CACHES}/com.cxv.age8/a"              # 8 days: moved
    make_file "${OA_CACHES}/com.cxv.innerfresh/a"        # old entry, fresh file inside
    make_file "${OA_CACHES}/com.cxv.ahnlabx/a"           # security keyword
    make_file "${OA_CACHES}/com.cxv.ignbundle/a"         # [bundle] ignore rule
    make_file "${OA_CACHES}/com.cxv.ignpath/a"           # [path] ignore rule
    make_file "${OA_CACHES}/com.cxv.openitem/a"          # held open
    make_file "${OA_CACHES}/com.cxv.big/a" 200           # over the size guard
    make_file "${OA_CACHES}/com.cxv.wl/a"                # whitelisted path
    make_file "${OA_CACHES}/org.cxinstalled.app.helper/a" # installed app's helper ID
    make_file "${OA_CACHES}/org.cxinstalled.other/a"     # same vendor as an installed app
    make_file "${OA_CACHES}/com.cxrun.app/a"             # running app
    make_file "${OA_CACHES}/com.google.cxthing/a"        # safelisted vendor
    make_file "${OA_CACHES}/com.apple.cxthing/a"         # Apple data
    make_file "${OA_CACHES}/group.com.cxv.shared/a"      # group container name
    make_file "${OA_CACHES}/CxPlainName/a"               # not a bundle ID
    make_file "${OA_SUPPORT}/com.cxv.dataplain/a"        # orphan in a data location
    make_file "${OA_SUPPORT}/JetBrains/a"                # not a bundle ID (the historical failure)
    make_file "${OA_SUPPORT}/Naver/a"                    # not a bundle ID
    make_file "${OA_PREFS}/com.cxv.pref.plist"           # orphan preference file
    mkdir -p "${OA_CACHES}"
    ln -s "${OA_CACHES}/com.cxv.plain" "${OA_CACHES}/com.cxv.link"   # symbolic link
    make_old "${OA_CACHES}"; make_old "${OA_SUPPORT}"; make_old "${OA_PREFS}"
    touch "${OA_CACHES}/com.cxv.toonew/a" "${OA_CACHES}/com.cxv.toonew"
    touch "${OA_CACHES}/com.cxv.innerfresh/a"
    make_age "${OA_CACHES}/com.cxv.age6" 6; make_age "${OA_CACHES}/com.cxv.age8" 8
}

oa_common_stubs() {
    char_record_trash
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; print -r -- "${OA_REAL_APPS}"; print -r -- "${OA_INSTALLED_APP}"; return 0 }
    mdutil() { print -r -- "mdutil $*" >> "${CALLS}"; print -- "/:"; print -- "	Indexing enabled. "; return 0 }
    CHAR_LSOF_OPEN="${OA_CACHES}/com.cxv.openitem/a"
    CHAR_BUNDLES="com.cxrun.app"
    MAC_OPS_WHITELIST+=("${OA_CACHES}/com.cxv.wl")
}
case_orphan_app_report() { oa_common_stubs; MAC_OPS_ORPHAN_APP_DATA_ACTION=report; mac_ops_orphan_app_cleanup }
case_orphan_app_trash()  { oa_common_stubs; MAC_OPS_ORPHAN_APP_DATA_ACTION=trash;  mac_ops_orphan_app_cleanup }

OA_CACHE_SET="${OA_CACHES}/com.cxv.plain|orphan-app-data|orphan-app-cleanup
${OA_CACHES}/com.cxv.age8|orphan-app-data|orphan-app-cleanup
${OA_CACHES}/com.cxv.openitem|orphan-app-data|orphan-app-cleanup"

# The installed-app collection logs the real machine's apps (DEBUG): only the
# scan output, from the first scan line on, is searched for reason lines
oa_scope_output() { CASE_OUT=$(print -r -- "${CASE_OUT}" | sed -n '/Orphan data scan: /,$p') }

check_orphan_app_reasons() {
    local m="orphan-app (dry-run=$1)"
    assert_reason com.cxv.toonew "Recently modified, skipped" "${m}: fresh entry reason"
    assert_reason com.cxv.age6 "Recently modified, skipped" "${m}: 6-day entry reason"
    assert_reason com.cxv.innerfresh "Recently modified file inside" "${m}: fresh file inside reason"
    assert_reason com.cxv.ahnlabx "Security software keyword protected" "${m}: security entry reason"
    assert_reason com.cxv.ignbundle "User ignore (bundle)" "${m}: [bundle] ignored entry reason"
    assert_reason com.cxv.ignpath "User ignore (path)" "${m}: [path] ignored entry reason"
    assert_reason com.cxv.big "Size guard: skipped ${OA_CACHES}/com.cxv.big" "${m}: oversized entry reason" WARN
    assert_reason com.cxv.big "Orphan app data found: com.cxv.big" "${m}: oversized entry is announced as an orphan"
    assert_reason com.cxv.wl "Protected path: ${OA_CACHES}/com.cxv.wl" "${m}: whitelisted entry reason" WARN
    assert_reason org.cxinstalled.other "Same vendor as an installed app" "${m}: same-vendor entry reason"
    assert_reason com.cxrun.app "Running app data protected" "${m}: running app entry reason"
    assert_reason com.google.cxthing "Safelist protected" "${m}: safelisted entry reason"
    assert_reason com.cxv.link "Symbolic link, skipped" "${m}: symbolic link reason"
    assert_no_line org.cxinstalled.app.helper "${m}: installed helper ID, no line"
    assert_no_line com.apple.cxthing "${m}: Apple entry, no line"
    assert_no_line group.com.cxv.shared "${m}: group container entry, no line"
    assert_no_line CxPlainName "${m}: non-bundle name in Caches, no line"
    assert_no_line JetBrains "${m}: JetBrains in Application Support, no line"
    assert_no_line Naver "${m}: Naver in Application Support, no line"
}

print "[TEST] orphan_app_candidates"
for mode in true false; do
    build_orphan_app_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_orphan_app_report
    assert_no_unexpected "orphan-app report (dry-run=${mode})"
    # com.cxv.openitem is in the set: the module leaves the open-file check to
    # mac_ops_trash_move, which this suite replaces with a recorder. The real
    # move refuses it, and refuses everything when lsof fails
    # (test-characterization-counters.zsh, orphan_app_counters) (#89)
    assert_set "${CASE_MOVES}" "${OA_CACHE_SET}" "orphan-app DataAction=report (dry-run=${mode}): exact candidate set"
    oa_scope_output
    assert_reason com.cxv.dataplain "reported, not moved" "orphan-app report (dry-run=${mode}): data orphan is reported"
    assert_reason com.cxv.pref.plist "reported, not moved" "orphan-app report (dry-run=${mode}): preference orphan is reported"
done

for mode in true false; do
    build_orphan_app_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_orphan_app_trash
    assert_no_unexpected "orphan-app trash (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "${OA_CACHE_SET}
${OA_SUPPORT}/com.cxv.dataplain|orphan-app-data|orphan-app-cleanup
${OA_PREFS}/com.cxv.pref.plist|orphan-app-preference|orphan-app-cleanup" "orphan-app DataAction=trash (dry-run=${mode}): exact candidate set"
    oa_scope_output
    check_orphan_app_reasons "${mode}"
done

print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
