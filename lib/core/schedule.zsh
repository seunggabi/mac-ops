# =============================================================================
# mac-ops: launchd scheduling
# The two launchd agents: "cleanup" (com.mac-ops.cleanup, hourly
# "run --scheduled") and "monitor" (com.mac-ops.monitor, every 5 min).
# This file owns where their plists live, how a template is rendered, which
# executable path is written into it (upgrade-safe Homebrew path), launchctl,
# and how an installed plist is read. Callers know none of that.
#
# Public interface (every result is in the MAC_OPS_SCHEDULE associative array;
# label and plist are always set):
#   mac_ops_schedule_install <cleanup|monitor>
#       Render the template and (re)load the agent. Sets program. Values are
#       XML-escaped and substituted literally; the result is checked with
#       plutil -lint before the installed plist is touched, so a failed
#       render leaves the old agent as it was. The plist is rendered beside
#       the destination and renamed into place; when the rename fails the
#       previous plist is loaded again. Log paths are under
#       MAC_OPS_HOME; a non-default MAC_OPS_HOME is also passed to the agent
#       (EnvironmentVariables), so the agent and its logs use the same home.
#       Returns 1 (after logging an ERROR) when the template is missing,
#       MAC_OPS_HOME is not absolute, the render is not a valid plist or
#       launchctl did not load it. A plist that does not load is not left
#       installed: the previous plist is put back and loaded again, or the
#       new plist is removed. A dry run logs what it would do, returns 0.
#   mac_ops_schedule_remove <cleanup|monitor>
#       Unload the agent and delete its plist. Sets result to "absent" (no
#       plist), "dry-run" (logged, nothing changed) or "removed" and returns
#       0. Returns 1 after logging an ERROR with result "still-loaded" (the
#       label is still loaded after launchctl unload; the plist is kept so
#       the removal can be retried) or "not-removed" (the plist could not be
#       deleted).
#   mac_ops_schedule_rotate_logs <cleanup|monitor>
#       Rename the agent's launchd stdout/stderr log to <file>.1 when it is
#       larger than MAC_OPS_LOG_MAX_SIZE. Returns 0.
#   mac_ops_schedule_state <cleanup|monitor> [launch_agents_dir] [field...]
#       Read-only. Always sets dir and installed (true/false). Each field
#       named is also looked up, and nothing else is (no other launchctl or
#       plist reads):
#         loaded        true/false (launchctl list <label>)
#         interval      scheduling interval in seconds, "" when unknown or
#                       not installed
#         installed_at  plist modification time (epoch), "" when unknown
#         program       program path in the plist ("" when unreadable) and
#                       program_state: OK, BROKEN (unreadable or not an
#                       existing executable file) or STALE (versioned
#                       Homebrew Cellar path, deleted by the next "brew
#                       upgrade"). For BROKEN, program_problem says why:
#                       unreadable (no path in the plist), missing (no such
#                       file), directory (the path is a directory) or
#                       not-executable (exists, no execute permission);
#                       "" otherwise
#       Returns 0 (1 only for an unknown agent or field name).
# Everything else here is private. Tests replace _mac_ops_agent_loaded and
# call _mac_ops_agent_interval / _mac_ops_agent_bin_path directly.
# =============================================================================
# zsh-only parameter flags; false positives in bash mode
# shellcheck disable=SC2296

typeset -gA MAC_OPS_SCHEDULE

# -----------------------------------------------------------------------------
# Reset MAC_OPS_SCHEDULE for <agent> and fill label, plist and dir.
# Usage: _mac_ops_schedule_resolve <cleanup|monitor> [launch_agents_dir]
# -----------------------------------------------------------------------------
_mac_ops_schedule_resolve() {
  MAC_OPS_SCHEDULE=()
  case "${1}" in
    cleanup|monitor) ;;
    *)
      print -r -- "[ERROR] unknown launchd agent: ${1}" >&2
      return 1
      ;;
  esac
  local dir="${2:-${HOME}/Library/LaunchAgents}"
  MAC_OPS_SCHEDULE[agent]="${1}"
  MAC_OPS_SCHEDULE[label]="com.mac-ops.${1}"
  MAC_OPS_SCHEDULE[dir]="${dir}"
  MAC_OPS_SCHEDULE[plist]="${dir}/com.mac-ops.${1}.plist"
  return 0
}

# -----------------------------------------------------------------------------
# Path of the mac-ops executable to write into a launchd plist.
# Usage: _mac_ops_agent_bin_path [resolved_script_path]
#
# A Homebrew install runs from <prefix>/Cellar/<formula>/<version>/libexec/...,
# and that directory is deleted by "brew upgrade". An agent registered with it
# keeps failing silently after the upgrade. When the script lives in a Cellar,
# use the version-independent <prefix>/opt/<formula>/... path instead (or the
# <prefix>/bin/mac-ops wrapper). Any other install keeps the resolved path.
# -----------------------------------------------------------------------------
_mac_ops_agent_bin_path() {
  local resolved="${1:-${MAC_OPS_ROOT}/bin/mac-ops}"

  if [[ "${resolved}" == */Cellar/*/*/libexec/bin/mac-ops ]]; then
    local prefix="${resolved%%/Cellar/*}"
    local rest="${resolved#*/Cellar/}"
    local formula="${rest%%/*}"
    local stable="${prefix}/opt/${formula}/libexec/bin/mac-ops"
    local wrapper="${prefix}/bin/mac-ops"

    if [[ -x "${stable}" ]]; then
      print -r -- "${stable}"
      return 0
    fi
    if [[ -x "${wrapper}" ]]; then
      print -r -- "${wrapper}"
      return 0
    fi
  fi

  print -r -- "${resolved}"
  return 0
}

# -----------------------------------------------------------------------------
# Is a launchd agent loaded? Read-only (launchctl list <label>). Tests
# replace this function.
# Usage: _mac_ops_agent_loaded <label>
# -----------------------------------------------------------------------------
_mac_ops_agent_loaded() {
  launchctl list "${1}" >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# Scheduling interval of an installed agent plist in seconds (REPLY, empty
# when unknown). StartInterval is used as is; for StartCalendarInterval (its
# first entry if it is a list) the interval is the period of the coarsest
# field set: Month 1 year, Day 31 days, Weekday 7 days, Hour 1 day,
# Minute only 1 hour.
# Usage: _mac_ops_agent_interval <plist>
# -----------------------------------------------------------------------------
_mac_ops_agent_interval() {
  local plist="${1}" v base
  REPLY=""
  v=$(plutil -extract StartInterval raw -o - "${plist}" 2>/dev/null) || v=""
  if [[ "${v}" =~ ^[0-9]+$ && "${v}" -gt 0 ]]; then
    REPLY="${v}"
    return 0
  fi
  base="StartCalendarInterval"
  if plutil -extract "${base}.0" xml1 -o - "${plist}" >/dev/null 2>&1; then
    base="${base}.0"
  fi
  plutil -extract "${base}" xml1 -o - "${plist}" >/dev/null 2>&1 || return 0
  # <field> <seconds> pairs, coarsest first (zsh arrays are 1-based)
  local -a pairs
  pairs=(Month 31536000 Day 2678400 Weekday 604800 Hour 86400 Minute 3600)
  local i
  for (( i = 1; i < ${#pairs[@]}; i += 2 )); do
    if plutil -extract "${base}.${pairs[i]}" raw -o - "${plist}" >/dev/null 2>&1; then
      REPLY="${pairs[i+1]}"
      return 0
    fi
  done
  # A dict with no fields fires every minute
  REPLY=60
  return 0
}

# -----------------------------------------------------------------------------
# Escape a value for an XML text node (& first, then < and >).
# -----------------------------------------------------------------------------
_mac_ops_xml_escape() {
  local s="${1//&/&amp;}"
  s="${s//\</&lt;}"
  s="${s//\>/&gt;}"
  print -rn -- "${s}"
}

# -----------------------------------------------------------------------------
# Render a plist template into <out> and validate it.
# Usage: _mac_ops_schedule_render <template> <bin_path> <home_path> <out>
# The placeholders are replaced with zsh string substitution, so no character
# of a value has a special meaning (no sed). A home other than
# ${HOME}/.mac-ops is also added as EnvironmentVariables.MAC_OPS_HOME, so the
# agent uses the home its log paths point at; the default home adds nothing
# (the plist is the same as before). Returns 1 unless plutil -lint accepts it.
# -----------------------------------------------------------------------------
_mac_ops_schedule_render() {
  local src="$1" bin="$2" home="$3" out="$4" text e_bin e_home head result=""
  local p_bin="REPLACEME_MAC_OPS_BIN" p_home="REPLACEME_MAC_OPS_HOME"
  [[ -r "${src}" ]] || return 1
  text="$(cat -- "${src}"; print -n .)"
  text="${text%.}"
  e_bin=$(_mac_ops_xml_escape "${bin}")
  e_home=$(_mac_ops_xml_escape "${home}")
  # One pass over the template: an inserted value is never scanned again, so
  # a path that contains a placeholder name is written as it is
  while [[ "${text}" == *REPLACEME_MAC_OPS_* ]]; do
    head="${text%%REPLACEME_MAC_OPS_*}"
    result+="${head}"
    text="${text:${#head}}"
    if [[ "${text}" == "${p_bin}"* ]]; then
      result+="${e_bin}"; text="${text:${#p_bin}}"
    elif [[ "${text}" == "${p_home}"* ]]; then
      result+="${e_home}"; text="${text:${#p_home}}"
    else
      result+="REPLACEME_MAC_OPS_"; text="${text:18}"
    fi
  done
  result+="${text}"
  print -rn -- "${result}" > "${out}" || return 1
  if [[ "${home}" != "${HOME}/.mac-ops" ]]; then
    plutil -insert EnvironmentVariables.MAC_OPS_HOME -string "${home}" "${out}" >/dev/null 2>&1 || return 1
  fi
  plutil -lint -s "${out}" >/dev/null 2>&1 || return 1
  return 0
}

# -----------------------------------------------------------------------------
# launchctl load <plist>, then check that <label> is listed. launchctl load
# can exit 0 and only print the failure, so its output is checked too.
# Returns 1 on failure with "exit <rc>[: <output>]" in REPLY.
# Usage: _mac_ops_schedule_load <plist> <label>
# -----------------------------------------------------------------------------
_mac_ops_schedule_load() {
  local out="" rc=0
  REPLY=""
  out=$(launchctl load "${1}" 2>&1) || rc=$?
  if (( rc != 0 )) || [[ "${out:l}" == *"load failed"* || "${out:l}" == *error* ]] \
    || ! launchctl list "${2}" >/dev/null 2>&1; then
    REPLY="exit ${rc}${out:+: ${out}}"
    return 1
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Render the agent's launchd plist template and (re)register the agent.
# Usage: mac_ops_schedule_install <cleanup|monitor>
# Sets MAC_OPS_SCHEDULE[program] to the executable path written into the
# plist (also on failure and in a dry run).
# -----------------------------------------------------------------------------
mac_ops_schedule_install() {
  _mac_ops_schedule_resolve "${1:-}" || return 1
  local plist_name="${MAC_OPS_SCHEDULE[label]}.plist"
  local plist_src="${MAC_OPS_ROOT}/launchd/${plist_name}"
  local plist_dst="${MAC_OPS_SCHEDULE[plist]}"
  # Log paths in the plist follow MAC_OPS_HOME (default ~/.mac-ops)
  local home_path="${MAC_OPS_HOME:-${HOME}/.mac-ops}"
  local bin_path
  bin_path=$(_mac_ops_agent_bin_path)

  if [[ ! -f "${plist_src}" ]]; then
    mac_ops_log_error "plist template not found: ${plist_src}"
    return 1
  fi
  if [[ "${home_path}" != /* ]]; then
    mac_ops_log_error "MAC_OPS_HOME must be an absolute path (got: ${home_path}); ${plist_dst} not changed"
    return 1
  fi

  if [[ "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    mac_ops_log_info "[DRY_RUN] Will write ${plist_dst} (runs ${bin_path}) and load it with launchctl"
    MAC_OPS_SCHEDULE[program]="${bin_path}"
    return 0
  fi

  # 1. Ensure LaunchAgents directory and the log directory launchd writes to
  mkdir -p "${MAC_OPS_SCHEDULE[dir]}" 2>/dev/null || true
  mkdir -p "${home_path}/.logs" 2>/dev/null || true

  # 2. Render into a temp file beside the destination (same directory, so
  #    step 4 is a rename) and validate it. Its name does not end in .plist,
  #    so launchd never reads it. Nothing installed is touched until the
  #    rendered plist passes plutil -lint. An interrupt (INT, TERM, HUP) from
  #    here on removes the temp file; the trap is local to this function.
  local tmp_plist="" prev_plist="" dst_dir="${MAC_OPS_SCHEDULE[dir]}" had_old=false
  setopt local_options local_traps
  trap 'rm -f -- ${tmp_plist:+"${tmp_plist}"} ${prev_plist:+"${prev_plist}"}; exit 130' INT
  trap 'rm -f -- ${tmp_plist:+"${tmp_plist}"} ${prev_plist:+"${prev_plist}"}; exit 143' TERM
  trap 'rm -f -- ${tmp_plist:+"${tmp_plist}"} ${prev_plist:+"${prev_plist}"}; exit 129' HUP
  if ! tmp_plist=$(mktemp "${dst_dir}/.${plist_name}.new.XXXXXX" 2>/dev/null); then
    tmp_plist=""
    mac_ops_log_error "cannot create a temp file in ${dst_dir} to render ${plist_name}; ${plist_dst} not changed"
    return 1
  fi
  if ! _mac_ops_schedule_render "${plist_src}" "${bin_path}" "${home_path}" "${tmp_plist}"; then
    rm -f -- "${tmp_plist}"
    mac_ops_log_error "rendering ${plist_src} did not give a valid plist (MAC_OPS_HOME: ${home_path}); ${plist_dst} not changed"
    return 1
  fi
  # mktemp creates the file 0600; a plist written by cat > had 0644
  chmod 644 "${tmp_plist}" 2>/dev/null || true

  # 3. Keep a copy of a previous plist (put back if the new one does not
  #    load), then unload the previous agent: launchd keeps the old
  #    definition (and its old executable path) if the label is still loaded
  if [[ -f "${plist_dst}" ]]; then
    had_old=true
    if ! prev_plist=$(mktemp "${dst_dir}/.${plist_name}.prev.XXXXXX" 2>/dev/null) \
      || ! cp -p -- "${plist_dst}" "${prev_plist}" 2>/dev/null; then
      rm -f -- "${tmp_plist}" ${prev_plist:+"${prev_plist}"}
      mac_ops_log_error "cannot keep a copy of ${plist_dst} in ${dst_dir}; ${plist_dst} not changed"
      return 1
    fi
    launchctl unload "${plist_dst}" 2>/dev/null || true
  fi

  # 4. Move the validated plist into place (a rename: the destination is
  #    either the old plist or the new one, never a partly written file).
  #    When that fails the old plist is still in place: load it again.
  if ! mv -f -- "${tmp_plist}" "${plist_dst}" 2>/dev/null; then
    rm -f -- "${tmp_plist}" ${prev_plist:+"${prev_plist}"}
    MAC_OPS_SCHEDULE[program]="${bin_path}"
    if [[ "${had_old}" == "true" ]] && _mac_ops_schedule_load "${plist_dst}" "${MAC_OPS_SCHEDULE[label]}"; then
      mac_ops_log_error "cannot replace ${plist_dst}; the previous agent was loaded again and is unchanged. Fix the cause, then install it again"
    else
      mac_ops_log_error "cannot write ${plist_dst}; the agent is NOT running. Fix the cause, then install it again"
    fi
    return 1
  fi
  tmp_plist=""

  # 5. launchctl load. A failure is an error: the agent would silently never
  #    run. launchctl load can exit 0 and only print the failure, so its
  #    output is checked, then the label must be listed as loaded. A plist
  #    that does not load is not left in LaunchAgents: the previous plist is
  #    put back and loaded again, or (first install) the new one is removed.
  local label="${MAC_OPS_SCHEDULE[label]}" load_err
  if ! _mac_ops_schedule_load "${plist_dst}" "${label}"; then
    load_err="${REPLY}"
    MAC_OPS_SCHEDULE[program]="${bin_path}"
    launchctl unload "${plist_dst}" 2>/dev/null || true
    if [[ "${had_old}" == "true" ]]; then
      if ! mv -f -- "${prev_plist}" "${plist_dst}" 2>/dev/null; then
        # Keep the copy: it is the only one left of the previous plist
        mac_ops_log_error "launchctl load failed for the new ${plist_dst} (${load_err}), and the previous plist could not be put back; the agent is NOT running. A copy of the previous plist is kept at ${prev_plist}. Fix the cause, then install it again"
      elif _mac_ops_schedule_load "${plist_dst}" "${label}"; then
        mac_ops_log_error "launchctl load failed for the new ${plist_dst} (${load_err}); the previous plist was put back and loaded again, so the agent runs as before the install. Fix the cause, then install it again"
      else
        mac_ops_log_error "launchctl load failed for the new ${plist_dst} (${load_err}), and the previous plist could not be loaded again; the agent is NOT running. Fix the cause, then install it again"
      fi
    else
      rm -f -- "${plist_dst}"
      mac_ops_log_error "launchctl load failed for ${plist_dst} (${load_err}); the new plist was removed, the agent is NOT installed. Fix the cause, then install it again"
    fi
    return 1
  fi
  rm -f -- ${prev_plist:+"${prev_plist}"}

  MAC_OPS_SCHEDULE[program]="${bin_path}"
  return 0
}

# -----------------------------------------------------------------------------
# Unload the agent and delete its plist.
# Usage: mac_ops_schedule_remove <cleanup|monitor>
# Sets MAC_OPS_SCHEDULE[result]: absent, dry-run or removed (return 0), or
# still-loaded (the label is loaded after the unload; the plist is kept) or
# not-removed (unloaded, but the plist could not be deleted), both after
# logging an ERROR, return 1.
# -----------------------------------------------------------------------------
mac_ops_schedule_remove() {
  _mac_ops_schedule_resolve "${1:-}" || return 1
  local plist_path="${MAC_OPS_SCHEDULE[plist]}"

  if [[ ! -f "${plist_path}" ]]; then
    MAC_OPS_SCHEDULE[result]="absent"
    return 0
  fi

  if [[ "${MAC_OPS_DRY_RUN}" == "true" ]]; then
    MAC_OPS_SCHEDULE[result]="dry-run"
    mac_ops_log_info "[DRY_RUN] Will unload and remove ${plist_path}"
    return 0
  fi

  # 1. launchctl unload. Its exit status says little (it can fail for a
  #    label that is not loaded), so the label itself is checked afterwards
  launchctl unload "${plist_path}" 2>/dev/null || true
  if _mac_ops_agent_loaded "${MAC_OPS_SCHEDULE[label]}"; then
    # The plist is kept: without it the loaded agent could no longer be
    # unloaded by path, and a retry of this command would find nothing
    MAC_OPS_SCHEDULE[result]="still-loaded"
    mac_ops_log_error "launchctl unload did not unload ${MAC_OPS_SCHEDULE[label]}; it is still loaded and ${plist_path} was kept. Retry, or: launchctl unload ${plist_path}"
    return 1
  fi

  # 2. Delete plist
  if ! rm -f -- "${plist_path}" 2>/dev/null || [[ -e "${plist_path}" ]]; then
    MAC_OPS_SCHEDULE[result]="not-removed"
    mac_ops_log_error "the agent ${MAC_OPS_SCHEDULE[label]} was unloaded, but ${plist_path} could not be deleted; launchd loads it again at the next login. Delete it by hand"
    return 1
  fi

  MAC_OPS_SCHEDULE[result]="removed"
  return 0
}

# -----------------------------------------------------------------------------
# Rotate the agent's launchd stdout/stderr logs (the StandardOutPath and
# StandardErrorPath of its plist, under $MAC_OPS_HOME/.logs): a regular file
# larger than MAC_OPS_LOG_MAX_SIZE (default 5 MB) is renamed to <file>.1,
# replacing the previous one. launchd creates a new file at the next spawn;
# a job that is running keeps writing to the renamed file. Nothing else is
# touched (no symlink, no other name). Always returns 0.
# Usage: mac_ops_schedule_rotate_logs <cleanup|monitor>
# -----------------------------------------------------------------------------
mac_ops_schedule_rotate_logs() {
  local prefix f size cap="${MAC_OPS_LOG_MAX_SIZE:-5242880}"
  case "${1:-}" in
    cleanup) prefix="launchd" ;;
    monitor) prefix="monitor" ;;
    *) return 0 ;;
  esac
  local dir="${MAC_OPS_HOME:-${HOME}/.mac-ops}/.logs"
  for f in "${dir}/${prefix}-stdout.log" "${dir}/${prefix}-stderr.log"; do
    [[ -f "${f}" && ! -L "${f}" ]] || continue
    [[ -L "${f}.1" || -d "${f}.1" ]] && continue
    size=$(stat -f %z "${f}" 2>/dev/null) || continue
    [[ "${size}" =~ ^[0-9]+$ ]] || continue
    if (( size > cap )); then
      mv -f -- "${f}" "${f}.1" 2>/dev/null || true
    fi
  done
  return 0
}

# -----------------------------------------------------------------------------
# State of an agent. Read-only; looks up only the fields named.
# Usage: mac_ops_schedule_state <cleanup|monitor> [launch_agents_dir] [loaded] [interval] [installed_at] [program]
# The second argument is always the directory ("" for the default
# ~/Library/LaunchAgents); field names start at the third. An unknown field
# name prints "[ERROR] unknown field <name>" on stderr and returns 1.
# -----------------------------------------------------------------------------
mac_ops_schedule_state() {
  _mac_ops_schedule_resolve "${1:-}" "${2:-}" || return 1
  local plist="${MAC_OPS_SCHEDULE[plist]}" field v
  local -a fields
  fields=("${@:3}")

  if [[ -f "${plist}" ]]; then
    MAC_OPS_SCHEDULE[installed]=true
  else
    MAC_OPS_SCHEDULE[installed]=false
  fi

  for field in "${fields[@]}"; do
    case "${field}" in
      loaded)
        if _mac_ops_agent_loaded "${MAC_OPS_SCHEDULE[label]}"; then
          MAC_OPS_SCHEDULE[loaded]=true
        else
          MAC_OPS_SCHEDULE[loaded]=false
        fi
        ;;
      interval)
        MAC_OPS_SCHEDULE[interval]=""
        if [[ "${MAC_OPS_SCHEDULE[installed]}" == "true" ]]; then
          _mac_ops_agent_interval "${plist}"
          MAC_OPS_SCHEDULE[interval]="${REPLY}"
        fi
        ;;
      installed_at)
        v=""
        if [[ "${MAC_OPS_SCHEDULE[installed]}" == "true" ]]; then
          v=$(stat -f %m "${plist}" 2>/dev/null) || v=""
        fi
        MAC_OPS_SCHEDULE[installed_at]="${v}"
        ;;
      program)
        v=""
        MAC_OPS_SCHEDULE[program_state]=""
        MAC_OPS_SCHEDULE[program_problem]=""
        if [[ "${MAC_OPS_SCHEDULE[installed]}" == "true" ]]; then
          v=$(plutil -extract ProgramArguments.0 raw -o - "${plist}" 2>/dev/null) || v=""
          # A directory passes -x, but launchd cannot run it
          if [[ -z "${v}" || ! -f "${v}" || ! -x "${v}" ]]; then
            MAC_OPS_SCHEDULE[program_state]="BROKEN"
            if [[ -z "${v}" ]]; then
              MAC_OPS_SCHEDULE[program_problem]="unreadable"
            elif [[ -d "${v}" ]]; then
              MAC_OPS_SCHEDULE[program_problem]="directory"
            elif [[ -e "${v}" ]]; then
              MAC_OPS_SCHEDULE[program_problem]="not-executable"
            else
              MAC_OPS_SCHEDULE[program_problem]="missing"
            fi
          elif [[ "${v}" == */Cellar/* ]]; then
            MAC_OPS_SCHEDULE[program_state]="STALE"
          else
            MAC_OPS_SCHEDULE[program_state]="OK"
          fi
        fi
        MAC_OPS_SCHEDULE[program]="${v}"
        ;;
      *)
        print -r -- "[ERROR] unknown field ${field}" >&2
        return 1
        ;;
    esac
  done
  return 0
}
