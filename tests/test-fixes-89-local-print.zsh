#!/bin/zsh
# =============================================================================
# mac-ops: a value-less "local name" inside a loop prints "name=value" (#89)
# In zsh, "local x" with no value, run again in the same function call once
# x is set, prints "x=<value>" on stdout. cache-cleanup printed
# "find_result='<mtime> <count>'" for every bundle after the first, and
# monitor kill printed "gb=<n>" for every 1 GB+ process after the first.
# The cache case runs "bin/mac-ops run --dry-run --module=cache" over three
# old fixture bundles; the monitor case runs mac_ops_monitor_kill with a fake
# ps (two 2 GB processes) and "q" as the answer, so nothing is signalled.
# Both assert that no output line looks like "name=value".
# Everything runs in a mktemp -d fixture: HOME and every MAC_OPS_* root are
# inside it, checked before anything runs.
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
# Lines of the form name=value (what zsh prints for a re-run "local name")
assignment_lines() {
    print -r -- "$1" | grep -E '^[A-Za-z_][A-Za-z0-9_]*='
}

print "=== mac-ops #89 local re-declaration print tests ==="
print ""

# -----------------------------------------------------------------------------
print "[TEST] cache_dry_run_prints_no_assignments"
# Three bundles of apps that are not installed, untouched since 2020
for _b in com.example.alpha com.example.beta com.example.gamma; do
    mkdir -p "${HOME}/Library/Caches/${_b}"
    head -c 4096 /dev/zero > "${HOME}/Library/Caches/${_b}/data.bin"
    find "${HOME}/Library/Caches/${_b}" -exec touch -t 202001010000 {} +
done
unset _b
out=$("${MAC_OPS_ROOT}/bin/mac-ops" run --dry-run --module=cache 2>/dev/null)
assert_eq "$(print -r -- "${out}" | grep -c 'Will move to trash: .*/com\.example\.')" "3" \
    "the dry run reaches all three fixture bundles"
assert_eq "$(assignment_lines "${out}")" "" "cache dry run: no name=value line on stdout"
assert_eq "$(find "${HOME}/Library/Caches" -name data.bin | grep -c .)" "3" \
    "dry run: the fixture bundles are still in place"
print ""

# -----------------------------------------------------------------------------
print "[TEST] monitor_kill_list_prints_no_assignments"
fx="${TEST_TMPDIR}/fx"
mkdir -p "${fx}"
: > "${fx}/kills"
out=$(print q | zsh -f -c '
    setopt ERR_EXIT
    MAC_OPS_ROOT="$1"; kills="$2"
    for f in core/config core/logger core/safety utils/format utils/security-keywords modules/monitor; do
        source "${MAC_OPS_ROOT}/lib/${f}.zsh" || exit 9
    done
    ps() {
        if [[ "$1" == "-eo" ]]; then
            print -r -- "  PID    RSS  %CPU COMM"
            print -r -- "  202 2097152  1.0 /usr/local/bin/example-one"
            print -r -- "  303 2097152  1.0 /usr/local/bin/example-two"
            return 0
        fi
        print -r -- "UNEXPECTED_PS $*"; return 1
    }
    kill() { print -r -- "$*" >> "${kills}"; return 0; }
    [[ "$(whence -w kill)" == "kill: function" && "$(whence -w ps)" == "ps: function" ]] || { print REAL_KILL_OR_PS; exit 9; }
    mac_ops_monitor_kill 500
' _ "${MAC_OPS_ROOT}" "${fx}/kills" 2>&1)
assert_eq "$(print -r -- "${out}" | grep -c -E 'REAL_KILL_OR_PS|UNEXPECTED_PS')" "0" "kill and ps are test functions"
assert_eq "$(print -r -- "${out}" | grep -c 'example-')" "2" "both 2 GB processes are listed"
assert_eq "$(assignment_lines "${out}")" "" "monitor kill list: no name=value line"
assert_eq "$(grep -c . "${fx}/kills")" "0" "answer q: nothing signalled"
print ""

# --- Teardown (no rm -rf: move the fixture under /tmp) ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null

print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

[[ ${TESTS_FAILED} -eq 0 ]]
