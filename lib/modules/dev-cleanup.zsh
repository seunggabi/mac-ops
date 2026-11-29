# =============================================================================
# mac-ops: Developer tools cache cleanup module
# Integrated cleanup for Xcode, npm, yarn, pnpm, pip, gradle, CocoaPods, etc.
# =============================================================================

# --- Default settings ---
# Only delete cache items older than this many days (prevents wiping active caches)
MAC_OPS_DEV_CACHE_MAX_AGE_DAYS=${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS:-30}

# -----------------------------------------------------------------------------
# Move every top-level item of a cache directory that passes, in the order
# log-cleanup and tmp-cleanup use, the file-cleanup guard (security software,
# open items, anything used inside since <cutoff>), the protected-path check,
# the size guard and the user ignore rules. Runs in the current shell so mac_ops_trash_move
# keeps its counters. In dry-run mac_ops_trash_move only reports, so dry-run
# lists exactly the items a real run would move.
# Counters, as in every file module: +1 item and its bytes for each item
# mac_ops_trash_move accepted (in dry-run: each item a real run would move).
# REPLY: total size of the items moved (bytes)
# Usage: _mac_ops_dev_trash_items <dir> <reason> <cutoff>
# -----------------------------------------------------------------------------
_mac_ops_dev_trash_items() {
  local _dev_dir="${1}" _dev_reason="${2}" _dev_cutoff="${3}"
  local item="" _dev_sz=0 _dev_moved=0

  for item in "${_dev_dir}"/*(N); do
    [[ ! -e "${item}" ]] && continue
    mac_ops_item_may_move dev "${item}" "${_dev_cutoff}" || continue
    _dev_sz=$(mac_ops_get_dir_size "${item}")
    if mac_ops_trash_move "${item}" "${_dev_reason}" "dev-cleanup"; then
      _dev_moved=$((_dev_moved + _dev_sz))
      MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
      MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + _dev_sz))
    fi
  done

  REPLY="${_dev_moved}"
  return 0
}

# -----------------------------------------------------------------------------
# Xcode cache cleanup
# DerivedData and CoreSimulator cache; Archives are only reported
# -----------------------------------------------------------------------------
_mac_ops_dev_xcode() {
  local xcode_derived="${HOME}/Library/Developer/Xcode/DerivedData"
  local xcode_archives="${HOME}/Library/Developer/Xcode/Archives"
  local xcode_simulator="${HOME}/Library/Developer/CoreSimulator/Caches"

  local has_xcode=false

  # Consider Xcode installed if any related directory exists
  if [[ -d "${xcode_derived}" || -d "${xcode_archives}" || -d "${xcode_simulator}" ]]; then
    has_xcode=true
  fi

  if [[ "${has_xcode}" == "false" ]]; then
    mac_ops_log_debug "Xcode is not installed. Skipping."
    return 0
  fi

  # DerivedData and simulator caches are in use while Xcode builds
  if _mac_ops_fc_exec_running "/Xcode.app/Contents/MacOS/Xcode" || _mac_ops_fc_tool_running xcodebuild; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): Xcode caches (reason: Xcode is running)"
    return 0
  fi

  mac_ops_log_info "Cleaning Xcode cache..."

  local _dev_cutoff="" _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # DerivedData: only items with nothing inside modified or read within
  # MAC_OPS_DEV_CACHE_MAX_AGE_DAYS (a project opened last week keeps its index).
  # A DerivedData folder of size 0 (only empty trees or 0-byte files) is left
  # alone, as CoreSimulator and the package-manager caches are.
  local derived_size=0
  [[ -d "${xcode_derived}" ]] && derived_size=$(mac_ops_get_dir_size "${xcode_derived}")
  if [[ -d "${xcode_derived}" && ${derived_size} -gt 0 ]]; then
    _mac_ops_dev_trash_items "${xcode_derived}" "Xcode DerivedData cleanup" "${_dev_cutoff}"
    _dev_cleaned="${REPLY}"

    if [[ "${MAC_OPS_DRY_RUN}" != "true" && ${_dev_cleaned} -gt 0 ]]; then
      mac_ops_log_info "Xcode DerivedData cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
    fi
  fi

  # Archives are shipped build products with their dSYMs (needed to
  # symbolicate crash reports): data, not cache. Reported, never moved.
  if [[ -d "${xcode_archives}" ]]; then
    local archive_count=0
    local archive_size=0
    local archive=""
    while IFS= read -r archive; do
      [[ -z "${archive}" ]] && continue
      archive_count=$((archive_count + 1))
      archive_size=$((archive_size + $(mac_ops_get_dir_size "${archive}")))
    done < <(find "${xcode_archives}" -maxdepth 3 -type d -name '*.xcarchive' -prune 2>/dev/null)
    if [[ ${archive_count} -gt 0 ]]; then
      mac_ops_log_info "Xcode Archives: ${archive_count} archives, $(mac_ops_format_bytes ${archive_size}) in ${xcode_archives} (reported only, never moved; delete old ones in Xcode Organizer)"
    fi
  fi

  # CoreSimulator Caches: same item checks and age cutoff as DerivedData;
  # only what was actually moved is counted. A Caches folder of size 0 (only
  # empty trees or 0-byte files) is left alone, as the package-manager
  # caches are.
  local sim_size=0
  [[ -d "${xcode_simulator}" ]] && sim_size=$(mac_ops_get_dir_size "${xcode_simulator}")
  if [[ -d "${xcode_simulator}" && ${sim_size} -gt 0 ]]; then
    _mac_ops_dev_trash_items "${xcode_simulator}" "Xcode Simulator cache cleanup" "${_dev_cutoff}"
    _dev_cleaned="${REPLY}"

    if [[ "${MAC_OPS_DRY_RUN}" != "true" && ${_dev_cleaned} -gt 0 ]]; then
      mac_ops_log_info "Xcode Simulator cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
    fi
  fi

  return 0
}

# -----------------------------------------------------------------------------
# npm cache cleanup
# Items of ~/.npm/_cacache not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
# -----------------------------------------------------------------------------
_mac_ops_dev_npm() {
  if ! command -v npm &>/dev/null; then
    mac_ops_log_debug "npm is not installed. Skipping."
    return 0
  fi

  local npm_cache="${HOME}/.npm/_cacache"

  if [[ ! -d "${npm_cache}" ]]; then
    mac_ops_log_debug "npm cache directory does not exist."
    return 0
  fi

  # The cache is in use while its package manager runs
  if _mac_ops_fc_manager_running "npm"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${npm_cache} (reason: npm is running)"
    return 0
  fi

  local cache_size
  cache_size=$(mac_ops_get_dir_size "${npm_cache}")

  if [[ ${cache_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning npm cache..."

  local _dev_cutoff _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # Only items with nothing inside used within the threshold (the top-level
  # mtime alone says nothing)
  _mac_ops_dev_trash_items "${npm_cache}" "npm cache cleanup" "${_dev_cutoff}"
  _dev_cleaned="${REPLY}"

  # Dry-run takes the same per-item path (mac_ops_trash_move only reports)
  # and states the size of the items that would move, not of the directory
  if [[ ${_dev_cleaned} -gt 0 && "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will clean npm cache: ${npm_cache} ($(mac_ops_format_bytes ${_dev_cleaned}))"
  elif [[ ${_dev_cleaned} -gt 0 ]]; then
    mac_ops_log_info "npm cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# yarn cache cleanup
# Items of ~/.yarn/cache not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
# -----------------------------------------------------------------------------
_mac_ops_dev_yarn() {
  if ! command -v yarn &>/dev/null; then
    mac_ops_log_debug "yarn is not installed. Skipping."
    return 0
  fi

  local yarn_cache="${HOME}/.yarn/cache"

  if [[ ! -d "${yarn_cache}" ]]; then
    mac_ops_log_debug "yarn cache directory does not exist."
    return 0
  fi

  # The cache is in use while its package manager runs
  if _mac_ops_fc_manager_running "yarn"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${yarn_cache} (reason: yarn is running)"
    return 0
  fi

  local cache_size
  cache_size=$(mac_ops_get_dir_size "${yarn_cache}")

  if [[ ${cache_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning yarn cache..."

  local _dev_cutoff _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # Only items with nothing inside used within the threshold (the top-level
  # mtime alone says nothing)
  _mac_ops_dev_trash_items "${yarn_cache}" "yarn cache cleanup" "${_dev_cutoff}"
  _dev_cleaned="${REPLY}"

  # Dry-run takes the same per-item path (mac_ops_trash_move only reports)
  # and states the size of the items that would move, not of the directory
  if [[ ${_dev_cleaned} -gt 0 && "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will clean yarn cache: ${yarn_cache} ($(mac_ops_format_bytes ${_dev_cleaned}))"
  elif [[ ${_dev_cleaned} -gt 0 ]]; then
    mac_ops_log_info "yarn cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# pnpm cache cleanup
# Items of ~/.pnpm-store not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
# -----------------------------------------------------------------------------
_mac_ops_dev_pnpm() {
  if ! command -v pnpm &>/dev/null; then
    mac_ops_log_debug "pnpm is not installed. Skipping."
    return 0
  fi

  local pnpm_store="${HOME}/.pnpm-store"

  if [[ ! -d "${pnpm_store}" ]]; then
    mac_ops_log_debug "pnpm store directory does not exist."
    return 0
  fi

  # The cache is in use while its package manager runs
  if _mac_ops_fc_manager_running "pnpm"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${pnpm_store} (reason: pnpm is running)"
    return 0
  fi

  local store_size
  store_size=$(mac_ops_get_dir_size "${pnpm_store}")

  if [[ ${store_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning pnpm store..."

  local _dev_cutoff _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # Only items with nothing inside used within the threshold (the top-level
  # mtime alone says nothing)
  _mac_ops_dev_trash_items "${pnpm_store}" "pnpm store cleanup" "${_dev_cutoff}"
  _dev_cleaned="${REPLY}"

  # Dry-run takes the same per-item path (mac_ops_trash_move only reports)
  # and states the size of the items that would move, not of the directory
  if [[ ${_dev_cleaned} -gt 0 && "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will clean pnpm store: ${pnpm_store} ($(mac_ops_format_bytes ${_dev_cleaned}))"
  elif [[ ${_dev_cleaned} -gt 0 ]]; then
    mac_ops_log_info "pnpm store cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# pip cache cleanup
# Items of ~/.cache/pip not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
# -----------------------------------------------------------------------------
_mac_ops_dev_pip() {
  if ! command -v pip &>/dev/null && ! command -v pip3 &>/dev/null; then
    mac_ops_log_debug "pip is not installed. Skipping."
    return 0
  fi

  local pip_cache="${HOME}/.cache/pip"

  if [[ ! -d "${pip_cache}" ]]; then
    mac_ops_log_debug "pip cache directory does not exist."
    return 0
  fi

  # The cache is in use while its package manager runs
  if _mac_ops_fc_manager_running "pip"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${pip_cache} (reason: pip is running)"
    return 0
  fi

  local cache_size
  cache_size=$(mac_ops_get_dir_size "${pip_cache}")

  if [[ ${cache_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning pip cache..."

  local _dev_cutoff _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # Only items with nothing inside used within the threshold (the top-level
  # mtime alone says nothing)
  _mac_ops_dev_trash_items "${pip_cache}" "pip cache cleanup" "${_dev_cutoff}"
  _dev_cleaned="${REPLY}"

  # Dry-run takes the same per-item path (mac_ops_trash_move only reports)
  # and states the size of the items that would move, not of the directory
  if [[ ${_dev_cleaned} -gt 0 && "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will clean pip cache: ${pip_cache} ($(mac_ops_format_bytes ${_dev_cleaned}))"
  elif [[ ${_dev_cleaned} -gt 0 ]]; then
    mac_ops_log_info "pip cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# gradle cache cleanup
# Items of ~/.gradle/caches not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS,
# except the modules-* dependency artifacts
# -----------------------------------------------------------------------------
_mac_ops_dev_gradle() {
  if ! command -v gradle &>/dev/null; then
    mac_ops_log_debug "gradle is not installed. Skipping."
    return 0
  fi

  local gradle_cache="${HOME}/.gradle/caches"

  if [[ ! -d "${gradle_cache}" ]]; then
    mac_ops_log_debug "gradle cache directory does not exist."
    return 0
  fi

  # The cache is in use while its package manager runs
  if _mac_ops_fc_manager_running "gradle"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${gradle_cache} (reason: gradle is running)"
    return 0
  fi

  local cache_size
  cache_size=$(mac_ops_get_dir_size "${gradle_cache}")

  if [[ ${cache_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning gradle cache..."

  local _dev_cutoff _dev_sz _dev_item_name _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  for item in "${gradle_cache}"/*(N); do
    [[ ! -e "${item}" ]] && continue
    _dev_item_name=$(basename "${item}")

    # Protect downloaded dependency artifacts (modules-*) from cleanup.
    # These JARs are shared across all projects and expensive to re-download.
    # Deleting them causes build failures in offline environments.
    if [[ "${_dev_item_name}" == modules-* ]]; then
      mac_ops_log_debug "Skipping gradle dependency artifacts: ${_dev_item_name}"
      continue
    fi

    # Skip security software paths, open items and anything used inside
    # within the threshold (the top-level mtime alone says nothing), then
    # protected paths, the size guard and the user ignore rules
    # (mac_ops_item_may_move, profile dev)
    if ! mac_ops_item_may_move dev "${item}" "${_dev_cutoff}"; then
      continue
    fi
    _dev_sz=$(mac_ops_get_dir_size "${item}")
    if mac_ops_trash_move "${item}" "gradle cache cleanup" "dev-cleanup"; then
      _dev_cleaned=$((_dev_cleaned + _dev_sz))
      MAC_OPS_CLEANED_COUNT=$((${MAC_OPS_CLEANED_COUNT:-0} + 1))
      MAC_OPS_CLEANED_BYTES=$((${MAC_OPS_CLEANED_BYTES:-0} + _dev_sz))
    fi
  done

  # Dry-run takes the same per-item path (mac_ops_trash_move only reports)
  # and states the size of the items that would move, not of the directory
  if [[ ${_dev_cleaned} -gt 0 && "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will clean gradle cache: ${gradle_cache} ($(mac_ops_format_bytes ${_dev_cleaned}))"
  elif [[ ${_dev_cleaned} -gt 0 ]]; then
    mac_ops_log_info "gradle cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# CocoaPods cache cleanup
# Items of ~/Library/Caches/CocoaPods not used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
# -----------------------------------------------------------------------------
_mac_ops_dev_cocoapods() {
  if ! command -v pod &>/dev/null; then
    mac_ops_log_debug "CocoaPods is not installed. Skipping."
    return 0
  fi

  local pod_cache="${HOME}/Library/Caches/CocoaPods"

  if [[ ! -d "${pod_cache}" ]]; then
    mac_ops_log_debug "CocoaPods cache directory does not exist."
    return 0
  fi

  # The cache is in use while CocoaPods runs
  if _mac_ops_fc_manager_running "pod"; then
    mac_ops_log_debug "Protected, skipped (dev-cleanup): ${pod_cache} (reason: pod is running)"
    return 0
  fi

  local cache_size
  cache_size=$(mac_ops_get_dir_size "${pod_cache}")

  if [[ ${cache_size} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "Cleaning CocoaPods cache..."

  local _dev_cutoff="" _dev_cleaned=0
  _dev_cutoff=$(_mac_ops_fc_cutoff_time "${MAC_OPS_DEV_CACHE_MAX_AGE_DAYS}")

  # Only items with nothing inside used within MAC_OPS_DEV_CACHE_MAX_AGE_DAYS
  _mac_ops_dev_trash_items "${pod_cache}" "CocoaPods cache cleanup" "${_dev_cutoff}"
  _dev_cleaned="${REPLY}"

  if [[ "${MAC_OPS_DRY_RUN}" == "true" || ${_dev_cleaned} -eq 0 ]]; then
    return 0
  fi

  mac_ops_log_info "CocoaPods cache cleanup completed: $(mac_ops_format_bytes ${_dev_cleaned})"

  return 0
}

# -----------------------------------------------------------------------------
# Virtualenvs whose interpreter is gone (#116)
# A venv whose bin/python symlink points at a removed interpreter (for example
# after a Homebrew python@3.x was uninstalled) cannot run. Scanned roots are
# bounded: the pre-commit environments <pre-commit home>/repo*/py_env-* only,
# never the whole HOME. The pre-commit home is where pre-commit itself keeps
# them: $PRE_COMMIT_HOME, else $XDG_CACHE_HOME/pre-commit, else
# ~/.cache/pre-commit. Tool venvs: _mac_ops_dev_dangling_tool_venvs (#136).
# Reported, never moved: a venv without its requirements cannot be rebuilt,
# and pre-commit rebuilds its own environments on the next "pre-commit run".
# Logging: the count/total summary at INFO; each venv at DEBUG, except in
# dry-run, where per-item lines are INFO as the [DRY_RUN] lines of the trash
# are, so a dry-run lists every venv without --verbose.
# -----------------------------------------------------------------------------
# Prints the missing interpreter of a venv whose bin/python is dangling, and
# returns 1 when <venv> has no pyvenv.cfg or its bin/python is not dangling.
_mac_ops_dev_venv_missing_interpreter() {
  local venv="$1" py="$1/bin/python" target="" link="" hops=0
  [[ -f "${venv}/pyvenv.cfg" && -L "${py}" && ! -e "${py}" ]] || return 1
  # Follow the link chain (python -> python3.11 -> ...) to the missing end
  target="${py}"
  while [[ -L "${target}" && ${hops} -lt 16 ]]; do
    link=$(readlink "${target}" 2>/dev/null) || break
    [[ "${link}" == /* ]] || link="${target:h}/${link}"
    target="${link}"
    hops=$((hops + 1))
  done
  [[ "${target}" == "${py}" ]] && target="unknown"
  print -r -- "${target}"
}

_mac_ops_dev_dangling_venvs() {
  local pc_home="${PRE_COMMIT_HOME:-${XDG_CACHE_HOME:-${HOME}/.cache}/pre-commit}"
  local venv="" target="" line="" _dev_sz=0 _dev_total=0 _dev_found=0

  # (N/): real directories only; a symlinked env dir is not followed
  for venv in "${pc_home}"/repo*/py_env-*(N/); do
    target=$(_mac_ops_dev_venv_missing_interpreter "${venv}") || continue
    _dev_sz=$(mac_ops_get_dir_size "${venv}")
    _dev_found=$((_dev_found + 1))
    _dev_total=$((_dev_total + _dev_sz))
    line="Dangling virtualenv: ${venv}, $(mac_ops_format_bytes ${_dev_sz}) (interpreter missing: ${target}; pre-commit rebuilds it on the next 'pre-commit run'; reported only, never moved)"
    if [[ "${MAC_OPS_DRY_RUN}" == "true" ]]; then
      mac_ops_log_info "${line}"
    else
      mac_ops_log_debug "${line}"
    fi
  done

  if [[ ${_dev_found} -gt 0 ]]; then
    mac_ops_log_info "Dangling virtualenvs (pre-commit): ${_dev_found}, $(mac_ops_format_bytes ${_dev_total}) in ${pc_home} (reported only, never moved; 'pre-commit run' rebuilds them)"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Tool virtualenvs whose interpreter is gone (#136)
# Same test and logging as _mac_ops_dev_dangling_venvs, over the default venv
# roots of Python tools, one level of venvs each (hatch: three), never HOME:
#   pipx              $PIPX_HOME/venvs/*, else ~/.local/pipx/venvs/* and
#                     ${XDG_DATA_HOME:-~/Library/Application Support}/pipx/venvs/*
#   poetry            ${POETRY_VIRTUALENVS_PATH:-${POETRY_CACHE_DIR:-~/Library/Caches/pypoetry}/virtualenvs}/*
#   pyenv-virtualenv  ${PYENV_ROOT:-~/.pyenv}/versions/*/envs/*
#   virtualenvwrapper ${WORKON_HOME:-~/.virtualenvs}/*
#   uv tool           ${UV_TOOL_DIR:-${XDG_DATA_HOME:-~/.local/share}/uv/tools}/*
#   hatch             ${HATCH_DATA_DIR:-~/Library/Application Support/hatch}/env/virtual/*/*/*
# Locations set only in a tool's config file are not read. A venv found under
# two roots is reported once. Reported, never moved: these venvs have no
# requirements file to rebuild them from.
# -----------------------------------------------------------------------------
_mac_ops_dev_dangling_tool_venvs() {
  local data_home="${XDG_DATA_HOME:-${HOME}/Library/Application Support}"
  local -a roots
  local -A seen
  local entry="" tool="" root="" pattern="" venv="" target="" line="" _dev_sz=0 _dev_total=0 _dev_found=0

  # Entries are <tool>|<root>|<pattern>: the root is literal, only the
  # pattern is globbed
  if [[ -n "${PIPX_HOME}" ]]; then
    roots+=("pipx|${PIPX_HOME}/venvs|*")
  else
    roots+=("pipx|${HOME}/.local/pipx/venvs|*" "pipx|${data_home}/pipx/venvs|*")
  fi
  roots+=(
    "poetry|${POETRY_VIRTUALENVS_PATH:-${POETRY_CACHE_DIR:-${HOME}/Library/Caches/pypoetry}/virtualenvs}|*"
    "pyenv-virtualenv|${PYENV_ROOT:-${HOME}/.pyenv}/versions|*/envs/*"
    "virtualenvwrapper|${WORKON_HOME:-${HOME}/.virtualenvs}|*"
    "uv tool|${UV_TOOL_DIR:-${XDG_DATA_HOME:-${HOME}/.local/share}/uv/tools}|*"
    "hatch|${HATCH_DATA_DIR:-${HOME}/Library/Application Support/hatch}/env/virtual|*/*/*"
  )

  for entry in "${roots[@]}"; do
    tool="${entry%%|*}"
    root="${entry#*|}"
    root="${root%|*}"
    # (N/): real directories only; a symlinked env dir is not followed
    pattern="${entry##*|}(N/)"
    # shellcheck disable=SC2296
    for venv in "${root}"/${~pattern}; do
      [[ -n "${seen[${venv:A}]}" ]] && continue
      target=$(_mac_ops_dev_venv_missing_interpreter "${venv}") || continue
      seen[${venv:A}]=1
      _dev_sz=$(mac_ops_get_dir_size "${venv}")
      _dev_found=$((_dev_found + 1))
      _dev_total=$((_dev_total + _dev_sz))
      line="Dangling virtualenv: ${venv}, $(mac_ops_format_bytes ${_dev_sz}) (${tool}; interpreter missing: ${target}; reported only, never moved)"
      if [[ "${MAC_OPS_DRY_RUN}" == "true" ]]; then
        mac_ops_log_info "${line}"
      else
        mac_ops_log_debug "${line}"
      fi
    done
  done

  if [[ ${_dev_found} -gt 0 ]]; then
    mac_ops_log_info "Dangling virtualenvs (tools): ${_dev_found}, $(mac_ops_format_bytes ${_dev_total}) (reported only, never moved; reinstall the tool or recreate the venv)"
  fi

  return 0
}

# -----------------------------------------------------------------------------
# Developer tools integrated cleanup main function
# Call all sub-functions sequentially
# -----------------------------------------------------------------------------
mac_ops_dev_cleanup() {
  mac_ops_log_info "Starting developer tools cache cleanup..."

  # Execute cleanup for each development tool
  _mac_ops_dev_xcode
  _mac_ops_dev_npm
  _mac_ops_dev_yarn
  _mac_ops_dev_pnpm
  _mac_ops_dev_pip
  _mac_ops_dev_gradle
  _mac_ops_dev_cocoapods
  # Report only, after every tool that moves anything
  _mac_ops_dev_dangling_venvs
  _mac_ops_dev_dangling_tool_venvs

  mac_ops_log_info "Developer tools cache cleanup completed"
  return 0
}
