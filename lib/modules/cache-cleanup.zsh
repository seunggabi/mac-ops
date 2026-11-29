# =============================================================================
# mac-ops: Cache cleanup module
# Move old caches under ~/Library/Caches to trash by directory
# Protects com.apple.* bundle ID caches
# =============================================================================

# --- Default settings ---
MAC_OPS_CACHE_MAX_AGE_DAYS=${MAC_OPS_CACHE_MAX_AGE_DAYS:-30}
MAC_OPS_CACHE_RECENT_DAYS=${MAC_OPS_CACHE_RECENT_DAYS:-7}  # Protect caches used within N days

# --- "Caches" that are not caches: never moved ---
# ms-playwright: browser binaries used by running tools
# ms-playwright-mcp: Playwright MCP server data (can hold a browser profile)
# JetBrains: IDE indexes and caches (hours to rebuild). One narrow exception:
#   the Toolbox installer DMGs, see _mac_ops_cache_toolbox_dmgs (#114)
MAC_OPS_CACHE_PROTECTED_NAMES=("ms-playwright" "ms-playwright-mcp" "JetBrains")

# -----------------------------------------------------------------------------
# Internal: The one exception under the JetBrains protection (#114).
# JetBrains Toolbox keeps the installer DMG of every build it downloaded in
# JetBrains/Toolbox/download. Those *.dmg files move to the trash when they
# are regular files (not symbolic links, and neither Toolbox nor download is
# a symbolic link), are older than RecentDays by the newer of mtime and
# ctime (the module's recent-use setting) and pass the cache-file profile (in use, protected path,
# size guard, user ignore). Everything else under JetBrains stays protected:
# Toolbox/backup (rollback builds), the IDE cache folders, the download
# journal and every file that is not a .dmg.
# Usage: _mac_ops_cache_toolbox_dmgs <JetBrains dir> <now epoch> <recent threshold seconds>
# -----------------------------------------------------------------------------
_mac_ops_cache_toolbox_dmgs() {
  local jetbrains_dir="${1}" now_epoch="${2}" recent_threshold_seconds="${3}"
  local download_dir="${1}/Toolbox/download"
  local dmg="" stamps="" mtime="" ctime="" age_seconds=0 file_size=0

  [[ -L "${jetbrains_dir}/Toolbox" || -L "${download_dir}" ]] && return 0
  [[ -d "${download_dir}" ]] || return 0

  # (.N): regular files only; without "-" a symbolic link is not followed.
  # The .dmg test is a separate pattern match so shellcheck can parse the glob.
  for dmg in "${download_dir}"/*(.N); do
    [[ "${dmg}" == *.dmg ]] || continue
    # The newer of mtime and ctime: a download that just finished can carry
    # the server's old mtime, but its ctime is when it landed here
    stamps=$(stat -f '%m %c' "${dmg}" 2>/dev/null) || continue
    mtime="${stamps%% *}"
    ctime="${stamps##* }"
    [[ "${mtime}" =~ ^[0-9]+$ && "${ctime}" =~ ^[0-9]+$ ]] || continue
    (( ctime > mtime )) && mtime="${ctime}"
    age_seconds=$((now_epoch - mtime))
    if [[ ${age_seconds} -lt ${recent_threshold_seconds} ]]; then
      mac_ops_log_debug "Recently downloaded Toolbox installer protected: ${dmg}"
      continue
    fi
    # Same checks as an old top-level cache file (profile cache-file)
    mac_ops_item_may_move cache-file "${dmg}" || continue
    file_size=$(mac_ops_get_dir_size "${dmg}")
    mac_ops_log_info "Toolbox installer cleanup: ${dmg:t} ($(mac_ops_format_bytes ${file_size}))"
    if mac_ops_trash_move "${dmg}" "toolbox-installer-dmg" "cache-cleanup"; then
      MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
      MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + file_size))
    fi
  done
  return 0
}

# -----------------------------------------------------------------------------
# Internal: Print the package manager that owns a cache directory name
# Usage: _mac_ops_cache_manager_of <directory name>
# -----------------------------------------------------------------------------
_mac_ops_cache_manager_of() {
  case "${1}" in
    pip|pip-tools)        print -- "pip" ;;
    uv)                   print -- "uv" ;;
    Homebrew)             print -- "brew" ;;
    Yarn|yarn)            print -- "yarn" ;;
    pnpm)                 print -- "pnpm" ;;
    npm|node-gyp|_npx)    print -- "npm" ;;
    CocoaPods)            print -- "pod" ;;
  esac
  return 0
}

# -----------------------------------------------------------------------------
# Internal: Build the installed-app set of this run in
# _MAC_OPS_CACHE_INSTALLED (lowercased bundle IDs) and
# _MAC_OPS_CACHE_INSTALLED_VENDORS (their first two labels, com.example).
# Union of two sources, so an app is never seen as less installed than by
# the app-directory scan alone:
#   1. the app-directory scan (/Applications, ~/Applications, depth 3, every
#      *.app name, symbolic links included, read with defaults)
#   2. the shared collector of orphan-app-cleanup
#      (_mac_ops_collect_installed_bundles: also /System/Applications,
#      Spotlight, Homebrew Caskroom, launchd labels and bundles nested in
#      apps). When that module is not loaded, only source 1 is used.
# -----------------------------------------------------------------------------
_mac_ops_cache_load_installed() {
  local app_path="" bundle_id="" first="" rest="" second=""
  # Filled by the shared collector (it assigns into these names; local here
  # so this module never leaves them behind for orphan-app-cleanup)
  local -A _MAC_OPS_INSTALLED_BUNDLES=()
  local _MAC_OPS_ORPHAN_APP_PATHSCAN_APPS=0 _MAC_OPS_ORPHAN_APP_MDFIND_APPS=0

  typeset -gA _MAC_OPS_CACHE_INSTALLED _MAC_OPS_CACHE_INSTALLED_VENDORS
  _MAC_OPS_CACHE_INSTALLED=()
  _MAC_OPS_CACHE_INSTALLED_VENDORS=()

  # 1. App-directory scan
  while IFS= read -r bundle_id; do
    [[ -n "${bundle_id}" ]] && _MAC_OPS_CACHE_INSTALLED[${bundle_id:l}]=1
  done < <(
    find /Applications ~/Applications -maxdepth 3 -name "*.app" 2>/dev/null | while IFS= read -r app_path; do
      defaults read "${app_path}/Contents/Info.plist" CFBundleIdentifier 2>/dev/null
    done
  )

  # 2. Shared collector
  if (( ${+functions[_mac_ops_collect_installed_bundles]} )); then
    _mac_ops_collect_installed_bundles
    for bundle_id in ${_MAC_OPS_INSTALLED_BUNDLES[(I)*]}; do
      [[ -n "${bundle_id}" ]] && _MAC_OPS_CACHE_INSTALLED[${bundle_id:l}]=1
    done
  else
    mac_ops_log_debug "Cache cleanup: shared installed-app collector not loaded, using the app-directory scan only"
  fi

  for bundle_id in ${_MAC_OPS_CACHE_INSTALLED[(I)*]}; do
    [[ "${bundle_id}" == *.* ]] || continue
    first="${bundle_id%%.*}"
    rest="${bundle_id#*.}"
    second="${rest%%.*}"
    [[ -n "${first}" && -n "${second}" ]] || continue
    _MAC_OPS_CACHE_INSTALLED_VENDORS[${first}.${second}]=1
  done
  return 0
}

# -----------------------------------------------------------------------------
# Internal: Return 0 if a cache directory name belongs to an installed app,
# compared case-insensitively: the bundle ID itself, a sub-identifier of an
# installed ID (com.example.app.helper), or the same vendor (first two
# labels) as an installed ID, the rule orphan-app-cleanup uses.
# Usage: _mac_ops_cache_is_installed <directory name>
# -----------------------------------------------------------------------------
_mac_ops_cache_is_installed() {
  local name="${1:l}" prefix="" first="" rest="" second=""

  [[ -n "${_MAC_OPS_CACHE_INSTALLED[${name}]+_}" ]] && return 0

  # Every dot-prefix of the name (a.b.c.d -> a.b.c, a.b)
  prefix="${name}"
  while [[ "${prefix}" == *.* ]]; do
    prefix="${prefix%.*}"
    [[ -n "${prefix}" && -n "${_MAC_OPS_CACHE_INSTALLED[${prefix}]+_}" ]] && return 0
  done

  if [[ "${name}" == *.* ]]; then
    first="${name%%.*}"
    rest="${name#*.}"
    second="${rest%%.*}"
    if [[ -n "${first}" && -n "${second}" && -n "${_MAC_OPS_CACHE_INSTALLED_VENDORS[${first}.${second}]+_}" ]]; then
      return 0
    fi
  fi
  return 1
}

# -----------------------------------------------------------------------------
# Cache cleanup main function
# Performance optimized by processing bundle directories as units
# -----------------------------------------------------------------------------
mac_ops_cache_cleanup() {
  local cache_dir="${HOME}/Library/Caches"
  local max_age_days="${MAC_OPS_CACHE_MAX_AGE_DAYS}"
  local recent_days="${MAC_OPS_CACHE_RECENT_DAYS}"
  local now_epoch
  now_epoch=$(date +%s)
  # Age rule 1 of the three in tmp-cleanup.zsh ("Age checks"): exactly N days
  local threshold_seconds=$((max_age_days * 86400))
  local recent_threshold_seconds=$((recent_days * 86400))
  local bundle_name="" newest_mtime="" age_seconds=0 dir_size=0 file_count=0
  local old_count=0 file_basename="" mtime="" file_size=0
  local protected_name="" manager="" find_out="" find_rc=0 find_result="" cutoff="" running_rc=0

  mac_ops_log_info "Cache cleanup started: ${cache_dir} (delete: >${max_age_days}d, protect recent: <${recent_days}d)"

  # Collect installed app bundle IDs (see _mac_ops_cache_load_installed)
  _mac_ops_cache_load_installed

  # Collect running apps (lsappinfo plus every running .app). When the list
  # cannot be built (lsappinfo missing, failing or empty), every cache counts
  # as in use: nothing is moved in this run.
  if ! _mac_ops_fc_load_running_apps; then
    mac_ops_log_warn "Cache cleanup skipped: running-app list unavailable (lsappinfo failed or returned nothing), every cache is treated as in use"
    return 0
  fi

  mac_ops_log_debug "Installed apps: ${#_MAC_OPS_CACHE_INSTALLED[@]} bundle IDs, ${#_MAC_OPS_CACHE_INSTALLED_VENDORS[@]} vendors"

  # Check if cache directory exists
  if [[ ! -d "${cache_dir}" ]]; then
    mac_ops_log_warn "Cache directory does not exist: ${cache_dir}"
    return 0
  fi

  # Cache directory safety check
  if ! mac_ops_is_path_safe "${cache_dir}"; then
    mac_ops_log_error "Cache directory is a protected path: ${cache_dir}"
    return 1
  fi

  # Iterate subdirectories (bundle ID units)
  for bundle_dir in "${cache_dir}"/*(/N); do
    bundle_name=$(basename "${bundle_dir}")

    # Skip com.apple.* bundle IDs
    if [[ "${bundle_name}" == com.apple.* ]]; then
      mac_ops_log_debug "Apple cache skipped: ${bundle_name}"
      continue
    fi

    # Skip directories that only look like caches
    for protected_name in "${MAC_OPS_CACHE_PROTECTED_NAMES[@]}"; do
      if [[ "${bundle_name}" == "${protected_name}" ]]; then
        mac_ops_log_debug "Protected, skipped (cache-cleanup): ${bundle_dir} (reason: not a disposable cache)"
        if [[ "${protected_name}" == "JetBrains" ]]; then
          _mac_ops_cache_toolbox_dmgs "${bundle_dir}" "${now_epoch}" "${recent_threshold_seconds}"
        fi
        continue 2
      fi
    done

    # Skip a package manager's cache while that manager is running
    manager=$(_mac_ops_cache_manager_of "${bundle_name}")
    if [[ -n "${manager}" ]] && _mac_ops_fc_manager_running "${manager}"; then
      mac_ops_log_debug "Protected, skipped (cache-cleanup): ${bundle_dir} (reason: ${manager} is running)"
      continue
    fi

    # Skip if app is currently installed (ID, sub-identifier or vendor)
    if _mac_ops_cache_is_installed "${bundle_name}"; then
      mac_ops_log_debug "Installed app cache protected: ${bundle_name}"
      continue
    fi

    # Skip if app is currently running: the shared check (bundle ID,
    # sub-identifier, vendor or app name; 2 = list unavailable, also protects)
    running_rc=0
    _mac_ops_fc_app_running "${bundle_name}" || running_rc=$?
    if [[ ${running_rc} -ne 1 ]]; then
      mac_ops_log_debug "Running app cache protected: ${bundle_name}"
      continue
    fi

    # Security software, or still open in a running process
    # (mac_ops_item_may_move, first stage: profile cache-dir-in-use)
    if ! mac_ops_item_may_move cache-dir-in-use "${bundle_dir}"; then
      continue
    fi

    # Check latest modification time and file count for entire bundle directory (with find at once)
    # A failed scan must not read as "nothing recent", so its exit status is checked
    find_out=$(find "${bundle_dir}" -type f -exec stat -f%m {} + 2>/dev/null)
    find_rc=$?
    if [[ ${find_rc} -ne 0 ]]; then
      mac_ops_log_debug "Protected, skipped (cache-cleanup): ${bundle_dir} (reason: recent-use check failed)"
      continue
    fi
    if [[ -z "${find_out}" ]]; then
      # No files inside: fall back to the directory's own modification time
      find_out=$(stat -f%m "${bundle_dir}" 2>/dev/null)
    fi
    find_result=$(print -r -- "${find_out}" | awk 'BEGIN{max=0;n=0}/^[0-9]+$/{n++;if($1>max)max=$1}END{print max,n}')
    newest_mtime="${find_result%% *}"
    file_count="${find_result##* }"

    if [[ -z "${newest_mtime}" || "${newest_mtime}" == "0" ]]; then
      mac_ops_log_debug "Protected, skipped (cache-cleanup): ${bundle_dir} (reason: modification time unavailable)"
      continue
    fi

    age_seconds=$((now_epoch - newest_mtime))

    # Skip if cache was recently used (within recent_days)
    if [[ ${age_seconds} -lt ${recent_threshold_seconds} ]]; then
      mac_ops_log_debug "Recently used cache protected: ${bundle_name} (used within ${recent_days} days)"
      continue
    fi

    if [[ ${age_seconds} -ge ${threshold_seconds} ]]; then
      # Same order as log/tmp: protected path, size guard (WARN with the
      # limit, or DEBUG if it vanished), user ignore rules, and only then
      # announce the clean (mac_ops_item_may_move, second stage: cache-dir)
      if ! mac_ops_item_may_move cache-dir "${bundle_dir}"; then
        continue
      fi

      dir_size=$(mac_ops_get_dir_size "${bundle_dir}")
      mac_ops_log_info "Cache directory cleanup: ${bundle_name} (${file_count} files, $(mac_ops_format_bytes ${dir_size}))"

      # One item per moved directory, as in every file module (the file
      # count is only part of the log line above)
      if mac_ops_trash_move "${bundle_dir}" "cache-expired" "cache-cleanup"; then
        MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
        MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + dir_size))
      fi
    else
      # Absolute timestamp: bfs rejects a relative date such as "30 days ago"
      cutoff=$(_mac_ops_fc_cutoff_time "${max_age_days}")
      old_count=0
      if [[ -n "${cutoff}" ]]; then
        old_count=$(find "${bundle_dir}" -type f ! -newermt "${cutoff}" 2>/dev/null | wc -l | tr -d ' ')
      fi

      if [[ ${old_count} -gt 0 ]]; then
        mac_ops_log_debug "Some cache files old: ${bundle_name} (${old_count} files exceed ${max_age_days} days, deferred due to newer files existing)"
      fi
    fi
  done

  # Process top-level files too (non-directory files)
  for cache_file in "${cache_dir}"/*(-.N); do
    file_basename=$(basename "${cache_file}")

    # Skip com.apple.* files
    if [[ "${file_basename}" == com.apple.* ]]; then
      mac_ops_log_debug "Apple cache file skipped: ${file_basename}"
      continue
    fi

    mtime=$(stat -f%m "${cache_file}" 2>/dev/null) || continue
    age_seconds=$((now_epoch - mtime))

    if [[ ${age_seconds} -ge ${threshold_seconds} ]]; then
      if mac_ops_item_may_move cache-file "${cache_file}"; then
        file_size=$(mac_ops_get_dir_size "${cache_file}")
        if mac_ops_trash_move "${cache_file}" "cache-expired" "cache-cleanup"; then
          MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
          MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + file_size))
        fi
      fi
    fi
  done

  mac_ops_log_info "Cache cleanup completed"
  return 0
}
