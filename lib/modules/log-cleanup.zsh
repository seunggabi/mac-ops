# =============================================================================
# mac-ops: Log file cleanup module
# Move old log files under ~/Library/Logs to trash
# Targets .log, .crash, .diag, .spin, .hang extensions
# =============================================================================

# --- Default settings ---
MAC_OPS_LOG_CLEANUP_MAX_AGE_DAYS=${MAC_OPS_LOG_CLEANUP_MAX_AGE_DAYS:-7}
MAC_OPS_DIAG_REPORT_MAX_AGE_DAYS=${MAC_OPS_DIAG_REPORT_MAX_AGE_DAYS:-30}

# Diagnostic reports newer than this are never touched, whatever the setting:
# they are how a crash that follows a cleanup is detected.
MAC_OPS_DIAG_REPORT_MIN_AGE_DAYS=30

# --- Cleanup target extensions ---
MAC_OPS_LOG_EXTENSIONS=("log" "crash" "diag" "spin" "hang")

# -----------------------------------------------------------------------------
# Log cleanup main function
# Cleanup based on ~/Library/Logs (7 days), DiagnosticReports (30 days, never less)
# -----------------------------------------------------------------------------
mac_ops_log_cleanup() {
  local logs_dir="${HOME}/Library/Logs"
  local diag_dir="${HOME}/Library/Logs/DiagnosticReports"
  local diag_days="${MAC_OPS_DIAG_REPORT_MAX_AGE_DAYS}"

  mac_ops_log_info "Log cleanup started"

  # 1. ~/Library/Logs general log cleanup
  if [[ -d "${logs_dir}" ]]; then
    # DiagnosticReports is excluded here: it has its own, longer retention below
    mac_ops_log_debug "Protected, skipped (log-cleanup): ${diag_dir} (reason: excluded from the ${MAC_OPS_LOG_CLEANUP_MAX_AGE_DAYS}-day pass)"
    _mac_ops_log_clean_dir "${logs_dir}" "${MAC_OPS_LOG_CLEANUP_MAX_AGE_DAYS}" "log-expired" "${diag_dir}"
  else
    mac_ops_log_debug "Log directory does not exist: ${logs_dir}"
  fi

  # 2. DiagnosticReports cleanup (longer retention period applied)
  if [[ ! "${diag_days}" =~ ^[0-9]+$ || ${diag_days} -lt ${MAC_OPS_DIAG_REPORT_MIN_AGE_DAYS} ]]; then
    mac_ops_log_debug "Diagnostic report threshold raised to ${MAC_OPS_DIAG_REPORT_MIN_AGE_DAYS} days (configured: ${diag_days})"
    diag_days="${MAC_OPS_DIAG_REPORT_MIN_AGE_DAYS}"
  fi
  if [[ -d "${diag_dir}" ]]; then
    _mac_ops_log_clean_dir "${diag_dir}" "${diag_days}" "diagnostic-report-expired"
  else
    mac_ops_log_debug "Diagnostic report directory does not exist: ${diag_dir}"
  fi

  mac_ops_log_info "Log cleanup completed"
  return 0
}

# -----------------------------------------------------------------------------
# Internal: Set _MAC_OPS_LOG_OWNER_REASON to why the app owning a log item may
# still be writing to it (empty = not protected). Runs in the caller's shell
# (no command substitution), so the running-app list is built once per run. The owner is named by the item directly below the
# scanned directory: a folder (~/Library/Logs/<App>/...) or a file, whose
# name is also tried up to its first "." and up to its first "_"
# ("Safari_2026-01-01-120000_host.crash" -> "Safari"). Matching is the
# shared running-app check (bundle ID, vendor or app name). When the
# running-app list cannot be built every item is protected.
# Usage: _mac_ops_log_owner_reason <top-level name> <file|dir>
# -----------------------------------------------------------------------------
_mac_ops_log_owner_reason() {
  local top_name="${1}" kind="${2}" candidate="" rc=0
  local -a candidates=("${top_name}")

  _MAC_OPS_LOG_OWNER_REASON=""

  if [[ "${kind}" == "file" ]]; then
    candidates+=("${top_name%%.*}" "${top_name%%_*}")
  fi
  for candidate in "${candidates[@]}"; do
    [[ -z "${candidate}" ]] && continue
    rc=0
    _mac_ops_fc_app_running "${candidate}" || rc=$?
    if [[ ${rc} -eq 0 ]]; then
      _MAC_OPS_LOG_OWNER_REASON="owning app is running: ${candidate}"
      return 0
    elif [[ ${rc} -ne 1 ]]; then
      _MAC_OPS_LOG_OWNER_REASON="running-app list unavailable"
      return 0
    fi
  done
  return 0
}

# -----------------------------------------------------------------------------
# Internal: Cleanup old files with target extensions in directory
# Usage: _mac_ops_log_clean_dir <directory> <max_days> <reason> [excluded_subdirectory]
# -----------------------------------------------------------------------------
_mac_ops_log_clean_dir() {
  local target_dir="${1}"
  local max_age_days="${2}"
  local reason="${3}"
  local exclude_dir="${4:-}"
  local now_epoch
  # Age rule 1 of the three in tmp-cleanup.zsh ("Age checks"): exactly N days
  local threshold_seconds=$((max_age_days * 86400))
  local find_args=()
  local first=true
  local count=0
  local file_list
  local mtime
  local age_seconds
  local file_size
  local rel="" top_name="" top_kind="" owner_reason=""
  local -A owner_reasons=()

  now_epoch=$(date +%s)

  mac_ops_log_info "${target_dir} log cleanup (threshold: ${max_age_days} days or older)"

  # Search target extension files with find command
  # Match target extensions by connecting -name conditions with OR
  first=true
  for ext in "${MAC_OPS_LOG_EXTENSIONS[@]}"; do
    if [[ "${first}" == "true" ]]; then
      find_args+=("-name" "*.${ext}")
      first=false
    else
      find_args+=("-o" "-name" "*.${ext}")
    fi
  done

  count=0

  # Search target files with find (an empty result, also on failure, moves nothing)
  if [[ -n "${exclude_dir}" ]]; then
    file_list=$(find "${target_dir}" -maxdepth 5 -path "${exclude_dir}" -prune -o \
      -type f \( "${find_args[@]}" \) -print 2>/dev/null)
  else
    file_list=$(find "${target_dir}" -maxdepth 5 -type f \( "${find_args[@]}" \) 2>/dev/null)
  fi

  if [[ -z "${file_list}" ]]; then
    mac_ops_log_debug "${target_dir}: No cleanup targets"
    return 0
  fi

  while IFS= read -r file_path; do
    [[ -z "${file_path}" ]] && continue

    # Check file modification time
    mtime=$(stat -f%m "${file_path}" 2>/dev/null)
    if [[ -z "${mtime}" || ! "${mtime}" =~ ^[0-9]+$ ]]; then
      mac_ops_log_debug "Failed to retrieve modification time: ${file_path}"
      continue
    fi

    # Calculate elapsed time
    age_seconds=$((now_epoch - mtime))
    if [[ ${age_seconds} -lt ${threshold_seconds} ]]; then
      continue
    fi

    # The app owning the log folder (or file) is running: it may still write
    # to it. Checked once per top-level item.
    rel="${file_path#${target_dir%/}/}"
    top_name="${rel%%/*}"
    top_kind="dir"
    [[ "${rel}" == "${top_name}" ]] && top_kind="file"
    if [[ -z "${owner_reasons[${top_name}]+set}" ]]; then
      _mac_ops_log_owner_reason "${top_name}" "${top_kind}"
      owner_reasons[${top_name}]="${_MAC_OPS_LOG_OWNER_REASON}"
    fi
    owner_reason="${owner_reasons[${top_name}]}"
    if [[ -n "${owner_reason}" ]]; then
      mac_ops_log_debug "Protected, skipped (log-cleanup): ${file_path} (reason: ${owner_reason})"
      continue
    fi

    # Security software, socket/FIFO, still open in a running app
    if ! _mac_ops_fc_guard "${file_path}" "log-cleanup"; then
      continue
    fi

    # Safety check
    if ! mac_ops_is_path_safe "${file_path}"; then
      continue
    fi

    # Size guard check
    if ! mac_ops_check_size_guard "${file_path}"; then
      continue
    fi

    # User ignore rules: path pattern
    if mac_ops_ignore_check_path "${file_path}"; then
      mac_ops_log_debug "User ignore (path): ${file_path}"
      continue
    fi

    # Record file size
    file_size=$(mac_ops_get_dir_size "${file_path}")

    # Move to trash
    if mac_ops_trash_move "${file_path}" "${reason}" "log-cleanup"; then
      MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
      MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + file_size))
      count=$((count + 1))
    fi
  done <<< "${file_list}"

  mac_ops_log_info "${target_dir}: ${count} log files cleaned"
  return 0
}
