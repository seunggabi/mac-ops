# =============================================================================
# mac-ops: Logging system
# Simultaneous file + stdout output, log level support, rotation
# =============================================================================

# Log file path
MAC_OPS_LOG_FILE="${MAC_OPS_LOG_DIR}/mac-ops.log"

# Log level constants
typeset -A MAC_OPS_LOG_LEVELS
# shellcheck disable=SC2190
MAC_OPS_LOG_LEVELS=(
  DEBUG 0
  INFO  1
  WARN  2
  ERROR 3
)

# Log rotation settings
MAC_OPS_LOG_MAX_SIZE=5242880   # 5MB
MAC_OPS_LOG_MAX_FILES=7        # Keep maximum 7 files

# Run event file (set by mac_ops_log_events_begin, "" = not counting): every
# ERROR and WARN logged by this process and its subshells (the parallel
# modules) appends one line "<LEVEL> <message>" here, so a run counts its own
# errors and warnings at the logging call instead of parsing the shared log.
typeset -g MAC_OPS_LOG_EVENTS_FILE=""

# -----------------------------------------------------------------------------
# Core log function
# Usage: mac_ops_log <LEVEL> <message>
# -----------------------------------------------------------------------------
mac_ops_log() {
  local level="${1}"
  local message="${2}"

  # Validate level
  if [[ -z "${MAC_OPS_LOG_LEVELS[${level}]+_}" ]]; then
    level="INFO"
  fi

  # DEBUG level only outputs in VERBOSE mode
  if [[ "${level}" == "DEBUG" && "${MAC_OPS_VERBOSE}" != "true" ]]; then
    return 0
  fi

  # Count this run's errors and warnings where they are logged (one line
  # each; O_APPEND keeps the lines of parallel subshells whole)
  if [[ -n "${MAC_OPS_LOG_EVENTS_FILE}" && ( "${level}" == "ERROR" || "${level}" == "WARN" ) ]]; then
    # Logging never fails: an event file that cannot be written (log
    # directory removed, file not writable) is dropped, and the counts are
    # then read from the log
    if ! { print -r -- "${level} ${message//$'\n'/ }" >> "${MAC_OPS_LOG_EVENTS_FILE}"; } 2>/dev/null; then
      command rm -f -- "${MAC_OPS_LOG_EVENTS_FILE}" 2>/dev/null || :
      MAC_OPS_LOG_EVENTS_FILE=""
    fi
  fi

  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  local formatted="[${timestamp}] [${level}] ${message}"

  # File output (if log directory exists)
  if [[ -d "${MAC_OPS_LOG_DIR}" ]]; then
    # If log file is newly created, set to be readable/writable only by owner
    if [[ ! -f "${MAC_OPS_LOG_FILE}" ]]; then
      touch "${MAC_OPS_LOG_FILE}" 2>/dev/null
      chmod 600 "${MAC_OPS_LOG_FILE}" 2>/dev/null
    fi
    print -- "${formatted}" >> "${MAC_OPS_LOG_FILE}" 2>/dev/null
  fi

  # stdout output (only when not in SCHEDULED mode)
  if [[ "${MAC_OPS_SCHEDULED}" != "true" ]]; then
    if [[ "${level}" == "ERROR" || "${level}" == "WARN" ]]; then
      print -- "${formatted}" >&2
    else
      print -- "${formatted}"
    fi
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Shortcut log functions
# -----------------------------------------------------------------------------
mac_ops_log_info() {
  mac_ops_log "INFO" "${1}"
}

mac_ops_log_warn() {
  mac_ops_log "WARN" "${1}"
}

mac_ops_log_error() {
  mac_ops_log "ERROR" "${1}"
}

mac_ops_log_debug() {
  mac_ops_log "DEBUG" "${1}"
}

# -----------------------------------------------------------------------------
# Number of lines in the log file (0 when absent). Result in REPLY.
# -----------------------------------------------------------------------------
mac_ops_log_line_count() {
  REPLY=0
  if [[ -f "${MAC_OPS_LOG_FILE}" ]]; then
    REPLY=$(wc -l < "${MAC_OPS_LOG_FILE}" 2>/dev/null | tr -d ' ') || REPLY=0
  fi
  [[ "${REPLY}" =~ ^[0-9]+$ ]] || REPLY=0
  return 0
}

# -----------------------------------------------------------------------------
# Count log lines of one level written after line <start>. Counted from the
# file so lines from parallel module subshells are included. If the file
# shrank (rotated) since <start>, the whole file is counted. Result in REPLY.
# Usage: mac_ops_log_count_since <start_line> <LEVEL>
# -----------------------------------------------------------------------------
mac_ops_log_count_since() {
  local start="${1:-0}" level="${2}"
  [[ "${start}" =~ ^[0-9]+$ ]] || start=0
  mac_ops_log_line_count
  (( REPLY < start )) && start=0
  REPLY=0
  [[ -f "${MAC_OPS_LOG_FILE}" ]] || return 0
  REPLY=$(tail -n +$((start + 1)) "${MAC_OPS_LOG_FILE}" 2>/dev/null | grep -c "^\[[^]]*\] \[${level}\] " || true)
  [[ "${REPLY}" =~ ^[0-9]+$ ]] || REPLY=0
  return 0
}

# -----------------------------------------------------------------------------
# Start counting ERROR/WARN at the logging call into <file> (created empty,
# owner-only). Returns 1 and does not count when the file cannot be created;
# callers then fall back to mac_ops_log_count_since.
# Usage: mac_ops_log_events_begin <file>
# -----------------------------------------------------------------------------
mac_ops_log_events_begin() {
  MAC_OPS_LOG_EVENTS_FILE=""
  [[ -n "${1}" ]] || return 1
  { : > "${1}"; } 2>/dev/null || return 1
  chmod 600 "${1}" 2>/dev/null
  MAC_OPS_LOG_EVENTS_FILE="${1}"
  return 0
}

# -----------------------------------------------------------------------------
# Remove event files left by runs that were killed (older than 7 days):
# regular files named .events.* directly in <dir> only.
# Usage: mac_ops_log_events_sweep <log dir>
# -----------------------------------------------------------------------------
mac_ops_log_events_sweep() {
  [[ -n "${1}" && -d "${1}" && ! -L "${1}" ]] || return 0
  command find "${1}" -maxdepth 1 -type f -name '.events.*' -mtime +7 -delete 2>/dev/null || :
  return 0
}

# Stop counting and remove the event file
mac_ops_log_events_end() {
  [[ -n "${MAC_OPS_LOG_EVENTS_FILE}" ]] && rm -f -- "${MAC_OPS_LOG_EVENTS_FILE}" 2>/dev/null
  MAC_OPS_LOG_EVENTS_FILE=""
  return 0
}

# -----------------------------------------------------------------------------
# Number of <LEVEL> (ERROR or WARN) lines logged since mac_ops_log_events_begin.
# Result in REPLY. Returns 1 (REPLY=0) when no event file is active.
# Usage: mac_ops_log_events_count <LEVEL>
# -----------------------------------------------------------------------------
mac_ops_log_events_count() {
  REPLY=0
  # A file that can no longer be written may have missed lines: not used
  [[ -n "${MAC_OPS_LOG_EVENTS_FILE}" && -f "${MAC_OPS_LOG_EVENTS_FILE}" && -w "${MAC_OPS_LOG_EVENTS_FILE}" ]] || return 1
  REPLY=$(grep -c "^${1} " "${MAC_OPS_LOG_EVENTS_FILE}" 2>/dev/null || true)
  [[ "${REPLY}" =~ ^[0-9]+$ ]] || REPLY=0
  return 0
}

# -----------------------------------------------------------------------------
# The distinct <LEVEL> messages logged since mac_ops_log_events_begin, sorted,
# one per line on stdout. Returns 1 when no event file is active.
# Usage: mac_ops_log_events_messages <LEVEL>
# -----------------------------------------------------------------------------
mac_ops_log_events_messages() {
  [[ -n "${MAC_OPS_LOG_EVENTS_FILE}" && -f "${MAC_OPS_LOG_EVENTS_FILE}" && -w "${MAC_OPS_LOG_EVENTS_FILE}" ]] || return 1
  sed -n "s/^${1} //p" "${MAC_OPS_LOG_EVENTS_FILE}" 2>/dev/null | LC_ALL=C sort -u
  return 0
}

# -----------------------------------------------------------------------------
# Log file rotation
# Execute when exceeds 5MB, keep maximum 7 files
# mac-ops.log -> mac-ops.log.1 -> ... -> mac-ops.log.7 (deleted)
# -----------------------------------------------------------------------------
mac_ops_log_rotate() {
  # Nothing to do if log file does not exist
  if [[ ! -f "${MAC_OPS_LOG_FILE}" ]]; then
    return 0
  fi

  # Check current log file size (bytes)
  local file_size
  file_size=$(stat -f%z "${MAC_OPS_LOG_FILE}" 2>/dev/null || echo 0)

  # No rotation needed if 5MB or less
  if [[ ${file_size} -le ${MAC_OPS_LOG_MAX_SIZE} ]]; then
    return 0
  fi

  # Delete oldest log (exceeding maximum retention)
  local i=${MAC_OPS_LOG_MAX_FILES}
  if [[ -f "${MAC_OPS_LOG_FILE}.${i}" ]]; then
    rm -f "${MAC_OPS_LOG_FILE}.${i}"
  fi

  # Increase existing log file numbers (in reverse order)
  i=$((MAC_OPS_LOG_MAX_FILES - 1))
  while [[ ${i} -ge 1 ]]; do
    if [[ -f "${MAC_OPS_LOG_FILE}.${i}" ]]; then
      mv "${MAC_OPS_LOG_FILE}.${i}" "${MAC_OPS_LOG_FILE}.$((i + 1))"
    fi
    i=$((i - 1))
  done

  # Move current log to .1
  mv "${MAC_OPS_LOG_FILE}" "${MAC_OPS_LOG_FILE}.1"

  # Create new log file (readable/writable only by owner)
  touch "${MAC_OPS_LOG_FILE}"
  chmod 600 "${MAC_OPS_LOG_FILE}"

  return 0
}
