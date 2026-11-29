# =============================================================================
# mac-ops: Module selection and dispatch for the run command
# =============================================================================

# zsh-only parameter flags and nested expansions; false positives in bash mode
# shellcheck disable=SC2296,SC2299

# --- Module table: CLI name -> config name and function, in run order ---
# File modules run in parallel first, process modules sequentially after.
typeset -ga MAC_OPS_FILE_MODULES MAC_OPS_PROCESS_MODULES
MAC_OPS_FILE_MODULES=(cache tmp log orphan-app brew dev docker browser)
MAC_OPS_PROCESS_MODULES=(zombie orphan)

# Configuration names of the file modules that timed out in this run (run
# manifest "timed_out_modules"); cleared by mac_ops_run_start
typeset -ga MAC_OPS_TIMED_OUT_MODULES
MAC_OPS_TIMED_OUT_MODULES=()

# Module names the trash store records for a file module's moves (the third
# argument of mac_ops_trash_move), where they are not the configuration name.
# Used to count the moves of a module that timed out (#121).
typeset -gA MAC_OPS_MODULE_MOVE_TAGS
MAC_OPS_MODULE_MOVE_TAGS=(
  browser-cleanup "safari chrome firefox"
)

typeset -gA MAC_OPS_MODULE_MAP MAC_OPS_MODULE_CONFIG_NAME
MAC_OPS_MODULE_MAP=(
  cache       mac_ops_cache_cleanup
  tmp         mac_ops_tmp_cleanup
  log         mac_ops_log_cleanup
  zombie      mac_ops_zombie_killer
  orphan      mac_ops_orphan_killer
  orphan-app  mac_ops_orphan_app_cleanup
  brew        mac_ops_brew_cleanup
  dev         mac_ops_dev_cleanup
  docker      mac_ops_docker_cleanup
  browser     mac_ops_browser_cleanup
)
MAC_OPS_MODULE_CONFIG_NAME=(
  cache       cache-cleanup
  tmp         tmp-cleanup
  log         log-cleanup
  zombie      zombie-killer
  orphan      orphan-killer
  orphan-app  orphan-app-cleanup
  brew        brew-cleanup
  dev         dev-cleanup
  docker      docker-cleanup
  browser     browser-cleanup
)

# -----------------------------------------------------------------------------
# Internal: is a module (CLI name) enabled? Logs exactly one line when it is
# not.
# Usage: _mac_ops_module_selected <cli name>
# -----------------------------------------------------------------------------
_mac_ops_module_selected() {
  local mod="$1"
  local cfg="${MAC_OPS_MODULE_CONFIG_NAME[${mod}]}"
  if mac_ops_module_enabled "${cfg}"; then
    return 0
  fi
  mac_ops_log_info "Module ${cfg} is disabled, skipped. To enable it set Modules.${cfg}.Enabled to true in ${MAC_OPS_CONFIG_FILE}, or MAC_OPS_MODULE_${(U)cfg//-/_}_ENABLED=true (run once: mac-ops run --module=${mod})"
  return 1
}

# -----------------------------------------------------------------------------
# Internal: call one module (CLI name). A non-zero return is logged as one
# WARN naming the module and its exit status (counted with the run's
# warnings); the run goes on. Always returns 0.
# Usage: _mac_ops_module_call <cli name>
# -----------------------------------------------------------------------------
_mac_ops_module_call() {
  local func="${MAC_OPS_MODULE_MAP[${1}]}"
  local cfg="${MAC_OPS_MODULE_CONFIG_NAME[${1}]}"
  local rc=0
  ${func} || rc=$?
  (( rc == 0 )) || mac_ops_log_warn "Module ${cfg} failed (exit status ${rc}); the run continues with the other modules"
  return 0
}

# -----------------------------------------------------------------------------
# Prepare a run of the modules: zero the four run counters and create the
# statistics directory of the parallel modules, MAC_OPS_RUN_STATS_DIR
# (removed by mac_ops_run_finish). Call it as a plain command: under
# ERR_EXIT a directory that cannot be created ends the run.
# Usage: mac_ops_modules_begin
# -----------------------------------------------------------------------------
mac_ops_modules_begin() {
  MAC_OPS_CLEANED_COUNT=0
  MAC_OPS_CLEANED_BYTES=0
  MAC_OPS_KILLED_COUNT=0
  MAC_OPS_DATA_MOVED_COUNT=0
  MAC_OPS_RUN_STATS_DIR="${MAC_OPS_HOME}/.tmp/stats_$$"
  mkdir -p "${MAC_OPS_RUN_STATS_DIR}" 2>/dev/null
  return 0
}

# -----------------------------------------------------------------------------
# Run the selected modules.
# Usage: mac_ops_run_modules <target_module or ""> [stats_dir]
# stats_dir defaults to MAC_OPS_RUN_STATS_DIR (see mac_ops_modules_begin).
# With a target (--module=NAME) only that module runs, even when it is
# disabled in the configuration: an explicit request is honoured and logged.
# Without a target every enabled module runs: the file modules in parallel
# (timeout MAC_OPS_PARALLEL_TIMEOUT_SECONDS per module), then the process
# modules one after another.
# Results: MAC_OPS_CLEANED_COUNT, MAC_OPS_CLEANED_BYTES,
# MAC_OPS_DATA_MOVED_COUNT and MAC_OPS_KILLED_COUNT are added to, and the
# configuration names of file modules that timed out are appended to
# MAC_OPS_TIMED_OUT_MODULES. Returns 1 for an unknown module, else 0: a
# module that returns non-zero is logged as a WARN and does not change the
# return value, so it does not stop the other modules or the trash expiry
# that follows.
# Parallel modules run in subshells; each writes "<count> <bytes> <data moved>"
# to <stats_dir>/<function>.stats, summed here afterwards. A module that timed
# out writes no statistics file: it is counted here from the moves the trash
# store listed for it in this run (mac_ops_trash_run_moves), so what it moved
# before it was stopped is counted. Not in dry-run (no move list).
# -----------------------------------------------------------------------------
mac_ops_run_modules() {
  local target_module="$1"
  local stats_dir="${2:-${MAC_OPS_RUN_STATS_DIR}}"
  local timeout="${MAC_OPS_PARALLEL_TIMEOUT_SECONDS:-300}"
  local mod func cfg mod_count mod_bytes mod_data stats_file

  if [[ -n "${target_module}" ]]; then
    if [[ -z "${MAC_OPS_MODULE_MAP[${target_module}]+_}" ]]; then
      mac_ops_log_error "Unknown module: ${target_module}"
      return 1
    fi
    func="${MAC_OPS_MODULE_MAP[${target_module}]}"
    cfg="${MAC_OPS_MODULE_CONFIG_NAME[${target_module}]}"
    if mac_ops_module_enabled "${cfg}"; then
      mac_ops_log_info "Running module: ${target_module} (${func})"
    else
      mac_ops_log_info "Running module: ${target_module} (${func}) - disabled in configuration (Modules.${cfg}.Enabled), explicitly requested with --module=${target_module}"
    fi
    _mac_ops_module_call "${target_module}"
    return 0
  fi

  local -a pids=()
  local -A pid_cfg=() pid_func=()
  local p="" tags e_mod size data rest
  mac_ops_log_info "Starting parallel execution of file cleanup modules (timeout: ${timeout}s per module)"
  for mod in "${MAC_OPS_FILE_MODULES[@]}"; do
    _mac_ops_module_selected "${mod}" || continue
    func="${MAC_OPS_MODULE_MAP[${mod}]}"
    cfg="${MAC_OPS_MODULE_CONFIG_NAME[${mod}]}"
    (
      MAC_OPS_CLEANED_COUNT=0
      MAC_OPS_CLEANED_BYTES=0
      MAC_OPS_DATA_MOVED_COUNT=0
      # A failure is logged here, in the subshell; the subshell still exits
      # 0 so it is not reported a second time as "timed out or failed"
      _mac_ops_module_call "${mod}"
      # Record statistics to file
      print "${MAC_OPS_CLEANED_COUNT} ${MAC_OPS_CLEANED_BYTES} ${MAC_OPS_DATA_MOVED_COUNT}" > "${stats_dir}/${func}.stats"
    ) &
    pids+=($!)
    pid_cfg[$!]="${cfg}"
    pid_func[$!]="${func}"
  done

  if [[ ${#pids[@]} -gt 0 ]]; then
    if ! mac_ops_parallel_wait_with_timeout "${timeout}" "${pids[@]}"; then
      for p in "${MAC_OPS_PARALLEL_TIMED_OUT_PIDS[@]}"; do
        MAC_OPS_TIMED_OUT_MODULES+=("${pid_cfg[${p}]:-unknown}")
      done
      if (( ${#MAC_OPS_TIMED_OUT_MODULES[@]} )); then
        mac_ops_log_warn "Some modules timed out or failed during parallel execution (timed out and stopped: ${(j:, :)MAC_OPS_TIMED_OUT_MODULES})"
      else
        mac_ops_log_warn "Some modules timed out or failed during parallel execution"
      fi
      # Count what each timed-out module moved before it was stopped, from
      # the run's move list. A module that still wrote its statistics file
      # (it ended just as it was stopped) keeps it.
      if (( ${+functions[mac_ops_trash_run_moves]} )); then
        for p in "${MAC_OPS_PARALLEL_TIMED_OUT_PIDS[@]}"; do
          func="${pid_func[${p}]:-}"
          cfg="${pid_cfg[${p}]:-}"
          [[ -n "${func}" && ! -e "${stats_dir}/${func}.stats" ]] || continue
          tags=" ${MAC_OPS_MODULE_MOVE_TAGS[${cfg}]:-${cfg}} "
          mod_count=0; mod_bytes=0; mod_data=0
          while IFS=$'\t' read -r e_mod size data rest; do
            [[ "${tags}" == *" ${e_mod} "* ]] || continue
            [[ "${size}" =~ ^[0-9]+$ ]] || size=0
            [[ "${data}" == "1" ]] || data=0
            mod_count=$((mod_count + 1))
            mod_bytes=$((mod_bytes + size))
            mod_data=$((mod_data + data))
          done < <(mac_ops_trash_run_moves)
          (( mod_count > 0 )) || continue
          mac_ops_log_info "Module ${cfg} timed out after moving ${mod_count} item(s) (${mod_bytes} bytes) to the trash; counted from the run's move list"
          MAC_OPS_CLEANED_COUNT=$((MAC_OPS_CLEANED_COUNT + mod_count))
          MAC_OPS_CLEANED_BYTES=$((MAC_OPS_CLEANED_BYTES + mod_bytes))
          MAC_OPS_DATA_MOVED_COUNT=$((MAC_OPS_DATA_MOVED_COUNT + mod_data))
        done
      fi
    fi
  fi

  # Sum up from statistics files
  # shellcheck disable=SC1073,SC1036,SC1058,SC1072
  for stats_file in "${stats_dir}"/*.stats(N); do
    [[ ! -f "${stats_file}" ]] && continue
    mod_count=0; mod_bytes=0; mod_data=0
    read -r mod_count mod_bytes mod_data < "${stats_file}" 2>/dev/null || continue
    [[ "${mod_count}" =~ ^[0-9]+$ ]] || mod_count=0
    [[ "${mod_bytes}" =~ ^[0-9]+$ ]] || mod_bytes=0
    [[ "${mod_data}" =~ ^[0-9]+$ ]] || mod_data=0
    MAC_OPS_CLEANED_COUNT=$((MAC_OPS_CLEANED_COUNT + mod_count))
    MAC_OPS_CLEANED_BYTES=$((MAC_OPS_CLEANED_BYTES + mod_bytes))
    MAC_OPS_DATA_MOVED_COUNT=$((MAC_OPS_DATA_MOVED_COUNT + mod_data))
  done

  mac_ops_log_info "Starting sequential execution of process modules"
  for mod in "${MAC_OPS_PROCESS_MODULES[@]}"; do
    _mac_ops_module_selected "${mod}" || continue
    _mac_ops_module_call "${mod}"
  done
  return 0
}
