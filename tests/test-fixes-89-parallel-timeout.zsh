#!/bin/zsh
# =============================================================================
# mac-ops: #89 parallel timeout follow-ups
#   grace     a timed-out module has MAC_OPS_PARALLEL_KILL_GRACE_SECONDS
#             (default 5) between SIGTERM and SIGKILL, and the wait ends as
#             soon as the module's processes are gone
#   manifest  the run manifest lists the modules that timed out
#             ("timed_out_modules"); a manifest without the field still reads
# Everything runs in a mktemp -d fixture (HOME and every MAC_OPS_* root).
# The timeout cases run in a child zsh and signal only processes this test
# started (the signal function sends only to recorded PIDs; every process
# also ends by itself within about 20 s). Nothing touches launchd or the
# real trash: the manifest case calls the manifest writer directly (no
# notification, no lock).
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
for _lib in core/config core/logger utils/format; do
    source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1
done
char_after_source
char_install_stubs

print "=== mac-ops #89 parallel timeout tests ==="
print ""

# A child zsh with parallel.zsh and a signal function that records every
# PID it is given and sends only to PIDs listed in the file $MINE
_fx89_child() {
    MINE="$2" REC="$3" zsh -f -c '
        source "$1/lib/utils/parallel.zsh"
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
        '"$4" _ "$1"
}

# =============================================================================
# grace: a module child that cleans up for 2 s after SIGTERM is not killed
# (on 1.5.3 it got SIGKILL after 1 s)
# =============================================================================
print "[TEST] grace_cleanup_after_sigterm_completes"
G1="${TEST_TMPDIR}/g1"; mkdir -p "${G1}"
: > "${G1}/mine"; : > "${G1}/rec"
out=$(_fx89_child "${MAC_OPS_ROOT}" "${G1}/mine" "${G1}/rec" '
    marker="'"${G1}"'/cleaned"
    ( zsh -f -c "zmodload zsh/zselect; trap \"zselect -t 200; print done > ${marker}; exit 0\" TERM; zselect -t 2000" & print -r -- $! >> "${MINE}"; print -r -- $! > "${MINE}.inner"; wait ) &
    mod=$!
    print -r -- "${mod}" >> "${MINE}"
    n=0; while (( n++ < 50 )) && [[ $(wc -l < "${MINE}") -lt 2 ]]; do command sleep 0.1; done
    command sleep 0.3
    mac_ops_parallel_wait_with_timeout 1 ${mod} 2>/dev/null; print -r -- "rc=$?"
' 2>&1)
inner=$(cat "${G1}/mine.inner")
assert_contains "${out}" "rc=1" "grace: the timeout is still reported"
assert_eq "$(cat "${G1}/cleaned" 2>/dev/null)" "done" "grace: a child that cleans up for 2 s after SIGTERM finishes its cleanup"
assert_eq "$(sed -n 's/^KILL //p' "${G1}/rec" | tr ' ' '\n' | grep -cx -- "${inner}")" "0" "grace: that child gets no SIGKILL"
assert_eq "$(sed -n 's/^TERM //p' "${G1}/rec" | tr ' ' '\n' | grep -cx -- "${inner}")" "1" "grace: it got SIGTERM once"
assert_not_contains "${out}" "FOREIGN_PID" "grace: no PID outside the module tree was signalled"
print ""

# =============================================================================
# grace: a module that obeys SIGTERM does not hold the run for the whole
# grace period (its subshell is a zombie until reaped: not "running")
# =============================================================================
print "[TEST] grace_ends_early_when_the_tree_is_gone"
G2="${TEST_TMPDIR}/g2"; mkdir -p "${G2}"
: > "${G2}/mine"; : > "${G2}/rec"
out=$(MAC_OPS_PARALLEL_KILL_GRACE_SECONDS=8 _fx89_child "${MAC_OPS_ROOT}" "${G2}/mine" "${G2}/rec" '
    zmodload zsh/datetime
    ( command sleep 20 & print -r -- $! >> "${MINE}"; print -r -- $! > "${MINE}.inner"; wait ) &
    mod=$!
    print -r -- "${mod}" >> "${MINE}"
    n=0; while (( n++ < 50 )) && [[ $(wc -l < "${MINE}") -lt 2 ]]; do command sleep 0.1; done
    t0=${EPOCHREALTIME}
    mac_ops_parallel_wait_with_timeout 1 ${mod} 2>/dev/null; print -r -- "rc=$?"
    printf "ELAPSED=%.0f\n" $(( EPOCHREALTIME - t0 ))
    kill -0 $(cat "${MINE}.inner") 2>/dev/null && print -r -- "CHILD_ALIVE"
' 2>&1)
elapsed=$(print -r -- "${out}" | sed -n 's/^ELAPSED=//p')
assert_contains "${out}" "rc=1" "grace early: the timeout is still reported"
assert_not_contains "${out}" "CHILD_ALIVE" "grace early: the module child ended"
assert_eq "$([[ "${elapsed}" =~ ^[0-9]+$ ]] && (( elapsed <= 5 )) && print fast)" "fast" "grace early: wait returned in ${elapsed:-?} s, well under timeout + grace (1 + 8 s)"
assert_eq "$(grep -c '^KILL' "${G2}/rec")" "0" "grace early: no SIGKILL is needed"
print ""

# =============================================================================
# grace: MAC_OPS_PARALLEL_KILL_GRACE_SECONDS sets the period; a child that
# ignores SIGTERM is still ended by SIGKILL after it
# =============================================================================
print "[TEST] grace_setting_and_sigkill"
G3="${TEST_TMPDIR}/g3"; mkdir -p "${G3}"
: > "${G3}/mine"; : > "${G3}/rec"
out=$(MAC_OPS_PARALLEL_KILL_GRACE_SECONDS=2 _fx89_child "${MAC_OPS_ROOT}" "${G3}/mine" "${G3}/rec" '
    zmodload zsh/datetime
    ( zsh -f -c "zmodload zsh/zselect; trap \"\" TERM; zselect -t 2000" & print -r -- $! >> "${MINE}"; print -r -- $! > "${MINE}.inner"; wait ) &
    mod=$!
    print -r -- "${mod}" >> "${MINE}"
    n=0; while (( n++ < 50 )) && [[ $(wc -l < "${MINE}") -lt 2 ]]; do command sleep 0.1; done
    command sleep 0.3
    t0=${EPOCHREALTIME}
    _mac_ops_parallel_terminate_tree ${mod}
    printf "ELAPSED=%.1f\n" $(( EPOCHREALTIME - t0 ))
    kill -0 $(cat "${MINE}.inner") 2>/dev/null && print -r -- "CHILD_ALIVE"
    wait ${mod} 2>/dev/null
' 2>&1)
elapsed=$(print -r -- "${out}" | sed -n 's/^ELAPSED=//p')
inner=$(cat "${G3}/mine.inner")
assert_not_contains "${out}" "CHILD_ALIVE" "grace setting: a child that ignores SIGTERM is ended"
assert_eq "$(sed -n 's/^KILL //p' "${G3}/rec" | tr ' ' '\n' | grep -cx -- "${inner}")" "1" "grace setting: by SIGKILL"
assert_eq "$([[ "${elapsed}" =~ ^[0-9.]+$ ]] && (( elapsed >= 1.9 && elapsed < 4.5 )) && print ok)" "ok" "grace setting: SIGKILL after the 2 s grace period (took ${elapsed:-?} s)"
assert_not_contains "${out}" "FOREIGN_PID" "grace setting: no PID outside the module tree was signalled"
print ""

# =============================================================================
# manifest: a file module that times out is named in the run manifest and in
# the warning; a run without a timeout writes an empty list; a manifest
# without the field (1.5.3) still reads
# =============================================================================
print "[TEST] manifest_timed_out_modules"
M1="${TEST_TMPDIR}/m1"; mkdir -p "${M1}/stats"
: > "${M1}/mine"; : > "${M1}/rec"
out=$(MAC_OPS_PARALLEL_TIMEOUT_SECONDS=1 MAC_OPS_PARALLEL_KILL_GRACE_SECONDS=3 _fx89_child "${MAC_OPS_ROOT}" "${M1}/mine" "${M1}/rec" '
    setopt ERR_EXIT PIPE_FAIL
    [[ "${HOME}" == "'"${TEST_TMPDIR}"'"/* ]] || exit 9
    for f in core/config core/logger core/lock core/trash core/safety core/schedule core/run core/dispatch utils/format utils/notify; do
        source "$1/lib/${f}.zsh"
    done
    mac_ops_load_config
    # Two file modules: cache hangs, tmp returns at once; no process module
    MAC_OPS_FILE_MODULES=(cache tmp)
    MAC_OPS_PROCESS_MODULES=()
    mac_ops_cache_cleanup() { print -r -- ${sysparams[pid]} >> "${MINE}"; command sleep 20 & print -r -- $! >> "${MINE}"; wait; }
    mac_ops_tmp_cleanup() { return 0; }
    MAC_OPS_TIMED_OUT_MODULES=(left-over)
    mac_ops_run_start
    print -r -- "AFTER_START=<${MAC_OPS_TIMED_OUT_MODULES[*]}>"
    mac_ops_run_modules "" "'"${M1}"'/stats"
    print -r -- "TIMED_OUT=<${MAC_OPS_TIMED_OUT_MODULES[*]}>"
    _mac_ops_run_write_manifest 0
    print -r -- "RUN_ID=${MAC_OPS_RUN_ID}"
    mac_ops_trash_run_end
    mac_ops_log_events_end
' 2>&1)
run_id=$(print -r -- "${out}" | sed -n 's/^RUN_ID=//p')
manifest="${MAC_OPS_HOME}/runs/${run_id}.json"
assert_contains "${out}" "TIMED_OUT=<cache-cleanup>" "manifest: the timed-out module is recorded by its configuration name"
assert_contains "${out}" "AFTER_START=<>" "manifest: mac_ops_run_start clears the list of a previous run"
assert_contains "${out}" "[WARN] Some modules timed out or failed during parallel execution (timed out and stopped: cache-cleanup)" "manifest: the warning names the timed-out module"
assert_eq "$([[ -f "${manifest}" ]] && print yes)" "yes" "manifest: written"
assert_contains "$(cat "${manifest}" 2>/dev/null)" '"timed_out_modules": ["cache-cleanup"],' "manifest: timed_out_modules lists the module"
assert_eq "$(plutil -convert xml1 -o /dev/null "${manifest}" >/dev/null 2>&1 && print valid)" "valid" "manifest: valid JSON"
assert_not_contains "${out}" "FOREIGN_PID" "manifest: no PID outside the module tree was signalled"
print ""

print "[TEST] manifest_readers"
mkdir -p "${MAC_OPS_HOME}/runs"
# A 1.5.3 manifest: no timed_out_modules line
cat > "${MAC_OPS_HOME}/runs/20260101T000000-11.json" <<'EOF'
{
  "version": 1,
  "run_id": "20260101T000000-11",
  "scheduled": false,
  "started": "2026-01-01T00:00:00Z",
  "ended": "2026-01-01T00:00:05Z",
  "exit_status": 0,
  "errors": 0,
  "warnings": 0,
  "items_moved": 2,
  "data_items_moved": 0,
  "bytes_moved": 10,
  "cleaned_items": 2,
  "killed_processes": 0,
  "free_kb_before": 100,
  "free_kb_after": 110,
  "modules": {},
  "moves": []
}
EOF
# A run with an empty list
sed -e 's/20260101T000000-11/20260101T000100-12/' -e 's/"killed_processes": 0,/&\n  "timed_out_modules": [],/' \
    "${MAC_OPS_HOME}/runs/20260101T000000-11.json" > "${MAC_OPS_HOME}/runs/20260101T000100-12.json"
out=$(zsh -f -c '
    for f in core/config core/logger core/lock core/trash core/safety core/schedule core/run utils/format; do
        source "$1/lib/${f}.zsh"
    done
    mac_ops_run_manifest_read "${MAC_OPS_HOME}/runs/20260101T000000-11.json" && print -r -- "OLD_READ items=${MAC_OPS_MANIFEST[items_moved]} timed_out=<${MAC_OPS_MANIFEST[timed_out_modules]:-}>"
    mac_ops_run_manifest_read "${MAC_OPS_HOME}/runs/20260101T000100-12.json" && print -r -- "EMPTY_READ timed_out=<${MAC_OPS_MANIFEST[timed_out_modules]:-}>"
    mac_ops_run_manifest_read "$2" && print -r -- "NEW_READ timed_out=<${MAC_OPS_MANIFEST[timed_out_modules]:-}> warnings=${MAC_OPS_MANIFEST[warnings]}"
    mac_ops_runs_list
    mac_ops_run_health "$3"
' _ "${MAC_OPS_ROOT}" "${manifest}" "${TEST_TMPDIR}/no-agents" 2>&1)
assert_contains "${out}" "OLD_READ items=2 timed_out=<>" "readers: a manifest without the field reads, with no timed-out module"
assert_contains "${out}" "EMPTY_READ timed_out=<>" "readers: an empty list reads as none"
assert_contains "${out}" "NEW_READ timed_out=<cache-cleanup> warnings=1" "readers: the new field is read"
assert_contains "${out}" "20260101T000000-11" "runs: lists the old manifest"
assert_contains "${out}" "${run_id}" "runs: lists the new manifest"
assert_contains "${out}" "Timed out:        cache-cleanup (stopped after ParallelTimeoutSeconds)" "status: the last run's timed-out modules are shown"
# The newest run had no timeout: no line
command mv "${manifest}" "${TEST_TMPDIR}/m1/moved.json"
out=$(zsh -f -c '
    for f in core/config core/logger core/lock core/trash core/safety core/schedule core/run utils/format; do
        source "$1/lib/${f}.zsh"
    done
    mac_ops_run_health "$2"
' _ "${MAC_OPS_ROOT}" "${TEST_TMPDIR}/no-agents" 2>&1)
assert_not_contains "${out}" "Timed out:" "status: no line when the last run had no timeout"
print ""

# --- Teardown ---
mkdir -p "/tmp${TEST_TMPDIR:h}"
command mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
char_summary
[[ ${TESTS_FAILED} -eq 0 ]]
