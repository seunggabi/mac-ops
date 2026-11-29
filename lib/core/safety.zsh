# =============================================================================
# mac-ops: Safety system
# Whitelist, protected processes, size guard, SIP check
# =============================================================================

# --- Paths that must never be touched ---
MAC_OPS_WHITELIST=(
  "/System"
  "/bin"
  "/sbin"
  "/usr"
  "/Applications/App Store.app"
  "/Applications/Automator.app"
  "/Applications/Calculator.app"
  "/Applications/Calendar.app"
  "/Applications/Chess.app"
  "/Applications/Contacts.app"
  "/Applications/Dashboard.app"
  "/Applications/Dictionary.app"
  "/Applications/FaceTime.app"
  "/Applications/Finder.app"
  "/Applications/Font Book.app"
  "/Applications/Home.app"
  "/Applications/Image Capture.app"
  "/Applications/Launchpad.app"
  "/Applications/Mail.app"
  "/Applications/Maps.app"
  "/Applications/Messages.app"
  "/Applications/Migration Assistant.app"
  "/Applications/Music.app"
  "/Applications/News.app"
  "/Applications/Notes.app"
  "/Applications/Photo Booth.app"
  "/Applications/Photos.app"
  "/Applications/Podcasts.app"
  "/Applications/Preview.app"
  "/Applications/QuickTime Player.app"
  "/Applications/Reminders.app"
  "/Applications/Safari.app"
  "/Applications/Shortcuts.app"
  "/Applications/Siri.app"
  "/Applications/Stickies.app"
  "/Applications/Stocks.app"
  "/Applications/System Preferences.app"
  "/Applications/System Settings.app"
  "/Applications/TV.app"
  "/Applications/TextEdit.app"
  "/Applications/Time Machine.app"
  "/Applications/Utilities"
  "${HOME}/Library/Keychains"
  "${HOME}/Library/Preferences"
  "${HOME}/Documents"
  "${HOME}/Desktop"
  "${HOME}/Downloads"
  "/Library/LaunchDaemons"
  "/Library/LaunchAgents"
)

# --- Self-protection: the tool's own state and companion tools' data ---
# Resolved at check time (HOME / MAC_OPS_HOME may change after sourcing);
# a leading "~/" means ${HOME}. ${MAC_OPS_HOME} is always protected too.
# Entries protect the directory itself and everything below it.
# Companion/cleaner trash dirs: add entries here only with a reason.
#   ~/.mac-optimize   record directory of the companion mac-optimize tool
#   /tmp/<root dirs>  mac-optimize parks recoverable items at /tmp/Users etc.
# shellcheck disable=SC2088  # literal "~/" is expanded to ${HOME} at check time
MAC_OPS_SELF_PROTECTED_EXTRA=(
  "~/.mac-optimize"
  "/tmp/Users"
  "/tmp/Library"
  "/tmp/Applications"
  "/tmp/usr"
  "/tmp/opt"
  "/tmp/private"
  "/private/tmp/Users"
  "/private/tmp/Library"
  "/private/tmp/Applications"
  "/private/tmp/usr"
  "/private/tmp/opt"
  "/private/tmp/private"
)

# --- Processes that must never be terminated ---
# (the only list: config/protected-processes.plist was never read and is gone)
MAC_OPS_PROTECTED_PROCESSES=(
  "kernel_task"
  "launchd"
  "WindowServer"
  "loginwindow"
  "SystemUIServer"
  "Finder"
  "cfprefsd"
  "mds"
  "mds_stores"
  "Dock"
  "coreaudiod"
  "opendirectoryd"
  "diskarbitrationd"
  "configd"
  "UserEventAgent"
  "trustd"
  "securityd"
  "syslogd"
  "notifyd"
  "logd"
  "powerd"
)

# --- Size limit ---
MAC_OPS_MAX_SINGLE_FILE_BYTES=${MAC_OPS_MAX_SINGLE_FILE_BYTES:-2147483648}   # 2GB (setting MaxSingleFileBytes)

# -----------------------------------------------------------------------------
# Self-protection match: 0 if path is (under) the tool's own home or a
# companion tool's directory. Compares the lexically normalized path and the
# symlink-resolved path (:A also collapses ".." and trailing slashes, even for
# non-existent paths) against each protected entry in both forms.
# Usage: _mac_ops_is_self_protected <path>   (sets REPLY to the matching rule)
# -----------------------------------------------------------------------------
_mac_ops_is_self_protected() {
  local raw="${1}" cand rule resolved_rule entry
  local -a cands rules
  cands=("${raw:A}" "${raw}")
  rules=("${MAC_OPS_SELF_PROTECTED_EXTRA[@]}")
  [[ -n "${MAC_OPS_HOME}" ]] && rules+=("${MAC_OPS_HOME}")
  for entry in "${rules[@]}"; do
    rule="${entry/#\~\//${HOME}/}"
    rule="${rule%/}"
    resolved_rule="${rule:A}"
    for cand in "${cands[@]}"; do
      cand="${cand//\/\///}"
      [[ "${cand}" == "/" ]] || cand="${cand%/}"
      if [[ "${cand}" == "${rule}" || "${cand}" == "${rule}/"* \
        || "${cand}" == "${resolved_rule}" || "${cand}" == "${resolved_rule}/"* ]]; then
        REPLY="${rule}"
        return 0
      fi
    done
  done
  return 1
}

# -----------------------------------------------------------------------------
# Check path safety
# Return 1 if in whitelist (dangerous), 0 if safe
# Usage: mac_ops_is_path_safe <path>
# -----------------------------------------------------------------------------
mac_ops_is_path_safe() {
  local target_path="${1}"

  if [[ -z "${target_path}" ]]; then
    mac_ops_log_error "Path not specified"
    return 1
  fi

  # Normalize to absolute path
  local resolved_path
  if [[ -e "${target_path}" ]]; then
    # Use realpath if available, otherwise manual resolution
    resolved_path=$(realpath "${target_path}" 2>/dev/null)
    if [[ -z "${resolved_path}" ]]; then
      resolved_path=$(cd "$(dirname "${target_path}")" 2>/dev/null && print -- "${PWD}/$(basename "${target_path}")")
    fi
  else
    # Use non-existent path as-is
    resolved_path="${target_path}"
  fi

  # Remove double slashes (normalize paths under root)
  resolved_path="${resolved_path//\/\///}"

  # Check if path is a symlink and resolve target
  if [[ -L "${target_path}" ]]; then
    local symlink_target
    # readlink -f prints the resolved path of a dangling link but exits 1:
    # use its output, and the raw link text only when it printed nothing
    symlink_target=$(readlink -f "${target_path}" 2>/dev/null) || :
    [[ -n "${symlink_target}" ]] || symlink_target=$(readlink "${target_path}" 2>/dev/null) || :
    if [[ -n "${symlink_target}" && "${symlink_target}" != "${resolved_path}" ]]; then
      mac_ops_log_warn "Symlink detected: ${target_path} -> ${symlink_target}"
      # Check symlink target against whitelist too
      for protected in "${MAC_OPS_WHITELIST[@]}"; do
        if [[ "${symlink_target}" == "${protected}" || "${symlink_target}" == "${protected}/"* ]]; then
          mac_ops_log_warn "Protected path: ${target_path} (symlink to ${symlink_target}, a protected path; rule: ${protected})"
          return 1
        fi
      done
    fi
  fi

  # Iterate through whitelist
  for protected in "${MAC_OPS_WHITELIST[@]}"; do
    # If exact match or subpath
    if [[ "${resolved_path}" == "${protected}" || "${resolved_path}" == "${protected}/"* ]]; then
      # Name the item as given; add the resolved path when it differs
      if [[ "${target_path}" == "${resolved_path}" ]]; then
        mac_ops_log_warn "Protected path: ${target_path} (rule: ${protected})"
      else
        mac_ops_log_warn "Protected path: ${target_path} (resolves to ${resolved_path}; rule: ${protected})"
      fi
      return 1
    fi
  done

  # Self-protection (tool home, companion tool dirs): the raw input is also
  # checked so ".." components and symlinks cannot slip past
  if _mac_ops_is_self_protected "${target_path}"; then
    mac_ops_log_warn "Protected path: ${target_path} (self-protection rule: ${REPLY})"
    return 1
  fi

  # Protect root directory itself
  if [[ "${resolved_path}" == "/" ]]; then
    mac_ops_log_warn "Root directory is protected"
    return 1
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Is this a protected process (MAC_OPS_PROTECTED_PROCESSES)?
# Return 0 = PROTECTED (never signal it), 1 = not protected.
# An empty name counts as protected (logged as an error).
# Usage: mac_ops_process_is_protected <process_name>
# -----------------------------------------------------------------------------
mac_ops_process_is_protected() {
  local process_name="${1}" protected=""

  if [[ -z "${process_name}" ]]; then
    mac_ops_log_error "Process name not specified"
    return 0
  fi

  for protected in "${MAC_OPS_PROTECTED_PROCESSES[@]}"; do
    if [[ "${process_name}" == "${protected}" ]]; then
      mac_ops_log_warn "Protected process: ${process_name}"
      return 0
    fi
  done

  return 1
}

# -----------------------------------------------------------------------------
# Deprecated, kept for compatibility: the INVERTED form of
# mac_ops_process_is_protected. Return 1 if protected (or no name), 0 otherwise.
# New callers use mac_ops_process_is_protected (0 = protected).
# Usage: mac_ops_is_process_protected <process_name>
# -----------------------------------------------------------------------------
mac_ops_is_process_protected() {
  if (( ! ${+functions[mac_ops_process_is_protected]} )); then
    return 1
  fi
  if mac_ops_process_is_protected "${1}"; then
    return 1
  fi
  return 0
}

# -----------------------------------------------------------------------------
# May this process be sent a signal? The one answer for the process modules.
# Return 0 = MAY signal (REPLY is empty)
# Return 1 = must NOT be signalled (REPLY is the reason, as logged today)
# Return 2 = unknown profile, also a refusal (REPLY says so)
# Checks run in the profile's order and stop at the first refusal. Only the
# name/path rules live here: PID rules (PID 1, own process tree, ancestors)
# stay with each module.
#
# A profile is a list of <check>:<when the helper is not loaded> tokens.
# Checks (helper, reason when it matches):
#   security            _mac_ops_fc_is_security_path <exe>        "security software"
#   protected           mac_ops_process_is_protected <name>       "protected process"
#   ignore-name         mac_ops_ignore_check_process <name>       "user ignore rule"
#   ignore-name-or-path mac_ops_ignore_check_process <name>|<exe> "user ignore rule"
# The ignore checks also refuse ("user ignore rules not loaded") unless
# mac_ops_ignore_loaded says mac_ops_ignore_load ran and succeeded (#60).
# When the helper is not loaded:
#   refuse    refuse, reason "<what> check unavailable"
#   as-match  refuse with the same reason as a match
#   skip      skip the check (fails OPEN)
# Every profile uses refuse (#60, #77): when a safety helper is not loaded, no
# process is signalled. No profile uses skip or as-match; skip would make that
# check fail open again. tests/test-characterization-process.zsh pins the
# missing-helper behaviour of both killers.
#
# Profiles:
#   zombie       complete: every name/path check for a zombie's parent
#                (ignore rules on the parent's name and full executable path)
#   orphan-path  PARTIAL STAGE: security only
#   orphan-name  PARTIAL STAGE: protected and user ignore only
# orphan-path and orphan-name are two halves of one decision, split so that
# orphan-killer logs the same first reason as before. A caller must run BOTH
# (orphan-killer runs orphan-path in _mac_ops_orphan_classify and orphan-name
# in _mac_ops_orphan_exe_filtered). Either one alone answers "may signal" for
# a process the other refuses (orphan-path: a protected name; orphan-name:
# security software).
# Usage: mac_ops_process_may_signal <profile> <process name> <executable path>
# -----------------------------------------------------------------------------
mac_ops_process_may_signal() {
  local profile="${1}" name="${2}" exe="${3}"
  local -a checks
  local token="" check="" missing="" what="" matched="" reason="" unloaded=0

  # orphan-path and orphan-name are partial stages: run both (see above)
  case "${profile}" in
    zombie)      checks=(security:refuse protected:refuse ignore-name-or-path:refuse) ;;
    orphan-path) checks=(security:refuse) ;;
    orphan-name) checks=(protected:refuse ignore-name-or-path:refuse) ;;
    *)
      REPLY="unknown process safety profile '${profile}'"
      return 2
      ;;
  esac

  for token in "${checks[@]}"; do
    check="${token%%:*}"
    missing="${token#*:}"
    reason=""
    unloaded=0

    case "${check}" in
      security)
        what="security software" matched="security software"
        if (( ${+functions[_mac_ops_fc_is_security_path]} )); then
          _mac_ops_fc_is_security_path "${exe}" && reason="${matched}"
        else
          unloaded=1
        fi
        ;;
      protected)
        what="protected process" matched="protected process"
        if (( ${+functions[mac_ops_process_is_protected]} )); then
          mac_ops_process_is_protected "${name}" >/dev/null 2>&1 && reason="${matched}"
        else
          unloaded=1
        fi
        ;;
      ignore-name|ignore-name-or-path)
        what="user ignore" matched="user ignore rule"
        if (( ! ${+functions[mac_ops_ignore_check_process]} )); then
          unloaded=1
        elif ! { (( ${+functions[mac_ops_ignore_loaded]} )) && mac_ops_ignore_loaded; }; then
          # mac_ops_ignore_load skipped or failed: the rules are unknown
          reason="user ignore rules not loaded"
        else
          if mac_ops_ignore_check_process "${name}"; then
            reason="${matched}"
          elif [[ "${check}" == ignore-name-or-path ]] && mac_ops_ignore_check_process "${exe}"; then
            reason="${matched}"
          fi
        fi
        ;;
      *)
        REPLY="unknown process safety check '${check}'"
        return 2
        ;;
    esac

    if (( unloaded )); then
      case "${missing}" in
        skip)     reason="" ;;
        as-match) reason="${matched}" ;;
        *)        reason="${what} check unavailable" ;;
      esac
    fi

    if [[ -n "${reason}" ]]; then
      REPLY="${reason}"
      return 1
    fi
  done

  REPLY=""
  return 0
}

# -----------------------------------------------------------------------------
# May this item be moved to the trash? The per-item checks the file modules
# run just before mac_ops_trash_move, in one place.
# Return 0 = MAY move (REPLY is empty)
# Return 1 = must NOT be moved (REPLY is the check that refused it, or
#            "user ignore check unavailable", see below)
# Return 2 = unknown profile, also a refusal (REPLY says so)
# Checks run in the profile's order and stop at the first refusal. Each check
# is the existing helper, called exactly as the modules called it, and it logs
# its own reason as before; the guard adds only the user-ignore debug line.
# What a module checks before (age, owning app running, protected names) stays
# in the module, and so does each module's age rule (tmp-cleanup.zsh, "Age
# checks": the three rules are not unified, #89).
#
# Checks (helper, refused when):
#   in-use         _mac_ops_fc_guard <path> <module>            returns non-zero
#   in-use-since   _mac_ops_fc_guard <path> <module> <cutoff>   returns non-zero
#                  (the cutoff is always passed, also when empty: the helper
#                  then keeps the item, "recent-use check failed")
#   protected-path mac_ops_is_path_safe <path>                  returns non-zero
#   size           mac_ops_check_size_guard <path>              returns non-zero
#   ignore         mac_ops_ignore_check_path <path>             returns 0, and
#                  logs "User ignore (path): <path>" at debug
#   ignore-quiet   the same, without the log line
# When mac_ops_ignore_check_path is not loaded (lib/core/ignore.zsh not
# sourced), the ignore checks refuse: REPLY is "user ignore check
# unavailable" and a WARN line names the item, like the process side (#77,
# #84) (#131). The other helpers behave as they did at the call site.
#
# Profiles (module label for _mac_ops_fc_guard, then the checks in order):
#   log      log-cleanup: in-use protected-path size ignore
#   tmp      tmp-cleanup, a file below its top-level item:
#            in-use-since protected-path size ignore
#   tmp-top  tmp-cleanup, a file that is its own top-level item (already
#            through the fc guard as the top-level item): protected-path size ignore
#   cache-dir-in-use  PARTIAL STAGE: cache-cleanup, a bundle directory: in-use
#   cache-dir         PARTIAL STAGE: the same directory once it is old enough:
#                     protected-path size ignore
#   cache-file        cache-cleanup, an old top-level file:
#                     in-use protected-path size ignore-quiet
#   browser    browser-cleanup (Safari, Chrome, Firefox):
#              in-use-since protected-path size ignore (the caller adds its
#              second size warning when REPLY is size)
#   dev        dev-cleanup (Xcode, the package managers, CocoaPods):
#              in-use-since protected-path size ignore
# cache-dir-in-use and cache-dir are two halves of one decision, split so
# that cache-cleanup keeps its order (the age scan of the directory runs
# between them). A caller must run BOTH; either one alone answers "may move"
# for an item the other refuses.
# Usage: mac_ops_item_may_move <profile> <path> [cutoff timestamp]
# -----------------------------------------------------------------------------
mac_ops_item_may_move() {
  local profile="${1}" item="${2}" cutoff="${3:-}"
  local module="" check="" refused=0
  local -a checks=()

  case "${profile}" in
    log)     module="log-cleanup"; checks=(in-use protected-path size ignore) ;;
    tmp)     module="tmp-cleanup"; checks=(in-use-since protected-path size ignore) ;;
    tmp-top) module="tmp-cleanup"; checks=(protected-path size ignore) ;;
    # cache-dir-in-use and cache-dir are partial stages: run both (see above)
    cache-dir-in-use) module="cache-cleanup"; checks=(in-use) ;;
    cache-dir)        module="cache-cleanup"; checks=(protected-path size ignore) ;;
    cache-file)       module="cache-cleanup"; checks=(in-use protected-path size ignore-quiet) ;;
    browser)          module="browser-cleanup"; checks=(in-use-since protected-path size ignore) ;;
    dev)              module="dev-cleanup"; checks=(in-use-since protected-path size ignore) ;;
    *)
      REPLY="unknown item selection profile '${profile}'"
      return 2
      ;;
  esac

  for check in "${checks[@]}"; do
    refused=0
    # Fail closed: without the user ignore check nothing may be moved (#131)
    if [[ "${check}" == ignore* ]] && (( ! ${+functions[mac_ops_ignore_check_path]} )); then
      mac_ops_log_warn "User ignore check unavailable (lib/core/ignore.zsh not loaded), skipped: ${item}"
      REPLY="user ignore check unavailable"
      return 1
    fi
    case "${check}" in
      in-use)         _mac_ops_fc_guard "${item}" "${module}" || refused=1 ;;
      in-use-since)   _mac_ops_fc_guard "${item}" "${module}" "${cutoff}" || refused=1 ;;
      protected-path) mac_ops_is_path_safe "${item}" || refused=1 ;;
      size)           mac_ops_check_size_guard "${item}" || refused=1 ;;
      ignore)
        if mac_ops_ignore_check_path "${item}"; then
          mac_ops_log_debug "User ignore (path): ${item}"
          refused=1
        fi
        ;;
      ignore-quiet)   mac_ops_ignore_check_path "${item}" && refused=1 ;;
    esac
    if (( refused )); then
      REPLY="${check}"
      return 1
    fi
  done

  REPLY=""
  return 0
}

# -----------------------------------------------------------------------------
# Check size guard
# Return 1 if the item is larger than MAC_OPS_MAX_SINGLE_FILE_BYTES (setting
# MaxSingleFileBytes; ignored with --force / MAC_OPS_FORCE=true), or if it no
# longer exists. Skipping an oversized item is a refusal, not a failure: it
# is logged at WARN (never ERROR), so it does not make the run fail or
# notify "Run Had Errors" on every scheduled run. A path that vanished since
# it was selected (another module moved it) is logged at DEBUG.
# Usage: mac_ops_check_size_guard <path>
# -----------------------------------------------------------------------------
mac_ops_check_size_guard() {
  local target_path="${1}"

  if [[ -z "${target_path}" ]]; then
    mac_ops_log_error "Size guard: no path given"
    return 1
  fi
  if [[ ! -e "${target_path}" ]]; then
    mac_ops_log_debug "Size guard: skipped, no longer exists (moved or removed since it was selected): ${target_path}"
    return 1
  fi

  local size_bytes limit="${MAC_OPS_MAX_SINGLE_FILE_BYTES}"
  size_bytes=$(mac_ops_get_dir_size "${target_path}")
  [[ "${size_bytes}" =~ ^[0-9]+$ ]] || size_bytes=0
  [[ "${limit}" =~ ^[0-9]+$ ]] || limit=2147483648

  if (( size_bytes > limit )); then
    local size_txt="${size_bytes} bytes" limit_txt="${limit} bytes"
    if (( ${+functions[mac_ops_format_bytes]} )); then
      size_txt="$(mac_ops_format_bytes "${size_bytes}")"
      limit_txt="$(mac_ops_format_bytes "${limit}")"
    fi
    if [[ "${MAC_OPS_FORCE}" == "true" ]]; then
      mac_ops_log_warn "Size guard exceeded (${size_txt} > limit ${limit_txt}) but continuing with --force mode: ${target_path}"
      return 0
    fi
    mac_ops_log_warn "Size guard: skipped ${target_path} (${size_txt}), larger than the MaxSingleFileBytes limit of ${limit_txt}. Raise MaxSingleFileBytes or use --force to move it."
    return 1
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Check SIP (System Integrity Protection) protected path
# Return 1 if SIP protected path, 0 otherwise
# Usage: mac_ops_check_sip <path>
# -----------------------------------------------------------------------------
mac_ops_check_sip() {
  local target_path="${1}"

  if [[ -z "${target_path}" ]]; then
    mac_ops_log_error "Path not specified"
    return 1
  fi

  # SIP protected path list
  local sip_paths=(
    "/System"
    "/usr"
    "/bin"
    "/sbin"
    "/var"
    "/Applications/Utilities"
  )

  # /usr/local is not SIP protected
  if [[ "${target_path}" == "/usr/local"* ]]; then
    return 0
  fi

  for sip_path in "${sip_paths[@]}"; do
    if [[ "${target_path}" == "${sip_path}" || "${target_path}" == "${sip_path}/"* ]]; then
      mac_ops_log_error "SIP protected path: ${target_path}"
      return 1
    fi
  done

  return 0
}
