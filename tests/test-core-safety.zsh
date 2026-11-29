#!/bin/zsh
# =============================================================================
# mac-ops: core safety tests (config loading, CLI precedence, module Enabled
# flags, settings registry)
# Everything runs with a throwaway HOME and every MAC_OPS_* directory inside a
# mktemp -d fixture. No real module runs: module functions are replaced by
# stubs, and bin/mac-ops is only called with the non-cleaning "config" and
# "status" commands.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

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

assert_output_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output does not contain: '$2')"
    fi
}

assert_output_not_contains() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" != *"$2"* ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (output contains: '$2')"
    fi
}

# --- Project root ---
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# --- Fixture ---
TEST_TMPDIR=$(mktemp -d)
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
    print "[FAIL] cannot create fixture directory"
    exit 1
fi
FX_HOME="${TEST_TMPDIR}/home"
FX_OPS="${TEST_TMPDIR}/mac-ops-home"
mkdir -p "${FX_HOME}"

# Run a command with a clean environment: throwaway HOME and every MAC_OPS_*
# directory in the fixture. Extra VAR=value words may come first.
# Usage: fx_env [VAR=value ...] <command ...>
fx_env() {
    env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="${FX_HOME}" \
        MAC_OPS_HOME="${FX_OPS}" \
        MAC_OPS_TRASH_DIR="${FX_OPS}/.trash" \
        MAC_OPS_META_DIR="${FX_OPS}/.metadata" \
        MAC_OPS_LOG_DIR="${FX_OPS}/.logs" \
        MAC_OPS_LOCK_FILE="${FX_OPS}/mac-ops.lock" \
        MAC_OPS_CONFIG_FILE="${FX_CONFIG:-${FX_OPS}/config.plist}" \
        MAC_OPS_SCHEDULED=false \
        "$@"
}

# Source the core libraries in a fresh zsh (so the environment capture at
# source time is exercised) under ERR_EXIT, then run the given snippet.
# Usage: fx_zsh [VAR=value ...] -- '<zsh code>'
fx_zsh() {
    local -a envs=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do envs+=("$1"); shift; done
    shift
    fx_env "${envs[@]}" zsh -f -c "
        setopt ERR_EXIT PIPE_FAIL
        MAC_OPS_ROOT='${MAC_OPS_ROOT}'
        source \"\${MAC_OPS_ROOT}/lib/core/config.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/logger.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/utils/parallel.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/dispatch.zsh\"
        $1"
}

reset_fixture() {
    rm -rf "${FX_OPS}"
    mkdir -p "${FX_OPS}"
}

CFG="${FX_OPS}/config.plist"

print "=== mac-ops core safety tests ==="
print ""

# =============================================================================
# 1. Missing keys never abort; an unparsable config aborts loudly
# =============================================================================
print "[TEST] config_missing_keys"

reset_fixture
# The config.plist shipped before this change lacks Verbose, Force and most
# module keys; reading any missing key used to exit under ERR_EXIT
git -C "${MAC_OPS_ROOT}" show 87a3f2f:config/default.plist > "${CFG}" 2>/dev/null \
    || cp "${MAC_OPS_ROOT}/config/default.plist" "${CFG}"
out=$(fx_zsh -- 'mac_ops_load_config; print "reached verbose=${MAC_OPS_VERBOSE} force=${MAC_OPS_FORCE}"' 2>&1)
assert_output_contains "${out}" "reached verbose=false force=false" "old shipped default.plist: missing keys give defaults under ERR_EXIT"

cp "${MAC_OPS_ROOT}/config/default.plist" "${CFG}"
out=$(fx_zsh -- 'mac_ops_load_config; print "reached"' 2>&1)
assert_output_contains "${out}" "reached" "current config/default.plist loads under ERR_EXIT"
assert_output_not_contains "${out}" "WARN" "current config/default.plist has no invalid value"

plutil -create xml1 "${CFG}"
out=$(fx_zsh -- 'mac_ops_load_config; print "reached dry=${MAC_OPS_DRY_RUN} ret=${MAC_OPS_TRASH_RETENTION_HOURS}"' 2>&1)
assert_output_contains "${out}" "reached dry=false ret=72" "empty dict: every key falls back to its default"

out=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" config 2>&1); rc=$?
assert_eq "${rc}" "0" "bin/mac-ops config with an empty dict exits 0"
assert_output_contains "${out}" "MAC_OPS_TRASH_RETENTION_HOURS" "bin/mac-ops config with an empty dict prints settings"

print ""
print "[TEST] config_unparsable_aborts"

for kind in garbage array; do
    reset_fixture
    if [[ "${kind}" == "garbage" ]]; then
        print -r -- "<plist><dict><key>DryRun</key>" > "${CFG}"
    else
        # Valid property list, but its top level is an array, not a dictionary
        print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><array><string>x</string></array></plist>' > "${CFG}"
    fi
    err=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" status 2>&1 >/dev/null); rc=$?
    assert_eq "$(( rc != 0 ))" "1" "${kind} config: status exits non-zero"
    assert_output_contains "${err}" "[ERROR] Cannot parse config file ${CFG}" "${kind} config: error on stderr"
    assert_output_contains "$(cat "${FX_OPS}/.logs/mac-ops.log" 2>/dev/null)" "[ERROR] Cannot parse config file" "${kind} config: error in the log file"
    out=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" config 2>&1); rc=$?
    assert_eq "$(( rc != 0 ))" "1" "${kind} config: config command exits non-zero"
    assert_output_not_contains "${out}" "=== Settings" "${kind} config: no settings printed from defaults"
done

reset_fixture
print -r -- "not a plist" > "${CFG}"
err=$(fx_env MAC_OPS_SCHEDULED=true zsh "${MAC_OPS_ROOT}/bin/mac-ops" status 2>&1 >/dev/null); rc=$?
assert_eq "$(( rc != 0 ))" "1" "scheduled mode: unparsable config exits non-zero"
assert_output_contains "${err}" "[ERROR] Cannot parse config file" "scheduled mode: error still reaches stderr"

print ""

# =============================================================================
# 2. Command-line flags win over config.plist
# =============================================================================
print "[TEST] cli_flags_win"

reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert DryRun -bool false "${CFG}"
plutil -insert Verbose -bool false "${CFG}"
plutil -insert Force -bool false "${CFG}"
out=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" config --dry-run --verbose --force 2>&1)
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_DRY_RUN true cli)" "--dry-run wins over DryRun=false"
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_VERBOSE true cli)" "--verbose wins over Verbose=false"
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_FORCE true cli)" "--force wins over Force=false"

out=$(fx_env MAC_OPS_DRY_RUN=false zsh "${MAC_OPS_ROOT}/bin/mac-ops" config --dry-run 2>&1)
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_DRY_RUN true cli)" "--dry-run wins over MAC_OPS_DRY_RUN=false"

out=$(fx_zsh -- 'MAC_OPS_CLI_OVERRIDES[MAC_OPS_DRY_RUN]=true; mac_ops_load_config; mac_ops_load_config; print "dry=${MAC_OPS_DRY_RUN}"' 2>&1)
assert_output_contains "${out}" "dry=true" "CLI override survives repeated config loads"

print ""

# =============================================================================
# 3. Module Enabled flags
# =============================================================================
print "[TEST] module_enabled_flags"

STUBS='
for f in ${(v)MAC_OPS_MODULE_MAP}; do
  eval "${f}() { print -r -- ${f} >> \"${MAC_OPS_HOME}/ran\"; }"
done
mkdir -p "${MAC_OPS_HOME}/stats" "${MAC_OPS_LOG_DIR}"
: > "${MAC_OPS_HOME}/ran"
'
ran_list() { sort "${FX_OPS}/ran" 2>/dev/null | tr '\n' ' '; }
DEFAULT_RAN="mac_ops_cache_cleanup mac_ops_log_cleanup mac_ops_orphan_app_cleanup mac_ops_tmp_cleanup "

reset_fixture
out=$(fx_zsh -- "${STUBS}"'mac_ops_load_config; mac_ops_run_modules "" "${MAC_OPS_HOME}/stats"; print "rc=$?"' 2>&1)
assert_output_contains "${out}" "rc=0" "dispatcher returns 0"
assert_eq "$(ran_list)" "${DEFAULT_RAN}" "no config file: only trash-moving modules run"
for m in brew-cleanup dev-cleanup docker-cleanup browser-cleanup zombie-killer orphan-killer; do
    assert_eq "$(print -r -- "${out}" | grep -c "Module ${m} is disabled")" "1" "${m} disabled by default, logged exactly once"
done
assert_output_contains "${out}" "Modules.zombie-killer.Enabled to true in ${CFG}, or MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true" "disabled line says how to enable"

reset_fixture
cp "${MAC_OPS_ROOT}/config/default.plist" "${CFG}"
fx_zsh -- "${STUBS}"'mac_ops_load_config; mac_ops_run_modules "" "${MAC_OPS_HOME}/stats"' >/dev/null 2>&1
assert_eq "$(ran_list)" "${DEFAULT_RAN}" "shipped default.plist enables the same modules as the built-in defaults"

reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert Modules -dictionary "${CFG}"
plutil -insert Modules.cache-cleanup -dictionary "${CFG}"
plutil -insert Modules.cache-cleanup.Enabled -bool false "${CFG}"
plutil -insert Modules.zombie-killer -dictionary "${CFG}"
plutil -insert Modules.zombie-killer.Enabled -bool true "${CFG}"
fx_zsh MAC_OPS_MODULE_LOG_CLEANUP_ENABLED=false -- "${STUBS}"'mac_ops_load_config; mac_ops_run_modules "" "${MAC_OPS_HOME}/stats"' >/dev/null 2>&1
assert_eq "$(ran_list)" "mac_ops_orphan_app_cleanup mac_ops_tmp_cleanup mac_ops_zombie_killer " "config.plist and env Enabled flags select the modules"

reset_fixture
out=$(fx_zsh -- "${STUBS}"'mac_ops_load_config; mac_ops_run_modules docker "${MAC_OPS_HOME}/stats"' 2>&1)
assert_eq "$(ran_list)" "mac_ops_docker_cleanup " "--module=docker runs the disabled module only"
assert_output_contains "${out}" "explicitly requested with --module=docker" "explicit run of a disabled module is logged"

reset_fixture
out=$(fx_zsh -- "${STUBS}"'mac_ops_load_config; mac_ops_run_modules nope "${MAC_OPS_HOME}/stats" || print "rc=$?"' 2>&1)
assert_output_contains "${out}" "rc=1" "unknown module returns 1"
assert_eq "$(ran_list)" "" "unknown module runs nothing"

print ""

# =============================================================================
# 4. Settings registry: precedence env > file > default, validation, listing
# =============================================================================
print "[TEST] settings_precedence"

reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert TrashRetentionHours -integer 100 "${CFG}"
plutil -insert Modules -dictionary "${CFG}"
plutil -insert Modules.cache-cleanup -dictionary "${CFG}"
plutil -insert Modules.cache-cleanup.MaxAgeDays -integer 50 "${CFG}"
plutil -insert Modules.orphan-killer -dictionary "${CFG}"
plutil -insert Modules.orphan-killer.MinRunningHours -integer 48 "${CFG}"
plutil -insert Modules.orphan-killer.Action -string term "${CFG}"
plutil -insert Modules.docker-cleanup -dictionary "${CFG}"
plutil -insert Modules.docker-cleanup.PruneUntilHours -integer 100 "${CFG}"
out=$(fx_zsh MAC_OPS_CACHE_MAX_AGE_DAYS=40 MAC_OPS_ORPHAN_ACTION=report -- '
    source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
    source "${MAC_OPS_ROOT}/lib/modules/orphan-killer.zsh"
    source "${MAC_OPS_ROOT}/lib/modules/docker-cleanup.zsh"
    mac_ops_load_config
    for v in MAC_OPS_CACHE_MAX_AGE_DAYS MAC_OPS_ORPHAN_ACTION MAC_OPS_TRASH_RETENTION_HOURS MAC_OPS_ORPHAN_MIN_RUNNING_HOURS MAC_OPS_DOCKER_PRUNE_UNTIL_HOURS MAC_OPS_TMP_MAX_AGE_DAYS MAC_OPS_ZOMBIE_ACTION; do
      print "${v}=${(P)v}/${MAC_OPS_SETTING_SOURCE[$v]}"
    done' 2>&1)
assert_output_contains "${out}" "MAC_OPS_CACHE_MAX_AGE_DAYS=40/env" "env beats file (cache MaxAgeDays)"
assert_output_contains "${out}" "MAC_OPS_ORPHAN_ACTION=report/env" "env beats file (orphan Action)"
assert_output_contains "${out}" "MAC_OPS_TRASH_RETENTION_HOURS=100/file" "file beats default (TrashRetentionHours)"
assert_output_contains "${out}" "MAC_OPS_ORPHAN_MIN_RUNNING_HOURS=48/file" "file value reaches the module after its source-time default (MinRunningHours)"
assert_output_contains "${out}" "MAC_OPS_DOCKER_PRUNE_UNTIL_HOURS=100/file" "file value reaches the module after its source-time default (docker)"
assert_output_contains "${out}" "MAC_OPS_TMP_MAX_AGE_DAYS=3/default" "default when neither env nor file (tmp MaxAgeDays)"
assert_output_contains "${out}" "MAC_OPS_ZOMBIE_ACTION=report/default" "default when neither env nor file (zombie Action)"

print ""
print "[TEST] settings_invalid_values"

reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert TrashRetentionHours -string "soon" "${CFG}"
plutil -insert DryRun -string "maybe" "${CFG}"
plutil -insert Modules -dictionary "${CFG}"
plutil -insert Modules.tmp-cleanup -dictionary "${CFG}"
plutil -insert Modules.tmp-cleanup.MaxAgeDays -integer 0 "${CFG}"
out=$(fx_zsh MAC_OPS_ORPHAN_ACTION=kill MAC_OPS_ZOMBIE_ACTION=sigkill MAC_OPS_DOCKER_PROBE_TIMEOUT=-5 -- '
    mac_ops_load_config
    print "ret=${MAC_OPS_TRASH_RETENTION_HOURS} dry=${MAC_OPS_DRY_RUN} tmp=${MAC_OPS_TMP_MAX_AGE_DAYS} orphan=${MAC_OPS_ORPHAN_ACTION} zombie=${MAC_OPS_ZOMBIE_ACTION} probe=${MAC_OPS_DOCKER_PROBE_TIMEOUT}"' 2>&1)
assert_output_contains "${out}" "ret=72 dry=false tmp=3 orphan=report zombie=report probe=10" "invalid values fall back to the safe defaults"
assert_output_contains "${out}" "[WARN] Invalid value 'soon' for TrashRetentionHours" "non-integer in file is warned"
assert_output_contains "${out}" "[WARN] Invalid value '0' for Modules.tmp-cleanup.MaxAgeDays" "integer below minimum is warned"
assert_output_contains "${out}" "[WARN] Invalid value 'kill' for MAC_OPS_ORPHAN_ACTION" "enum outside allowed set (env) is warned"
assert_output_contains "${out}" "[WARN] Invalid value 'maybe' for DryRun" "non-boolean is warned"

print ""
print "[TEST] settings_invalid_env_falls_through"

# An invalid environment value must not skip config.plist (garbage
# MAC_OPS_DRY_RUN with DryRun=true in the file used to give a real run)
reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert DryRun -bool true "${CFG}"
plutil -insert TrashRetentionHours -string "soon" "${CFG}"
out=$(fx_zsh MAC_OPS_DRY_RUN=garbage MAC_OPS_TRASH_RETENTION_HOURS=bad MAC_OPS_ORPHAN_ACTION=kill -- '
    mac_ops_load_config
    print "dry=${MAC_OPS_DRY_RUN}/${MAC_OPS_SETTING_SOURCE[MAC_OPS_DRY_RUN]} ret=${MAC_OPS_TRASH_RETENTION_HOURS}/${MAC_OPS_SETTING_SOURCE[MAC_OPS_TRASH_RETENTION_HOURS]} orphan=${MAC_OPS_ORPHAN_ACTION}/${MAC_OPS_SETTING_SOURCE[MAC_OPS_ORPHAN_ACTION]}"' 2>&1)
assert_output_contains "${out}" "dry=true/file" "invalid env value falls through to the config file value (DryRun)"
assert_output_contains "${out}" "ret=72/default" "invalid env and invalid file value give the default"
assert_output_contains "${out}" "orphan=report/default" "invalid env value without a file value gives the default"
assert_output_contains "${out}" "[WARN] Invalid value 'garbage' for MAC_OPS_DRY_RUN" "invalid env value is warned"
assert_output_contains "${out}" "[WARN] Invalid value 'soon' for TrashRetentionHours" "invalid file value after an invalid env value is warned"
assert_output_contains "${out}" "MAC_OPS_TRASH_RETENTION_HOURS: no valid value set, using default '72'" "fallback to the default is warned"
assert_output_not_contains "${out}" "MAC_OPS_DRY_RUN: no valid value set" "no default warning when the file value is used"

print ""
print "[TEST] settings_enabled_flags_strict"

# Off-by-default modules must not turn on for yes / 1 / TRUE; only <true/>
# or the exact string "true" enables. Inexact off values disable.
_cfg_enabled() {
    # Usage: _cfg_enabled <module> <plutil type flag> <value>
    plutil -insert "Modules.$1" -dictionary "${CFG}" >/dev/null 2>&1
    plutil -insert "Modules.$1.Enabled" "$2" "$3" "${CFG}"
}
reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert Modules -dictionary "${CFG}"
_cfg_enabled zombie-killer -string yes
_cfg_enabled orphan-killer -integer 1
_cfg_enabled docker-cleanup -string TRUE
_cfg_enabled brew-cleanup -bool true
_cfg_enabled dev-cleanup -string true
_cfg_enabled cache-cleanup -integer 0
_cfg_enabled log-cleanup -bool false
_cfg_enabled tmp-cleanup -string maybe
out=$(fx_zsh MAC_OPS_MODULE_BROWSER_CLEANUP_ENABLED=1 -- '
    mac_ops_load_config
    for m in zombie-killer orphan-killer docker-cleanup browser-cleanup brew-cleanup dev-cleanup cache-cleanup log-cleanup tmp-cleanup; do
      mac_ops_module_enabled "${m}" && print "${m}=on" || print "${m}=off"
    done' 2>&1)
assert_output_contains "${out}" "zombie-killer=off" "<string>yes</string> does not enable an off-by-default module"
assert_output_contains "${out}" "orphan-killer=off" "<integer>1</integer> does not enable an off-by-default module"
assert_output_contains "${out}" "docker-cleanup=off" "<string>TRUE</string> does not enable an off-by-default module"
assert_output_contains "${out}" "browser-cleanup=off" "MAC_OPS_MODULE_..._ENABLED=1 does not enable an off-by-default module"
assert_output_contains "${out}" "brew-cleanup=on" "<true/> enables a module"
assert_output_contains "${out}" "dev-cleanup=on" "the exact string true enables a module"
assert_output_contains "${out}" "cache-cleanup=off" "inexact off value (<integer>0</integer>) disables a default-on module"
assert_output_contains "${out}" "log-cleanup=off" "<false/> disables a module"
assert_output_contains "${out}" "tmp-cleanup=on" "unrecognised value keeps the default"
assert_output_contains "${out}" "[WARN] Invalid value 'yes' for Modules.zombie-killer.Enabled" "yes is warned"
assert_output_contains "${out}" "[WARN] Invalid value '1' for Modules.orphan-killer.Enabled" "1 is warned"
assert_output_contains "${out}" "[WARN] Invalid value 'TRUE' for Modules.docker-cleanup.Enabled" "TRUE is warned"
assert_output_contains "${out}" "[WARN] Invalid value '1' for MAC_OPS_MODULE_BROWSER_CLEANUP_ENABLED" "env 1 is warned"
assert_output_contains "${out}" "[WARN] Inexact value '0' for Modules.cache-cleanup.Enabled" "inexact off value is warned"
assert_output_contains "${out}" "[WARN] Invalid value 'maybe' for Modules.tmp-cleanup.Enabled" "unrecognised value is warned"
assert_output_not_contains "${out}" "for Modules.brew-cleanup.Enabled" "<true/> is not warned"
assert_output_not_contains "${out}" "for Modules.log-cleanup.Enabled" "<false/> is not warned"
unset -f _cfg_enabled

print ""
print "[TEST] settings_retention_cap"

reset_fixture
plutil -create xml1 "${CFG}"
plutil -insert TrashRetentionHours -integer 9000 "${CFG}"
out=$(fx_zsh -- 'mac_ops_load_config; print "ret=${MAC_OPS_TRASH_RETENTION_HOURS}/${MAC_OPS_SETTING_SOURCE[MAC_OPS_TRASH_RETENTION_HOURS]}"' 2>&1)
assert_output_contains "${out}" "ret=72/default" "TrashRetentionHours above 8760 falls back to the default"
assert_output_contains "${out}" "[WARN] Invalid value '9000' for TrashRetentionHours" "TrashRetentionHours above the cap is warned"
out=$(fx_zsh MAC_OPS_TRASH_RETENTION_HOURS=8760 -- 'mac_ops_load_config; print "ret=${MAC_OPS_TRASH_RETENTION_HOURS}/${MAC_OPS_SETTING_SOURCE[MAC_OPS_TRASH_RETENTION_HOURS]}"' 2>&1)
assert_output_contains "${out}" "ret=8760/env" "TrashRetentionHours of exactly 8760 is accepted"

print ""
print "[TEST] config_lists_every_setting"

reset_fixture
out=$(fx_env MAC_OPS_TMP_MAX_AGE_DAYS=4 zsh "${MAC_OPS_ROOT}/bin/mac-ops" config 2>&1)
names=$(fx_zsh -- 'for e in "${MAC_OPS_SETTINGS[@]}"; do print -r -- "${e%%|*}"; done' 2>/dev/null)
missing=""
for n in ${(f)names}; do
    [[ "${out}" == *"${n} "*"= "* ]] || missing+=" ${n}"
done
# 42 since #60 added Modules.browser-cleanup.MaxAgeDays
assert_eq "$(print -r -- "${names}" | grep -c .)" "42" "registry holds 42 settings"
assert_eq "${missing}" "" "mac-ops config lists every registry setting"
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_TMP_MAX_AGE_DAYS 4 env)" "config shows env source"
assert_output_contains "${out}" "$(printf '%-42s = %-12s (%s' MAC_OPS_ORPHAN_ACTION report default)" "config shows default source"

# Every registry key is in the shipped default.plist with the default value
mism=""
for e in ${(f)"$(fx_zsh -- 'for e in "${MAC_OPS_SETTINGS[@]}"; do print -r -- "$e"; done' 2>/dev/null)"}; do
    key="${${e#*|}%%|*}"; def="${${${e#*|}#*|}%%|*}"
    [[ "$(plutil -extract "${key}" raw -o - "${MAC_OPS_ROOT}/config/default.plist" 2>/dev/null)" == "${def}" ]] || mism+=" ${key}"
done
assert_eq "${mism}" "" "config/default.plist lists every setting with its default"

print ""
# =============================================================================
# Trash nesting (item 5): libraries sourced into this shell, own fixture home
# =============================================================================
export HOME="${TEST_TMPDIR}/t5-home"
export MAC_OPS_HOME="${TEST_TMPDIR}/t5-ops"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_DRY_RUN=false
export MAC_OPS_VERBOSE=true
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=false
export MAC_OPS_TRASH_RETENTION_HOURS=72
# Fixture files are never open; do not depend on lsof here
export MAC_OPS_TRASH_SKIP_OPEN_DIRS=false
mkdir -p "${HOME}"

# --- Module loading ---
source "${MAC_OPS_ROOT}/lib/core/config.zsh"
source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"
source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
source "${MAC_OPS_ROOT}/lib/core/disk.zsh"
source "${MAC_OPS_ROOT}/lib/utils/format.zsh"

mac_ops_init_dirs

PAST_ISO="2020-01-01T00:00:00Z"
FUTURE_ISO="2099-01-01T00:00:00Z"

# --- Helpers ---
# Empty the trash and its index
_t5_reset_trash() {
    # Settings this section depends on (independent of the file preamble)
    export MAC_OPS_DRY_RUN=false MAC_OPS_SCHEDULED=false MAC_OPS_TRASH_SKIP_OPEN_DIRS=false
    rm -rf -- "${MAC_OPS_TRASH_DIR}"
    mkdir -p "${MAC_OPS_TRASH_DIR}"
    _mac_ops_index_reset
    _mac_ops_index_write
}

# Key of the newest record for an original path ("" if none). Result in REPLY.
_t5_key_for() {
    local k
    REPLY=""
    _mac_ops_index_read
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        [[ "${_MAC_OPS_IDX_ORIG[${k}]}" == "$1" ]] && REPLY="${k}"
    done
}

# Set expire_after of one record
_t5_set_expire() {
    _mac_ops_index_read
    _MAC_OPS_IDX_EXPIRE[$1]="$2"
    _mac_ops_index_write
}

# Add a record directly (simulates an index written by an older version)
_t5_add_record() {
    _MAC_OPS_IDX_KEYS+=("$1")
    _MAC_OPS_IDX_ORIG[$1]="$2"
    _MAC_OPS_IDX_TRASH[$1]="$3"
    _MAC_OPS_IDX_REASON[$1]="test"
    _MAC_OPS_IDX_MODULE[$1]="test-module"
    _MAC_OPS_IDX_TIME[$1]="2026-01-01T00:00:00Z"
    _MAC_OPS_IDX_SIZE[$1]=1
    _MAC_OPS_IDX_EXPIRE[$1]="$4"
}

_t5_record_count() {
    _mac_ops_index_read
    REPLY=${#_MAC_OPS_IDX_KEYS[@]}
}

_t5_has_key() {
    _mac_ops_index_read
    if [[ -n "${_MAC_OPS_IDX_ORIG[$1]+_}" ]]; then REPLY=yes; else REPLY=no; fi
}

print ""

# === Trash nesting (item 5) ===

# Trash X, recreate X/sub, trash it: the second entry must not land inside
# the first, and expiring only the first must keep sub and its record.
test_trash_nested_entry_survives_parent_expiry() {
    print "[TEST] test_trash_nested_entry_survives_parent_expiry"
    _t5_reset_trash
    local x="${TEST_TMPDIR}/files/X"
    mkdir -p "${x}"
    print "outer" > "${x}/outer.txt"
    mac_ops_trash_move "${x}" "test" "test-module" >/dev/null 2>&1
    _t5_key_for "${x}"; local key_x="${REPLY}"

    mkdir -p "${x}/sub"
    print "inner" > "${x}/sub/inner.txt"
    mac_ops_trash_move "${x}/sub" "test" "test-module" >/dev/null 2>&1
    _t5_key_for "${x}/sub"; local key_sub="${REPLY}"

    _mac_ops_index_read
    local tp_x="${_MAC_OPS_IDX_TRASH[${key_x}]}"
    local tp_sub="${_MAC_OPS_IDX_TRASH[${key_sub}]}"
    local nested=no
    [[ "${tp_sub}" == "${tp_x}/"* ]] && nested=yes
    assert_eq "${nested}" "no" "re-trashed child is not placed inside the parent's entry"

    _t5_set_expire "${key_x}" "${PAST_ISO}"
    mac_ops_trash_expire >/dev/null 2>&1

    local content=""
    content=$(cat "${tp_sub}/inner.txt" 2>/dev/null)
    assert_eq "${content}" "inner" "child content survives the parent's expiry"
    _t5_has_key "${key_sub}"
    assert_eq "${REPLY}" "yes" "child record remains until its own expiry"
    _t5_has_key "${key_x}"
    assert_eq "${REPLY}" "no" "expired parent record is dropped"
    local gone=yes
    [[ -e "${tp_x}/outer.txt" ]] && gone=no
    assert_eq "${gone}" "yes" "expired parent content is deleted"
}

# An index from an older version with the child already nested inside the
# parent's entry: the parent is postponed while the child is live.
test_trash_nested_legacy_parent_postponed() {
    print "[TEST] test_trash_nested_legacy_parent_postponed"
    _t5_reset_trash
    local orig="${TEST_TMPDIR}/files/L"
    local tp="${MAC_OPS_TRASH_DIR}${orig}"
    mkdir -p "${tp}/sub"
    print "outer" > "${tp}/outer.txt"
    print "inner" > "${tp}/sub/inner.txt"
    _mac_ops_index_read
    _t5_add_record "aaa_20260101000000" "${orig}" "${tp}" "${PAST_ISO}"
    _t5_add_record "bbb_20260101000001" "${orig}/sub" "${tp}/sub" "${FUTURE_ISO}"
    _mac_ops_index_write

    local out
    out=$(mac_ops_trash_expire 2>&1)
    local content=""
    content=$(cat "${tp}/sub/inner.txt" 2>/dev/null)
    assert_eq "${content}" "inner" "nested live entry is not deleted with its expired parent"
    _t5_has_key "bbb_20260101000001"
    assert_eq "${REPLY}" "yes" "nested live record remains"
    _t5_has_key "aaa_20260101000000"
    assert_eq "${REPLY}" "yes" "postponed parent record is kept"
    assert_output_contains "${out}" "postponed" "postponement is logged"

    # Once the child expires too, both go
    _t5_set_expire "bbb_20260101000001" "${PAST_ISO}"
    mac_ops_trash_expire >/dev/null 2>&1
    local gone=yes
    [[ -e "${tp}" ]] && gone=no
    assert_eq "${gone}" "yes" "parent is deleted once nothing live is inside"
    _t5_record_count
    assert_eq "${REPLY}" "0" "both records dropped after both expired"
}

# Several records sharing one trash path: deleted only after the last expires
test_trash_shared_path_waits_for_last_record() {
    print "[TEST] test_trash_shared_path_waits_for_last_record"
    _t5_reset_trash
    local orig="${TEST_TMPDIR}/files/S"
    local tp="${MAC_OPS_TRASH_DIR}${orig}"
    mkdir -p "${tp}"
    print "shared" > "${tp}/data.txt"
    _mac_ops_index_read
    _t5_add_record "ccc_20260101000000" "${orig}" "${tp}" "${PAST_ISO}"
    _t5_add_record "ccc_20260101000001" "${orig}" "${tp}" "${PAST_ISO}"
    _t5_add_record "ccc_20260101000002" "${orig}" "${tp}" "${FUTURE_ISO}"
    _mac_ops_index_write

    mac_ops_trash_expire >/dev/null 2>&1
    local content=""
    content=$(cat "${tp}/data.txt" 2>/dev/null)
    assert_eq "${content}" "shared" "shared path survives while one record is live"
    _t5_record_count
    assert_eq "${REPLY}" "3" "all shared records kept while one is live"

    # Dry-run: nothing deleted, index unchanged
    _t5_set_expire "ccc_20260101000002" "${PAST_ISO}"
    MAC_OPS_DRY_RUN=true mac_ops_trash_expire >/dev/null 2>&1
    content=$(cat "${tp}/data.txt" 2>/dev/null)
    assert_eq "${content}" "shared" "dry-run deletes nothing"
    _t5_record_count
    assert_eq "${REPLY}" "3" "dry-run does not rewrite the index"

    mac_ops_trash_expire >/dev/null 2>&1
    local gone=yes
    [[ -e "${tp}" ]] && gone=no
    assert_eq "${gone}" "yes" "shared path deleted after the last record expired"
    _t5_record_count
    assert_eq "${REPLY}" "0" "all shared records dropped"
}

# A new move never reuses a path an index record still claims
test_trash_move_avoids_indexed_path() {
    print "[TEST] test_trash_move_avoids_indexed_path"
    _t5_reset_trash
    local orig="${TEST_TMPDIR}/files/R"
    local tp="${MAC_OPS_TRASH_DIR}${orig}"
    _mac_ops_index_read
    _t5_add_record "ddd_20260101000000" "${orig}" "${tp}" "${FUTURE_ISO}"
    _mac_ops_index_write
    mkdir -p "${orig}"
    print "new" > "${orig}/f.txt"
    mac_ops_trash_move "${orig}" "test" "test-module" >/dev/null 2>&1
    _t5_key_for "${orig}"; local new_key="${REPLY}"
    assert_eq "${new_key:+set}" "set" "moved item is indexed (orig)"
    _mac_ops_index_read
    local new_tp="${_MAC_OPS_IDX_TRASH[${new_key}]}"
    local distinct=yes
    [[ "${new_tp}" == "${tp}" || "${new_tp}" == "${tp}/"* ]] && distinct=no
    assert_eq "${distinct}" "yes" "move does not reuse a path another record claims"

    # Destination above an indexed entry: P/c is indexed, P is trashed
    _t5_reset_trash
    local p="${TEST_TMPDIR}/files/P"
    mkdir -p "${p}/c"
    print "c" > "${p}/c/f.txt"
    mac_ops_trash_move "${p}/c" "test" "test-module" >/dev/null 2>&1
    mkdir -p "${p}"
    print "p" > "${p}/g.txt"
    mac_ops_trash_move "${p}" "test" "test-module" >/dev/null 2>&1
    _t5_key_for "${p}"; new_key="${REPLY}"
    assert_eq "${new_key:+set}" "set" "moved item is indexed (p)"
    _mac_ops_index_read
    new_tp="${_MAC_OPS_IDX_TRASH[${new_key}]}"
    local above=no
    [[ "${MAC_OPS_TRASH_DIR}${p}/c" == "${new_tp}/"* ]] && above=yes
    assert_eq "${above}" "no" "move is not placed above an indexed entry"
}

# A record whose trash path no longer exists is dropped with a log line
test_trash_missing_path_record_dropped() {
    print "[TEST] test_trash_missing_path_record_dropped"
    _t5_reset_trash
    local orig="${TEST_TMPDIR}/files/M"
    _mac_ops_index_read
    _t5_add_record "eee_20260101000000" "${orig}" "${MAC_OPS_TRASH_DIR}${orig}" "${FUTURE_ISO}"
    _mac_ops_index_write

    MAC_OPS_DRY_RUN=true _mac_ops_trash_reconcile >/dev/null 2>&1
    _t5_has_key "eee_20260101000000"
    assert_eq "${REPLY}" "yes" "dry-run reconcile keeps the index unchanged"

    local out
    out=$(_mac_ops_trash_reconcile 2>&1)
    _t5_has_key "eee_20260101000000"
    assert_eq "${REPLY}" "no" "record with a missing trash path is dropped"
    assert_output_contains "${out}" "no longer exists" "dropped record is logged"
}

test_trash_nested_entry_survives_parent_expiry
test_trash_nested_legacy_parent_postponed
test_trash_shared_path_waits_for_last_record
test_trash_move_avoids_indexed_path
test_trash_missing_path_record_dropped

# Index records are untrusted: a trash path outside the trash (.., absolute
# elsewhere, a bookkeeping file, a symlink inside the trash) is never purged,
# and an original path that is relative, has "..", or is protected is never
# restored to. Victim directories outside the trash must survive.
test_trash_untrusted_index_paths() {
    print "[TEST] test_trash_untrusted_index_paths"
    _t5_reset_trash
    local v="${TEST_TMPDIR}/victims"
    rm -rf -- "${v}"
    mkdir -p "${v}/dotdot" "${v}/abs" "${v}/link-target" "${v}/restore"
    print keep > "${v}/dotdot/keep.txt"
    print keep > "${v}/abs/keep.txt"
    print keep > "${v}/link-target/data"
    # TRASH/../../victims/dotdot resolves to the victim (TRASH is <ops>/.trash)
    local dotdot_tp="${MAC_OPS_TRASH_DIR}/../../${v:t}/dotdot"
    assert_eq "${dotdot_tp:A}" "${v:A}/dotdot" "fixture: the dotdot trash path resolves to the victim"
    ln -s "${v}/link-target" "${MAC_OPS_TRASH_DIR}/lnk"
    # A valid, expired record next to them is still purged
    mkdir -p "${MAC_OPS_TRASH_DIR}${TEST_TMPDIR}/files/ok"
    print ok > "${MAC_OPS_TRASH_DIR}${TEST_TMPDIR}/files/ok/f.txt"
    _mac_ops_index_read
    _t5_add_record "q1_20260101000000" "${v}/dotdot" "${dotdot_tp}" "${PAST_ISO}"
    _t5_add_record "q2_20260101000000" "${v}/abs" "${v}/abs" "${PAST_ISO}"
    _t5_add_record "q3_20260101000000" "/x/index" "${MAC_OPS_TRASH_DIR}/.index.json" "${PAST_ISO}"
    _t5_add_record "q4_20260101000000" "/x/rel" "${MAC_OPS_TRASH_DIR}/a/./b" "${PAST_ISO}"
    _t5_add_record "s1_20260101000000" "${v}/link-target/data" "${MAC_OPS_TRASH_DIR}/lnk/data" "${PAST_ISO}"
    _t5_add_record "ok_20260101000000" "${TEST_TMPDIR}/files/ok" "${MAC_OPS_TRASH_DIR}${TEST_TMPDIR}/files/ok" "${PAST_ISO}"
    _mac_ops_index_write

    local out k
    out=$(_mac_ops_index_read 2>&1; print "keys=${_MAC_OPS_IDX_KEYS[*]}")
    assert_output_contains "${out}" "Trash index record q1_20260101000000 ignored" "dotdot trash path is quarantined with a WARN"
    assert_output_contains "${out}" "Trash index record q2_20260101000000 ignored" "trash path outside the trash is quarantined"
    assert_output_contains "${out}" "Trash index record q3_20260101000000 ignored" "trash bookkeeping file as trash path is quarantined"
    assert_output_contains "${out}" "Trash index record q4_20260101000000 ignored" "non-canonical trash path is quarantined"
    for k in q1 q2 q3 q4; do
        assert_output_not_contains "${out##*keys=}" "${k}_" "quarantined record ${k} is not an active key"
    done

    out=$(mac_ops_trash_expire 2>&1)
    assert_eq "$(cat "${v}/dotdot/keep.txt" 2>/dev/null)" "keep" "purge never deletes through TRASH/../.. (victim survives)"
    assert_eq "$(cat "${v}/abs/keep.txt" 2>/dev/null)" "keep" "purge never deletes a trash path outside the trash"
    assert_eq "$(cat "${v}/link-target/data" 2>/dev/null)" "keep" "purge never deletes through a symlink inside the trash"
    assert_output_contains "${out}" "NOT deleted, its path does not resolve inside" "symlinked trash path is refused at delete time"
    assert_eq "$([[ -f "${MAC_OPS_INDEX_FILE}" ]] && plutil -convert xml1 -o /dev/null "${MAC_OPS_INDEX_FILE}" >/dev/null 2>&1 && print valid)" "valid" "index is valid JSON after the purge"
    assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}${TEST_TMPDIR}/files/ok" ]] && print kept || print purged)" "purged" "valid expired record is still purged"
    for k in q1 q2 q3 q4; do
        assert_eq "$(grep -c "\"${k}_20260101000000\": {" "${MAC_OPS_INDEX_FILE}")" "1" "quarantined record ${k} is kept in the index file unchanged"
    done

    # Restore: unsafe original paths are refused before anything is created
    _t5_reset_trash
    mkdir -p "${MAC_OPS_TRASH_DIR}/r"
    local n
    for n in 1 2 3 4 5 6; do print "r${n}" > "${MAC_OPS_TRASH_DIR}/r/f${n}"; done
    _mac_ops_index_read
    _t5_add_record "r1_20260101000000" "relative/f1" "${MAC_OPS_TRASH_DIR}/r/f1" "${FUTURE_ISO}"
    _t5_add_record "r2_20260101000000" "${v}/restore/sub/../../../escaped" "${MAC_OPS_TRASH_DIR}/r/f2" "${FUTURE_ISO}"
    _t5_add_record "r3_20260101000000" "${HOME}/Documents/f3" "${MAC_OPS_TRASH_DIR}/r/f3" "${FUTURE_ISO}"
    _t5_add_record "r4_20260101000000" "${MAC_OPS_HOME}/.logs/f4" "${MAC_OPS_TRASH_DIR}/r/f4" "${FUTURE_ISO}"
    _t5_add_record "r5_20260101000000" "/usr/mac-ops-test-f5" "${MAC_OPS_TRASH_DIR}/r/f5" "${FUTURE_ISO}"
    _t5_add_record "r6_20260101000000" "${HOME}/Library/Preferences/com.example.f6.plist" "${MAC_OPS_TRASH_DIR}/r/f6" "${FUTURE_ISO}"
    _mac_ops_index_write
    local results
    # (in the fixture directory: a regression restores "relative/f1" below PWD;
    # /usr is read-only under SIP)
    results=$(
        cd "${TEST_TMPDIR}" || exit 1
        _mac_ops_index_lock
        _mac_ops_index_load_locked
        for n in 1 2 3 4 5 6; do
            _mac_ops_trash_restore_key_locked "r${n}_20260101000000" >/dev/null 2>&1
            print -n "r${n}=${REPLY} "
        done
        _mac_ops_index_unlock
    )
    assert_output_contains "${results}" "r1=unsafe" "restore to a relative original path is refused"
    assert_output_contains "${results}" "r2=unsafe" "restore to an original path with .. is refused"
    assert_output_contains "${results}" "r3=unsafe" "restore into ~/Documents (protected) is refused"
    assert_output_contains "${results}" "r4=unsafe" "restore into the mac-ops home is refused"
    assert_output_contains "${results}" "r5=unsafe" "restore under /usr (protected) is refused"
    assert_output_contains "${results}" "r6=restored" "restore of a plist into ~/Library/Preferences is allowed"
    assert_eq "$([[ -e "${v}/escaped" || -e "${v}/restore/sub" || -e "${HOME}/Documents" ]] && print created || print none)" "none" "refused restores create no directory and move nothing"
    for n in 1 2 3 4 5; do
        assert_eq "$(cat "${MAC_OPS_TRASH_DIR}/r/f${n}" 2>/dev/null)" "r${n}" "refused item r${n} stays in the trash"
    done
    assert_eq "$(cat "${HOME}/Library/Preferences/com.example.f6.plist" 2>/dev/null)" "r6" "allowed restore put the plist back"

    # restore --run reports unsafe items as refused
    _mac_ops_index_read
    _MAC_OPS_IDX_RUNID[r1_20260101000000]="20260101T000000-1"
    _mac_ops_index_write
    mkdir -p "${MAC_OPS_HOME}/runs"
    print '{"run_id": "20260101T000000-1", "items_moved": 1}' > "${MAC_OPS_HOME}/runs/20260101T000000-1.json"
    out=$(cd "${TEST_TMPDIR}" || exit 1; source "${MAC_OPS_ROOT}/lib/core/run.zsh"; mac_ops_run_restore 20260101T000000-1 2>&1)
    assert_output_contains "${out}" "REFUSED (unsafe path): relative/f1" "restore --run lists an unsafe original path as refused"
    rm -rf -- "${v}" "${MAC_OPS_HOME}/runs" "${HOME}/Library/Preferences/com.example.f6.plist"
}

# expire_after empty or unparsable: a fresh retention period from now (never
# expired at once, never live forever); far-future expire_after is capped
test_trash_bad_expire_restamped() {
    print "[TEST] test_trash_bad_expire_restamped"
    _t5_reset_trash
    local base="${TEST_TMPDIR}/files/E"
    local tp="${MAC_OPS_TRASH_DIR}${base}"
    mkdir -p "${tp}/empty" "${tp}/garbage" "${tp}/far"
    print e > "${tp}/empty/f"; print g > "${tp}/garbage/f"; print f > "${tp}/far/f"
    print p > "${tp}/parent.txt"
    _mac_ops_index_read
    _t5_add_record "x1_20260101000000" "${base}/empty" "${tp}/empty" ""
    _t5_add_record "x2_20260101000000" "${base}/garbage" "${tp}/garbage" "next tuesday"
    _t5_add_record "x3_20260101000000" "${base}/far" "${tp}/far" "2999-01-01T00:00:00Z"
    _t5_add_record "x0_20260101000000" "${base}" "${tp}" "${PAST_ISO}"
    _mac_ops_index_write

    local out now e k
    now=$(date +%s)
    out=$(mac_ops_trash_expire 2>&1)
    assert_output_contains "${out}" "Trash record x1_20260101000000 has no valid expire_after ('')" "empty expire_after is warned"
    assert_output_contains "${out}" "Trash record x2_20260101000000 has no valid expire_after ('next tuesday')" "unparsable expire_after is warned"
    assert_output_contains "${out}" "Trash record x3_20260101000000 has expire_after 2999-01-01T00:00:00Z is more than 8760 hours away" "far-future expire_after is warned"
    assert_eq "$(cat "${tp}/empty/f" "${tp}/garbage/f" "${tp}/far/f" 2>/dev/null | tr -d '\n')" "egf" "re-stamped records are not purged at once"
    assert_output_contains "${out}" "postponed" "expired parent is postponed while re-stamped children are live"
    _mac_ops_index_read
    for k in x1 x2 x3; do
        _mac_ops_iso_to_epoch "${_MAC_OPS_IDX_EXPIRE[${k}_20260101000000]}"; e="${REPLY}"
        assert_eq "$([[ -n "${e}" ]] && (( e >= now + 71 * 3600 && e <= now + 73 * 3600 )) && print fresh)" "fresh" "${k}: re-stamp is persisted as now + 72h"
    done

    # Second pass: the stamp holds, no new WARN; once it passes, all are purged
    out=$(mac_ops_trash_expire 2>&1)
    assert_output_not_contains "${out}" "has no valid expire_after" "re-stamped record is not re-stamped again"
    for k in x1 x2 x3; do _t5_set_expire "${k}_20260101000000" "${PAST_ISO}"; done
    mac_ops_trash_expire >/dev/null 2>&1
    assert_eq "$([[ -e "${tp}" ]] && print kept || print purged)" "purged" "parent and children are purged once the fresh period ends"
}

test_trash_untrusted_index_paths
test_trash_bad_expire_restamped

# An oversized item is a refusal: WARN naming the configured limit, no ERROR
test_size_guard_warns() {
    print "[TEST] test_size_guard_warns"
    local f="${TEST_TMPDIR}/files/big.bin" start out rc errors
    mkdir -p "${f:h}"
    head -c 20000 /dev/zero > "${f}"
    mac_ops_log_line_count; start="${REPLY}"
    rc=0
    out=$(MAC_OPS_MAX_SINGLE_FILE_BYTES=1024 MAC_OPS_FORCE=false mac_ops_check_size_guard "${f}" 2>&1) || rc=$?
    assert_eq "${rc}" "1" "size guard refuses an item over the limit"
    assert_output_contains "${out}" "[WARN] Size guard: skipped ${f}" "oversized item logged at WARN"
    assert_output_contains "${out}" "limit of $(mac_ops_format_bytes 1024)" "message states the configured limit"
    assert_output_not_contains "${out}" "2GB" "message does not state a fixed 2GB"
    mac_ops_log_count_since "${start}" ERROR; errors="${REPLY}"
    assert_eq "${errors}" "0" "oversized item counts no run error"
    rc=0
    out=$(mac_ops_check_size_guard "${TEST_TMPDIR}/files/vanished.bin" 2>&1) || rc=$?
    assert_eq "${rc}/$(print -r -- "${out}" | grep -c 'ERROR')" "1/0" "vanished path: skipped without an ERROR"
    rm -f -- "${f}"
}
test_size_guard_warns

# Bookkeeping names in another case (case-insensitive APFS) are never
# purged; restore protection ignores case
test_trash_bookkeeping_case() {
    print "[TEST] test_trash_bookkeeping_case"
    _t5_reset_trash
    mkdir -p "${MAC_OPS_TRASH_DIR}/.staging/keep" "${MAC_OPS_TRASH_DIR}/.index-recovery/x"
    print s > "${MAC_OPS_TRASH_DIR}/.staging/keep/f"
    print r > "${MAC_OPS_TRASH_DIR}/.index-recovery/x/f"
    : >> "${MAC_OPS_TRASH_DIR}/.index.flock"
    local n out
    for n in .INDEX.JSON .Index.Flock .Staging .index-Recovery/x; do
        _mac_ops_trash_path_valid "${MAC_OPS_TRASH_DIR}/${n}"
        assert_eq "$?" "1" "trash path ${n} is a bookkeeping name, not valid"
    done
    _mac_ops_index_read
    _t5_add_record "c1_20260101000000" "/x/c1" "${MAC_OPS_TRASH_DIR}/.INDEX.JSON" "${PAST_ISO}"
    _t5_add_record "c2_20260101000000" "/x/c2" "${MAC_OPS_TRASH_DIR}/.Index.Flock" "${PAST_ISO}"
    _t5_add_record "c3_20260101000000" "/x/c3" "${MAC_OPS_TRASH_DIR}/.Staging" "${PAST_ISO}"
    _t5_add_record "c4_20260101000000" "/x/c4" "${MAC_OPS_TRASH_DIR}/.index-Recovery/x" "${PAST_ISO}"
    _mac_ops_index_write
    mac_ops_trash_expire >/dev/null 2>&1
    assert_eq "$(plutil -convert xml1 -o /dev/null "${MAC_OPS_INDEX_FILE}" >/dev/null 2>&1 && grep -c '"c1_20260101000000": {' "${MAC_OPS_INDEX_FILE}")" "1" "real index survives a record naming .INDEX.JSON"
    assert_eq "$(cat "${MAC_OPS_TRASH_DIR}/.staging/keep/f" 2>/dev/null)" "s" "real staging survives a record naming .Staging"
    assert_eq "$(cat "${MAC_OPS_TRASH_DIR}/.index-recovery/x/f" 2>/dev/null)" "r" "real recovery dir survives a record naming .index-Recovery/x"
    assert_eq "$([[ -f "${MAC_OPS_TRASH_DIR}/.index.flock" ]] && print kept)" "kept" "real lock file survives a record naming .Index.Flock"

    _mac_ops_trash_restore_target_ok "${HOME}/DOCUMENTS/x"
    assert_eq "$?" "1" "restore into ~/DOCUMENTS (case variant) is refused"
    _mac_ops_trash_restore_target_ok "${HOME}/Library/PREFERENCES"
    assert_eq "$?" "1" "restore onto ~/Library/PREFERENCES itself is refused"
    _mac_ops_trash_restore_target_ok "${HOME}/Library/Preferences/com.example.x.plist"
    assert_eq "$?" "0" "restore of a plist inside Preferences is still allowed"
    _mac_ops_trash_restore_target_ok "${MAC_OPS_HOME:h}/${(U)MAC_OPS_HOME:t}/x"
    assert_eq "$?" "1" "restore into the mac-ops home in another case is refused"
    _t5_reset_trash
}
test_trash_bookkeeping_case

# A trashed empty directory is not swept as an empty leftover: it stays in
# the trash and restorable; unindexed empty leftovers are still removed
test_trash_indexed_empty_dir_kept() {
    print "[TEST] test_trash_indexed_empty_dir_kept"
    _t5_reset_trash
    local base="${TEST_TMPDIR}/files/emptydirs" rc
    rm -rf -- "${base}"
    mkdir -p "${base}/EmptyA" "${base}/EmptyB"
    mac_ops_trash_move "${base}/EmptyA" "test" "test-module" >/dev/null 2>&1
    mac_ops_trash_move "${base}/EmptyB" "test" "test-module" >/dev/null 2>&1
    mkdir -p "${MAC_OPS_TRASH_DIR}/leftover/deeper"
    assert_eq "$([[ -d "${MAC_OPS_TRASH_DIR}${base}/EmptyA" ]] && print yes)" "yes" "empty directory moved to the trash"
    mac_ops_trash_expire >/dev/null 2>&1
    assert_eq "$([[ -d "${MAC_OPS_TRASH_DIR}${base}/EmptyA" ]] && print kept || print swept)" "kept" "purge pass keeps an indexed empty directory"
    assert_eq "$([[ -e "${MAC_OPS_TRASH_DIR}/leftover" ]] && print kept || print swept)" "swept" "unindexed empty leftovers are still removed"
    rc=0; mac_ops_trash_restore "${base}/EmptyA" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}/$([[ -d "${base}/EmptyA" ]] && print back)" "0/back" "trashed empty directory is restorable after a purge pass"
    assert_eq "$([[ -d "${MAC_OPS_TRASH_DIR}${base}/EmptyB" ]] && print kept || print swept)" "kept" "restore sweep keeps another indexed empty directory"
    rm -rf -- "${base}"
    _t5_reset_trash
}
test_trash_indexed_empty_dir_kept

# A source that vanished between selection and move is a skip (no ERROR);
# a move that genuinely fails is still an ERROR
test_trash_move_vanished_source() {
    print "[TEST] test_trash_move_vanished_source"
    _t5_reset_trash
    local base="${TEST_TMPDIR}/files/vanish" start rc out
    rm -rf -- "${base}"; mkdir -p "${base}"
    mkdir -p "${MAC_OPS_LOG_DIR}"

    mac_ops_log_line_count; start="${REPLY}"
    rc=0; out=$(mac_ops_trash_move "${base}/gone" "test" "cache-cleanup" 2>&1) || rc=$?
    assert_eq "${rc}" "1" "vanished source: not moved"
    assert_output_contains "${out}" "Skipped, no longer exists" "vanished source: logged as a skip"
    mac_ops_log_count_since "${start}" ERROR
    assert_eq "${REPLY}" "0" "vanished source: no run error"

    # Vanishes after the checks, while waiting to be renamed
    mkdir -p "${base}/race1"; print x > "${base}/race1/f"
    mac_ops_log_line_count; start="${REPLY}"
    rc=0; out=$(
        _mac_ops_trash_rename() { command rm -rf -- "${1}"; return 1; }
        mac_ops_trash_move "${base}/race1" "test" "orphan-app-cleanup" 2>&1) || rc=$?
    assert_eq "${rc}" "1" "source vanished before the rename: not moved"
    mac_ops_log_count_since "${start}" ERROR
    assert_eq "${REPLY}" "0" "source vanished before the rename: no run error"

    # Two modules moving the same directory at once: one moves it, no ERROR
    mkdir -p "${base}/Caches/com.example.shared"; print x > "${base}/Caches/com.example.shared/f"
    mac_ops_log_line_count; start="${REPLY}"
    ( mac_ops_trash_move "${base}/Caches/com.example.shared" "cache-expired" "cache-cleanup" >/dev/null 2>&1 ) &
    ( mac_ops_trash_move "${base}/Caches/com.example.shared" "orphan-app-cache" "orphan-app-cleanup" >/dev/null 2>&1 ) &
    wait
    mac_ops_log_count_since "${start}" ERROR
    assert_eq "${REPLY}" "0" "parallel moves of the same directory: no run error"
    _mac_ops_index_read
    local k n=0
    for k in "${_MAC_OPS_IDX_KEYS[@]}"; do
        [[ "${_MAC_OPS_IDX_ORIG[${k}]}" == "${base}/Caches/com.example.shared" ]] && n=$((n + 1))
    done
    assert_eq "${n}/$([[ -e "${base}/Caches/com.example.shared" ]] && print left || print moved)" "1/moved" "parallel moves of the same directory: moved once"

    # Parent not searchable (chmod 000, like a TCC denial): the item is not
    # "vanished", it cannot be reached - still an ERROR
    mkdir -p "${base}/locked/item"; print x > "${base}/locked/item/f"
    chmod 000 "${base}/locked"
    _mac_ops_trash_source_vanished "${base}/locked/item"
    assert_eq "$?" "1" "unsearchable parent: not treated as vanished"
    _mac_ops_trash_source_vanished "${base}/gone"
    assert_eq "$?" "0" "missing item in a searchable parent: vanished"
    mac_ops_log_line_count; start="${REPLY}"
    rc=0; out=$(mac_ops_trash_move "${base}/locked/item" "test" "cache-cleanup" 2>&1) || rc=$?
    chmod 755 "${base}/locked"
    assert_eq "${rc}" "1" "unsearchable parent: not moved"
    assert_output_not_contains "${out}" "Skipped, no longer exists" "unsearchable parent: not logged as a skip"
    mac_ops_log_count_since "${start}" ERROR
    assert_eq "${REPLY}" "1" "unsearchable parent: still an ERROR"
    assert_eq "$(cat "${base}/locked/item/f" 2>/dev/null)" "x" "unsearchable parent: item left in place"

    # A genuine failure (source still there) is not masked
    mkdir -p "${base}/stuck"; print x > "${base}/stuck/f"
    mac_ops_log_line_count; start="${REPLY}"
    rc=0; out=$(
        _mac_ops_trash_rename() { return 1; }
        _mac_ops_trash_copy_verified() { return 1; }
        mac_ops_trash_move "${base}/stuck" "test" "cache-cleanup" 2>&1) || rc=$?
    assert_eq "${rc}" "1" "failed move: returns 1"
    mac_ops_log_count_since "${start}" ERROR
    assert_eq "${REPLY}" "1" "failed move of an existing source: still an ERROR"
    assert_eq "$(cat "${base}/stuck/f" 2>/dev/null)" "x" "failed move leaves the source in place"
    rm -rf -- "${base}"
    _t5_reset_trash
}
test_trash_move_vanished_source

# System daemons are protected processes (the list once kept in an unread
# config/protected-processes.plist)
test_protected_system_processes() {
    print "[TEST] test_protected_system_processes"
    local p
    for p in kernel_task launchd WindowServer diskarbitrationd configd UserEventAgent trustd securityd syslogd notifyd logd powerd; do
        mac_ops_is_process_protected "${p}" >/dev/null 2>&1
        assert_eq "$?" "1" "protected process: ${p}"
    done
    mac_ops_is_process_protected "SomeUserApp" >/dev/null 2>&1
    assert_eq "$?" "0" "an ordinary process is not protected"
    assert_eq "$([[ -e "${MAC_OPS_ROOT}/config/protected-processes.plist" ]] && print present || print gone)" "gone" "unread protected-processes.plist is removed"
}
test_protected_system_processes

# cache-cleanup (dry-run, fixture HOME): ms-playwright-mcp is never moved,
# and the installed-app check matches bundle IDs as fixed strings
test_cache_cleanup_names() {
    print "[TEST] test_cache_cleanup_names"
    local fx="${TEST_TMPDIR}/cachefx" out d
    mkdir -p "${fx}/home/Library/Caches" "${fx}/home/Applications/Fx.app/Contents"
    plutil -create xml1 "${fx}/home/Applications/Fx.app/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "org.macopstestXfixture" "${fx}/home/Applications/Fx.app/Contents/Info.plist"
    for d in ms-playwright-mcp ms-playwright org.macopstest.fixture org.macopstestXfixture; do
        mkdir -p "${fx}/home/Library/Caches/${d}"
        print x > "${fx}/home/Library/Caches/${d}/f"
    done
    out=$(HOME="${fx}/home" zsh -f -c '
        MAC_OPS_ROOT="$1"; fx="$2"
        export MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_DIR="${fx}/ops/.logs" MAC_OPS_TRASH_DIR="${fx}/ops/.trash"
        export MAC_OPS_DRY_RUN=true MAC_OPS_VERBOSE=true MAC_OPS_SCHEDULED=false
        for f in core/config core/logger core/trash core/safety core/ignore utils/format utils/security-keywords utils/running; do
            source "${MAC_OPS_ROOT}/lib/${f}.zsh"
        done
        source "${MAC_OPS_ROOT}/lib/modules/tmp-cleanup.zsh"
        source "${MAC_OPS_ROOT}/lib/modules/cache-cleanup.zsh"
        _mac_ops_fc_load_running_apps() { _MAC_OPS_FC_RUNNING_BUNDLES=""; return 0; }
        mac_ops_cache_cleanup
    ' _ "${MAC_OPS_ROOT}" "${fx}" 2>&1)
    assert_output_contains "${out}" "Protected, skipped (cache-cleanup): ${fx}/home/Library/Caches/ms-playwright-mcp (reason: not a disposable cache)" "ms-playwright-mcp is never moved"
    assert_output_contains "${out}" "Protected, skipped (cache-cleanup): ${fx}/home/Library/Caches/ms-playwright (reason: not a disposable cache)" "ms-playwright is never moved"
    assert_output_contains "${out}" "Installed app cache protected: org.macopstestXfixture" "installed bundle ID still protects its cache"
    assert_output_not_contains "${out}" "Installed app cache protected: org.macopstest.fixture" "a dot in a cache name is not a regex wildcard"
    assert_eq "$(ls "${fx}/home/Library/Caches" | grep -c .)" "4" "dry-run moved nothing"
}
test_cache_cleanup_names

# install / monitor setup: a failed launchctl load is an error with a
# non-zero exit. launchctl is a shell function here, never the real one.
test_install_launchctl_failure() {
    print "[TEST] test_install_launchctl_failure"
    local fx="${TEST_TMPDIR}/installfx" out mode
    for mode in loadfail rcfail notlisted ok; do
        mkdir -p "${fx}/${mode}/home"
        out=$(HOME="${fx}/${mode}/home" zsh -f -c '
            MAC_OPS_ROOT="$1"; mode="$2"; calls="$3"
            export MAC_OPS_HOME="${HOME}/.mac-ops" MAC_OPS_LOG_DIR="${HOME}/.mac-ops/.logs"
            export MAC_OPS_DRY_RUN=false MAC_OPS_SCHEDULED=false
            source "${MAC_OPS_ROOT}/lib/core/config.zsh"; source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
            launchctl() {
                print -r -- "$*" >> "${calls}"
                case "$1:${mode}" in
                    load:loadfail) print "Load failed: 5: Input/output error"; return 0 ;;
                    load:rcfail) return 3 ;;
                    list:notlisted|list:loadfail|list:rcfail) return 1 ;;
                esac
                return 0
            }
            [[ "$(whence -w launchctl)" == "launchctl: function" ]] || { print "REAL_LAUNCHCTL"; exit 9; }
            source "${MAC_OPS_ROOT}/lib/core/schedule.zsh"
            source <(sed -n -e "/^_mac_ops_cmd_install() {/,/^}/p" -e "/^_mac_ops_cmd_monitor() {/,/^}/p" "${MAC_OPS_ROOT}/bin/mac-ops")
            n=0
            rc=0; o=$(_mac_ops_cmd_install 2>&1) || rc=$?; print "install_rc=${rc}"
            [[ "${o}" == *"[ERROR] launchctl load failed"* ]] && n=$((n + 1))
            rc=0; o=$(_mac_ops_cmd_monitor setup 2>&1) || rc=$?; print "monitor_rc=${rc}"
            [[ "${o}" == *"[ERROR] launchctl load failed"* ]] && n=$((n + 1))
            print "${n}"
        ' _ "${MAC_OPS_ROOT}" "${mode}" "${fx}/${mode}/calls" 2>&1)
        assert_output_not_contains "${out}" "REAL_LAUNCHCTL" "${mode}: launchctl is the test function"
        if [[ "${mode}" == ok ]]; then
            assert_output_contains "${out}" "install_rc=0" "launchctl load ok: install exits 0"
            assert_output_contains "${out}" "monitor_rc=0" "launchctl load ok: monitor setup exits 0"
        else
            assert_output_contains "${out}" "install_rc=1" "${mode}: install exits non-zero"
            assert_output_contains "${out}" "monitor_rc=1" "${mode}: monitor setup exits non-zero"
            assert_eq "${out##*$'\n'}" "2" "${mode}: failure logged as ERROR for both agents"
        fi
        assert_output_contains "$(cat "${fx}/${mode}/calls" 2>/dev/null)" "load ${fx}/${mode}/home/Library/LaunchAgents/com.mac-ops.cleanup.plist" "${mode}: load called on the fixture plist"
    done
}
test_install_launchctl_failure

# monitor kill: a protected process is skipped, an ordinary one gets SIGTERM.
# ps and kill are shell functions over a fake process list; no real process
# is listed or signalled.
test_monitor_kill_protected() {
    print "[TEST] test_monitor_kill_protected"
    local fx="${TEST_TMPDIR}/monitorfx" out input
    mkdir -p "${fx}/home"
    for input in all 101 202; do
        : > "${fx}/kills"
        out=$(print -r -- "${input}" | HOME="${fx}/home" zsh -f -c '
            MAC_OPS_ROOT="$1"; kills="$2"
            export MAC_OPS_HOME="${HOME}/.mac-ops" MAC_OPS_LOG_DIR="${HOME}/.mac-ops/.logs" MAC_OPS_SCHEDULED=false
            for f in core/config core/logger core/safety utils/format utils/security-keywords; do source "${MAC_OPS_ROOT}/lib/${f}.zsh"; done
            source "${MAC_OPS_ROOT}/lib/modules/monitor.zsh"
            ps() {
                if [[ "$1" == "-p" && "$3 $4" == "-o ppid=" ]]; then
                    print -r -- "1"
                    return 0
                fi
                # Session (#89): this shell has its own group and a terminal,
                # the listed processes are in other groups without a terminal
                if [[ "$1" == "-p" && "$3 $4" == "-o pgid=,tty=" ]]; then
                    if [[ "$2" == "$$" ]]; then print -r -- "$$ ttys900"; else print -r -- "$2 ??"; fi
                    return 0
                fi
                if [[ "$1" == "-p" ]]; then
                    case "$2" in
                        101) print -r -- "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer" ;;
                        202) print -r -- "/usr/local/bin/my-node-app" ;;
                    esac
                    return 0
                fi
                print -r -- "  PID    RSS  %CPU COMM"
                print -r -- "  101 2097152  1.0 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
                print -r -- "  202 2097152  1.0 /usr/local/bin/my-node-app"
            }
            kill() { print -r -- "$*" >> "${kills}"; return 0; }
            [[ "$(whence -w kill)" == "kill: function" && "$(whence -w ps)" == "ps: function" ]] || { print REAL_KILL_OR_PS; exit 9; }
            mac_ops_monitor_kill 500
        ' _ "${MAC_OPS_ROOT}" "${fx}/kills" 2>&1)
        assert_output_not_contains "${out}" "REAL_KILL_OR_PS" "monitor kill ${input}: kill and ps are test functions"
        assert_eq "$(grep -c -- '-15 101' "${fx}/kills")" "0" "monitor kill ${input}: protected WindowServer (PID 101) is not signalled"
        case "${input}" in
            all|202)
                assert_eq "$(cat "${fx}/kills")" "-15 202" "monitor kill ${input}: ordinary process (PID 202) gets SIGTERM" ;;
            101)
                assert_eq "$(grep -c . "${fx}/kills")" "0" "monitor kill 101: nothing signalled"
                assert_output_contains "${out}" "Skipping protected process: WindowServer (PID 101)" "monitor kill 101: protected process reported as skipped" ;;
        esac
    done
}
test_monitor_kill_protected

print ""

# =============================================================================
# Self-protection (item 11): same in-shell environment as the trash section
# =============================================================================
assert_refused() {
    mac_ops_is_path_safe "$1" >/dev/null 2>&1
    assert_eq "$?" "1" "$2"
}

test_selfprotect_mac_ops_home() {
    print "[TEST] selfprotect_mac_ops_home"
    assert_refused "${MAC_OPS_HOME}" "mac-ops home refused"
    assert_refused "${MAC_OPS_HOME}/" "mac-ops home with trailing slash refused"
    assert_refused "${MAC_OPS_TRASH_DIR}/Users/x/file" "child of mac-ops trash refused"
    assert_refused "${MAC_OPS_HOME}/sub/../.logs/a.log" "dotdot inside mac-ops home refused"
    assert_refused "${HOME}/../${MAC_OPS_HOME:t}/.trash" "dotdot into mac-ops home refused"
}

test_selfprotect_companion_dirs() {
    print "[TEST] selfprotect_companion_dirs"
    assert_refused "${HOME}/.mac-optimize" ".mac-optimize refused"
    assert_refused "${HOME}/.mac-optimize/child/file.txt" "child of .mac-optimize refused"
}

test_selfprotect_tmp_parking_dirs() {
    print "[TEST] selfprotect_tmp_parking_dirs"
    local n base
    for n in Users Library Applications usr opt private; do
        for base in /tmp /private/tmp; do
            assert_refused "${base}/${n}" "${base}/${n} refused"
            assert_refused "${base}/${n}/" "${base}/${n}/ (trailing slash) refused"
            assert_refused "${base}/${n}/child/x" "child of ${base}/${n} refused"
        done
    done
    assert_refused "/tmp/foo/../Users/x" "dotdot into /tmp/Users refused"
    assert_refused "/tmp//Users//x" "double slashes in /tmp/Users path refused"
}

test_selfprotect_symlink() {
    print "[TEST] selfprotect_symlink"
    mkdir -p "${MAC_OPS_HOME}"
    ln -sfn "${MAC_OPS_HOME}" "${TEST_TMPDIR}/link-to-home"
    assert_refused "${TEST_TMPDIR}/link-to-home/.trash" "symlink into mac-ops home refused"
}

test_selfprotect_allows_ordinary() {
    print "[TEST] selfprotect_allows_ordinary"
    mkdir -p "${HOME}/Library/Caches/com.example.app"
    mac_ops_is_path_safe "${HOME}/Library/Caches/com.example.app" >/dev/null 2>&1
    assert_eq "$?" "0" "ordinary cache path allowed"
    mac_ops_is_path_safe "/tmp/Usersfoo/x" >/dev/null 2>&1
    assert_eq "$?" "0" "/tmp/Usersfoo (prefix lookalike) allowed"
    mac_ops_is_path_safe "${MAC_OPS_HOME}-other/x" >/dev/null 2>&1
    assert_eq "$?" "0" "mac-ops home prefix lookalike allowed"
}

# mac_ops_trash_move itself refuses protected sources, so a module that does
# not call mac_ops_is_path_safe cannot move them. Nothing is created outside
# the fixture: the /tmp parking paths are refused before any existence check,
# and only never-existing children of them are named (a regression must not
# move real parked items into the fixture trash).
test_selfprotect_trash_move_refuses() {
    print "[TEST] selfprotect_trash_move_refuses"
    _t5_reset_trash
    mkdir -p "${MAC_OPS_HOME}/sub" "${HOME}/.mac-optimize/rec"
    print "keep" > "${MAC_OPS_HOME}/sub/f.txt"
    print "keep" > "${HOME}/.mac-optimize/rec/f.txt"
    ln -sfn "${MAC_OPS_HOME}" "${TEST_TMPDIR}/link-to-home"
    local p out rc nx="mac-ops-test-nonexistent-$$-${RANDOM}"
    for p in "${MAC_OPS_HOME}/sub" "${MAC_OPS_HOME}/sub/f.txt" "${MAC_OPS_LOG_DIR}" \
             "${HOME}/.mac-optimize" "${HOME}/.mac-optimize/rec" \
             "${TEST_TMPDIR}/link-to-home/sub" \
             /tmp/{Users,Library,Applications,usr,opt,private}/"${nx}" \
             /private/tmp/{Users,Library,Applications,usr,opt,private}/"${nx}"; do
        out=$(mac_ops_trash_move "${p}" "test" "test-module" 2>&1); rc=$?
        assert_eq "${rc}" "1" "trash_move refuses ${p}"
        assert_output_contains "${out}" "[WARN] Not moved, protected path" "refusal of ${p} logged at WARN"
    done
    assert_eq "$(cat "${MAC_OPS_HOME}/sub/f.txt" 2>/dev/null)" "keep" "mac-ops home content untouched"
    assert_eq "$(cat "${HOME}/.mac-optimize/rec/f.txt" 2>/dev/null)" "keep" ".mac-optimize content untouched"
    _t5_record_count
    assert_eq "${REPLY}" "0" "nothing indexed for refused moves"
}

test_selfprotect_mac_ops_home
test_selfprotect_companion_dirs
test_selfprotect_tmp_parking_dirs
test_selfprotect_symlink
test_selfprotect_allows_ordinary
test_selfprotect_trash_move_refuses

print ""

# =============================================================================
# Loud data moves (item 7): settings/app-data areas are WARNed and counted
# =============================================================================
test_data_move_logged_and_counted() {
    print "[TEST] data_move_logged_and_counted"
    _t5_reset_trash
    local src="${HOME}/Library/Application Support/X"
    mkdir -p "${src}" "${HOME}/Library/Caches/com.example.data"
    print "settings" > "${src}/prefs.json"
    print "cache" > "${HOME}/Library/Caches/com.example.data/c.bin"
    MAC_OPS_DATA_MOVED_COUNT=0
    local log_before=0
    [[ -f "${MAC_OPS_LOG_FILE}" ]] && log_before=$(wc -l < "${MAC_OPS_LOG_FILE}")
    mac_ops_trash_move "${src}" "orphan app data" "orphan-app-cleanup" >/dev/null 2>&1
    assert_eq "$?" "0" "move from Application Support succeeds"
    assert_eq "${MAC_OPS_DATA_MOVED_COUNT}" "1" "data move counted"
    local new_log
    new_log=$(tail -n +$((log_before + 1)) "${MAC_OPS_LOG_FILE}" 2>/dev/null)
    assert_output_contains "${new_log}" "[WARN] Moved settings/app data to trash: ${src} (module: orphan-app-cleanup, reason: orphan app data)" "data move logged at WARN with module and reason"

    mac_ops_trash_move "${HOME}/Library/Caches/com.example.data" "cache-expired" "cache-cleanup" >/dev/null 2>&1
    assert_eq "${MAC_OPS_DATA_MOVED_COUNT}" "1" "cache move is not counted as data"

    mkdir -p "${HOME}/Library/Preferences/p.d"
    MAC_OPS_DRY_RUN=true mac_ops_trash_move "${HOME}/Library/Preferences/p.d" "test" "test-module" >/dev/null 2>&1
    assert_eq "${MAC_OPS_DATA_MOVED_COUNT}" "2" "dry-run data move counted too"
    assert_eq "$([[ -d "${HOME}/Library/Preferences/p.d" ]] && print kept)" "kept" "dry-run moves nothing"

    local out
    out=$(mac_ops_print_report "10 1000 0 0" "10 1000 0 0" "3" "100" "0" "2")
    assert_output_contains "${out}" "2 data items moved" "run summary shows data items moved"
}

test_data_move_count_survives_parallel_stats() {
    print "[TEST] data_move_count_survives_parallel_stats"
    reset_fixture
    local out
    out=$(fx_zsh -- '
        for f in ${(v)MAC_OPS_MODULE_MAP}; do eval "${f}() { :; }"; done
        mac_ops_cache_cleanup() { MAC_OPS_CLEANED_COUNT=3; MAC_OPS_DATA_MOVED_COUNT=2; }
        mac_ops_tmp_cleanup() { MAC_OPS_DATA_MOVED_COUNT=1; }
        mkdir -p "${MAC_OPS_HOME}/stats" "${MAC_OPS_LOG_DIR}"
        MAC_OPS_CLEANED_COUNT=0 MAC_OPS_CLEANED_BYTES=0 MAC_OPS_DATA_MOVED_COUNT=0
        mac_ops_load_config
        mac_ops_run_modules "" "${MAC_OPS_HOME}/stats" >/dev/null 2>&1
        print "count=${MAC_OPS_CLEANED_COUNT} data=${MAC_OPS_DATA_MOVED_COUNT}"' 2>&1)
    assert_output_contains "${out}" "count=3 data=3" "data-moved count from parallel modules is summed via stats files"
}

test_data_move_logged_and_counted
test_data_move_count_survives_parallel_stats

print ""

# =============================================================================
# Honest numbers (item 10): trashed bytes are not "freed"; real df change
# =============================================================================
source "${MAC_OPS_ROOT}/lib/utils/notify.zsh"

test_report_wording_honest() {
    print "[TEST] report_wording_honest"
    local out
    out=$(MAC_OPS_TRASH_RETENTION_HOURS=48 mac_ops_print_report "10 5000000 0 0" "10 5000000 0 0" "4" "2097152" "0" "0")
    assert_output_contains "${out}" "4 items (2.0 MB) moved to trash (purged after 48 hours)" "summary says moved to trash with the retention setting"
    assert_output_not_contains "${out}" "cleaned:" "summary no longer says files cleaned"
    assert_output_contains "${out}" "free space not increased yet (space is reclaimed when the trash is purged)" "zero df change: reclaimed at purge"
    out=$(mac_ops_print_report "10 5000000 0 0" "10 4000000 0 0" "1" "10" "0")
    assert_output_contains "${out}" "free space not increased yet" "negative df change: reclaimed at purge"
    out=$(mac_ops_print_report "10 1048576 0 0" "9 4194304 0 0" "1" "10" "0")
    assert_output_contains "${out}" "free space +3.0 MB" "positive df change reported separately"
    out=$(MAC_OPS_DRY_RUN=true mac_ops_print_report "10 1 0 0" "10 1 0 0" "2" "10" "0")
    assert_output_contains "${out}" "would be moved to trash (dry run)" "dry-run summary does not claim a move"
}

test_notify_message_honest() {
    print "[TEST] notify_message_honest"
    local msg
    msg=$(MAC_OPS_TRASH_RETENTION_HOURS=72 mac_ops_notify_message "5" "1048576" "2" "1000000" "1000000" "1")
    assert_output_contains "${msg}" "5 items (1.0 MB) moved to trash (purged after 72 hours)" "notification says moved to trash"
    assert_output_contains "${msg}" "1 data items moved" "notification includes data items moved"
    assert_output_contains "${msg}" "2 processes terminated" "notification includes terminated processes"
    assert_output_contains "${msg}" "space is reclaimed when the trash is purged" "notification: no df gain, reclaimed at purge"
    assert_output_not_contains "${msg}" "freed" "notification never says freed"
    msg=$(mac_ops_notify_message "1" "10" "0" "1048576" "3145728" "0")
    assert_output_contains "${msg}" "free space +2.0 MB" "notification reports real df gain"
    msg=$(mac_ops_notify_message "0" "0" "0" "1" "1" "0")
    assert_eq "${msg}" "" "nothing to report: empty message"
}

test_report_wording_honest
test_notify_message_honest

print ""

# =============================================================================
# Failure notification (item 12): osascript is replaced by a recording stub
# =============================================================================
OSA_CALLS="${TEST_TMPDIR}/osascript.calls"
osascript() { print -r -- "$*" >> "${OSA_CALLS}"; }

_t12_run_end() {
    : > "${OSA_CALLS}"
    MAC_OPS_CLEANED_COUNT=0 MAC_OPS_CLEANED_BYTES=0 MAC_OPS_KILLED_COUNT=0 MAC_OPS_DATA_MOVED_COUNT=0
    MAC_OPS_SCHEDULED=true mac_ops_notify_run_end "$1" "$2" 1000 1000
}

test_failure_notification() {
    print "[TEST] failure_notification"
    local start calls
    mkdir -p "${MAC_OPS_LOG_DIR}"

    # ERROR from a parallel module subshell, zero items, exit status 0
    mac_ops_log_line_count; start="${REPLY}"
    ( MAC_OPS_SCHEDULED=true; mac_ops_log_error "module failed: boom"; mac_ops_log_warn "something odd" )
    _t12_run_end "${start}" 0
    calls=$(cat "${OSA_CALLS}")
    assert_output_contains "${calls}" "Mac-Ops Run Had Errors" "ERROR with zero items: notification sent"
    assert_output_contains "${calls}" "1 errors, 1 warnings logged" "notification counts ERROR and WARN lines since run start"

    # Clean zero-item run (INFO only): no notification
    mac_ops_log_line_count; start="${REPLY}"
    ( MAC_OPS_SCHEDULED=true; mac_ops_log_info "all fine" )
    _t12_run_end "${start}" 0
    assert_eq "$(grep -c . "${OSA_CALLS}")" "0" "clean zero-item run: no notification"

    # Non-zero exit status without an ERROR line
    mac_ops_log_line_count; start="${REPLY}"
    _t12_run_end "${start}" 1
    assert_output_contains "$(cat "${OSA_CALLS}")" "Run failed (exit status 1)" "non-zero exit: notification sent"

    # Interactive (not scheduled) runs: a failed one is notified too, a
    # successful one is not (its output is on the terminal)
    : > "${OSA_CALLS}"
    MAC_OPS_SCHEDULED=false mac_ops_notify_run_end 0 1 >/dev/null 2>&1
    assert_output_contains "$(cat "${OSA_CALLS}")" "Run failed (exit status 1)" "failed interactive run: notification sent"
    : > "${OSA_CALLS}"
    mac_ops_log_line_count; start="${REPLY}"
    MAC_OPS_CLEANED_COUNT=3 MAC_OPS_SCHEDULED=false mac_ops_notify_run_end "${start}" 0 >/dev/null 2>&1
    assert_eq "$(grep -c . "${OSA_CALLS}")" "0" "successful interactive run: no notification"
    : > "${OSA_CALLS}"
    mac_ops_log_line_count; start="${REPLY}"
    ( MAC_OPS_SCHEDULED=false; mac_ops_log_error "manual failure" )
    MAC_OPS_SCHEDULED=false mac_ops_notify_run_end "${start}" 0 >/dev/null 2>&1
    assert_output_contains "$(cat "${OSA_CALLS}")" "Mac-Ops Run Had Errors" "interactive run with an ERROR: notification sent"
}

test_failure_notification

# The same failure is notified once per repeat interval; a new one at once;
# a missing or corrupt state file means notify. Successful runs notify only
# with Notify.OnSuccess.
test_notification_dedup() {
    print "[TEST] notification_dedup"
    local start state="${MAC_OPS_HOME}/.notify-failure.state"
    mkdir -p "${MAC_OPS_HOME}" "${MAC_OPS_LOG_DIR}"
    rm -f -- "${state}"
    _t13_fail() {
        mac_ops_log_line_count; start="${REPLY}"
        ( MAC_OPS_SCHEDULED=true; mac_ops_log_error "$1" )
        : > "${OSA_CALLS}"
        _t12_run_end "${start}" 0 >/dev/null 2>&1
        grep -c . "${OSA_CALLS}"
    }
    assert_eq "$(_t13_fail "disk full at hour 1")" "1" "first failure: notified"
    assert_eq "$([[ -f "${state}" ]] && head -n 1 "${state}" | grep -cE '^[0-9]+ [0-9a-f]{64}$')" "1" "failure state recorded as '<epoch> <sha256>'"
    assert_eq "$(_t13_fail "disk full at hour 1")" "0" "same failure again within 24h: not notified"
    assert_eq "$(_t13_fail "a different failure")" "1" "different failure: notified at once"
    assert_eq "$(_t13_fail "a different failure")" "0" "that failure repeated: not notified"
    print -r -- "garbage" > "${state}"
    assert_eq "$(_t13_fail "a different failure")" "1" "corrupt state file: notified"
    print -r -- "$(( $(date +%s) - 25 * 3600 )) $(cut -d' ' -f2 "${state}")" > "${state}"
    assert_eq "$(_t13_fail "a different failure")" "1" "same failure after the repeat interval: notified again"
    rm -f -- "${state}"
    assert_eq "$(_t13_fail "a different failure")" "1" "missing state file: notified"
    assert_eq "$(MAC_OPS_NOTIFY_REPEAT_HOURS=1; _t13_fail "a different failure")" "0" "repeat interval setting honoured"
    unset -f _t13_fail

    # Successful scheduled run that cleaned something: silent by default
    : > "${OSA_CALLS}"
    mac_ops_log_line_count; start="${REPLY}"
    ( MAC_OPS_SCHEDULED=true MAC_OPS_CLEANED_COUNT=5 MAC_OPS_CLEANED_BYTES=100 MAC_OPS_KILLED_COUNT=0 MAC_OPS_DATA_MOVED_COUNT=0
      mac_ops_notify_run_end "${start}" 0 1000 1000 ) >/dev/null 2>&1
    assert_eq "$(grep -c . "${OSA_CALLS}")" "0" "successful scheduled run: no notification by default"
    ( MAC_OPS_SCHEDULED=true MAC_OPS_NOTIFY_ON_SUCCESS=true MAC_OPS_CLEANED_COUNT=5 MAC_OPS_CLEANED_BYTES=100 MAC_OPS_KILLED_COUNT=0 MAC_OPS_DATA_MOVED_COUNT=0
      mac_ops_notify_run_end "${start}" 0 1000 1000 ) >/dev/null 2>&1
    assert_output_contains "$(cat "${OSA_CALLS}")" "Mac-Ops Cleanup Completed" "successful scheduled run: notified with Notify.OnSuccess=true"
    rm -f -- "${state}"
}
test_notification_dedup
unset -f osascript

# =============================================================================
# Run lock and exit handling: the lock is held for the whole run and every
# way a run ends (normal, ERR_EXIT abort, TERM) finishes it once
# =============================================================================
print "[TEST] run_lock_and_exit_handling"

# Run snippet in a fresh zsh under ERR_EXIT with lock/run/notify loaded and
# osascript replaced by a recording stub (never the real one)
_ta_run() {
    fx_zsh MAC_OPS_SCHEDULED=true -- "
        source \"\${MAC_OPS_ROOT}/lib/core/lock.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/trash.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/run.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/utils/format.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/utils/notify.zsh\"
        osascript() { print -r -- \"\$*\" >> '${FX_OPS}/osa.calls'; }
        mac_ops_init_dirs
        mac_ops_run_start
        mac_ops_setup_trap
        mac_ops_acquire_lock
        _MAC_OPS_RUN_LOCKED=true
        $1"
}
TA_LOG="${FX_OPS}/.logs/mac-ops.log"

test_run_lock_held() {
    reset_fixture
    local out
    # Setting up the traps again while the lock is held (the old function
    # released it on return through a function-scoped EXIT trap)
    out=$(_ta_run 'mac_ops_setup_trap
        f() { return 0; }; f
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] && print "LOCK_HELD_AFTER_SETUP"
        mac_ops_run_finish 0
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] || print "LOCK_RELEASED_AT_FINISH"' 2>&1)
    assert_output_contains "${out}" "LOCK_HELD_AFTER_SETUP" "lock still held after mac_ops_setup_trap returns"
    assert_output_contains "${out}" "LOCK_RELEASED_AT_FINISH" "lock released by mac_ops_run_finish"
    assert_output_not_contains "$(cat "${TA_LOG}" 2>/dev/null)" "[WARN]" "normal run: no spurious WARN"
    assert_output_not_contains "$(cat "${TA_LOG}" 2>/dev/null)" "aborted" "normal run: not logged as aborted"
    assert_output_not_contains "$(cat "${FX_OPS}/osa.calls" 2>/dev/null)" "Run failed" "normal run: no failure notification"
}

test_run_errexit_abort() {
    reset_fixture
    local rc=0
    _ta_run 'g() { false; print "NOT_REACHED"; }; g' >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "1" "ERR_EXIT abort: exit status 1"
    assert_eq "$([[ -e "${FX_OPS}/mac-ops.lock" ]] && print held || print released)" "released" "ERR_EXIT abort: lock released"
    assert_output_contains "$(cat "${TA_LOG}" 2>/dev/null)" "Run aborted (command failed, exit status 1)" "ERR_EXIT abort: failure logged"
    assert_output_contains "$(cat "${FX_OPS}/osa.calls" 2>/dev/null)" "Run failed (exit status 1)" "ERR_EXIT abort: scheduled failure notification sent"
    assert_output_contains "$(cat "${FX_OPS}"/runs/*.json 2>/dev/null)" '"exit_status": 1,' "ERR_EXIT abort: manifest records the failure"
}

test_run_errexit_ignored_where_off() {
    reset_fixture
    local out
    out=$(_ta_run 'h() { setopt LOCAL_OPTIONS NO_ERR_EXIT; false; print "H_CONTINUES"; }; h
        ( false ) || true
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] && print "LOCK_STILL_HELD"
        mac_ops_run_finish 0' 2>&1)
    assert_output_contains "${out}" "H_CONTINUES" "failure in a NO_ERR_EXIT function does not abort"
    assert_output_contains "${out}" "LOCK_STILL_HELD" "failure in NO_ERR_EXIT function / subshell keeps the lock"
    assert_output_not_contains "$(cat "${TA_LOG}" 2>/dev/null)" "aborted" "no abort logged for handled failures"
}

test_run_term_signal() {
    reset_fixture
    local rc=0
    _ta_run 'kill -TERM $$; sleep 1; print "NOT_REACHED"' >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "143" "TERM: exit status 143"
    assert_eq "$([[ -e "${FX_OPS}/mac-ops.lock" ]] && print held || print released)" "released" "TERM: lock released"
    assert_output_contains "$(cat "${TA_LOG}" 2>/dev/null)" "Run aborted (signal TERM, exit status 143)" "TERM: logged once"
    assert_eq "$(grep -c "Run aborted" "${TA_LOG}" 2>/dev/null)" "1" "TERM: finished exactly once"
    assert_output_contains "$(cat "${FX_OPS}/osa.calls" 2>/dev/null)" "Run failed (exit status 143)" "TERM: scheduled failure notification sent"
}

test_run_explicit_exit() {
    reset_fixture
    local rc=0
    _ta_run 'exit 3' >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "3" "explicit exit: status kept"
    assert_eq "$([[ -e "${FX_OPS}/mac-ops.lock" ]] && print held || print released)" "released" "explicit exit: lock released"
}

test_run_lock_held
test_run_errexit_abort
test_run_errexit_ignored_where_off
test_run_term_signal

# Run lock: stale detection by PID plus process start time, atomic acquire
_tl_lock() {
    fx_zsh -- "
        source \"\${MAC_OPS_ROOT}/lib/core/lock.zsh\"
        mac_ops_init_dirs
        $1"
}
_tl_start_of() {
    _tl_lock "_mac_ops_lock_pid_start $1 && print -r -- \"\${REPLY}\"" 2>/dev/null
}

test_run_lock_stale_and_live() {
    reset_fixture
    local out rc lock="${FX_OPS}/mac-ops.lock" me_start
    me_start=$(_tl_start_of $$)
    assert_eq "${me_start//[0-9]/}" "" "start time of a live PID is read (digits only)"

    # PID reused: the PID is alive (this test shell) but started at another time
    print -r -- "$$ 12345" > "${lock}"
    out=$(_tl_lock 'rc=0; mac_ops_acquire_lock || rc=$?; print "rc=${rc} holder=$(cut -d" " -f1 "${MAC_OPS_LOCK_FILE}") self=${sysparams[pid]}"' 2>&1)
    assert_output_contains "${out}" "rc=0" "stale lock with a reused PID is cleared"
    [[ "${out}" =~ "holder=([0-9]+) self=([0-9]+)" ]] && assert_eq "${match[1]}" "${match[2]}" "new lock holds the acquiring PID"
    assert_output_contains "${out}" "Stale run lock" "reused PID logged as stale"

    # Live lock: this shell with its real start time, acquired from a subprocess
    print -r -- "$$ ${me_start}" > "${lock}"
    out=$(_tl_lock 'rc=0; mac_ops_acquire_lock || rc=$?; print "rc=${rc}"' 2>&1)
    assert_output_contains "${out}" "rc=1" "live lock blocks another run (return 1)"
    assert_eq "$(cat "${lock}")" "$$ ${me_start}" "live lock left untouched"

    # Dead PID
    print -r -- "999999 12345" > "${lock}"
    out=$(_tl_lock 'rc=0; mac_ops_acquire_lock || rc=$?; print "rc=${rc}"' 2>&1)
    assert_output_contains "${out}" "rc=0" "lock of a dead PID is cleared"

    # Legacy PID-only lock: live when the process started before the file was written
    print -r -- "$$" > "${lock}"
    out=$(_tl_lock 'rc=0; mac_ops_acquire_lock || rc=$?; print "rc=${rc}"' 2>&1)
    assert_output_contains "${out}" "rc=1" "legacy PID-only lock of a live run blocks"
    touch -t 200001010000 "${lock}"
    out=$(_tl_lock 'rc=0; mac_ops_acquire_lock || rc=$?; print "rc=${rc}"' 2>&1)
    assert_output_contains "${out}" "rc=0" "legacy PID-only lock older than its process (PID reused) is cleared"

    # Cannot create the lock: an error (2), not "another run"
    rm -f "${lock}"
    out=$(fx_env MAC_OPS_LOCK_FILE="${FX_OPS}/missing-dir/mac-ops.lock" zsh -f -c "
        MAC_OPS_ROOT='${MAC_OPS_ROOT}'
        source \"\${MAC_OPS_ROOT}/lib/core/config.zsh\"; source \"\${MAC_OPS_ROOT}/lib/core/logger.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/lock.zsh\"
        rc=0; mac_ops_acquire_lock || rc=\$?; print \"rc=\${rc}\"" 2>&1)
    assert_output_contains "${out}" "rc=2" "lock that cannot be created returns 2"
}

test_run_lock_race() {
    reset_fixture
    local lock="${FX_OPS}/mac-ops.lock" i
    print -r -- "999999 12345" > "${lock}"
    mkdir -p "${FX_OPS}/race"
    # Every child stays alive until all have tried, so no lock goes stale
    for i in 1 2 3 4 5; do
        _tl_lock "rc=0; mac_ops_acquire_lock || rc=\$?; print \${rc} > '${FX_OPS}/race/${i}'
            n=0; while [[ \$(ls '${FX_OPS}/race' | wc -l) -lt 5 && \$n -lt 100 ]]; do sleep 0.1; n=\$((n+1)); done
            sleep 0.5" >/dev/null 2>&1 &
    done
    wait
    assert_eq "$(cat "${FX_OPS}"/race/* | grep -c '^0$')" "1" "5 runs on one stale lock: exactly one wins"
    assert_eq "$(cat "${FX_OPS}"/race/* | grep -c '^1$')" "4" "5 runs on one stale lock: the others see a live run"
}

test_run_lock_subshell_and_or_true() {
    reset_fixture
    local out
    out=$(_ta_run '( mac_ops_release_lock )
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] && print "LOCK_KEPT_BY_SUBSHELL_RELEASE"
        f() { false; print "F_CONTINUES"; }
        f || true
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] && print "LOCK_KEPT_AFTER_OR_TRUE"
        mac_ops_run_finish 0
        [[ -f "${MAC_OPS_LOCK_FILE}" ]] || print "LOCK_RELEASED_AT_FINISH"' 2>&1)
    assert_output_contains "${out}" "LOCK_KEPT_BY_SUBSHELL_RELEASE" "a subshell cannot release the parent run lock"
    assert_output_contains "${out}" "F_CONTINUES" "failure inside 'func || true' does not abort under ERR_EXIT"
    assert_output_contains "${out}" "LOCK_KEPT_AFTER_OR_TRUE" "failure inside 'func || true' keeps the lock (no ZERR finish)"
    assert_output_contains "${out}" "LOCK_RELEASED_AT_FINISH" "lock released at finish"
    assert_output_not_contains "$(cat "${TA_LOG}" 2>/dev/null)" "aborted" "'func || true' failure: no abort logged"
}

# A run that finds another live run: no manifest, no notification, no move list
test_run_lock_collision_discard() {
    reset_fixture
    local out rc=0 me_start
    me_start=$(_tl_start_of $$)
    mkdir -p "${FX_OPS}"
    print -r -- "$$ ${me_start}" > "${FX_OPS}/mac-ops.lock"
    out=$(fx_zsh MAC_OPS_SCHEDULED=true -- "
        source \"\${MAC_OPS_ROOT}/lib/core/lock.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/trash.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/core/run.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/utils/format.zsh\"
        source \"\${MAC_OPS_ROOT}/lib/utils/notify.zsh\"
        osascript() { print -r -- \"\$*\" >> '${FX_OPS}/osa.calls'; }
        mac_ops_init_dirs
        mac_ops_run_start
        mac_ops_setup_trap
        [[ -f \"\${_MAC_OPS_RUN_MOVES_FILE}\" ]] && print MOVES_CREATED
        lock_rc=0; mac_ops_acquire_lock || lock_rc=\$?
        print \"lock_rc=\${lock_rc}\"
        mac_ops_run_discard
        exit 0" 2>&1) || rc=$?
    assert_eq "${rc}" "0" "collision: exit 0"
    assert_output_contains "${out}" "lock_rc=1" "collision: acquire returns 1"
    assert_output_contains "${out}" "MOVES_CREATED" "collision: move list existed before the lock"
    assert_eq "$(ls "${FX_OPS}/runs" 2>/dev/null | grep -c .)" "0" "collision: no manifest written"
    assert_eq "$(ls "${FX_OPS}/.tmp" 2>/dev/null | grep -c 'moves$')" "0" "collision: move list removed"
    assert_eq "$(cat "${FX_OPS}/osa.calls" 2>/dev/null | grep -c .)" "0" "collision: no notification"
    assert_output_contains "$(cat "${TA_LOG}" 2>/dev/null)" "[INFO] Another mac-ops run is in progress" "collision: logged as INFO"
    assert_output_not_contains "$(cat "${TA_LOG}" 2>/dev/null)" "[ERROR]" "collision: no ERROR logged"
    assert_eq "$(cat "${FX_OPS}/mac-ops.lock")" "$$ ${me_start}" "collision: the other run's lock is untouched"
    # bin/mac-ops handles return 1 by discarding and exiting 0
    assert_output_contains "$(cat "${MAC_OPS_ROOT}/bin/mac-ops")" 'mac_ops_run_discard' "bin/mac-ops discards a colliding run"
}

test_run_lock_stale_and_live
test_run_lock_race
test_run_lock_subshell_and_or_true
test_run_lock_collision_discard
test_run_explicit_exit

# =============================================================================
# Run manifest, "runs" and "restore --run" (item 8)
# =============================================================================
print "[TEST] run_manifest_and_restore_run"
source "${MAC_OPS_ROOT}/lib/core/schedule.zsh"
source "${MAC_OPS_ROOT}/lib/core/run.zsh"
source "${MAC_OPS_ROOT}/lib/utils/notify.zsh"

# Sourced libs in a fresh zsh under ERR_EXIT, same fixture environment
_tb_zsh() {
    zsh -f -c "
        setopt ERR_EXIT PIPE_FAIL
        MAC_OPS_ROOT='${MAC_OPS_ROOT}'
        for f in core/config core/logger core/lock core/trash core/safety core/run utils/format utils/notify; do
            source \"\${MAC_OPS_ROOT}/lib/\${f}.zsh\"
        done
        $1"
}

# Is a file valid JSON? (plutil parses JSON input)
_tb_json_ok() {
    plutil -convert xml1 -o /dev/null "$1" >/dev/null 2>&1 && print valid || print invalid
}

test_run_manifest() {
    _t5_reset_trash
    rm -rf -- "${MAC_OPS_HOME}/runs"
    local base="${HOME}/b8"
    local data_dir="${HOME}/Library/Application Support/B8App"
    rm -rf -- "${base}" "${data_dir}"
    mkdir -p "${base}" "${data_dir}"
    print a > "${base}/a.txt"
    print b > "${base}/b"$'\t'"tab.txt"
    print c > "${data_dir}/c.txt"

    mac_ops_run_start
    local run_id="${MAC_OPS_RUN_ID}"
    assert_eq "$([[ "${run_id}" =~ ^[0-9]{8}T[0-9]{6}-[0-9]+$ ]] && print ok)" "ok" "run ID is <timestamp>-<pid>"
    # Parallel subshells append to the same move list
    ( mac_ops_trash_move "${base}/a.txt" "test" "mod-a" >/dev/null 2>&1 ) &
    ( mac_ops_trash_move "${base}/b"$'\t'"tab.txt" "test" "mod-b" >/dev/null 2>&1 ) &
    wait
    mac_ops_trash_move "${data_dir}/c.txt" "test" "mod-a" >/dev/null 2>&1
    mac_ops_run_finish 0 >/dev/null 2>&1

    local manifest="${MAC_OPS_HOME}/runs/${run_id}.json"
    assert_eq "$([[ -f "${manifest}" ]] && print yes)" "yes" "manifest written to runs/<run-id>.json"
    assert_eq "$(_tb_json_ok "${manifest}")" "valid" "manifest is valid JSON (tab in a path escaped)"
    mac_ops_run_manifest_read "${manifest}"
    assert_eq "${MAC_OPS_MANIFEST[exit_status]}" "0" "manifest: exit status"
    assert_eq "${MAC_OPS_MANIFEST[items_moved]}" "3" "manifest: every move of the parallel subshells listed"
    assert_eq "${MAC_OPS_MANIFEST[data_items_moved]}" "1" "manifest: data item counted"
    assert_output_contains "$(cat "${manifest}")" '"mod-a": {"items": 2' "manifest: per-module counts"
    assert_output_contains "$(cat "${manifest}")" "\"original_path\": \"${data_dir}/c.txt\"" "manifest: moved path listed"
    assert_output_contains "$(cat "${manifest}")" '"free_kb_before": ' "manifest: free space before"
    assert_eq "$(ls "${MAC_OPS_HOME}/.tmp" 2>/dev/null | grep -c '\.moves$')" "0" "move list removed after the manifest is written"
    assert_eq "$(grep -c "\"run_id\": \"${run_id}\"" "${MAC_OPS_INDEX_FILE}")" "3" "index records carry the run ID"

    # runs lists it
    local out
    out=$(mac_ops_runs_list)
    assert_output_contains "${out}" "${run_id}" "runs lists the run"
    assert_output_contains "$(print -r -- "${out}" | grep "${run_id}")" " ok " "runs shows its status"

    # Dry-run restore changes nothing
    out=$(MAC_OPS_DRY_RUN=true _tb_zsh "mac_ops_run_restore '${run_id}'" 2>&1)
    assert_output_contains "${out}" "3 would be restored" "restore --run --dry-run reports"
    assert_eq "$([[ -e "${base}/a.txt" ]] && print restored || print in-trash)" "in-trash" "restore --run --dry-run moves nothing"

    # One destination exists again: refused, the others restored, non-zero exit
    print new > "${base}/a.txt"
    local rc=0
    out=$(_tb_zsh "mac_ops_run_restore '${run_id}'" 2>&1) || rc=$?
    assert_eq "${rc}" "1" "restore --run exits non-zero when an item is refused"
    assert_output_contains "${out}" "REFUSED (destination exists): ${base}/a.txt" "existing destination refused"
    assert_eq "$(cat "${base}/a.txt")" "new" "refused destination left untouched"
    assert_eq "$(cat "${data_dir}/c.txt" 2>/dev/null)" "c" "data item restored"
    assert_eq "$(cat "${base}/b"$'\t'"tab.txt" 2>/dev/null)" "b" "item with a tab in its name restored"
    assert_output_contains "${out}" "2 restored, 1 refused, 0 failed" "restore --run summary"

    # Again: restored items are no longer in the trash, nothing fails
    rm -f "${base}/a.txt"
    rc=0
    out=$(_tb_zsh "mac_ops_run_restore '${run_id}'" 2>&1) || rc=$?
    assert_eq "${rc}" "0" "second restore --run succeeds"
    assert_output_contains "${out}" "1 restored, 0 refused, 0 failed, 2 no longer in the trash" "items already restored are reported, not failed"

    rc=0
    _tb_zsh "mac_ops_run_restore '../etc/x'" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "1" "restore --run rejects a malformed run ID"
    rm -rf -- "${base}" "${data_dir}"
}

test_run_manifest_dry_run() {
    _t5_reset_trash
    rm -rf -- "${MAC_OPS_HOME}/runs" "${MAC_OPS_HOME}/.tmp"
    local base="${HOME}/b8dry"
    mkdir -p "${base}"; print x > "${base}/x.txt"
    (
        export MAC_OPS_DRY_RUN=true
        mac_ops_run_start
        mac_ops_trash_move "${base}/x.txt" "test" "mod-a" >/dev/null 2>&1
        mac_ops_run_finish 0 >/dev/null 2>&1
    )
    assert_eq "$(ls "${MAC_OPS_HOME}/runs" 2>/dev/null | wc -l | tr -d ' ')" "0" "dry-run: no manifest"
    assert_eq "$(ls "${MAC_OPS_HOME}/.tmp" 2>/dev/null | wc -l | tr -d ' ')" "0" "dry-run: no move list"
    assert_eq "$([[ -f "${base}/x.txt" ]] && print kept)" "kept" "dry-run: nothing moved"
    rm -rf -- "${base}"
}

test_run_manifest_retention() {
    rm -rf -- "${MAC_OPS_HOME}/runs"
    mkdir -p "${MAC_OPS_HOME}/runs"
    local i
    for i in 1 2 3 4 5; do
        print '{"run_id": "x"}' > "${MAC_OPS_HOME}/runs/2000010${i}T000000-1.json"
    done
    (
        MAC_OPS_RUNS_KEEP=3
        mac_ops_run_start
        mac_ops_run_finish 0 >/dev/null 2>&1
        print -r -- "${MAC_OPS_RUN_ID}" > "${MAC_OPS_HOME}/.last_id"
    )
    local -a left
    left=("${MAC_OPS_HOME}/runs"/*.json(N:t))
    assert_eq "${#left}" "3" "only the newest MAC_OPS_RUNS_KEEP manifests are kept"
    assert_eq "${left[-1]}" "$(cat "${MAC_OPS_HOME}/.last_id").json" "the new manifest is kept"
    assert_eq "${left[1]}" "20000104T000000-1.json" "the oldest manifests are removed"
    rm -f "${MAC_OPS_HOME}/.last_id"
}

test_run_manifest
test_run_manifest_dry_run
test_run_manifest_retention

# A run ID or move list path inherited from the environment never tags a
# move made outside a run, and nothing is appended to that file
test_run_tag_not_inherited() {
    print "[TEST] test_run_tag_not_inherited"
    _t5_reset_trash
    local base="${HOME}/b8env" forged="${TEST_TMPDIR}/forged.moves"
    rm -rf -- "${base}" "${forged}"
    mkdir -p "${base}"; print x > "${base}/x.txt"; : > "${forged}"
    env _MAC_OPS_TRASH_RUN_ID=20260101T000000-9 _MAC_OPS_RUN_MOVES_FILE="${forged}" \
        zsh -f -c "
        MAC_OPS_ROOT='${MAC_OPS_ROOT}'
        for f in core/config core/logger core/lock core/disk core/trash core/safety core/run; do
            source \"\${MAC_OPS_ROOT}/lib/\${f}.zsh\"
        done
        mac_ops_trash_move '${base}/x.txt' test mod-env" >/dev/null 2>&1
    assert_eq "$([[ -e "${base}/x.txt" ]] && print kept || print moved)" "moved" "inherited tag: the move itself happens"
    assert_eq "$(grep -c '"run_id"' "${MAC_OPS_INDEX_FILE}")" "0" "inherited run ID does not tag a move made outside a run"
    assert_eq "$(wc -c < "${forged}" | tr -d ' ')" "0" "inherited move list path is not appended to"
    rm -rf -- "${base}" "${forged}"
}
test_run_tag_not_inherited

# The libraries find lib/utils/json.zsh from an install path with non-ASCII
# bytes (0x80-0x9F after UTF-8 encoding) in the C locale: launchd gives the
# hourly job no LANG
test_install_path_non_ascii_c_locale() {
    print "[TEST] test_install_path_non_ascii_c_locale"
    local base root h out rc
    base=$(mktemp -d) || return 1
    root="${base}/맥옵스’s copy"
    h="${base}/home"
    mkdir -p "${root}/bin" "${h}"
    cp -R "${MAC_OPS_ROOT}/lib" "${root}/lib"
    cp "${MAC_OPS_ROOT}/bin/mac-ops" "${root}/bin/mac-ops"
    cp "${MAC_OPS_ROOT}/VERSION" "${root}/VERSION" 2>/dev/null
    rc=0
    out=$(env -i HOME="${h}" MAC_OPS_HOME="${h}/.mac-ops" /bin/zsh -f -c '
        source "$1/lib/core/trash.zsh" && source "$1/lib/core/run.zsh" || exit 1
        whence -w _mac_ops_json_extract_string _mac_ops_iso_to_epoch' _ "${root}" 2>&1) || rc=$?
    assert_eq "${rc}" "0" "C locale, non-ASCII install path: trash.zsh and run.zsh source"
    assert_output_contains "${out}" "_mac_ops_json_extract_string: function" "C locale, non-ASCII install path: JSON helpers loaded"
    rc=0
    out=$(env -i HOME="${h}" MAC_OPS_HOME="${h}/.mac-ops" "${root}/bin/mac-ops" version 2>&1) || rc=$?
    assert_eq "${rc}" "0" "C locale, non-ASCII install path: mac-ops version exits 0"
    rm -rf -- "${base}"
}
test_install_path_non_ascii_c_locale

# =============================================================================
# Status health (item 9): fixture manifests, injected launchctl check
# =============================================================================
print "[TEST] status_health"

TC_AGENTS="${TEST_TMPDIR}/agents"
TC_LOADED=""   # labels the stubbed launchctl check reports as loaded
_mac_ops_agent_loaded() { [[ " ${TC_LOADED} " == *" ${1} "* ]]; }

# Write a fixture manifest that ended <age> seconds ago
# Usage: _tc_manifest <age_seconds> <scheduled true|false> <exit_status> [errors warnings data]
_tc_manifest() {
    local now ended started id
    now=$(date +%s)
    ended=$(date -u -r $(( now - $1 )) '+%Y-%m-%dT%H:%M:%SZ')
    started=$(date -u -r $(( now - $1 - 30 )) '+%Y-%m-%dT%H:%M:%SZ')
    id="$(date -r $(( now - $1 - 30 )) '+%Y%m%dT%H%M%S')-$(( 1000 + $1 % 1000 ))"
    mkdir -p "${MAC_OPS_HOME}/runs"
    cat > "${MAC_OPS_HOME}/runs/${id}.json" <<JSON
{
  "version": 1,
  "run_id": "${id}",
  "scheduled": $2,
  "started": "${started}",
  "ended": "${ended}",
  "exit_status": $3,
  "errors": ${4:-0},
  "warnings": ${5:-0},
  "items_moved": 2,
  "data_items_moved": ${6:-0},
  "bytes_moved": 10,
  "modules": {},
  "moves": []
}
JSON
}

_tc_reset() {
    rm -rf -- "${MAC_OPS_HOME}/runs" "${TC_AGENTS}"
    mkdir -p "${TC_AGENTS}"
    cp "${MAC_OPS_ROOT}/launchd/com.mac-ops.cleanup.plist" "${TC_AGENTS}/com.mac-ops.cleanup.plist"
    TC_LOADED="com.mac-ops.cleanup"
}

test_health_failed_scheduled_run() {
    _tc_reset
    _tc_manifest 600 true 1 3 1 0
    local out
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out%%$'\n'*}" "[ALERT]" "failed scheduled run: alert on the first line"
    assert_output_contains "${out%%$'\n'*}" "FAILED (exit status 1, 3 errors)" "failed scheduled run: status and errors named"
    assert_output_contains "${out}" "Exit status:      1 (FAILED)" "failed scheduled run: exit status shown"
}

test_health_stale_agent() {
    _tc_reset
    _tc_manifest $(( 4 * 3600 )) true 0
    local out
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out%%$'\n'*}" "[ALERT] scheduled cleanup has not run for 4h (interval 60m" "stale agent (4h > 3 x 1h): alert on the first line"

    # A recent manual run does not hide an overdue schedule
    _tc_manifest 60 false 0
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out%%$'\n'*}" "has not run for 4h" "stale agent: still alerted after a manual run"
    assert_output_contains "${out}" "Last scheduled:" "stale agent: last scheduled run listed separately"

    # Calendar interval: daily (Hour) -> 4h is fine
    plutil -remove StartInterval "${TC_AGENTS}/com.mac-ops.cleanup.plist" >/dev/null 2>&1
    plutil -insert StartCalendarInterval -json '{"Hour": 3, "Minute": 0}' "${TC_AGENTS}/com.mac-ops.cleanup.plist" >/dev/null 2>&1
    _mac_ops_agent_interval "${TC_AGENTS}/com.mac-ops.cleanup.plist"
    assert_eq "${REPLY}" "86400" "StartCalendarInterval with Hour: one day"
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_not_contains "${out}" "[ALERT]" "daily agent 4h after its run: no alert"
}

test_health_ok() {
    _tc_reset
    _tc_manifest 600 true 0 0 2 1
    local before after out
    before=$(ls -laR "${MAC_OPS_HOME}" 2>/dev/null | cksum)
    out=$(mac_ops_run_health "${TC_AGENTS}")
    after=$(ls -laR "${MAC_OPS_HOME}" 2>/dev/null | cksum)
    assert_eq "${out%%$'\n'*}" "=== Health ===" "healthy: no alert, health header first"
    assert_output_contains "${out}" "Exit status:      0 (ok)" "healthy: exit status"
    assert_output_contains "${out}" "0 errors, 2 warnings" "healthy: errors and warnings of the last run"
    assert_output_contains "${out}" "Data items moved: 1" "healthy: data items moved"
    assert_output_contains "${out}" "Agent com.mac-ops.cleanup: loaded" "healthy: agent loaded"
    assert_output_contains "${out}" "Agent com.mac-ops.monitor: not installed" "monitor agent state shown"
    assert_eq "${after}" "${before}" "health check writes nothing"

    # Installed but not loaded
    TC_LOADED=""
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out%%$'\n'*}" "com.mac-ops.cleanup is installed but not loaded" "unloaded agent: alert on the first line"
}

# No run recorded: the first line says so
test_health_no_runs() {
    _tc_reset
    local out
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_eq "${out%%$'\n'*}" "[INFO] no runs recorded yet (${MAC_OPS_HOME}/runs)" "no runs: the first line says so"
    # With an alert (agent not loaded), the alert line names it too
    TC_LOADED=""
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out%%$'\n'*}" "[ALERT]" "no runs + unloaded agent: alert first"
    assert_output_contains "${out%%$'\n'*}" "no runs recorded yet" "no runs + unloaded agent: alert line says no runs recorded"
}

# Run lock: holder PID and age in status; a lock older than one interval is
# alerted (hung run) and makes a skipped scheduled run a WARN
test_health_run_lock() {
    _tc_reset
    _tc_manifest 600 true 0
    local me_start out lock_log
    me_start=$(_tl_start_of $$)
    rm -f -- "${MAC_OPS_LOCK_FILE}"
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out}" "Run lock:         none" "no lock file: run lock none"

    print -r -- "$$ ${me_start}" > "${MAC_OPS_LOCK_FILE}"
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out}" "Run lock:         held by PID $$ for 0m" "fresh lock: holder PID and age shown"
    assert_eq "${out%%$'\n'*}" "=== Health ===" "fresh lock: no alert"

    touch -t "$(date -v-2H '+%Y%m%d%H%M')" "${MAC_OPS_LOCK_FILE}"
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out}" "Run lock:         held by PID $$ for 2h" "old lock: holder PID and age shown"
    assert_output_contains "${out%%$'\n'*}" "[ALERT] a run (PID $$) has held the run lock for 2h, more than one interval (60m)" "lock older than one interval: alert on the first line"

    # Skipped run logging (the decision bin/mac-ops makes on lock_rc 1)
    mkdir -p "${MAC_OPS_LOG_DIR}"
    : > "${MAC_OPS_LOG_FILE}"
    ( MAC_OPS_SCHEDULED=true; mac_ops_run_log_lock_skip "${TC_AGENTS}" ) >/dev/null 2>&1
    lock_log=$(cat "${MAC_OPS_LOG_FILE}")
    assert_output_contains "${lock_log}" "[WARN] Scheduled run skipped: another mac-ops run (PID $$, lock held for 2h) has held the run lock for more than one interval (60m)" "scheduled run skipped by an old lock: WARN with PID and age"
    : > "${MAC_OPS_LOG_FILE}"
    ( MAC_OPS_SCHEDULED=false; mac_ops_run_log_lock_skip "${TC_AGENTS}" ) >/dev/null 2>&1
    assert_output_contains "$(cat "${MAC_OPS_LOG_FILE}")" "[INFO] Another mac-ops run is in progress (PID $$, lock held for 2h), skipping this run" "manual run skipped by an old lock: INFO"
    touch "${MAC_OPS_LOCK_FILE}"
    : > "${MAC_OPS_LOG_FILE}"
    ( MAC_OPS_SCHEDULED=true; mac_ops_run_log_lock_skip "${TC_AGENTS}" ) >/dev/null 2>&1
    lock_log=$(cat "${MAC_OPS_LOG_FILE}")
    assert_output_contains "${lock_log}" "[INFO] Another mac-ops run is in progress (PID $$, lock held for 0m)" "scheduled run skipped by a fresh lock: INFO"
    assert_output_not_contains "${lock_log}" "[WARN]" "scheduled run skipped by a fresh lock: no WARN"

    # Stale lock (PID gone): shown as stale, no hung-run alert
    print -r -- "999999 12345" > "${MAC_OPS_LOCK_FILE}"
    touch -t "$(date -v-5H '+%Y%m%d%H%M')" "${MAC_OPS_LOCK_FILE}"
    out=$(mac_ops_run_health "${TC_AGENTS}")
    assert_output_contains "${out}" "Run lock:         stale (PID 999999 is not running" "stale lock shown as stale"
    assert_output_not_contains "${out}" "may be hung" "stale lock: no hung-run alert"
    assert_eq "$(cat "${MAC_OPS_LOCK_FILE}")" "999999 12345" "status leaves the lock file untouched"
    assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}.guard" ]] && print created || print none)" "none" "status creates no lock guard file"
    rm -f -- "${MAC_OPS_LOCK_FILE}"
}

test_health_failed_scheduled_run
test_health_stale_agent
test_health_ok
test_health_no_runs
test_health_run_lock

# mac_ops_schedule_state: an unknown field name is an error, not ignored
test_schedule_state_unknown_field() {
    _tc_reset
    local err rc=0
    err=$(mac_ops_schedule_state cleanup "${TC_AGENTS}" interval bogus 2>&1 >/dev/null) || rc=$?
    assert_eq "${rc}" "1" "schedule state: unknown field returns 1"
    assert_eq "${err}" "[ERROR] unknown field bogus" "schedule state: unknown field named on stderr"
}
test_schedule_state_unknown_field
unset -f _mac_ops_agent_loaded
rm -rf -- "${MAC_OPS_HOME}/runs" "${TC_AGENTS}"

# restore --run: a run that moved X/sub and later X restores both
test_run_restore_nested_order() {
    _t5_reset_trash
    rm -rf -- "${MAC_OPS_HOME}/runs"
    local base="${HOME}/b8nest"
    rm -rf -- "${base}"
    mkdir -p "${base}/X/sub"
    print s > "${base}/X/sub/s.txt"
    print o > "${base}/X/other.txt"
    mac_ops_run_start
    local run_id="${MAC_OPS_RUN_ID}"
    mac_ops_trash_move "${base}/X/sub" "test" "mod-a" >/dev/null 2>&1
    mac_ops_trash_move "${base}/X" "test" "mod-a" >/dev/null 2>&1
    mac_ops_run_finish 0 >/dev/null 2>&1
    local out rc=0
    out=$(_tb_zsh "mac_ops_run_restore '${run_id}'" 2>&1) || rc=$?
    assert_eq "${rc}" "0" "restore --run of X/sub then X: exit 0"
    assert_output_contains "${out}" "2 restored, 0 refused" "restore --run of X/sub then X: both restored"
    assert_eq "$(cat "${base}/X/sub/s.txt" 2>/dev/null)/$(cat "${base}/X/other.txt" 2>/dev/null)" "s/o" "restore --run of X/sub then X: tree back in place"
    rm -rf -- "${base}"
}

# Restore when the destination appears between the check and the move: the
# test's mv() plants the destination, then runs the real mv
test_restore_destination_race() {
    _t5_reset_trash
    local base="${HOME}/b9race" out rc
    rm -rf -- "${base}"; mkdir -p "${base}"

    # A file appears at the destination: never overwritten
    print item > "${base}/f.txt"
    mac_ops_trash_move "${base}/f.txt" "test" "mod-a" >/dev/null 2>&1
    mv() { print planted > "${base}/f.txt"; command mv "$@"; }
    rc=0; mac_ops_trash_restore "${base}/f.txt" >/dev/null 2>&1 || rc=$?
    unset -f mv
    assert_eq "${rc}" "1" "restore: file appearing at the destination is refused"
    assert_eq "$(cat "${base}/f.txt")" "planted" "restore: appeared file is not overwritten"
    assert_eq "$(_mac_ops_index_read >/dev/null 2>&1; for k in "${(@k)_MAC_OPS_IDX_ORIG}"; do [[ "${_MAC_OPS_IDX_ORIG[$k]}" == "${base}/f.txt" ]] && cat "${_MAC_OPS_IDX_TRASH[$k]}"; done)" "item" "restore: refused item stays in the trash and the index"

    # A directory appears at the destination: the item must not land inside it
    rm -f -- "${base}/f.txt"
    mac_ops_trash_restore "${base}/f.txt" >/dev/null 2>&1
    print item2 > "${base}/g.txt"
    mac_ops_trash_move "${base}/g.txt" "test" "mod-a" >/dev/null 2>&1
    mv() { mkdir -p "${base}/g.txt"; mv() { command mv "$@"; }; command mv "$@"; }
    rc=0; out=$(mac_ops_trash_restore "${base}/g.txt" 2>&1) || rc=$?
    unset -f mv
    assert_eq "${rc}" "1" "restore: directory appearing at the destination is refused"
    assert_eq "$(ls -A "${base}/g.txt" | grep -c .)" "0" "restore: item not left inside the appeared directory"
    assert_output_contains "${out}" "item kept in the trash" "restore: item moved back into the trash"
    assert_eq "$(_mac_ops_index_read >/dev/null 2>&1; for k in "${(@k)_MAC_OPS_IDX_ORIG}"; do [[ "${_MAC_OPS_IDX_ORIG[$k]}" == "${base}/g.txt" ]] && cat "${_MAC_OPS_IDX_TRASH[$k]}"; done)" "item2" "restore: moved-back item still restorable from the index"

    # Normal restore of a directory containing a child of its own name
    rmdir "${base}/g.txt"
    mkdir -p "${base}/d/d"; print n > "${base}/d/d/n.txt"
    mac_ops_trash_move "${base}/d" "test" "mod-a" >/dev/null 2>&1
    rc=0; mac_ops_trash_restore "${base}/d" >/dev/null 2>&1 || rc=$?
    assert_eq "${rc}" "0" "restore: directory with a same-name child restores"
    assert_eq "$(cat "${base}/d/d/n.txt" 2>/dev/null)" "n" "restore: same-name child tree intact"
    rm -rf -- "${base}"
}

# Trash index: names with a newline, a tab, a control char or a quote
# survive move + index read and restore; a literal backslash sequence
# survives escape + extract (one-pass unescape)
test_index_control_char_names() {
    _t5_reset_trash
    local base="${HOME}/b10names" n k found rc
    rm -rf -- "${base}"; mkdir -p "${base}"
    local -a names=($'nl\nname.txt' $'tab\tname.txt' $'bell\x01name.txt' 'q"uote.txt' 'plain.txt')
    for n in "${names[@]}"; do
        print -r -- "content ${n}" > "${base}/${n}"
        mac_ops_trash_move "${base}/${n}" "test" "mod-a" >/dev/null 2>&1
    done
    assert_eq "$(grep -c '^[[:space:]]*"[0-9a-f_]*": {' "${MAC_OPS_INDEX_FILE}" 2>/dev/null)" "${#names}" "index: one entry per moved name, line format intact"
    _mac_ops_index_read >/dev/null 2>&1
    for n in "${names[@]}"; do
        found=""
        for k in "${(@k)_MAC_OPS_IDX_ORIG}"; do
            [[ "${_MAC_OPS_IDX_ORIG[$k]}" == "${base}/${n}" ]] && found="${_MAC_OPS_IDX_TRASH[$k]}"
        done
        assert_eq "$([[ -n "${found}" ]] && cat -- "${found}")" "content ${n}" "index round-trip: ${(q)n}"
    done
    for n in "${names[@]}"; do
        rc=0; mac_ops_trash_restore "${base}/${n}" >/dev/null 2>&1 || rc=$?
        assert_eq "${rc}/$(cat -- "${base}/${n}" 2>/dev/null)" "0/content ${n}" "restore by name: ${(q)n}"
    done
    # Escape/unescape is one pass: a literal backslash sequence stays literal
    local v
    for v in 'back\nslash\t"q"\u0041' $'mix\\\n\t\x7f' '\\' 'end\'; do
        _mac_ops_json_escape_line "${v}"
        _mac_ops_json_extract_string "\"k\": \"${REPLY}\","
        assert_eq "${REPLY}" "${v}" "json escape/extract round-trip: ${(q)v}"
    done
    # Non-ASCII (UTF-8) names are never rewritten, whatever the locale
    # (launchd runs without LANG)
    local loc_out loc
    for loc in C en_US.UTF-8; do
        loc_out=$(LC_ALL="${loc}" zsh -f -c 'source "$1/lib/core/trash.zsh" 2>/dev/null
            _mac_ops_json_escape_line "$2"; e="${REPLY}"
            _mac_ops_json_extract_string "\"k\": \"${e}\","
            [[ "${REPLY}" == "$2" && "${e}" == "${2//$'"'"'\x01'"'"'/\\u0001}" ]] && print ok' _ "${MAC_OPS_ROOT}" $'한글 파일\x01.txt')
        assert_eq "${loc_out}" "ok" "json round-trip of a UTF-8 name, LC_ALL=${loc}"
    done
    rm -rf -- "${base}"
}

# bin/mac-ops status (read-only, under ERR_EXIT): alert on the first line
test_status_cli_alert() {
    reset_fixture
    local saved_home="${MAC_OPS_HOME}"
    MAC_OPS_HOME="${FX_OPS}"
    _tc_manifest 600 true 2 1 0 0
    MAC_OPS_HOME="${saved_home}"
    local out rc=0
    out=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" status 2>&1) || rc=$?
    assert_eq "${rc}" "0" "status with a failed scheduled run: exit 0"
    assert_output_contains "${out%%$'\n'*}" "[ALERT] last scheduled run" "status: failed scheduled run alerted on the first line"
    assert_output_contains "${out%%$'\n'*}" "FAILED (exit status 2" "status: failed exit status on the first line"

    # A live run lock older than one interval (hung run), under ERR_EXIT
    local me_start
    me_start=$(_tl_start_of $$)
    print -r -- "$$ ${me_start}" > "${FX_OPS}/mac-ops.lock"
    touch -t "$(date -v-3H '+%Y%m%d%H%M')" "${FX_OPS}/mac-ops.lock"
    rc=0
    out=$(fx_env zsh "${MAC_OPS_ROOT}/bin/mac-ops" status 2>&1) || rc=$?
    assert_eq "${rc}" "0" "status with a hung run lock: exit 0"
    assert_output_contains "${out%%$'\n'*}" "a run (PID $$) has held the run lock for 3h" "status: hung run lock alerted on the first line"
    assert_output_contains "${out}" "Run lock:         held by PID $$ for 3h" "status: run lock holder and age shown"
    assert_eq "$([[ -e "${FX_OPS}/mac-ops.lock.guard" ]] && print created || print none)" "none" "status creates no lock guard file"
    rm -f -- "${FX_OPS}/mac-ops.lock"
}

test_run_restore_nested_order
test_restore_destination_race
test_index_control_char_names
test_status_cli_alert

# =============================================================================
# Security keyword check missing: every caller fails closed
# security-keywords.zsh is deliberately not sourced; only the predicates are
# called (no module entry point, no process is signalled)
# =============================================================================
print "[TEST] security_check_missing_fails_closed"

test_security_check_missing() {
    local fx="${TEST_TMPDIR}/seccheck" out
    rm -rf -- "${fx}"
    mkdir -p "${fx}/Caches/com.example.plainapp"
    print x > "${fx}/plain.txt"
    out=$(HOME="${fx}" zsh -f -c '
        MAC_OPS_ROOT="$1"; fx="$2"
        export MAC_OPS_HOME="${fx}/ops" MAC_OPS_LOG_DIR="${fx}/ops/.logs" MAC_OPS_TRASH_DIR="${fx}/ops/.trash"
        export MAC_OPS_DRY_RUN=false MAC_OPS_SCHEDULED=false
        for f in core/config core/logger core/trash core/safety core/ignore utils/running; do
            source "${MAC_OPS_ROOT}/lib/${f}.zsh"
        done
        source "${MAC_OPS_ROOT}/lib/modules/tmp-cleanup.zsh"
        source "${MAC_OPS_ROOT}/lib/modules/orphan-killer.zsh"
        source "${MAC_OPS_ROOT}/lib/modules/orphan-app-cleanup.zsh"
        (( ${+functions[_mac_ops_fc_is_security_path]} )) && print "HELPER_PRESENT"
        _MAC_OPS_FC_OPEN_PATHS=$'"'"'\n'"'"'
        _mac_ops_fc_guard "${fx}/plain.txt" tmp-cleanup && print "guard=allowed" || print "guard=refused"
        typeset -gA _MAC_OPS_ORPHAN_PPID _MAC_OPS_ORPHAN_EXE
        _MAC_OPS_ORPHAN_PPID[99999]=1
        _MAC_OPS_ORPHAN_EXE[99999]="/usr/local/bin/plainproc"
        _mac_ops_orphan_in_own_tree() { return 1; }
        _mac_ops_orphan_classify 99999 && print "orphan=candidate" || print "orphan=not-candidate:${_MAC_OPS_ORPHAN_REASON}"
        _mac_ops_orphan_app_process_entry "${fx}/Caches/com.example.plainapp" com.example.plainapp "${fx}/Caches" data
        print "orphan_app=${_MAC_OPS_ORPHAN_APP_RESULT}"
    ' _ "${MAC_OPS_ROOT}" "${fx}" 2>&1)
    assert_output_not_contains "${out}" "HELPER_PRESENT" "security check helper is not loaded in this fixture"
    assert_output_contains "${out}" "guard=refused" "tmp/log/cache guard refuses a move without the security check"
    assert_output_contains "${out}" "orphan=not-candidate:security software check unavailable" "orphan-killer: no candidate without the security check"
    assert_output_contains "${out}" "orphan_app=skipped" "orphan-app: entry skipped without the security check"
    assert_eq "$([[ -d "${fx}/Caches/com.example.plainapp" && -f "${fx}/plain.txt" ]] && print kept)" "kept" "nothing moved without the security check"
    rm -rf -- "${fx}"
}
test_security_check_missing

# --- Teardown ---
rm -rf "${TEST_TMPDIR}"

# --- Result summary ---
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

if [[ ${TESTS_FAILED} -gt 0 ]]; then
    exit 1
fi
exit 0
