#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): run counters of every module
# MAC_OPS_CLEANED_COUNT, MAC_OPS_CLEANED_BYTES, MAC_OPS_KILLED_COUNT and
# MAC_OPS_DATA_MOVED_COUNT after one run over a small fixture, in dry-run and
# in real mode, with the real mac_ops_trash_move moving into the fixture
# trash. Process modules (zombie, orphan-killer): test-characterization-process.zsh.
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
for _lib in core/config core/logger core/lock core/trash core/safety core/ignore core/disk \
    utils/format utils/security-keywords utils/running \
    modules/tmp-cleanup modules/log-cleanup modules/cache-cleanup modules/browser-cleanup \
    modules/dev-cleanup modules/orphan-app-cleanup modules/brew-cleanup modules/docker-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs
MAC_OPS_MAX_SINGLE_FILE_BYTES=65536

print "=== mac-ops characterization: run counters ==="
print ""

# "cleaned bytes killed data" for each mode
# Usage: assert_counters <label> <expected dry> <expected real> ; uses DRY_COUNTERS / REAL_COUNTERS
assert_counters() {
    assert_eq "${DRY_COUNTERS}" "$2" "$1: counters in dry-run (cleaned bytes killed data)"
    assert_eq "${REAL_COUNTERS}" "$3" "$1: counters in real mode (cleaned bytes killed data)"
}

# In the fixture trash after a real run
in_trash() { [[ -e "${MAC_OPS_TRASH_DIR}${1}" ]] && print yes || print no }

# Run builder + case in dry-run, then rebuild and run in real mode
# Usage: run_both <builder> <case>
run_both() {
    "$1"; MAC_OPS_DRY_RUN=true char_case "$2"
    DRY_COUNTERS="${CASE_COUNTERS}"; DRY_RC="${CASE_RC}:${CASE_UNEXPECTED}"
    "$1"; MAC_OPS_DRY_RUN=false char_case "$2"
    REAL_COUNTERS="${CASE_COUNTERS}"; REAL_RC="${CASE_RC}:${CASE_UNEXPECTED}"
    assert_eq "${DRY_RC}|${REAL_RC}" "0:|0:" "$2: no unexpected external call in either mode"
}

# =============================================================================
# Self-test of the filesystem stubs: an argument outside the fixture is
# refused (recorded as unexpected, nothing done); inside the fixture it acts
# =============================================================================
OUTSIDE="/tmp/mac-ops-char-selftest-${RANDOM}${RANDOM}"
case_stub_selftest() {
    local d="${TEST_TMPDIR}/selftest"
    mkdir -p "${d}/sub"; print x > "${d}/a"
    zf_mv "${d}/a" "${OUTSIDE}";        print "zf_mv out rc=$?"
    mv "${d}/a" "${OUTSIDE}";           print "mv out rc=$?"
    cp "${d}/a" "${OUTSIDE}";           print "cp out rc=$?"
    rm "${OUTSIDE}";                    print "rm out rc=$?"
    rmdir "${OUTSIDE}";                 print "rmdir out rc=$?"
    zf_rm "${d}/a";                     print "zf_rm rc=$?"
    zf_mv "${d}/a" "${d}/b";            print "zf_mv in rc=$? $([[ -f ${d}/b ]] && print moved)"
    cp "${d}/b" "${d}/c";               print "cp in rc=$? $([[ -f ${d}/c ]] && print copied)"
    rmdir "${d}/sub";                   print "rmdir in rc=$? $([[ -d ${d}/sub ]] || print removed)"
}

print "[TEST] stub_selftest"
char_case case_stub_selftest
for n in zf_mv mv cp rm rmdir; do
    assert_contains "${CASE_OUT}" "${n} out rc=1" "stub ${n}: an out-of-fixture argument is refused"
    assert_contains "${CASE_UNEXPECTED}" "${n} " "stub ${n}: the refusal is recorded as unexpected"
done
assert_contains "${CASE_OUT}" "zf_rm rc=1" "stub zf_rm: refused by default"
assert_contains "${CASE_OUT}" "zf_mv in rc=0 moved" "stub zf_mv: acts inside the fixture"
assert_contains "${CASE_OUT}" "cp in rc=0 copied" "stub cp: acts inside the fixture"
assert_contains "${CASE_OUT}" "rmdir in rc=0 removed" "stub rmdir: acts inside the fixture"
assert_eq "$([[ -e "${OUTSIDE}" ]] && print exists || print absent)" "absent" "stubs: nothing was created outside the fixture"
print ""

# =============================================================================
# log-cleanup: 1 per moved file, bytes of each file
# =============================================================================
LOGS="${HOME}/Library/Logs"
build_log() {
    char_discard "${LOGS}"
    make_file "${LOGS}/App/cx_a.log"; make_file "${LOGS}/App/cx_b.log" 8; make_file "${LOGS}/App/cx_open.log"
    make_old "${LOGS}"
    LOG_BYTES=$(char_du_bytes "${LOGS}/App/cx_a.log" "${LOGS}/App/cx_b.log")
}
# A running-app list is seeded: log-cleanup protects every item without one (#60)
case_log() { CHAR_LSOF_OPEN="${LOGS}/App/cx_open.log"; CHAR_BUNDLES="com.example.running"; mac_ops_log_cleanup }

print "[TEST] log_counters"
run_both build_log case_log
assert_counters "log" "2 ${LOG_BYTES} 0 0" "2 ${LOG_BYTES} 0 0"
assert_eq "$(in_trash "${LOGS}/App/cx_b.log")$(in_trash "${LOGS}/App/cx_open.log")" "yesno" "log: real run moved the old log, not the open one"
assert_contains "${CASE_CALLS}" "zf_mv -- ${LOGS}/App/cx_b.log ${MAC_OPS_TRASH_DIR}${LOGS}/App/cx_b.log" "log: the real move went through the guarded zf_mv stub"
print ""

# =============================================================================
# tmp-cleanup: 1 per moved file; a CrashReporter file is a data-area move
# =============================================================================
TMPR="${MAC_OPS_TMP_DIR}"
CRASH="${HOME}/Library/Application Support/CrashReporter"
build_tmp() {
    char_discard "${TMPR}"; char_discard "${CRASH}"
    make_file "${TMPR}/cx_a.tmp"; make_file "${TMPR}/cxdir/cx_b.tmp" 8; make_file "${CRASH}/cx_crash.plist"
    make_old "${TMPR}"; make_old "${CRASH}"
    TMP_BYTES=$(char_du_bytes "${TMPR}/cx_a.tmp" "${TMPR}/cxdir/cx_b.tmp" "${CRASH}/cx_crash.plist")
}
case_tmp() { CHAR_BUNDLES="com.example.running"; mac_ops_tmp_cleanup }

print "[TEST] tmp_counters"
run_both build_tmp case_tmp
assert_counters "tmp" "3 ${TMP_BYTES} 0 1" "3 ${TMP_BYTES} 0 1"
assert_eq "$(in_trash "${CRASH}/cx_crash.plist")" "yes" "tmp: real run moved the crash report"
print ""

# =============================================================================
# cache-cleanup: a moved directory counts the files inside it
# =============================================================================
CACHES="${HOME}/Library/Caches"
build_cache() {
    char_discard "${CACHES}"
    make_file "${CACHES}/cx_three/a"; make_file "${CACHES}/cx_three/b"; make_file "${CACHES}/cx_three/sub/c" 8
    make_file "${CACHES}/cx_one/a"
    make_file "${CACHES}/cx_topfile"
    make_old "${CACHES}"
    CACHE_BYTES=$(char_du_bytes "${CACHES}/cx_three" "${CACHES}/cx_one" "${CACHES}/cx_topfile")
}
# The cache module also asks Spotlight for installed apps (#60): no answer here
case_cache() { CHAR_BUNDLES="com.example.running"; mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }; mac_ops_cache_cleanup }

print "[TEST] cache_counters"
run_both build_cache case_cache
# One item per moved directory or file (#60; was the file count of a directory)
assert_counters "cache" "3 ${CACHE_BYTES} 0 0" "3 ${CACHE_BYTES} 0 0"
assert_eq "$(in_trash "${CACHES}/cx_three")" "yes" "cache: real run moved the directory"
print ""

# =============================================================================
# browser-cleanup: 1 per item; Safari's cache is inside Library/Containers (data area)
# =============================================================================
CHROME="${CACHES}/Google/Chrome/Default"
SAFARI="${HOME}/Library/Containers/com.apple.Safari/Data/Library/Caches"
build_browser() {
    char_discard "${CACHES}"; char_discard "${HOME}/Library/Containers"
    make_file "${CHROME}/Cache/cx_a"; make_file "${CHROME}/Code Cache/cx_b" 8; make_file "${SAFARI}/cx_s"
    make_old "${CACHES}"; make_old "${HOME}/Library/Containers"   # past the browser age limit (#60)
    BROWSER_BYTES=$(char_du_bytes "${CHROME}/Cache/cx_a" "${CHROME}/Code Cache/cx_b" "${SAFARI}/cx_s")
}
case_browser() { mac_ops_browser_cleanup }

print "[TEST] browser_counters"
run_both build_browser case_browser
assert_counters "browser" "3 ${BROWSER_BYTES} 0 1" "3 ${BROWSER_BYTES} 0 1"
assert_eq "$(in_trash "${SAFARI}/cx_s")" "yes" "browser: real run moved the Safari item"
print ""

# =============================================================================
# dev-cleanup, Xcode: +1 per moved item, in dry-run too (#60); CoreSimulator
# counts only the items it moved (#71)
# =============================================================================
DERIVED="${HOME}/Library/Developer/Xcode/DerivedData"
SIM="${HOME}/Library/Developer/CoreSimulator/Caches"
build_xcode() {
    char_discard "${HOME}/Library/Developer"
    make_file "${DERIVED}/cx_a/f"; make_file "${DERIVED}/cx_b/f" 8
    make_file "${SIM}/cx_s/f"; make_file "${SIM}/cx_held/f" 16
    make_old "${HOME}/Library/Developer"
    DERIVED_BYTES=$(char_du_bytes "${DERIVED}/cx_a" "${DERIVED}/cx_b")
    SIM_BYTES=$(char_du_bytes "${SIM}/cx_s")
}
case_xcode() { CHAR_LSOF_OPEN="${SIM}/cx_held/f"; _mac_ops_dev_xcode }

print "[TEST] dev_xcode_counters"
run_both build_xcode case_xcode
# 1 per moved item in both modes (#60); CoreSimulator counts cx_s, not cx_held which stays (#71)
assert_counters "dev xcode" "3 $((DERIVED_BYTES + SIM_BYTES)) 0 0" "3 $((DERIVED_BYTES + SIM_BYTES)) 0 0"
assert_eq "$(in_trash "${SIM}/cx_s")$(in_trash "${SIM}/cx_held")" "yesno" "dev xcode: the open simulator item stays"

build_sim_only_held() {
    char_discard "${HOME}/Library/Developer"
    make_file "${SIM}/cx_held/f" 16
    make_old "${HOME}/Library/Developer"
}
run_both build_sim_only_held case_xcode
# Nothing moved, nothing counted (#71)
assert_counters "dev xcode, only an open simulator item" "0 0 0 0" "0 0 0 0"
assert_eq "$(in_trash "${SIM}/cx_held")" "no" "dev xcode: nothing was moved"

# CoreSimulator Caches holding only an empty tree and a 0-byte file, both
# old: the folder's size is 0, so the block is skipped, nothing is handed to
# the trash and nothing is counted (#71)
build_sim_only_empty() {
    char_discard "${HOME}/Library/Developer"
    mkdir -p "${SIM}/cx_e1/sub"
    : > "${SIM}/cx_z0"
    make_old "${HOME}/Library/Developer"
}
for mode in true false; do
    build_sim_only_empty
    MAC_OPS_DRY_RUN=${mode} char_case case_xcode
    assert_eq "${CASE_RC}:${CASE_UNEXPECTED}" "0:" "dev xcode, empty-only Caches (dry-run=${mode}): no unexpected external call"
    assert_not_contains "${CASE_OUT}" "Will move to trash: ${SIM}/" "dev xcode, empty-only Caches (dry-run=${mode}): nothing is handed to the trash"
    assert_eq "${CASE_COUNTERS}" "0 0 0 0" "dev xcode, empty-only Caches (dry-run=${mode}): counters"
    assert_eq "$([[ -d "${SIM}/cx_e1/sub" && -f "${SIM}/cx_z0" ]] && print yes || print no)$(in_trash "${SIM}/cx_e1")$(in_trash "${SIM}/cx_z0")" "yesnono" "dev xcode, empty-only Caches (dry-run=${mode}): both items stay in place"
done
print ""

# =============================================================================
# dev-cleanup, npm with the real trash: dry-run reaches mac_ops_trash_move
# item by item (#71) and must leave every item in place; real mode moves the
# old item and counts it once
# =============================================================================
NPM_CACHE="${HOME}/.npm/_cacache"
build_npm() {
    char_discard "${HOME}/.npm"
    make_file "${NPM_CACHE}/cx_old/f" 8
    make_old "${NPM_CACHE}"
    NPM_BYTES=$(char_du_bytes "${NPM_CACHE}/cx_old")
}
case_npm() { _mac_ops_dev_npm }

print "[TEST] dev_npm_counters"
build_npm
MAC_OPS_DRY_RUN=true char_case case_npm
assert_eq "${CASE_RC}:${CASE_UNEXPECTED}" "0:" "dev npm dry-run: no unexpected external call"
assert_contains "${CASE_OUT}" "[DRY_RUN] Will move to trash: ${NPM_CACHE}/cx_old " "dev npm dry-run: the item is reported"
assert_eq "$([[ -e "${NPM_CACHE}/cx_old/f" ]] && print yes || print no)$(in_trash "${NPM_CACHE}/cx_old")" "yesno" "dev npm dry-run: the item stays in place, nothing in the trash"
run_both build_npm case_npm
assert_counters "dev npm" "1 ${NPM_BYTES} 0 0" "1 ${NPM_BYTES} 0 0"
assert_eq "$(in_trash "${NPM_CACHE}/cx_old")" "yes" "dev npm: real run moved the item"
print ""

# =============================================================================
# orphan-app-cleanup: 1 per moved entry; Application Support is a data area;
# the real trash move refuses an open entry, so it is not counted, and refuses
# every entry when the open-file list is unavailable (#89)
# =============================================================================
OA_CACHES="${HOME}/Library/Caches"
OA_SUPPORT="${HOME}/Library/Application Support"
OA_INSTALLED_APP="${HOME}/Applications/CxInstalled.app"
OA_REAL_APPS=$(command find /Applications /System/Applications -maxdepth 3 -name "*.app" -type d 2>/dev/null)
build_orphan_app() {
    char_discard "${OA_CACHES}"; char_discard "${OA_SUPPORT}"; char_discard "${HOME}/Applications"
    mkdir -p "${OA_INSTALLED_APP}/Contents"
    print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.cxinstalled.app</string></dict></plist>' > "${OA_INSTALLED_APP}/Contents/Info.plist"
    make_file "${OA_CACHES}/com.cxv.plain/a" 8
    make_file "${OA_CACHES}/com.cxv.openitem/a"
    make_file "${OA_SUPPORT}/com.cxv.data/a"
    make_old "${OA_CACHES}"; make_old "${OA_SUPPORT}"
    OA_BYTES=$(char_du_bytes "${OA_CACHES}/com.cxv.plain" "${OA_SUPPORT}/com.cxv.data")
}
case_orphan_app() {
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; print -r -- "${OA_REAL_APPS}"; print -r -- "${OA_INSTALLED_APP}"; return 0 }
    mdutil() { print -r -- "mdutil $*" >> "${CALLS}"; print -- "/:"; print -- "	Indexing enabled. "; return 0 }
    CHAR_BUNDLES="com.cxrun.app"
    CHAR_LSOF_OPEN="${OA_CACHES}/com.cxv.openitem/a"
    MAC_OPS_ORPHAN_APP_DATA_ACTION=trash
    mac_ops_orphan_app_cleanup
}

print "[TEST] orphan_app_counters"
run_both build_orphan_app case_orphan_app
assert_counters "orphan-app" "2 ${OA_BYTES} 0 1" "2 ${OA_BYTES} 0 1"
assert_eq "$(in_trash "${OA_SUPPORT}/com.cxv.data")$(in_trash "${OA_CACHES}/com.cxv.openitem")" "yesno" "orphan-app: data entry moved, open entry refused by the trash move"
assert_eq "$([[ -e "${OA_CACHES}/com.cxv.openitem/a" ]] && print yes || print no)" "yes" "orphan-app: open entry left in place"
assert_contains "${CASE_OUT}" "[WARN] Not moved, a running process has it open: ${OA_CACHES}/com.cxv.openitem" "orphan-app: open entry refusal is logged"

# No open-file list (lsof fails): the trash move refuses every entry
case_orphan_app_no_lsof() { CHAR_LSOF_FAIL=1; case_orphan_app }
run_both build_orphan_app case_orphan_app_no_lsof
assert_counters "orphan-app, lsof failing" "0 0 0 0" "0 0 0 0"
assert_eq "$(ls -d "${OA_CACHES}/com.cxv.plain/a" "${OA_SUPPORT}/com.cxv.data/a" "${OA_CACHES}/com.cxv.openitem/a" 2>/dev/null | wc -l | tr -d ' ')" "3" "orphan-app, lsof failing: every entry left in place"
assert_contains "${CASE_OUT}" "Not moved, cannot tell whether a running process has it open" "orphan-app, lsof failing: refusal is logged"
print ""

# =============================================================================
# brew-cleanup: dry-run counts nothing; real mode counts "Removing:" lines and
# the cache shrinkage
# =============================================================================
BREW_PREFIX="${TEST_TMPDIR}/brew"
build_brew() {
    char_discard "${BREW_PREFIX}"
    mkdir -p "${BREW_PREFIX}/Cellar" "${BREW_PREFIX}/opt"
    make_file "${BREW_PREFIX}/cache/old-bottle.tar.gz" 64
    make_file "${BREW_PREFIX}/cache/keep" 4
    BREW_BEFORE=$(char_du_bytes "${BREW_PREFIX}/cache")
}
case_brew() {
    brew() {
        print -r -- "brew $*" >> "${CALLS}"
        case "$*" in
            --cache) print -r -- "${BREW_PREFIX}/cache" ;;
            --prefix) print -r -- "${BREW_PREFIX}" ;;
            "cleanup --dry-run") print -r -- "Would remove: ${BREW_PREFIX}/cache/old-bottle.tar.gz" ;;
            "cleanup --prune=7")
                : > "${BREW_PREFIX}/cache/old-bottle.tar.gz"
                print -r -- "Removing: ${BREW_PREFIX}/cache/old-bottle.tar.gz... (64KB)"
                print -r -- "Removing: ${BREW_PREFIX}/Cellar/node/20.0.0... (12 files)" ;;
            *) char_unexpected brew "$@"; return 1 ;;
        esac
        return 0
    }
    mac_ops_brew_cleanup
}

print "[TEST] brew_counters"
run_both build_brew case_brew
BREW_AFTER=$(char_du_bytes "${BREW_PREFIX}/cache")
assert_counters "brew" "0 0 0 0" "2 $((BREW_BEFORE - BREW_AFTER)) 0 0"
assert_eq "$(( BREW_BEFORE > BREW_AFTER ))" "1" "brew: the fixture cache shrank in the real run"
assert_contains "${CASE_CALLS}" "brew cleanup --prune=7" "brew: real mode runs brew cleanup --prune=7"
print ""

# =============================================================================
# docker-cleanup: report mode counts nothing; a real prune adds the parsed
# "Total reclaimed space" of both prunes and 1 to CLEANED_COUNT
# =============================================================================
docker_stub() {
    docker() {
        print -r -- "docker $*" >> "${CALLS}"
        case "$1" in
            info) return 0 ;;
            system) print "TYPE TOTAL ACTIVE SIZE RECLAIMABLE"; print "Build Cache 3 0 1GB 1GB" ;;
            ps|inspect) ;;
            image|builder) [[ "$*" == *prune* ]] && print "Total reclaimed space: 1.5GB" ;;
            *) char_unexpected docker "$@"; return 1 ;;
        esac
        return 0
    }
}
case_docker_prune()  { docker_stub; MAC_OPS_DOCKER_ACTION=prune;  mac_ops_docker_cleanup }
case_docker_report() { docker_stub; MAC_OPS_DOCKER_ACTION=report; mac_ops_docker_cleanup }
build_none() { : }

print "[TEST] docker_counters"
run_both build_none case_docker_report
assert_counters "docker report" "0 0 0 0" "0 0 0 0"
run_both build_none case_docker_prune
# 1.5GB from each prune = 2 * 1610612736 bytes; one count for the whole prune
assert_counters "docker prune" "0 0 0 0" "1 3221225472 0 0"
assert_contains "${CASE_CALLS}" "docker image prune -a --filter until=720h -f" "docker: real mode ran the image prune"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
