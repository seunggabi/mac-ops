#!/bin/zsh
# =============================================================================
# mac-ops characterization (#61): dev-cleanup package-manager caches
# _mac_ops_dev_npm, _yarn, _pnpm, _pip and _gradle, each with its package
# manager idle, running, and with the open-file list unavailable, in dry-run
# and real mode. mac_ops_trash_move is a recorder; the tool commands are stubs
# that only make "command -v" succeed (calling one is an unexpected call).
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
for _lib in core/config core/logger core/lock core/trash core/safety core/ignore core/disk \
    utils/format utils/security-keywords utils/running modules/tmp-cleanup modules/dev-cleanup; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

print "=== mac-ops characterization: dev-cleanup package managers ==="
print ""

# tool -> cache dir, trash reason, dry-run wording, an executable that reads as "running"
typeset -A DEV_DIR DEV_REASON DEV_DRY DEV_RUNNING
DEV_DIR=(npm "${HOME}/.npm/_cacache" yarn "${HOME}/.yarn/cache" pnpm "${HOME}/.pnpm-store"
    pip "${HOME}/.cache/pip" gradle "${HOME}/.gradle/caches")
DEV_REASON=(npm "npm cache cleanup" yarn "yarn cache cleanup" pnpm "pnpm store cleanup"
    pip "pip cache cleanup" gradle "gradle cache cleanup")
DEV_DRY=(npm "npm cache" yarn "yarn cache" pnpm "pnpm store" pip "pip cache" gradle "gradle cache")
# pip counts any python as running, gradle any java (manager_running in running.zsh)
DEV_RUNNING=(npm /opt/cx/bin/npm yarn /opt/cx/bin/yarn pnpm /opt/cx/bin/pnpm
    pip /opt/cx/bin/python3 gradle /opt/cx/bin/java)

# Age: an item is kept when anything inside is modified or read after the
# MAC_OPS_DEV_CACHE_MAX_AGE_DAYS (30) cutoff (find -newermt / -newerat in
# _mac_ops_fc_guard); each tool function computes its own cutoff from it.
# Items: cx_old and cx_age31 (the candidates), cx_age29 and cx_new (used within 30 days),
# cx_open (held open); gradle also has modules-2 (old, dependency artifacts)
build_dev() {
    local dir="${DEV_DIR[$1]}"
    char_discard "${dir}"
    make_file "${dir}/cx_old/a" 8
    make_file "${dir}/cx_new/a"
    make_file "${dir}/cx_open/a"
    [[ "$1" == gradle ]] && make_file "${dir}/modules-2/files/a"
    make_file "${dir}/cx_age29/a"                        # 29 days (inside 30): kept
    make_file "${dir}/cx_age31/a"                        # 31 days: moved
    make_old "${dir}"
    touch "${dir}/cx_new/a"
    make_age "${dir}/cx_age29" 29; make_age "${dir}/cx_age31" 31
    OLD_BYTES=$(char_du_bytes "${dir}/cx_old" "${dir}/cx_age31")
}

DEV_TOOL=""
DEV_STATE=""
case_dev() {
    char_record_trash
    CHAR_LSOF_OPEN="${DEV_DIR[${DEV_TOOL}]}/cx_open/a"
    case "${DEV_STATE}" in
        running) CHAR_EXECS="${CHAR_IDLE_EXECS}
${DEV_RUNNING[${DEV_TOOL}]}" ;;
        nolsof) CHAR_LSOF_FAIL=1 ;;
    esac
    "_mac_ops_dev_${DEV_TOOL}"
}

for DEV_TOOL in npm yarn pnpm pip gradle; do
    dir="${DEV_DIR[${DEV_TOOL}]}"
    print "[TEST] dev_${DEV_TOOL}"

    # --- idle ---
    DEV_STATE=idle
    build_dev "${DEV_TOOL}"
    MAC_OPS_DRY_RUN=true char_case case_dev
    assert_no_unexpected "${DEV_TOOL} idle dry-run"
    # Dry-run takes the per-item path of a real run (#71) and counts what it would move (#60)
    assert_set "${CASE_MOVES}" "${dir}/cx_old|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup
${dir}/cx_age31|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup" "${DEV_TOOL} idle dry-run: lists exactly the items a real run moves"
    assert_eq "$(print -r -- "${CASE_OUT}" | grep -F "[DRY_RUN] Will clean")" "[INFO] [DRY_RUN] Will clean ${DEV_DRY[${DEV_TOOL}]}: ${dir} ($(mac_ops_format_bytes ${OLD_BYTES}))" "${DEV_TOOL} idle dry-run: announces the size of the items that would move"
    assert_eq "${CASE_COUNTERS}" "2 ${OLD_BYTES} 0 0" "${DEV_TOOL} idle dry-run: counters (1 per item a real run moves)"

    build_dev "${DEV_TOOL}"
    MAC_OPS_DRY_RUN=false char_case case_dev
    assert_no_unexpected "${DEV_TOOL} idle real"
    assert_set "${CASE_MOVES}" "${dir}/cx_old|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup
${dir}/cx_age31|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup" "${DEV_TOOL} idle real: exact candidate set"
    # One item per moved item (#60; was +1 per tool)
    assert_eq "${CASE_COUNTERS}" "2 ${OLD_BYTES} 0 0" "${DEV_TOOL} idle real: counters (1 per moved item, bytes of the moved items)"
    assert_reason cx_new "reason: used after" "${DEV_TOOL} idle real: recently used item reason"
    assert_reason cx_age29 "reason: used after" "${DEV_TOOL} idle real: 29-day item reason"
    assert_reason cx_open "reason: open by a running process" "${DEV_TOOL} idle real: open item reason"
    if [[ "${DEV_TOOL}" == gradle ]]; then
        assert_reason modules-2 "Skipping gradle dependency artifacts" "gradle idle real: modules-* is kept"
    fi

    # --- package manager running ---
    DEV_STATE=running
    for mode in true false; do
        build_dev "${DEV_TOOL}"
        MAC_OPS_DRY_RUN=${mode} char_case case_dev
        assert_no_unexpected "${DEV_TOOL} running (dry-run=${mode})"
        assert_eq "${CASE_MOVES}|${CASE_COUNTERS}" "|0 0 0 0" "${DEV_TOOL} running (dry-run=${mode}): nothing handed to the trash, nothing counted"
        assert_contains "${CASE_OUT}" "[DEBUG] Protected, skipped (dev-cleanup): ${dir} (reason: ${DEV_TOOL} is running)" "${DEV_TOOL} running (dry-run=${mode}): reason line"
    done

    # --- open-file list unavailable ---
    DEV_STATE=nolsof
    build_dev "${DEV_TOOL}"
    MAC_OPS_DRY_RUN=true char_case case_dev
    assert_no_unexpected "${DEV_TOOL} no lsof dry-run"
    # Dry-run refuses what a real run refuses and announces no clean (#71)
    assert_not_contains "${CASE_OUT}" "[DRY_RUN] Will clean ${DEV_DRY[${DEV_TOOL}]}" "${DEV_TOOL} no lsof dry-run: announces no clean"
    assert_eq "${CASE_MOVES}|${CASE_COUNTERS}" "|0 0 0 0" "${DEV_TOOL} no lsof dry-run: nothing handed to the trash"
    assert_reason cx_old "reason: open-file list unavailable" "${DEV_TOOL} no lsof dry-run: reason line"

    build_dev "${DEV_TOOL}"
    MAC_OPS_DRY_RUN=false char_case case_dev
    assert_no_unexpected "${DEV_TOOL} no lsof real"
    assert_eq "${CASE_MOVES}|${CASE_COUNTERS}" "|0 0 0 0" "${DEV_TOOL} no lsof real: nothing handed to the trash, nothing counted"
    assert_reason cx_old "reason: open-file list unavailable" "${DEV_TOOL} no lsof real: reason line"
    print ""
done

# =============================================================================
# Protected path and size guard, per tool (#71): a whitelisted item (cx_wl)
# and an item over the size guard (cx_big, 200 KiB against a 64 KiB limit),
# both old and idle, are refused; the other candidates still move.
# =============================================================================
build_dev_guards() {
    local dir="${DEV_DIR[$1]}"
    build_dev "$1"
    make_file "${dir}/cx_wl/a"
    make_file "${dir}/cx_big/a" 200
    # user ignore rule, and the check order (see assert_check_order)
    make_file "${dir}/cx_ign/a"
    make_file "${dir}/ahnlab_o4/a" 200
    make_file "${dir}/cx_o3/a" 200
    make_file "${dir}/cx_o2/a" 200
    make_old "${dir}/cx_wl"; make_old "${dir}/cx_big"; make_old "${dir}/cx_ign"
    make_old "${dir}/ahnlab_o4"; make_old "${dir}/cx_o3"; make_old "${dir}/cx_o2"
}
case_dev_guards() {
    local d="${DEV_DIR[${DEV_TOOL}]}"
    MAC_OPS_MAX_SINGLE_FILE_BYTES=65536
    MAC_OPS_WHITELIST+=("${d}/cx_wl" "${d}/ahnlab_o4" "${d}/cx_o3")
    case_dev
}

# User ignore rules of the guards cases only (moved away after them)
mkdir -p "${MAC_OPS_HOME}"
for _t in npm yarn pnpm pip gradle; do
    print -r -- "${DEV_DIR[$_t]}/cx_ign"
    print -r -- "${DEV_DIR[$_t]}/ahnlab_o4"
    print -r -- "${DEV_DIR[$_t]}/cx_o3"
    print -r -- "${DEV_DIR[$_t]}/cx_o2"
done | { print -r -- "[path]"; cat; } > "${MAC_OPS_HOME}/ignore"
unset _t

DEV_STATE=idle
for DEV_TOOL in npm yarn pnpm pip gradle; do
    dir="${DEV_DIR[${DEV_TOOL}]}"
    print "[TEST] dev_${DEV_TOOL}_guards"
    for mode in true false; do
        build_dev_guards "${DEV_TOOL}"
        MAC_OPS_DRY_RUN=${mode} char_case case_dev_guards
        assert_no_unexpected "${DEV_TOOL} guards (dry-run=${mode})"
        assert_set "${CASE_MOVES}" "${dir}/cx_old|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup
${dir}/cx_age31|${DEV_REASON[${DEV_TOOL}]}|dev-cleanup" "${DEV_TOOL} guards (dry-run=${mode}): whitelisted and oversized items are not candidates"
        assert_eq "${CASE_COUNTERS}" "2 ${OLD_BYTES} 0 0" "${DEV_TOOL} guards (dry-run=${mode}): counters"
        assert_reason cx_wl "Protected path: ${dir}/cx_wl" "${DEV_TOOL} guards (dry-run=${mode}): whitelisted item reason" WARN
        assert_reason cx_big "Size guard: skipped ${dir}/cx_big" "${DEV_TOOL} guards (dry-run=${mode}): oversized item reason" WARN
        assert_reason cx_ign "User ignore (path): ${dir}/cx_ign" "${DEV_TOOL} guards (dry-run=${mode}): user-ignored item reason"
        assert_check_order "${DEV_TOOL} guards (dry-run=${mode})" "${dir}/ahnlab_o4" "${dir}/cx_o3" "${dir}/cx_o2"
    done
    print ""
done
char_discard "${MAC_OPS_HOME}/ignore"

# =============================================================================
# mac_ops_dev_cleanup over every tool at once (Xcode DerivedData, the five
# package managers, CocoaPods). Every tool hands the same items to the trash
# in dry-run as in a real run (#71) and counts 1 per item in both modes (#60).
# =============================================================================
PODS="${HOME}/Library/Caches/CocoaPods"
DERIVED="${HOME}/Library/Developer/Xcode/DerivedData"
build_dev_all() {
    local t
    ALL_BYTES=0
    for t in npm yarn pnpm pip gradle; do
        build_dev "${t}"
        ALL_BYTES=$((ALL_BYTES + OLD_BYTES))
    done
    char_discard "${PODS}"; char_discard "${HOME}/Library/Developer"
    make_file "${PODS}/cx_old/a" 8; make_file "${PODS}/cx_new/a"
    make_file "${PODS}/cx_pod29/a"; make_file "${PODS}/cx_pod31/a"     # CocoaPods age: 29 kept, 31 moved
    make_file "${DERIVED}/cx_old/a" 8; make_file "${DERIVED}/cx_new/a"
    make_old "${PODS}"; make_old "${HOME}/Library/Developer"
    touch "${PODS}/cx_new/a" "${DERIVED}/cx_new/a"
    make_age "${PODS}/cx_pod29" 29; make_age "${PODS}/cx_pod31" 31
    ALL_BYTES=$((ALL_BYTES + $(char_du_bytes "${PODS}/cx_old" "${PODS}/cx_pod31" "${DERIVED}/cx_old")))
}
case_dev_all() {
    local t
    char_record_trash
    CHAR_LSOF_OPEN=""
    for t in npm yarn pnpm pip gradle; do CHAR_LSOF_OPEN+="${DEV_DIR[$t]}/cx_open/a"$'\n'; done
    mac_ops_dev_cleanup
}

print "[TEST] dev_cleanup_entry"
DEV_ALL_REAL="${DERIVED}/cx_old|Xcode DerivedData cleanup|dev-cleanup
${PODS}/cx_old|CocoaPods cache cleanup|dev-cleanup
${PODS}/cx_pod31|CocoaPods cache cleanup|dev-cleanup"
for t in npm yarn pnpm pip gradle; do
    DEV_ALL_REAL+=$'\n'"${DEV_DIR[$t]}/cx_old|${DEV_REASON[$t]}|dev-cleanup"
    DEV_ALL_REAL+=$'\n'"${DEV_DIR[$t]}/cx_age31|${DEV_REASON[$t]}|dev-cleanup"
done
build_dev_all
MAC_OPS_DRY_RUN=true char_case case_dev_all
assert_no_unexpected "dev entry dry-run"
# Dry-run lists the items of every tool, the same set as a real run (#71)
assert_set "${CASE_MOVES}" "${DEV_ALL_REAL}" "dev entry dry-run: exact candidate set"
assert_eq "${CASE_COUNTERS}" "13 ${ALL_BYTES} 0 0" "dev entry dry-run: counters (1 per item a real run moves)"
build_dev_all
MAC_OPS_DRY_RUN=false char_case case_dev_all
assert_no_unexpected "dev entry real"
assert_set "${CASE_MOVES}" "${DEV_ALL_REAL}" "dev entry real: exact candidate set"
assert_eq "${CASE_COUNTERS}" "13 ${ALL_BYTES} 0 0" "dev entry real: counters (1 per moved item)"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
