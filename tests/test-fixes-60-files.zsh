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
export MAC_OPS_AERIALS_SYSTEM_DIR="${TEST_TMPDIR}/aerials-system"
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
    # Aerial videos in both locations: reported, never part of the total (#117)
    char_discard "${MAC_OPS_AERIALS_SYSTEM_DIR}"
    make_file "${HOME}/Library/Application Support/com.apple.wallpaper/aerials/videos/cx_a.mov" 8
    make_file "${MAC_OPS_AERIALS_SYSTEM_DIR}/4KSDR240FPS/cx_a.mov" 8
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
assert_contains "${CASE_OUT}" "Aerial Videos (not reclaimable by mac-ops" "analyze: Aerial videos are reported (#117)"
assert_contains "${CASE_OUT}" "${MAC_OPS_AERIALS_SYSTEM_DIR}: " "analyze: the older system location is listed (#117)"
assert_contains "${CASE_OUT}" "possibly as APFS clones" "analyze: both locations come with the clone caveat (#117)"
assert_contains "$(print -r -- "${CASE_OUT}" | grep -F 'Temporary Files')" "$(mac_ops_format_bytes $(mac_ops_get_dir_size "${MAC_OPS_TMP_DIR}/cx_tmp"))" "analyze: /tmp figure is its children only"
assert_not_contains "${CASE_OUT}" "JetBrains" "analyze: no JetBrains section without JetBrains caches (#115)"
print ""

# =============================================================================
# Item: analyze reports JetBrains rollback copies (Toolbox/backup and IDE cache
# folders older than one of the same product) and moves nothing. They are in
# ~/Library/Caches, so the total counts them once, through System Cache (#115)
# =============================================================================
JB="${CACHES}/JetBrains"
build_analyze_jetbrains() {
    build_analyze
    make_file "${JB}/Toolbox/backup/IU-253.28294.334/cx_b" 8
    make_file "${JB}/Toolbox/backup/PY-253.28294.336/cx_b" 8
    make_file "${JB}/IntelliJIdea2025.3/cx_i" 8
    make_file "${JB}/IntelliJIdea2026.3/cx_i" 8
    make_file "${JB}/PyCharm2026.3/cx_p" 8
    # Numeric compare: 2025.10 is newer than 2025.9
    make_file "${JB}/WebStorm2025.9/cx_w" 8
    make_file "${JB}/WebStorm2025.10/cx_w" 8
}
case_analyze_jetbrains() { char_record_trash; case_analyze }
jb_line() { print -r -- "${CASE_OUT}" | grep -F -- "$1" }

print "[TEST] analyze_jetbrains_rollback"
build_analyze_jetbrains
char_case case_analyze_jetbrains
assert_no_unexpected "analyze jetbrains"
assert_eq "${CASE_MOVES}" "" "analyze jetbrains: nothing handed to the trash"
assert_contains "${CASE_OUT}" "JetBrains Rollback Copies (not reclaimable by mac-ops):" "analyze jetbrains: section header"
assert_contains "$(jb_line 'Toolbox/backup:')" "$(mac_ops_format_bytes $(mac_ops_get_dir_size "${JB}/Toolbox/backup")) (builds: IU-253.28294.334, PY-253.28294.336) (included in System Cache)" \
    "analyze jetbrains: Toolbox/backup size and build names"
assert_contains "$(jb_line 'IntelliJIdea2025.3:')" "$(mac_ops_format_bytes $(mac_ops_get_dir_size "${JB}/IntelliJIdea2025.3")) (older than IntelliJIdea2026.3) (included in System Cache)" \
    "analyze jetbrains: older IntelliJ cache listed with its size"
assert_contains "$(jb_line 'WebStorm2025.9:')" "(older than WebStorm2025.10)" "analyze jetbrains: versions compared numerically"
assert_eq "$(jb_line 'WebStorm2025.10:')" "" "analyze jetbrains: the newest WebStorm is not listed"
assert_eq "$(jb_line 'IntelliJIdea2026.3:')" "" "analyze jetbrains: the newest IntelliJ is not listed"
assert_eq "$(jb_line 'PyCharm2026.3')" "" "analyze jetbrains: a product with one version is not listed"
assert_contains "${CASE_OUT}" "Removing them ends rollback to that version (a perpetual licence may cover only the older one); mac-ops keeps them" \
    "analyze jetbrains: rollback note"
JB_WANT=0
for _p in "${CACHES}/Google" "${CACHES}/Firefox" "${CACHES}/cx_other" "${JB}" "${MAC_OPS_TMP_DIR}/cx_tmp" \
    "${MAC_OPS_VAR_FOLDERS_DIR}" "${MAC_OPS_TRASH_DIR}"; do
    JB_WANT=$((JB_WANT + $(mac_ops_get_dir_size "${_p}")))
done
assert_contains "$(jb_line 'Total Reclaimable Space')" "$(mac_ops_format_bytes ${JB_WANT})" \
    "analyze jetbrains: total counts the JetBrains caches once (System Cache only)"

# Folder names are data, never code: a name with a command substitution or
# with "]" is not evaluated as math (no command runs, nothing on stderr)
JB_PWN="${TEST_TMPDIR}/jb-pwn"
mkdir -p "${JB_PWN}"
make_file "${JB}/a\$(touch PWNED)2025.1/cx_x" 8
make_file "${JB}/a\$(touch PWNED)2026.1/cx_x" 8
make_file "${JB}/b]x2025.1/cx_x" 8
make_file "${JB}/b]x2026.1/cx_x" 8
JB_REPORT_BEFORE="$(jb_line 'Toolbox/backup:')
$(jb_line 'IntelliJIdea2025.3:')
$(jb_line 'WebStorm2025.9:')"
case_analyze_jetbrains_pwn() { cd "${JB_PWN}" || return 1; case_analyze_jetbrains }
char_case case_analyze_jetbrains_pwn
assert_no_unexpected "analyze jetbrains, hostile names"
assert_eq "$(command find "${TEST_TMPDIR}" -name PWNED 2>/dev/null)" "" "analyze jetbrains, hostile names: no command ran (no PWNED file)"
assert_not_contains "${CASE_OUT}" "bad math" "analyze jetbrains, hostile names: no math error"
# stderr to a file: with MULTIOS a pipe after >/dev/null would also get stdout
(cd "${JB_PWN}" && _mac_ops_analyze_jetbrains) >/dev/null 2>"${TEST_TMPDIR}/jb.err"
JB_ERR=$(grep -v '\[DEBUG\]' "${TEST_TMPDIR}/jb.err")
assert_eq "${JB_ERR}" "" "analyze jetbrains, hostile names: nothing on stderr"
assert_eq "$(command find "${TEST_TMPDIR}" -name PWNED 2>/dev/null)" "" "analyze jetbrains, hostile names: still no PWNED file after a direct call"
assert_contains "$(jb_line 'a$(touch PWNED)2025.1:')" "(older than a\$(touch PWNED)2026.1)" "analyze jetbrains, hostile names: listed literally"
assert_contains "$(jb_line 'b]x2025.1:')" "(older than b]x2026.1)" "analyze jetbrains, \"]\" in a name: listed literally"
assert_eq "$(jb_line 'Toolbox/backup:')
$(jb_line 'IntelliJIdea2025.3:')
$(jb_line 'WebStorm2025.9:')" "${JB_REPORT_BEFORE}" "analyze jetbrains, hostile names: the rest of the report is unchanged"
assert_eq "$(jb_line 'PyCharm2026.3')" "" "analyze jetbrains, hostile names: PyCharm2026.3 still not listed"

# Only a single-version product and an empty backup: nothing to report
char_discard "${JB}"
make_file "${JB}/PyCharm2026.3/cx_p" 8
mkdir -p "${JB}/Toolbox/backup"
char_case case_analyze_jetbrains
assert_not_contains "${CASE_OUT}" "JetBrains" "analyze jetbrains: nothing printed when nothing to report"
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

# =============================================================================
# Item: browser caches have an age limit (MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS,
# default 30, the cache module's MaxAgeDays): an item with anything inside modified or read within the limit
# is kept. A value that is not a whole number >= 1 falls back to 30.
# =============================================================================
build_browser_age() {
    char_discard "${CACHES}"; char_discard "${HOME}/Library/Containers"
    make_file "${CHROME}/Cache/cx_old"
    make_file "${CHROME}/Cache/cx_age29"
    make_file "${CHROME}/Cache/cx_age31"
    make_file "${CHROME}/Cache/cx_dir/old"; make_file "${CHROME}/Cache/cx_dir/fresh"
    make_file "${SAFARI}/cx_sfresh"; make_file "${SAFARI}/cx_sold"
    make_file "${FIREFOX}/cx_ffresh"; make_file "${FIREFOX}/cx_fold"
    make_old "${CACHES}"; make_old "${HOME}/Library/Containers"
    make_age "${CHROME}/Cache/cx_age29" 29; make_age "${CHROME}/Cache/cx_age31" 31
    touch "${CHROME}/Cache/cx_dir/fresh" "${SAFARI}/cx_sfresh" "${FIREFOX}/cx_ffresh"
}
case_browser_age() { char_record_trash; mac_ops_browser_cleanup }
BROWSER_AGE_SET="${CHROME}/Cache/cx_old|browser-cache|chrome
${CHROME}/Cache/cx_age31|browser-cache|chrome
${SAFARI}/cx_sold|browser-cache|safari
${FIREFOX}/cx_fold|browser-cache|firefox"

print "[TEST] browser_age_limit"
for mode in true false; do
    build_browser_age
    MAC_OPS_DRY_RUN=${mode} char_case case_browser_age
    assert_no_unexpected "browser age (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "${BROWSER_AGE_SET}" "browser age (dry-run=${mode}): only items unused for 30 days move"
    assert_reason cx_age29 "reason: used after" "browser age (dry-run=${mode}): 29-day item kept"
    assert_reason cx_dir "reason: used after" "browser age (dry-run=${mode}): fresh file inside keeps the item"
done
for bad in 0 abc -3 ""; do
    build_browser_age
    MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS="${bad}" char_case case_browser_age
    assert_set "${CASE_MOVES}" "${BROWSER_AGE_SET}" "browser age '${bad}': falls back to 30 days"
done
build_browser_age
MAC_OPS_BROWSER_CACHE_MAX_AGE_DAYS=60 char_case case_browser_age
assert_set "${CASE_MOVES}" "${CHROME}/Cache/cx_old|browser-cache|chrome
${SAFARI}/cx_sold|browser-cache|safari
${FIREFOX}/cx_fold|browser-cache|firefox" "browser age 60: the 31-day item is kept too"
# No cutoff (helper missing): every item is kept
case_browser_nocutoff() { char_record_trash; _mac_ops_browser_cutoff() { return 0 }; mac_ops_browser_cleanup }
build_browser_age
char_case case_browser_nocutoff
assert_eq "${CASE_MOVES}" "" "browser age: no cutoff, nothing handed to the trash"
print ""

# =============================================================================
# Item: log cleanup skips the logs of a running app (folder name, or a file
# name up to its first "." or "_"), and every log when the running-app list
# cannot be built
# =============================================================================
DIAG="${LOGS}/DiagnosticReports"
build_log_run() {
    char_discard "${LOGS}"
    make_file "${LOGS}/CxIdle/a.log"
    make_file "${LOGS}/CxRunner/a.log"                    # app name of a running .app
    make_file "${LOGS}/com.cxrun.app/a.log"               # running bundle ID
    make_file "${LOGS}/com.cxrun.app.helper/a.log"        # sub-identifier of it
    make_file "${LOGS}/COM.CXRUN.APP.UPPER/a.log"         # case differs
    make_file "${LOGS}/cxrunner.log"                      # top-level file, stem = app name
    make_file "${LOGS}/cxidle.log"
    make_file "${DIAG}/CxRunner_2020-01-01-000000_host.crash"
    make_file "${DIAG}/CxIdle_2020-01-01-000000_host.crash"
    make_old "${LOGS}"
}
case_log_run() {
    char_record_trash
    CHAR_BUNDLES="com.cxrun.app"
    CHAR_EXECS="${CHAR_IDLE_EXECS}
$(app_exec CxRunner)"
    mac_ops_log_cleanup
}
case_log_nolist() { char_record_trash; CHAR_LSAPPINFO_RC=1; mac_ops_log_cleanup }

print "[TEST] log_running_app"
for mode in true false; do
    build_log_run
    MAC_OPS_DRY_RUN=${mode} char_case case_log_run
    assert_no_unexpected "log running app (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "${LOGS}/CxIdle/a.log|log-expired|log-cleanup
${LOGS}/cxidle.log|log-expired|log-cleanup
${DIAG}/CxIdle_2020-01-01-000000_host.crash|diagnostic-report-expired|log-cleanup" "log running app (dry-run=${mode}): only idle apps' logs move"
    assert_reason CxRunner "reason: owning app is running: CxRunner" "log running app (dry-run=${mode}): app-name folder reason"
    assert_reason com.cxrun.app.helper "reason: owning app is running" "log running app (dry-run=${mode}): sub-identifier reason"
    # The running-app list is built once per run, not once per log folder
    assert_eq "$(print -r -- "${CASE_CALLS}" | grep -c '^lsappinfo list')" "1" "log running app (dry-run=${mode}): lsappinfo is asked once"
done
build_log_run
char_case case_log_nolist
assert_eq "${CASE_MOVES}" "" "log, running-app list unavailable: nothing handed to the trash"
assert_contains "${CASE_OUT}" "reason: running-app list unavailable" "log, running-app list unavailable: reason logged"
print ""

# =============================================================================
# Item: cache-cleanup uses the shared installed-app collector
# (_mac_ops_collect_installed_bundles: Spotlight, Caskroom, launchd labels,
# nested bundles) on top of its own app-directory scan, matches sub-identifiers
# and vendors, and uses the shared running-app check (_mac_ops_fc_app_running:
# case-insensitive, sub-identifiers, vendors, app names). Every change only
# protects more; the expected moved set below is the subset of main's that a
# fixture differential (main vs branch) produced.
# =============================================================================
CACHE_NAMES=(org.cxa.plain SomeTool org.cxmd.app org.cxmd.app.helper org.cxinst.installed
    org.cxinst.installed.helper org.cxinst.other org.cxnesthelper.agent org.cxlaunch.agent
    org.cxlaunch.other org.cxlink.app com.cxrun.app com.cxrun.app.helper com.cxrun.other
    CxRunName cxrunname.data Org.CxInst.Upper org.cxinstalledx net.cxb.plain cx.single
    org.cxmdnotinstalled)
build_cache_installed() {
    local n
    char_discard "${CACHES}"; char_discard "${HOME}/Applications"; char_discard "${HOME}/Other"
    char_discard "${HOME}/Elsewhere"; char_discard "${HOME}/Library/LaunchAgents"
    for n in "${CACHE_NAMES[@]}"; do make_file "${CACHES}/${n}/a"; done
    make_app "${HOME}/Applications/CxInst.app" org.cxinst.installed
    make_app "${HOME}/Other/CxMd.app" org.cxmd.app                       # Spotlight only
    make_app "${HOME}/Applications/CxNest.app" org.cxnest.main
    make_app "${HOME}/Applications/CxNest.app/Contents/Library/LoginItems/CxNestHelper.app" org.cxnesthelper.agent
    make_app "${HOME}/Elsewhere/CxLink.app" org.cxlink.app
    ln -s "${HOME}/Elsewhere/CxLink.app" "${HOME}/Applications/CxLink.app"  # symlinked app
    mkdir -p "${HOME}/Library/LaunchAgents"
    print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>org.cxlaunch.agent</string></dict></plist>' > "${HOME}/Library/LaunchAgents/org.cxlaunch.agent.plist"
    make_old "${CACHES}"
}
case_cache_installed() {
    char_record_trash
    CHAR_BUNDLES="com.cxrun.app"
    CHAR_EXECS="${CHAR_IDLE_EXECS}
$(app_exec CxRunName)"
    CHAR_DEFAULTS[${HOME}/Applications/CxInst.app]="org.cxinst.installed"
    CHAR_DEFAULTS[${HOME}/Applications/CxLink.app]="org.cxlink.app"
    CHAR_DEFAULTS[${HOME}/Applications/CxNest.app]="org.cxnest.main"
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; print -r -- "${HOME}/Other/CxMd.app"; return 0 }
    mac_ops_cache_cleanup
}
CACHE_KEEP_MOVING="SomeTool cx.single cxrunname.data net.cxb.plain org.cxa.plain org.cxinstalledx org.cxmdnotinstalled"
cache_expected_set() {
    local n
    for n in ${=CACHE_KEEP_MOVING}; do print -r -- "${CACHES}/${n}|cache-expired|cache-cleanup"; done
}

print "[TEST] cache_installed_running_shared"
for mode in true false; do
    build_cache_installed
    MAC_OPS_DRY_RUN=${mode} char_case case_cache_installed
    assert_no_unexpected "cache shared checks (dry-run=${mode})"
    assert_set "${CASE_MOVES}" "$(cache_expected_set)" "cache shared checks (dry-run=${mode}): only caches of apps neither installed nor running move"
    m="cache shared checks (dry-run=${mode})"
    assert_reason org.cxmd.app "Installed app cache protected" "${m}: Spotlight-only app"
    assert_reason org.cxmd.app.helper "Installed app cache protected" "${m}: sub-identifier of an installed app"
    assert_reason org.cxinst.other "Installed app cache protected" "${m}: same vendor as an installed app"
    assert_reason Org.CxInst.Upper "Installed app cache protected" "${m}: case-insensitive"
    assert_reason org.cxnesthelper.agent "Installed app cache protected" "${m}: bundle nested in an installed app"
    assert_reason org.cxlaunch.agent "Installed app cache protected" "${m}: launchd label"
    assert_reason org.cxlink.app "Installed app cache protected" "${m}: symlinked app (app-directory scan, as on main)"
    assert_reason org.cxinst.installed "Installed app cache protected" "${m}: installed app (as on main)"
    assert_reason com.cxrun.app.helper "Running app cache protected" "${m}: sub-identifier of a running app"
    assert_reason com.cxrun.other "Running app cache protected" "${m}: same vendor as a running app"
    assert_reason CxRunName "Running app cache protected" "${m}: running app name"
done

# Without orphan-app-cleanup loaded the app-directory scan alone decides:
# exactly main's installed set, the running check is still the shared one
case_cache_no_collector() { unfunction _mac_ops_collect_installed_bundles; case_cache_installed }
build_cache_installed
char_case case_cache_no_collector
assert_no_unexpected "cache, collector not loaded"
CACHE_KEEP_MOVING="${CACHE_KEEP_MOVING} org.cxmd.app org.cxmd.app.helper org.cxnesthelper.agent org.cxlaunch.agent org.cxlaunch.other"
assert_set "${CASE_MOVES}" "$(cache_expected_set)" "cache, collector not loaded: main's installed set, shared running check"
assert_contains "${CASE_OUT}" "shared installed-app collector not loaded" "cache, collector not loaded: logged"
print ""

# --- end of cases ---
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
