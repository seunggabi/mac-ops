#!/bin/zsh
# =============================================================================
# mac-ops: #121 a file module that times out is still counted
#   A parallel file module that is stopped by ParallelTimeoutSeconds writes
#   no statistics file. What it moved to the trash before it was stopped is
#   counted from the run's move list: in the run counters (report,
#   notification) and in the manifest "cleaned_items". A module that ends
#   normally is counted from its own statistics file, as before.
# Everything runs in a mktemp -d fixture (HOME and every MAC_OPS_* root). The
# run happens in a child zsh with every external command a module or the
# notifier could reach (osascript, launchctl, brew, docker, ...) replaced by
# a recording shell function; the child exits 99 unless they are active. The
# signal function sends only to PIDs this test recorded; every process also
# ends by itself within about 20 s.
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

print "=== mac-ops #121 timed-out module statistics tests ==="
print ""

# =============================================================================
# Two file modules move items and then hang past the timeout (cache, and
# browser, whose moves the trash store records as "chrome"); tmp moves one
# item and ends normally, with counters of its own (1000 bytes, so its
# statistics file, not the move list, is seen to be used)
# =============================================================================
print "[TEST] timed_out_modules_are_counted"
FX="${TEST_TMPDIR}/fx"; mkdir -p "${FX}/stats" "${FX}/items"
: > "${FX}/mine"; : > "${FX}/rec"; : > "${FX}/calls"
print -r -- "cache one" > "${FX}/items/c1"
print -r -- "cache two, a bit longer" > "${FX}/items/c2"
print -r -- "browser" > "${FX}/items/b1"
print -r -- "tmp" > "${FX}/items/t1"
out=$(MINE="${FX}/mine" REC="${FX}/rec" CALLS="${FX}/calls" FX="${FX}" TEST_TMPDIR="${TEST_TMPDIR}" \
    MAC_OPS_PARALLEL_TIMEOUT_SECONDS=6 MAC_OPS_PARALLEL_KILL_GRACE_SECONDS=1 \
    zsh -f -c '
    setopt ERR_EXIT PIPE_FAIL
    [[ "${HOME}" == "${TEST_TMPDIR}"/* && "${MAC_OPS_TRASH_DIR}" == "${TEST_TMPDIR}"/* ]] || exit 99
    for f in utils/parallel core/config core/logger core/lock core/trash core/safety core/disk core/schedule core/run core/dispatch utils/format utils/notify; do
        source "$1/lib/${f}.zsh"
    done
    # Stubs: every external command that could change something records and
    # does nothing; lsof lists one open file outside the fixture
    stubbed=(osascript launchctl terminal-notifier brew docker npm yarn pnpm pip pip3 gradle pod xcodebuild xcrun defaults pgrep lsappinfo)
    for _c in "${stubbed[@]}"; do
        eval "${_c}() { print -r -- \"${_c} \$*\" >> \"\${CALLS}\"; return 1; }"
    done
    lsof() { print -r -- "p1"; print -r -- "n/private/test-121-open-file"; return 0; }
    # Signals go only to the PIDs this test recorded
    _mac_ops_parallel_signal() {
        local sig="$1" p; shift
        print -r -- "${sig} $*" >> "${REC}"
        for p in "$@"; do
            if grep -qx -- "${p}" "${MINE}" 2>/dev/null; then
                builtin kill "-${sig}" "${p}" 2>/dev/null
            else
                print -r -- "FOREIGN_PID ${p}"
            fi
        done
        return 0
    }
    for _c in "${stubbed[@]}" lsof _mac_ops_parallel_signal; do
        [[ "$(whence -w "${_c}")" == *": function" ]] || exit 99
    done
    mac_ops_init_dirs
    mac_ops_load_config
    MAC_OPS_FILE_MODULES=(cache browser tmp)
    MAC_OPS_PROCESS_MODULES=()
    export MAC_OPS_MODULE_BROWSER_CLEANUP_ENABLED=true
    _t121_move() {   # <path> <tag>: as the modules count a move
        local sz
        sz=$(stat -f %z "$1")
        if mac_ops_trash_move "$1" "test-121" "$2"; then
            MAC_OPS_CLEANED_COUNT=$((MAC_OPS_CLEANED_COUNT + 1))
            MAC_OPS_CLEANED_BYTES=$((MAC_OPS_CLEANED_BYTES + sz))
        fi
    }
    _t121_hang() {
        print -r -- "$1" > "${FX}/$1.moved"
        command sleep 20 & print -r -- $! >> "${MINE}"; wait
    }
    mac_ops_cache_cleanup() {
        print -r -- ${sysparams[pid]} >> "${MINE}"
        _t121_move "${FX}/items/c1" cache-cleanup
        _t121_move "${FX}/items/c2" cache-cleanup
        _t121_hang cache
    }
    mac_ops_browser_cleanup() {
        print -r -- ${sysparams[pid]} >> "${MINE}"
        _t121_move "${FX}/items/b1" chrome
        _t121_hang browser
    }
    mac_ops_tmp_cleanup() {
        if mac_ops_trash_move "${FX}/items/t1" "test-121" tmp-cleanup; then
            MAC_OPS_CLEANED_COUNT=$((MAC_OPS_CLEANED_COUNT + 1))
            MAC_OPS_CLEANED_BYTES=$((MAC_OPS_CLEANED_BYTES + 1000))
        fi
        return 0
    }
    mac_ops_run_start
    mac_ops_modules_begin
    mac_ops_run_modules "" "${FX}/stats"
    print -r -- "TIMED_OUT=<${MAC_OPS_TIMED_OUT_MODULES[*]}>"
    print -r -- "COUNTERS=${MAC_OPS_CLEANED_COUNT} ${MAC_OPS_CLEANED_BYTES} ${MAC_OPS_DATA_MOVED_COUNT}"
    # Expected from the move list: cache and browser moves, plus 1000 for tmp
    b=0 d=0 n=0
    while IFS=$'\''\t'\'' read -r m s dt rest; do
        n=$((n + 1)); d=$((d + dt))
        [[ "${m}" == tmp-cleanup ]] || b=$((b + s))
    done < <(mac_ops_trash_run_moves)
    print -r -- "EXPECTED=4 $((b + 1000)) ${d} LISTED=${n}"
    _mac_ops_run_write_manifest 0
    print -r -- "RUN_ID=${MAC_OPS_RUN_ID}"
    mac_ops_trash_run_end
    mac_ops_log_events_end
' _ "${MAC_OPS_ROOT}" 2>&1)
rc=$?
run_id=$(print -r -- "${out}" | sed -n 's/^RUN_ID=//p')
expected=$(print -r -- "${out}" | sed -n 's/^EXPECTED=\([0-9 ]*\) LISTED=.*/\1/p')
manifest="${MAC_OPS_HOME}/runs/${run_id}.json"
assert_eq "${rc}" "0" "the child ran with the stubs active (exit 99: stubs missing)"
assert_contains "${out}" "LISTED=4" "setup: the trash listed all four moves of the run"
assert_eq "$(cat "${FX}/cache.moved" "${FX}/browser.moved" 2>/dev/null | tr '\n' ' ')" "cache browser " "setup: both hanging modules moved their items before they were stopped"
assert_contains "${out}" "TIMED_OUT=<cache-cleanup browser-cleanup>" "setup: both hanging modules timed out"
assert_eq "$(print -r -- "${out}" | sed -n 's/^COUNTERS=//p')" "${expected:-missing}" "run counters include what the timed-out modules moved (items, bytes, data items)"
assert_contains "${out}" "Module cache-cleanup timed out after moving 2 item(s)" "the log says what the timed-out cache module moved"
assert_contains "${out}" "Module browser-cleanup timed out after moving 1 item(s)" "a module whose moves carry another name (chrome) is counted under its own"
assert_eq "$(cat "${FX}/stats/mac_ops_tmp_cleanup.stats" 2>/dev/null)" "1 1000 0" "the module that ended normally keeps its own statistics file"
assert_contains "$(cat "${manifest}" 2>/dev/null)" '"cleaned_items": 4,' "manifest: cleaned_items counts the timed-out modules' moves"
assert_contains "$(cat "${manifest}" 2>/dev/null)" '"warnings": 1,' "manifest: the timeout warning is counted"
assert_eq "$(plutil -convert xml1 -o /dev/null "${manifest}" >/dev/null 2>&1 && print valid)" "valid" "manifest: valid JSON"
assert_not_contains "${out}" "FOREIGN_PID" "no PID outside the module trees was signalled"
assert_eq "$(cat "${FX}/calls")" "" "no stubbed external command was called"
print ""

# =============================================================================
# The name each file module gives its moves (third argument of
# mac_ops_trash_move) is its configuration name or listed in
# MAC_OPS_MODULE_MOVE_TAGS: otherwise the moves of that module would not be
# counted after a timeout
# =============================================================================
print "[TEST] move_tags_match_the_module_table"
out=$(zsh -f -c '
    source "$1/lib/core/dispatch.zsh"
    for f in "$1"/lib/modules/*-cleanup.zsh; do
        cfg="${${f:t}%.zsh}"
        tags=" ${MAC_OPS_MODULE_MOVE_TAGS[${cfg}]:-${cfg}} "
        grep -Eo "mac_ops_trash_move \"[^\"]*\" \"[^\"]*\" \"[^\"]*\"" "${f}" | sed -E "s/.* \"([^\"]*)\"$/\1/" | sort -u |
        while IFS= read -r t; do
            [[ "${tags}" == *" ${t} "* ]] && print -r -- "OK ${cfg} ${t}" || print -r -- "UNLISTED ${cfg} ${t}"
        done
    done
' _ "${MAC_OPS_ROOT}" 2>&1)
assert_not_contains "${out}" "UNLISTED" "every move name of a file module maps to that module"
assert_contains "${out}" "OK browser-cleanup chrome" "the scan finds the browser moves"
assert_contains "${out}" "OK cache-cleanup cache-cleanup" "the scan finds the cache moves"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
