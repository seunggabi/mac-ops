#!/bin/zsh
# =============================================================================
# mac-ops: trash retention fixes (#60)
# 1. A refused restore (original location exists again) extends the record's
#    expiry, marks it and says until when the trashed copy is kept.
# 2. The first purge pass of a different mac-ops version warns, notifies once
#    and postpones whatever that pass would purge by 24 hours, at most once
#    per record.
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

# =============================================================================
# Fix 1: refused restore keeps the trashed copy
# =============================================================================
print "[TEST] refused restore extends the expiry and says so"
reset_trash
trash_item a.txt "real settings"
f="${HOME}/w/a.txt"
set_expire "${f}" "$(iso $((T0 + 3600)))"          # 1 hour left
print "fresh" > "${f}"                               # the app recreated it
FAKE_NOW=$((T0 + 60))
rc=0; out=$(mac_ops_trash_restore "${f}" 2>&1) || rc=$?
want="$(iso $((T0 + 60 + 72 * 3600)))"
assert_eq "${rc}" "1" "refused restore still returns 1"
assert_eq "$(cat "${f}")" "fresh" "live copy untouched"
assert_eq "$(expire_of "${f}")" "${want}" "expiry extended to a full retention period from the refusal"
assert_eq "$(refused_of "${f}")" "$(iso $((T0 + 60)))" "restore_refused marker holds the refusal time"
assert_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "\"restore_refused\": \"$(iso $((T0 + 60)))\"" "marker persisted in the index file"
assert_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "\"expire_after\": \"${want}\"" "extended expiry persisted in the index file"
assert_contains "${out}" "File already exists at original location: ${f}" "existing refusal message kept"
assert_contains "${out}" "kept until ${want}: ${MAC_OPS_TRASH_DIR}${f}" "message names the new expiry and the trash location"
assert_contains "${out}" "move ${f} aside" "message says what to do"

print "[TEST] refused twice: each refusal re-extends from that moment"
FAKE_NOW=$((T0 + 7200))
mac_ops_trash_restore "${f}" >/dev/null 2>&1
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 7200 + 72 * 3600)))" "second refusal extends from the second refusal"
assert_eq "$(refused_of "${f}")" "$(iso $((T0 + 7200)))" "marker updated to the second refusal"

print "[TEST] refused when the existing expiry is later: never shortened"
reset_trash
trash_item b.txt
f="${HOME}/w/b.txt"
later="$(iso $((T0 + 200 * 3600)))"
set_expire "${f}" "${later}"
print "fresh" > "${f}"
FAKE_NOW=${T0}
out=$(mac_ops_trash_restore "${f}" 2>&1)
assert_eq "$(expire_of "${f}")" "${later}" "later expiry kept"
assert_contains "${out}" "kept until ${later}" "message names the kept (later) expiry"
assert_eq "$(refused_of "${f}")" "$(iso ${T0})" "marker set even when the expiry is kept"

print "[TEST] refused with no valid expiry: left for the purge to re-stamp (later)"
reset_trash
trash_item h.txt
f="${HOME}/w/h.txt"
set_expire "${f}" "not-a-time"
print "fresh" > "${f}"
FAKE_NOW=${T0}
out=$(mac_ops_trash_restore "${f}" 2>&1)
assert_eq "$(expire_of "${f}")" "not-a-time" "invalid expiry not replaced by an earlier one"
assert_eq "$(refused_of "${f}")" "$(iso ${T0})" "marker set"
assert_contains "${out}" "kept until at least $(iso $((T0 + 72 * 3600))): ${MAC_OPS_TRASH_DIR}${f}" "message gives the lower bound"
FAKE_NOW=$((T0 + 600))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 600 + 72 * 3600)))" "purge re-stamps it from the purge pass, as before"

print "[TEST] dry-run refusal changes nothing"
reset_trash
trash_item c.txt
f="${HOME}/w/c.txt"
print "fresh" > "${f}"
before=$(shasum -a 256 < "${MAC_OPS_INDEX_FILE}")
export MAC_OPS_DRY_RUN=true
out=$(mac_ops_trash_restore "${f}" 2>&1)
export MAC_OPS_DRY_RUN=false
assert_eq "$(shasum -a 256 < "${MAC_OPS_INDEX_FILE}")" "${before}" "dry-run: index bytes unchanged"
assert_contains "${out}" "[DRY_RUN] Restore refused: the trashed copy would be kept until" "dry-run says what would be kept"
assert_eq "$(refused_of "${f}")" "" "dry-run: no marker"

print "[TEST] index written by v1.5.1 (no restore_refused key)"
reset_trash
trash_item d.txt
f="${HOME}/w/d.txt"
assert_not_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "restore_refused" "no marker where no refusal happened"
out=$(mac_ops_trash_list 2>&1)
assert_not_contains "${out}" "restore refused" "list: nothing about refusals"
out=$(mac_ops_trash_status 2>&1)
assert_not_contains "${out}" "Restore refused" "status: nothing about refusals"
rc=0; mac_ops_trash_restore "${f}" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}/$(cat "${f}")" "0/data d.txt" "old-format record restores"

print "[TEST] refused, then restored after the live copy is moved aside"
reset_trash
trash_item e.txt "old settings"
f="${HOME}/w/e.txt"
print "fresh" > "${f}"
mac_ops_trash_restore "${f}" >/dev/null 2>&1
out=$(mac_ops_trash_list 2>&1)
assert_contains "${out}" "[restore refused, kept until $(expire_of "${f}")]" "list-trash marks the refused record"
assert_contains "${out}" "1 of them: restore refused" "list-trash counts refused records"
out=$(mac_ops_trash_status 2>&1)
assert_contains "${out}" "Restore refused: 1 items (restore refused, kept until $(expire_of "${f}")" "status counts refused records"
mv "${f}" "${f}.aside"
rc=0; mac_ops_trash_restore "${f}" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}/$(cat "${f}")" "0/old settings" "restore succeeds once the live copy is moved aside"
key_for "${f}"
assert_eq "${REPLY}" "" "restored record removed from the index"
assert_not_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "restore_refused" "marker gone with the record"

print "[TEST] expire leaves a refused record alone until its new expiry"
reset_trash
trash_item g.txt
f="${HOME}/w/g.txt"
tp="${MAC_OPS_TRASH_DIR}${f}"
set_expire "${f}" "$(iso $((T0 - 60)))"            # already due
print "fresh" > "${f}"
FAKE_NOW=${T0}
mac_ops_trash_restore "${f}" >/dev/null 2>&1
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$([[ -e "${tp}" ]] && print kept)" "kept" "refused record not purged although it was due"
FAKE_NOW=$((T0 + 72 * 3600 - 1))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$([[ -e "${tp}" ]] && print kept)" "kept" "kept one second before the new expiry"
FAKE_NOW=$((T0 + 72 * 3600))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$([[ -e "${tp}" ]] && print kept || print purged)" "purged" "purged at the new expiry"
assert_eq "$(cat "${f}")" "fresh" "live copy never touched"

print "[TEST] restore --run with refused, restored and purged items"
reset_trash
mac_ops_trash_run_begin "20261129T000000-1"
trash_item r1.txt; trash_item r2.txt; trash_item r3.txt
mac_ops_trash_run_end
_MAC_OPS_TRASH_RUN_ID=""
print "fresh" > "${HOME}/w/r1.txt"                    # refused
rm -rf -- "${MAC_OPS_TRASH_DIR}${HOME}/w/r3.txt"     # purged meanwhile
set_expire "${HOME}/w/r1.txt" "$(iso $((T0 + 60)))"
FAKE_NOW=${T0}
rc=0; out=$(mac_ops_trash_restore_run "20261129T000000-1" 3 2>&1) || rc=$?
assert_eq "${rc}" "1" "restore --run with a refusal returns 1"
assert_contains "${out}" "REFUSED (destination exists): ${HOME}/w/r1.txt" "r1 refused"
assert_contains "${out}" "RESTORED: ${HOME}/w/r2.txt" "r2 restored"
assert_contains "${out}" "SKIPPED (no longer in the trash): ${HOME}/w/r3.txt" "r3 no longer in the trash"
assert_contains "${out}" "1 restored, 1 refused, 0 failed, 1 no longer in the trash" "summary unchanged in form"
assert_contains "${out}" "kept until $(iso $((T0 + 72 * 3600))): ${MAC_OPS_TRASH_DIR}${HOME}/w/r1.txt" "refused item of the run: kept-until message"
assert_eq "$(expire_of "${HOME}/w/r1.txt")" "$(iso $((T0 + 72 * 3600)))" "refused item of the run extended"
assert_eq "$(refused_of "${HOME}/w/r1.txt")" "$(iso ${T0})" "refused item of the run marked"

print "[TEST] restore races: the destination appears during the move (mv fails)"
reset_trash
trash_item race.txt "old settings"
f="${HOME}/w/race.txt"
tp="${MAC_OPS_TRASH_DIR}${f}"
set_expire "${f}" "$(iso $((T0 + 3600)))"
# "mv -n" of the restore fails because the destination appeared just now;
# every other mv (the index write) is the real one
mv() {
    if [[ "$1" == "-n" && "$2" == "${tp}" ]]; then
        print -r -- "fresh" > "$3"
        return 1
    fi
    command mv "$@"
}
FAKE_NOW=${T0}
rc=0; out=$(mac_ops_trash_restore "${f}" 2>&1) || rc=$?
unfunction mv
assert_eq "${rc}" "1" "raced restore returns 1"
assert_contains "${out}" "Restore refused, destination appeared: ${f}" "race reported"
assert_eq "$(cat "${f}")/$([[ -e "${tp}" ]] && print kept)" "fresh/kept" "both copies kept"
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 72 * 3600)))" "raced refusal extends the expiry"
assert_eq "$(refused_of "${f}")" "$(iso ${T0})" "raced refusal marked"

print "[TEST] restore races: a directory appears at the destination (moved back)"
reset_trash
trash_item race2.txt "old settings"
f="${HOME}/w/race2.txt"
tp="${MAC_OPS_TRASH_DIR}${f}"
set_expire "${f}" "$(iso $((T0 + 3600)))"
# A directory appears just before the restore's "mv -n": the item lands inside
# it and is moved back into the trash
mv() {
    if [[ "$1" == "-n" && "$2" == "${tp}" ]]; then
        mkdir -p "$3"
    fi
    command mv "$@"
}
FAKE_NOW=${T0}
rc=0; out=$(mac_ops_trash_restore "${f}" 2>&1) || rc=$?
unfunction mv
assert_contains "${out}" "a directory appeared at the destination: ${f} (item kept in the trash)" "moved back into the trash"
assert_eq "${rc}/$(cat "${tp}")" "1/old settings" "item back in the trash"
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 72 * 3600)))" "moved-back refusal extends the expiry"
rmdir "${f}"

print "[TEST] refusal path survives ERR_EXIT"
reset_trash
trash_item x.txt
print "fresh" > "${HOME}/w/x.txt"
out=$( (setopt ERR_EXIT; mac_ops_trash_restore "${HOME}/w/x.txt" >/dev/null 2>&1 || true; print survived) )
assert_eq "${out}" "survived" "refusal under ERR_EXIT completes"

# =============================================================================
# Fix 2: first purge pass of a different version
# =============================================================================
# Three records: already expired, expiring within 24h, expiring later
three_records() {
    trash_item due.txt; trash_item soon.txt; trash_item late.txt
    set_expire "${HOME}/w/due.txt" "$(iso $((T0 - 3600)))"
    set_expire "${HOME}/w/soon.txt" "$(iso $((T0 + 2 * 3600)))"
    set_expire "${HOME}/w/late.txt" "$(iso $((T0 + 48 * 3600)))"
}
in_trash() { [[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/$1" ]] && print kept || print purged; }
notify_count() { grep -c . "${NOTIFY_LOG}"; }

print "[TEST] upgrade: notice, postponement, version recorded"
reset_trash
three_records
print "1.5.1" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "[WARN] mac-ops changed from 1.5.1 to 1.6.0: the trash holds 3 records, 2 expire within the next 24 hours (earliest $(iso $((T0 + 2 * 3600))))" "WARN names versions, counts and earliest expiry"
assert_contains "${out}" "1 due now are kept until $(iso $((T0 + 86400)))" "WARN names the postponement"
assert_eq "$(in_trash due.txt)" "kept" "due record not purged in the upgrade pass"
assert_eq "$(expire_of "${HOME}/w/due.txt")" "$(iso $((T0 + 86400)))" "due record postponed to 24h from now"
assert_eq "$(expire_of "${HOME}/w/soon.txt")" "$(iso $((T0 + 2 * 3600)))" "record not due keeps its expiry"
assert_eq "$(expire_of "${HOME}/w/late.txt")" "$(iso $((T0 + 48 * 3600)))" "later record keeps its expiry"
assert_eq "$(cat "${STATE_FILE}")" "1.6.0" "new version recorded"
assert_eq "$(notify_count)" "1" "one notification"
assert_contains "$(cat "${NOTIFY_LOG}")" "Mac-Ops Trash Retention|mac-ops changed from 1.5.1 to 1.6.0: the trash holds 3 records" "notification carries the summary"
assert_contains "$(mac_ops_trash_status 2>&1)" "Version:     1.6.0 (last real run or purge)" "status shows the recorded version"

print "[TEST] same version again: no notice, normal purge"
_MAC_OPS_TRASH_VERSION_CHECKED=0                    # a new process
FAKE_NOW=$((T0 + 86400))
out=$(mac_ops_trash_expire 2>&1)
assert_not_contains "${out}" "mac-ops changed" "no notice for the same version"
assert_eq "$(notify_count)" "1" "no second notification"
assert_eq "$(in_trash due.txt)" "purged" "postponed record purged at its postponed time"
assert_eq "$(in_trash soon.txt)" "purged" "record due on the same version purged as before"
assert_eq "$(in_trash late.txt)" "kept" "later record kept"

print "[TEST] two passes in one process (emergency purge, then the normal one): one notice"
reset_trash
three_records
print "1.5.1" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1; mac_ops_trash_expire 2>&1)
assert_eq "$(print -r -- "${out}" | grep -c 'mac-ops changed')" "1" "one WARN over two passes"
mac_ops_trash_expire >/dev/null 2>&1; mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(notify_count)" "1" "one notification over several passes"
assert_eq "$(in_trash due.txt)" "kept" "second pass does not purge the postponed record"

print "[TEST] no state file, empty trash: no notice, version recorded"
reset_trash
export MAC_OPS_VERSION=1.6.0
out=$(mac_ops_trash_expire 2>&1)
assert_not_contains "${out}" "mac-ops changed" "no notice"
assert_eq "$(notify_count)" "0" "no notification"
assert_eq "$(cat "${STATE_FILE}" 2>/dev/null)" "1.6.0" "version recorded"

print "[TEST] no state file, non-empty trash: notice"
reset_trash
three_records
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "mac-ops changed from an unknown earlier version to 1.6.0: the trash holds 3 records" "notice names an unknown earlier version"
assert_eq "$(in_trash due.txt)" "kept" "due record postponed"
assert_eq "$(notify_count)" "1" "one notification"

print "[TEST] unreadable state file: treated as unknown, then replaced"
reset_trash
three_records
print "1.6.0" > "${STATE_FILE}"
chmod 000 "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "from an unknown earlier version to 1.6.0" "unreadable file means unknown version"
assert_eq "$(in_trash due.txt)" "kept" "due record postponed"
assert_eq "$(cat "${STATE_FILE}" 2>/dev/null)" "1.6.0" "state file replaced with a readable one"

print "[TEST] garbage in the state file: treated as unknown"
reset_trash
three_records
print -r -- $'1.6.0\x01; rm -rf /' > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "from an unknown earlier version to 1.6.0" "invalid content is never echoed"

print "[TEST] downgrade counts as a version change"
reset_trash
three_records
print "1.7.0" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "mac-ops changed from 1.7.0 to 1.6.0" "downgrade notice"
assert_eq "$(in_trash due.txt)" "kept" "due record postponed on downgrade"
assert_eq "$(cat "${STATE_FILE}")" "1.6.0" "downgraded version recorded"

print "[TEST] dry-run: reports, writes nothing, notifies nothing"
reset_trash
three_records
print "1.5.1" > "${STATE_FILE}"
before=$(shasum -a 256 < "${MAC_OPS_INDEX_FILE}")
export MAC_OPS_VERSION=1.6.0 MAC_OPS_DRY_RUN=true
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
export MAC_OPS_DRY_RUN=false
assert_contains "${out}" "[DRY_RUN] mac-ops changed from 1.5.1 to 1.6.0" "dry-run reports the notice"
assert_contains "${out}" "1 due now would be kept until" "dry-run reports the postponement"
assert_not_contains "${out}" "Will permanently delete" "dry-run preview matches the real pass (nothing deleted)"
assert_eq "$(cat "${STATE_FILE}")" "1.5.1" "dry-run writes no state"
assert_eq "$(shasum -a 256 < "${MAC_OPS_INDEX_FILE}")" "${before}" "dry-run: index bytes unchanged"
assert_eq "$(notify_count)" "0" "dry-run: no notification"

print "[TEST] postponement cannot be saved: kept in memory for the pass, no notice, no state"
reset_trash
three_records
print "1.5.1" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
FAKE_NOW=${T0}
functions[_real_index_write]="${functions[_mac_ops_index_write]}"
_fail_writes=0
_mac_ops_index_write() {
    if [[ -n "${MAC_OPS_VERSION:-}" && ${_fail_writes} -eq 1 ]]; then return 1; fi
    _real_index_write "$@"
}
_fail_writes=1
rc=0; mac_ops_trash_expire > "${TEST_TMPDIR}/out1" 2>&1 || rc=$?
out=$(cat "${TEST_TMPDIR}/out1")
assert_eq "${rc}" "0" "purge pass completes"
assert_contains "${out}" "[ERROR] mac-ops changed from 1.5.1 to 1.6.0 and the postponement of 1 due trash records could not be saved: 1 due less than 24 hours ago are kept in this pass, 0 are purged" "ERROR names what is kept"
assert_eq "$(print -r -- "${out}" | grep -c 'could not be saved')" "1" "one ERROR in the pass"
assert_eq "$(notify_count)" "0" "no notification when the postponement is not saved"
assert_eq "$(in_trash due.txt)" "kept" "record due 1h ago kept in this pass"
assert_eq "$(cat "${STATE_FILE}")" "1.5.1" "version not recorded"
# Same process, second pass (emergency purge, then the normal one)
rc=0; mac_ops_trash_expire >/dev/null 2>&1 || rc=$?
assert_eq "${rc}/$(in_trash due.txt)" "0/kept" "second pass with the write still failing: still kept"
_fail_writes=0
functions[_mac_ops_index_write]="${functions[_real_index_write]}"
out=$(mac_ops_trash_expire 2>&1)
assert_contains "${out}" "mac-ops changed from 1.5.1 to 1.6.0" "pass after the write works again: notice"
assert_eq "$(in_trash due.txt)" "kept" "pass after the write works again: due record postponed, not purged"
assert_eq "$(cat "${STATE_FILE}")" "1.6.0" "version recorded once the postponement is saved"

# --- Each record is postponed for a version change at most once ---
# (declared here too, so this file also runs against code without the field)
(( ${+_MAC_OPS_IDX_VPOSTPONED} )) || typeset -gA _MAC_OPS_IDX_VPOSTPONED
postponed_of() { key_for "$1"; [[ -n "${REPLY}" ]] && print -r -- "${_MAC_OPS_IDX_VPOSTPONED[${REPLY}]}"; }
# Hourly passes, each a new process: <first hour> <last hour> [version...]
# (versions are used in turn, one per pass). Records the first hour at which
# the item d1.txt is gone in GONE_AT.
GONE_AT=""
hourly_passes() {
    local h="$1" last="$2" i=0
    shift 2
    local -a vers=("$@")
    while (( h <= last )); do
        export MAC_OPS_VERSION="${vers[$(( i % ${#vers[@]} + 1 ))]}"
        _MAC_OPS_TRASH_VERSION_CHECKED=0
        FAKE_NOW=$((T0 + h * 3600))
        mac_ops_trash_expire >> "${TEST_TMPDIR}/passes.log" 2>&1
        if [[ -z "${GONE_AT}" && "$(in_trash d1.txt)" == "purged" ]]; then
            GONE_AT=${h}
        fi
        h=$((h + 1)); i=$((i + 1))
    done
}

print "[TEST] state path is a directory: one postponement, one notice, then purged"
reset_trash
trash_item d1.txt
set_expire "${HOME}/w/d1.txt" "$(iso $((T0 - 3600)))"          # due an hour ago
mkdir -p "${STATE_FILE}"
: > "${TEST_TMPDIR}/passes.log"
GONE_AT=""
hourly_passes 0 0 1.6.0
assert_eq "$(in_trash d1.txt)" "kept" "first pass postpones the due record"
assert_eq "$(postponed_of "${HOME}/w/d1.txt")" "$(iso ${T0})" "version_postponed marker holds the pass time"
assert_contains "$(cat "${MAC_OPS_INDEX_FILE}")" "\"version_postponed\": \"$(iso ${T0})\"" "marker persisted in the index file"
assert_contains "$(cat "${TEST_TMPDIR}/passes.log")" "[ERROR] Cannot record the mac-ops version" "failed state write logged as ERROR"
hourly_passes 1 23 1.6.0
assert_eq "$(in_trash d1.txt)" "kept" "kept until the postponed time (23 hourly passes later)"
hourly_passes 24 60 1.6.0
assert_eq "${GONE_AT}" "24" "purged at the first due pass after the single 24h postponement"
assert_eq "$(notify_count)" "0" "61 passes: no notification (version never recorded)"
assert_eq "$(grep -c 'mac-ops changed' "${TEST_TMPDIR}/passes.log")" "1" "61 passes: exactly one WARN"
assert_eq "$(grep -c 'Cannot record the mac-ops version' "${TEST_TMPDIR}/passes.log")" "61" "the ERROR is logged once per pass"
assert_eq "$(ls -A "${STATE_FILE}" | wc -l | tr -d ' ')" "0" "nothing written into the directory"
rm -rf -- "${STATE_FILE}"

print "[TEST] state path is a directory, a new record due on each of 48 hourly passes"
reset_trash
mkdir -p "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
: > "${TEST_TMPDIR}/passes.log"
h=0
while (( h < 48 )); do
    FAKE_NOW=$((T0 + h * 3600))
    trash_item "n${h}.txt"
    set_expire "${HOME}/w/n${h}.txt" "$(iso $((FAKE_NOW - 60)))"
    _MAC_OPS_TRASH_VERSION_CHECKED=0
    mac_ops_trash_expire >> "${TEST_TMPDIR}/passes.log" 2>&1
    h=$((h + 1))
done
assert_eq "$(notify_count)" "0" "48 passes with the version unrecorded: no notification"
bad=""
h=0
while (( h < 48 )); do
    if (( h <= 23 )); then
        # due + 24h = pass h+24 <= 47: purged after its single postponement
        [[ "$(in_trash n${h}.txt)" == "purged" ]] || bad+=" n${h}:kept"
    else
        [[ "$(expire_of "${HOME}/w/n${h}.txt")/$(postponed_of "${HOME}/w/n${h}.txt")" == "$(iso $((T0 + h * 3600 + 86400)))/$(iso $((T0 + h * 3600)))" ]] || bad+=" n${h}:$(expire_of "${HOME}/w/n${h}.txt")"
    fi
    h=$((h + 1))
done
assert_eq "${bad}" "" "each record postponed exactly once (24h from its own pass), then purged"
assert_eq "$(grep -c 'due now are kept until' "${TEST_TMPDIR}/passes.log")" "48" "one WARN per pass that postponed a new record"
rm -rf -- "${STATE_FILE}"

print "[TEST] two versions alternating every pass: same bound"
reset_trash
trash_item d1.txt
set_expire "${HOME}/w/d1.txt" "$(iso $((T0 - 3600)))"
: > "${TEST_TMPDIR}/passes.log"
GONE_AT=""
hourly_passes 0 23 1.6.0 1.7.0-dev
assert_eq "$(in_trash d1.txt)" "kept" "kept for the 24h postponement"
hourly_passes 24 60 1.6.0 1.7.0-dev
assert_eq "${GONE_AT}" "24" "purged at the first due pass after the single 24h postponement"
assert_eq "$(notify_count)" "1" "alternating versions: exactly one notification"
assert_eq "$(grep -c 'mac-ops changed' "${TEST_TMPDIR}/passes.log")" "1" "alternating versions: exactly one WARN"

print "[TEST] record already postponed once, new version, due: purged, no notice"
reset_trash
trash_item d1.txt
key_for "${HOME}/w/d1.txt"
_MAC_OPS_IDX_EXPIRE[${REPLY}]="$(iso $((T0 - 60)))"
_MAC_OPS_IDX_VPOSTPONED[${REPLY}]="$(iso $((T0 - 86460)))"
_mac_ops_index_write
print "1.5.1" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
_MAC_OPS_TRASH_VERSION_CHECKED=0
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_eq "$(in_trash d1.txt)" "purged" "marked due record purged"
assert_not_contains "${out}" "mac-ops changed" "no notice when nothing is postponed"
assert_eq "$(notify_count)" "0" "no notification when nothing is postponed"
assert_eq "$(cat "${STATE_FILE}")" "1.6.0" "version recorded"

print "[TEST] a refusal after the postponement still extends"
reset_trash
trash_item d1.txt
f="${HOME}/w/d1.txt"
set_expire "${f}" "$(iso $((T0 - 60)))"
print "1.5.1" > "${STATE_FILE}"
export MAC_OPS_VERSION=1.6.0
_MAC_OPS_TRASH_VERSION_CHECKED=0
FAKE_NOW=${T0}
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 86400)))" "postponed by the version change"
print "fresh" > "${f}"
FAKE_NOW=$((T0 + 3600))
mac_ops_trash_restore "${f}" >/dev/null 2>&1
assert_eq "$(expire_of "${f}")" "$(iso $((T0 + 3600 + 72 * 3600)))" "refusal extends a postponed record"
assert_eq "$(refused_of "${f}")/$(postponed_of "${f}")" "$(iso $((T0 + 3600)))/$(iso ${T0})" "both markers kept"
export MAC_OPS_VERSION=1.7.0
_MAC_OPS_TRASH_VERSION_CHECKED=0
FAKE_NOW=$((T0 + 25 * 3600))
mac_ops_trash_expire >/dev/null 2>&1
assert_eq "$(in_trash d1.txt)" "kept" "kept past the postponement by the refusal"
export MAC_OPS_VERSION=1.8.0
_MAC_OPS_TRASH_VERSION_CHECKED=0
FAKE_NOW=$((T0 + 3600 + 72 * 3600))
out=$(mac_ops_trash_expire 2>&1)
assert_eq "$(in_trash d1.txt)" "purged" "purged at the refusal's expiry, not postponed again"
assert_not_contains "${out}" "mac-ops changed" "no second notice"
assert_eq "$(notify_count)" "1" "one notification in all"
assert_eq "$(cat "${f}")" "fresh" "live copy never touched"

print "[TEST] postponement write fails on every pass: bounded, no notices"
reset_trash
trash_item old.txt; trash_item d1.txt
set_expire "${HOME}/w/old.txt" "$(iso $((T0 - 30 * 3600)))"     # due 30h ago
set_expire "${HOME}/w/d1.txt" "$(iso $((T0 - 3600)))"           # due 1h ago
print "1.5.1" > "${STATE_FILE}"
functions[_real_index_write]="${functions[_mac_ops_index_write]}"
_mac_ops_index_write() { [[ -n "${MAC_OPS_VERSION:-}" ]] && return 1; _real_index_write "$@"; }
: > "${TEST_TMPDIR}/passes.log"
GONE_AT=""
hourly_passes 0 0 1.6.0
assert_eq "$(in_trash old.txt)" "purged" "record due 30h ago purged on pass 1, as before"
assert_eq "$(in_trash d1.txt)" "kept" "record due 1h ago kept on pass 1"
hourly_passes 1 29 1.6.0
functions[_mac_ops_index_write]="${functions[_real_index_write]}"
assert_eq "${GONE_AT}" "23" "record due 1h ago purged at the first pass 24h past due"
assert_eq "$(notify_count)" "0" "30 failing passes: no notification"
assert_not_contains "$(cat "${TEST_TMPDIR}/passes.log")" "[WARN] mac-ops changed" "30 failing passes: no WARN notice"
assert_eq "$(grep -c 'could not be saved' "${TEST_TMPDIR}/passes.log")" "24" "one ERROR per pass with a due record (passes 1-24), none after"
assert_eq "$(cat "${STATE_FILE}")" "1.6.0" "version recorded once nothing is left to postpone"

print "[TEST] MAC_OPS_VERSION unset (library on its own): behaviour as before"
reset_trash
three_records
FAKE_NOW=${T0}
out=$(mac_ops_trash_expire 2>&1)
assert_not_contains "${out}" "mac-ops changed" "no notice"
assert_eq "$(in_trash due.txt)" "purged" "due record purged as before"
assert_eq "$([[ -e "${STATE_FILE}" ]] && print exists || print absent)" "absent" "no state file"

print "[TEST] version check survives ERR_EXIT"
reset_trash
three_records
print "1.5.1" > "${STATE_FILE}"
FAKE_NOW=${T0}
out=$( (setopt ERR_EXIT; export MAC_OPS_VERSION=1.6.0; mac_ops_trash_expire >/dev/null 2>&1; print survived) )
assert_eq "${out}" "survived" "version-change pass under ERR_EXIT completes"

# --- Teardown ---
chmod -R u+rwx "${TEST_TMPDIR}" 2>/dev/null
rm -rf -- "${TEST_TMPDIR}"

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
(( TESTS_FAILED == 0 ))
