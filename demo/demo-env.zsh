#!/bin/zsh
# =============================================================================
# mac-ops demo world (#89)
# Builds a synthetic HOME with fixture caches, logs, temp files and trash
# items, so the demo GIF never shows the recording account's username, home
# path, apps or files. Source it from the repository root:
#   source demo/demo-env.zsh
# demo/demo.tape does this while the recording is hidden. Nothing outside
# the new temporary directory is created, moved or changed.
# =============================================================================

if [[ "${ZSH_EVAL_CONTEXT}" == "toplevel" ]]; then
  print "demo/demo-env.zsh must be sourced: source demo/demo-env.zsh"
  exit 1
fi

DEMO_ROOT=$(mktemp -d /tmp/demo.XXXXXX) || return 1
DEMO_ROOT="${DEMO_ROOT:A}"

# --- Every path mac-ops reads points into the fixture ---
export HOME="${DEMO_ROOT}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export MAC_OPS_TMP_DIR="${DEMO_ROOT}/tmp"
export MAC_OPS_VAR_FOLDERS_DIR="${DEMO_ROOT}/var/folders"
export HOMEBREW_CACHE="${HOME}/Library/Caches/Homebrew"
export XDG_CACHE_HOME="${HOME}/.cache"
# docker info fails, so analyze prints "Not installed or not running"
export DOCKER_HOST="unix://${DEMO_ROOT}/no-docker.sock"
# Log times in UTC (no local offset) and a neutral host name
export TZ=UTC
export HOST=demo
# orphan-app reads /Applications and the apps' Launch Services records: off
export MAC_OPS_MODULE_ORPHAN_APP_CLEANUP_ENABLED=false

if [[ "${HOME}" != "${DEMO_ROOT}/"* || "${MAC_OPS_HOME}" != "${DEMO_ROOT}/"* ]]; then
  print "[ABORT] demo HOME is not inside ${DEMO_ROOT}"
  return 1
fi

# --- Fixtures (neutral names only) ---
_demo_blob() { mkdir -p "${1:h}" && head -c "${2}" /dev/zero > "${1}"; }
# Dates the given trees (and everything in them) to 2020-01-01
_demo_old() { find "$@" -exec touch -t 202001010000 {} +; }

_c="${HOME}/Library/Caches"
_demo_blob "${_c}/com.example.editor/Cache.db" 48000000
_demo_blob "${_c}/com.example.editor/blobs/0001" 12000000
_demo_blob "${_c}/com.example.photos/thumbs.db" 36000000
_demo_blob "${_c}/com.example.music/artwork.db" 22000000
_demo_blob "${_c}/com.example.notes/recent.db" 4000000
_demo_old "${_c}/com.example.editor" "${_c}/com.example.photos" "${_c}/com.example.music"
_demo_blob "${HOMEBREW_CACHE}/downloads/example-tool--1.0.tar.gz" 18000000
_demo_blob "${HOME}/.npm/_cacache/content-v2/sha512/aa/0001" 26000000
_demo_blob "${XDG_CACHE_HOME}/pip/http/0001" 9000000

_l="${HOME}/Library/Logs"
_demo_blob "${_l}/com.example.editor/editor.log" 6000000
_demo_blob "${_l}/com.example.sync/sync.log" 3000000
_demo_old "${_l}/com.example.editor" "${_l}/com.example.sync"

_demo_blob "${MAC_OPS_TMP_DIR}/example-build-cache/obj.o" 14000000
_demo_old "${MAC_OPS_TMP_DIR}/example-build-cache"
_demo_blob "${MAC_OPS_VAR_FOLDERS_DIR}/xx/demo/T/example-session/data.bin" 8000000

# --- Trash: two items moved by the library itself (no cleanup run) ---
_demo_blob "${HOME}/Library/Caches/com.example.legacy/old.db" 15000000
_demo_blob "${HOME}/Library/Logs/com.example.legacy/legacy.log" 2000000
MAC_OPS_ROOT="${PWD}" zsh -c '
  setopt ERR_EXIT
  for lib in core/config core/logger core/lock core/trash core/safety core/disk utils/format; do
    source "${MAC_OPS_ROOT}/lib/${lib}.zsh"
  done
  mac_ops_init_dirs
  mac_ops_trash_move "${HOME}/Library/Caches/com.example.legacy" cache-expired cache-cleanup
  mac_ops_trash_move "${HOME}/Library/Logs/com.example.legacy" log-expired log-cleanup
' >/dev/null 2>&1 || print "[WARN] demo trash items could not be created"

unset _c _l
unfunction _demo_blob _demo_old

# --- mac-ops of this checkout, with launchctl stubbed ---
# status asks launchd whether the agents are loaded, which is the recording
# Mac's real state. In the demo every agent reads as not loaded; nothing else
# of mac-ops is changed.
DEMO_MAC_OPS="${PWD}/bin/mac-ops"
mac-ops() {
  zsh -c 'launchctl() { return 1 }; source "$0" "$@"' "${DEMO_MAC_OPS}" "$@"
}

# --- Neutral shell ---
PROMPT='demo$ '
RPROMPT=''
unset RPS1
