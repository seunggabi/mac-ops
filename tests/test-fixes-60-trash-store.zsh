#!/bin/zsh
# =============================================================================
# mac-ops: trash store follow-ups from #60
# 1. A copy whose source cannot be removed is not reported as moved.
# 2. A move made after the run ended carries no run tag.
# 3. restore --run counts items held by quarantined records truthfully.
# 4. A quarantined record is warned about once (persisted), status counts it.
# 5. An unwritable open-files cache is named as the cause of a refused move.
# 6. A long gap since the previous purge pass postpones a mass purge once.
# 7. Trash sizes use the shared formatter.
# Everything runs in a mktemp -d fixture: HOME and every MAC_OPS_* root are
# inside it, checked before anything is sourced. The clock is pinned where the
# code calls "date +%s"; osascript is never called (mac_ops_notify is a stub).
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
export MAC_OPS_VERBOSE=false
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=false
export MAC_OPS_TRASH_RETENTION_HOURS=72
export MAC_OPS_TRASH_SKIP_OPEN_DIRS=false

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

# --- Test framework ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0
assert_eq() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (expected: '$2', got: '$1')"
    fi
}
assert_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output does not contain: '$2')"
        print -r -- "$1" | sed 's/^/        | /' | head -20
    fi
}
assert_not_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" != *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output contains: '$2')"
    fi
}

# --- Module loading ---
source "${MAC_OPS_ROOT}/lib/core/config.zsh"
source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"
source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
source "${MAC_OPS_ROOT}/lib/core/disk.zsh"
source "${MAC_OPS_ROOT}/lib/utils/format.zsh"
mac_ops_init_dirs

# Never reach the real notification centre
osascript() { return 0; }
NOTIFY_LOG="${TEST_TMPDIR}/notify.log"
: > "${NOTIFY_LOG}"
mac_ops_notify() { print -r -- "$1|$2" >> "${NOTIFY_LOG}"; }

# Pinned clock: "date +%s" returns FAKE_NOW when set, everything else is real
FAKE_NOW=""
date() {
    if [[ -n "${FAKE_NOW}" && "$#" -eq 1 && "$1" == "+%s" ]]; then
        print -r -- "${FAKE_NOW}"
    else
        command date "$@"
    fi
}
iso() { command date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ'; }
epoch() { command date -u -jf '%Y-%m-%dT%H:%M:%SZ' "$1" '+%s'; }

T0=$(command date +%s)
STATE_FILE="${MAC_OPS_HOME}/.trash-version.state"

# --- Helpers ---
reset_trash() {
    export MAC_OPS_DRY_RUN=false
    unset MAC_OPS_VERSION
    _MAC_OPS_TRASH_VERSION_CHECKED=0
    FAKE_NOW=""
    # Read-only copies made by the copy-without-delete tests
    chmod -R u+rwx "${MAC_OPS_TRASH_DIR}" "${HOME}/w" 2>/dev/null
    rm -rf -- "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    rm -f -- "${STATE_FILE}"
    mkdir -p "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    : > "${NOTIFY_LOG}"
    _mac_ops_index_reset
    _mac_ops_index_write
}
# Key of the record for an original path, in REPLY
key_for() {
    local k
    REPLY=""
    _mac_ops_index_read
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        [[ "${_MAC_OPS_IDX_ORIG[${k}]}" == "$1" ]] && REPLY="${k}"
    done
    return 0
}
expire_of() { key_for "$1"; [[ -n "${REPLY}" ]] && print -r -- "${_MAC_OPS_IDX_EXPIRE[${REPLY}]}"; }
refused_of() { key_for "$1"; [[ -n "${REPLY}" ]] && print -r -- "${_MAC_OPS_IDX_REFUSED[${REPLY}]}"; }
set_expire() {
    key_for "$1"
    local k="${REPLY}"
    _MAC_OPS_IDX_EXPIRE[${k}]="$2"
    _mac_ops_index_write
}
trash_item() {   # <name> [content]: create ~/w/<name> and move it to the trash
    print -r -- "${2:-data $1}" > "${HOME}/w/$1"
    mac_ops_trash_move "${HOME}/w/$1" "test" "mod-t" >/dev/null 2>&1
}
in_trash() { [[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/$1" ]] && print kept || print purged; }
runid_of() { key_for "$1"; [[ -n "${REPLY}" ]] && print -r -- "${_MAC_OPS_IDX_RUNID[${REPLY}]}"; }

# =============================================================================
# 2. Moves after the run ended
# =============================================================================
print "[TEST] a move after run_end carries no run tag"
reset_trash
mac_ops_trash_run_begin "20261129T000000-2"
trash_item in-run.txt
mac_ops_trash_run_end
trash_item after-run.txt
assert_eq "$(runid_of "${HOME}/w/in-run.txt")" "20261129T000000-2" "move during the run is tagged"
assert_eq "$(runid_of "${HOME}/w/after-run.txt")" "" "move after run_end is not tagged"
rc=0; out=$(mac_ops_trash_restore_run "20261129T000000-2" 1 2>&1) || rc=$?
assert_eq "${rc}" "0" "restore --run succeeds"
assert_contains "${out}" "RESTORED: ${HOME}/w/in-run.txt" "the run's own move is restored"
assert_not_contains "${out}" "after-run.txt" "the later move is not part of the run"
assert_eq "$(in_trash after-run.txt)" "kept" "the later move stays in the trash"
assert_contains "${out}" "1 restored, 0 refused, 0 failed, 0 no longer in the trash" "summary matches the manifest"

# =============================================================================
# 5. Unwritable open-files cache
# =============================================================================
print "[TEST] an unwritable open-files cache is named as the cause"
reset_trash
_mac_ops_lsof_names() { print -r -- "p1"; print -r -- "n/dev/null"; }
mkdir -p "${MAC_OPS_HOME}/.tmp"
rm -f -- "${MAC_OPS_HOME}/.tmp/open-files.list"
chmod 555 "${MAC_OPS_HOME}/.tmp"
print -r -- "x" > "${HOME}/w/c5.txt"
rc=0; out=$(MAC_OPS_TRASH_SKIP_OPEN_DIRS=true mac_ops_trash_move "${HOME}/w/c5.txt" test mod-t 2>&1) || rc=$?
chmod 755 "${MAC_OPS_HOME}/.tmp"
assert_eq "${rc}" "1" "move still refused (fail closed)"
assert_eq "$(cat "${HOME}/w/c5.txt")" "x" "source untouched"
assert_contains "${out}" "cannot write the open-files list in ${MAC_OPS_HOME}/.tmp" "message names the unwritable cache directory"
assert_not_contains "${out}" "lsof missing or failed" "lsof is not blamed"

print "[TEST] a working lsof and a writable cache: the move goes ahead"
rm -f -- "${MAC_OPS_HOME}/.tmp/open-files.list"
print -r -- "y" > "${HOME}/w/c5b.txt"
rc=0; out=$(MAC_OPS_TRASH_SKIP_OPEN_DIRS=true mac_ops_trash_move "${HOME}/w/c5b.txt" test mod-t 2>&1) || rc=$?
assert_eq "${rc}" "0" "move succeeds"
assert_eq "$(in_trash c5b.txt)" "kept" "item in the trash"
assert_eq "$([[ -s "${MAC_OPS_HOME}/.tmp/open-files.list" ]] && print cached)" "cached" "open-files list cached"

print "[TEST] a failing lsof is still reported as such"
_mac_ops_lsof_names() { return 1; }
rm -f -- "${MAC_OPS_HOME}/.tmp/open-files.list"
rc=0; out=$(MAC_OPS_TRASH_SKIP_OPEN_DIRS=true mac_ops_trash_move "${HOME}/w/c5.txt" test mod-t 2>&1) || rc=$?
assert_eq "${rc}" "1" "move refused when lsof fails"
assert_contains "${out}" "(lsof missing or failed)" "lsof failure wording unchanged"
unfunction _mac_ops_lsof_names
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"

# =============================================================================
# 7. Trash sizes use the shared formatter
# =============================================================================
print "[TEST] trash sizes are formatted by mac_ops_format_bytes"
assert_eq "$(_mac_ops_human_size 1610612736)" "1.5 GB" "1.5 GB, as everywhere else"
assert_eq "$(_mac_ops_human_size 512)" "512 B" "bytes"
assert_eq "$(_mac_ops_human_size 2048)" "$(mac_ops_format_bytes 2048)" "same text as the shared formatter"
reset_trash
trash_item s7.txt "$(printf '%02000d' 0)"
out=$(mac_ops_trash_status 2>&1)
key_for "${HOME}/w/s7.txt"
assert_contains "${out}" "Total size:  $(mac_ops_format_bytes ${_MAC_OPS_IDX_SIZE[${REPLY}]}) (indexed" "status total uses the shared format"
out=$(mac_ops_trash_list 2>&1)
assert_contains "${out}" "$(mac_ops_format_bytes ${_MAC_OPS_IDX_SIZE[${REPLY}]})" "list-trash uses the shared format"
out=$(zsh -c "source '${MAC_OPS_ROOT}/lib/core/logger.zsh' 2>/dev/null; source '${MAC_OPS_ROOT}/lib/core/trash.zsh' && _mac_ops_human_size 1610612736" 2>&1)
assert_eq "${out}" "1.5 GB" "trash.zsh sourced on its own still formats sizes"

# =============================================================================
# 3. restore --run and a quarantined record of the run
# =============================================================================
print "[TEST] restore --run does not call a quarantined item gone"
reset_trash
mac_ops_trash_run_begin "20261129T000000-3"
trash_item q3.txt "run data"
trash_item ok3.txt
mac_ops_trash_run_end
# Damage the record of q3: a non-canonical trash path is quarantined
sed -i '' "/\"trash_path\"/s|${HOME}/w/q3.txt\",|${HOME}/w/./q3.txt\",|" "${MAC_OPS_INDEX_FILE}"
grep -q '/w/./q3.txt' "${MAC_OPS_INDEX_FILE}"
assert_eq "$?" "0" "fixture: q3 record damaged"
_mac_ops_trash_reconcile >/dev/null 2>&1      # re-indexes the q3 file, untagged
rc=0; out=$(mac_ops_trash_restore_run "20261129T000000-3" 2 2>&1) || rc=$?
assert_contains "${out}" "RESTORED: ${HOME}/w/ok3.txt" "intact record restored"
assert_contains "${out}" "SKIPPED (ignored index record, not restored by --run): ${HOME}/w/q3.txt" "quarantined item named"
assert_contains "${out}" "1 restored, 0 refused, 0 failed, 0 no longer in the trash, 1 held by an ignored index record" "summary does not call it gone"
assert_eq "$(in_trash q3.txt)" "kept" "the file is still in the trash"
assert_eq "${rc}" "0" "exit status unchanged (nothing refused or failed)"
key_for "${HOME}/w/q3.txt"
rc=0; out=$(mac_ops_trash_restore "${HOME}/w/q3.txt" 2>&1) || rc=$?
assert_eq "${rc}/$(cat "${HOME}/w/q3.txt" 2>/dev/null)" "0/run data" "after the re-index, restore by path works as the hint says"

print "[TEST] restore --run before any re-index: the hint says when restore by path works"
reset_trash
mac_ops_trash_run_begin "20261129T000000-3"
trash_item q3b.txt
mac_ops_trash_run_end
sed -i '' "/\"trash_path\"/s|${HOME}/w/q3b.txt\",|${HOME}/w/./q3b.txt\",|" "${MAC_OPS_INDEX_FILE}"
_MAC_OPS_IDX_QWARNED=()
out=$(mac_ops_trash_restore_run "20261129T000000-3" 1 2>&1)
assert_contains "${out}" "0 no longer in the trash, 1 held by an ignored index record (see the WARN in the log; once a purge pass has re-indexed its file" "hint names the re-index"

# =============================================================================
# 4. Quarantined records: one WARN (persisted), counted by status
# =============================================================================
QSTATE="${MAC_OPS_HOME}/.trash-quarantine.state"
new_process() { _MAC_OPS_IDX_QWARNED=(); }    # a later process warns afresh on main
damage() {     # <name>: make the record's trash path non-canonical
    sed -i '' "/\"trash_path\"/s|${HOME}/w/$1\",|${HOME}/w/./$1\",|" "${MAC_OPS_INDEX_FILE}"
}
print "[TEST] a quarantined record is warned about once across processes"
reset_trash
rm -f -- "${QSTATE}"
trash_item q4.txt; trash_item fine4.txt
damage q4.txt
: > "${TEST_TMPDIR}/q4.log"
for i in 1 2 3; do
    new_process
    mac_ops_trash_expire >> "${TEST_TMPDIR}/q4.log" 2>&1
done
assert_eq "$(grep -c 'ignored: its trash path is not inside' "${TEST_TMPDIR}/q4.log")" "1" "one WARN over three purge passes"
assert_eq "$([[ -f "${QSTATE}" ]] && print exists)" "exists" "marker persisted"
new_process
out=$(mac_ops_trash_status 2>&1)
assert_contains "${out}" "Ignored:     1 index record" "status counts the ignored record"
assert_not_contains "${out}" "ignored: its trash path is not inside" "status does not repeat the WARN once persisted"
assert_eq "$(in_trash q4.txt)" "kept" "the file is still in the trash"

print "[TEST] status and list-trash write no marker"
rm -f -- "${QSTATE}"
new_process
out=$(mac_ops_trash_status 2>&1; mac_ops_trash_list 2>&1)
assert_contains "${out}" "ignored: its trash path is not inside" "read-only commands still warn without a marker"
assert_eq "$([[ -e "${QSTATE}" ]] && print exists || print absent)" "absent" "read-only commands wrote nothing"

print "[TEST] dry-run writes no marker"
new_process
out=$(MAC_OPS_DRY_RUN=true mac_ops_trash_expire 2>&1)
assert_eq "$([[ -e "${QSTATE}" ]] && print exists || print absent)" "absent" "dry-run wrote nothing"

print "[TEST] the marker follows the index: fixed, then damaged again, warns again"
new_process
mac_ops_trash_expire >/dev/null 2>&1
sed -i '' "/\"trash_path\"/s|${HOME}/w/./q4.txt\",|${HOME}/w/q4.txt\",|" "${MAC_OPS_INDEX_FILE}"
new_process
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$([[ -e "${QSTATE}" ]] && print exists || print absent)" "absent" "marker removed once nothing is quarantined"
damage q4.txt
new_process
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "ignored: its trash path is not inside" "damaged again: warned again"

print "[TEST] an unwritable marker: warns every process, as before"
reset_trash
rm -f -- "${QSTATE}"
trash_item u4.txt
damage u4.txt
mkdir -p "${QSTATE}"
: > "${TEST_TMPDIR}/q4.log"
for i in 1 2; do
    new_process
    mac_ops_trash_expire >> "${TEST_TMPDIR}/q4.log" 2>&1
done
rmdir "${QSTATE}"
assert_eq "$(grep -c 'ignored: its trash path is not inside' "${TEST_TMPDIR}/q4.log")" "2" "warned in each process"

print "[TEST] loading an empty index leaves the caller's REPLY alone, as before"
reset_trash
REPLY="sentinel"; _mac_ops_index_read
assert_eq "${REPLY}" "sentinel" "_mac_ops_index_read of an empty index keeps REPLY"

print "[TEST] nothing quarantined: no marker, no status line"
reset_trash
rm -f -- "${QSTATE}"
trash_item n4.txt
new_process
mac_ops_trash_expire >/dev/null 2>&1
out=$(mac_ops_trash_status 2>&1)
assert_eq "$([[ -e "${QSTATE}" ]] && print exists || print absent)" "absent" "no marker file"
assert_not_contains "${out}" "Ignored:" "no status line"

# =============================================================================
# 1. A verified copy whose source cannot be removed
# =============================================================================
# The rename fails when the parent directory is not writable, so the slow
# path copies the item and then cannot remove the source.
run_moves_count() { [[ -f "${_MAC_OPS_RUN_MOVES_FILE}" ]] && wc -l < "${_MAC_OPS_RUN_MOVES_FILE}" | tr -d ' ' || print 0; }
records_for() { key_for "$1"; [[ -n "${REPLY}" ]] && print 1 || print 0; }

print "[TEST] a file in a read-only directory: not moved, no second copy"
reset_trash
mkdir -p "${HOME}/w/ro1"
print -r -- "keep me" > "${HOME}/w/ro1/f.txt"
chmod 555 "${HOME}/w/ro1"
mac_ops_trash_run_begin "20261129T000000-1"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro1/f.txt" test mod-t 2>&1) || rc=$?
moves=$(run_moves_count)
mac_ops_trash_run_end
chmod 755 "${HOME}/w/ro1"
assert_eq "${rc}" "1" "not counted as moved"
assert_not_contains "${out}" "Moved to trash" "no 'Moved to trash' line"
assert_contains "${out}" "[WARN] Not moved, the source cannot be removed" "says it was not moved (WARN, as main logged it: no ERROR notification)"
assert_not_contains "${out}" "[ERROR]" "no ERROR line"
assert_eq "$(cat "${HOME}/w/ro1/f.txt")" "keep me" "source intact"
assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/ro1/f.txt" ]] && print copy || print none)" "none" "no copy left in the trash"
assert_eq "$(records_for "${HOME}/w/ro1/f.txt")" "0" "no index record"
assert_eq "${moves}" "0" "not in the run's move list"

print "[TEST] nothing removable in a read-only directory: not moved, read-only copy removed"
reset_trash
mkdir -p "${HOME}/w/ro2/d/sub"
print -r -- "inner" > "${HOME}/w/ro2/d/sub/f.txt"
chmod 555 "${HOME}/w/ro2/d/sub" "${HOME}/w/ro2"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro2/d" test mod-t 2>&1) || rc=$?
chmod 755 "${HOME}/w/ro2" "${HOME}/w/ro2/d/sub"
assert_eq "${rc}" "1" "not counted as moved"
assert_not_contains "${out}" "Moved to trash" "no 'Moved to trash' line"
assert_contains "${out}" "source kept, trashed copy removed" "says the copy was taken back"
assert_eq "$(cat "${HOME}/w/ro2/d/sub/f.txt")" "inner" "source intact"
assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/ro2/d" ]] && print copy || print none)" "none" "read-only copy removed from the trash"
assert_eq "$(records_for "${HOME}/w/ro2/d")" "0" "no index record"

print "[TEST] a directory in a read-only directory: contents removed, the copy is kept"
reset_trash
mkdir -p "${HOME}/w/ro3/d"
print -r -- "one" > "${HOME}/w/ro3/d/a.txt"
print -r -- "two" > "${HOME}/w/ro3/d/b.txt"
chmod 555 "${HOME}/w/ro3"
mac_ops_trash_run_begin "20261129T000000-1"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro3/d" test mod-t 2>&1) || rc=$?
moves=$(run_moves_count)
mac_ops_trash_run_end
chmod 755 "${HOME}/w/ro3"
assert_eq "${rc}" "1" "not counted as moved"
assert_not_contains "${out}" "Moved to trash" "no 'Moved to trash' line"
assert_contains "${out}" "the full copy is in the trash" "says the copy is the full version"
assert_eq "$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro3/d/a.txt")/$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro3/d/b.txt")" "one/two" "full copy kept in the trash"
assert_eq "$(records_for "${HOME}/w/ro3/d")" "1" "copy indexed (restorable)"
assert_eq "${moves}" "1" "listed in the run's move list (restore --run finds it)"

print "[TEST] settings/app data partly moved: still reported and counted as data"
reset_trash
d6="${HOME}/Library/Application Support/RO6"
mkdir -p "${d6}/d"
print -r -- "one" > "${d6}/d/a.txt"
chmod 555 "${d6}"
MAC_OPS_DATA_MOVED_COUNT=0
mac_ops_trash_move "${d6}/d" test mod-t > "${TEST_TMPDIR}/d6.log" 2>&1
chmod 755 "${d6}"
assert_contains "$(cat "${TEST_TMPDIR}/d6.log")" "Moved settings/app data to trash: ${d6}/d" "data-area WARN kept"
assert_eq "${MAC_OPS_DATA_MOVED_COUNT}" "1" "data counter incremented"
chmod -R u+rwx "${HOME}/Library" 2>/dev/null; rm -rf -- "${HOME}/Library"

print "[TEST] a read-only subdirectory: partly removed, the copy is kept"
reset_trash
mkdir -p "${HOME}/w/ro4/d/sub"
print -r -- "gone" > "${HOME}/w/ro4/d/g.txt"
print -r -- "stuck" > "${HOME}/w/ro4/d/sub/s.txt"
chmod 555 "${HOME}/w/ro4/d/sub" "${HOME}/w/ro4"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro4/d" test mod-t 2>&1) || rc=$?
chmod 755 "${HOME}/w/ro4" "${HOME}/w/ro4/d/sub"
assert_eq "${rc}" "1" "not counted as moved"
assert_eq "$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro4/d/g.txt")/$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro4/d/sub/s.txt")" "gone/stuck" "full copy kept in the trash"
assert_eq "$(records_for "${HOME}/w/ro4/d")" "1" "copy indexed (restorable)"

print "[TEST] a symbolic link in a read-only directory: not moved, its target untouched"
reset_trash
mkdir -p "${HOME}/w/ro5"
print -r -- "target" > "${HOME}/w/target5.txt"
chmod 600 "${HOME}/w/target5.txt"
ln -s "${HOME}/w/target5.txt" "${HOME}/w/ro5/link"
chmod 555 "${HOME}/w/ro5"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro5/link" test mod-t 2>&1) || rc=$?
chmod 755 "${HOME}/w/ro5"
assert_eq "${rc}" "1" "not counted as moved"
assert_eq "$([[ -L "${HOME}/w/ro5/link" ]] && print link)" "link" "link kept"
assert_eq "$(stat -f '%Lp' "${HOME}/w/target5.txt")/$(cat "${HOME}/w/target5.txt")" "600/target" "target mode and content untouched"
assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/ro5/link" || -L "${MAC_OPS_TRASH_DIR}${HOME}/w/ro5/link" ]] && print copy || print none)" "none" "no copy left in the trash"

# Rewrites the source right after its last check before removal (the second
# signature of the source), so the copy no longer matches what is left
SIG_SRC=""; SIG_N=0; SIG_NEW=""
functions[_real_sig]="${functions[_mac_ops_tree_signature]}"
sig_stub_on() { SIG_SRC="$1"; SIG_NEW="$2"; SIG_N=0
    _mac_ops_tree_signature() {
        _real_sig "$@"; local rc=$?
        if [[ "$1" == "${SIG_SRC}" ]]; then
            SIG_N=$((SIG_N + 1))
            (( SIG_N == 2 )) && print -rn -- "${SIG_NEW}" > "${SIG_SRC}"
        fi
        return ${rc}
    }
}
sig_stub_off() { functions[_mac_ops_tree_signature]="${functions[_real_sig]}"; }

print "[TEST] the byte comparison behind the take-back"
st="${TEST_TMPDIR}/st"; rm -rf -- "${st}"; mkdir -p "${st}/a/s" "${st}/t1" "${st}/t2"
print -r -- one > "${st}/a/f"; print -r -- two > "${st}/a/s/g"; ln -s "${st}/t1" "${st}/a/l"
cp -Rp "${st}/a" "${st}/b"
_mac_ops_trash_same_tree "${st}/a" "${st}/b"; assert_eq "$?" "0" "identical trees"
rm "${st}/b/l"; ln -s "${st}/t2" "${st}/b/l"
_mac_ops_trash_same_tree "${st}/a" "${st}/b"; assert_eq "$?" "1" "links compared as links (other target)"
rm "${st}/b/l"; ln -s "${st}/t1" "${st}/b/l"; print -r -- owt > "${st}/b/s/g"
_mac_ops_trash_same_tree "${st}/a" "${st}/b"; assert_eq "$?" "1" "same size, other bytes"
print -r -- two > "${st}/b/s/g"; print -r -- x > "${st}/b/extra"
_mac_ops_trash_same_tree "${st}/a" "${st}/b"; assert_eq "$?" "1" "extra entry"
rm "${st}/b/extra"; chmod 000 "${st}/b/s"
_mac_ops_trash_same_tree "${st}/a" "${st}/b"; assert_eq "$?" "2" "unreadable directory: cannot tell"
chmod 755 "${st}/b/s"

print "[TEST] source overwritten with same-size content before removal: the copy is kept"
reset_trash
mkdir -p "${HOME}/w/ro7"
print -rn -- "AAAA-old" > "${HOME}/w/ro7/f.txt"
chmod 555 "${HOME}/w/ro7"
sig_stub_on "${HOME}/w/ro7/f.txt" "BBBB-new"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro7/f.txt" test mod-t 2>&1) || rc=$?
sig_stub_off
chmod 755 "${HOME}/w/ro7"
assert_eq "$(cat "${HOME}/w/ro7/f.txt")" "BBBB-new" "fixture: source rewritten, same size"
assert_eq "$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro7/f.txt" 2>/dev/null)" "AAAA-old" "the copy of the previous content is still in the trash"
assert_eq "$(records_for "${HOME}/w/ro7/f.txt")" "1" "and indexed"
assert_contains "${out}" "source changed during the move; the trashed copy is kept" "message says the source changed"
assert_not_contains "${out}" "trashed copy removed" "copy not taken back"
mv "${HOME}/w/ro7/f.txt" "${HOME}/w/ro7/f.new"
rc=0; mac_ops_trash_restore "${HOME}/w/ro7/f.txt" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}/$(cat "${HOME}/w/ro7/f.txt")" "0/AAAA-old" "restorable"

print "[TEST] source rewritten with other-size content before removal: message is true"
reset_trash
mkdir -p "${HOME}/w/ro8"
print -rn -- "short" > "${HOME}/w/ro8/f.txt"
chmod 555 "${HOME}/w/ro8"
sig_stub_on "${HOME}/w/ro8/f.txt" "much longer content"
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro8/f.txt" test mod-t 2>&1) || rc=$?
sig_stub_off
chmod 755 "${HOME}/w/ro8"
assert_eq "${rc}" "1" "not counted as moved"
assert_contains "${out}" "source changed during the move; the trashed copy is kept" "says the source changed"
assert_not_contains "${out}" "Partly moved" "not called partly moved"
assert_eq "$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/ro8/f.txt")/$(records_for "${HOME}/w/ro8/f.txt")" "short/1" "copy kept and indexed"

print "[TEST] the comparison cannot run: copy kept and reported as before"
reset_trash
mkdir -p "${HOME}/w/ro9"
print -r -- "x" > "${HOME}/w/ro9/f.txt"
chmod 555 "${HOME}/w/ro9"
cmp() { return 2; }
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro9/f.txt" test mod-t 2>&1) || rc=$?
unfunction cmp
chmod 755 "${HOME}/w/ro9"
assert_eq "$(records_for "${HOME}/w/ro9/f.txt")" "1" "copy kept indexed"
assert_contains "${out}" "Copied to trash but source could not be removed completely: ${HOME}/w/ro9/f.txt" "main's WARN"
assert_contains "${out}" "Moved to trash: ${HOME}/w/ro9/f.txt" "reported as main reports it"
assert_eq "${rc}" "0" "rc as on main"

print "[TEST] the take-back removal fails midway: the record is kept"
reset_trash
mkdir -p "${HOME}/w/ro10/d/sub"
print -r -- "f" > "${HOME}/w/ro10/d/sub/f"; print -r -- "g" > "${HOME}/w/ro10/d/sub/g"
chmod 555 "${HOME}/w/ro10/d/sub" "${HOME}/w/ro10"
functions[_real_tb]="${functions[_mac_ops_trash_take_back_copy]}"
_mac_ops_trash_take_back_copy() { chflags uchg "$1/sub/f"; _real_tb "$@"; }
rc=0; out=$(mac_ops_trash_move "${HOME}/w/ro10/d" test mod-t 2>&1) || rc=$?
functions[_mac_ops_trash_take_back_copy]="${functions[_real_tb]}"
tp="${MAC_OPS_TRASH_DIR}${HOME}/w/ro10/d"
assert_eq "$([[ -e "${tp}/sub/g" ]] && print g || print no-g)/$([[ -e "${tp}/sub/f" ]] && print f)" "no-g/f" "fixture: removal stopped midway"
assert_eq "$(records_for "${HOME}/w/ro10/d")" "1" "record kept for what is left"
assert_contains "${out}" "could not be removed completely and stays indexed" "says so"
assert_eq "${rc}" "1" "not counted as moved"
chflags nouchg "${tp}/sub/f"
chmod 755 "${HOME}/w/ro10" "${HOME}/w/ro10/d/sub"

print "[TEST] a writable parent: the slow path still moves"
reset_trash
print -r -- "slow" > "${HOME}/w/slow.txt"
functions[_real_rename]="${functions[_mac_ops_trash_rename]}"
_mac_ops_trash_rename() { [[ "$1" == "${HOME}/w/slow.txt" ]] && return 1; _real_rename "$@"; }
rc=0; out=$(mac_ops_trash_move "${HOME}/w/slow.txt" test mod-t 2>&1) || rc=$?
functions[_mac_ops_trash_rename]="${functions[_real_rename]}"
assert_eq "${rc}" "0" "moved"
assert_contains "${out}" "Moved to trash: ${HOME}/w/slow.txt" "reported as moved"
assert_eq "$([[ -e "${HOME}/w/slow.txt" ]] && print left || print gone)" "gone" "source removed"
assert_eq "$(cat "${MAC_OPS_TRASH_DIR}${HOME}/w/slow.txt")" "slow" "copy in the trash"

# =============================================================================
# 6. Long gap since the previous purge pass
# =============================================================================
PASS_STATE="${MAC_OPS_HOME}/.trash-purge.state"
gap_of() { key_for "$1"; [[ -n "${REPLY}" ]] && print -r -- "${_MAC_OPS_IDX_GPOSTPONED[${REPLY}]}"; }
# <n_due> <n_live>: due records d1..dn (due 1h before T0), live l1..ln
gap_fixture() {
    reset_trash
    rm -f -- "${PASS_STATE}"
    local i
    for (( i = 1; i <= $1; i++ )); do
        trash_item "d${i}.txt"; set_expire "${HOME}/w/d${i}.txt" "$(iso $((T0 - 3600)))"
    done
    for (( i = 1; i <= $2; i++ )); do
        trash_item "l${i}.txt"; set_expire "${HOME}/w/l${i}.txt" "$(iso $((T0 + 10 * 86400)))"
    done
}

print "[TEST] a pass days after the previous one, most records due: kept 24h, once"
gap_fixture 3 1
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_eq "$(in_trash d1.txt)/$(in_trash d2.txt)/$(in_trash d3.txt)/$(in_trash l1.txt)" "kept/kept/kept/kept" "nothing purged in that pass"
assert_eq "$(expire_of "${HOME}/w/d1.txt")/$(gap_of "${HOME}/w/d1.txt")" "$(iso $((T0 + 86400)))/$(iso ${T0})" "due record kept 24h and marked"
assert_eq "$(expire_of "${HOME}/w/l1.txt")" "$(iso $((T0 + 10 * 86400)))" "live record unchanged"
assert_contains "${out}" "[WARN] The previous purge pass ran 120 hours ago" "one WARN says why"
assert_contains "${out}" "3 of 4 trash records are due at once" "WARN gives the counts"
assert_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "\"gap_postponed\": \"$(iso ${T0})\"" "mark persisted"
assert_eq "$(cat "${PASS_STATE}")" "${T0}" "pass time recorded"
FAKE_NOW=$((T0 + 86400 - 1))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "kept" "kept one second before the postponement ends"
FAKE_NOW=$((T0 + 86400))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)/$(in_trash d2.txt)/$(in_trash d3.txt)/$(in_trash l1.txt)" "purged/purged/purged/kept" "purged when the postponement ends"

print "[TEST] a marked record is not postponed again by a second gap"
gap_fixture 1 0
key_for "${HOME}/w/d1.txt"
_MAC_OPS_IDX_GPOSTPONED[${REPLY}]="$(iso $((T0 - 86400)))"
_mac_ops_index_write
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_eq "$(in_trash d1.txt)" "purged" "marked due record purged"
assert_not_contains "${out}" "previous purge pass ran" "no WARN when nothing is postponed"

print "[TEST] guard off: short gap, half or fewer due, no or future pass time"
gap_fixture 2 2
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)/$(in_trash d2.txt)" "purged/purged" "exactly half due: purged as before"
gap_fixture 3 1
print -r -- "$((T0 - 47 * 3600))" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "purged" "gap under 48h: purged as before"
gap_fixture 3 1
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "purged" "no recorded pass time: purged as before"
gap_fixture 3 1
print -r -- "$((T0 + 86400))" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "purged" "pass time in the future: purged as before"
gap_fixture 3 1
print -r -- "garbage" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "purged" "invalid pass time: purged as before"

print "[TEST] dry-run: previews the postponement, writes nothing"
gap_fixture 3 1
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
before=$(cat "${MAC_OPS_INDEX_FILE}")
FAKE_NOW=${T0}
out=$(MAC_OPS_DRY_RUN=true mac_ops_trash_expire 2>&1)
assert_contains "${out}" "[DRY_RUN] The previous purge pass ran 120 hours ago" "dry-run WARN"
assert_contains "${out}" "0 items would be deleted" "preview matches the real pass"
assert_eq "$(cat "${MAC_OPS_INDEX_FILE}")" "${before}" "index unchanged"
assert_eq "$(cat "${PASS_STATE}")" "$((T0 - 5 * 86400))" "pass time unchanged"

print "[TEST] the postponement cannot be saved: purged as before"
gap_fixture 3 1
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
functions[_real_index_write]="${functions[_mac_ops_index_write]}"
_gap_fail=1
_mac_ops_index_write() { (( _gap_fail )) && [[ -n "${_MAC_OPS_IDX_GPOSTPONED[(R)?*]}" ]] && return 1; _real_index_write "$@"; }
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
functions[_mac_ops_index_write]="${functions[_real_index_write]}"
assert_eq "$(in_trash d1.txt)/$(in_trash l1.txt)" "purged/kept" "due records purged as before"
assert_contains "${out}" "could not be saved, they are purged as due" "ERROR says so"

print "[TEST] the postponement cannot be saved: reverted in memory, nothing marked"
gap_fixture 3 1
mkdir -p "${HOME}/w/pd"; print -r -- inner > "${HOME}/w/pd/inner.txt"
mac_ops_trash_move "${HOME}/w/pd" test mod-t >/dev/null 2>&1
pd_old="$(iso $((T0 - 7200)))"
set_expire "${HOME}/w/pd" "${pd_old}"
# A live record inside the due pd entry: pd stays (blocked) after the pass
_mac_ops_index_read
_MAC_OPS_IDX_KEYS+=("child_1")
_MAC_OPS_IDX_ORIG[child_1]="${HOME}/w/pd/inner.txt"
_MAC_OPS_IDX_TRASH[child_1]="${MAC_OPS_TRASH_DIR}${HOME}/w/pd/inner.txt"
_MAC_OPS_IDX_REASON[child_1]=test; _MAC_OPS_IDX_MODULE[child_1]=mod-t
_MAC_OPS_IDX_TIME[child_1]="$(iso ${T0})"; _MAC_OPS_IDX_SIZE[child_1]=6
_MAC_OPS_IDX_EXPIRE[child_1]="$(iso $((T0 + 86400 * 5)))"
_mac_ops_index_write
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
_gw_n=0
_mac_ops_index_write() { if [[ -n "${_MAC_OPS_IDX_GPOSTPONED[(R)?*]}" ]] && (( _gw_n++ == 0 )); then return 1; fi; _real_index_write "$@"; }
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
functions[_mac_ops_index_write]="${functions[_real_index_write]}"
assert_contains "${out}" "could not be saved, they are purged as due" "fixture: the guard's write failed"
assert_eq "$(in_trash d1.txt)/$(in_trash pd)" "purged/kept" "due records purged, blocked pd kept"
assert_eq "$(expire_of "${HOME}/w/pd")/$(gap_of "${HOME}/w/pd")" "${pd_old}/" "pd: expiry reverted, no mark"
assert_not_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "gap_postponed" "no mark written by the later index write"

print "[TEST] the gap boundary: exactly 48 hours is not a long gap, 48 hours + 1 second is"
gap_fixture 3 1
print -r -- "$((T0 - 48 * 3600))" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "purged" "48h: purged as before"
gap_fixture 3 1
print -r -- "$((T0 - 48 * 3600 - 1))" > "${PASS_STATE}"
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "kept" "48h + 1s: postponed"

print "[TEST] pass time state is a symbolic link: bounded, one ERROR per pass"
gap_fixture 3 1
print -r -- "$((T0 - 5 * 86400))" > "${TEST_TMPDIR}/old-pass"
ln -s "${TEST_TMPDIR}/old-pass" "${PASS_STATE}"
: > "${TEST_TMPDIR}/gap.log"
GONE_AT=""
for (( h = 0; h <= 30; h++ )); do
    FAKE_NOW=$((T0 + h * 3600))
    mac_ops_trash_expire >> "${TEST_TMPDIR}/gap.log" 2>&1
    [[ -z "${GONE_AT}" && "$(in_trash d1.txt)" == "purged" ]] && GONE_AT=${h}
done
assert_eq "$([[ -L "${PASS_STATE}" ]] && cat "${TEST_TMPDIR}/old-pass")" "$((T0 - 5 * 86400))" "fixture: link and its target untouched"
assert_eq "${GONE_AT}" "24" "purged at the end of the single 24h postponement"
assert_eq "$(grep -c 'previous purge pass ran' "${TEST_TMPDIR}/gap.log")" "1" "one WARN over 31 passes"
assert_eq "$(grep -c '\[ERROR\] Cannot record the purge pass time' "${TEST_TMPDIR}/gap.log")" "31" "one ERROR per pass"
rm -f -- "${PASS_STATE}"

print "[TEST] pass time never recorded (unwritable): each record postponed at most once"
gap_fixture 3 1
print -r -- "$((T0 - 5 * 86400))" > "${PASS_STATE}"
chmod 444 "${PASS_STATE}"
chmod 555 "${MAC_OPS_HOME}"
: > "${TEST_TMPDIR}/gap.log"
GONE_AT=""
for (( h = 0; h <= 30; h++ )); do
    FAKE_NOW=$((T0 + h * 3600))
    mac_ops_trash_expire >> "${TEST_TMPDIR}/gap.log" 2>&1
    [[ -z "${GONE_AT}" && "$(in_trash d1.txt)" == "purged" ]] && GONE_AT=${h}
done
chmod 755 "${MAC_OPS_HOME}"
chmod 644 "${PASS_STATE}"
assert_eq "$(cat "${PASS_STATE}")" "$((T0 - 5 * 86400))" "fixture: pass time never written"
assert_eq "${GONE_AT}" "24" "purged at the end of the single 24h postponement"
assert_eq "$(grep -c 'previous purge pass ran' "${TEST_TMPDIR}/gap.log")" "1" "one WARN over 31 passes"
assert_eq "$(grep -c '\[ERROR\] Cannot record the purge pass time' "${TEST_TMPDIR}/gap.log")" "31" "one ERROR per pass"

print "[TEST] never earlier than without the guard: purged set is a subset, pass by pass"
# Same fixture and clock, guard on vs. guard off (no pass time): at every pass
# the guarded trash holds everything the unguarded one holds.
gap_world() {   # <guard on|off>: prints, per hourly pass, the purged names
    gap_fixture 4 2
    trash_item m1.txt; set_expire "${HOME}/w/m1.txt" "$(iso $((T0 + 5 * 3600)))"
    local h n line
    for (( h = 0; h <= 40; h++ )); do
        [[ "$1" == on ]] && print -r -- "$((T0 + h * 3600 - 5 * 86400))" > "${PASS_STATE}" || rm -f -- "${PASS_STATE}"
        FAKE_NOW=$((T0 + h * 3600))
        mac_ops_trash_expire >/dev/null 2>&1
        line="${h}:"
        for n in d1 d2 d3 d4 l1 l2 m1; do
            [[ "$(in_trash ${n}.txt)" == "purged" ]] && line+=" ${n}"
        done
        print -r -- "${line}"
    done
}
on_lines=("${(@f)$(gap_world on)}")
off_lines=("${(@f)$(gap_world off)}")
bad=""
for (( i = 1; i <= ${#off_lines}; i++ )); do
    for n in ${=on_lines[i]#*:}; do
        [[ " ${off_lines[i]#*:} " == *" ${n} "* ]] || bad+=" pass$((i - 1)):${n}"
    done
done
assert_eq "${bad}" "" "the guard never purges a record the unguarded pass keeps"
assert_eq "${on_lines[1]}" "0:" "guarded: nothing purged on the gap pass"
assert_eq "${off_lines[1]}" "0: d1 d2 d3 d4" "unguarded: due records purged on the first pass"

# --- Teardown ---
chmod -R u+rwx "${TEST_TMPDIR}" 2>/dev/null
rm -rf -- "${TEST_TMPDIR}"

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
(( TESTS_FAILED == 0 ))
