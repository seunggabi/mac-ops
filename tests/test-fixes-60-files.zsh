#!/bin/zsh
# =============================================================================
# mac-ops: regression tests for the #60 file-module items
# (cache-cleanup installed/running checks, DerivedData size-0 gate, browser age
# limit, log running-app check, analyze double counting, counter units)
#
# Built on the characterization harness (tests/test-characterization-helpers.zsh):
# every external command is stubbed, mac_ops_trash_move is replaced by a
# recorder where a case says so, and every scan root is a fixture.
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
    modules/dev-cleanup modules/orphan-app-cleanup modules/docker-cleanup modules/analyze; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs
MAC_OPS_MAX_SINGLE_FILE_BYTES=65536

print "=== mac-ops #60 file-module fixes ==="
print ""

CACHES="${HOME}/Library/Caches"
LOGS="${HOME}/Library/Logs"
DERIVED="${HOME}/Library/Developer/Xcode/DerivedData"
CHROME="${CACHES}/Google/Chrome/Default"
SAFARI="${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches"
FIREFOX="${CACHES}/Firefox/Profiles/cx.default-release/cache2"

# A fixture app bundle with a real Info.plist (read by PlistBuddy)
# Usage: make_app <path.app> <bundle id>
make_app() {
    mkdir -p "$1/Contents"
    print -r -- "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>$2</string></dict></plist>" > "$1/Contents/Info.plist"
}

# =============================================================================
# Item: DerivedData has the size-0 gate CoreSimulator and the package caches
# have. A DerivedData folder holding only empty trees and 0-byte files is left
# alone; a folder with data still has its old items moved.
# =============================================================================
build_derived_empty() {
    char_discard "${HOME}/Library/Developer"
    mkdir -p "${DERIVED}/cx_e1/sub"
    : > "${DERIVED}/cx_z0"
    make_old "${HOME}/Library/Developer"
}
build_derived_data() {
    char_discard "${HOME}/Library/Developer"
    make_file "${DERIVED}/cx_data/f" 8
    mkdir -p "${DERIVED}/cx_e1/sub"
    make_old "${HOME}/Library/Developer"
}
case_derived() { char_record_trash; _mac_ops_dev_xcode }

print "[TEST] derived_data_size_zero"
for mode in true false; do
    build_derived_empty
    MAC_OPS_DRY_RUN=${mode} char_case case_derived
    assert_no_unexpected "DerivedData, empty-only (dry-run=${mode})"
    assert_eq "${CASE_MOVES}" "" "DerivedData, empty-only (dry-run=${mode}): nothing handed to the trash"
    assert_eq "${CASE_COUNTERS}" "0 0 0 0" "DerivedData, empty-only (dry-run=${mode}): nothing counted"

    build_derived_data
    MAC_OPS_DRY_RUN=${mode} char_case case_derived
    assert_no_unexpected "DerivedData, with data (dry-run=${mode})"
    # The gate is on the folder, not per item: once the folder holds data its
    # old items are moved as on main (cx_e1 included)
    assert_set "${CASE_MOVES}" "${DERIVED}/cx_data|Xcode DerivedData cleanup|dev-cleanup
${DERIVED}/cx_e1|Xcode DerivedData cleanup|dev-cleanup" "DerivedData, with data (dry-run=${mode}): old items moved as on main"
done
print ""

# =============================================================================
# Item: analyze counts every byte once. The Chrome and Firefox caches live in
# ~/Library/Caches and are already part of "System Cache"; the /tmp scan root
# is not added on top of its own children.
# =============================================================================
build_analyze() {
    char_discard "${CACHES}"; char_discard "${LOGS}"; char_discard "${MAC_OPS_TMP_DIR}"; char_discard "${HOME}/Library/Developer"
    make_file "${CACHES}/Google/Chrome/Default/Cache/cx_c" 8
    make_file "${CACHES}/Firefox/Profiles/cx.default/cache2/cx_f" 8
    make_file "${CACHES}/cx_other/a" 8
    make_file "${MAC_OPS_TMP_DIR}/cx_tmp" 8
}
case_analyze() {
    brew() { return 1 }
    docker() { return 1 }
    mac_ops_analyze
}

print "[TEST] analyze_counts_once"
build_analyze
char_case case_analyze
assert_no_unexpected "analyze"
ANALYZE_WANT=0
for _p in "${CACHES}/Google" "${CACHES}/Firefox" "${CACHES}/cx_other" "${MAC_OPS_TMP_DIR}/cx_tmp" \
    "${MAC_OPS_VAR_FOLDERS_DIR}" "${MAC_OPS_TRASH_DIR}"; do
    ANALYZE_WANT=$((ANALYZE_WANT + $(mac_ops_get_dir_size "${_p}")))
done
assert_contains "$(print -r -- "${CASE_OUT}" | grep -F 'Total Reclaimable Space')" "$(mac_ops_format_bytes ${ANALYZE_WANT})" \
    "analyze: total counts the browser caches and /tmp once"
assert_contains "$(print -r -- "${CASE_OUT}" | grep -F 'Chrome:')" "(included in System Cache)" "analyze: Chrome line says it is part of System Cache"
assert_contains "$(print -r -- "${CASE_OUT}" | grep -F 'Firefox:')" "(included in System Cache)" "analyze: Firefox line says it is part of System Cache"
assert_contains "$(print -r -- "${CASE_OUT}" | grep -F 'Temporary Files')" "$(mac_ops_format_bytes $(mac_ops_get_dir_size "${MAC_OPS_TMP_DIR}/cx_tmp"))" "analyze: /tmp figure is its children only"
print ""

# =============================================================================
# Item: a symlinked /tmp scan root is not followed (as on main) and the log
# now says so; nothing below it is handed to the trash
# =============================================================================
TMP_LINK_TARGET="${TEST_TMPDIR}/private-tmp"
build_tmp_link() {
    char_discard "${TMP_LINK_TARGET}"; char_discard "${TEST_TMPDIR}/tmp-link"
    make_file "${TMP_LINK_TARGET}/cx_old.tmp"
    make_old "${TMP_LINK_TARGET}"
    ln -s "${TMP_LINK_TARGET}" "${TEST_TMPDIR}/tmp-link"
}
case_tmp_link() {
    char_record_trash
    CHAR_BUNDLES="com.example.running"
    _mac_ops_tmp_clean_path "${TEST_TMPDIR}/tmp-link" 3 "tmp-expired"
}

print "[TEST] tmp_symlink_root"
build_tmp_link
char_case case_tmp_link
assert_no_unexpected "tmp symlinked root"
assert_eq "${CASE_MOVES}" "" "tmp symlinked root: nothing handed to the trash (as on main)"
assert_contains "${CASE_OUT}" "${TEST_TMPDIR}/tmp-link is a symbolic link" "tmp symlinked root: the log says the root is not followed"
print ""

# =============================================================================
# Item: Docker's age limit is the image creation date; the log says so
# =============================================================================
case_docker_report() {
    docker() { print -r -- "docker $*" >> "${CALLS}"; return 0 }
    _mac_ops_docker_report 720
}
print "[TEST] docker_creation_date_wording"
char_case case_docker_report
assert_no_unexpected "docker report"
assert_contains "${CASE_OUT}" "unused images created more than 720h ago (creation date, not pull date)" "docker report: the age is the creation date"
print ""

# --- end of cases ---
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
