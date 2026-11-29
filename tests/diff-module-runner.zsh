#!/bin/zsh
# =============================================================================
# mac-ops: old-vs-new differential for the module runner (#61, wave 3b)
# Not a suite (no test- prefix, not in CI). Runs the same scenarios against
# two source trees and compares what they produce, byte for byte.
#
#   zsh tests/diff-module-runner.zsh <old tree> <new tree>
#
# Example, comparing main with the working tree:
#   old=$(mktemp -d); git archive origin/main | tar -x -C "${old}"
#   zsh tests/diff-module-runner.zsh "${old}" .
#
# Two kinds of scenario, each run once per tree in the same fixture path:
#   cli:<name>  bin/mac-ops run ... as a child process under env -i, with the
#               real modules and the real trash on a fixture HOME. Every
#               external command that could change something (osascript,
#               launchctl, brew, docker, npm, ...) is a recording shell
#               function loaded through ZDOTDIR/.zshenv; date is pinned
#               (date -r <fixed epoch>), and lsof, df and vm_stat give fixed
#               answers. Compared: stdout, stderr, exit code, mac-ops.log,
#               the run manifest, the trash index, the fixture tree (type,
#               size, path), stub calls.
#   fn:<name>   mac_ops_run_modules in a child zsh that sources only the
#               libraries the dispatch suites source, with recording module
#               functions, under ERR_EXIT on (called as a plain command) and off (a canary `false` after
#               the call shows which). Compared: output, exit code, counters,
#               MAC_OPS_TIMED_OUT_MODULES, the modules run and the
#               statistics files.
# Normalised: log timestamps (fn: real clock), the PID in run IDs and
# stats_<pid>, the PID in "Process <pid> exceeded timeout" (fn:timeout), the
# fixture root path, and the size of the index and manifest files in the
# tree listing (they hold the run ID). stdout, stderr and logs that differ
# only in line order are reported separately: the parallel file modules log
# concurrently, so two runs of one tree differ the same way.
# Nothing outside the fixture directory is written; HOME and every MAC_OPS_*
# root are checked to be inside it before each run.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

if (( $# != 2 )) || [[ ! -f "$1/bin/mac-ops" || ! -f "$2/bin/mac-ops" ]]; then
  print -r -- "usage: zsh $0 <old tree> <new tree>" >&2
  exit 2
fi
OLD="${1:A}" NEW="${2:A}"
WORK=$(mktemp -d) || exit 1
WORK="${WORK:A}"
FX="${WORK}/fx"            # the fixture world; the same path for both trees
OUT="${WORK}/out"
DISCARD="${WORK}/discard"  # fixtures are moved here, never deleted
STUBS="${WORK}/stubs"
# The clock both trees see: the harness start, so the fixture ages (2020
# mtimes, one fresh file) are judged the same way as by a run today
PIN_EPOCH=$(/bin/date +%s)
mkdir -p "${OUT}" "${DISCARD}" "${STUBS}"

real_home=""
eval "real_home=~$(id -un)"
[[ -n "${real_home}" && "${FX}" != "${real_home:A}" && "${FX}" == "${WORK}/fx" ]] || { print "[ABORT] fixture path"; exit 1; }

# --- Stubs: shell functions loaded from ZDOTDIR/.zshenv by every zsh that
# bin/mac-ops starts (bin/mac-ops resets PATH, so PATH stubs would not be
# reached; a function wins over any PATH entry). They record and change
# nothing. lsof answers with a fixed one-file list. ps stays real (read only)
# except the two process tables of the zombie and orphan modules, which get
# one fixed launchd row, so the live process table does not leak in.
print -r -- '
[[ -n "${DIFF_CALLS:-}" ]] || return 0
for _c in osascript launchctl terminal-notifier docker npm yarn pnpm pip pip3 gradle pod xcodebuild xcrun; do
  eval "${_c}() { print -r -- \"${_c} \$*\" >> \"\${DIFF_CALLS}\"; return 1; }"
done
unset _c
brew() {
  print -r -- "brew $*" >> "${DIFF_CALLS}"
  [[ "$1" == "--cache" ]] && print -r -- "${HOME}/Library/Caches/Homebrew"
  return 0
}
# One open file outside the fixture and outside the system prefixes the file
# modules drop: an empty list would make them skip everything as "open-file
# list unavailable"
lsof() { print -r -- "p1"; print -r -- "n/private/diff-harness-open-file"; return 0; }
ps() {
  case "$*" in
    "-axo pid=,ppid=,stat=,etime=,comm=") print -r -- "    1     0 Ss   10-00:00:00 /sbin/launchd" ;;
    "-axo pid=,ppid=,uid=,tty=,etime=,rss=,comm=") print -r -- "    1     0     0 ??   10-00:00:00   1000 /sbin/launchd" ;;
    *) command ps "$@" ;;
  esac
}
# Fixed disk and memory figures (the report and the manifest print them)
df() {
  print -r -- "Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted on"
  print -r -- "/dev/disk9s1 1000000000 400000000 600000000 40% 1 1 0% /"
}
vm_stat() {
  print -r -- "Mach Virtual Memory Statistics: (page size of 16384 bytes)"
  print -r -- "Pages active: 100000."
  print -r -- "Pages wired down: 50000."
  print -r -- "Pages speculative: 1000."
  print -r -- "Pages occupied by compressor: 2000."
}
date() {
  local a
  for a in "$@"; do [[ "${a}" == -r* || "${a}" == -j* ]] && { /bin/date "$@"; return; }; done
  /bin/date -r '"${PIN_EPOCH}"' "$@"
}' > "${STUBS}/.zshenv"
# Refuse to run unless a zsh started the way bin/mac-ops is started sees the stubs
stub_check=$(env -i HOME="${FX}/home" PATH="/usr/bin:/bin" ZDOTDIR="${STUBS}" DIFF_CALLS=/dev/null \
  zsh -c 'export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"; whence -w brew docker npm osascript launchctl lsof date df vm_stat ps' 2>&1)
if [[ "$(print -r -- "${stub_check}" | grep -c ': function$')" != 10 ]]; then
  print -r -- "[ABORT] stubs not active: ${stub_check}"
  exit 1
fi

# --- Fixture world ---
old_touch() { command find "$1" -exec touch -t 202001010000 {} + }
build_fixture() {
  if [[ -e "${FX}" ]]; then
    chmod -R u+w "${FX}" 2>/dev/null
    command mv "${FX}" "${DISCARD}/fx.$((++NDISCARD))"
  fi
  local h="${FX}/home"
  mkdir -p "${h}/Library/Caches/com.example.gone/sub" "${h}/Library/Logs/GoneApp" \
    "${h}/Library/Logs/DiagnosticReports" "${h}/Library/Saved Application State/com.example.gone.savedState" \
    "${h}/Library/Caches/Homebrew/downloads" "${h}/.npm/_cacache/content" \
    "${h}/Library/Developer/Xcode/DerivedData/Old-abc" "${h}/Library/Application Support/CrashReporter" \
    "${FX}/tmp/sub" "${FX}/vf/ab/cdef/T" "${FX}/vf/ab/cdef/C"
  print -r -- cache > "${h}/Library/Caches/com.example.gone/sub/blob"
  print -r -- cache2 > "${h}/Library/Caches/com.example.gone/top.db"
  print -r -- log > "${h}/Library/Logs/GoneApp/old.log"
  print -r -- crash > "${h}/Library/Logs/DiagnosticReports/Gone_2020.ips"
  print -r -- state > "${h}/Library/Saved Application State/com.example.gone.savedState/windows.plist"
  print -r -- bottle > "${h}/Library/Caches/Homebrew/downloads/x.tar.gz"
  print -r -- npm > "${h}/.npm/_cacache/content/blob"
  print -r -- derived > "${h}/Library/Developer/Xcode/DerivedData/Old-abc/x.o"
  print -r -- cr > "${h}/Library/Application Support/CrashReporter/old.plist"
  print -r -- tmp > "${FX}/tmp/old.txt"
  print -r -- tmp2 > "${FX}/tmp/sub/old2.txt"
  print -r -- vf > "${FX}/vf/ab/cdef/T/old.tmp"
  old_touch "${h}/Library"; old_touch "${h}/.npm"; old_touch "${FX}/tmp"; old_touch "${FX}/vf"
  print -r -- fresh > "${FX}/tmp/new.txt"
}

check_roots() {
  local v
  for v in HOME MAC_OPS_HOME MAC_OPS_TMP_DIR MAC_OPS_VAR_FOLDERS_DIR; do
    [[ "${(P)v}" == "${FX}/"?* && "${(P)v}" != *"/../"* ]] || { print -r -- "[ABORT] ${v}=${(P)v} outside ${FX}"; exit 1; }
  done
}

normalise() {
  sed -E -e "s#${FX}#<FX>#g" -e "s#${WORK}#<WORK>#g" \
    -e 's/^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\]/[<TS>]/' \
    -e 's/(T[0-9]{6})-[0-9]+/\1-<PID>/g' -e 's/stats_[0-9]+/stats_<PID>/g' \
    -e 's/Process [0-9]+ exceeded/Process <PID> exceeded/g'
}

# --- cli scenarios ---
ALL_ON=(MAC_OPS_MODULE_CACHE_CLEANUP_ENABLED=true MAC_OPS_MODULE_TMP_CLEANUP_ENABLED=true
  MAC_OPS_MODULE_LOG_CLEANUP_ENABLED=true MAC_OPS_MODULE_ORPHAN_APP_CLEANUP_ENABLED=true
  MAC_OPS_MODULE_BREW_CLEANUP_ENABLED=true MAC_OPS_MODULE_DEV_CLEANUP_ENABLED=true
  MAC_OPS_MODULE_DOCKER_CLEANUP_ENABLED=true MAC_OPS_MODULE_BROWSER_CLEANUP_ENABLED=true
  MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true MAC_OPS_MODULE_ORPHAN_KILLER_ENABLED=true)
typeset -A CLI_ARGS CLI_ENV
CLI_ARGS=(
  dry-default   "run --dry-run"
  real-default  "run"
  dry-all       "run --dry-run"
  real-all      "run"
  module-tmp    "run --module=tmp"
  module-off    "run --dry-run --module=docker"
  module-zombie "run --module=zombie"
  module-nope   "run --module=nope"
  stats-ro      "run"
)
CLI_ENV=(dry-all all real-all all)
CLI_ORDER=(dry-default real-default dry-all real-all module-tmp module-off module-zombie module-nope stats-ro)

run_cli() {   # <tree> <scenario> <out dir>
  local tree="$1" scn="$2" o="$3" rc
  local -a env_extra=()
  build_fixture
  export HOME="${FX}/home" MAC_OPS_HOME="${FX}/home/.mac-ops" MAC_OPS_TMP_DIR="${FX}/tmp" MAC_OPS_VAR_FOLDERS_DIR="${FX}/vf"
  check_roots
  [[ "${CLI_ENV[${scn}]:-}" == all ]] && env_extra=("${ALL_ON[@]}")
  if [[ "${scn}" == stats-ro ]]; then
    # The statistics directory cannot be created: ${MAC_OPS_HOME}/.tmp is read-only
    mkdir -p "${MAC_OPS_HOME}/.tmp"; chmod 555 "${MAC_OPS_HOME}/.tmp"
  fi
  : > "${WORK}/calls"
  env -i HOME="${HOME}" MAC_OPS_TMP_DIR="${MAC_OPS_TMP_DIR}" MAC_OPS_VAR_FOLDERS_DIR="${MAC_OPS_VAR_FOLDERS_DIR}" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" ZDOTDIR="${STUBS}" LANG=C DIFF_CALLS="${WORK}/calls" "${env_extra[@]}" \
    zsh "${tree}/bin/mac-ops" ${=CLI_ARGS[${scn}]} > "${o}/stdout" 2> "${o}/stderr" < /dev/null
  rc=$?
  [[ "${scn}" == stats-ro ]] && chmod 755 "${MAC_OPS_HOME}/.tmp"
  print -r -- "${rc}" > "${o}/rc"
  cat "${MAC_OPS_HOME}/.logs/mac-ops.log" > "${o}/log" 2>/dev/null
  cat "${MAC_OPS_HOME}"/runs/*.json(N) > "${o}/manifest" 2>/dev/null
  cat "${MAC_OPS_HOME}/.trash/.index.json" > "${o}/index" 2>/dev/null
  # The index and the manifest hold the run ID (with its PID), so their size
  # is left out here; their content is compared, normalised, above
  ( cd "${FX}" && command find . \( -type f -o -type d -o -type l \) -exec stat -f '%HT %z %N' {} + \
    | sed -E 's#^(Regular File) [0-9]+ (\./home/\.mac-ops/(runs/.*\.json|\.trash/\.index\.json))$#\1 - \2#' \
    | LC_ALL=C sort ) > "${o}/tree"
  cp "${WORK}/calls" "${o}/calls"
}

# --- fn scenarios: mac_ops_run_modules with recording modules ---
FN_ORDER=(default all plist module-on module-off module-nope failing timeout)
run_fn() {   # <tree> <scenario> <errexit on|off> <out dir>
  local tree="$1" scn="$2" ee="$3" o="$4"
  build_fixture
  export HOME="${FX}/home" MAC_OPS_HOME="${FX}/home/.mac-ops" MAC_OPS_TMP_DIR="${FX}/tmp" MAC_OPS_VAR_FOLDERS_DIR="${FX}/vf"
  check_roots
  mkdir -p "${MAC_OPS_HOME}/.logs" "${FX}/stats"
  env -i HOME="${HOME}" MAC_OPS_HOME="${MAC_OPS_HOME}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=C \
    MAC_OPS_PARALLEL_KILL_GRACE_SECONDS=1 \
    zsh -f -c '
    [[ "$3" == on ]] && setopt ERR_EXIT PIPE_FAIL
    tree="$1" scn="$2" fx="$4"
    case "${scn}" in
      all) for v in CACHE_CLEANUP TMP_CLEANUP LOG_CLEANUP ORPHAN_APP_CLEANUP BREW_CLEANUP DEV_CLEANUP DOCKER_CLEANUP BROWSER_CLEANUP ZOMBIE_KILLER ORPHAN_KILLER; do export MAC_OPS_MODULE_${v}_ENABLED=true; done ;;
      plist)
        plutil -create xml1 "${MAC_OPS_HOME}/config.plist"
        plutil -insert Modules -dictionary "${MAC_OPS_HOME}/config.plist"
        plutil -insert Modules.cache-cleanup -dictionary "${MAC_OPS_HOME}/config.plist"
        plutil -insert Modules.cache-cleanup.Enabled -bool false "${MAC_OPS_HOME}/config.plist"
        plutil -insert Modules.orphan-killer -dictionary "${MAC_OPS_HOME}/config.plist"
        plutil -insert Modules.orphan-killer.Enabled -bool true "${MAC_OPS_HOME}/config.plist"
        export MAC_OPS_MODULE_BREW_CLEANUP_ENABLED=true ;;
      module-on|failing|timeout) export MAC_OPS_MODULE_ZOMBIE_KILLER_ENABLED=true ;;
    esac
    [[ "${scn}" == timeout ]] && export MAC_OPS_PARALLEL_TIMEOUT_SECONDS=1
    for f in core/config core/logger core/dispatch utils/format utils/parallel; do
      source "${tree}/lib/${f}.zsh" || exit 90
    done
    mac_ops_load_config || print LOAD_CONFIG_FAILED
    for f in ${(v)MAC_OPS_MODULE_MAP}; do
      eval "${f}() {
        print -r -- ${f} >> \"${fx}/ran\"
        MAC_OPS_CLEANED_COUNT=\$((MAC_OPS_CLEANED_COUNT + 2))
        MAC_OPS_CLEANED_BYTES=\$((MAC_OPS_CLEANED_BYTES + 100))
        MAC_OPS_DATA_MOVED_COUNT=\$((MAC_OPS_DATA_MOVED_COUNT + 1))
        [[ ${f} == *_killer ]] && MAC_OPS_KILLED_COUNT=\$((MAC_OPS_KILLED_COUNT + 1))
        return 0
      }"
    done
    if [[ "${scn}" == failing ]]; then
      mac_ops_cache_cleanup() { print -r -- cache >> "${fx}/ran"; MAC_OPS_CLEANED_COUNT=7; return 3; }
      mac_ops_zombie_killer() { print -r -- zombie >> "${fx}/ran"; return 2; }
    fi
    if [[ "${scn}" == timeout ]]; then
      mac_ops_cache_cleanup() { print -r -- cache >> "${fx}/ran"; sleep 30; }
    fi
    target=""
    case "${scn}" in
      module-on) target=zombie ;;
      module-off) target=docker ;;
      module-nope) target=nope ;;
    esac
    MAC_OPS_CLEANED_COUNT=0 MAC_OPS_CLEANED_BYTES=0 MAC_OPS_KILLED_COUNT=0 MAC_OPS_DATA_MOVED_COUNT=0
    MAC_OPS_TIMED_OUT_MODULES=()
    rc=0
    # ERR_EXIT on: a plain call, so the runner itself runs under ERR_EXIT
    # (a non-zero return then ends this shell); off: the return is kept
    if [[ "$3" == on ]]; then
      mac_ops_run_modules "${target}" "${fx}/stats"
    else
      mac_ops_run_modules "${target}" "${fx}/stats" || rc=$?
    fi
    print -r -- "RC=${rc} COUNTERS=${MAC_OPS_CLEANED_COUNT} ${MAC_OPS_CLEANED_BYTES} ${MAC_OPS_KILLED_COUNT} ${MAC_OPS_DATA_MOVED_COUNT} TIMED_OUT=<${MAC_OPS_TIMED_OUT_MODULES[*]}>"
    false
    print -r -- "CANARY_REACHED"
  ' _ "${tree}" "${scn}" "${ee}" "${FX}" > "${o}/out" 2>&1
  print -r -- "$?" > "${o}/rc"
  # File modules run concurrently (sorted); process modules in their order
  { grep -v -e '_killer$' -e '^zombie$' "${FX}/ran" | LC_ALL=C sort
    grep -e '_killer$' -e '^zombie$' "${FX}/ran"; } > "${o}/ran" 2>/dev/null
  for f in "${FX}"/stats/*.stats(N); do print -r -- "${f:t}: $(<"${f}")"; done > "${o}/stats"
  cat "${MAC_OPS_HOME}/.logs/mac-ops.log" > "${o}/log" 2>/dev/null
}

# --- Run both trees, compare ---
NDISCARD=0
total=0 same=0
typeset -a diffs reordered
# Byte-identical after normalising, or else, for the outputs the parallel
# subshells write to (stdout, stderr, log, out), the same lines in another
# order: the file modules log concurrently, so their interleaving differs
# from run to run on one tree as well. Anything else is a DIFF.
compare() {   # <case id>
  local id="$1" f
  local a="${OUT}/old/${id}" b="${OUT}/new/${id}"
  for f in "${a}"/*(N); do
    total=$((total + 1))
    if cmp -s <(normalise < "${f}") <(normalise < "${b}/${f:t}"); then
      same=$((same + 1))
    elif [[ "${f:t}" == (stdout|stderr|log|out) ]] && \
         cmp -s <(normalise < "${f}" | LC_ALL=C sort) <(normalise < "${b}/${f:t}" | LC_ALL=C sort); then
      reordered+=("${id}/${f:t}")
    else
      diffs+=("${id}/${f:t}")
    fi
  done
}

for scn in "${CLI_ORDER[@]}"; do
  for side in old new; do
    mkdir -p "${OUT}/${side}/cli:${scn}"
    [[ "${side}" == old ]] && run_cli "${OLD}" "${scn}" "${OUT}/old/cli:${scn}"
    [[ "${side}" == new ]] && run_cli "${NEW}" "${scn}" "${OUT}/new/cli:${scn}"
  done
  compare "cli:${scn}"
done
for scn in "${FN_ORDER[@]}"; do
  for ee in on off; do
    for side in old new; do
      mkdir -p "${OUT}/${side}/fn:${scn}:${ee}"
      [[ "${side}" == old ]] && run_fn "${OLD}" "${scn}" "${ee}" "${OUT}/old/fn:${scn}:${ee}"
      [[ "${side}" == new ]] && run_fn "${NEW}" "${scn}" "${ee}" "${OUT}/new/fn:${scn}:${ee}"
    done
    compare "fn:${scn}:${ee}"
  done
done
build_fixture   # move the last fixture aside

print -r -- "artefacts: ${OUT}"
print -r -- "identical: ${same}/${total}"
print -r -- "same lines, parallel order differs: ${#reordered[@]} (${reordered[*]})"
if (( ${#diffs[@]} )); then
  print -r -- "DIFF: ${diffs[*]}"
  exit 1
fi
exit 0
