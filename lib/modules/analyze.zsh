# =============================================================================
# mac-ops: Disk space analysis module
# Analyze current size of each cleanup target path and output report
# =============================================================================

# -----------------------------------------------------------------------------
# Internal: Return 0 if a path lies inside ~/Library/Caches, whose non-Apple
# part is already in the "System Cache" figure (so it must not be added twice)
# Usage: _mac_ops_analyze_in_caches <path>
# -----------------------------------------------------------------------------
_mac_ops_analyze_in_caches() {
  local caches="${HOME}/Library/Caches"
  local target="${1:A}"
  [[ "${target}" == "${caches:A}/"* ]]
}

# -----------------------------------------------------------------------------
# Internal: Report JetBrains rollback copies under ~/Library/Caches/JetBrains:
# Toolbox/backup (previous builds kept by Toolbox) and each <Product><YYYY.N>
# cache folder for which the same product has a higher version next to it.
# Report only: mac-ops keeps them, since removing them ends rollback to that
# version. They are inside ~/Library/Caches, so already in "System Cache" and
# never added to the total. Prints nothing when there is nothing to report.
# -----------------------------------------------------------------------------
_mac_ops_analyze_jetbrains() {
  local jb_root="${HOME}/Library/Caches/JetBrains"
  local backup_dir="${jb_root}/Toolbox/backup"
  local -A latest_major=() latest_minor=()
  local -a old_dirs=()
  local builds=""
  local dir="" name="" product="" major=0 minor=0 size_bytes=0 newer=""
  local cur_major=0 cur_minor=0
  local have=false
  local entry=""
  # <Product><major>.<minor>, e.g. IntelliJIdea2025.3 (Toolbox has no version)
  local ver_re='^(.*[^0-9.])([0-9]+)[.]([0-9]+)$'

  [[ -d "${jb_root}" ]] || return 0

  # Highest version per product, compared numerically (2025.10 > 2025.9)
  for dir in "${jb_root}"/*(/N); do
    name="${dir:t}"
    [[ "${name}" =~ ${ver_re} ]] || continue
    product="${match[1]}"; major=$(( 10#${match[2]} )); minor=$(( 10#${match[3]} ))
    # The product name is a folder name: it is only ever a quoted subscript in
    # a parameter expansion, never inside (( )), where zsh would evaluate it
    have=false
    [[ -n "${latest_major[${product}]-}" ]] && have=true
    cur_major="${latest_major[${product}]:-0}"; cur_minor="${latest_minor[${product}]:-0}"
    if [[ "${have}" == "false" ]] || (( major > cur_major )) \
        || (( major == cur_major && minor > cur_minor )); then
      latest_major+=("${product}" "${major}")
      latest_minor+=("${product}" "${minor}")
    fi
  done
  for dir in "${jb_root}"/*(/N); do
    name="${dir:t}"
    [[ "${name}" =~ ${ver_re} ]] || continue
    product="${match[1]}"; major=$(( 10#${match[2]} )); minor=$(( 10#${match[3]} ))
    cur_major="${latest_major[${product}]:-0}"; cur_minor="${latest_minor[${product}]:-0}"
    if (( major < cur_major )) || (( major == cur_major && minor < cur_minor )); then
      old_dirs+=("${dir}")
    fi
  done

  # Hidden entries (.DS_Store) are not builds, so *(N) skips them: a backup
  # folder holding only dotfiles is not reported
  if [[ -d "${backup_dir}" ]]; then
    for entry in "${backup_dir}"/*(N); do
      builds="${builds:+${builds}, }${entry:t}"
    done
  fi

  # An empty or missing backup folder holds no rollback copy
  (( ${#old_dirs} == 0 )) && [[ -z "${builds}" ]] && return 0

  print -- "$(mac_ops_color_blue '●') JetBrains Rollback Copies (not reclaimable by mac-ops):"
  if [[ -n "${builds}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${backup_dir}")
    print -- "  $(mac_ops_color_green '└─') Toolbox/backup: $(mac_ops_format_bytes "${size_bytes}") (builds: ${builds}) (included in System Cache)"
    mac_ops_log_debug "JetBrains Toolbox/backup: ${size_bytes} bytes (included in System Cache)"
  fi
  for dir in "${old_dirs[@]}"; do
    name="${dir:t}"
    [[ "${name}" =~ ${ver_re} ]]
    product="${match[1]}"
    newer="${product}${latest_major[${product}]}.${latest_minor[${product}]}"
    size_bytes=$(mac_ops_get_dir_size "${dir}")
    print -- "  $(mac_ops_color_green '└─') ${name}: $(mac_ops_format_bytes "${size_bytes}") (older than ${newer}) (included in System Cache)"
    mac_ops_log_debug "JetBrains old IDE cache: ${name} ${size_bytes} bytes (included in System Cache)"
  done
  print -- "  $(mac_ops_color_green '└─') Removing them ends rollback to that version (a perpetual licence may cover only the older one); mac-ops keeps them"
  return 0
}

# -----------------------------------------------------------------------------
# Disk space analysis report
# Check current size of each cleanup target path and show reclaimable space
# -----------------------------------------------------------------------------
mac_ops_analyze() {
  setopt LOCAL_OPTIONS NO_ERR_EXIT
  local total_bytes=0
  local category_name=""
  local target_path=""
  local size_bytes=0
  local formatted_size=""
  local cache_total=0
  local cache_non_apple=0
  local docker_size=""
  local bundle_name=""
  local bundle_size=0
  local file_basename=""
  local file_size=0
  local user_tmp_size=0
  local user_var_size=0
  local current_user=""
  local owner=""
  local item_size=0
  local item=""

  current_user="${USER}"

  mac_ops_log_info "Starting disk space analysis..."
  print
  print -- "$(mac_ops_color_bold '==========================================')"
  print -- "$(mac_ops_color_bold '        mac-ops Disk Space Analysis')"
  print -- "$(mac_ops_color_bold '==========================================')"
  print

  # 1. ~/Library/Caches
  category_name="System Cache"
  target_path="${HOME}/Library/Caches"
  if [[ -d "${target_path}" ]]; then
    cache_total=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${cache_total}")
    print -- "$(mac_ops_color_blue '●') ${category_name} (Total): ${formatted_size}"

    # Calculate size excluding com.apple.*
    cache_non_apple=0
    for bundle_dir in "${target_path}"/*(/N); do
      bundle_name=$(basename "${bundle_dir}")
      if [[ "${bundle_name}" != com.apple.* ]]; then
        bundle_size=$(mac_ops_get_dir_size "${bundle_dir}")
        cache_non_apple=$((cache_non_apple + bundle_size))
      fi
    done

    # Include top-level files (excluding com.apple.*)
    for cache_file in "${target_path}"/*(-.N); do
      file_basename=$(basename "${cache_file}")
      if [[ "${file_basename}" != com.apple.* ]]; then
        file_size=$(mac_ops_get_dir_size "${cache_file}")
        cache_non_apple=$((cache_non_apple + file_size))
      fi
    done

    formatted_size=$(mac_ops_format_bytes "${cache_non_apple}")
    print -- "  $(mac_ops_color_green '└─') Excluding Apple: ${formatted_size}"
    total_bytes=$((total_bytes + cache_non_apple))
    mac_ops_log_debug "System cache: ${formatted_size} (Excluding Apple)"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
    mac_ops_log_debug "System cache directory not found"
  fi

  # 2. ~/Library/Logs
  category_name="System Logs"
  target_path="${HOME}/Library/Logs"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "System logs: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 3. ~/Library/Developer/Xcode/DerivedData
  category_name="Xcode DerivedData"
  target_path="${HOME}/Library/Developer/Xcode/DerivedData"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "Xcode DerivedData: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: Not installed"
  fi

  # 4. Homebrew cache
  category_name="Homebrew Cache"
  if command -v brew &>/dev/null; then
    target_path=$(brew --cache 2>/dev/null)
    if [[ -n "${target_path}" && -d "${target_path}" ]]; then
      size_bytes=$(mac_ops_get_dir_size "${target_path}")
      formatted_size=$(mac_ops_format_bytes "${size_bytes}")
      if _mac_ops_analyze_in_caches "${target_path}"; then
        # Default location ~/Library/Caches/Homebrew: already in System Cache
        print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size} (included in System Cache)"
      else
        print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
        total_bytes=$((total_bytes + size_bytes))
      fi
      mac_ops_log_debug "Homebrew cache: ${formatted_size}"
    else
      print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
    fi
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: Not installed"
  fi

  # 5. npm cache
  category_name="npm Cache"
  target_path="${HOME}/.npm/_cacache"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "npm cache: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 6. yarn cache
  category_name="Yarn Cache"
  target_path="${HOME}/.yarn/cache"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "Yarn cache: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 7. pnpm cache
  category_name="pnpm Store"
  target_path="${HOME}/.pnpm-store"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "pnpm Store: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 8. pip cache
  category_name="pip Cache"
  target_path="${HOME}/.cache/pip"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "pip cache: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 9. Gradle cache
  category_name="Gradle Cache"
  target_path="${HOME}/.gradle/caches"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "Gradle cache: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 10. /tmp (current user files only)
  category_name="Temporary Files (/tmp)"
  # Same scan roots as tmp-cleanup (tests point them at fixtures)
  target_path="${MAC_OPS_TMP_DIR:-/tmp}"
  if [[ -d "${target_path}" ]]; then
    # Calculate only current user's files
    user_tmp_size=0
    while IFS= read -r item; do
      item_size=$(mac_ops_get_dir_size "${item}")
      user_tmp_size=$((user_tmp_size + item_size))
    # -mindepth 1: the scan root itself is not added on top of its children.
    # The root is passed as given, so a symlinked /tmp is not followed: like
    # tmp-cleanup, which never scans it (README, tmp row of "10 Cleanup Modules")
    done < <(find "${target_path}" -mindepth 1 -maxdepth 1 -user "${current_user}" 2>/dev/null)
    formatted_size=$(mac_ops_format_bytes "${user_tmp_size}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + user_tmp_size))
    mac_ops_log_debug "Temporary files: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 11. /private/var/folders (current user files only)
  # Only the top-most directories the user owns are measured: the per-user
  # directory (<xx>/<id>) and its C, T, X, 0 children are all owned by the
  # user, and adding each of them counted the same blocks two or three
  # times. APFS clone directories (*.code_sign_clone) share their blocks
  # with the original app, so they are reported separately and are not
  # part of the reclaimable figure.
  category_name="System Temp Folders"
  target_path="${MAC_OPS_VAR_FOLDERS_DIR:-/private/var/folders}"
  if [[ -d "${target_path}" ]]; then
    user_var_size=0
    local -a var_roots=()
    local var_root="" var_nested=false clone_dir="" clone_size=0
    while IFS= read -r item; do
      var_nested=false
      for var_root in "${var_roots[@]}"; do
        if [[ "${item}" == "${var_root}/"* ]]; then
          var_nested=true
          break
        fi
      done
      [[ "${var_nested}" == "true" ]] && continue
      var_roots+=("${item}")
      item_size=$(mac_ops_get_dir_size "${item}")
      user_var_size=$((user_var_size + item_size))
      while IFS= read -r clone_dir; do
        item_size=$(mac_ops_get_dir_size "${clone_dir}")
        clone_size=$((clone_size + item_size))
      done < <(find "${item}" -type d -name '*.code_sign_clone' -prune 2>/dev/null)
    done < <(find "${target_path}" -maxdepth 3 -type d -user "${current_user}" 2>/dev/null | LC_ALL=C sort)
    user_var_size=$((user_var_size - clone_size))
    (( user_var_size < 0 )) && user_var_size=0
    formatted_size=$(mac_ops_format_bytes "${user_var_size}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    if (( clone_size > 0 )); then
      print -- "  $(mac_ops_color_green '└─') APFS clones (not reclaimable: shares blocks with the original): $(mac_ops_format_bytes "${clone_size}")"
    fi
    total_bytes=$((total_bytes + user_var_size))
    mac_ops_log_debug "System temp folders: ${formatted_size} (APFS clones excluded: ${clone_size} bytes)"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # 12. Browser cache
  print -- "$(mac_ops_color_blue '●') Browser Cache:"

  # Safari
  category_name="  Safari"
  target_path="${HOME}/Library/Caches/com.apple.Safari"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "  $(mac_ops_color_green '└─') Safari: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "Safari cache: ${formatted_size}"
  else
    print -- "  $(mac_ops_color_green '└─') Safari: N/A"
  fi

  # Chrome
  target_path="${HOME}/Library/Caches/Google/Chrome"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    # Inside ~/Library/Caches: already counted in System Cache, not added again
    print -- "  $(mac_ops_color_green '└─') Chrome: ${formatted_size} (included in System Cache)"
    mac_ops_log_debug "Chrome cache: ${formatted_size} (included in System Cache)"
  else
    print -- "  $(mac_ops_color_green '└─') Chrome: Not installed"
  fi

  # Firefox
  target_path="${HOME}/Library/Caches/Firefox"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    # Inside ~/Library/Caches: already counted in System Cache, not added again
    print -- "  $(mac_ops_color_green '└─') Firefox: ${formatted_size} (included in System Cache)"
    mac_ops_log_debug "Firefox cache: ${formatted_size} (included in System Cache)"
  else
    print -- "  $(mac_ops_color_green '└─') Firefox: Not installed"
  fi

  # 12b. JetBrains rollback copies (report only, #115)
  _mac_ops_analyze_jetbrains

  # 13. Docker
  category_name="Docker"
  if command -v docker &>/dev/null && docker info &>/dev/null; then
    docker_size=$(docker system df --format "{{.Size}}" 2>/dev/null | head -1)
    if [[ -n "${docker_size}" ]]; then
      print -- "$(mac_ops_color_blue '●') ${category_name}: ${docker_size}"
      mac_ops_log_debug "Docker: ${docker_size}"
      # Docker size is not included in total_bytes (managed separately)
    else
      print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
    fi
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: Not installed or not running"
  fi

  # 13b. Downloaded Aerial wallpaper and screensaver videos (report only).
  # They are removed in System Settings, not by mac-ops, so they are not part
  # of the reclaimable total. Two locations exist across macOS versions; the
  # same videos can sit in both, possibly as APFS clones that share blocks,
  # so only df tells what removing them frees. Scan roots overridable for tests.
  local -a aerial_dirs=(
    "${MAC_OPS_AERIALS_USER_DIR:-${HOME}/Library/Application Support/com.apple.wallpaper/aerials/videos}"
    "${MAC_OPS_AERIALS_SYSTEM_DIR:-/Library/Application Support/com.apple.idleassetsd/Customer}"
  )
  local aerial_dir="" aerial_found=0
  for aerial_dir in "${aerial_dirs[@]}"; do
    [[ -d "${aerial_dir}" ]] || continue
    if (( aerial_found == 0 )); then
      print -- "$(mac_ops_color_blue '●') Aerial Videos (not reclaimable by mac-ops; remove in System Settings > Wallpaper or Screen Saver):"
    fi
    aerial_found=$((aerial_found + 1))
    size_bytes=$(mac_ops_get_dir_size "${aerial_dir}")
    print -- "  $(mac_ops_color_green '└─') ${aerial_dir}: $(mac_ops_format_bytes "${size_bytes}")"
    mac_ops_log_debug "Aerial videos: ${aerial_dir} ${size_bytes} bytes (not in total)"
  done
  if (( aerial_found > 1 )); then
    print -- "  $(mac_ops_color_green '└─') Both locations can hold the same videos, possibly as APFS clones: check df for what removing them frees"
  fi

  # 14. mac-ops trash
  category_name="mac-ops Trash"
  target_path="${MAC_OPS_TRASH_DIR:-${HOME}/.mac-ops/.trash}"
  if [[ -d "${target_path}" ]]; then
    size_bytes=$(mac_ops_get_dir_size "${target_path}")
    formatted_size=$(mac_ops_format_bytes "${size_bytes}")
    print -- "$(mac_ops_color_blue '●') ${category_name}: ${formatted_size}"
    total_bytes=$((total_bytes + size_bytes))
    mac_ops_log_debug "mac-ops trash: ${formatted_size}"
  else
    print -- "$(mac_ops_color_blue '●') ${category_name}: N/A"
  fi

  # Total summary
  print
  print -- "$(mac_ops_color_bold '==========================================')"
  formatted_size=$(mac_ops_format_bytes "${total_bytes}")
  print -- "$(mac_ops_color_bold "Total Reclaimable Space: $(mac_ops_color_green "${formatted_size}")")"
  print -- "$(mac_ops_color_bold '==========================================')"
  print

  mac_ops_log_info "Disk space analysis completed: Total ${formatted_size}"

  return 0
}
