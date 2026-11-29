#!/bin/zsh
# =============================================================================
# mac-ops #131: the file modules fail closed when the user ignore check
# (mac_ops_ignore_check_path, lib/core/ignore.zsh) is not loaded
#
# Each file module meets a fixture of plain items that it moves. With the
# helper loaded (the control) they are handed to the trash; with it unset
# nothing is, and the log names every refused item with the reason. Before
# #131 the missing helper returned 127, which read as "not ignored", and the
# items moved.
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

print "=== mac-ops #131: user ignore check unavailable ==="
print ""

UNAVAILABLE="User ignore check unavailable (lib/core/ignore.zsh not loaded), skipped: "
typeset -gi IGNORE_UNSET=0

# First call of every case, after char_case has loaded the ignore rules
case_prologue() {
    char_record_trash
    CHAR_BUNDLES="com.example.running"
    (( IGNORE_UNSET )) && unfunction mac_ops_ignore_check_path
    return 0
}

# Run <case> in both modes with the helper loaded, then without it.
# <paths>: newline list of the paths the module moves with the helper loaded;
# without it each is refused with the reason, and nothing moves.
# Usage: check_module <label> <case> <build function> <paths>
check_module() {
    local m="$1" fn="$2" build="$3" paths="$4" mode p
    for mode in true false; do
        "${build}"
        IGNORE_UNSET=0
        MAC_OPS_DRY_RUN=${mode} char_case "${fn}"
        assert_no_unexpected "${m} (dry-run=${mode}) helper loaded"
        assert_set "$(print -r -- "${CASE_MOVES}" | cut -d'|' -f1)" "${paths}" "${m} (dry-run=${mode}) helper loaded: control, the items move"
        assert_not_contains "${CASE_OUT}" "User ignore check unavailable" "${m} (dry-run=${mode}) helper loaded: no unavailable line"

        "${build}"
        IGNORE_UNSET=1
        MAC_OPS_DRY_RUN=${mode} char_case "${fn}"
        assert_no_unexpected "${m} (dry-run=${mode}) helper unset"
        assert_eq "${CASE_MOVES}" "" "${m} (dry-run=${mode}) helper unset: nothing moves"
        for p in "${(@f)paths}"; do
            assert_contains "${CASE_OUT}" "[WARN] ${UNAVAILABLE}${p}" "${m} (dry-run=${mode}) helper unset: reason logged for ${p:t}"
        done
    done
    IGNORE_UNSET=0
}

# =============================================================================
# The guard: every profile with an ignore check refuses, REPLY is the reason
# =============================================================================
print "[TEST] guard_profiles"
make_file "${TEST_TMPDIR}/guard/cx_item"
make_old "${TEST_TMPDIR}/guard"
CHAR_BUNDLES="com.example.running"
_cutoff=$(_mac_ops_fc_cutoff_time 30)
for _profile in log tmp tmp-top cache-dir cache-file browser dev; do
    _out=$( unfunction mac_ops_ignore_check_path
            mac_ops_item_may_move "${_profile}" "${TEST_TMPDIR}/guard/cx_item" "${_cutoff}" >/dev/null 2>&1
            print -r -- "$?:${REPLY}" )
    assert_eq "${_out}" "1:user ignore check unavailable" "profile ${_profile}, helper unset: refuses with the reason"
    _out=$( mac_ops_ignore_load >/dev/null 2>&1
            mac_ops_item_may_move "${_profile}" "${TEST_TMPDIR}/guard/cx_item" "${_cutoff}" >/dev/null 2>&1
            print -r -- "$?:${REPLY}" )
    assert_eq "${_out}" "0:" "profile ${_profile}, helper loaded: may move"
done
unset _profile _out _cutoff
print ""

# =============================================================================
# log-cleanup
# =============================================================================
LOGS="${HOME}/Library/Logs"
DIAG="${LOGS}/DiagnosticReports"
build_log() {
    char_discard "${LOGS}"
    make_file "${LOGS}/App/cx_plain.log"
    make_file "${DIAG}/cx_diagold.crash"
    make_old "${LOGS}"
}
case_log() { case_prologue; mac_ops_log_cleanup }
print "[TEST] log_cleanup"
check_module log case_log build_log "${LOGS}/App/cx_plain.log
${DIAG}/cx_diagold.crash"
print ""

# =============================================================================
# tmp-cleanup: a top-level file (profile tmp-top), a file below a top-level
# item (profile tmp), a var-folders file
# =============================================================================
TMPR="${MAC_OPS_TMP_DIR}"
VFU="${MAC_OPS_VAR_FOLDERS_DIR}/ab/cd"
build_tmp() {
    char_discard "${TMPR}"; char_discard "${MAC_OPS_VAR_FOLDERS_DIR}"
    make_file "${TMPR}/cx_plain.tmp"
    make_file "${TMPR}/cxdir_plain/cx_inner.tmp"
    make_file "${VFU}/T/cx_vfplain.tmp"
    make_old "${TMPR}"; make_old "${MAC_OPS_VAR_FOLDERS_DIR}"
}
case_tmp() { case_prologue; mac_ops_tmp_cleanup }
print "[TEST] tmp_cleanup"
check_module tmp case_tmp build_tmp "${TMPR}/cx_plain.tmp
${TMPR}/cxdir_plain/cx_inner.tmp
${VFU}/T/cx_vfplain.tmp"
print ""

# =============================================================================
# cache-cleanup: a bundle directory (profile cache-dir) and a top-level file
# (profile cache-file)
# =============================================================================
CACHES="${HOME}/Library/Caches"
build_cache() {
    char_discard "${CACHES}"
    make_file "${CACHES}/cx_plain/a"
    make_file "${CACHES}/cx_topfile"
    make_old "${CACHES}"
}
case_cache() {
    case_prologue
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }
    mac_ops_cache_cleanup
}
print "[TEST] cache_cleanup"
check_module cache case_cache build_cache "${CACHES}/cx_plain
${CACHES}/cx_topfile"
print ""

# =============================================================================
# browser-cleanup: Safari, Chrome and Firefox (no browser running)
# =============================================================================
CHROME="${CACHES}/Google/Chrome/Default"
SAFARI="${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches"
FIREFOX="${CACHES}/Firefox/Profiles"
build_browser() {
    char_discard "${CACHES}"; char_discard "${HOME}/Library/Containers"
    make_file "${CHROME}/Cache/cx_plain"
    make_file "${SAFARI}/cx_safari"
    make_file "${FIREFOX}/x.default-release/cache2/cx_ff"
    make_old "${CACHES}"; make_old "${HOME}/Library/Containers"
}
case_browser() { case_prologue; mac_ops_browser_cleanup }
print "[TEST] browser_cleanup"
check_module browser case_browser build_browser "${CHROME}/Cache/cx_plain
${SAFARI}/cx_safari
${FIREFOX}/x.default-release/cache2/cx_ff"
print ""

# =============================================================================
# dev-cleanup: Xcode DerivedData and simulator caches, the package managers
# (gradle has its own loop) and CocoaPods, through mac_ops_dev_cleanup
# =============================================================================
DERIVED="${HOME}/Library/Developer/Xcode/DerivedData"
SIM="${HOME}/Library/Developer/CoreSimulator/Caches"
PODS="${CACHES}/CocoaPods"
DEV_DIRS=("${HOME}/.npm/_cacache" "${HOME}/.yarn/cache" "${HOME}/.pnpm-store" \
    "${HOME}/.cache/pip" "${HOME}/.gradle/caches")
build_dev() {
    local d
    char_discard "${HOME}/Library/Developer"; char_discard "${CACHES}"
    for d in "${DEV_DIRS[@]}"; do
        char_discard "${d}"
        make_file "${d}/cx_old/a"
        make_old "${d}"
    done
    make_file "${DERIVED}/cx_old/a"
    make_file "${SIM}/cx_simold/a"
    make_file "${PODS}/cx_old/a"
    make_old "${HOME}/Library/Developer"; make_old "${CACHES}"
}
case_dev() { case_prologue; mac_ops_dev_cleanup }
DEV_PATHS="${DERIVED}/cx_old
${SIM}/cx_simold
${PODS}/cx_old"
for _d in "${DEV_DIRS[@]}"; do DEV_PATHS+=$'\n'"${_d}/cx_old"; done
unset _d
print "[TEST] dev_cleanup"
check_module dev case_dev build_dev "${DEV_PATHS}"
print ""

# =============================================================================
# orphan-app-cleanup (calls the ignore helpers itself): an orphan cache entry
# and, with the data action trash, an orphan data entry
# =============================================================================
OA_SUPPORT="${HOME}/Library/Application Support"
OA_REAL_APPS=$(command find /Applications /System/Applications -maxdepth 3 -name "*.app" -type d 2>/dev/null)
build_orphan_app() {
    char_discard "${CACHES}"; char_discard "${OA_SUPPORT}"
    make_file "${CACHES}/com.cxv.plain/a"
    make_file "${OA_SUPPORT}/com.cxv.dataplain/a"
    make_old "${CACHES}"; make_old "${OA_SUPPORT}"
}
case_orphan_app() {
    case_prologue
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; print -r -- "${OA_REAL_APPS}"; return 0 }
    mdutil() { print -r -- "mdutil $*" >> "${CALLS}"; print -- "/:"; print -- "	Indexing enabled. "; return 0 }
    MAC_OPS_ORPHAN_APP_DATA_ACTION=trash
    mac_ops_orphan_app_cleanup
}
print "[TEST] orphan_app_cleanup"
check_module orphan-app case_orphan_app build_orphan_app "${CACHES}/com.cxv.plain
${OA_SUPPORT}/com.cxv.dataplain"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
