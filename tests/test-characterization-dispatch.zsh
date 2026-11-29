#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): module dispatch (lib/core/dispatch.zsh)
# Which modules mac_ops_run_modules runs with no configuration, with each
# Enabled flag, from config.plist, and with --module=<name>; that file modules
# run before process modules; that a module's non-zero return is logged as a
# WARN and does not change the return value or stop other modules; how
# the counters of the parallel file modules are summed. The ten module
# functions are replaced by recorders, so no module code runs.
# This records what the code does today, right or wrong; lines marked
#   # characterization: current behaviour, see #60
# pin behaviour that looks like a defect and is not a requirement.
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
for _lib in core/config core/logger core/dispatch utils/format utils/parallel; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

print "=== mac-ops characterization: module dispatch ==="
print ""

DISPATCH_LOG="${TEST_TMPDIR}/dispatch.log"
typeset -A DISPATCH_RC
DISPATCH_RC=()
ALL_FUNCS=(mac_ops_cache_cleanup mac_ops_tmp_cleanup mac_ops_log_cleanup mac_ops_orphan_app_cleanup
    mac_ops_brew_cleanup mac_ops_dev_cleanup mac_ops_docker_cleanup mac_ops_browser_cleanup
    mac_ops_zombie_killer mac_ops_orphan_killer)
DEFAULT_FILE_FUNCS="mac_ops_cache_cleanup
mac_ops_tmp_cleanup
mac_ops_log_cleanup
mac_ops_orphan_app_cleanup"

# Every module function: record its name, add 2 / 100 / 1 to the counters
# (KILLED for process modules) and return DISPATCH_RC[<function>] (default 0)
install_recorders() {
    local f
    for f in "${ALL_FUNCS[@]}"; do
        eval "${f}() {
            print -r -- ${f} >> \"\${DISPATCH_LOG}\"
            MAC_OPS_CLEANED_COUNT=\$((MAC_OPS_CLEANED_COUNT + 2))
            MAC_OPS_CLEANED_BYTES=\$((MAC_OPS_CLEANED_BYTES + 100))
            MAC_OPS_DATA_MOVED_COUNT=\$((MAC_OPS_DATA_MOVED_COUNT + 1))
            [[ ${f} == *_killer ]] && MAC_OPS_KILLED_COUNT=\$((MAC_OPS_KILLED_COUNT + 1))
            return \${DISPATCH_RC[${f}]:-0}
        }"
    done
}

DISPATCH_TARGET=""
DISPATCH_ENV=""      # "VAR=value" exported before the configuration is loaded
DISPATCH_PLIST=""    # config.plist body (empty: no config file)
DISPATCH_RET=""
DISPATCH_N=0
case_dispatch() {
    local stats="${TEST_TMPDIR}/stats.${DISPATCH_N}"
    mkdir -p "${stats}"
    : > "${DISPATCH_LOG}"
    if [[ -n "${DISPATCH_PLIST}" ]]; then
        print -r -- "${DISPATCH_PLIST}" > "${MAC_OPS_CONFIG_FILE}"
    else
        [[ -e "${MAC_OPS_CONFIG_FILE}" ]] && command mv "${MAC_OPS_CONFIG_FILE}" "${DISCARD}/config.$((++_CHAR_DISCARD_N))"
    fi
    [[ -n "${DISPATCH_ENV}" ]] && export "${DISPATCH_ENV}"
    # Re-source the loader so it captures this case's environment
    source "${MAC_OPS_ROOT}/lib/core/config.zsh"
    mac_ops_load_config || print "LOAD_CONFIG_FAILED"
    install_recorders
    mac_ops_run_modules "${DISPATCH_TARGET}" "${stats}"
    print -r -- "RUN_MODULES_RC=$?"
}

# Usage: run_dispatch <target> <env assignment> <plist body>
run_dispatch() {
    DISPATCH_TARGET="$1" DISPATCH_ENV="$2" DISPATCH_PLIST="$3"
    DISPATCH_N=$((DISPATCH_N + 1))   # a fresh stats directory per case
    char_case case_dispatch
    DISPATCH_RET=$(print -r -- "${CASE_OUT}" | sed -n 's/^RUN_MODULES_RC=//p')
    RAN=$(<"${DISPATCH_LOG}")
}

# Pass when every file module of the run appears before every process module
assert_file_before_process() {
    local -a ran=("${(@f)RAN}")
    local i last_file=0 first_proc=0
    for (( i = 1; i <= ${#ran[@]}; i++ )); do
        if [[ "${ran[i]}" == *_killer ]]; then
            (( first_proc == 0 )) && first_proc=${i}
        else
            last_file=${i}
        fi
    done
    assert_eq "$(( first_proc == 0 || last_file < first_proc ))" "1" "$1: file modules run before process modules"
}

print "[TEST] dispatch_no_config"
run_dispatch "" "" ""
assert_no_unexpected "no config"
assert_set "${RAN}" "${DEFAULT_FILE_FUNCS}" "no config: exactly cache, tmp, log and orphan-app run"
assert_eq "${DISPATCH_RET}" "0" "no config: mac_ops_run_modules returns 0"
# Parallel subshells: their counters come back through the stats files (2/100/1 each),
# KILLED_COUNT is not part of the stats file
assert_eq "${CASE_COUNTERS}" "8 400 0 4" "no config: summed counters (cleaned bytes killed data)"
for cfg in brew-cleanup dev-cleanup docker-cleanup browser-cleanup zombie-killer orphan-killer; do
    assert_contains "${CASE_OUT}" "Module ${cfg} is disabled, skipped." "no config: ${cfg} disabled line"
done
print ""

print "[TEST] dispatch_enabled_flags"
typeset -A FLAG_FUNC
FLAG_FUNC=(BREW_CLEANUP mac_ops_brew_cleanup DEV_CLEANUP mac_ops_dev_cleanup
    DOCKER_CLEANUP mac_ops_docker_cleanup BROWSER_CLEANUP mac_ops_browser_cleanup
    ZOMBIE_KILLER mac_ops_zombie_killer ORPHAN_KILLER mac_ops_orphan_killer)
for flag in BREW_CLEANUP DEV_CLEANUP DOCKER_CLEANUP BROWSER_CLEANUP ZOMBIE_KILLER ORPHAN_KILLER; do
    run_dispatch "" "MAC_OPS_MODULE_${flag}_ENABLED=true" ""
    assert_no_unexpected "env ${flag}=true"
    assert_set "${RAN}" "${DEFAULT_FILE_FUNCS}
${FLAG_FUNC[${flag}]}" "env MAC_OPS_MODULE_${flag}_ENABLED=true: the defaults plus ${FLAG_FUNC[${flag}]}"
done
for flag in CACHE_CLEANUP TMP_CLEANUP LOG_CLEANUP ORPHAN_APP_CLEANUP; do
    run_dispatch "" "MAC_OPS_MODULE_${flag}_ENABLED=false" ""
    want=$(print -r -- "${DEFAULT_FILE_FUNCS}" | grep -v "mac_ops_${(L)flag%_CLEANUP}_cleanup")
    [[ "${flag}" == ORPHAN_APP_CLEANUP ]] && want=$(print -r -- "${DEFAULT_FILE_FUNCS}" | grep -v orphan_app)
    assert_set "${RAN}" "${want}" "env MAC_OPS_MODULE_${flag}_ENABLED=false: that module no longer runs"
done
# An inexact "on" spelling never enables a module (documented in lib/core/config.zsh)
run_dispatch "" "MAC_OPS_MODULE_DOCKER_CLEANUP_ENABLED=yes" ""
assert_set "${RAN}" "${DEFAULT_FILE_FUNCS}" "env DOCKER_CLEANUP_ENABLED=yes: docker does not run"
run_dispatch "" "MAC_OPS_MODULE_CACHE_CLEANUP_ENABLED=off" ""
assert_set "${RAN}" "$(print -r -- "${DEFAULT_FILE_FUNCS}" | grep -v cache)" "env CACHE_CLEANUP_ENABLED=off: cache is disabled"

# Every module enabled: order of the two groups, and of the process modules
run_dispatch "" "" '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Modules</key><dict>
<key>brew-cleanup</key><dict><key>Enabled</key><true/></dict>
<key>dev-cleanup</key><dict><key>Enabled</key><true/></dict>
<key>docker-cleanup</key><dict><key>Enabled</key><true/></dict>
<key>browser-cleanup</key><dict><key>Enabled</key><true/></dict>
<key>zombie-killer</key><dict><key>Enabled</key><true/></dict>
<key>orphan-killer</key><dict><key>Enabled</key><true/></dict>
<key>cache-cleanup</key><dict><key>Enabled</key><false/></dict>
</dict></dict></plist>'
assert_no_unexpected "config.plist"
assert_set "${RAN}" "$(print -l "${ALL_FUNCS[@]}" | grep -v cache)" "config.plist: every module but cache runs"
assert_file_before_process "config.plist"
assert_eq "$(print -r -- "${RAN}" | grep _killer)" "mac_ops_zombie_killer
mac_ops_orphan_killer" "config.plist: zombie runs before orphan-killer"
# 8 file modules ran minus cache = 7 parallel ones (stats files), plus the two
# process modules in this shell: 2 each, 100 each, data 1 each, killed 1 each
assert_eq "${CASE_COUNTERS}" "18 900 2 9" "config.plist: summed counters (cleaned bytes killed data)"
print ""

print "[TEST] dispatch_module_option"
typeset -A CLI_FUNC
CLI_FUNC=(cache mac_ops_cache_cleanup tmp mac_ops_tmp_cleanup log mac_ops_log_cleanup
    orphan-app mac_ops_orphan_app_cleanup brew mac_ops_brew_cleanup dev mac_ops_dev_cleanup
    docker mac_ops_docker_cleanup browser mac_ops_browser_cleanup zombie mac_ops_zombie_killer
    orphan mac_ops_orphan_killer)
for mod in cache tmp log orphan-app brew dev docker browser zombie orphan; do
    run_dispatch "${mod}" "" ""
    assert_eq "${RAN}|${DISPATCH_RET}" "${CLI_FUNC[${mod}]}|0" "--module=${mod}: only ${CLI_FUNC[${mod}]} runs, returns 0"
done
assert_contains "${CASE_OUT}" "Running module: orphan (mac_ops_orphan_killer) - disabled in configuration (Modules.orphan-killer.Enabled), explicitly requested with --module=orphan" "--module of a disabled module: logged and run"
# --module runs in this shell: its counters are kept as set
assert_eq "${CASE_COUNTERS}" "2 100 1 1" "--module=orphan: counters (cleaned bytes killed data)"
run_dispatch "cache" "" ""
assert_contains "${CASE_OUT}" "Running module: cache (mac_ops_cache_cleanup)" "--module of an enabled module: plain running line"
run_dispatch "nosuch" "" ""
assert_eq "${RAN}|${DISPATCH_RET}" "|1" "--module=nosuch: nothing runs, returns 1"
assert_contains "${CASE_OUT}" "[ERROR] Unknown module: nosuch" "--module=nosuch: error line"
print ""

print "[TEST] dispatch_return_codes_ignored"
DISPATCH_RC=(mac_ops_cache_cleanup 3 mac_ops_tmp_cleanup 1)
run_dispatch "" "MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true" ""
assert_set "${RAN}" "${DEFAULT_FILE_FUNCS}
mac_ops_zombie_killer" "failing file modules: every module still runs"
assert_eq "${DISPATCH_RET}" "0" "failing file modules: mac_ops_run_modules returns 0"
# Each failing module gets one WARN with its name and exit status (logged in
# its parallel subshell); the generic timeout line is not added
assert_eq "$(print -r -- "${CASE_OUT}" | grep -c '\[WARN\] Module cache-cleanup failed (exit status 3); the run continues with the other modules')" "1" "failing file modules: one WARN for cache (exit status 3)"
assert_eq "$(print -r -- "${CASE_OUT}" | grep -c '\[WARN\] Module tmp-cleanup failed (exit status 1); the run continues with the other modules')" "1" "failing file modules: one WARN for tmp (exit status 1)"
assert_eq "$(print -r -- "${CASE_OUT}" | grep -c '\[WARN\] Module .* failed')" "2" "failing file modules: no WARN for the modules that returned 0"
assert_not_contains "${CASE_OUT}" "Some modules timed out or failed" "failing file modules: no generic timeout warning"
assert_eq "${CASE_COUNTERS}" "10 500 1 5" "failing file modules: their counters are still summed"
DISPATCH_RC=(mac_ops_zombie_killer 2)
run_dispatch "" "MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true" ""
assert_eq "${DISPATCH_RET}" "0" "failing process module: mac_ops_run_modules returns 0"
assert_contains "${CASE_OUT}" "[WARN] Module zombie-killer failed (exit status 2)" "failing process module: WARN with its name and exit status"
DISPATCH_RC=(mac_ops_log_cleanup 5)
run_dispatch "log" "" ""
assert_eq "${RAN}|${DISPATCH_RET}" "mac_ops_log_cleanup|0" "--module of a failing module: returns 0"
assert_contains "${CASE_OUT}" "[WARN] Module log-cleanup failed (exit status 5)" "--module of a failing module: WARN with its name and exit status"
DISPATCH_RC=()
run_dispatch "" "" ""
assert_not_contains "${CASE_OUT}" "failed (exit status" "no failing module: no failure WARN"
DISPATCH_RC=()
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
