#!/bin/zsh
# =============================================================================
# mac-ops: dev-cleanup reports virtualenvs whose interpreter is gone (#116)
# Report only: a pre-commit environment whose bin/python symlink is dangling
# is logged with its size and the missing interpreter, and never handed to
# the trash. A healthy venv and a directory without pyvenv.cfg are not
# reported. Everything runs in a mktemp -d fixture with the characterization
# stubs; the file aborts when HOME is the real home directory.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Isolation: drop inherited settings, point everything into a fixture ---
for _v in ${(k)parameters[(I)MAC_OPS_*]} ${(k)parameters[(I)_MAC_OPS_*]}; do unset "${_v}"; done
unset _v
# pre-commit's own location settings would point the scan outside the fixture
unset PRE_COMMIT_HOME XDG_CACHE_HOME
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
    utils/format utils/security-keywords utils/running modules/tmp-cleanup modules/dev-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

print "=== mac-ops #116: dangling virtualenv report ==="
print ""

MISSING_PY="/opt/homebrew/opt/python@3.11/bin/python3.11"
REAL_PY="${TEST_TMPDIR}/interp/python3.12"

# Fixture venvs under the pre-commit home <root>
set_root() {
    PC="$1"
    DANGLING="${PC}/repoabc/py_env-python3.11"
    CHAIN="${PC}/repojkl/py_env-python3"
    HEALTHY="${PC}/repodef/py_env-python3.12"
    NOCFG="${PC}/repoghi/py_env-python3.10"
}

discard_roots() {
    char_discard "${HOME}/.cache"; char_discard "${TEST_TMPDIR}/pc-home"; char_discard "${TEST_TMPDIR}/xdg"
}

build_venvs() {
    discard_roots
    # Dangling: pyvenv.cfg and a bin/python symlink to a removed interpreter
    make_file "${DANGLING}/pyvenv.cfg"
    make_file "${DANGLING}/lib/site-packages/pkg/a" 16
    mkdir -p "${DANGLING}/bin"
    command ln -s "${MISSING_PY}" "${DANGLING}/bin/python"
    # Link chain: python -> python3.11 (relative) -> removed interpreter
    make_file "${CHAIN}/pyvenv.cfg"
    mkdir -p "${CHAIN}/bin"
    command ln -s python3.11 "${CHAIN}/bin/python"
    command ln -s "${MISSING_PY}" "${CHAIN}/bin/python3.11"
    # Healthy: the symlink resolves
    make_file "${REAL_PY}"
    make_file "${HEALTHY}/pyvenv.cfg"
    mkdir -p "${HEALTHY}/bin"
    command ln -s "${REAL_PY}" "${HEALTHY}/bin/python"
    # Not a venv: dangling symlink but no pyvenv.cfg
    mkdir -p "${NOCFG}/bin"
    command ln -s "${MISSING_PY}" "${NOCFG}/bin/python"
    DANGLING_BYTES=$(char_du_bytes "${DANGLING}")
    CHAIN_BYTES=$(char_du_bytes "${CHAIN}")
}

case_venvs() {
    char_record_trash
    _mac_ops_dev_dangling_venvs
}

# Full module with the real mac_ops_trash_move: nothing reaches the trash
case_entry_real_trash() {
    mac_ops_dev_cleanup
}

venvs_untouched() {
    [[ -f "${DANGLING}/pyvenv.cfg" && -L "${DANGLING}/bin/python" && -f "${DANGLING}/lib/site-packages/pkg/a" \
        && -L "${CHAIN}/bin/python" && -L "${CHAIN}/bin/python3.11" \
        && -L "${HEALTHY}/bin/python" && -L "${NOCFG}/bin/python" ]] && print ok
}

# Per-venv line: INFO in dry-run, DEBUG in a real run
venv_line() {
    local level=DEBUG
    [[ "$1" == true ]] && level=INFO
    print -r -- "[${level}] Dangling virtualenv: $2, $(mac_ops_format_bytes $3) (interpreter missing: ${MISSING_PY}; pre-commit rebuilds it on the next 'pre-commit run'; reported only, never moved)"
}

# Usage: check_report <label> <dry-run> <case function>
check_report() {
    local label="$1" mode="$2"
    build_venvs
    MAC_OPS_DRY_RUN=${mode} char_case "$3"
    assert_no_unexpected "${label}"
    assert_contains "${CASE_OUT}" "$(venv_line ${mode} "${DANGLING}" ${DANGLING_BYTES})" "${label}: dangling env reported with size and missing interpreter"
    assert_contains "${CASE_OUT}" "$(venv_line ${mode} "${CHAIN}" ${CHAIN_BYTES})" "${label}: link chain reported with the missing end of the chain"
    assert_contains "${CASE_OUT}" "[INFO] Dangling virtualenvs (pre-commit): 2, $(mac_ops_format_bytes $((DANGLING_BYTES + CHAIN_BYTES))) in ${PC} (reported only, never moved; 'pre-commit run' rebuilds them)" "${label}: summary line at INFO"
    assert_not_contains "${CASE_OUT}" "${HEALTHY}" "${label}: healthy venv not reported"
    assert_not_contains "${CASE_OUT}" "${NOCFG}" "${label}: directory without pyvenv.cfg not reported"
    assert_eq "${CASE_COUNTERS}" "0 0 0 0" "${label}: nothing counted"
    assert_eq "$(venvs_untouched)" "ok" "${label}: fixture untouched"
}

set_root "${HOME}/.cache/pre-commit"
for mode in true false; do
    print "[TEST] dangling venv report, default root (dry-run=${mode})"
    check_report "default dry-run=${mode}" ${mode} case_venvs
    assert_eq "${CASE_MOVES}" "" "default dry-run=${mode}: nothing handed to the trash"
    print ""
done

print "[TEST] real run: per-venv lines are DEBUG only"
build_venvs
MAC_OPS_DRY_RUN=false char_case case_venvs
assert_not_contains "${CASE_OUT}" "[INFO] Dangling virtualenv: " "real: no per-venv INFO line"
print ""

print "[TEST] PRE_COMMIT_HOME"
set_root "${TEST_TMPDIR}/pc-home"
PRE_COMMIT_HOME="${PC}"
check_report "PRE_COMMIT_HOME" false case_venvs
assert_eq "${CASE_MOVES}" "" "PRE_COMMIT_HOME: nothing handed to the trash"
unset PRE_COMMIT_HOME
print ""

print "[TEST] XDG_CACHE_HOME"
set_root "${TEST_TMPDIR}/xdg/pre-commit"
XDG_CACHE_HOME="${TEST_TMPDIR}/xdg"
check_report "XDG_CACHE_HOME" true case_venvs
unset XDG_CACHE_HOME
print ""

print "[TEST] no pre-commit root"
discard_roots
MAC_OPS_DRY_RUN=false char_case case_venvs
assert_no_unexpected "no root"
assert_not_contains "${CASE_OUT}" "Dangling virtualenv" "no root: nothing reported"
print ""

print "[TEST] mac_ops_dev_cleanup real mode, real trash"
set_root "${HOME}/.cache/pre-commit"
check_report "entry real" false case_entry_real_trash
assert_eq "$(command find "${MAC_OPS_TRASH_DIR}" -mindepth 1 2>/dev/null | head -1)" "" "entry real: trash is empty"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
