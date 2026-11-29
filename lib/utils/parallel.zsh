# lib/utils/parallel.zsh
# Parallel execution utilities

# sysparams[pid]: real PID of a subshell ($$ stays the parent PID in subshells)
zmodload zsh/system 2>/dev/null || true

# Default timeout for parallel module execution (in seconds)
: ${MAC_OPS_PARALLEL_TIMEOUT_SECONDS:=300}

# Seconds a timed-out module has between SIGTERM and SIGKILL (environment
# only, not a configuration setting; a value that is not a whole number
# uses 5). The wait ends earlier once the module's processes are gone.
: ${MAC_OPS_PARALLEL_KILL_GRACE_SECONDS:=5}

# PIDs that timed out in the last mac_ops_parallel_wait_with_timeout call
typeset -ga MAC_OPS_PARALLEL_TIMED_OUT_PIDS
MAC_OPS_PARALLEL_TIMED_OUT_PIDS=()

# --- Process table snapshot (filled by _mac_ops_parallel_snapshot) ---
typeset -ga _MAC_OPS_PAR_PIDS _MAC_OPS_PAR_PPIDS
typeset -gA _MAC_OPS_PAR_START
_MAC_OPS_PAR_PIDS=() _MAC_OPS_PAR_PPIDS=()
_MAC_OPS_PAR_START=()

# -----------------------------------------------------------------------------
# Internal: may this PID ever be signalled by the timeout? Only a whole number
# 2..9999999 that is not this shell (or the subshell running this code).
# Usage: _mac_ops_parallel_pid_ok <pid>
# -----------------------------------------------------------------------------
_mac_ops_parallel_pid_ok() {
  [[ "${1}" =~ ^[1-9][0-9]{0,6}$ ]] || return 1
  (( ${1} > 1 )) || return 1
  [[ "${1}" != "$$" && "${1}" != "${sysparams[pid]:-$$}" ]]
}

# -----------------------------------------------------------------------------
# Internal: one `ps -axo pid=,ppid=,lstart=` snapshot: pid and parent pid
# (_MAC_OPS_PAR_PIDS / _MAC_OPS_PAR_PPIDS, same order) and start time
# (_MAC_OPS_PAR_START[pid]). An unreadable table leaves them empty, so
# nothing is signalled.
# Usage: _mac_ops_parallel_snapshot
# -----------------------------------------------------------------------------
_mac_ops_parallel_snapshot() {
  local table="" p="" pp="" st=""
  _MAC_OPS_PAR_PIDS=() _MAC_OPS_PAR_PPIDS=()
  _MAC_OPS_PAR_START=()
  table=$(command ps -axo pid=,ppid=,lstart= 2>/dev/null) || table=""
  while read -r p pp st; do
    [[ "${p}" =~ ^[0-9]+$ && "${pp}" =~ ^[0-9]+$ && -n "${st}" ]] || continue
    _MAC_OPS_PAR_PIDS+=("${p}")
    _MAC_OPS_PAR_PPIDS+=("${pp}")
    _MAC_OPS_PAR_START[${p}]="${st}"
  done <<< "${table}"
  return 0
}

# -----------------------------------------------------------------------------
# Internal: the descendants of a PID (children, their children, ...) in the
# last snapshot, one per line. The PID itself and any PID that fails
# _mac_ops_parallel_pid_ok are never listed.
# Usage: _mac_ops_parallel_descendants <pid>
# -----------------------------------------------------------------------------
_mac_ops_parallel_descendants() {
  local root="${1}" p="" pp="" i=1 j=1
  local -a queue
  _mac_ops_parallel_pid_ok "${root}" || return 0
  # Breadth-first from the root; queue[i] is the next parent to expand
  queue=("${root}")
  while (( i <= ${#queue[@]} )); do
    pp="${queue[i]}"
    i=$((i + 1))
    for (( j = 1; j <= ${#_MAC_OPS_PAR_PIDS[@]}; j++ )); do
      [[ "${_MAC_OPS_PAR_PPIDS[j]}" == "${pp}" ]] || continue
      p="${_MAC_OPS_PAR_PIDS[j]}"
      [[ "${p}" == "${root}" ]] && continue
      _mac_ops_parallel_pid_ok "${p}" || continue
      (( ${queue[(Ie)${p}]} )) && continue
      queue+=("${p}")
      print -r -- "${p}"
    done
  done
  return 0
}

# -----------------------------------------------------------------------------
# Internal: the only place of this file that sends a signal. PIDs that fail
# _mac_ops_parallel_pid_ok are dropped.
# Usage: _mac_ops_parallel_signal <TERM|KILL> <pid>...
# -----------------------------------------------------------------------------
_mac_ops_parallel_signal() {
  local sig="${1}" p=""
  local -a ok
  shift
  ok=()
  for p in "$@"; do
    _mac_ops_parallel_pid_ok "${p}" && ok+=("${p}")
  done
  (( ${#ok[@]} )) || return 0
  kill "-${sig}" "${ok[@]}" 2>/dev/null
  return 0
}

# -----------------------------------------------------------------------------
# Internal: wait up to MAC_OPS_PARALLEL_KILL_GRACE_SECONDS for the PIDs to
# end, checking every 0.2 s; returns as soon as none is running. With "ps"
# a zombie (ended, not reaped yet) counts as ended; with "kill" (no process
# table) kill -0 decides, so an unreaped zombie waits the whole period.
# Never signals anything.
# Usage: _mac_ops_parallel_grace_wait <ps|kill> <pid>...
# -----------------------------------------------------------------------------
_mac_ops_parallel_grace_wait() {
  local mode="${1}" grace="${MAC_OPS_PARALLEL_KILL_GRACE_SECONDS:-5}"
  local ticks=0 running=0 p="" st="" out="" csv=""
  shift
  (( $# )) || return 0
  [[ "${grace}" =~ ^[0-9]+$ ]] || grace=5
  for p in "$@"; do
    csv+="${csv:+,}${p}"
  done
  while (( ticks < grace * 5 )); do
    running=0
    if [[ "${mode}" == "ps" ]]; then
      out=$(command ps -o stat= -p "${csv}" 2>/dev/null) || out=""
      while read -r st; do
        [[ -n "${st}" && "${st}" != Z* ]] && { running=1; break; }
      done <<< "${out}"
    else
      for p in "$@"; do
        kill -0 "${p}" 2>/dev/null && { running=1; break; }
      done
    fi
    (( running )) || return 0
    sleep 0.2
    ticks=$((ticks + 1))
  done
  return 0
}

# -----------------------------------------------------------------------------
# Internal: end a timed-out module: SIGTERM to the module subshell and every
# process below it (a find, a copy), then after the grace period
# (MAC_OPS_PARALLEL_KILL_GRACE_SECONDS, default 5 s, shorter when they all
# end before) SIGKILL to the ones still
# running, the same processes only (same PID and start time in a second
# snapshot) plus anything the survivors started meanwhile. Children
# re-parented to PID 1 when the subshell died are still reached: the list is
# taken before the first signal. Only PIDs present in the snapshot get a
# signal; when ps gives no usable table, only the root (the module's own
# $!) gets SIGTERM and then SIGKILL. A root that is not a valid PID (empty,
# 0, 1, negative) gets none.
# Usage: _mac_ops_parallel_terminate_tree <pid>
# -----------------------------------------------------------------------------
_mac_ops_parallel_terminate_tree() {
  local pid="${1}" p="" line=""
  local -a tree survivors extra
  local -A started
  _mac_ops_parallel_pid_ok "${pid}" || return 1

  _mac_ops_parallel_snapshot
  # No usable process table: the root (the module's own $!) still gets
  # SIGTERM and, after the grace period, SIGKILL; nothing else is signalled
  if (( ${#_MAC_OPS_PAR_PIDS[@]} == 0 )); then
    _mac_ops_parallel_signal TERM "${pid}"
    _mac_ops_parallel_grace_wait kill "${pid}"
    if kill -0 "${pid}" 2>/dev/null; then
      _mac_ops_parallel_signal KILL "${pid}"
      sleep 0.5
    fi
    return 0
  fi
  [[ -n "${_MAC_OPS_PAR_START[${pid}]:-}" ]] || return 0
  tree=("${pid}")
  while IFS= read -r p; do
    [[ -n "${p}" ]] && tree+=("${p}")
  done <<< "$(_mac_ops_parallel_descendants "${pid}")"
  for p in "${tree[@]}"; do
    started[${p}]="${_MAC_OPS_PAR_START[${p}]}"
  done

  _mac_ops_parallel_signal TERM "${tree[@]}"
  _mac_ops_parallel_grace_wait ps "${tree[@]}"

  _mac_ops_parallel_snapshot
  survivors=()
  for p in "${tree[@]}"; do
    [[ -n "${_MAC_OPS_PAR_START[${p}]:-}" && "${_MAC_OPS_PAR_START[${p}]}" == "${started[${p}]}" ]] || continue
    survivors+=("${p}")
  done
  # Processes a survivor started after the first snapshot
  extra=()
  for p in "${survivors[@]}"; do
    while IFS= read -r line; do
      [[ -n "${line}" ]] || continue
      (( ${survivors[(Ie)${line}]} || ${extra[(Ie)${line}]} )) && continue
      extra+=("${line}")
    done <<< "$(_mac_ops_parallel_descendants "${p}")"
  done
  survivors+=("${extra[@]}")
  if (( ${#survivors[@]} )); then
    _mac_ops_parallel_signal KILL "${survivors[@]}"
    sleep 0.5
  fi
  return 0
}

# Wait for PIDs with timeout monitoring
# Args: timeout_seconds pid1 pid2 ...
# Returns: 0 if all processes completed, 1 if any timed out or failed
# The PIDs that timed out are left in MAC_OPS_PARALLEL_TIMED_OUT_PIDS.
mac_ops_parallel_wait_with_timeout() {
  local timeout="$1"
  shift
  local -a pids=("$@")
  MAC_OPS_PARALLEL_TIMED_OUT_PIDS=()

  if [[ ${#pids[@]} -eq 0 ]]; then
    echo "No PIDs specified to wait for" >&2
    return 1
  fi

  # Record start time for each PID
  typeset -A start_times
  typeset -A completed
  local current_time
  current_time=$(date +%s)
  for pid in "${pids[@]}"; do
    start_times[$pid]=$current_time
    completed[$pid]=0
  done

  local -a remaining_pids=("${pids[@]}")
  local check_interval=1
  local has_timeout=0
  local has_failure=0

  # Monitor all PIDs until completion or timeout
  while [[ ${#remaining_pids[@]} -gt 0 ]]; do
    local -a still_running=()
    current_time=$(date +%s)

    for pid in "${remaining_pids[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        # Process still running, check timeout
        local elapsed=$((current_time - start_times[$pid]))
        if [[ $elapsed -ge $timeout ]]; then
          echo "Process $pid exceeded timeout (${timeout}s), terminating it and its child processes..." >&2
          # SIGTERM to the module and its descendants, SIGKILL to survivors
          _mac_ops_parallel_terminate_tree "$pid" || true
          # Reap the killed process
          wait "$pid" 2>/dev/null || true
          has_timeout=1
          MAC_OPS_PARALLEL_TIMED_OUT_PIDS+=("$pid")
          # Don't add to still_running - it's done
        else
          # Still running and within timeout
          still_running+=("$pid")
        fi
      else
        # Process completed, reap it
        wait "$pid" 2>/dev/null
        local exit_code=$?
        if [[ $exit_code -ne 0 ]]; then
          has_failure=1
        fi
        # Don't add to still_running - it's done
      fi
    done

    remaining_pids=("${still_running[@]}")

    if [[ ${#remaining_pids[@]} -gt 0 ]]; then
      sleep $check_interval
    fi
  done

  [[ $has_timeout -eq 1 || $has_failure -eq 1 ]] && return 1
  return 0
}
