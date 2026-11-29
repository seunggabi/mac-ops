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

PC="${HOME}/.cache/pre-commit"
DANGLING="${PC}/repoabc/py_env-python3.11"
HEALTHY="${PC}/repodef/py_env-python3.12"
NOCFG="${PC}/repoghi/py_env-python3.10"
MISSING_PY="/opt/homebrew/opt/python@3.11/bin/python3.11"
REAL_PY="${TEST_TMPDIR}/interp/python3.12"

build_venvs() {
    char_discard "${HOME}/.cache"
    # Dangling: pyvenv.cfg and a bin/python symlink to a removed interpreter
    make_file "${DANGLING}/pyvenv.cfg"
    make_file "${DANGLING}/lib/site-packages/pkg/a" 16
    mkdir -p "${DANGLING}/bin"
    command ln -s "${MISSING_PY}" "${DANGLING}/bin/python"
    # Healthy: the symlink resolves
    make_file "${REAL_PY}"
    make_file "${HEALTHY}/pyvenv.cfg"
    mkdir -p "${HEALTHY}/bin"
    command ln -s "${REAL_PY}" "${HEALTHY}/bin/python"
    # Not a venv: dangling symlink but no pyvenv.cfg
    mkdir -p "${NOCFG}/bin"
    command ln -s "${MISSING_PY}" "${NOCFG}/bin/python"
    DANGLING_BYTES=$(char_du_bytes "${DANGLING}")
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
        && -L "${HEALTHY}/bin/python" && -L "${NOCFG}/bin/python" ]] && print ok
}

build_venvs
WANT_LINE="[INFO] Dangling virtualenv: ${DANGLING}, $(mac_ops_format_bytes ${DANGLING_BYTES}) (interpreter missing: ${MISSING_PY}; pre-commit rebuilds it on the next 'pre-commit run'; reported only, never moved)"

for mode in true false; do
    print "[TEST] dangling venv report (dry-run=${mode})"
    build_venvs
    MAC_OPS_DRY_RUN=${mode} char_case case_venvs
    assert_no_unexpected "dry-run=${mode}"
    assert_contains "${CASE_OUT}" "${WANT_LINE}" "dry-run=${mode}: dangling pre-commit env reported with size and missing interpreter"
    assert_contains "${CASE_OUT}" "[INFO] Dangling virtualenvs: 1, $(mac_ops_format_bytes ${DANGLING_BYTES}) (reported only, never moved)" "dry-run=${mode}: summary line"
    assert_not_contains "${CASE_OUT}" "${HEALTHY}" "dry-run=${mode}: healthy venv not reported"
    assert_not_contains "${CASE_OUT}" "${NOCFG}" "dry-run=${mode}: directory without pyvenv.cfg not reported"
    assert_eq "${CASE_MOVES}|${CASE_COUNTERS}" "|0 0 0 0" "dry-run=${mode}: nothing handed to the trash, nothing counted"
    assert_eq "$(venvs_untouched)" "ok" "dry-run=${mode}: fixture untouched"
    print ""
done

print "[TEST] no pre-commit root"
char_discard "${HOME}/.cache"
MAC_OPS_DRY_RUN=false char_case case_venvs
assert_no_unexpected "no root"
assert_not_contains "${CASE_OUT}" "Dangling virtualenv" "no root: nothing reported"
print ""

print "[TEST] mac_ops_dev_cleanup real mode, real trash"
build_venvs
MAC_OPS_DRY_RUN=false char_case case_entry_real_trash
assert_no_unexpected "entry real"
assert_contains "${CASE_OUT}" "${WANT_LINE}" "entry real: dangling env reported"
assert_eq "${CASE_COUNTERS}" "0 0 0 0" "entry real: nothing counted"
assert_eq "$(venvs_untouched)" "ok" "entry real: fixture untouched"
assert_eq "$(command find "${MAC_OPS_TRASH_DIR}" -mindepth 1 2>/dev/null | head -1)" "" "entry real: trash is empty"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
