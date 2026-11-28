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
    rm -rf -- "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    rm -f -- "${STATE_FILE}"
    mkdir -p "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    : > "${NOTIFY_LOG}"
    _mac_ops_index_reset
    mac_ops_index_write
}
# Key of the record for an original path, in REPLY
key_for() {
    local k
    REPLY=""
    mac_ops_index_read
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
    mac_ops_index_write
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
mac_ops_trash_reconcile >/dev/null 2>&1      # re-indexes the q3 file, untagged
rc=0; out=$(mac_ops_trash_restore_run "20261129T000000-3" 2 2>&1) || rc=$?
assert_contains "${out}" "RESTORED: ${HOME}/w/ok3.txt" "intact record restored"
assert_contains "${out}" "SKIPPED (ignored index record, not restored by --run): ${HOME}/w/q3.txt" "quarantined item named"
assert_contains "${out}" "1 restored, 0 refused, 0 failed, 0 no longer in the trash, 1 held by an ignored index record" "summary does not call it gone"
assert_eq "$(in_trash q3.txt)" "kept" "the file is still in the trash"
assert_eq "${rc}" "0" "exit status unchanged (nothing refused or failed)"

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
REPLY="sentinel"; mac_ops_index_read
assert_eq "${REPLY}" "sentinel" "mac_ops_index_read of an empty index keeps REPLY"

print "[TEST] nothing quarantined: no marker, no status line"
reset_trash
rm -f -- "${QSTATE}"
trash_item n4.txt
new_process
mac_ops_trash_expire >/dev/null 2>&1
out=$(mac_ops_trash_status 2>&1)
assert_eq "$([[ -e "${QSTATE}" ]] && print exists || print absent)" "absent" "no marker file"
assert_not_contains "${out}" "Ignored:" "no status line"

# --- Teardown ---
chmod -R u+rwx "${TEST_TMPDIR}" 2>/dev/null
rm -rf -- "${TEST_TMPDIR}"

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
(( TESTS_FAILED == 0 ))
