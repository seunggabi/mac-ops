#!/bin/zsh
# =============================================================================
# mac-ops: dev-cleanup reports tool virtualenvs whose interpreter is gone (#136)
# Report only: a venv under a tool's default root (pipx, poetry,
# pyenv-virtualenv, virtualenvwrapper, uv tool, hatch) whose bin/python
# symlink is dangling is logged with its size, tool and the missing
# interpreter, and never handed to the trash. A live venv next to it is not
# reported. Everything runs in a mktemp -d fixture with the characterization
# stubs; the file aborts when HOME is the real home directory.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Isolation: drop inherited settings, point everything into a fixture ---
for _v in ${(k)parameters[(I)MAC_OPS_*]} ${(k)parameters[(I)_MAC_OPS_*]}; do unset "${_v}"; done
unset _v
# the tools' own location settings would point the scan outside the fixture
unset PRE_COMMIT_HOME XDG_CACHE_HOME XDG_DATA_HOME PIPX_HOME POETRY_VIRTUALENVS_PATH \
    POETRY_CACHE_DIR PYENV_ROOT WORKON_HOME UV_TOOL_DIR HATCH_DATA_DIR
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

print "=== mac-ops #136: dangling tool virtualenv report ==="
print ""

MISSING_PY="/opt/homebrew/opt/python@3.11/bin/python3.11"
REAL_PY="${TEST_TMPDIR}/interp/python3.12"
make_file "${REAL_PY}"
FIX="${TEST_TMPDIR}/fix"

typeset -a DANGLING_VENVS DANGLING_TOOLS LIVE_VENVS

# Usage: add_venv <tool> <venv dir> <dangling|live>
add_venv() {
    make_file "$2/pyvenv.cfg"
    mkdir -p "$2/bin"
    if [[ "$3" == dangling ]]; then
        make_file "$2/lib/site-packages/pkg/a" 8
        command ln -s "${MISSING_PY}" "$2/bin/python"
        DANGLING_VENVS+=("$2"); DANGLING_TOOLS+=("$1")
    else
        command ln -s "${REAL_PY}" "$2/bin/python"
        LIVE_VENVS+=("$2")
    fi
}

reset_fixture() {
    char_discard "${HOME}"; char_discard "${FIX}"
    mkdir -p "${HOME}"
    DANGLING_VENVS=(); DANGLING_TOOLS=(); LIVE_VENVS=()
}

# One dangling and one live venv per default location
build_defaults() {
    reset_fixture
    local as="${HOME}/Library/Application Support"
    add_venv pipx "${HOME}/.local/pipx/venvs/black" dangling
    add_venv pipx "${HOME}/.local/pipx/venvs/isort" live
    add_venv pipx "${as}/pipx/venvs/ruff" dangling
    add_venv pipx "${as}/pipx/venvs/mypy" live
    add_venv poetry "${HOME}/Library/Caches/pypoetry/virtualenvs/app-AbCd1234-py3.11" dangling
    add_venv poetry "${HOME}/Library/Caches/pypoetry/virtualenvs/app-EfGh5678-py3.12" live
    add_venv pyenv-virtualenv "${HOME}/.pyenv/versions/3.11.9/envs/work311" dangling
    add_venv pyenv-virtualenv "${HOME}/.pyenv/versions/3.12.4/envs/work312" live
    # pyenv-virtualenv's short entry is a symlink to the envs/ one
    command ln -s 3.11.9/envs/work311 "${HOME}/.pyenv/versions/work311"
    add_venv virtualenvwrapper "${HOME}/.virtualenvs/old" dangling
    add_venv virtualenvwrapper "${HOME}/.virtualenvs/new" live
    add_venv "uv tool" "${HOME}/.local/share/uv/tools/httpie" dangling
    add_venv "uv tool" "${HOME}/.local/share/uv/tools/ruff" live
    add_venv hatch "${as}/hatch/env/virtual/proj/Xy12ab34/proj" dangling
    add_venv hatch "${as}/hatch/env/virtual/proj/Xy12ab34/lint" live
}

# One dangling and one live venv per location set through the environment
build_overrides() {
    reset_fixture
    add_venv pipx "${FIX}/pipx-home/venvs/black" dangling
    add_venv pipx "${FIX}/pipx-home/venvs/isort" live
    add_venv poetry "${FIX}/poetry-venvs/app-AbCd1234-py3.11" dangling
    add_venv poetry "${FIX}/poetry-venvs/app-EfGh5678-py3.12" live
    add_venv pyenv-virtualenv "${FIX}/pyenv/versions/3.11.9/envs/work311" dangling
    add_venv pyenv-virtualenv "${FIX}/pyenv/versions/3.12.4/envs/work312" live
    add_venv virtualenvwrapper "${FIX}/workon/old" dangling
    add_venv virtualenvwrapper "${FIX}/workon/new" live
    add_venv "uv tool" "${FIX}/uv-tools/httpie" dangling
    add_venv "uv tool" "${FIX}/uv-tools/ruff" live
    add_venv hatch "${FIX}/hatch-data/env/virtual/proj/Xy12ab34/proj" dangling
    add_venv hatch "${FIX}/hatch-data/env/virtual/proj/Xy12ab34/lint" live
}

# XDG_DATA_HOME moves the platformdirs pipx home and the uv data directory
build_xdg() {
    reset_fixture
    add_venv pipx "${FIX}/xdg-data/pipx/venvs/ruff" dangling
    add_venv pipx "${FIX}/xdg-data/pipx/venvs/mypy" live
    add_venv "uv tool" "${FIX}/xdg-data/uv/tools/httpie" dangling
    add_venv "uv tool" "${FIX}/xdg-data/uv/tools/ruff" live
}

case_tool_venvs() {
    char_record_trash
    _mac_ops_dev_dangling_tool_venvs
}

# Full module with the real mac_ops_trash_move: nothing reaches the trash
case_entry_real_trash() {
    mac_ops_dev_cleanup
}

fixture_untouched() {
    local v
    for v in "${DANGLING_VENVS[@]}" "${LIVE_VENVS[@]}"; do
        [[ -f "${v}/pyvenv.cfg" && -L "${v}/bin/python" ]] || { print -r -- "changed: ${v}"; return; }
    done
    for v in "${DANGLING_VENVS[@]}"; do
        [[ -f "${v}/lib/site-packages/pkg/a" ]] || { print -r -- "changed: ${v}"; return; }
    done
    print ok
}

# Usage: check_report <label> <dry-run> <case function>
check_report() {
    local label="$1" mode="$2" level=DEBUG i v total=0 sz
    [[ "${mode}" == true ]] && level=INFO
    MAC_OPS_DRY_RUN=${mode} char_case "$3"
    assert_no_unexpected "${label}"
    for i in {1..${#DANGLING_VENVS}}; do
        v="${DANGLING_VENVS[$i]}"
        sz=$(char_du_bytes "${v}")
        total=$((total + sz))
        assert_contains "${CASE_OUT}" "[${level}] Dangling virtualenv: ${v}, $(mac_ops_format_bytes ${sz}) (${DANGLING_TOOLS[$i]}; interpreter missing: ${MISSING_PY}; reported only, never moved)" "${label}: ${DANGLING_TOOLS[$i]} ${v:t} reported with size and missing interpreter"
        assert_eq "$(print -r -- "${CASE_OUT}" | grep -cF -- "Dangling virtualenv: ${v}, ")" "1" "${label}: ${v:t} reported once"
    done
    for v in "${LIVE_VENVS[@]}"; do
        assert_not_contains "${CASE_OUT}" "${v}" "${label}: live ${v:t} not reported"
    done
    assert_contains "${CASE_OUT}" "[INFO] Dangling virtualenvs (tools): ${#DANGLING_VENVS}, $(mac_ops_format_bytes ${total}) (reported only, never moved; reinstall the tool or recreate the venv)" "${label}: summary line at INFO"
    assert_eq "${CASE_COUNTERS}" "0 0 0 0" "${label}: nothing counted"
    assert_eq "${CASE_MOVES}" "" "${label}: nothing handed to the trash"
    assert_eq "$(fixture_untouched)" "ok" "${label}: fixture untouched"
}

for mode in true false; do
    print "[TEST] default locations (dry-run=${mode})"
    build_defaults
    check_report "default dry-run=${mode}" ${mode} case_tool_venvs
    assert_not_contains "${CASE_OUT}" "${HOME}/.pyenv/versions/work311," "default dry-run=${mode}: pyenv short symlink entry not reported"
    print ""
done

print "[TEST] real run: per-venv lines are DEBUG only"
build_defaults
MAC_OPS_DRY_RUN=false char_case case_tool_venvs
assert_not_contains "${CASE_OUT}" "[INFO] Dangling virtualenv: " "real: no per-venv INFO line"
print ""

print "[TEST] locations set through the environment"
build_overrides
PIPX_HOME="${FIX}/pipx-home" POETRY_VIRTUALENVS_PATH="${FIX}/poetry-venvs" PYENV_ROOT="${FIX}/pyenv" \
    WORKON_HOME="${FIX}/workon" UV_TOOL_DIR="${FIX}/uv-tools" HATCH_DATA_DIR="${FIX}/hatch-data" \
    check_report "overrides" false case_tool_venvs
print ""

print "[TEST] POETRY_CACHE_DIR"
reset_fixture
add_venv poetry "${FIX}/poetry-cache/virtualenvs/app-AbCd1234-py3.11" dangling
add_venv poetry "${FIX}/poetry-cache/virtualenvs/app-EfGh5678-py3.12" live
POETRY_CACHE_DIR="${FIX}/poetry-cache" check_report "POETRY_CACHE_DIR" true case_tool_venvs
print ""

print "[TEST] XDG_DATA_HOME"
build_xdg
XDG_DATA_HOME="${FIX}/xdg-data" check_report "XDG_DATA_HOME" true case_tool_venvs
print ""

print "[TEST] two roots on one directory: reported once"
reset_fixture
# poetry is scanned before virtualenvwrapper, so its label wins
add_venv poetry "${FIX}/shared/old" dangling
add_venv poetry "${FIX}/shared/new" live
WORKON_HOME="${FIX}/shared" POETRY_VIRTUALENVS_PATH="${FIX}/shared" check_report "shared root" true case_tool_venvs
print ""

print "[TEST] no tool root"
reset_fixture
MAC_OPS_DRY_RUN=true char_case case_tool_venvs
assert_no_unexpected "no root"
assert_not_contains "${CASE_OUT}" "Dangling virtualenv" "no root: nothing reported"
print ""

print "[TEST] mac_ops_dev_cleanup real mode, real trash"
build_defaults
check_report "entry real" false case_entry_real_trash
assert_eq "$(command find "${MAC_OPS_TRASH_DIR}" -mindepth 1 2>/dev/null | head -1)" "" "entry real: trash is empty"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
