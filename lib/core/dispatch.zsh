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
# Is a module (CLI name) enabled? Logs exactly one line when it is not.
# Usage: mac_ops_module_selected <cli name>
# -----------------------------------------------------------------------------
mac_ops_module_selected() {
  local mod="$1"
  local cfg="${MAC_OPS_MODULE_CONFIG_NAME[${mod}]}"
  if mac_ops_module_enabled "${cfg}"; then
    return 0
  fi
  mac_ops_log_info "Module ${cfg} is disabled, skipped. To enable it set Modules.${cfg}.Enabled to true in ${MAC_OPS_CONFIG_FILE}, or MAC_OPS_MODULE_${(U)cfg//-/_}_ENABLED=true (run once: mac-ops run --module=${mod})"
  return 1
}

# -----------------------------------------------------------------------------
# A module function returned non-zero: one WARN naming the module and its
# exit status (counted with the run's warnings). The run goes on.
# Usage: _mac_ops_module_failed <config name> <exit status>
# -----------------------------------------------------------------------------
_mac_ops_module_failed() {
  mac_ops_log_warn "Module ${1} failed (exit status ${2}); the run continues with the other modules"
  return 0
}

# -----------------------------------------------------------------------------
# Run the selected modules.
# Usage: mac_ops_run_modules <target_module or ""> <stats_dir>
# With a target (--module=NAME) only that module runs, even when it is
# disabled in the configuration: an explicit request is honoured and logged.
# Without a target every enabled module runs. Updates MAC_OPS_CLEANED_COUNT,
# MAC_OPS_CLEANED_BYTES and MAC_OPS_DATA_MOVED_COUNT. Returns 1 for an
# unknown module. A module that returns non-zero is logged as a WARN
# (_mac_ops_module_failed) and does not change the return value: a failed
# module must not stop the other modules or the trash expiry that follows.
# Parallel modules run in subshells; each writes "<count> <bytes> <data moved>"
# to <stats_dir>/<function>.stats, summed here afterwards.
# -----------------------------------------------------------------------------
mac_ops_run_modules() {
  local target_module="$1"
  local stats_dir="$2"
  local mod func cfg rc mod_count mod_bytes mod_data stats_file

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
    rc=0
    ${func} || rc=$?
    (( rc == 0 )) || _mac_ops_module_failed "${cfg}" "${rc}"
    return 0
  fi

  local -a pids=()
  local -A pid_cfg=()
  local p=""
  mac_ops_log_info "Starting parallel execution of file cleanup modules (timeout: ${MAC_OPS_PARALLEL_TIMEOUT_SECONDS:-300}s per module)"
  for mod in "${MAC_OPS_FILE_MODULES[@]}"; do
    mac_ops_module_selected "${mod}" || continue
    func="${MAC_OPS_MODULE_MAP[${mod}]}"
    cfg="${MAC_OPS_MODULE_CONFIG_NAME[${mod}]}"
    (
      MAC_OPS_CLEANED_COUNT=0
      MAC_OPS_CLEANED_BYTES=0
      MAC_OPS_DATA_MOVED_COUNT=0
      # Logged here, in the subshell; the subshell still exits 0 so the
      # failure is not reported a second time as "timed out or failed"
      rc=0
      ${func} || rc=$?
      (( rc == 0 )) || _mac_ops_module_failed "${cfg}" "${rc}"
      # Record statistics to file
      print "${MAC_OPS_CLEANED_COUNT} ${MAC_OPS_CLEANED_BYTES} ${MAC_OPS_DATA_MOVED_COUNT}" > "${stats_dir}/${func}.stats"
    ) &
    pids+=($!)
    pid_cfg[$!]="${cfg}"
  done

  if [[ ${#pids[@]} -gt 0 ]]; then
    if ! mac_ops_parallel_wait_with_timeout "${MAC_OPS_PARALLEL_TIMEOUT_SECONDS:-300}" "${pids[@]}"; then
      for p in "${MAC_OPS_PARALLEL_TIMED_OUT_PIDS[@]}"; do
        MAC_OPS_TIMED_OUT_MODULES+=("${pid_cfg[${p}]:-unknown}")
      done
      if (( ${#MAC_OPS_TIMED_OUT_MODULES[@]} )); then
        mac_ops_log_warn "Some modules timed out or failed during parallel execution (timed out and stopped: ${(j:, :)MAC_OPS_TIMED_OUT_MODULES})"
      else
        mac_ops_log_warn "Some modules timed out or failed during parallel execution"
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
    mac_ops_module_selected "${mod}" || continue
    rc=0
    ${MAC_OPS_MODULE_MAP[${mod}]} || rc=$?
    (( rc == 0 )) || _mac_ops_module_failed "${MAC_OPS_MODULE_CONFIG_NAME[${mod}]}" "${rc}"
  done
  return 0
}
