# lib/utils/parallel.zsh
# Parallel execution utilities

# sysparams[pid]: real PID of a subshell ($$ stays the parent PID in subshells)
zmodload zsh/system 2>/dev/null || true

# Default timeout for parallel module execution (in seconds)
: ${MAC_OPS_PARALLEL_TIMEOUT_SECONDS:=300}

# -----------------------------------------------------------------------------
# Internal: the descendants of a PID (children, their children, ...), from one
# `ps -axo pid=,ppid=` snapshot, one per line. The PID itself, this shell and
# PID 0/1 are never listed.
# Usage: _mac_ops_parallel_descendants <pid>
# -----------------------------------------------------------------------------
_mac_ops_parallel_descendants() {
  local root="${1}" table="" p="" pp="" self="${sysparams[pid]:-$$}" i=1 j=1
  local -a pids ppids queue
  [[ "${root}" =~ ^[0-9]+$ ]] || return 0
  table=$(command ps -axo pid=,ppid= 2>/dev/null) || return 0
  while read -r p pp; do
    [[ "${p}" =~ ^[0-9]+$ && "${pp}" =~ ^[0-9]+$ ]] || continue
    pids+=("${p}")
    ppids+=("${pp}")
  done <<< "${table}"
  # Breadth-first from the root; queue[i] is the next parent to expand
  queue=("${root}")
  while (( i <= ${#queue[@]} )); do
    pp="${queue[i]}"
    i=$((i + 1))
    for (( j = 1; j <= ${#pids[@]}; j++ )); do
      [[ "${ppids[j]}" == "${pp}" ]] || continue
      p="${pids[j]}"
      [[ "${p}" == "${root}" || "${p}" == "$$" || "${p}" == "${self}" ]] && continue
      (( p > 1 )) || continue
      (( ${queue[(Ie)${p}]} )) && continue
      queue+=("${p}")
      print -r -- "${p}"
    done
  done
}

# -----------------------------------------------------------------------------
# Internal: start time of each live PID, "<pid> <lstart>" per line (identity
# check before the KILL: a PID that died and was reused is not signalled)
# Usage: _mac_ops_parallel_identities <pid>...
# -----------------------------------------------------------------------------
_mac_ops_parallel_identities() {
  local p=""
  for p in "$@"; do
    print -r -- "${p} $(command ps -o lstart= -p "${p}" 2>/dev/null)"
  done
}

# -----------------------------------------------------------------------------
# Internal: the only place of this file that sends a signal
# Usage: _mac_ops_parallel_signal <TERM|KILL> <pid>...
# -----------------------------------------------------------------------------
_mac_ops_parallel_signal() {
  local sig="${1}"
  shift
  (( $# )) || return 0
  kill "-${sig}" "$@" 2>/dev/null
  return 0
}

# -----------------------------------------------------------------------------
# Internal: end a timed-out module: SIGTERM to the module subshell and every
# process below it (a find, a copy), then after 1 s SIGKILL to the ones still
# running, the same processes only (same PID and start time) plus anything
# the survivors started meanwhile. Children re-parented to PID 1 when the
# subshell died are still reached: the list is taken before the first signal.
# Usage: _mac_ops_parallel_terminate_tree <pid>
# -----------------------------------------------------------------------------
_mac_ops_parallel_terminate_tree() {
  local pid="${1}" p="" line="" now=""
  local -a tree survivors
  local -A started
  tree=("${pid}")
  while IFS= read -r p; do
    [[ -n "${p}" ]] && tree+=("${p}")
  done <<< "$(_mac_ops_parallel_descendants "${pid}")"
  while IFS= read -r line; do
    started[${line%% *}]="${line#* }"
  done <<< "$(_mac_ops_parallel_identities "${tree[@]}")"

  _mac_ops_parallel_signal TERM "${tree[@]}"
  sleep 1

  survivors=()
  for p in "${tree[@]}"; do
    kill -0 "${p}" 2>/dev/null || continue
    now=$(command ps -o lstart= -p "${p}" 2>/dev/null)
    [[ -n "${now}" && "${now}" == "${started[${p}]}" ]] || continue
    survivors+=("${p}")
  done
  # Processes a survivor started after the list was taken
  local -a extra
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
mac_ops_parallel_wait_with_timeout() {
  local timeout="$1"
  shift
  local -a pids=("$@")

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
          _mac_ops_parallel_terminate_tree "$pid"
          # Reap the killed process
          wait "$pid" 2>/dev/null || true
          has_timeout=1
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
