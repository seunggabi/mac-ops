#!/bin/zsh
# =============================================================================
# mac-ops: #114 cache-cleanup moves JetBrains Toolbox installer DMGs
#   ~/Library/Caches/JetBrains stays protected as a whole, with one narrow
#   exception: Toolbox/download/*.dmg that are regular files (not symbolic
#   links), not held open and not modified within RecentDays (7) move to the
#   trash through the cache-file profile. Toolbox/backup, the IDE cache
#   folders, the download journal and every non-.dmg file stay.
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
    modules/tmp-cleanup modules/cache-cleanup modules/orphan-app-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs
MAC_OPS_MAX_SINGLE_FILE_BYTES=65536

print "=== mac-ops #114 JetBrains Toolbox installer DMGs ==="
print ""

CACHES="${HOME}/Library/Caches"
JB="${CACHES}/JetBrains"
TBDL="${JB}/Toolbox/download"
ELSEWHERE="${HOME}/Elsewhere"

# A fixture's ctime is the real time it was built and cannot be set back, so
# the cases run with the pinned clock (CHAR_NOW, "date +%s") 10 days after the
# build; make_age ages are relative to that clock. The ctime case resets it.
REAL_NOW="${CHAR_NOW}"
LATER_NOW=$((REAL_NOW + 10 * 86400))
CHAR_NOW="${LATER_NOW}"

# Age: a DMG moves when now - max(mtime, ctime) >= RecentDays * 86400
# (7 days); the fixtures sit a full day clear of it on both sides
build_toolbox_fixture() {
    char_discard "${CACHES}"; char_discard "${ELSEWHERE}"
    make_file "${TBDL}/cx_old.dmg"                       # old installer DMG: moved
    make_file "${TBDL}/cx_age8.dmg"                      # 8 days (>= RecentDays 7): moved
    make_file "${TBDL}/cx_age6.dmg"                      # 6 days (< 7): kept, recently downloaded
    make_file "${TBDL}/cx_new.dmg"                       # fresh: kept
    make_file "${TBDL}/cx_open.dmg"                      # held open (download or install running)
    make_file "${TBDL}/cx_big.dmg" 200                   # over the size guard
    make_file "${TBDL}/cx space.dmg"                     # name with a space: moved
    make_file "${TBDL}/cx_a[1].dmg"                      # name with glob characters: moved
    make_file "${TBDL}/cx_UPPER.DMG"                     # upper-case extension: not a .dmg, kept
    make_file "${TBDL}/download.journal"                 # Toolbox download journal: not a .dmg
    make_file "${TBDL}/cx_notes.txt"                     # not a .dmg
    make_file "${TBDL}/cx_part.dmg.part"                 # partial download: not a .dmg
    make_file "${TBDL}/cx_dir.dmg/inner"                 # a directory named .dmg: not a regular file
    make_file "${TBDL}/sub/cx_nested.dmg"                # below download/: not scanned
    make_file "${ELSEWHERE}/cx_target.dmg"               # target of the symbolic link below
    make_file "${JB}/Toolbox/backup/IntelliJIdea-2026.2/cx_backup.dmg"  # rollback build
    make_file "${JB}/Toolbox/backup/IntelliJIdea-2026.2/Contents/Info.plist"
    make_file "${JB}/IntelliJIdea2026.3/index/cx_index.dat"            # IDE cache folder
    make_file "${JB}/cx_top.dmg"                         # .dmg directly under JetBrains: protected
    make_old "${CACHES}"; make_old "${ELSEWHERE}"
    ln -s "${ELSEWHERE}/cx_target.dmg" "${TBDL}/cx_link.dmg"           # symbolic link to an old DMG
    make_age "${TBDL}/cx_age8.dmg" 8
    make_age "${TBDL}/cx_age6.dmg" 6
    make_age "${TBDL}/cx_new.dmg" 0
}

case_toolbox() {
    char_record_trash
    CHAR_LSOF_OPEN="${TBDL}/cx_open.dmg"
    CHAR_BUNDLES="com.example.running"
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }
    mac_ops_cache_cleanup
}

# Everything that must stay where it is
KEPT=("${TBDL}/cx_UPPER.DMG" "${TBDL}/cx_age6.dmg" "${TBDL}/cx_new.dmg" "${TBDL}/cx_open.dmg" "${TBDL}/cx_big.dmg"
    "${TBDL}/download.journal" "${TBDL}/cx_notes.txt" "${TBDL}/cx_part.dmg.part"
    "${TBDL}/cx_dir.dmg/inner" "${TBDL}/sub/cx_nested.dmg" "${TBDL}/cx_link.dmg"
    "${ELSEWHERE}/cx_target.dmg" "${JB}/Toolbox/backup/IntelliJIdea-2026.2/cx_backup.dmg"
    "${JB}/Toolbox/backup/IntelliJIdea-2026.2/Contents/Info.plist"
    "${JB}/IntelliJIdea2026.3/index/cx_index.dat" "${JB}/cx_top.dmg")

check_kept() {
    local m="$1" p
    for p in "${KEPT[@]}"; do
        assert_not_contains "${CASE_OUT}" "Will move to trash: ${p} " "${m}: ${p#${CACHES}/} is not listed"
        if [[ -e "${p}" || -L "${p}" ]]; then
            _char_pass "${m}: ${p#${CACHES}/} still exists"
        else
            _char_fail "${m}: ${p#${CACHES}/} still exists"
        fi
    done
}

print "[TEST] toolbox_dmg_candidates"
for mode in true false; do
    m="toolbox (dry-run=${mode})"
    build_toolbox_fixture
    MAC_OPS_DRY_RUN=${mode} char_case case_toolbox
    assert_no_unexpected "${m}"
    assert_set "${CASE_MOVES}" "${TBDL}/cx space.dmg|toolbox-installer-dmg|cache-cleanup
${TBDL}/cx_a[1].dmg|toolbox-installer-dmg|cache-cleanup
${TBDL}/cx_age8.dmg|toolbox-installer-dmg|cache-cleanup
${TBDL}/cx_old.dmg|toolbox-installer-dmg|cache-cleanup" "${m}: exact candidate set (old .dmg files directly in download/)"
    assert_eq "${CASE_COUNTERS%% *}" "4" "${m}: four items counted"
    assert_reason JetBrains "reason: not a disposable cache" "${m}: JetBrains itself is still protected"
    assert_reason cx_age6.dmg "Recently downloaded Toolbox installer protected" "${m}: 6-day DMG reason"
    assert_reason cx_new.dmg "Recently downloaded Toolbox installer protected" "${m}: fresh DMG reason"
    assert_reason cx_open.dmg "reason: open by a running process" "${m}: open DMG reason"
    assert_reason cx_big.dmg "Size guard: skipped ${TBDL}/cx_big.dmg" "${m}: oversized DMG reason" WARN
    assert_reason cx_old.dmg "Toolbox installer cleanup" "${m}: moved DMG is announced"
    assert_no_line cx_link.dmg "${m}: symbolic link to a DMG, no line"
    assert_no_line cx_backup.dmg "${m}: DMG in Toolbox/backup, no line"
    assert_no_line cx_nested.dmg "${m}: DMG below download/, no line"
    assert_no_line cx_top.dmg "${m}: DMG directly under JetBrains, no line"
    check_kept "${m}"
done
print ""

# Dry-run with the real mac_ops_trash_move: the DMG is listed, nothing moves
print "[TEST] toolbox_dmg_dry_run_listing"
case_toolbox_dry_real() {
    CHAR_LSOF_OPEN="${TBDL}/cx_open.dmg"
    CHAR_BUNDLES="com.example.running"
    mdfind() { print -r -- "mdfind $*" >> "${CALLS}"; return 0 }
    mac_ops_cache_cleanup
}
build_toolbox_fixture
MAC_OPS_DRY_RUN=true char_case case_toolbox_dry_real
m="toolbox dry-run, real trash move"
assert_no_unexpected "${m}"
assert_contains "${CASE_OUT}" "[DRY_RUN] Will move to trash: ${TBDL}/cx_old.dmg (reason: toolbox-installer-dmg)" "${m}: old DMG is listed"
assert_contains "${CASE_OUT}" "[DRY_RUN] Will move to trash: ${TBDL}/cx_age8.dmg (reason: toolbox-installer-dmg)" "${m}: 8-day DMG is listed"
[[ -f "${TBDL}/cx_old.dmg" && -f "${TBDL}/cx_age8.dmg" ]] && _char_pass "${m}: listed DMGs are not moved" || _char_fail "${m}: listed DMGs are not moved"
check_kept "${m}"
print ""

# A download that just finished keeps the server's old mtime, but its ctime
# is fresh: the newer of the two decides, so it is kept (real clock here)
print "[TEST] toolbox_dmg_fresh_ctime"
m="toolbox, old mtime and fresh ctime"
CHAR_NOW="${REAL_NOW}"
char_discard "${CACHES}"; char_discard "${ELSEWHERE}"
make_file "${TBDL}/cx_justdone.dmg"
make_old "${CACHES}"                                     # mtime 2020, ctime now
char_case case_toolbox
assert_no_unexpected "${m}"
assert_eq "${CASE_MOVES}" "" "${m}: nothing is moved"
assert_reason cx_justdone.dmg "Recently downloaded Toolbox installer protected" "${m}: kept as recently downloaded"
# The same file, 10 days later by the pinned clock, moves
CHAR_NOW="${LATER_NOW}"
char_case case_toolbox
assert_set "${CASE_MOVES}" "${TBDL}/cx_justdone.dmg|toolbox-installer-dmg|cache-cleanup" "${m}: moves once the ctime is older than RecentDays"
print ""

# A symbolic link anywhere on the way to download/ disables the exception
print "[TEST] toolbox_dmg_symlinked_dirs"
for link in download Toolbox; do
    m="toolbox, ${link} is a symbolic link"
    char_discard "${CACHES}"; char_discard "${ELSEWHERE}"
    make_file "${ELSEWHERE}/Toolbox/download/cx_via_link.dmg"
    make_file "${JB}/cx_keep"
    make_old "${ELSEWHERE}"
    if [[ "${link}" == "download" ]]; then
        mkdir -p "${JB}/Toolbox"
        ln -s "${ELSEWHERE}/Toolbox/download" "${TBDL}"
    else
        ln -s "${ELSEWHERE}/Toolbox" "${JB}/Toolbox"
    fi
    make_old "${CACHES}"
    char_case case_toolbox
    assert_no_unexpected "${m}"
    assert_eq "${CASE_MOVES}" "" "${m}: nothing is moved"
    assert_no_line cx_via_link.dmg "${m}: DMG behind the link, no line"
done
print ""

# --- end of cases ---
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
