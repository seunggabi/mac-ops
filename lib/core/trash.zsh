# =============================================================================
# mac-ops: Trash management
# Safe file movement, JSON index metadata, expire/restore/list features
# =============================================================================

# JSON line helpers and ISO 8601 times, found next to this file (this file
# is also sourced on its own, without MAC_OPS_ROOT). $0 is this file while it
# is sourced (FUNCTION_ARGZERO, on by default; not under POSIX_ARGZERO).
# Not prompt expansion (%x): in the C locale launchd gives the hourly job it
# rewrites non-ASCII bytes of the path and the source fails.
source "${0:A:h:h}/utils/json.zsh"
# mac_ops_format_bytes: trash sizes use the same text as every other size
source "${0:A:h:h}/utils/format.zsh"

# Index file location (centralized JSON metadata)
MAC_OPS_INDEX_FILE="${MAC_OPS_TRASH_DIR}/.index.json"

# Global associative arrays for in-memory index
typeset -gA _MAC_OPS_IDX_ORIG
typeset -gA _MAC_OPS_IDX_TRASH
typeset -gA _MAC_OPS_IDX_REASON
typeset -gA _MAC_OPS_IDX_MODULE
typeset -gA _MAC_OPS_IDX_TIME
typeset -gA _MAC_OPS_IDX_SIZE
typeset -gA _MAC_OPS_IDX_EXPIRE
typeset -gA _MAC_OPS_IDX_SOURCE
typeset -gA _MAC_OPS_IDX_ORIGTIME
# Run that moved the entry (optional field; older records have none)
typeset -gA _MAC_OPS_IDX_RUNID
# Time of the last refused restore (optional field "restore_refused"; set when
# a restore was refused because the original location exists again). Display
# only: the refusal extends expire_after itself, so an index rewritten by a
# version that drops this field keeps the extended expiry.
typeset -gA _MAC_OPS_IDX_REFUSED
# Time a version-change purge pass postponed this record (optional field
# "version_postponed"). A record carrying it is never postponed for a version
# change again. The postponement itself is written into expire_after, so an
# index rewritten by a version that drops this field keeps the postponed
# expiry; losing the field only allows one more postponement, never an
# earlier purge.
typeset -gA _MAC_OPS_IDX_VPOSTPONED
# Time a long-gap purge pass postponed this record (optional field
# "gap_postponed", see _mac_ops_trash_gap_check_locked). Same rules as
# "version_postponed": at most one such postponement per record, written into
# expire_after, so losing the field never makes a record purge earlier.
typeset -gA _MAC_OPS_IDX_GPOSTPONED
typeset -ga _MAC_OPS_IDX_KEYS
# Quarantined records: their trash path is not a canonical path strictly
# inside the trash (a damaged or forged index). Kept in the field arrays and
# written back unchanged, but never in _MAC_OPS_IDX_KEYS, so nothing ever
# purges, restores, lists or reconciles them.
typeset -ga _MAC_OPS_IDX_QKEYS
# Quarantined keys already warned about in this process (one WARN each)
typeset -gA _MAC_OPS_IDX_QWARNED
# Quarantined keys already warned about by an earlier process: one key per
# line in ${MAC_OPS_HOME}/.trash-quarantine.state (outside the trash). Written
# only by a locked, real index load, and only when the set of quarantined
# keys changed; removed when nothing is quarantined. Missing or unreadable:
# every process warns again (the behaviour before the file existed).

# Upper bound of a trash retention period (one year). A record that expires
# later than this from now is re-stamped (see mac_ops_trash_expire).
typeset -gi MAC_OPS_TRASH_MAX_RETENTION_HOURS=8760

# Index lock file (fcntl lock via "zsystem flock"; the file itself is never
# removed). The kernel releases the lock when its owner exits, so a lock can
# neither go stale nor be taken away from a live owner.
MAC_OPS_INDEX_LOCK_FILE="${MAC_OPS_TRASH_DIR}/.index.flock"

# Lock directory used by earlier versions (ignored, kept out of reconcile)
MAC_OPS_INDEX_LOCK_DIR="${MAC_OPS_TRASH_DIR}/.index.lock"

# Staging area for verified copies (never scanned by reconcile)
MAC_OPS_TRASH_STAGING_DIR="${MAC_OPS_TRASH_DIR}/.staging"

# Processed leftover temp index files are kept here (never deleted)
MAC_OPS_TRASH_RECOVERY_DIR="${MAC_OPS_TRASH_DIR}/.index-recovery"

# Seconds to wait for the index lock before giving up (the caller then fails
# safe: nothing is moved or rewritten without the lock)
MAC_OPS_INDEX_LOCK_TIMEOUT_SECONDS=${MAC_OPS_INDEX_LOCK_TIMEOUT_SECONDS:-120}

# Re-entrancy depth of the index lock, the PID that holds it and its fd
typeset -gi _MAC_OPS_INDEX_LOCK_DEPTH=0
typeset -g _MAC_OPS_INDEX_LOCK_PID=""
typeset -g _MAC_OPS_INDEX_LOCK_FD=""

# Keys added by reconcile/recovery in the current pass (never purged in it)
typeset -gA _MAC_OPS_RECONCILED_KEYS

# In-memory open-file list (dry-run only: nothing is written to disk)
typeset -g _MAC_OPS_OPEN_FILES_MEM=""
typeset -g _MAC_OPS_OPEN_FILES_MEM_TIME=0
# Why the last _mac_ops_open_files_list call produced no list (for messages)
typeset -g _MAC_OPS_OPEN_FILES_ERR=""

# Settings/app-data areas under ${HOME}: every move from one of them is
# logged at WARN with module and reason and counted separately
typeset -ga MAC_OPS_DATA_AREAS
MAC_OPS_DATA_AREAS=(
  "Library/Application Support"
  "Library/Preferences"
  "Library/Containers"
  "Library/HTTPStorages"
  "Library/WebKit"
  "Library/Group Containers"
)

# Data-area items moved (or, in dry-run, that would be moved) in this run
typeset -gi MAC_OPS_DATA_MOVED_COUNT=0

# zsh/system: real PID of a subshell ($$ stays the parent PID in subshells)
#             and "zsystem flock"
# zsh/files:  zf_mv is a plain rename(2) and never falls back to copy + delete
zmodload zsh/system 2>/dev/null || true
zmodload -F zsh/files b:zf_mv 2>/dev/null || true

# =============================================================================
# Index path validation (fork-free: runs on every index load, under the lock)
# =============================================================================

# -----------------------------------------------------------------------------
# May the index act on this trash path? Returns 0 only for an absolute,
# canonical path (${p:a} == p: no ".", "..", "//" or trailing "/") strictly
# inside MAC_OPS_TRASH_DIR that is not one of the trash's bookkeeping files.
# Lexical only; _mac_ops_trash_path_physical_ok checks symlinks before use.
# Usage: _mac_ops_trash_path_valid <trash_path>
# -----------------------------------------------------------------------------
_mac_ops_trash_path_valid() {
  local p="${1}"
  [[ -n "${p}" && -n "${MAC_OPS_TRASH_DIR}" && "${p}" == /* ]] || return 1
  local trash="${MAC_OPS_TRASH_DIR:a}"
  [[ "${trash}" != "/" && "${p:a}" == "${p}" && "${p}" == "${trash}/"?* ]] || return 1
  local rel="${p#"${trash}/"}"
  # Lowercased: on case-insensitive APFS ".INDEX.JSON" or ".Staging" name
  # the real bookkeeping files
  local first="${rel%%/*}"
  case "${first:l}" in
    .index.json*|.index.lock*|.index.flock|.index-recovery|.staging) return 1 ;;
  esac
  return 0
}

# -----------------------------------------------------------------------------
# Does the parent directory of a (valid) trash path physically resolve inside
# the trash? A symbolic link inside the trash (a trashed link, or one planted
# there) must never redirect a purge or a restore to a path outside it.
# Checked right before the rm -rf of a purge and the mv of a restore.
# Usage: _mac_ops_trash_path_physical_ok <trash_path>
# -----------------------------------------------------------------------------
_mac_ops_trash_path_physical_ok() {
  local p="${1}"
  _mac_ops_trash_path_valid "${p}" || return 1
  local trash="${MAC_OPS_TRASH_DIR:a}"
  local parent="${p:h}"
  local real_trash="${trash:A}"
  [[ -n "${real_trash}" && "${parent:A}" == "${real_trash}${parent#"${trash}"}" ]]
}

# -----------------------------------------------------------------------------
# Path of the quarantine marker in REPLY; 1 when MAC_OPS_HOME is not absolute.
# -----------------------------------------------------------------------------
_mac_ops_index_quarantine_file() {
  REPLY=""
  [[ -n "${MAC_OPS_HOME}" && "${MAC_OPS_HOME}" == /* ]] || return 1
  REPLY="${MAC_OPS_HOME}/.trash-quarantine.state"
  return 0
}

# -----------------------------------------------------------------------------
# Move every loaded record whose trash path fails _mac_ops_trash_path_valid
# from _MAC_OPS_IDX_KEYS to _MAC_OPS_IDX_QKEYS. WARN once per key: not again
# in this process, and not when an earlier process already warned (the
# quarantine marker lists the key). With "persist" (a locked, real index
# load) the marker is brought up to date: rewritten when the set of
# quarantined keys changed, removed when it is empty. A marker that cannot
# be written only means the next process warns again.
# Called after every index load (JSON file and legacy .plist metadata).
# Usage: _mac_ops_index_quarantine_invalid [persist]
# -----------------------------------------------------------------------------
_mac_ops_index_quarantine_invalid() {
  # The quarantine step leaves the caller's REPLY alone (an empty index
  # load never changed it; lookups rely on that)
  local REPLY=""
  local key tp qfile="" line
  local -a keep
  local -A warned_before
  keep=()
  if _mac_ops_index_quarantine_file; then
    qfile="${REPLY}"
    if [[ -f "${qfile}" && -r "${qfile}" ]]; then
      while IFS= read -r line || [[ -n "${line}" ]]; do
        [[ -n "${line}" ]] && warned_before[${line}]=1
      done < "${qfile}" 2>/dev/null
    fi
  fi
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    if _mac_ops_trash_path_valid "${tp}"; then
      keep+=("${key}")
      continue
    fi
    (( ${_MAC_OPS_IDX_QKEYS[(Ie)${key}]} )) || _MAC_OPS_IDX_QKEYS+=("${key}")
    if [[ -z "${_MAC_OPS_IDX_QWARNED[${key}]+_}" && -z "${warned_before[${key}]+_}" ]]; then
      mac_ops_log_warn "Trash index record ${key} ignored: its trash path is not inside ${MAC_OPS_TRASH_DIR} (${tp:-<empty>}); it is never purged or restored. Check or remove it by hand: ${MAC_OPS_INDEX_FILE} (warned once; 'mac-ops status' counts ignored records)"
    fi
    _MAC_OPS_IDX_QWARNED[${key}]=1
  done
  _MAC_OPS_IDX_KEYS=("${keep[@]}")

  [[ "${1:-}" == "persist" && -n "${qfile}" ]] || return 0
  _mac_ops_is_dry_run && return 0
  # Same set as recorded: nothing to write
  local -i same=1
  (( ${#warned_before} == ${#_MAC_OPS_IDX_QKEYS} )) || same=0
  for key in "${_MAC_OPS_IDX_QKEYS[@]}"; do
    [[ -n "${warned_before[${key}]+_}" ]] || same=0
  done
  (( same )) && return 0
  if (( ${#_MAC_OPS_IDX_QKEYS} == 0 )); then
    [[ -f "${qfile}" && ! -L "${qfile}" ]] && rm -f -- "${qfile}" 2>/dev/null
    return 0
  fi
  # Only a regular file is replaced (mv onto a directory would nest it)
  if [[ -L "${qfile}" ]] || [[ -e "${qfile}" && ! -f "${qfile}" ]]; then
    return 0
  fi
  local tmp=""
  tmp=$(mktemp "${qfile}.XXXXXX" 2>/dev/null) || return 0
  if print -rl -- "${_MAC_OPS_IDX_QKEYS[@]}" > "${tmp}" 2>/dev/null && mv -f -- "${tmp}" "${qfile}" 2>/dev/null; then
    return 0
  fi
  rm -f -- "${tmp}" 2>/dev/null
  return 0
}

# -----------------------------------------------------------------------------
# May an item be restored to this original path? Absolute and canonical (no
# ".", ".." or "//" component), not "/", not the tool's own home or a
# companion tool's directory (self-protection, which covers the trash), and
# not a protected system or user path (MAC_OPS_WHITELIST). ~/Library/Preferences
# itself is protected but the plist files inside it may be restored
# (orphan-app moves them). Both the path and its symlink-resolved form are
# checked. Fails closed when safety.zsh is not loaded. Reason in REPLY.
# Usage: _mac_ops_trash_restore_target_ok <original_path>
# -----------------------------------------------------------------------------
_mac_ops_trash_restore_target_ok() {
  local p="${1}" cand rule
  REPLY=""
  if [[ -z "${p}" || "${p}" != /* || "${p:a}" != "${p}" ]]; then
    REPLY="not an absolute path without . or .. components"
    return 1
  fi
  if [[ "${p}" == "/" ]]; then
    REPLY="root directory"
    return 1
  fi
  if (( ! ${+functions[_mac_ops_is_self_protected]} )); then
    REPLY="self-protection check unavailable (lib/core/safety.zsh not loaded)"
    return 1
  fi
  if _mac_ops_is_self_protected "${p}"; then
    REPLY="self-protection rule ${REPLY}"
    return 1
  fi
  # Compared lowercased: the default APFS volume is case-insensitive, so
  # ~/DOCUMENTS/x is ~/Documents/x
  local lp="${p:l}" own lrule resolved="${p:A}"
  for own in "${MAC_OPS_TRASH_DIR:a}" "${MAC_OPS_HOME:a}"; do
    [[ -n "${own}" && "${own}" != "/" ]] || continue
    if [[ "${lp}" == "${own:l}" || "${lp}" == "${own:l}/"* ]]; then
      REPLY="inside the mac-ops home or trash (${own})"
      return 1
    fi
  done
  for cand in "${lp}" "${resolved:l}"; do
    for rule in "${MAC_OPS_WHITELIST[@]}"; do
      [[ -n "${rule}" ]] || continue
      lrule="${rule:l}"
      if [[ "${lrule}" == "${HOME:l}/library/preferences" ]]; then
        [[ "${cand}" == "${lrule}" ]] || continue
      elif [[ "${cand}" != "${lrule}" && "${cand}" != "${lrule}/"* ]]; then
        continue
      fi
      REPLY="protected path rule ${rule}"
      return 1
    done
  done
  return 0
}

# =============================================================================
# JSON index helper functions
# =============================================================================

# -----------------------------------------------------------------------------
# PID of the current (sub)shell. Result in REPLY.
# -----------------------------------------------------------------------------
_mac_ops_self_pid() {
  REPLY="${sysparams[pid]:-$$}"
  return 0
}

# -----------------------------------------------------------------------------
# Return 0 in dry-run mode (nothing on disk may change)
# -----------------------------------------------------------------------------
_mac_ops_is_dry_run() {
  [[ "${MAC_OPS_DRY_RUN}" == "true" ]]
}

# -----------------------------------------------------------------------------
# Acquire the index lock
# Usage: if ! _mac_ops_index_lock; then <fail safe>; fi
# Returns 1 on timeout. Callers must NOT touch the index or move files into
# the trash without the lock: unlocked read-modify-write cycles of parallel
# modules overwrite each other and silently drop entries.
#
# The lock is an fcntl lock on MAC_OPS_INDEX_LOCK_FILE ("zsystem flock").
# It belongs to the process: a forked subshell does not hold its parent's
# lock (it inherits the depth counter, so the holder PID is checked too) and
# the kernel drops it when the owner exits. There is no stale-lock takeover,
# so two processes can never both hold it.
# The lock file is never opened or closed elsewhere while the lock is held
# (closing any descriptor of the file would release an fcntl lock).
#
# Dry-run: no lock is taken and no lock file is created (dry-run only reads;
# index writes are atomic renames, so a read never sees a partial index).
# -----------------------------------------------------------------------------
_mac_ops_index_lock() {
  _mac_ops_self_pid
  local self_pid="${REPLY}"

  if [[ ${_MAC_OPS_INDEX_LOCK_DEPTH} -gt 0 ]]; then
    if [[ "${_MAC_OPS_INDEX_LOCK_PID}" == "${self_pid}" ]]; then
      _MAC_OPS_INDEX_LOCK_DEPTH=$((_MAC_OPS_INDEX_LOCK_DEPTH + 1))
      return 0
    fi
    # Counter inherited through fork: this process does not hold the lock
    _MAC_OPS_INDEX_LOCK_DEPTH=0
    _MAC_OPS_INDEX_LOCK_PID=""
    _MAC_OPS_INDEX_LOCK_FD=""
  fi

  if _mac_ops_is_dry_run; then
    _MAC_OPS_INDEX_LOCK_DEPTH=1
    _MAC_OPS_INDEX_LOCK_PID="${self_pid}"
    _MAC_OPS_INDEX_LOCK_FD=""
    return 0
  fi

  if ! zsystem supports flock 2>/dev/null; then
    mac_ops_log_error "Index lock unavailable: zsh/system 'zsystem flock' is not supported by this zsh"
    return 1
  fi

  if ! mkdir -p "${MAC_OPS_TRASH_DIR}" 2>/dev/null; then
    mac_ops_log_error "Index lock unavailable: cannot create ${MAC_OPS_TRASH_DIR}"
    return 1
  fi
  if [[ ! -f "${MAC_OPS_INDEX_LOCK_FILE}" ]] && ! { : >> "${MAC_OPS_INDEX_LOCK_FILE}"; } 2>/dev/null; then
    mac_ops_log_error "Index lock unavailable: cannot create ${MAC_OPS_INDEX_LOCK_FILE}"
    return 1
  fi

  local lock_fd=""
  if ! zsystem flock -t "${MAC_OPS_INDEX_LOCK_TIMEOUT_SECONDS}" -i 0.1 -f lock_fd "${MAC_OPS_INDEX_LOCK_FILE}" 2>/dev/null; then
    mac_ops_log_error "Index lock timeout after ${MAC_OPS_INDEX_LOCK_TIMEOUT_SECONDS}s: ${MAC_OPS_INDEX_LOCK_FILE}"
    return 1
  fi

  _MAC_OPS_INDEX_LOCK_FD="${lock_fd}"
  _MAC_OPS_INDEX_LOCK_PID="${self_pid}"
  _MAC_OPS_INDEX_LOCK_DEPTH=1
  return 0
}

# -----------------------------------------------------------------------------
# Release the index lock
# Only releases a lock this process actually holds.
# Usage: _mac_ops_index_unlock
# -----------------------------------------------------------------------------
_mac_ops_index_unlock() {
  if [[ ${_MAC_OPS_INDEX_LOCK_DEPTH} -le 0 ]]; then
    return 0
  fi

  _mac_ops_self_pid
  if [[ "${_MAC_OPS_INDEX_LOCK_PID}" != "${REPLY}" ]]; then
    # Inherited counter of a parent process: nothing to release here
    _MAC_OPS_INDEX_LOCK_DEPTH=0
    _MAC_OPS_INDEX_LOCK_PID=""
    _MAC_OPS_INDEX_LOCK_FD=""
    return 0
  fi

  _MAC_OPS_INDEX_LOCK_DEPTH=$((_MAC_OPS_INDEX_LOCK_DEPTH - 1))
  if [[ ${_MAC_OPS_INDEX_LOCK_DEPTH} -gt 0 ]]; then
    return 0
  fi

  if [[ "${_MAC_OPS_INDEX_LOCK_FD}" =~ ^[0-9]+$ ]]; then
    zsystem flock -u "${_MAC_OPS_INDEX_LOCK_FD}" 2>/dev/null || true
  fi
  _MAC_OPS_INDEX_LOCK_FD=""
  _MAC_OPS_INDEX_LOCK_PID=""
  return 0
}

# =============================================================================
# Run tagging (restore --run, run manifest)
# =============================================================================

# Run ID written into every index record added between mac_ops_trash_run_begin
# and mac_ops_trash_run_end (a move after the end belongs to no run: the
# manifest does not list it, so restore --run must not restore it). Both are
# reset when this file is sourced: a value inherited from the environment
# never tags a move or names the move list.
typeset -g _MAC_OPS_TRASH_RUN_ID=""
# Per-run move list (one line per move, see _mac_ops_trash_note_run_move);
# "" outside a run and in dry-run
typeset -g _MAC_OPS_RUN_MOVES_FILE=""

# -----------------------------------------------------------------------------
# Public: start tagging a run. Index records added from now on carry the run
# ID; outside dry-run the run's move list is created
# (${MAC_OPS_HOME}/.tmp/run_<run-id>.moves). When it cannot be created a WARN
# is logged and the run's moves are not listed.
# Usage: mac_ops_trash_run_begin <run-id>
# -----------------------------------------------------------------------------
mac_ops_trash_run_begin() {
  _MAC_OPS_TRASH_RUN_ID="${1}"

  # Dry-run: no move list
  _MAC_OPS_RUN_MOVES_FILE=""
  if [[ "${MAC_OPS_DRY_RUN}" != "true" ]]; then
    local moves="${MAC_OPS_HOME}/.tmp/run_${1}.moves"
    if mkdir -p "${moves:h}" 2>/dev/null && : > "${moves}" 2>/dev/null; then
      _MAC_OPS_RUN_MOVES_FILE="${moves}"
    else
      mac_ops_log_warn "Cannot create the run move list, the manifest lists no moves: ${moves}"
    fi
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Public: print the moves of the current run, one line per completed move:
# module, size_bytes, data (0/1), original path, trash path, reason;
# tab-separated, every text field JSON-escaped (one valid JSON string, no
# raw tab or newline). Prints nothing when the run has no move list.
# Usage: mac_ops_trash_run_moves
# -----------------------------------------------------------------------------
mac_ops_trash_run_moves() {
  [[ -n "${_MAC_OPS_RUN_MOVES_FILE}" && -f "${_MAC_OPS_RUN_MOVES_FILE}" ]] || return 0
  local line
  while IFS= read -r line; do
    print -r -- "${line}"
  done < "${_MAC_OPS_RUN_MOVES_FILE}"
  return 0
}

# -----------------------------------------------------------------------------
# Public: drop the current run's move list (written into the manifest or
# not) and stop tagging: records added after this carry no run ID.
# Usage: mac_ops_trash_run_end
# -----------------------------------------------------------------------------
mac_ops_trash_run_end() {
  _MAC_OPS_TRASH_RUN_ID=""
  # Guard: only the expected move list pattern is removed
  if [[ -n "${_MAC_OPS_RUN_MOVES_FILE}" && "${_MAC_OPS_RUN_MOVES_FILE}" == *"/run_"*".moves" ]]; then
    rm -f "${_MAC_OPS_RUN_MOVES_FILE}" 2>/dev/null
  fi
  _MAC_OPS_RUN_MOVES_FILE=""
  return 0
}

# -----------------------------------------------------------------------------
# Is the run still active? Its move list exists only between
# mac_ops_trash_run_begin and the parent's mac_ops_trash_run_end. A module
# subshell that outlives an aborted parent keeps its own copy of the run ID
# and of the list path; once the parent removed the list, its moves are not
# tagged and not listed (the manifest does not list them, so restore --run
# must not restore them; they stay restorable by path). No list (dry-run, or
# it could not be created) also means untagged: the manifest lists nothing.
# Returns 0 when active.
# -----------------------------------------------------------------------------
_mac_ops_trash_run_active() {
  [[ -n "${_MAC_OPS_TRASH_RUN_ID:-}" && -n "${_MAC_OPS_RUN_MOVES_FILE:-}" \
    && -f "${_MAC_OPS_RUN_MOVES_FILE}" ]]
}

# -----------------------------------------------------------------------------
# Record a completed move in the current run's move list (one line per move,
# appended under the index lock, so parallel modules never interleave).
# Fields (tab-separated, JSON-escaped): module, size, data (0/1), original
# path, trash path, reason. No-op outside a run and in dry-run.
# Usage: _mac_ops_trash_note_run_move <orig> <trash> <reason> <module> <size> <data true|false>
# -----------------------------------------------------------------------------
_mac_ops_trash_note_run_move() {
  [[ -n "${_MAC_OPS_RUN_MOVES_FILE:-}" ]] || return 0
  _mac_ops_is_dry_run && return 0
  local e_orig e_trash e_reason e_module data=0
  [[ "${6}" == "true" ]] && data=1
  _mac_ops_json_escape_line "${1}"; e_orig="${REPLY}"
  _mac_ops_json_escape_line "${2}"; e_trash="${REPLY}"
  _mac_ops_json_escape_line "${3}"; e_reason="${REPLY}"
  _mac_ops_json_escape_line "${4}"; e_module="${REPLY}"
  if ! _mac_ops_index_lock; then
    mac_ops_log_warn "Move not recorded in the run manifest (index lock unavailable): ${1}"
    return 0
  fi
  # The run ended meanwhile (list removed): never re-create it
  if _mac_ops_trash_run_active; then
    print -r -- "${e_module}"$'\t'"${5:-0}"$'\t'"${data}"$'\t'"${e_orig}"$'\t'"${e_trash}"$'\t'"${e_reason}" \
      >> "${_MAC_OPS_RUN_MOVES_FILE}" 2>/dev/null \
      || mac_ops_log_warn "Move not recorded in the run manifest: ${1}"
  fi
  _mac_ops_index_unlock
  return 0
}

# -----------------------------------------------------------------------------
# Parse an index file and append its entries to the global arrays
# Usage: _mac_ops_index_parse_file <index_file>
# -----------------------------------------------------------------------------
_mac_ops_index_parse_file() {
  local index_file="${1}"
  [[ -f "${index_file}" ]] || return 0

  # Parse the JSON line by line (format is controlled by us)
  local current_key=""
  local in_entries=false
  local line
  local trimmed

  while IFS= read -r line || [[ -n "${line}" ]]; do
    # Strip leading whitespace
    trimmed="${line#"${line%%[! ]*}"}"

    # Detect "entries" block start
    if [[ "${trimmed}" == '"entries":'* ]]; then
      in_entries=true
      continue
    fi

    if [[ "${in_entries}" != true ]]; then
      continue
    fi

    # Detect entry key: "hashvalue": {
    if [[ -z "${current_key}" && "${trimmed}" == '"'*'": {' ]]; then
      current_key="${trimmed#\"}"
      current_key="${current_key%%\"*}"
      _MAC_OPS_IDX_KEYS+=("${current_key}")
      continue
    fi

    # Inside an entry, parse fields
    if [[ -n "${current_key}" ]]; then
      case "${trimmed}" in
        '"original_path":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_ORIG[${current_key}]="${REPLY}"
          ;;
        '"trash_path":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_TRASH[${current_key}]="${REPLY}"
          ;;
        '"reason":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_REASON[${current_key}]="${REPLY}"
          ;;
        '"module":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_MODULE[${current_key}]="${REPLY}"
          ;;
        '"timestamp":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_TIME[${current_key}]="${REPLY}"
          ;;
        '"size_bytes":'*)
          _mac_ops_json_extract_number "${trimmed}"
          _MAC_OPS_IDX_SIZE[${current_key}]="${REPLY}"
          ;;
        '"expire_after":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_EXPIRE[${current_key}]="${REPLY}"
          ;;
        '"source":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_SOURCE[${current_key}]="${REPLY}"
          ;;
        '"original_time":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_ORIGTIME[${current_key}]="${REPLY}"
          ;;
        '"run_id":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_RUNID[${current_key}]="${REPLY}"
          ;;
        '"restore_refused":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_REFUSED[${current_key}]="${REPLY}"
          ;;
        '"version_postponed":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_VPOSTPONED[${current_key}]="${REPLY}"
          ;;
        '"gap_postponed":'*)
          _mac_ops_json_extract_string "${trimmed}"
          _MAC_OPS_IDX_GPOSTPONED[${current_key}]="${REPLY}"
          ;;
        '}'*) # matches both '}' and '},'
          current_key=""
          ;;
      esac
    fi
  done < "${index_file}"

  return 0
}

# -----------------------------------------------------------------------------
# Clear the in-memory index
# -----------------------------------------------------------------------------
_mac_ops_index_reset() {
  _MAC_OPS_IDX_KEYS=()
  _MAC_OPS_IDX_QKEYS=()
  _MAC_OPS_IDX_ORIG=()
  _MAC_OPS_IDX_TRASH=()
  _MAC_OPS_IDX_REASON=()
  _MAC_OPS_IDX_MODULE=()
  _MAC_OPS_IDX_TIME=()
  _MAC_OPS_IDX_SIZE=()
  _MAC_OPS_IDX_EXPIRE=()
  _MAC_OPS_IDX_SOURCE=()
  _MAC_OPS_IDX_ORIGTIME=()
  _MAC_OPS_IDX_RUNID=()
  _MAC_OPS_IDX_REFUSED=()
  _MAC_OPS_IDX_VPOSTPONED=()
  _MAC_OPS_IDX_GPOSTPONED=()
  return 0
}

# -----------------------------------------------------------------------------
# Print the entries of an index file as NUL-separated records (key, original
# path, trash path, reason, module, timestamp, size). Meant to run in a
# subshell, so the index loaded in the caller stays untouched.
# Usage: _mac_ops_index_dump_file <index_file>
# -----------------------------------------------------------------------------
_mac_ops_index_dump_file() {
  _mac_ops_index_reset
  _mac_ops_index_parse_file "${1}"
  local key
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    printf '%s\0%s\0%s\0%s\0%s\0%s\0%s\0' "${key}" \
      "${_MAC_OPS_IDX_ORIG[${key}]}" "${_MAC_OPS_IDX_TRASH[${key}]}" \
      "${_MAC_OPS_IDX_REASON[${key}]}" "${_MAC_OPS_IDX_MODULE[${key}]}" \
      "${_MAC_OPS_IDX_TIME[${key}]}" "${_MAC_OPS_IDX_SIZE[${key}]}"
  done
  return 0
}

# -----------------------------------------------------------------------------
# Read the JSON index into global associative arrays. Read-only: takes no
# lock and writes nothing (a missing index is an empty index). Legacy .plist
# metadata that has not been migrated yet is shown in memory, not migrated.
# Used by list-trash, status and lookups.
# -----------------------------------------------------------------------------
_mac_ops_index_read() {
  _mac_ops_index_reset
  _mac_ops_index_parse_file "${MAC_OPS_INDEX_FILE}"
  _mac_ops_migrate_plist_to_index memory
  _mac_ops_index_quarantine_invalid
  return 0
}

# -----------------------------------------------------------------------------
# Load the index for a read-modify-write cycle. The caller must hold the
# index lock. Migrates legacy .plist metadata into the index first (skipped
# in dry-run, where the legacy entries are only loaded into memory).
# -----------------------------------------------------------------------------
_mac_ops_index_load_locked() {
  if _mac_ops_is_dry_run; then
    _mac_ops_index_read
    return 0
  fi

  _mac_ops_index_reset
  _mac_ops_migrate_plist_to_index write || true
  _mac_ops_index_reset
  _mac_ops_index_parse_file "${MAC_OPS_INDEX_FILE}"
  _mac_ops_index_quarantine_invalid persist
  return 0
}

# -----------------------------------------------------------------------------
# Write the global associative arrays to the JSON index atomically
# Writes to a unique temp file first, then renames it over the index.
# The temp name comes from mktemp: "$$" is the PARENT PID inside the parallel
# module subshells, so a "$$"-based name was shared by all of them.
# -----------------------------------------------------------------------------
_mac_ops_index_write() {
  if _mac_ops_is_dry_run; then
    mac_ops_log_info "[DRY_RUN] Will write the trash index (${#_MAC_OPS_IDX_KEYS[@]} entries): ${MAC_OPS_INDEX_FILE}"
    return 0
  fi

  # Ensure parent directory exists
  mkdir -p "${MAC_OPS_TRASH_DIR}" 2>/dev/null || true

  local tmp_file=""
  tmp_file=$(mktemp "${MAC_OPS_INDEX_FILE}.tmp.XXXXXX" 2>/dev/null) || tmp_file=""
  if [[ -z "${tmp_file}" ]]; then
    mac_ops_log_error "Failed to create temp index file in: ${MAC_OPS_TRASH_DIR}"
    return 1
  fi

  local write_ok=true
  {
    printf '{\n'
    printf '  "version": 1,\n'
    printf '  "entries": {'

    local first=true
    local key
    local esc_orig="" esc_trash="" esc_reason="" esc_module=""
    # Quarantined records are written back unchanged (never acted on)
    for key in "${_MAC_OPS_IDX_KEYS[@]}" "${_MAC_OPS_IDX_QKEYS[@]}"; do
      if [[ "${first}" == true ]]; then
        first=false
      else
        printf ','
      fi
      _mac_ops_json_escape_line "${_MAC_OPS_IDX_ORIG[${key}]}"; esc_orig="${REPLY}"
      _mac_ops_json_escape_line "${_MAC_OPS_IDX_TRASH[${key}]}"; esc_trash="${REPLY}"
      _mac_ops_json_escape_line "${_MAC_OPS_IDX_REASON[${key}]}"; esc_reason="${REPLY}"
      _mac_ops_json_escape_line "${_MAC_OPS_IDX_MODULE[${key}]}"; esc_module="${REPLY}"
      printf '\n    "%s": {\n' "${key}"
      printf '      "original_path": "%s",\n' "${esc_orig}"
      printf '      "trash_path": "%s",\n' "${esc_trash}"
      printf '      "reason": "%s",\n' "${esc_reason}"
      printf '      "module": "%s",\n' "${esc_module}"
      printf '      "timestamp": "%s",\n' "${_MAC_OPS_IDX_TIME[${key}]}"
      printf '      "size_bytes": %s,\n' "${_MAC_OPS_IDX_SIZE[${key}]:-0}"
      if [[ -n "${_MAC_OPS_IDX_SOURCE[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_SOURCE[${key}]}"
        printf '      "source": "%s",\n' "${REPLY}"
      fi
      if [[ -n "${_MAC_OPS_IDX_ORIGTIME[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_ORIGTIME[${key}]}"
        printf '      "original_time": "%s",\n' "${REPLY}"
      fi
      if [[ -n "${_MAC_OPS_IDX_RUNID[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_RUNID[${key}]}"
        printf '      "run_id": "%s",\n' "${REPLY}"
      fi
      if [[ -n "${_MAC_OPS_IDX_REFUSED[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_REFUSED[${key}]}"
        printf '      "restore_refused": "%s",\n' "${REPLY}"
      fi
      if [[ -n "${_MAC_OPS_IDX_VPOSTPONED[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_VPOSTPONED[${key}]}"
        printf '      "version_postponed": "%s",\n' "${REPLY}"
      fi
      if [[ -n "${_MAC_OPS_IDX_GPOSTPONED[${key}]}" ]]; then
        _mac_ops_json_escape_line "${_MAC_OPS_IDX_GPOSTPONED[${key}]}"
        printf '      "gap_postponed": "%s",\n' "${REPLY}"
      fi
      printf '      "expire_after": "%s"\n' "${_MAC_OPS_IDX_EXPIRE[${key}]}"
      printf '    }'
    done

    printf '\n  }\n'
    printf '}\n' || write_ok=false
  } > "${tmp_file}" 2>/dev/null || write_ok=false

  if [[ "${write_ok}" != true ]] || ! mv -f "${tmp_file}" "${MAC_OPS_INDEX_FILE}" 2>/dev/null; then
    rm -f "${tmp_file}" 2>/dev/null || true
    mac_ops_log_error "Failed to write index file: ${MAC_OPS_INDEX_FILE}"
    return 1
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Append an entry to the index. The caller must hold the index lock.
# Usage: _mac_ops_index_add_locked <key> <original_path> <trash_path> <reason> \
#          <module> <timestamp> <size_bytes> <expire_after> [source] [original_time]
# Sets REPLY to the key actually used.
# -----------------------------------------------------------------------------
_mac_ops_index_add_locked() {
  local key="${1}"

  _mac_ops_index_load_locked

  # Keys are "<path hash>_<timestamp>": the same path trashed twice within a
  # second would reuse the key and overwrite the first record
  local key_prefix="${key%_*}"
  local key_ts="${key##*_}"
  while [[ -n "${_MAC_OPS_IDX_ORIG[${key}]+_}" && "${key_ts}" =~ ^[0-9]+$ ]]; do
    key_ts=$((key_ts + 1))
    key="${key_prefix}_${key_ts}"
  done

  _MAC_OPS_IDX_KEYS+=("${key}")
  _MAC_OPS_IDX_ORIG[${key}]="${2}"
  _MAC_OPS_IDX_TRASH[${key}]="${3}"
  _MAC_OPS_IDX_REASON[${key}]="${4}"
  _MAC_OPS_IDX_MODULE[${key}]="${5}"
  _MAC_OPS_IDX_TIME[${key}]="${6}"
  _MAC_OPS_IDX_SIZE[${key}]="${7}"
  _MAC_OPS_IDX_EXPIRE[${key}]="${8}"
  _MAC_OPS_IDX_SOURCE[${key}]="${9:-}"
  _MAC_OPS_IDX_ORIGTIME[${key}]="${10:-}"
  # A record written during an active run carries its run ID (restore --run)
  _MAC_OPS_IDX_RUNID[${key}]=""
  _mac_ops_trash_run_active && _MAC_OPS_IDX_RUNID[${key}]="${_MAC_OPS_TRASH_RUN_ID}"
  _MAC_OPS_IDX_REFUSED[${key}]=""
  _MAC_OPS_IDX_VPOSTPONED[${key}]=""
  _MAC_OPS_IDX_GPOSTPONED[${key}]=""

  if ! _mac_ops_index_write; then
    return 1
  fi
  REPLY="${key}"
  return 0
}

# -----------------------------------------------------------------------------
# Add an entry to the JSON index
# Usage: _mac_ops_index_add <key> <original_path> <trash_path> <reason> \
#          <module> <timestamp> <size_bytes> <expire_after>
# -----------------------------------------------------------------------------
_mac_ops_index_add() {
  # Serialize against parallel modules; never write without the lock
  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Index entry not written (lock unavailable): ${2}"
    return 1
  fi

  local rc=0
  if ! _mac_ops_index_add_locked "$@"; then
    rc=1
  fi

  _mac_ops_index_unlock
  return ${rc}
}

# -----------------------------------------------------------------------------
# Drop keys from the in-memory index (no read, no write)
# Usage: _mac_ops_index_forget <key>...
# -----------------------------------------------------------------------------
_mac_ops_index_forget() {
  local -A drop
  local key
  for key in "$@"; do
    drop[${key}]=1
    unset "_MAC_OPS_IDX_ORIG[${key}]"
    unset "_MAC_OPS_IDX_TRASH[${key}]"
    unset "_MAC_OPS_IDX_REASON[${key}]"
    unset "_MAC_OPS_IDX_MODULE[${key}]"
    unset "_MAC_OPS_IDX_TIME[${key}]"
    unset "_MAC_OPS_IDX_SIZE[${key}]"
    unset "_MAC_OPS_IDX_EXPIRE[${key}]"
    unset "_MAC_OPS_IDX_SOURCE[${key}]"
    unset "_MAC_OPS_IDX_ORIGTIME[${key}]"
    unset "_MAC_OPS_IDX_RUNID[${key}]"
    unset "_MAC_OPS_IDX_REFUSED[${key}]"
    unset "_MAC_OPS_IDX_VPOSTPONED[${key}]"
    unset "_MAC_OPS_IDX_GPOSTPONED[${key}]"
  done

  local -a new_keys
  new_keys=()
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    [[ -n "${drop[${key}]+_}" ]] && continue
    new_keys+=("${key}")
  done
  _MAC_OPS_IDX_KEYS=("${new_keys[@]}")
  return 0
}

# =============================================================================
# Backward compatibility: migrate old .plist metadata to JSON index
# Usage: _mac_ops_migrate_plist_to_index <memory|write>
#   memory: add legacy entries to the loaded in-memory index only (the index
#           must already be loaded); nothing on disk changes
#   write:  load the index file, add the legacy entries, write the index and
#           only then remove the migrated .plist files. The caller must hold
#           the index lock and must not be in dry-run mode.
# =============================================================================
_mac_ops_migrate_plist_to_index() {
  local mode="${1:-memory}"

  # Skip if metadata directory does not exist or has no plist files
  [[ ! -d "${MAC_OPS_META_DIR}" ]] && return 0

  local plist_files
  # shellcheck disable=SC1036
  plist_files=("${MAC_OPS_META_DIR}"/*.plist(N))
  [[ ${#plist_files} -eq 0 ]] && return 0

  if [[ "${mode}" == "write" ]]; then
    _mac_ops_index_parse_file "${MAC_OPS_INDEX_FILE}"
  fi

  local -a done_files
  done_files=()
  local migrated=0
  local meta_file
  local meta_status=""
  local key=""
  local orig="" trash="" reason="" module="" moved="" size="" expires=""

  for meta_file in "${plist_files[@]}"; do
    [[ ! -f "${meta_file}" ]] && continue

    meta_status=$(plutil -extract Status raw "${meta_file}" 2>/dev/null)
    [[ "${meta_status}" != "completed" ]] && continue

    # Derive key from plist filename (without .plist extension)
    key=$(basename "${meta_file}" .plist)

    # Skip if this key already exists in the index
    if [[ -n "${_MAC_OPS_IDX_ORIG[${key}]+_}" ]]; then
      done_files+=("${meta_file}")
      continue
    fi

    # Extract fields from plist
    orig=$(plutil -extract OriginalPath raw "${meta_file}" 2>/dev/null)
    trash=$(plutil -extract TrashPath raw "${meta_file}" 2>/dev/null)
    reason=$(plutil -extract Reason raw "${meta_file}" 2>/dev/null)
    module=$(plutil -extract Module raw "${meta_file}" 2>/dev/null)
    moved=$(plutil -extract MovedAt raw "${meta_file}" 2>/dev/null)
    size=$(plutil -extract SizeBytes raw "${meta_file}" 2>/dev/null || print 0)
    expires=$(plutil -extract ExpiresAt raw "${meta_file}" 2>/dev/null)

    # Add to in-memory arrays
    _MAC_OPS_IDX_KEYS+=("${key}")
    _MAC_OPS_IDX_ORIG[${key}]="${orig}"
    _MAC_OPS_IDX_TRASH[${key}]="${trash}"
    _MAC_OPS_IDX_REASON[${key}]="${reason}"
    _MAC_OPS_IDX_MODULE[${key}]="${module}"
    _MAC_OPS_IDX_TIME[${key}]="${moved}"
    _MAC_OPS_IDX_SIZE[${key}]="${size}"
    _MAC_OPS_IDX_EXPIRE[${key}]="${expires}"
    _MAC_OPS_IDX_SOURCE[${key}]="plist-migration"

    done_files+=("${meta_file}")
    migrated=$((migrated + 1))
  done

  [[ "${mode}" == "write" ]] || return 0

  if [[ ${migrated} -gt 0 ]]; then
    if ! _mac_ops_index_write; then
      mac_ops_log_error "Plist migration not completed (index write failed); legacy files kept"
      return 1
    fi
    mac_ops_log_info "Migrated ${migrated} plist entries to JSON index"
  fi

  # The entries are in the written index: the legacy files can go
  for meta_file in "${done_files[@]}"; do
    rm -f "${meta_file}"
  done

  return 0
}

# =============================================================================
# Move primitives (overridable in tests)
# =============================================================================

# -----------------------------------------------------------------------------
# Did a move source vanish (moved or removed by someone else since it was
# selected)? Only when nothing is at the path AND its parent directory
# exists and is searchable: "! -e" is also true when the parent cannot be
# searched (chmod 000, a TCC denial), which stays an error.
# Usage: _mac_ops_trash_source_vanished <path>
# -----------------------------------------------------------------------------
_mac_ops_trash_source_vanished() {
  local parent="${1:h}"
  [[ ! -e "${1}" && ! -L "${1}" && -d "${parent}" && -x "${parent}" ]]
}

# -----------------------------------------------------------------------------
# Atomic rename. Uses zsh's zf_mv, which is a plain rename(2): it either moves
# the whole entry or fails, and never degrades to copy + delete the way
# /bin/mv does when the rename is not possible.
# Usage: _mac_ops_trash_rename <source> <destination>
# -----------------------------------------------------------------------------
_mac_ops_trash_rename() {
  if ! whence zf_mv >/dev/null 2>&1; then
    return 1
  fi
  if zf_mv -- "${1}" "${2}" 2>/dev/null; then
    return 0
  fi
  return 1
}

# -----------------------------------------------------------------------------
# Recursive copy preserving attributes (does not follow symlinks)
# Usage: _mac_ops_trash_copy <source> <destination>
# -----------------------------------------------------------------------------
_mac_ops_trash_copy() {
  if cp -Rp -- "${1}" "${2}" 2>/dev/null; then
    return 0
  fi
  return 1
}

# -----------------------------------------------------------------------------
# Entry count and total regular-file bytes of a tree. Result in REPLY as
# "<entries> <bytes>". Returns 1 if the tree cannot be read completely.
# Usage: _mac_ops_tree_signature <path>
# -----------------------------------------------------------------------------
_mac_ops_tree_signature() {
  setopt LOCAL_OPTIONS PIPE_FAIL
  local target="${1}"
  local entries="" bytes=""
  REPLY=""

  entries=$(find "${target}" -print 2>/dev/null | wc -l) || return 1
  bytes=$(find "${target}" -type f -exec stat -f%z {} + 2>/dev/null | awk '{ s += $1 } END { printf "%d", s }') || return 1

  entries="${entries//[[:space:]]/}"
  if [[ ! "${entries}" =~ ^[0-9]+$ || ! "${bytes}" =~ ^[0-9]+$ ]]; then
    return 1
  fi

  REPLY="${entries} ${bytes}"
  return 0
}

# -----------------------------------------------------------------------------
# Remove a staging directory (guard: must be inside the staging area)
# -----------------------------------------------------------------------------
_mac_ops_trash_remove_staged() {
  local staged="${1}"
  if [[ -n "${staged}" && "${staged}" == "${MAC_OPS_TRASH_STAGING_DIR}/"* ]]; then
    rm -rf -- "${staged}" 2>/dev/null || true
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Copy <source> into the staging area and verify the copy (entry count and
# total size) against the source. On any failure the partial copy is removed
# and 1 is returned; the source is never touched here.
# On success REPLY holds the staged path (inside its own staging directory).
# Usage: _mac_ops_trash_copy_verified <source>
# -----------------------------------------------------------------------------
_mac_ops_trash_copy_verified() {
  local source_path="${1}"
  REPLY=""

  if ! mkdir -p "${MAC_OPS_TRASH_STAGING_DIR}" 2>/dev/null; then
    return 1
  fi

  local stage_dir=""
  stage_dir=$(mktemp -d "${MAC_OPS_TRASH_STAGING_DIR}/copy.XXXXXX" 2>/dev/null) || stage_dir=""
  if [[ -z "${stage_dir}" ]]; then
    return 1
  fi

  local staged="${stage_dir}/${source_path##*/}"

  if ! _mac_ops_trash_copy "${source_path}" "${staged}"; then
    mac_ops_log_error "Copy to trash failed, partial copy removed: ${source_path}"
    _mac_ops_trash_remove_staged "${stage_dir}"
    return 1
  fi

  local sig_source="" sig_copy=""
  if _mac_ops_tree_signature "${source_path}"; then
    sig_source="${REPLY}"
  fi
  if _mac_ops_tree_signature "${staged}"; then
    sig_copy="${REPLY}"
  fi

  if [[ -z "${sig_source}" || "${sig_source}" != "${sig_copy}" ]]; then
    mac_ops_log_error "Copy verification failed (source: '${sig_source}', copy: '${sig_copy}' entries/bytes), partial copy removed: ${source_path}"
    _mac_ops_trash_remove_staged "${stage_dir}"
    REPLY=""
    return 1
  fi

  # Signature of the source at copy time: re-checked right before the source
  # is removed, so writes that land after the copy are not lost
  _MAC_OPS_COPY_SOURCE_SIG="${sig_source}"
  REPLY="${staged}"
  return 0
}

# -----------------------------------------------------------------------------
# Pick a trash path for a new entry. Result in REPLY.
# The caller must hold the index lock and have the index loaded, so the name
# stays free until the rename (renaming onto an existing directory would nest
# the entry inside it).
#
# Every index record must own a distinct, non-nested path: the result does
# not exist, is not an indexed trash path, is not inside one and is not a
# parent directory of one. A path wanted inside an indexed entry (X trashed,
# X recreated, X/sub trashed) is placed under a timestamp-suffixed sibling of
# that entry (X.<ts>/sub); a path that is taken is suffixed itself.
# Usage: _mac_ops_trash_free_path <wanted_trash_path>
# -----------------------------------------------------------------------------
_mac_ops_trash_free_path() {
  local wanted="${1}"

  # Indexed trash paths and their parent directories
  local -A idx_paths idx_ancestors
  local key tp parent
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    [[ -n "${tp}" ]] || continue
    idx_paths[${tp}]=1
    parent="${tp%/*}"
    while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* && -z "${idx_ancestors[${parent}]+_}" ]]; do
      idx_ancestors[${parent}]=1
      parent="${parent%/*}"
    done
  done

  # Shallowest indexed entry the wanted path would land inside
  local base="${wanted}"
  local rest=""
  parent="${wanted%/*}"
  while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
    if [[ -n "${idx_paths[${parent}]+_}" ]]; then
      base="${parent}"
      rest="${wanted#"${parent}"}"
    fi
    parent="${parent%/*}"
  done

  local candidate="${base}${rest}"
  local ts_suffix="" n=0 taken
  while true; do
    taken=false
    if [[ -e "${candidate}" || -L "${candidate}" \
      || -n "${idx_paths[${candidate}]+_}" || -n "${idx_ancestors[${candidate}]+_}" ]]; then
      taken=true
    else
      parent="${candidate%/*}"
      while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
        if [[ -n "${idx_paths[${parent}]+_}" ]]; then
          taken=true
          break
        fi
        parent="${parent%/*}"
      done
    fi
    [[ "${taken}" == true ]] || break

    if [[ -z "${ts_suffix}" ]]; then
      ts_suffix=$(date '+%Y%m%d_%H%M%S')
      candidate="${base}.${ts_suffix}${rest}"
    else
      n=$((n + 1))
      candidate="${base}.${ts_suffix}_${n}${rest}"
    fi
  done

  if [[ "${candidate}" != "${wanted}" ]]; then
    mac_ops_log_info "Trash path taken or inside another entry, using: ${candidate}"
  fi
  REPLY="${candidate}"
  return 0
}

# =============================================================================
# Open-file detection
# =============================================================================

# -----------------------------------------------------------------------------
# Print the names of all open files ("lsof -Fn" output). Overridable in tests.
# Returns non-zero when lsof is missing or fails.
# -----------------------------------------------------------------------------
_mac_ops_lsof_names() {
  if ! command -v lsof >/dev/null 2>&1; then
    return 127
  fi
  lsof -nP -Fn 2>/dev/null
}

# -----------------------------------------------------------------------------
# Produce the open-file name list ("n/<path>" lines).
# One list is built and shared by every module of a run (lsof per path is far
# too slow); it is rebuilt when older than MAC_OPS_OPEN_FILES_TTL_SECONDS
# (default 60).
#   Normal mode: cached in MAC_OPS_HOME/.tmp/open-files.list, REPLY = its path
#   Dry-run:     the cache file is only read if fresh; otherwise the list is
#                kept in memory (_MAC_OPS_OPEN_FILES_MEM) and REPLY is empty
# Returns 1 when no list can be produced (lsof missing, failing or silent,
# or the cache file cannot be written): the caller must then treat every path
# as possibly open. _MAC_OPS_OPEN_FILES_ERR then says why.
# -----------------------------------------------------------------------------
_mac_ops_open_files_list() {
  setopt LOCAL_OPTIONS NO_PIPE_FAIL
  local list_dir="${MAC_OPS_HOME}/.tmp"
  local list_file="${list_dir}/open-files.list"
  local ttl="${MAC_OPS_OPEN_FILES_TTL_SECONDS:-60}"
  local now mtime
  local -a rcs
  REPLY=""
  _MAC_OPS_OPEN_FILES_ERR="lsof missing or failed"

  now=$(date +%s)
  if [[ -s "${list_file}" ]]; then
    mtime=$(stat -f%m "${list_file}" 2>/dev/null) || mtime=0
    if [[ "${mtime}" =~ ^[0-9]+$ && $((now - mtime)) -lt ${ttl} ]]; then
      REPLY="${list_file}"
      return 0
    fi
  fi

  if _mac_ops_is_dry_run; then
    if [[ -n "${_MAC_OPS_OPEN_FILES_MEM}" && $((now - _MAC_OPS_OPEN_FILES_MEM_TIME)) -lt ${ttl} ]]; then
      return 0
    fi
    local mem=""
    mem=$(_mac_ops_lsof_names | grep '^n/'; rcs=("${pipestatus[@]}"); exit "${rcs[1]}") || mem=""
    _MAC_OPS_OPEN_FILES_MEM="${mem}"
    _MAC_OPS_OPEN_FILES_MEM_TIME="${now}"
    [[ -n "${mem}" ]] || return 1
    return 0
  fi

  if ! mkdir -p "${list_dir}" 2>/dev/null; then
    _MAC_OPS_OPEN_FILES_ERR="cannot write the open-files list in ${list_dir}"
    return 1
  fi

  local tmp_list=""
  tmp_list=$(mktemp "${list_file}.XXXXXX" 2>/dev/null) || tmp_list=""
  if [[ -z "${tmp_list}" ]]; then
    _MAC_OPS_OPEN_FILES_ERR="cannot write the open-files list in ${list_dir}"
    return 1
  fi

  # A failing or missing lsof gives no usable answer: no list
  _mac_ops_lsof_names | grep '^n/' > "${tmp_list}" 2>/dev/null
  rcs=("${pipestatus[@]}")

  if [[ "${rcs[1]}" != "0" || ! -s "${tmp_list}" ]]; then
    rm -f "${tmp_list}" 2>/dev/null || true
    return 1
  fi
  if ! mv -f "${tmp_list}" "${list_file}" 2>/dev/null; then
    rm -f "${tmp_list}" 2>/dev/null || true
    _MAC_OPS_OPEN_FILES_ERR="cannot write the open-files list ${list_file}"
    return 1
  fi

  REPLY="${list_file}"
  return 0
}

# -----------------------------------------------------------------------------
# Is a path open in a running process? Result in REPLY:
#   open     - the file (or, for a directory, the directory or anything
#              inside it) is open
#   closed   - nothing is open
#   unknown  - the open-file list could not be produced (why: in
#              _MAC_OPS_OPEN_FILES_ERR)
# Usage: _mac_ops_path_open_state <path>
# -----------------------------------------------------------------------------
_mac_ops_path_open_state() {
  setopt LOCAL_OPTIONS NO_PIPE_FAIL
  local target="${1}"

  if ! _mac_ops_open_files_list; then
    REPLY="unknown"
    return 0
  fi
  local list_file="${REPLY}"

  # lsof prints resolved paths (/private/var/..., not /var/...)
  local real_path="${target:A}"
  local prefix_match=0
  [[ -d "${target}" && ! -L "${target}" ]] && prefix_match=1

  local awk_prog='
      BEGIN { p = ENVIRON["MAC_OPS_NEEDLE"]; q = p "/"; d = ENVIRON["MAC_OPS_PREFIX"] }
      $0 == p || (d == "1" && index($0, q) == 1) { found = 1; exit }
      END { exit found ? 0 : 1 }
    '
  local rc=1
  if [[ -n "${list_file}" ]]; then
    MAC_OPS_NEEDLE="n${real_path}" MAC_OPS_PREFIX="${prefix_match}" LC_ALL=C awk "${awk_prog}" "${list_file}" 2>/dev/null && rc=0
  else
    print -r -- "${_MAC_OPS_OPEN_FILES_MEM}" | MAC_OPS_NEEDLE="n${real_path}" MAC_OPS_PREFIX="${prefix_match}" LC_ALL=C awk "${awk_prog}" 2>/dev/null && rc=0
  fi

  if [[ ${rc} -eq 0 ]]; then
    REPLY="open"
  else
    REPLY="closed"
  fi
  return 0
}

# =============================================================================
# Main trash operations (using JSON index)
# =============================================================================

# -----------------------------------------------------------------------------
# Is a path inside one of MAC_OPS_DATA_AREAS (settings / app data)? Checks the
# path as given and symlink-resolved. Result: 0 if yes (REPLY = the area).
# Usage: _mac_ops_is_data_area <absolute path>
# -----------------------------------------------------------------------------
_mac_ops_is_data_area() {
  local p area base
  for area in "${MAC_OPS_DATA_AREAS[@]}"; do
    base="${HOME}/${area}"
    for p in "${1}" "${1:A}"; do
      if [[ "${p}" == "${base}" || "${p}" == "${base}/"* \
        || "${p}" == "${base:A}" || "${p}" == "${base:A}/"* ]]; then
        REPLY="${base}"
        return 0
      fi
    done
  done
  return 1
}

# -----------------------------------------------------------------------------
# Record a successful move out of a data area: WARN line + separate counter.
# Usage: _mac_ops_note_data_move <abs path> <reason> <module> [dry-run]
# -----------------------------------------------------------------------------
_mac_ops_note_data_move() {
  MAC_OPS_DATA_MOVED_COUNT=$((MAC_OPS_DATA_MOVED_COUNT + 1))
  if [[ "${4}" == "dry-run" ]]; then
    mac_ops_log_warn "[DRY_RUN] Will move settings/app data to trash: ${1} (module: ${3}, reason: ${2})"
  else
    mac_ops_log_warn "Moved settings/app data to trash: ${1} (module: ${3}, reason: ${2})"
  fi
}

# -----------------------------------------------------------------------------
# Move file/directory to trash (all-or-nothing)
# Usage: mac_ops_trash_move <source_path> <reason> <module_name>
#
# - Same-volume moves are a single rename(2): atomic, nothing is copied.
# - If the rename is not possible, the source is copied to a staging area,
#   the copy is verified (entry count + total size) and only then renamed
#   into the trash and the source removed. On any failure the source is left
#   untouched and the partial copy is removed.
#   Right before the source is removed it is checked again (entry count +
#   total size); if it changed since the copy, the source is kept and the
#   trashed copy removed.
#   If the source then cannot be removed (its parent directory is not
#   writable, an immutable flag) and what is left is byte-identical to the
#   trashed copy, the copy is removed again and the item is reported as not
#   moved (1). Otherwise the copy stays in the trash, indexed and in the
#   run's move list: partly removed or changed during the move, with a WARN
#   that says which, and 1 (not counted as moved); when the comparison cannot
#   run, reported exactly as before (WARN, "Moved to trash", 0).
# - A file, or a directory with anything inside it, that a running process
#   has open is not moved; when that cannot be determined (lsof missing or
#   failing) nothing is moved either (MAC_OPS_TRASH_SKIP_OPEN_DIRS=false
#   disables the check).
# - The rename and its index record happen under the index lock, so the
#   reconcile step never sees a moved-but-not-yet-indexed entry.
# - Self-protected paths (MAC_OPS_HOME, MAC_OPS_SELF_PROTECTED_EXTRA) are
#   refused for every module. The tool's own purge/restore/expire never call
#   this function.
# -----------------------------------------------------------------------------
mac_ops_trash_move() {
  local source_path="${1}"
  local reason="${2}"
  local module_name="${3}"

  # Validate arguments
  if [[ -z "${source_path}" || -z "${reason}" || -z "${module_name}" ]]; then
    mac_ops_log_error "Usage: mac_ops_trash_move <path> <reason> <module_name>"
    return 1
  fi

  # Self-protection: never move the tool's own home or a companion tool's
  # directory, whichever module asks (fail closed if the check is missing)
  if (( ! ${+functions[_mac_ops_is_self_protected]} )); then
    mac_ops_log_error "Not moved, self-protection check unavailable (lib/core/safety.zsh not loaded): ${source_path}"
    return 1
  fi
  if _mac_ops_is_self_protected "${source_path}"; then
    mac_ops_log_warn "Not moved, protected path: ${source_path} (self-protection rule: ${REPLY}, module: ${module_name})"
    return 1
  fi

  # A source that no longer exists was moved or removed after it was
  # selected (cache-cleanup and orphan-app can select the same cache
  # directory in parallel): a skip, not a run error
  if [[ ! -e "${source_path}" ]]; then
    if _mac_ops_trash_source_vanished "${source_path}"; then
      mac_ops_log_info "Skipped, no longer exists (moved or removed since it was selected): ${source_path} (module: ${module_name})"
    else
      mac_ops_log_error "Source does not exist or cannot be reached (parent directory missing or not searchable): ${source_path}"
    fi
    return 1
  fi

  # Convert to absolute path
  local abs_source
  abs_source=$(cd "$(dirname "${source_path}")" 2>/dev/null && print -- "${PWD}/$(basename "${source_path}")") || abs_source=""
  if [[ -z "${abs_source}" ]]; then
    if _mac_ops_trash_source_vanished "${source_path}"; then
      mac_ops_log_info "Skipped, no longer exists (moved or removed since it was selected): ${source_path} (module: ${module_name})"
      return 1
    fi
    mac_ops_log_error "Failed to convert path: ${source_path}"
    return 1
  fi

  # Check if same volume
  if ! mac_ops_is_same_volume "${abs_source}" "${MAC_OPS_TRASH_DIR}"; then
    mac_ops_log_error "Cannot move files from different volume to trash: ${abs_source}"
    return 1
  fi

  # Refuse files and directories that are in use by a running process, and
  # refuse when that cannot be determined (fail closed)
  if [[ "${MAC_OPS_TRASH_SKIP_OPEN_DIRS:-true}" == "true" && ! -L "${abs_source}" ]]; then
    _mac_ops_path_open_state "${abs_source}"
    case "${REPLY}" in
      open)
        mac_ops_log_warn "Not moved, a running process has it open: ${abs_source}"
        return 1
        ;;
      unknown)
        if _mac_ops_trash_source_vanished "${abs_source}"; then
          mac_ops_log_info "Skipped, no longer exists (moved or removed since it was selected): ${abs_source} (module: ${module_name})"
          return 1
        fi
        mac_ops_log_error "Not moved, cannot tell whether a running process has it open (${_MAC_OPS_OPEN_FILES_ERR:-lsof missing or failed}): ${abs_source}"
        return 1
        ;;
    esac
  fi

  # Settings/app data: logged at WARN and counted after a successful move
  local data_move=false
  _mac_ops_is_data_area "${abs_source}" && data_move=true

  # DRY_RUN mode
  if [[ "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will move to trash: ${abs_source} (reason: ${reason})"
    [[ "${data_move}" == true ]] && _mac_ops_note_data_move "${abs_source}" "${reason}" "${module_name}" dry-run
    return 0
  fi

  # Target path in trash (preserve original path structure)
  local wanted_path="${MAC_OPS_TRASH_DIR}${abs_source}"
  local trash_path=""
  local trash_parent="${wanted_path%/*}"

  # Calculate file size
  local size_bytes
  size_bytes=$(mac_ops_get_dir_size "${abs_source}") || true
  [[ "${size_bytes}" =~ ^[0-9]+$ ]] || size_bytes=0

  # Timestamps
  local now_iso
  now_iso=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  local expires_iso
  expires_iso=$(date -u -v+"${MAC_OPS_TRASH_RETENTION_HOURS}"H '+%Y-%m-%dT%H:%M:%SZ')

  # Index entry key: sha256 hash of source path + timestamp
  local path_hash
  path_hash=$(print -n "${abs_source}" | shasum -a 256 | cut -d' ' -f1)
  local meta_ts
  meta_ts=$(date '+%Y%m%d%H%M%S')
  local entry_key="${path_hash}_${meta_ts}"

  # --- Fast path: atomic rename + index record under the index lock ---
  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Not moved (index lock unavailable), source left untouched: ${abs_source}"
    return 1
  fi

  # Timestamp suffix if the path is taken, inside or above another entry
  _mac_ops_index_load_locked
  _mac_ops_trash_free_path "${wanted_path}"
  trash_path="${REPLY}"
  trash_parent="${trash_path%/*}"

  if ! mkdir -p "${trash_parent}" 2>/dev/null; then
    _mac_ops_index_unlock
    mac_ops_log_error "Failed to create trash directory: ${trash_parent}"
    return 1
  fi

  if _mac_ops_trash_rename "${abs_source}" "${trash_path}"; then
    if ! _mac_ops_index_add_locked "${entry_key}" \
      "${abs_source}" "${trash_path}" "${reason}" "${module_name}" \
      "${now_iso}" "${size_bytes}" "${expires_iso}"; then
      mac_ops_log_warn "Moved but not indexed (reconcile will re-index it): ${trash_path}"
    fi
    _mac_ops_trash_note_run_move "${abs_source}" "${trash_path}" "${reason}" "${module_name}" "${size_bytes}" "${data_move}"
    _mac_ops_index_unlock
    mac_ops_log_info "Moved to trash: ${abs_source} (${size_bytes} bytes, reason: ${reason})"
    [[ "${data_move}" == true ]] && _mac_ops_note_data_move "${abs_source}" "${reason}" "${module_name}"
    return 0
  fi

  # --- Slow path: verified copy, without holding the lock while copying ---
  _mac_ops_index_unlock
  # The rename failed because the source vanished meanwhile (another module
  # moved it): a skip. Anything else is a real failure below.
  if _mac_ops_trash_source_vanished "${abs_source}"; then
    mac_ops_log_info "Skipped, no longer exists (moved or removed since it was selected): ${abs_source} (module: ${module_name})"
    return 1
  fi
  mac_ops_log_debug "Rename not possible, falling back to verified copy: ${abs_source}"

  if ! _mac_ops_trash_copy_verified "${abs_source}"; then
    if _mac_ops_trash_source_vanished "${abs_source}"; then
      mac_ops_log_info "Skipped, no longer exists (moved or removed while it was being copied): ${abs_source} (module: ${module_name})"
      return 1
    fi
    mac_ops_log_error "Failed to move file, source left untouched: ${abs_source} -> ${trash_path}"
    return 1
  fi
  local staged="${REPLY}"
  local stage_dir="${staged%/*}"
  local copy_sig="${_MAC_OPS_COPY_SOURCE_SIG}"

  if ! _mac_ops_index_lock; then
    _mac_ops_trash_remove_staged "${stage_dir}"
    mac_ops_log_error "Not moved (index lock unavailable), source left untouched: ${abs_source}"
    return 1
  fi

  _mac_ops_index_load_locked
  _mac_ops_trash_free_path "${wanted_path}"
  trash_path="${REPLY}"
  if ! mkdir -p "${trash_path%/*}" 2>/dev/null; then
    _mac_ops_trash_remove_staged "${stage_dir}"
    _mac_ops_index_unlock
    mac_ops_log_error "Failed to create trash directory, source left untouched: ${trash_path%/*}"
    return 1
  fi

  if ! _mac_ops_trash_rename "${staged}" "${trash_path}"; then
    _mac_ops_trash_remove_staged "${stage_dir}"
    _mac_ops_index_unlock
    mac_ops_log_error "Failed to move file, source left untouched: ${abs_source} -> ${trash_path}"
    return 1
  fi
  _mac_ops_trash_remove_staged "${stage_dir}"

  local added_key=""
  if _mac_ops_index_add_locked "${entry_key}" \
    "${abs_source}" "${trash_path}" "${reason}" "${module_name}" \
    "${now_iso}" "${size_bytes}" "${expires_iso}"; then
    added_key="${REPLY}"
  else
    mac_ops_log_warn "Copied but not indexed (reconcile will re-index it): ${trash_path}"
  fi
  _mac_ops_index_unlock

  # Re-verify the source right before removing it: anything written to it
  # since the copy would be lost. On any difference keep the source and take
  # the trashed copy back out.
  local now_sig=""
  if _mac_ops_tree_signature "${abs_source}"; then
    now_sig="${REPLY}"
  fi
  if [[ -z "${now_sig}" || "${now_sig}" != "${copy_sig}" ]]; then
    if _mac_ops_index_lock; then
      if [[ -n "${trash_path}" && "${trash_path}" == "${MAC_OPS_TRASH_DIR}/"* ]]; then
        rm -rf -- "${trash_path}" 2>/dev/null || true
      fi
      if [[ -n "${added_key}" ]]; then
        _mac_ops_index_load_locked
        _mac_ops_index_forget "${added_key}"
        _mac_ops_index_write || true
      fi
      _mac_ops_index_unlock
    else
      mac_ops_log_error "Index lock unavailable: trashed copy left for reconcile: ${trash_path}"
    fi
    mac_ops_log_error "Source changed after it was copied (copy: '${copy_sig}', now: '${now_sig}' entries/bytes); source kept, trashed copy removed: ${abs_source}"
    return 1
  fi

  # The verified copy is in the trash and indexed: now remove the source
  if [[ -n "${abs_source}" && "${abs_source}" != "/" ]]; then
    rm -rf -- "${abs_source}" 2>/dev/null || true
  fi
  if [[ -e "${abs_source}" || -L "${abs_source}" ]]; then
    # The trashed copy is taken back only when what is left of the source is
    # byte-identical to it: then the copy is a second copy nobody asked for.
    # Anything else keeps the copy, indexed and in the run's move list.
    _mac_ops_trash_same_tree "${abs_source}" "${trash_path}"
    local same_rc=$?
    if (( same_rc == 0 )); then
      _mac_ops_trash_take_back_copy "${trash_path}" "${added_key}" "${abs_source}"
      return 1
    fi
    _mac_ops_trash_note_run_move "${abs_source}" "${trash_path}" "${reason}" "${module_name}" "${size_bytes}" "${data_move}"
    if (( same_rc != 1 )); then
      # The comparison could not run: reported exactly as before
      mac_ops_log_warn "Copied to trash but source could not be removed completely: ${abs_source}"
      mac_ops_log_info "Moved to trash: ${abs_source} (${size_bytes} bytes, reason: ${reason})"
      [[ "${data_move}" == true ]] && _mac_ops_note_data_move "${abs_source}" "${reason}" "${module_name}"
      return 0
    fi
    local left_sig="" left_n="" copy_n="${copy_sig%% *}"
    if _mac_ops_tree_signature "${abs_source}"; then
      left_sig="${REPLY}"
      left_n="${left_sig%% *}"
    fi
    if [[ "${left_n}" =~ ^[0-9]+$ && "${copy_n}" =~ ^[0-9]+$ ]] && (( left_n < copy_n )); then
      mac_ops_log_warn "Partly moved: the source could not be removed completely (parent directory or a subdirectory not writable?); the full copy is in the trash and stays restorable: ${abs_source} -> ${trash_path}"
    else
      mac_ops_log_warn "Not moved, the source cannot be removed and the source changed during the move; the trashed copy is kept (it holds the content at copy time) and stays restorable: ${abs_source} -> ${trash_path}"
    fi
    [[ "${data_move}" == true ]] && _mac_ops_note_data_move "${abs_source}" "${reason}" "${module_name}"
    return 1
  fi
  _mac_ops_trash_note_run_move "${abs_source}" "${trash_path}" "${reason}" "${module_name}" "${size_bytes}" "${data_move}"

  mac_ops_log_info "Moved to trash: ${abs_source} (${size_bytes} bytes, reason: ${reason})"
  [[ "${data_move}" == true ]] && _mac_ops_note_data_move "${abs_source}" "${reason}" "${module_name}"
  return 0
}

# -----------------------------------------------------------------------------
# One entry of _mac_ops_trash_same_tree (0 same, 1 different, 2 cannot tell)
# Usage: _mac_ops_trash_same_entry <a> <b>
# -----------------------------------------------------------------------------
_mac_ops_trash_same_entry() {
  local p="${1}" q="${2}" x y crc
  if [[ -L "${p}" || -L "${q}" ]]; then
    [[ -L "${p}" && -L "${q}" ]] || return 1
    x=$(readlink -- "${p}" 2>/dev/null) || return 2
    y=$(readlink -- "${q}" 2>/dev/null) || return 2
    [[ "${x}" == "${y}" ]] && return 0
    return 1
  fi
  if [[ -f "${p}" || -f "${q}" ]]; then
    [[ -f "${p}" && -f "${q}" ]] || return 1
    cmp -s -- "${p}" "${q}" 2>/dev/null
    crc=$?
    (( crc <= 1 )) && return ${crc}
    return 2
  fi
  if [[ -d "${p}" || -d "${q}" ]]; then
    [[ -d "${p}" && -d "${q}" ]] || return 1
    [[ -r "${p}" && -x "${p}" && -r "${q}" && -x "${q}" ]] || return 2
    return 0
  fi
  return 2
}

# -----------------------------------------------------------------------------
# Are two trees byte-identical? Same relative names, same types; regular
# files compared with cmp, symbolic links compared as links (their targets
# as text, never followed), directories must be readable and searchable on
# both sides. Returns 0 identical, 1 different, 2 cannot tell (anything
# else: unreadable, a special file, a failing cmp).
# Usage: _mac_ops_trash_same_tree <a> <b>
# -----------------------------------------------------------------------------
_mac_ops_trash_same_tree() {
  setopt LOCAL_OPTIONS NULL_GLOB GLOB_DOTS NO_ERR_EXIT
  local a="${1}" b="${2}" rel
  local -a la lb
  local -i i
  local erc
  _mac_ops_trash_same_entry "${a}" "${b}"; erc=$?
  (( erc == 0 )) || return ${erc}
  [[ -d "${a}" && ! -L "${a}" ]] || return 0
  # "**" does not follow symbolic links; unreadable directories were refused
  # above for the top and below for every entry before their contents count
  la=("${a}"/**/*)
  lb=("${b}"/**/*)
  la=("${la[@]#"${a}/"}")
  lb=("${lb[@]#"${b}/"}")
  for rel in "${la[@]}"; do
    [[ -d "${a}/${rel}" && ! -L "${a}/${rel}" && ! ( -r "${a}/${rel}" && -x "${a}/${rel}" ) ]] && return 2
  done
  for rel in "${lb[@]}"; do
    [[ -d "${b}/${rel}" && ! -L "${b}/${rel}" && ! ( -r "${b}/${rel}" && -x "${b}/${rel}" ) ]] && return 2
  done
  (( ${#la[@]} == ${#lb[@]} )) || return 1
  for (( i = 1; i <= ${#la[@]}; i++ )); do
    [[ "${la[i]}" == "${lb[i]}" ]] || return 1
  done
  for rel in "${la[@]}"; do
    _mac_ops_trash_same_entry "${a}/${rel}" "${b}/${rel}"; erc=$?
    (( erc == 0 )) || return ${erc}
  done
  return 0
}

# -----------------------------------------------------------------------------
# The source of a verified copy could not be removed and is complete: take the
# trashed copy back out of the trash (made writable first: cp -Rp keeps
# read-only modes) and drop its record. The record is dropped only once the
# copy is gone; a copy that cannot be removed completely keeps its record
# (purged with it later) and is said so. Logs the outcome.
# Usage: _mac_ops_trash_take_back_copy <trash_path> <added_key> <source>
# -----------------------------------------------------------------------------
_mac_ops_trash_take_back_copy() {
  local tp="${1}" key="${2}" src="${3}"
  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Not moved, the source cannot be removed: ${src}; index lock unavailable, the trashed copy is left for the purge: ${tp}"
    return 0
  fi
  if [[ -n "${tp}" && "${tp}" == "${MAC_OPS_TRASH_DIR}/"* ]] && _mac_ops_trash_path_physical_ok "${tp}"; then
    # Directories only, never through a symbolic link (find does not follow)
    if [[ -d "${tp}" && ! -L "${tp}" ]]; then
      find "${tp}" -type d -exec chmod u+rwx {} + 2>/dev/null || true
    fi
    rm -rf -- "${tp}" 2>/dev/null || true
  fi
  if [[ -e "${tp}" || -L "${tp}" ]]; then
    _mac_ops_index_unlock
    mac_ops_log_warn "Not moved, the source cannot be removed (parent directory not writable?): ${src}; the trashed copy could not be removed completely and stays indexed until it expires: ${tp}"
    return 0
  fi
  if [[ -n "${key}" ]]; then
    _mac_ops_index_load_locked
    _mac_ops_index_forget "${key}"
    _mac_ops_index_write || true
  fi
  _mac_ops_index_unlock
  # WARN, as main logged this case: an ERROR would notify after every run
  mac_ops_log_warn "Not moved, the source cannot be removed (parent directory not writable?); source kept, trashed copy removed: ${src}"
  return 0
}

# -----------------------------------------------------------------------------
# Move a processed temp index file into the recovery directory. These files
# may hold the only record of when entries were really trashed: they are kept,
# never deleted.
# Usage: _mac_ops_trash_keep_recovery_file <temp_index_file>
# -----------------------------------------------------------------------------
_mac_ops_trash_keep_recovery_file() {
  local src="${1}"
  local base="${src##*/}"
  local dest="${MAC_OPS_TRASH_RECOVERY_DIR}/${base}"

  if _mac_ops_is_dry_run; then
    mac_ops_log_info "[DRY_RUN] Will move ${src} to ${MAC_OPS_TRASH_RECOVERY_DIR}/"
    return 0
  fi

  if ! mkdir -p "${MAC_OPS_TRASH_RECOVERY_DIR}" 2>/dev/null; then
    mac_ops_log_error "Cannot create ${MAC_OPS_TRASH_RECOVERY_DIR}; temp index file left in place: ${src}"
    return 1
  fi

  local n=0
  while [[ -e "${dest}" || -L "${dest}" ]]; do
    n=$((n + 1))
    dest="${MAC_OPS_TRASH_RECOVERY_DIR}/${base}.${n}"
  done

  if ! _mac_ops_trash_rename "${src}" "${dest}"; then
    mac_ops_log_error "Could not move temp index file to ${MAC_OPS_TRASH_RECOVERY_DIR} (left in place): ${src}"
    return 1
  fi
  mac_ops_log_info "Kept temp index file for recovery: ${dest}"
  return 0
}

# -----------------------------------------------------------------------------
# Newest change time (epoch) of a trash entry: its own ctime, or that of a
# directory nested up to 3 levels below it if newer. Informational only (it is
# recorded as "original_time" of a re-indexed entry, never used for expiry).
# Falls back to "now" when the entry cannot be examined. Result in REPLY.
# -----------------------------------------------------------------------------
_mac_ops_trash_entry_ctime() {
  setopt LOCAL_OPTIONS NO_PIPE_FAIL
  local entry="${1}"
  local own="" newest=""

  own=$(stat -f%c "${entry}" 2>/dev/null) || own=""
  if [[ ! "${own}" =~ ^[0-9]+$ ]]; then
    REPLY=$(date +%s)
    return 0
  fi

  if [[ -d "${entry}" && ! -L "${entry}" ]]; then
    newest=$(find "${entry}" -mindepth 1 -maxdepth 3 -type d -exec stat -f%c {} + 2>/dev/null | sort -n | tail -1) || newest=""
    if [[ "${newest}" =~ ^[0-9]+$ && ${newest} -gt ${own} ]]; then
      own="${newest}"
    fi
  fi

  REPLY="${own}"
  return 0
}

# -----------------------------------------------------------------------------
# Recover index entries from leftover temp index files (".index.json.tmp.*"
# older than one hour: an interrupted index write leaves one behind, and it
# may hold entries the index has since lost, with their real trashed times).
# The caller must hold the index lock and have the index loaded.
#
# An entry is taken over when the file is valid JSON, the entry is still on
# disk inside the trash and nothing in the index covers it (same path, a
# parent or a child of it). It keeps its recorded trashed time only if that
# leaves at least MAC_OPS_TRASH_RECOVERY_MIN_LEFT_HOURS (default 24) before it
# expires; otherwise it is stamped now and gets the full retention period.
#
# Sets _MAC_OPS_RECOVERY_FILES to the processed temp files (the caller moves
# them into the recovery directory once the index is written).
# Number of recovered entries in REPLY.
# -----------------------------------------------------------------------------
_mac_ops_trash_recover_tmp_locked() {
  setopt LOCAL_OPTIONS NULL_GLOB
  typeset -ga _MAC_OPS_RECOVERY_FILES
  _MAC_OPS_RECOVERY_FILES=()
  local recovered=0

  local -a tmp_files
  # Regular files not modified within the last 60 minutes, newest first (the
  # most recent recorded state of an entry wins)
  tmp_files=("${MAC_OPS_TRASH_DIR}"/.index.json.tmp.*(N.om^mm-60))
  if [[ ${#tmp_files[@]} -eq 0 ]]; then
    REPLY=0
    return 0
  fi

  local now_epoch
  now_epoch=$(date +%s)
  local retention_s=$(( MAC_OPS_TRASH_RETENTION_HOURS * 3600 ))
  local min_left_s=$(( ${MAC_OPS_TRASH_RECOVERY_MIN_LEFT_HOURS:-24} * 3600 ))
  local now_key_ts
  now_key_ts=$(date '+%Y%m%d%H%M%S')

  # Trash paths covered by the loaded index, and their parent directories
  local -A covered ancestors
  local key tp parent
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    [[ -n "${tp}" ]] || continue
    covered[${tp}]=1
    parent="${tp%/*}"
    while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* && -z "${ancestors[${parent}]+_}" ]]; do
      ancestors[${parent}]=1
      parent="${parent%/*}"
    done
  done

  local -a r_keys
  local -A r_orig r_reason r_module r_time r_size r_trash
  local tmp_file rel first inside
  local f_key f_orig f_trash f_reason f_module f_time f_size
  local t_epoch e_epoch new_key new_time new_expire new_source note path_hash key_ts verb

  if _mac_ops_is_dry_run; then
    verb="[DRY_RUN] Will recover"
  else
    verb="Recovered"
  fi

  for tmp_file in "${tmp_files[@]}"; do
    _MAC_OPS_RECOVERY_FILES+=("${tmp_file}")

    if ! plutil -convert xml1 -o /dev/null -- "${tmp_file}" >/dev/null 2>&1; then
      mac_ops_log_info "Temp index file is not valid JSON, nothing recovered from it: ${tmp_file}"
      continue
    fi

    # Parse in a subshell into scratch arrays (the loaded index stays intact)
    r_keys=()
    r_orig=()
    r_trash=()
    r_reason=()
    r_module=()
    r_time=()
    r_size=()
    while IFS= read -r -d '' f_key && IFS= read -r -d '' f_orig \
      && IFS= read -r -d '' f_trash && IFS= read -r -d '' f_reason \
      && IFS= read -r -d '' f_module && IFS= read -r -d '' f_time \
      && IFS= read -r -d '' f_size; do
      r_keys+=("${f_key}")
      r_orig[${f_key}]="${f_orig}"
      r_trash[${f_key}]="${f_trash}"
      r_reason[${f_key}]="${f_reason}"
      r_module[${f_key}]="${f_module}"
      r_time[${f_key}]="${f_time}"
      r_size[${f_key}]="${f_size}"
    done < <(_mac_ops_index_dump_file "${tmp_file}")

    for key in "${r_keys[@]}"; do
      tp="${r_trash[${key}]}"
      _mac_ops_trash_path_valid "${tp}" || continue
      [[ -e "${tp}" || -L "${tp}" ]] || continue

      # Never the bookkeeping files of the trash itself
      rel="${tp#"${MAC_OPS_TRASH_DIR}/"}"
      first="${rel%%/*}"
      case "${first}" in
        .index.json*|.index.lock*|.index.flock|.index-recovery|.staging)
          continue
          ;;
      esac

      # Already covered by the index (same path or a parent directory of an
      # indexed entry), or inside an indexed entry
      [[ -n "${covered[${tp}]+_}" || -n "${ancestors[${tp}]+_}" ]] && continue
      inside=false
      parent="${tp%/*}"
      while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
        if [[ -n "${covered[${parent}]+_}" ]]; then
          inside=true
          break
        fi
        parent="${parent%/*}"
      done
      [[ "${inside}" == true ]] && continue

      # Keep the recorded time only with at least min_left_s before expiry
      _mac_ops_iso_to_epoch "${r_time[${key}]}"
      t_epoch="${REPLY}"
      e_epoch=""
      [[ -n "${t_epoch}" ]] && e_epoch=$((t_epoch + retention_s))
      if [[ -n "${e_epoch}" && $((e_epoch - now_epoch)) -ge ${min_left_s} ]]; then
        new_time="${r_time[${key}]}"
        _mac_ops_epoch_to_iso "${e_epoch}"
        new_expire="${REPLY}"
        new_source="recovered"
        note="kept original time"
      else
        _mac_ops_epoch_to_iso "${now_epoch}"
        new_time="${REPLY}"
        _mac_ops_epoch_to_iso "$((now_epoch + retention_s))"
        new_expire="${REPLY}"
        new_source="reconcile"
        note="re-stamped now"
      fi

      new_key="${key}"
      if [[ -n "${_MAC_OPS_IDX_ORIG[${new_key}]+_}" || "${new_key}" != *_* ]]; then
        path_hash=$(print -n "${r_orig[${key}]}" | shasum -a 256 | cut -d' ' -f1)
        key_ts="${now_key_ts}"
        new_key="${path_hash}_${key_ts}"
        while [[ -n "${_MAC_OPS_IDX_ORIG[${new_key}]+_}" ]]; do
          key_ts=$((key_ts + 1))
          new_key="${path_hash}_${key_ts}"
        done
      fi

      _MAC_OPS_IDX_KEYS+=("${new_key}")
      _MAC_OPS_IDX_ORIG[${new_key}]="${r_orig[${key}]}"
      _MAC_OPS_IDX_TRASH[${new_key}]="${tp}"
      _MAC_OPS_IDX_REASON[${new_key}]="${r_reason[${key}]:-recovered-from-temp-index}"
      _MAC_OPS_IDX_MODULE[${new_key}]="${r_module[${key}]:-reconcile}"
      _MAC_OPS_IDX_TIME[${new_key}]="${new_time}"
      _MAC_OPS_IDX_SIZE[${new_key}]="${r_size[${key}]:-0}"
      _MAC_OPS_IDX_EXPIRE[${new_key}]="${new_expire}"
      _MAC_OPS_IDX_SOURCE[${new_key}]="${new_source}"
      _MAC_OPS_IDX_ORIGTIME[${new_key}]="${r_time[${key}]}"
      _MAC_OPS_RECONCILED_KEYS[${new_key}]=1

      covered[${tp}]=1
      parent="${tp%/*}"
      while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* && -z "${ancestors[${parent}]+_}" ]]; do
        ancestors[${parent}]=1
        parent="${parent%/*}"
      done

      recovered=$((recovered + 1))
      mac_ops_log_info "${verb} trash entry from ${tmp_file##*/}: ${tp} (size ${r_size[${key}]:-0} bytes, original time ${r_time[${key}]:-unknown}, expires ${new_expire}, ${note})"
    done
  done

  REPLY="${recovered}"
  return 0
}

# -----------------------------------------------------------------------------
# Reconcile the trash directory with the index. The caller must hold the index
# lock and have the index loaded (_mac_ops_index_load_locked).
#
# 1. Removes staging leftovers older than one hour (an interrupted verified
#    copy; its source was never removed).
# 2. Recovers entries recorded in leftover temp index files (see above) and
#    then moves those files into .index-recovery/ (never deletes them).
# 3. Re-indexes every trash entry that no index record refers to. The trash
#    mirrors original paths, so an "entry" is the shallowest path that is
#    neither an indexed trash path, nor a parent directory of one, nor inside
#    one, nor the mirror of a directory that still exists at its original
#    location. It is stamped with the CURRENT time, so it gets the full
#    retention period from the moment it is discovered; its change time is
#    recorded as "original_time" for information, and it is marked with
#    "source": "reconcile".
# Before step 3, records whose trash path no longer exists are dropped (and
# logged): nothing is left to purge or restore.
#
# Nothing in the trash is deleted here, and every key added here is listed in
# _MAC_OPS_RECONCILED_KEYS so the purge pass that ran this reconcile never
# deletes it. Dry-run: everything is computed and logged, nothing is written.
# Number of re-indexed + recovered entries in REPLY.
# -----------------------------------------------------------------------------
_mac_ops_trash_reconcile_locked() {
  setopt LOCAL_OPTIONS GLOB_DOTS NULL_GLOB
  local reindexed=0
  local recovered=0
  local dry=false
  if _mac_ops_is_dry_run; then
    dry=true
  fi
  _MAC_OPS_RECONCILED_KEYS=()

  # --- 1. Staging leftovers ---
  local stale_stage
  local -a stale_stages
  if [[ -d "${MAC_OPS_TRASH_STAGING_DIR}" ]]; then
    stale_stages=("${MAC_OPS_TRASH_STAGING_DIR}"/*(N^mm-60))
    for stale_stage in "${stale_stages[@]}"; do
      if [[ "${dry}" == true ]]; then
        mac_ops_log_info "[DRY_RUN] Will remove staging leftover: ${stale_stage}"
      else
        _mac_ops_trash_remove_staged "${stale_stage}"
      fi
    done
  fi

  # --- 2. Entries recorded in leftover temp index files ---
  _mac_ops_trash_recover_tmp_locked
  recovered="${REPLY}"

  # --- 3. Records whose trash path no longer exists ---
  # (deleted with an outer entry, removed by hand, ...): nothing is left to
  # purge or restore, so the record is dropped
  local key tp parent
  local -a dangling_keys
  dangling_keys=()
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    [[ -n "${tp}" ]] && [[ -e "${tp}" || -L "${tp}" ]] && continue
    dangling_keys+=("${key}")
    if [[ "${dry}" == true ]]; then
      mac_ops_log_info "[DRY_RUN] Will drop index record whose trash path no longer exists: ${tp:-<empty>} (original ${_MAC_OPS_IDX_ORIG[${key}]})"
    else
      mac_ops_log_info "Dropped index record whose trash path no longer exists: ${tp:-<empty>} (original ${_MAC_OPS_IDX_ORIG[${key}]})"
    fi
  done
  local dropped=${#dangling_keys[@]}
  if [[ ${dropped} -gt 0 ]]; then
    _mac_ops_index_forget "${dangling_keys[@]}"
  fi

  # --- 4. Unindexed entries ---
  local -A indexed ancestors
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    [[ "${tp}" == "${MAC_OPS_TRASH_DIR}/"* ]] || continue
    indexed[${tp}]=1
    parent="${tp%/*}"
    while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
      [[ -n "${ancestors[${parent}]+_}" ]] && break
      ancestors[${parent}]=1
      parent="${parent%/*}"
    done
  done

  local now_epoch
  now_epoch=$(date +%s)
  local now_iso expires_iso now_key_ts
  _mac_ops_epoch_to_iso "${now_epoch}"
  now_iso="${REPLY}"
  _mac_ops_epoch_to_iso "$((now_epoch + MAC_OPS_TRASH_RETENTION_HOURS * 3600))"
  expires_iso="${REPLY}"
  now_key_ts=$(date -r "${now_epoch}" '+%Y%m%d%H%M%S')

  local verb
  if [[ "${dry}" == true ]]; then
    verb="[DRY_RUN] Will re-index"
  else
    verb="Re-indexed"
  fi

  local -a queue children grandchildren
  queue=("${MAC_OPS_TRASH_DIR}")
  local dir child name
  local slashes=""
  local orig="" size="" orig_iso="" path_hash="" key_ts="" new_key=""

  while [[ ${#queue[@]} -gt 0 ]]; do
    dir="${queue[1]}"
    queue=("${queue[@]:1}")

    children=("${dir}"/*)
    for child in "${children[@]}"; do
      name="${child##*/}"

      # Bookkeeping files of the trash itself
      if [[ "${dir}" == "${MAC_OPS_TRASH_DIR}" ]]; then
        case "${name}" in
          .index.json|.index.json.tmp.*|.index.lock|.index.lock.*|.index.flock|.index-recovery|.staging|.DS_Store)
            continue
            ;;
        esac
      fi

      # Referenced by the index
      [[ -n "${indexed[${child}]+_}" ]] && continue

      if [[ -d "${child}" && ! -L "${child}" ]]; then
        # Parent directory of an indexed entry: look inside
        if [[ -n "${ancestors[${child}]+_}" ]]; then
          queue+=("${child}")
          continue
        fi

        # Mirror of a directory that still exists at its original location
        # (/Users, ~/Library/Caches, ...): it is path scaffolding created by
        # "mkdir -p", not something that was moved, so look inside. Limited
        # to the first levels to keep the number of entries bounded.
        orig="${child#"${MAC_OPS_TRASH_DIR}"}"
        slashes="${orig//[^\/]/}"
        if [[ ${#slashes} -le ${MAC_OPS_TRASH_RECONCILE_MAX_DEPTH:-6} && -d "${orig}" && ! -L "${orig}" ]]; then
          queue+=("${child}")
          continue
        fi
      fi

      # Empty directories are leftovers, removed by the purge step
      if [[ -d "${child}" && ! -L "${child}" ]]; then
        grandchildren=("${child}"/*)
        [[ ${#grandchildren[@]} -eq 0 ]] && continue
      fi

      # Unindexed entry: re-index it, stamped now
      _mac_ops_trash_entry_ctime "${child}"
      _mac_ops_epoch_to_iso "${REPLY}"
      orig_iso="${REPLY}"
      orig="${child#"${MAC_OPS_TRASH_DIR}"}"
      size=$(mac_ops_get_dir_size "${child}") || true
      [[ "${size}" =~ ^[0-9]+$ ]] || size=0
      path_hash=$(print -n "${orig}" | shasum -a 256 | cut -d' ' -f1)
      key_ts="${now_key_ts}"
      new_key="${path_hash}_${key_ts}"
      while [[ -n "${_MAC_OPS_IDX_ORIG[${new_key}]+_}" ]]; do
        key_ts=$((key_ts + 1))
        new_key="${path_hash}_${key_ts}"
      done

      _MAC_OPS_IDX_KEYS+=("${new_key}")
      _MAC_OPS_IDX_ORIG[${new_key}]="${orig}"
      _MAC_OPS_IDX_TRASH[${new_key}]="${child}"
      _MAC_OPS_IDX_REASON[${new_key}]="reconciled-unindexed"
      _MAC_OPS_IDX_MODULE[${new_key}]="reconcile"
      _MAC_OPS_IDX_TIME[${new_key}]="${now_iso}"
      _MAC_OPS_IDX_SIZE[${new_key}]="${size}"
      _MAC_OPS_IDX_EXPIRE[${new_key}]="${expires_iso}"
      _MAC_OPS_IDX_SOURCE[${new_key}]="reconcile"
      _MAC_OPS_IDX_ORIGTIME[${new_key}]="${orig_iso}"
      _MAC_OPS_RECONCILED_KEYS[${new_key}]=1
      indexed[${child}]=1
      reindexed=$((reindexed + 1))

      mac_ops_log_info "${verb} unindexed trash entry: ${child} (size ${size} bytes, original time ${orig_iso}, expires ${expires_iso})"
    done
  done

  # --- 5. Persist, then keep the processed temp files for recovery ---
  local changed=$((reindexed + recovered))
  local write_ok=true
  if [[ $((changed + dropped)) -gt 0 ]]; then
    if ! _mac_ops_index_write; then
      write_ok=false
    fi
  fi
  if [[ ${changed} -gt 0 ]]; then
    mac_ops_log_warn "Reconcile: ${reindexed} unindexed and ${recovered} recovered trash entries indexed with a fresh retention period (not purged in this pass)"
  fi
  if [[ ${dropped} -gt 0 ]]; then
    mac_ops_log_warn "Reconcile: ${dropped} index records dropped (trash path no longer exists)"
  fi

  local tmp_file
  if [[ "${write_ok}" == true ]]; then
    for tmp_file in "${_MAC_OPS_RECOVERY_FILES[@]}"; do
      _mac_ops_trash_keep_recovery_file "${tmp_file}" || true
    done
  fi

  REPLY="${changed}"
  return 0
}

# -----------------------------------------------------------------------------
# Reconcile the trash directory with the index (see above). Deletes nothing;
# re-indexed entries expire through the normal purge after a full retention
# period from now.
# Usage: _mac_ops_trash_reconcile
# -----------------------------------------------------------------------------
_mac_ops_trash_reconcile() {
  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Reconcile skipped (index lock unavailable)"
    return 1
  fi

  _mac_ops_index_load_locked
  _mac_ops_trash_reconcile_locked

  _mac_ops_index_unlock
  return 0
}

# -----------------------------------------------------------------------------
# Free space (KB) of the volume holding the trash, from df. Result in REPLY
# (empty if df fails).
# -----------------------------------------------------------------------------
_mac_ops_trash_volume_free_kb() {
  setopt LOCAL_OPTIONS NO_PIPE_FAIL
  REPLY=$(df -k "${MAC_OPS_TRASH_DIR}" 2>/dev/null | awk 'NR == 2 { print $4 }') || REPLY=""
  [[ "${REPLY}" =~ ^[0-9]+$ ]] || REPLY=""
  return 0
}

# -----------------------------------------------------------------------------
# Public: free space (KB) of the volume holding the trash. Result in REPLY
# (empty if df fails). Used for the run manifest.
# Usage: mac_ops_trash_volume_free_kb
# -----------------------------------------------------------------------------
mac_ops_trash_volume_free_kb() {
  _mac_ops_trash_volume_free_kb
}

# -----------------------------------------------------------------------------
# Remove empty leftover directories in the trash, deepest first, except an
# indexed trash path (a trashed empty directory must stay restorable) and
# the parent directories of indexed paths. The caller holds the index lock
# and has the index loaded. Not for dry-run.
# -----------------------------------------------------------------------------
_mac_ops_trash_sweep_empty_dirs() {
  setopt LOCAL_OPTIONS NO_ERR_EXIT
  [[ -n "${MAC_OPS_TRASH_DIR}" && -d "${MAC_OPS_TRASH_DIR}" ]] || return 0
  local -A sweep_keep
  local key tp parent d
  for key in "${_MAC_OPS_IDX_KEYS[@]}" "${_MAC_OPS_IDX_QKEYS[@]}"; do
    tp="${_MAC_OPS_IDX_TRASH[${key}]}"
    [[ -n "${tp}" ]] || continue
    sweep_keep[${tp}]=1
    parent="${tp%/*}"
    while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
      sweep_keep[${parent}]=1
      parent="${parent%/*}"
    done
  done
  # rmdir removes only empty directories; repeat so parents emptied by a
  # pass are removed by the next one
  local -i pass removed
  for (( pass = 0; pass < 64; pass++ )); do
    removed=0
    while IFS= read -r -d '' d; do
      [[ -n "${sweep_keep[${d}]+_}" ]] && continue
      rmdir -- "${d}" 2>/dev/null && removed=$((removed + 1))
    done < <(find "${MAC_OPS_TRASH_DIR}" -mindepth 1 -type d -empty -print0 2>/dev/null)
    (( removed == 0 )) && break
  done
  return 0
}

# =============================================================================
# Version state: the mac-ops version that last ran a real purge pass
# =============================================================================

# One line, the version, in ${MAC_OPS_HOME}/.trash-version.state (outside the
# trash, so reconcile never indexes it). Written atomically (temp file in the
# same directory, then rename) by the first real purge pass of a version.
# Missing, unreadable or invalid content means "unknown previous version".
# The current version comes from MAC_OPS_VERSION (set by bin/mac-ops); unset,
# empty or "unknown" turns the check off (the library sourced on its own).

# Set once the check ran in this process (a run purges twice when the disk is
# nearly full: emergency purge, then the normal one)
typeset -gi _MAC_OPS_TRASH_VERSION_CHECKED=0

# -----------------------------------------------------------------------------
# Path of the version state file in REPLY; returns 1 when MAC_OPS_HOME is not
# an absolute path.
# -----------------------------------------------------------------------------
_mac_ops_trash_version_file() {
  REPLY=""
  [[ -n "${MAC_OPS_HOME}" && "${MAC_OPS_HOME}" == /* ]] || return 1
  REPLY="${MAC_OPS_HOME}/.trash-version.state"
  return 0
}

# Is this a version string we write or print? (bounded, no control chars)
_mac_ops_trash_version_valid() {
  local re='^[0-9A-Za-z][0-9A-Za-z._+-]{0,63}$'
  [[ "${1}" =~ ${re} && "${1}" != "unknown" ]]
}

# -----------------------------------------------------------------------------
# Public: the recorded version in REPLY ("" when missing, unreadable or
# invalid). Read-only.
# Usage: mac_ops_trash_recorded_version
# -----------------------------------------------------------------------------
mac_ops_trash_recorded_version() {
  local file line=""
  _mac_ops_trash_version_file || return 0
  file="${REPLY}"
  REPLY=""
  [[ -f "${file}" && -r "${file}" ]] || return 0
  if { IFS= read -r line || [[ -n "${line}" ]]; } < "${file}" 2>/dev/null; then
    _mac_ops_trash_version_valid "${line}" && REPLY="${line}"
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Record <version> as the version that last ran a real purge pass (atomic,
# only inside MAC_OPS_HOME). Returns 1 when it cannot be written.
# -----------------------------------------------------------------------------
_mac_ops_trash_version_record() {
  local version="${1}" file tmp
  _mac_ops_trash_version_valid "${version}" || return 1
  _mac_ops_trash_version_file || return 1
  file="${REPLY}"
  [[ -d "${MAC_OPS_HOME}" ]] || return 1
  # Only a regular file is replaced: "mv" onto a directory would move the
  # temp file into it and report success
  if [[ -L "${file}" ]] || [[ -e "${file}" && ! -f "${file}" ]]; then
    return 1
  fi
  tmp=$(mktemp "${file}.XXXXXX" 2>/dev/null) || return 1
  if print -r -- "${version}" > "${tmp}" 2>/dev/null && mv -f -- "${tmp}" "${file}" 2>/dev/null; then
    return 0
  fi
  rm -f -- "${tmp}" 2>/dev/null
  return 1
}

# -----------------------------------------------------------------------------
# First purge pass of a different version (upgrade, downgrade, or the first
# pass with no recorded version): when the trash holds records, log one WARN
# and send one notification (mac_ops_notify: scheduled runs only) with the
# old and new version, the number of records, how many expire within 24
# hours and the earliest expiry, and postpone every record that this pass
# would purge to 24 hours from now - an upgrade is never the moment something
# disappears. Each record is postponed for a version change at most once: the
# postponement sets "version_postponed" on it, and a record that carries it
# is purged normally when due by every later pass, whatever version runs it
# (a failed version record or two alternating versions therefore cannot
# postpone it again). The WARN and the notification are sent only when this
# pass postponed at least one record. Then the version is recorded. Called by mac_ops_trash_expire
# under the index lock, after reconcile and before anything is purged; the
# postponed records are written before the version is recorded.
# Dry-run: the WARN says what would happen, the postponement is applied in
# memory only (the preview then matches the real pass), nothing is written
# and nothing is notified. When the postponed records cannot be written,
# only those due less than 24 hours ago are kept, in memory for this pass,
# with an ERROR and no notice. Returns 1 (the caller then purges nothing)
# only when the postponement time cannot be computed.
# Usage: _mac_ops_trash_version_check_locked <now_epoch>
# -----------------------------------------------------------------------------
_mac_ops_trash_version_check_locked() {
  local now_epoch="${1}"
  local cur="${MAC_OPS_VERSION:-}"
  _mac_ops_trash_version_valid "${cur}" || return 0
  (( _MAC_OPS_TRASH_VERSION_CHECKED == 0 )) || return 0
  local dry=false prefix=""
  if _mac_ops_is_dry_run; then
    dry=true
    prefix="[DRY_RUN] "
  fi

  mac_ops_trash_recorded_version
  local prev="${REPLY}"
  if [[ "${prev}" == "${cur}" ]]; then
    [[ "${dry}" == true ]] || _MAC_OPS_TRASH_VERSION_CHECKED=1
    return 0
  fi

  local count=${#_MAC_OPS_IDX_KEYS[@]} notice=""
  if (( count > 0 )); then
    _mac_ops_trash_retention_hours
    local retention_s=$(( REPLY * 3600 ))
    local max_epoch=$(( now_epoch + MAC_OPS_TRASH_MAX_RETENTION_HOURS * 3600 ))
    local floor_epoch=$(( now_epoch + 86400 ))
    local floor_iso earliest_iso="" now_iso key e
    local -i postponed=0 within=0 earliest=0 again=0
    local -A old_expire old_epoch
    local -a postponed_keys
    _mac_ops_epoch_to_iso "${floor_epoch}"
    floor_iso="${REPLY}"
    _mac_ops_epoch_to_iso "${now_epoch}"
    now_iso="${REPLY}"
    if [[ -z "${floor_iso}" ]]; then
      mac_ops_log_error "Purge skipped: mac-ops changed from ${prev:-an unknown earlier version} to ${cur} and the postponement time cannot be computed"
      return 1
    fi
    for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
      _mac_ops_iso_to_epoch "${_MAC_OPS_IDX_EXPIRE[${key}]}"
      e="${REPLY}"
      if [[ -n "${_MAC_OPS_RECONCILED_KEYS[${key}]+_}" ]]; then
        # Indexed by this pass's reconcile: never purged in this pass
        :
      elif [[ -z "${e}" ]] || (( e > max_epoch )); then
        # Re-stamped by the purge pass with a fresh retention period
        e=$(( now_epoch + retention_s ))
      elif (( e <= now_epoch )) && [[ -n "${_MAC_OPS_IDX_VPOSTPONED[${key}]}" ]]; then
        # Due now, already postponed once for a version change: purged now
        again=$((again + 1))
        continue
      elif (( e <= now_epoch )); then
        # Due now: postponed, once
        old_expire[${key}]="${_MAC_OPS_IDX_EXPIRE[${key}]}"
        old_epoch[${key}]=${e}
        postponed_keys+=("${key}")
        _MAC_OPS_IDX_EXPIRE[${key}]="${floor_iso}"
        _MAC_OPS_IDX_VPOSTPONED[${key}]="${now_iso:-${floor_iso}}"
        e=${floor_epoch}
        postponed=$((postponed + 1))
      fi
      [[ -n "${e}" ]] || continue
      (( e <= floor_epoch )) && within=$((within + 1))
      if (( earliest == 0 || e < earliest )); then
        earliest=${e}
      fi
    done
    if (( earliest > 0 )); then
      _mac_ops_epoch_to_iso "${earliest}"
      earliest_iso="${REPLY}"
    fi

    if [[ "${dry}" != true && ${postponed} -gt 0 ]] && ! _mac_ops_index_write; then
      # Not saved (a full disk, for one). Bounded so that a write that keeps
      # failing cannot stop purging: only records that became due less than
      # 24 hours ago (by their own expire_after) stay postponed, in memory
      # and for this pass only; the others are purged as before this
      # postponement existed. No notice (it would repeat every pass), the
      # version is not recorded, and the next pass checks again.
      local -i held=0
      for key in "${postponed_keys[@]}"; do
        if (( now_epoch - old_epoch[${key}] < 86400 )); then
          held=$((held + 1))
        else
          _MAC_OPS_IDX_EXPIRE[${key}]="${old_expire[${key}]}"
          _MAC_OPS_IDX_VPOSTPONED[${key}]=""
        fi
      done
      mac_ops_log_error "mac-ops changed from ${prev:-an unknown earlier version} to ${cur} and the postponement of ${postponed} due trash records could not be saved: ${held} due less than 24 hours ago are kept in this pass, $((postponed - held)) are purged"
      return 0
    fi

    if (( postponed > 0 )); then
      local verb="are" summary
      [[ "${dry}" == true ]] && verb="would be"
      summary="mac-ops changed from ${prev:-an unknown earlier version} to ${cur}: the trash holds ${count} records, ${within} expire within the next 24 hours (earliest ${earliest_iso:-unknown}); ${postponed} due now ${verb} kept until ${floor_iso}"
      if (( again > 0 )); then
        summary+="; ${again} due now were already postponed once and are purged"
      fi
      mac_ops_log_warn "${prefix}${summary}. See 'mac-ops list-trash'; 'mac-ops restore <path>' puts an item back"
      notice="${summary}"
    fi
  fi

  [[ "${dry}" == true ]] && return 0
  # Done for this process (the postponement, if any, is on disk)
  _MAC_OPS_TRASH_VERSION_CHECKED=1
  if ! _mac_ops_trash_version_record "${cur}"; then
    # Logged once per pass that tries; records postponed above stay
    # postponed (on disk) and carry the marker, so the next pass cannot
    # postpone them again. No notification: with the version unrecorded
    # every pass is a "new version" pass, and records that become due later
    # would notify hour after hour (the WARN stays in the log)
    mac_ops_log_error "Cannot record the mac-ops version in ${MAC_OPS_HOME}/.trash-version.state; the next purge pass checks it again (records are postponed at most once)"
    return 0
  fi
  # Notified only once the postponement is saved and the version recorded
  if [[ -n "${notice}" ]] && (( ${+functions[mac_ops_notify]} )); then
    mac_ops_notify "Mac-Ops Trash Retention" "${notice}. See mac-ops list-trash."
  fi
  return 0
}

# =============================================================================
# Long-gap guard: the time of the previous real purge pass
# =============================================================================

# Expiry is wall-clock time. When the previous real purge pass ran more than
# this many hours ago (the Mac was off or asleep for days, or the clock jumped
# forward) and that pass would purge more than half of all records at once,
# the due records are kept 24 more hours, once per record.
typeset -gi MAC_OPS_TRASH_GAP_GUARD_HOURS=48

# -----------------------------------------------------------------------------
# Path of the pass-time state file in REPLY (${MAC_OPS_HOME}/.trash-purge.state,
# one line: the epoch of the last real purge pass); 1 when MAC_OPS_HOME is not
# an absolute path.
# -----------------------------------------------------------------------------
_mac_ops_trash_pass_file() {
  REPLY=""
  [[ -n "${MAC_OPS_HOME}" && "${MAC_OPS_HOME}" == /* ]] || return 1
  REPLY="${MAC_OPS_HOME}/.trash-purge.state"
  return 0
}

# -----------------------------------------------------------------------------
# Epoch of the previous real purge pass in REPLY ("" when missing, unreadable
# or not a number). Read-only.
# -----------------------------------------------------------------------------
_mac_ops_trash_pass_read() {
  local file line=""
  _mac_ops_trash_pass_file || return 0
  file="${REPLY}"
  REPLY=""
  [[ -f "${file}" && -r "${file}" ]] || return 0
  if { IFS= read -r line || [[ -n "${line}" ]]; } < "${file}" 2>/dev/null; then
    [[ "${line}" =~ ^[0-9]{1,12}$ ]] && REPLY="${line}"
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Record <epoch> as the time of the last real purge pass (atomic, only a
# regular file is replaced). Returns 1 when it cannot be written.
# -----------------------------------------------------------------------------
_mac_ops_trash_pass_record() {
  local epoch="${1}" file tmp
  [[ "${epoch}" =~ ^[0-9]{1,12}$ ]] || return 1
  _mac_ops_trash_pass_file || return 1
  file="${REPLY}"
  [[ -d "${MAC_OPS_HOME}" ]] || return 1
  if [[ -L "${file}" ]] || [[ -e "${file}" && ! -f "${file}" ]]; then
    return 1
  fi
  tmp=$(mktemp "${file}.XXXXXX" 2>/dev/null) || return 1
  if print -r -- "${epoch}" > "${tmp}" 2>/dev/null && mv -f -- "${tmp}" "${file}" 2>/dev/null; then
    return 0
  fi
  rm -f -- "${tmp}" 2>/dev/null
  return 1
}

# -----------------------------------------------------------------------------
# Long-gap guard. When the previous real purge pass (its recorded time) was
# more than MAC_OPS_TRASH_GAP_GUARD_HOURS ago and more than half of all
# records are due in this pass, every due record that carries no
# "gap_postponed" mark is kept until 24 hours from now and marked, with one
# WARN. It only ever moves expire_after of a record that is due now to a
# later time, at most once per record, so nothing is purged earlier than
# without it. Off (nothing changes) when the recorded time is missing,
# invalid or in the future, when the trash is empty, or when the postponed
# records cannot be written (then they are purged as before). Records indexed
# by this pass's reconcile are never due in it and are not counted as due.
# Dry-run: applied in memory only (the preview then matches the real pass),
# the WARN says so. Called by mac_ops_trash_expire under the index lock,
# after the version check and before anything is purged.
# Usage: _mac_ops_trash_gap_check_locked <now_epoch>
# -----------------------------------------------------------------------------
_mac_ops_trash_gap_check_locked() {
  local now_epoch="${1}"
  [[ "${now_epoch}" =~ ^[0-9]+$ ]] || return 0
  _mac_ops_trash_pass_read
  local prev="${REPLY}"
  [[ -n "${prev}" ]] || return 0
  (( prev <= now_epoch )) || return 0
  local -i gap=$(( now_epoch - prev ))
  (( gap > MAC_OPS_TRASH_GAP_GUARD_HOURS * 3600 )) || return 0
  local -i total=${#_MAC_OPS_IDX_KEYS[@]}
  (( total > 0 )) || return 0

  local max_epoch=$(( now_epoch + MAC_OPS_TRASH_MAX_RETENTION_HOURS * 3600 ))
  local key e
  local -i due=0
  local -a cand
  cand=()
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    [[ -n "${_MAC_OPS_RECONCILED_KEYS[${key}]+_}" ]] && continue
    _mac_ops_iso_to_epoch "${_MAC_OPS_IDX_EXPIRE[${key}]}"
    e="${REPLY}"
    # No valid expiry or too far away: re-stamped by the pass, not due
    [[ -n "${e}" ]] || continue
    (( e > max_epoch )) && continue
    (( e <= now_epoch )) || continue
    due=$((due + 1))
    [[ -n "${_MAC_OPS_IDX_GPOSTPONED[${key}]}" ]] || cand+=("${key}")
  done
  (( due * 2 > total && ${#cand[@]} > 0 )) || return 0

  local floor_iso now_iso prev_iso
  _mac_ops_epoch_to_iso "$(( now_epoch + 86400 ))"; floor_iso="${REPLY}"
  _mac_ops_epoch_to_iso "${now_epoch}"; now_iso="${REPLY}"
  _mac_ops_epoch_to_iso "${prev}"; prev_iso="${REPLY}"
  [[ -n "${floor_iso}" && -n "${now_iso}" ]] || return 0

  local -A old_expire
  for key in "${cand[@]}"; do
    old_expire[${key}]="${_MAC_OPS_IDX_EXPIRE[${key}]}"
    _MAC_OPS_IDX_EXPIRE[${key}]="${floor_iso}"
    _MAC_OPS_IDX_GPOSTPONED[${key}]="${now_iso}"
  done

  local summary="The previous purge pass ran $(( gap / 3600 )) hours ago (${prev_iso:-unknown}) and ${due} of ${total} trash records are due at once (the Mac was off or asleep, or the clock jumped forward)"
  if _mac_ops_is_dry_run; then
    mac_ops_log_warn "[DRY_RUN] ${summary}: ${#cand[@]} would be kept until ${floor_iso} (once per record). See 'mac-ops list-trash'"
    return 0
  fi
  if ! _mac_ops_index_write; then
    for key in "${cand[@]}"; do
      _MAC_OPS_IDX_EXPIRE[${key}]="${old_expire[${key}]}"
      _MAC_OPS_IDX_GPOSTPONED[${key}]=""
    done
    mac_ops_log_error "${summary}: their postponement could not be saved, they are purged as due"
    return 0
  fi
  mac_ops_log_warn "${summary}: ${#cand[@]} are kept until ${floor_iso} (once per record). See 'mac-ops list-trash'; 'mac-ops restore <path>' puts an item back"
  return 0
}

# -----------------------------------------------------------------------------
# Retention period in hours: MAC_OPS_TRASH_RETENTION_HOURS, or 72 when it is
# not a number or longer than MAC_OPS_TRASH_MAX_RETENTION_HOURS. REPLY.
# -----------------------------------------------------------------------------
_mac_ops_trash_retention_hours() {
  REPLY="${MAC_OPS_TRASH_RETENTION_HOURS}"
  if [[ ! "${REPLY}" =~ ^[0-9]+$ ]] || (( REPLY > MAC_OPS_TRASH_MAX_RETENTION_HOURS )); then
    REPLY=72
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Permanently delete expired items
# Reconciles the index with the disk first, then deletes entries whose
# expire_after is before the current time - except entries the reconcile of
# this same pass has just indexed. Runs under the index lock.
# Dry-run: logs what would be deleted, changes nothing.
# --all (mac-ops purge --all, after the user confirmed): every record counts
# as due whatever its expiry (refused restores, postponed and not yet expired
# records too), and the version-change and long-gap postponements are not
# applied. Everything else is the same pass: reconcile first (entries it
# indexes are still kept), live entries below a path still block it, the
# physical path check, a failed deletion keeps its records.
# Usage: mac_ops_trash_expire [--all]
# -----------------------------------------------------------------------------
mac_ops_trash_expire() {
  local now_epoch
  now_epoch=$(date +%s)
  local deleted_count=0
  local failed_count=0
  local purged_bytes=0
  local dry=false
  local all=false
  if _mac_ops_is_dry_run; then
    dry=true
  fi
  if [[ "${1:-}" == "--all" ]]; then
    all=true
  fi

  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Purge skipped (index lock unavailable)"
    return 1
  fi

  _mac_ops_index_load_locked

  # Drop empty leftover directories, then pick up entries the index lost
  if [[ "${dry}" == true ]]; then
    mac_ops_log_info "[DRY_RUN] Will remove empty directories in ${MAC_OPS_TRASH_DIR}"
  else
    _mac_ops_trash_sweep_empty_dirs
  fi
  _mac_ops_trash_reconcile_locked

  # Both postponements keep due records longer; --all deletes every record
  if [[ "${all}" != true ]]; then
    # First pass of a different mac-ops version: notice, postpone what is due
    if ! _mac_ops_trash_version_check_locked "${now_epoch}"; then
      _mac_ops_index_unlock
      return 1
    fi
    # Days since the previous pass and most records due at once: postpone once
    _mac_ops_trash_gap_check_locked "${now_epoch}"
  fi

  _mac_ops_trash_volume_free_kb
  local free_before_kb="${REPLY}"

  local verb_prefix=""
  [[ "${dry}" == true ]] && verb_prefix="[DRY_RUN] "

  # Collect keys to remove (cannot modify arrays during iteration)
  local remove_keys=()
  local key
  local expires_at=""
  local expires_epoch=""
  local trash_path=""
  local size_bytes=0

  # A trash path may be shared by several records (older versions reused the
  # path of an entry whose directory had disappeared) and an entry may hold
  # another indexed entry inside it (older versions nested a re-trashed child
  # into its parent's entry). A path is deleted only when EVERY record that
  # owns it has expired, and never while a live record sits underneath it.
  local -A path_keys path_live path_expire blocked_by
  local -a path_order
  local parent=""

  # A record with an empty or unparsable expire_after, or one that expires
  # more than MAC_OPS_TRASH_MAX_RETENTION_HOURS from now, would stay live (and
  # postpone its parent) forever: it is re-stamped with a fresh retention
  # period from now (never treated as already expired) and the index is
  # written, so the next pass counts from this stamp.
  _mac_ops_trash_retention_hours
  local retention_h="${REPLY}"
  local max_epoch=$(( now_epoch + MAC_OPS_TRASH_MAX_RETENTION_HOURS * 3600 ))
  local restamp_iso="" restamp_why=""
  local -i restamped=0
  _mac_ops_epoch_to_iso "$(( now_epoch + retention_h * 3600 ))"
  restamp_iso="${REPLY}"

  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    trash_path="${_MAC_OPS_IDX_TRASH[${key}]}"
    # (records without a trash path are dropped by the reconcile above)
    [[ -n "${trash_path}" ]] || continue
    if [[ -z "${path_keys[${trash_path}]+_}" ]]; then
      path_order+=("${trash_path}")
      path_keys[${trash_path}]=""
    fi
    path_keys[${trash_path}]+="${key} "

    expires_at="${_MAC_OPS_IDX_EXPIRE[${key}]}"
    # Found by this pass's reconcile: it gets its full retention period.
    if [[ -n "${_MAC_OPS_RECONCILED_KEYS[${key}]+_}" ]]; then
      path_live[${trash_path}]=1
      continue
    fi
    # purge --all: due whatever its expiry (no re-stamp either)
    if [[ "${all}" == true ]]; then
      [[ -n "${path_expire[${trash_path}]}" ]] || path_expire[${trash_path}]="${expires_at:-none}"
      continue
    fi
    # Convert ISO8601 (UTC) -> epoch. Without -u the "Z" time would be read as
    # local time and items would expire early/late by the UTC offset.
    expires_epoch=""
    if [[ -n "${expires_at}" ]]; then
      expires_epoch=$(date -u -jf '%Y-%m-%dT%H:%M:%SZ' "${expires_at}" '+%s' 2>/dev/null) || expires_epoch=""
      [[ "${expires_epoch}" =~ ^[0-9]+$ ]] || expires_epoch=""
    fi
    restamp_why=""
    if [[ -z "${expires_epoch}" ]]; then
      restamp_why="no valid expire_after ('${expires_at}')"
    elif (( expires_epoch > max_epoch )); then
      restamp_why="expire_after ${expires_at} is more than ${MAC_OPS_TRASH_MAX_RETENTION_HOURS} hours away"
    fi
    if [[ -n "${restamp_why}" && -n "${restamp_iso}" ]]; then
      mac_ops_log_warn "${verb_prefix}Trash record ${key} has ${restamp_why}: given a fresh retention period until ${restamp_iso} (${trash_path})"
      _MAC_OPS_IDX_EXPIRE[${key}]="${restamp_iso}"
      restamped=$((restamped + 1))
      path_live[${trash_path}]=1
      continue
    fi
    if [[ -z "${expires_epoch}" || ${now_epoch} -lt ${expires_epoch} ]]; then
      path_live[${trash_path}]=1
    elif [[ -z "${path_expire[${trash_path}]}" || "${expires_at}" > "${path_expire[${trash_path}]}" ]]; then
      path_expire[${trash_path}]="${expires_at}"
    fi
  done

  # Parent directories of every live path are blocked
  for trash_path in "${path_order[@]}"; do
    [[ -n "${path_live[${trash_path}]+_}" && -n "${trash_path}" ]] || continue
    parent="${trash_path%/*}"
    while [[ "${parent}" == "${MAC_OPS_TRASH_DIR}/"* ]]; do
      [[ -z "${blocked_by[${parent}]+_}" ]] && blocked_by[${parent}]="${trash_path}"
      parent="${parent%/*}"
    done
  done

  local -a path_key_list
  for trash_path in "${path_order[@]}"; do
    [[ -n "${path_live[${trash_path}]+_}" ]] && continue
    path_key_list=(${=path_keys[${trash_path}]})
    expires_at="${path_expire[${trash_path}]}"
    size_bytes="${_MAC_OPS_IDX_SIZE[${path_key_list[1]}]:-0}"

    if [[ -n "${blocked_by[${trash_path}]+_}" ]]; then
      mac_ops_log_info "${verb_prefix}Expired trash entry postponed, it holds a live entry: ${trash_path} (live: ${blocked_by[${trash_path}]})"
      continue
    fi

    # Guard: a canonical path strictly inside MAC_OPS_TRASH_DIR whose parent
    # resolves inside it (no symlink redirects the rm -rf). The index load
    # already quarantined lexically invalid paths; this re-checks right
    # before deleting.
    if ! _mac_ops_trash_path_physical_ok "${trash_path}"; then
      failed_count=$((failed_count + 1))
      mac_ops_log_warn "${verb_prefix}Expired trash entry NOT deleted, its path does not resolve inside ${MAC_OPS_TRASH_DIR}: ${trash_path} (kept in index)"
      continue
    fi

    if [[ "${dry}" == true ]]; then
      mac_ops_log_info "[DRY_RUN] Will permanently delete: ${trash_path} (${size_bytes} bytes, expired ${expires_at}, ${#path_key_list[@]} records)"
      purged_bytes=$((purged_bytes + size_bytes))
      deleted_count=$((deleted_count + 1))
      continue
    fi

    # Permanently delete trash file
    if [[ -e "${trash_path}" || -L "${trash_path}" ]]; then
      rm -rf -- "${trash_path}" 2>/dev/null || true
      if [[ -e "${trash_path}" || -L "${trash_path}" ]]; then
        # Keep the index records: dropping them would leave the item on disk
        # with nothing left to purge or list it
        failed_count=$((failed_count + 1))
        mac_ops_log_warn "Could not delete expired trash item (kept in index, will retry): ${trash_path}"
        continue
      fi
      purged_bytes=$((purged_bytes + size_bytes))
    fi

    remove_keys+=("${path_key_list[@]}")
    deleted_count=$((deleted_count + 1))
  done

  # Remove expired entries from index (and persist re-stamped records)
  if [[ ${#remove_keys[@]} -gt 0 ]]; then
    _mac_ops_index_forget "${remove_keys[@]}"
  fi
  if [[ ${#remove_keys[@]} -gt 0 || ${restamped} -gt 0 ]]; then
    _mac_ops_index_write || true
  fi
  # Time of this real pass, for the next pass's long-gap guard. A failure
  # leaves the guard on the older time, so every pass may look like a long
  # gap: still at most one postponement per record. One ERROR per pass.
  if [[ "${dry}" != true ]] && ! _mac_ops_trash_pass_record "${now_epoch}"; then
    _mac_ops_trash_pass_file
    mac_ops_log_error "Cannot record the purge pass time in ${REPLY:-MAC_OPS_HOME} (not a regular writable file); the next pass may treat every pass as a long gap (each trash record is postponed at most once)"
  fi

  # Clean up empty directories
  if [[ "${dry}" != true ]]; then
    _mac_ops_trash_sweep_empty_dirs
  fi

  _mac_ops_index_unlock

  local purged_mb=$((purged_bytes / 1048576))
  if [[ "${dry}" == true ]]; then
    mac_ops_log_info "[DRY_RUN] Expiration preview: ${deleted_count} items would be deleted (${purged_mb}MB by index size)"
    return 0
  fi

  # Report: the indexed size is a du figure taken at move time, not
  # necessarily what the volume gets back (APFS clones share blocks,
  # snapshots can pin them). The df delta is the measured change.
  _mac_ops_trash_volume_free_kb
  local free_after_kb="${REPLY}"
  local df_note="free space change unavailable"
  if [[ -n "${free_before_kb}" && -n "${free_after_kb}" ]]; then
    local delta_kb=$((free_after_kb - free_before_kb))
    if [[ ${delta_kb} -ge 0 ]]; then
      df_note="free space +$((delta_kb / 1024))MB by df"
    else
      df_note="free space -$(( (0 - delta_kb) / 1024 ))MB by df"
    fi
  fi

  local done_label="Expiration completed"
  [[ "${all}" == true ]] && done_label="Purge --all completed"
  mac_ops_log_info "${done_label}: ${deleted_count} items deleted (${purged_mb}MB by index size, ${df_note}), ${failed_count} failed"
  return 0
}

# -----------------------------------------------------------------------------
# Print what "mac-ops purge --all" would delete: count, indexed size, size on
# disk, oldest and newest item. Read-only (no lock, writes nothing). The keys
# shown are left in MAC_OPS_TRASH_SUMMARY_KEYS, the count in REPLY.
# -----------------------------------------------------------------------------
typeset -ga MAC_OPS_TRASH_SUMMARY_KEYS
mac_ops_trash_purge_all_summary() {
  local key="" moved="" size=0 e=""
  local oldest="" newest="" oldest_key="" newest_key=""
  local -i count=0 total=0 refused=0 not_due=0
  local now_epoch on_disk=0
  now_epoch=$(date +%s)

  _mac_ops_index_read
  MAC_OPS_TRASH_SUMMARY_KEYS=("${_MAC_OPS_IDX_KEYS[@]}")
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    count=$((count + 1))
    size="${_MAC_OPS_IDX_SIZE[${key}]:-0}"
    [[ "${size}" =~ ^[0-9]+$ ]] || size=0
    total=$((total + size))
    [[ -n "${_MAC_OPS_IDX_REFUSED[${key}]}" ]] && refused=$((refused + 1))
    _mac_ops_iso_to_epoch "${_MAC_OPS_IDX_EXPIRE[${key}]}"
    e="${REPLY}"
    if [[ -z "${e}" ]] || (( e > now_epoch )); then
      not_due=$((not_due + 1))
    fi
    moved="${_MAC_OPS_IDX_TIME[${key}]}"
    if [[ -z "${oldest_key}" || "${moved}" < "${oldest}" ]]; then
      oldest="${moved}" oldest_key="${key}"
    fi
    if [[ -z "${newest_key}" || "${moved}" > "${newest}" ]]; then
      newest="${moved}" newest_key="${key}"
    fi
  done

  REPLY="${count}"
  if (( count == 0 )); then
    print "Trash is empty: nothing to delete."
    return 0
  fi
  on_disk=$(mac_ops_get_dir_size "${MAC_OPS_TRASH_DIR}") || true
  [[ "${on_disk}" =~ ^[0-9]+$ ]] || on_disk=0

  print "=== mac-ops purge --all ==="
  print "Items:   ${count} (${not_due} not expired yet, ${refused} restore refused)"
  print "Size:    $(_mac_ops_human_size "${total}") (indexed), $(_mac_ops_human_size "${on_disk}") on disk"
  print -r -- "Oldest:  ${oldest:-unknown}  ${_MAC_OPS_IDX_ORIG[${oldest_key}]}"
  print -r -- "Newest:  ${newest:-unknown}  ${_MAC_OPS_IDX_ORIG[${newest_key}]}"
  if [[ ${#_MAC_OPS_IDX_QKEYS[@]} -gt 0 ]]; then
    print "Not included: ${#_MAC_OPS_IDX_QKEYS[@]} ignored index record(s) (see mac-ops status)."
  fi
  print ""
  print "This permanently deletes EVERY item above, not only expired ones:"
  print "items that have not expired yet, items whose restore was refused (their"
  print "original location exists again) and items kept past their expiry are"
  print "deleted too. Nothing can be restored afterwards."
  REPLY="${count}"
  return 0
}

# -----------------------------------------------------------------------------
# After "purge --all": report what is still in the trash. A confirmed key
# (one of the arguments) that is still indexed was not deleted (return 1);
# any other key was indexed by the pass's reconcile and is kept.
# Usage: mac_ops_trash_purge_all_left <confirmed key>...
# -----------------------------------------------------------------------------
mac_ops_trash_purge_all_left() {
  local key=""
  local -i left=0 found=0
  local -A present=()

  _mac_ops_index_read
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    present[${key}]=1
  done
  for key in "$@"; do
    [[ -n "${present[${key}]+_}" ]] && left=$((left + 1))
  done
  found=$(( ${#_MAC_OPS_IDX_KEYS[@]} - left ))
  if (( found > 0 )); then
    mac_ops_log_info "${found} item(s) found in the trash but not in the index were indexed by this pass and kept (they were not in the list above); run 'mac-ops purge --all' again to delete them"
  fi
  if (( left > 0 )); then
    mac_ops_log_error "${left} of the confirmed item(s) could not be deleted and are still in the trash (see the messages above, and 'mac-ops list-trash')"
    return 1
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Restore from trash to original location (under the index lock)
# Usage: mac_ops_trash_restore <original_path>
# -----------------------------------------------------------------------------
mac_ops_trash_restore() {
  local original_path="${1}"

  if [[ -z "${original_path}" ]]; then
    mac_ops_log_error "Usage: mac_ops_trash_restore <original_path>"
    return 1
  fi

  # Convert to an absolute, lexically normalized path (it may not exist):
  # the index stores normalized original paths
  original_path="${original_path:a}"

  # Search index by sha256 prefix of original path
  local path_hash
  path_hash=$(print -n "${original_path}" | shasum -a 256 | cut -d' ' -f1)

  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Restore skipped (index lock unavailable): ${original_path}"
    return 1
  fi

  _mac_ops_index_load_locked

  local found_key=""
  local latest_ts=0
  local key
  local key_ts=""

  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    # Match keys that start with the path hash
    if [[ "${key}" == "${path_hash}_"* ]]; then
      # Extract timestamp from key suffix
      key_ts="${key#${path_hash}_}"
      if [[ "${key_ts}" =~ ^[0-9]+$ && ${key_ts} -gt ${latest_ts} ]]; then
        latest_ts=${key_ts}
        found_key="${key}"
      fi
    fi
  done

  if [[ -z "${found_key}" ]]; then
    _mac_ops_index_unlock
    mac_ops_log_error "Cannot find item to restore: ${original_path}"
    return 1
  fi

  local rc=0
  _mac_ops_trash_restore_key_locked "${found_key}" "${original_path}" || rc=1
  _mac_ops_index_unlock
  return ${rc}
}

# -----------------------------------------------------------------------------
# Restore every item of a run that is still in the trash (index records with
# that run ID), newest move first, each through the single-item restore,
# under one index lock for the whole batch. An item whose original location
# exists again is refused. Prints one line per item and a summary; the
# summary counts <recorded> - (items found) as no longer in the trash, except
# items whose record of this run is quarantined (its trash path is damaged;
# the file may still be in the trash, re-indexed without the run tag): those
# are named and counted as held by an ignored index record, never restored
# here. Honours dry-run. Returns 1 when any item was refused or failed.
# Usage: mac_ops_trash_restore_run <run-id> <items recorded for the run>
# -----------------------------------------------------------------------------
mac_ops_trash_restore_run() {
  local run_id="${1}"
  if [[ -z "${run_id}" || ! "${2:-}" =~ ^[0-9]+$ ]]; then
    mac_ops_log_error "Usage: mac_ops_trash_restore_run <run-id> <items recorded for the run>"
    return 1
  fi
  local recorded="${2}"

  if ! _mac_ops_index_lock; then
    mac_ops_log_error "Restore skipped (index lock unavailable): run ${run_id}"
    return 1
  fi
  _mac_ops_index_load_locked

  local -a keys
  local key
  keys=()
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    [[ "${_MAC_OPS_IDX_RUNID[${key}]}" == "${run_id}" ]] && keys+=("${key}")
  done

  # Quarantined records of this run: never acted on, only reported
  local -i ignored=0
  for key in "${_MAC_OPS_IDX_QKEYS[@]}"; do
    [[ "${_MAC_OPS_IDX_RUNID[${key}]}" == "${run_id}" ]] || continue
    ignored=$((ignored + 1))
    print -r -- "SKIPPED (ignored index record, not restored by --run): ${_MAC_OPS_IDX_ORIG[${key}]}"
  done

  # Newest move first: when a run moved X/sub and later X, X is restored
  # before X/sub, so restoring X/sub does not create X and refuse it
  local restored=0 refused=0 failed=0 gone=0 orig i
  for (( i = ${#keys}; i >= 1; i-- )); do
    key="${keys[i]}"
    orig="${_MAC_OPS_IDX_ORIG[${key}]}"
    if _mac_ops_trash_restore_key_locked "${key}"; then
      restored=$((restored + 1))
      if [[ "${REPLY}" == "dry-run" ]]; then
        print -r -- "WOULD RESTORE: ${orig}"
      else
        print -r -- "RESTORED: ${orig}"
      fi
    else
      case "${REPLY}" in
        exists)  refused=$((refused + 1)); print -r -- "REFUSED (destination exists): ${orig}" ;;
        unsafe)  refused=$((refused + 1)); print -r -- "REFUSED (unsafe path): ${orig}" ;;
        missing) gone=$((gone + 1)); print -r -- "SKIPPED (no longer in the trash): ${orig}" ;;
        *)       failed=$((failed + 1)); print -r -- "FAILED: ${orig}" ;;
      esac
    fi
  done
  _mac_ops_index_unlock

  local not_in_trash=$(( recorded - ${#keys} - ignored ))
  (( not_in_trash < 0 )) && not_in_trash=0
  gone=$((gone + not_in_trash))
  local verb="restored" held=""
  [[ "${MAC_OPS_DRY_RUN}" == "true" ]] && verb="would be restored"
  if (( ignored == 1 )); then
    held=", 1 held by an ignored index record (see the WARN in the log; once a purge pass has re-indexed its file, 'mac-ops restore <path>' restores it by path)"
  elif (( ignored > 1 )); then
    held=", ${ignored} held by ignored index records (see the WARN in the log; once a purge pass has re-indexed their files, 'mac-ops restore <path>' restores them by path)"
  fi
  print -r -- "Run ${run_id}: ${restored} ${verb}, ${refused} refused, ${failed} failed, ${gone} no longer in the trash${held}"
  mac_ops_log_info "Restore of run ${run_id}: ${restored} ${verb}, ${refused} refused, ${failed} failed, ${gone} no longer in the trash${held}"
  (( refused == 0 && failed == 0 ))
}

# -----------------------------------------------------------------------------
# A restore of <key> was refused because its original location exists again:
# the trashed copy may be the only one holding the user's data, so it must not
# expire unnoticed. Its expire_after is set to a full retention period from
# now unless it is already later (never shortened) or not a valid time (the
# next purge pass re-stamps that one with a retention period from the pass,
# which is later still; it is left alone), "restore_refused" records
# the time of this refusal, the index is written, and a WARN says until when
# the copy is kept and where it is. Every refusal re-extends from that moment;
# nothing holds a record forever. No-op when the copy is no longer in the
# trash. Dry-run: says what would be kept, changes nothing. The caller holds
# the index lock and has loaded the index.
# Usage: _mac_ops_trash_keep_refused_locked <key> <original_path>
# -----------------------------------------------------------------------------
_mac_ops_trash_keep_refused_locked() {
  local key="${1}" orig="${2}"
  local tp="${_MAC_OPS_IDX_TRASH[${key}]}"
  [[ -n "${tp}" ]] || return 0
  [[ -e "${tp}" || -L "${tp}" ]] || return 0

  local now_epoch
  now_epoch=$(date +%s)
  _mac_ops_trash_retention_hours
  local new_epoch=$(( now_epoch + REPLY * 3600 ))
  local cur="${_MAC_OPS_IDX_EXPIRE[${key}]}" cur_epoch keep_iso new_expire
  _mac_ops_iso_to_epoch "${cur}"
  cur_epoch="${REPLY}"
  _mac_ops_epoch_to_iso "${new_epoch}"
  [[ -n "${REPLY}" ]] || return 0
  if [[ -z "${cur_epoch}" ]]; then
    # No valid expiry: the next purge pass gives it a fresh retention period
    # from that pass, which is later than one from now; left alone
    new_expire="${cur}"
    keep_iso="at least ${REPLY}"
  elif (( cur_epoch >= new_epoch )); then
    new_expire="${cur}"
    keep_iso="${cur}"
  else
    new_expire="${REPLY}"
    keep_iso="${REPLY}"
  fi

  if _mac_ops_is_dry_run; then
    mac_ops_log_info "[DRY_RUN] Restore refused: the trashed copy would be kept until ${keep_iso}: ${tp}"
    return 0
  fi

  local old_refused="${_MAC_OPS_IDX_REFUSED[${key}]}"
  _MAC_OPS_IDX_EXPIRE[${key}]="${new_expire}"
  _mac_ops_epoch_to_iso "${now_epoch}"
  _MAC_OPS_IDX_REFUSED[${key}]="${REPLY}"
  if ! _mac_ops_index_write; then
    _MAC_OPS_IDX_EXPIRE[${key}]="${cur}"
    _MAC_OPS_IDX_REFUSED[${key}]="${old_refused}"
    mac_ops_log_error "Restore refused and its retention extension could not be saved; the trashed copy still expires at ${cur:-<unknown>}: ${tp}"
    return 0
  fi
  mac_ops_log_warn "Restore refused: the trashed copy is kept until ${keep_iso}: ${tp} (compare it with ${orig} by hand; to restore it, move ${orig} aside and run 'mac-ops restore ${orig}' again)"
  return 0
}

# -----------------------------------------------------------------------------
# Restore one index entry to its original path. The caller holds the index
# lock and has loaded the index. Refuses when the destination exists.
# Usage: _mac_ops_trash_restore_key_locked <key> [original_path]
# REPLY: restored | dry-run | missing (no longer in the trash) | exists
#        (destination exists, refused) | unsafe (the original path or the
#        trash path is not safe to act on, refused) | failed.
#        Returns 0 for restored/dry-run.
# The original path comes from the on-disk index and is not trusted: it must
# pass _mac_ops_trash_restore_target_ok, and the trash path must resolve
# inside the trash, before any directory is created or anything is moved.
# -----------------------------------------------------------------------------
_mac_ops_trash_restore_key_locked() {
  local found_key="${1}"
  local original_path="${2:-${_MAC_OPS_IDX_ORIG[${1}]}}"
  local trash_path="${_MAC_OPS_IDX_TRASH[${found_key}]}"

  if ! _mac_ops_trash_restore_target_ok "${original_path}"; then
    mac_ops_log_error "Restore refused, unsafe original path (${REPLY}): ${original_path}"
    REPLY="unsafe"
    return 1
  fi
  if [[ -n "${trash_path}" ]] && ! _mac_ops_trash_path_physical_ok "${trash_path}"; then
    mac_ops_log_error "Restore refused, trash path does not resolve inside ${MAC_OPS_TRASH_DIR}: ${trash_path}"
    REPLY="unsafe"
    return 1
  fi

  if [[ -z "${trash_path}" ]] || [[ ! -e "${trash_path}" && ! -L "${trash_path}" ]]; then
    mac_ops_log_error "Trash file does not exist: ${trash_path}"
    # Remove dangling entry
    _mac_ops_index_forget "${found_key}"
    _mac_ops_index_write || true
    REPLY="missing"
    return 1
  fi

  # Abort if file already exists at original location
  if [[ -e "${original_path}" || -L "${original_path}" ]]; then
    mac_ops_log_error "File already exists at original location: ${original_path}"
    _mac_ops_trash_keep_refused_locked "${found_key}" "${original_path}"
    REPLY="exists"
    return 1
  fi

  if _mac_ops_is_dry_run; then
    mac_ops_log_info "[DRY_RUN] Will restore: ${trash_path} -> ${original_path}"
    REPLY="dry-run"
    return 0
  fi

  # Create parent directory of original location
  local restore_parent="${original_path:h}"
  if [[ ! -d "${restore_parent}" ]]; then
    mkdir -p "${restore_parent}" 2>/dev/null || true
  fi

  # Execute restore. The destination may appear between the check above and
  # the move: "mv -n" never overwrites, and the outcome is classified by the
  # state afterwards (not by mv's exit status). A directory (or a link to
  # one) that appeared would receive the item inside it: moved back, refused.
  local item_name="${trash_path:t}" item_id inner_id dest_id
  local item_was_dir=false had_self_child=false
  item_id=$(stat -f '%d:%i' -- "${trash_path}" 2>/dev/null) || item_id=""
  if [[ -d "${trash_path}" && ! -L "${trash_path}" ]]; then
    item_was_dir=true
    [[ -e "${trash_path}/${item_name}" || -L "${trash_path}/${item_name}" ]] && had_self_child=true
  fi
  mv -n "${trash_path}" "${original_path}" 2>/dev/null || true
  if [[ -e "${trash_path}" || -L "${trash_path}" ]]; then
    if [[ -e "${original_path}" || -L "${original_path}" ]]; then
      mac_ops_log_error "Restore refused, destination appeared: ${original_path}"
      # The copy is still in the trash (checked above): extended
      _mac_ops_trash_keep_refused_locked "${found_key}" "${original_path}"
      REPLY="exists"
    else
      mac_ops_log_error "Restore failed: ${trash_path} -> ${original_path}"
      REPLY="failed"
    fi
    return 1
  fi
  dest_id=$(stat -f '%d:%i' -- "${original_path}" 2>/dev/null) || dest_id=""
  inner_id=$(stat -f '%d:%i' -- "${original_path}/${item_name}" 2>/dev/null) || inner_id=""
  local landed_inside=false
  if [[ -n "${item_id}" && "${dest_id}" == "${item_id}" ]]; then
    landed_inside=false
  elif [[ -n "${item_id}" && "${inner_id}" == "${item_id}" ]]; then
    landed_inside=true
  elif [[ -n "${inner_id}" && -d "${original_path}" ]]; then
    # Moved across volumes (new inode): a file item at a directory, or a
    # directory item that had no child of its own name, landed inside
    if [[ "${item_was_dir}" != true || "${had_self_child}" != true ]]; then
      landed_inside=true
    fi
  fi
  if [[ "${landed_inside}" == true ]]; then
    mv -n "${original_path}/${item_name}" "${trash_path}" 2>/dev/null || true
    if [[ -e "${trash_path}" || -L "${trash_path}" ]]; then
      mac_ops_log_error "Restore refused, a directory appeared at the destination: ${original_path} (item kept in the trash)"
    else
      mac_ops_log_error "Restore refused, a directory appeared at the destination: ${original_path}; the item is now at ${original_path}/${item_name}"
    fi
    # Extends only when the item was moved back into the trash; when it is now
    # at <original>/<name> it is out of the trash and this is a no-op by design
    _mac_ops_trash_keep_refused_locked "${found_key}" "${original_path}"
    REPLY="exists"
    return 1
  fi

  # Remove entry from index
  _mac_ops_index_forget "${found_key}"
  _mac_ops_index_write || true

  # Clean up empty directories
  _mac_ops_trash_sweep_empty_dirs

  mac_ops_log_info "Restore completed: ${original_path}"
  REPLY="restored"
  return 0
}

mac_ops_trash_list() {
  _mac_ops_index_read

  local count=0 refused=0

  # Print header
  printf "%-50s %12s %-20s %-20s %s\n" \
    "OriginalPath" "Size" "MovedAt" "ExpiresAt" "Reason"
  printf "%0.s-" {1..120}
  print ""

  local key
  local orig="" size="" moved="" expires="" reason="" human_size=""
  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    orig="${_MAC_OPS_IDX_ORIG[${key}]}"
    size="${_MAC_OPS_IDX_SIZE[${key}]:-0}"
    moved="${_MAC_OPS_IDX_TIME[${key}]}"
    expires="${_MAC_OPS_IDX_EXPIRE[${key}]}"
    reason="${_MAC_OPS_IDX_REASON[${key}]}"
    if [[ -n "${_MAC_OPS_IDX_REFUSED[${key}]}" ]]; then
      reason+=" [restore refused, kept until ${expires}]"
      refused=$((refused + 1))
    fi

    # Convert size to human readable format
    human_size=$(_mac_ops_human_size "${size}")

    printf "%-50s %12s %-20s %-20s %s\n" \
      "${orig}" "${human_size}" "${moved}" "${expires}" "${reason}"

    count=$((count + 1))
  done

  if [[ ${count} -eq 0 ]]; then
    mac_ops_log_info "Trash is empty"
  else
    print ""
    mac_ops_log_info "Total ${count} items"
    if [[ ${refused} -gt 0 ]]; then
      mac_ops_log_info "${refused} of them: restore refused (the original location exists again), kept until the time shown"
    fi
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Display trash status
# Total size, item count, earliest expiration time
# -----------------------------------------------------------------------------
mac_ops_trash_status() {
  _mac_ops_index_read

  local total_bytes=0
  local item_count=0
  local earliest_expires=""
  local earliest_epoch=999999999999
  local key
  local size=0
  local expires=""
  local exp_epoch=""
  local refused_count=0 refused_until=""

  for key in "${_MAC_OPS_IDX_KEYS[@]}"; do
    if [[ -n "${_MAC_OPS_IDX_REFUSED[${key}]}" ]]; then
      refused_count=$((refused_count + 1))
      if [[ -z "${refused_until}" || "${_MAC_OPS_IDX_EXPIRE[${key}]}" < "${refused_until}" ]]; then
        refused_until="${_MAC_OPS_IDX_EXPIRE[${key}]}"
      fi
    fi
    size="${_MAC_OPS_IDX_SIZE[${key}]:-0}"
    total_bytes=$((total_bytes + size))
    item_count=$((item_count + 1))

    expires="${_MAC_OPS_IDX_EXPIRE[${key}]}"
    if [[ -n "${expires}" ]]; then
      exp_epoch=$(date -u -jf '%Y-%m-%dT%H:%M:%SZ' "${expires}" '+%s' 2>/dev/null) || exp_epoch=""
      if [[ -n "${exp_epoch}" && ${exp_epoch} -lt ${earliest_epoch} ]]; then
        earliest_epoch=${exp_epoch}
        earliest_expires="${expires}"
      fi
    fi
  done

  local human_total
  human_total=$(_mac_ops_human_size "${total_bytes}")

  # What the trash really occupies on disk (the index total is the sum of du
  # figures taken at move time and misses anything the index does not know)
  local on_disk_bytes
  on_disk_bytes=$(mac_ops_get_dir_size "${MAC_OPS_TRASH_DIR}") || true
  [[ "${on_disk_bytes}" =~ ^[0-9]+$ ]] || on_disk_bytes=0
  local human_on_disk
  human_on_disk=$(_mac_ops_human_size "${on_disk_bytes}")

  print "=== mac-ops Trash Status ==="
  print "Total items: ${item_count}"
  print "Total size:  ${human_total} (indexed; moved to trash, pending purge - not reclaimed yet)"
  print "On disk:     ${human_on_disk} (du of ${MAC_OPS_TRASH_DIR})"
  if [[ ${on_disk_bytes} -gt $((total_bytes + total_bytes / 10 + 1048576)) ]]; then
    print "             Trash holds more than the index lists; 'mac-ops purge' re-indexes"
    print "             unindexed items with a full ${MAC_OPS_TRASH_RETENTION_HOURS}h retention from that moment"
    print "             (they are never deleted in the pass that finds them)."
  fi
  if [[ -n "${earliest_expires}" ]]; then
    print "Next expire: ${earliest_expires}"
  else
    print "Next expire: None"
  fi
  mac_ops_trash_recorded_version
  print "Version:     ${REPLY:-none recorded} (last real run or purge)"
  if [[ ${refused_count} -gt 0 ]]; then
    print "Restore refused: ${refused_count} items (restore refused, kept until ${refused_until} at the earliest;"
    print "             their original location exists again - compare by hand, see 'mac-ops list-trash')"
  fi
  if [[ ${#_MAC_OPS_IDX_QKEYS[@]} -gt 0 ]]; then
    local rec="records"
    [[ ${#_MAC_OPS_IDX_QKEYS[@]} -eq 1 ]] && rec="record"
    print "Ignored:     ${#_MAC_OPS_IDX_QKEYS[@]} index ${rec} (trash path not inside the trash; never purged or"
    print "             restored, not in the counts above) - check or remove by hand: ${MAC_OPS_INDEX_FILE}"
  fi

  return 0
}

# =============================================================================
# Internal helper functions
# =============================================================================

# Bytes as text for list-trash and status ("1.5 GB"): the shared formatter
_mac_ops_human_size() {
  mac_ops_format_bytes "${1:-0}"
}
