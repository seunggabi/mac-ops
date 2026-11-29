#!/bin/zsh
# =============================================================================
# mac-ops: purge --all (#89)
# "mac-ops purge --all" deletes every item in the trash, after a summary and a
# typed "yes", only in a terminal, under the run lock. Plain "purge" still
# deletes only expired items.
# Everything runs in a mktemp -d fixture: HOME and every MAC_OPS_* root are
# inside it, checked before anything is sourced or run. The terminal is a
# real pty from script(1); the answer is written to it once the command holds
# the run lock (it takes the lock before it prompts).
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
mkdir -p "${HOME}/w" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"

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
        print -r -- "$1" | sed 's/^/        | /' | head -30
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

# --- Module loading (fixtures only; the command under test is bin/mac-ops) ---
source "${MAC_OPS_ROOT}/lib/core/config.zsh"
source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"
source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
source "${MAC_OPS_ROOT}/lib/core/disk.zsh"
source "${MAC_OPS_ROOT}/lib/utils/format.zsh"
mac_ops_init_dirs

# The trash the command will use is the fixture's (checked once more, now
# that config.zsh has resolved it)
if [[ "${MAC_OPS_TRASH_DIR}" != "${TEST_TMPDIR}/"?* || "${MAC_OPS_LOCK_FILE}" != "${TEST_TMPDIR}/"?* ]]; then
    print "[ABORT] the resolved trash or lock is outside the fixture: ${MAC_OPS_TRASH_DIR} ${MAC_OPS_LOCK_FILE}"
    exit 1
fi

iso() { command date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ'; }
NOW=$(command date +%s)
NAMES=(live expired refused postponed noexpiry)

# --- Helpers ---
key_for() {
    local k
    REPLY=""
    _mac_ops_index_read
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        [[ "${_MAC_OPS_IDX_ORIG[${k}]}" == "$1" ]] && REPLY="${k}"
    done
    return 0
}
index_count() { _mac_ops_index_read; print -r -- "${#_MAC_OPS_IDX_KEYS[@]}"; }
in_trash() { [[ -e "${MAC_OPS_TRASH_DIR}${HOME}/w/$1" ]] && print kept || print gone; }
trash_state() {   # "name=kept|gone ..." for every fixture item
    local n s=""
    for n in "${NAMES[@]}"; do s+="${n}=$(in_trash "${n}") "; done
    print -r -- "${s% }"
}
ALL_KEPT="live=kept expired=kept refused=kept postponed=kept noexpiry=kept"

# Five records: live (default expiry), expired, a refused restore (expiry in
# the future), a version-postponed one (expiry in the future) and one without
# a valid expire_after
build_trash() {
    local n k
    chmod -R u+rwx "${MAC_OPS_TRASH_DIR}" "${HOME}/w" 2>/dev/null
    rm -rf -- "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    rm -f -- "${MAC_OPS_LOCK_FILE}"
    mkdir -p "${MAC_OPS_TRASH_DIR}" "${HOME}/w"
    _mac_ops_index_reset
    _mac_ops_index_write
    for n in "${NAMES[@]}"; do
        print -r -- "data ${n}" > "${HOME}/w/${n}"
        mac_ops_trash_move "${HOME}/w/${n}" "test" "mod-t" >/dev/null 2>&1
    done
    _mac_ops_index_read
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        case "${_MAC_OPS_IDX_ORIG[${k}]:t}" in
            expired)   _MAC_OPS_IDX_EXPIRE[${k}]="$(iso $((NOW - 3600)))" ;;
            refused)   _MAC_OPS_IDX_REFUSED[${k}]="$(iso "${NOW}")"
                       _MAC_OPS_IDX_EXPIRE[${k}]="$(iso $((NOW + 86400)))" ;;
            postponed) _MAC_OPS_IDX_VPOSTPONED[${k}]="$(iso "${NOW}")"
                       _MAC_OPS_IDX_EXPIRE[${k}]="$(iso $((NOW + 86400)))" ;;
            noexpiry)  _MAC_OPS_IDX_EXPIRE[${k}]="" ;;
        esac
    done
    _mac_ops_index_write
}

# Run bin/mac-ops in a pty. <answer>: yes | no | empty | eof | none.
# The answer is written once the command holds the run lock (at most 10 s),
# so it reaches the prompt rather than the pty before the command started.
# "none" writes nothing and does not wait (commands that never prompt).
# Sets PTY_RC and PTY_OUT.
run_pty() {
    local answer="$1"
    shift
    local out_file="${TEST_TMPDIR}/pty.out"
    {
        if [[ "${answer}" != none ]]; then
            local i=0
            while [[ ! -e "${MAC_OPS_LOCK_FILE}" ]] && (( i < 100 )); do
                /bin/sleep 0.1
                i=$((i + 1))
            done
            /bin/sleep 0.3
            case "${answer}" in
                yes)   print -r -- "yes" ;;
                no)    print -r -- "no" ;;
                empty) print -r -- "" ;;
                eof)   : ;;
            esac
        fi
        /bin/sleep 0.5
    } | script -q /dev/null zsh "${MAC_OPS_ROOT}/bin/mac-ops" "$@" > "${out_file}" 2>&1
    PTY_RC=$?
    PTY_OUT=$(<"${out_file}")
}

# Record the current version once on an empty trash, so plain purge applies
# no version-change postponement to the fixtures
zsh "${MAC_OPS_ROOT}/bin/mac-ops" purge </dev/null >/dev/null 2>&1

# =============================================================================
print "[TEST] purge --all, answer yes: every item deleted, index empty"
build_trash
assert_eq "$(index_count)" "5" "fixture: 5 records"
run_pty yes purge --all
assert_eq "${PTY_RC}" "0" "yes: exit 0"
assert_contains "${PTY_OUT}" "Items:   5 (4 not expired yet, 1 restore refused)" "summary: count, not yet expired, refused"
assert_contains "${PTY_OUT}" "Size:    " "summary: total size"
assert_contains "${PTY_OUT}" "Oldest:  " "summary: oldest item"
assert_contains "${PTY_OUT}" "Newest:  " "summary: newest item"
assert_contains "${PTY_OUT}" "items whose restore was refused" "prompt says refused restores are deleted too"
assert_contains "${PTY_OUT}" "kept past their expiry are" "prompt says kept items are deleted too"
assert_contains "${PTY_OUT}" "Type yes to delete all 5 items permanently: " "prompt asks for yes"
assert_contains "${PTY_OUT}" "Purge --all completed: 5 items deleted" "completion message"
assert_eq "$(trash_state)" "live=gone expired=gone refused=gone postponed=gone noexpiry=gone" "yes: every item deleted"
assert_eq "$(index_count)" "0" "yes: index is empty"
assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print released)" "released" "yes: run lock released"

# =============================================================================
print "[TEST] purge --all, any other answer: nothing deleted, exit 1"
for answer in no empty eof; do
    build_trash
    run_pty "${answer}" purge --all
    assert_eq "${PTY_RC}" "1" "${answer}: exit 1"
    assert_contains "${PTY_OUT}" "Aborted: nothing was deleted." "${answer}: aborted"
    assert_eq "$(trash_state)" "${ALL_KEPT}" "${answer}: every item kept"
    assert_eq "$(index_count)" "5" "${answer}: index unchanged"
    assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print released)" "released" "${answer}: run lock released"
done
# Only the exact word: "YES" and " yes" are not it
for answer in YES " yes"; do
    build_trash
    out_file="${TEST_TMPDIR}/pty.out"
    {
        i=0
        while [[ ! -e "${MAC_OPS_LOCK_FILE}" ]] && (( i < 100 )); do /bin/sleep 0.1; i=$((i + 1)); done
        /bin/sleep 0.3
        print -r -- "${answer}"
        /bin/sleep 0.5
    } | script -q /dev/null zsh "${MAC_OPS_ROOT}/bin/mac-ops" purge --all > "${out_file}" 2>&1
    rc=$?
    assert_eq "${rc}" "1" "'${answer}': exit 1"
    assert_eq "$(trash_state)" "${ALL_KEPT}" "'${answer}': every item kept"
done

# =============================================================================
print "[TEST] purge --all without a terminal is refused"
build_trash
rc=0; out=$(print yes | zsh "${MAC_OPS_ROOT}/bin/mac-ops" purge --all 2>&1) || rc=$?
assert_eq "${rc}" "1" "piped stdin and stdout: exit 1"
assert_contains "${out}" "needs a terminal" "piped: says it needs a terminal"
assert_not_contains "${out}" "Type yes" "piped: no prompt"
assert_eq "$(trash_state)" "${ALL_KEPT}" "piped: every item kept"
# stdin a terminal, stdout a file
rc=0
print yes | script -q /dev/null zsh -c 'zsh "$1" purge --all > "$2" 2>&1' _ \
    "${MAC_OPS_ROOT}/bin/mac-ops" "${TEST_TMPDIR}/stdout-file.out" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "1" "stdout not a terminal: exit 1"
assert_contains "$(<"${TEST_TMPDIR}/stdout-file.out")" "needs a terminal" "stdout not a terminal: refused"
assert_eq "$(trash_state)" "${ALL_KEPT}" "stdout not a terminal: every item kept"
assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print none)" "none" "refused before taking the run lock"

# =============================================================================
print "[TEST] purge --all --dry-run prints the summary only"
build_trash
cp "${MAC_OPS_TRASH_DIR}/.index.json" "${TEST_TMPDIR}/index.before"
run_pty none purge --all --dry-run
assert_eq "${PTY_RC}" "0" "dry-run: exit 0"
assert_contains "${PTY_OUT}" "Items:   5" "dry-run: summary printed"
assert_contains "${PTY_OUT}" "[DRY_RUN] Nothing was deleted." "dry-run: says nothing was deleted"
assert_not_contains "${PTY_OUT}" "Type yes" "dry-run: no prompt"
assert_eq "$(trash_state)" "${ALL_KEPT}" "dry-run: every item kept"
assert_eq "$(cmp -s "${MAC_OPS_TRASH_DIR}/.index.json" "${TEST_TMPDIR}/index.before" && print same || print changed)" "same" "dry-run: index byte-identical"
assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print none)" "none" "dry-run: no run lock taken"

# =============================================================================
print "[TEST] purge --all is refused while a run holds the run lock"
build_trash
_mac_ops_lock_pid_start "$$"
print -r -- "$$ ${REPLY}" > "${MAC_OPS_LOCK_FILE}"
run_pty yes purge --all
assert_eq "${PTY_RC}" "1" "lock held: exit 1"
assert_contains "${PTY_OUT}" "Nothing was deleted: run PID $$ holds the run lock" "lock held: names the holder"
assert_not_contains "${PTY_OUT}" "Type yes" "lock held: no prompt"
assert_eq "$(trash_state)" "${ALL_KEPT}" "lock held: every item kept"
assert_eq "$(<"${MAC_OPS_LOCK_FILE}")" "$$ ${REPLY}" "lock held: the holder's lock is untouched"
rm -f -- "${MAC_OPS_LOCK_FILE}"

# =============================================================================
print "[TEST] purge --all on an empty trash: nothing to confirm"
build_trash
chmod -R u+rwx "${MAC_OPS_TRASH_DIR}" 2>/dev/null
rm -rf -- "${MAC_OPS_TRASH_DIR}"
mkdir -p "${MAC_OPS_TRASH_DIR}"
_mac_ops_index_reset
_mac_ops_index_write
run_pty none purge --all
assert_eq "${PTY_RC}" "0" "empty: exit 0"
assert_contains "${PTY_OUT}" "Trash is empty: nothing to delete." "empty: says so"
assert_not_contains "${PTY_OUT}" "Type yes" "empty: no prompt"
assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print released)" "released" "empty: run lock released"

# =============================================================================
print "[TEST] purge --all: a file the index does not list is indexed and kept"
build_trash
mkdir -p "${MAC_OPS_TRASH_DIR}${HOME}/stray"
print -r -- "stray" > "${MAC_OPS_TRASH_DIR}${HOME}/stray/file"
run_pty yes purge --all
assert_eq "${PTY_RC}" "0" "stray: exit 0 (every confirmed item deleted)"
assert_eq "$(trash_state)" "live=gone expired=gone refused=gone postponed=gone noexpiry=gone" "stray: confirmed items deleted"
assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}${HOME}/stray/file" ]] && print kept || print gone)" "kept" "stray: the unlisted file is kept"
assert_contains "${PTY_OUT}" "not in the index were indexed by this pass and kept" "stray: says it was kept"

# =============================================================================
print "[TEST] --all is only valid with purge"
rc=0; out=$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" status --all </dev/null 2>&1) || rc=$?
assert_eq "${rc}" "1" "status --all: exit 1"
assert_contains "${out}" "--all is only valid with purge" "status --all: error"

# =============================================================================
print "[TEST] plain purge still deletes only expired items"
build_trash
rc=0; out=$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" purge </dev/null 2>&1) || rc=$?
assert_eq "${rc}" "0" "purge: exit 0"
assert_eq "$(trash_state)" "live=kept expired=gone refused=kept postponed=kept noexpiry=kept" "purge: only the expired item is deleted"
assert_eq "$(index_count)" "4" "purge: 4 records left"
assert_contains "${out}" "Expiration completed: 1 items deleted" "purge: its own completion message"
assert_not_contains "${out}" "Type yes" "purge: no prompt"
key_for "${HOME}/w/noexpiry"
assert_eq "$([[ -n "${_MAC_OPS_IDX_EXPIRE[${REPLY}]}" ]] && print restamped || print empty)" "restamped" "purge: the record without an expiry is re-stamped, not deleted"

# =============================================================================
print "[TEST] help and README"
out=$(zsh "${MAC_OPS_ROOT}/bin/mac-ops" help </dev/null 2>&1)
assert_contains "${out}" "purge --all      Delete EVERY item in the trash" "help: purge --all deletes everything"
assert_contains "${out}" "asks you to type yes" "help: asks for confirmation"
assert_not_contains "${out}" "no command empties the whole trash" "help: old sentence gone"
out=$(<"${MAC_OPS_ROOT}/README.md")
assert_contains "${out}" '`purge --all`' "README: command reference names purge --all"
assert_not_contains "${out}" "No command empties the whole trash" "README: old sentence gone"

# --- Teardown ---
chmod -R u+rwx "${TEST_TMPDIR}" 2>/dev/null
rm -rf -- "${TEST_TMPDIR}"

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
(( TESTS_FAILED == 0 ))
