# =============================================================================
# mac-ops: one-time, opt-in "star this repo" offer
# Called at the end of a successful `mac-ops install`. Never changes the
# install result: every path returns 0.
# =============================================================================

# zsh-only expansions; false positives in bash mode
# shellcheck disable=SC2296

MAC_OPS_STAR_REPO="seunggabi/mac-ops"
MAC_OPS_STAR_URL="https://github.com/${MAC_OPS_STAR_REPO}"
MAC_OPS_STAR_TIMEOUT_SECONDS="${MAC_OPS_STAR_TIMEOUT_SECONDS:-15}"
[[ "${MAC_OPS_STAR_TIMEOUT_SECONDS}" =~ ^[1-9][0-9]*$ ]] || MAC_OPS_STAR_TIMEOUT_SECONDS=15

# Run gh with stdout and stderr captured in <outfile>, killed after
# MAC_OPS_STAR_TIMEOUT_SECONDS (macOS has no timeout command). Returns gh's
# exit status, 124 on timeout. Usage: _mac_ops_star_gh <outfile> <gh args...>
_mac_ops_star_gh() {
  local outfile="$1"; shift
  local pid waited=0 rc=0
  GH_PROMPT_DISABLED=1 gh "$@" </dev/null >"${outfile}" 2>&1 &
  pid=$!
  while kill -0 "${pid}" 2>/dev/null; do
    if (( waited >= MAC_OPS_STAR_TIMEOUT_SECONDS * 5 )); then
      kill "${pid}" 2>/dev/null
      wait "${pid}" 2>/dev/null || true
      return 124
    fi
    sleep 0.2
    waited=$(( waited + 1 ))
  done
  wait "${pid}" || rc=$?
  return "${rc}"
}

_mac_ops_star_link() {
  print "If mac-ops is useful to you, a star helps: ${MAC_OPS_STAR_URL}"
}

# True when running as root. A function so tests can override it.
_mac_ops_star_is_root() {
  (( EUID == 0 ))
}

mac_ops_star_offer() {
  setopt LOCAL_OPTIONS LOCAL_TRAPS NO_ERR_EXIT NO_PIPE_FAIL
  trap ':' INT  # Ctrl-C at the prompt means "no"; it must not abort install

  [[ -z "${MAC_OPS_NO_STAR:-}" ]] || return 0
  # Silent (no output, no gh call, no marker) when output is not a terminal,
  # in CI, and as root
  [[ -t 1 ]] || return 0
  [[ -z "${CI:-}" ]] || return 0
  ! _mac_ops_star_is_root || return 0

  local marker="${MAC_OPS_HOME:-${HOME}/.mac-ops}/star-offered"
  [[ ! -e "${marker}" ]] || return 0

  local tty_dev="/dev/tty" from_stdin=false
  if [[ -t 0 ]]; then
    from_stdin=true
  elif ! { : <"${tty_dev}"; } 2>/dev/null; then
    return 0
  fi

  # Offered at most once, whatever happens below
  { mkdir -p "${marker:h}" && : >"${marker}"; } 2>/dev/null

  if ! whence -- gh >/dev/null 2>&1; then
    _mac_ops_star_link
    return 0
  fi

  local out rc=0
  out=$(mktemp "${TMPDIR:-/tmp}/mac-ops-star.XXXXXX" 2>/dev/null) || { _mac_ops_star_link; return 0; }

  _mac_ops_star_gh "${out}" api --hostname github.com "user/starred/${MAC_OPS_STAR_REPO}" || rc=$?
  if (( rc == 0 )); then
    rm -f "${out}"
    return 0
  fi
  if [[ "${rc}" == 124 ]] || ! grep -q "HTTP 404" "${out}" 2>/dev/null; then
    rm -f "${out}"
    _mac_ops_star_link
    return 0
  fi

  # No answer within 60 s means no. With stdin not a terminal, the question
  # goes to the terminal too, so a redirected install log does not hide it.
  local answer=""
  if [[ "${from_stdin}" == "true" ]]; then
    print -n "Star ${MAC_OPS_STAR_REPO} on GitHub? [y/N] "
    read -r -t 60 answer || answer=""
  else
    print -n "Star ${MAC_OPS_STAR_REPO} on GitHub? [y/N] " >"${tty_dev}" 2>/dev/null
    read -r -t 60 answer <"${tty_dev}" || answer=""
    print "" >"${tty_dev}" 2>/dev/null
  fi

  if [[ "${answer}" == [yY]* ]]; then
    rc=0
    _mac_ops_star_gh "${out}" api --hostname github.com -X PUT "user/starred/${MAC_OPS_STAR_REPO}" || rc=$?
    if (( rc == 0 )); then
      print "Thank you for the star!"
    else
      _mac_ops_star_link
    fi
  fi
  rm -f "${out}"
  return 0
}
