#!/bin/zsh
# =============================================================================
# mac-ops: shared helpers of the characterization suites (#61)
# Sourced by tests/test-characterization-*.zsh after their isolation guard;
# not a test itself. Provides the assertions, the library loader, the stubs of
# every external command a module can reach, the recording trash move and the
# per-case runner.
#
# Characterization tests record what the code does today, right or wrong.
# An assertion marked "# characterization: current behaviour, see #60" pins a
# behaviour that looks like a defect; it is not a requirement.
# =============================================================================

# Executed directly: there is nothing to run
if [[ "${ZSH_EVAL_CONTEXT}" == "toplevel" ]]; then
    print "tests/test-characterization-helpers.zsh holds shared helpers; run the test-characterization-*.zsh suites instead"
    exit 0
fi

# Sourced without the isolation guard of the calling suite: refuse
if [[ "${CHAR_GUARD_OK:-}" != "1" || -z "${TEST_TMPDIR:-}" || "${HOME}" != "${TEST_TMPDIR}/"* ]]; then
    print "[ABORT] characterization helpers sourced without the isolation guard"
    exit 1
fi

# --- Test framework ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

_char_pass() { TESTS_TOTAL=$((TESTS_TOTAL + 1)); TESTS_PASSED=$((TESTS_PASSED + 1)); print -r -- "  [PASS] $1" }
_char_fail() { TESTS_TOTAL=$((TESTS_TOTAL + 1)); TESTS_FAILED=$((TESTS_FAILED + 1)); print -r -- "  [FAIL] $1" }

assert_eq() {
    if [[ "$1" == "$2" ]]; then _char_pass "$3"; else _char_fail "$3 (expected: '$2', got: '$1')"; fi
}

# Match where only "*" is a wildcard: assert_like <text> <pattern> <message>
assert_like() {
    local pat="${(b)2}"
    pat="${pat//\\\*/*}"
    # shellcheck disable=SC2053
    if [[ "$1" == ${~pat} ]]; then _char_pass "$3"; else _char_fail "$3 (expected to match: '$2', got: '$1')"; fi
}

assert_contains() {
    if [[ "$1" == *"$2"* ]]; then _char_pass "$3"; else _char_fail "$3 (does not contain: '$2')"; fi
}

assert_not_contains() {
    if [[ "$1" != *"$2"* ]]; then _char_pass "$3"; else _char_fail "$3 (contains: '$2')"; fi
}

# Exact set equality of two newline lists (order and duplicates ignored,
# empty lines dropped). On failure the extra and missing lines are printed.
assert_set() {
    local got want extra missing
    got=$(print -r -- "$1" | sed '/^$/d' | LC_ALL=C sort -u)
    want=$(print -r -- "$2" | sed '/^$/d' | LC_ALL=C sort -u)
    if [[ "${got}" == "${want}" ]]; then
        _char_pass "$3"
        return 0
    fi
    extra=$(LC_ALL=C comm -23 <(print -r -- "${got}") <(print -r -- "${want}"))
    missing=$(LC_ALL=C comm -13 <(print -r -- "${got}") <(print -r -- "${want}"))
    _char_fail "$3"
    [[ -n "${extra}" ]] && print -r -- "${extra}" | sed 's/^/         unexpected: /'
    [[ -n "${missing}" ]] && print -r -- "${missing}" | sed 's/^/         missing:    /'
    return 1
}

char_summary() {
    print ""
    print "========================================="
    print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
    print "========================================="
}

# --- Library loader ---
# The libraries must be sourced at top level (inside a function their
# "typeset -A" tables would become locals), so each suite runs:
#   for _lib in ...; do source "${MAC_OPS_ROOT}/lib/${_lib}.zsh" || exit 1; done
#   char_after_source
char_after_source() {
    mac_ops_init_dirs || { print "[ABORT] cannot create the fixture mac-ops home"; exit 1; }
    char_check_derived_roots
}

# Every path derived while sourcing must point into the fixture
char_check_derived_roots() {
    local p
    local -a derived=("${MAC_OPS_LOG_FILE:-}" "${MAC_OPS_INDEX_LOCK_FILE:-}")
    (( ${+MAC_OPS_ORPHAN_APP_SCAN_DIRS} )) && derived+=("${MAC_OPS_ORPHAN_APP_SCAN_DIRS[@]}")
    for p in "${derived[@]}"; do
        [[ -z "${p}" ]] && continue
        if [[ "${p}" != "${TEST_TMPDIR}/"?* || "${p}" == *"/../"* ]]; then
            print -r -- "[ABORT] derived path outside the fixture: ${p}"
            exit 1
        fi
    done
    for p in "${MAC_OPS_WHITELIST[@]}"; do
        if [[ "${p}" == */Library/Keychains || "${p}" == */Documents ]] && [[ "${p}" != "${TEST_TMPDIR}/"* ]]; then
            print -r -- "[ABORT] HOME-based whitelist entry outside the fixture: ${p}"
            exit 1
        fi
    done
}

# --- Fixture helpers ---
CHAR_NOW=$(command date +%s)
OLD_STAMP=202001010000
CALLS="${TEST_TMPDIR}/calls"            # expected external calls of the current case
UNEXPECTED="${TEST_TMPDIR}/unexpected"  # calls no stub was set up to answer
MOVES="${TEST_TMPDIR}/moves"            # recording mac_ops_trash_move: path|reason|module
SIGNALS="${TEST_TMPDIR}/signals"        # kill calls other than kill -0
DISCARD="${TEST_TMPDIR}/discard"
APPS="${TEST_TMPDIR}/Apps"              # executables of the seeded process list live here
mkdir -p "${DISCARD}" "${APPS}"
: > "${CALLS}"; : > "${UNEXPECTED}"; : > "${MOVES}"; : > "${SIGNALS}"

# Set mtime and atime of a path and everything below it to 2020-01-01
make_old() { command find "$1" -exec touch -t "${OLD_STAMP}" {} + }

# Set mtime and atime to <days> days before CHAR_NOW
make_age() { command find "$1" -exec touch -t "$(command date -r $((CHAR_NOW - $2 * 86400)) '+%Y%m%d%H%M')" {} + }

# Create a file of <kilobytes> KiB (no external command, the content is not read back)
make_file() {
    mkdir -p "${1:h}"
    if [[ -n "${2:-}" ]]; then
        print -rn -- "${(l:$(( $2 * 1024 ))::x:)}" > "$1"
    else
        print -r -- "x" > "$1"
    fi
}

# Move a fixture tree out of the way (never deletes; never leaves the fixture)
char_discard() {
    local target="$1"
    [[ "${target:A}" == "${TEST_TMPDIR}/"?* ]] || { print -r -- "[ABORT] char_discard outside the fixture: ${target}"; exit 1; }
    [[ -e "${target}" || -L "${target}" ]] || return 0
    local dest="${DISCARD}/$((++_CHAR_DISCARD_N))"
    mkdir -p "${dest}"
    command mv "${target}" "${dest}/" || { print -r -- "[ABORT] cannot move ${target} aside"; exit 1; }
}
typeset -gi _CHAR_DISCARD_N=0

# Sum of du -sk of the given paths in bytes (the size mac_ops_get_dir_size reports)
char_du_bytes() {
    local p total=0 kb
    for p in "$@"; do
        kb=$(command du -sk "${p}" 2>/dev/null | awk '{print $1}')
        total=$((total + ${kb:-0} * 1024))
    done
    print -- "${total}"
}

# Number of regular files below the given paths
char_file_count() {
    command find "$@" -type f 2>/dev/null | wc -l | tr -d ' '
}

# Fixture executable path of a seeded running app (never a real /Applications path,
# so the PlistBuddy read of running.zsh only ever sees fixture bundles)
app_exec() { print -r -- "${APPS}/$1.app/Contents/MacOS/$1" }

# =============================================================================
# Stubs of every external command a module can reach
# Default: the call is recorded in UNEXPECTED and fails. Fixture data:
#   CHAR_EXECS        running executables (ps -eo ..., one path per line)
#   CHAR_PS_FAIL=1    the process list forms of ps fail
#   CHAR_ZOMBIE_TABLE ps -axo pid=,ppid=,stat=,etime=,comm= rows
#   CHAR_ORPHAN_TABLE ps -axo pid=,ppid=,uid=,tty=,etime=,rss=,comm= rows
#   CHAR_PS_P         assoc "<ps args>" -> output for the ps ... -p <pid> forms
#   CHAR_LSOF_OPEN    paths held open (lsof prints n<path> lines)
#   CHAR_LSOF_FAIL=1  lsof prints nothing and fails
#   CHAR_BUNDLES      running bundle IDs (lsappinfo list)
#   CHAR_LSAPPINFO_RC exit status of lsappinfo
#   CHAR_DEFAULTS     assoc app path -> CFBundleIdentifier (defaults read)
#   CHAR_LAUNCHCTL    launchctl list output
# rm and mv really act, but only on fixture paths.
# =============================================================================
# zf_*: zsh/files builtins. lib/core/trash.zsh loads zf_mv and moves with it;
# a shell function takes precedence over a builtin of the same name, so the
# guarded functions below see every call (the others refuse by default).
CHAR_STUBBED=(lsof ps pgrep kill lsappinfo mdfind mdutil defaults docker brew npm yarn pnpm
    pip pip3 gradle pod xcodebuild osascript launchctl rm mv cp rmdir sleep
    zf_mv zf_rm zf_rmdir zf_mkdir zf_ln zf_chmod zf_chown zf_chgrp zf_sync)

typeset -gA CHAR_PS_P CHAR_DEFAULTS
CHAR_PS_P=()
CHAR_DEFAULTS=()
CHAR_EXECS=$'/sbin/launchd\n/usr/libexec/logd'
CHAR_IDLE_EXECS="${CHAR_EXECS}"

char_unexpected() {
    print -r -- "$*" >> "${UNEXPECTED}"
    return 1
}

# All arguments that are not options must resolve inside the fixture
_char_fixture_args() {
    local a
    for a in "$@"; do
        [[ "${a}" == -* ]] && continue
        [[ "${a:A}" == "${TEST_TMPDIR}/"?* ]] || return 1
    done
    return 0
}

char_install_stubs() {
    local n
    for n in "${CHAR_STUBBED[@]}"; do
        eval "${n}() { char_unexpected ${n} \"\$@\" }"
    done

    lsof() {
        print -r -- "lsof $*" >> "${CALLS}"
        [[ "${CHAR_LSOF_FAIL:-}" == "1" ]] && return 1
        local p
        print -r -- "n/nonexistent/placeholder"
        for p in "${(@f)CHAR_LSOF_OPEN:-}"; do
            [[ -n "${p}" ]] && print -r -- "n${p}"
        done
        return 0
    }

    # The ps stub answers exact argument strings, one per form the modules use
    # today. A behaviour-preserving change that merges or rewrites ps calls
    # shows up as an unexpected call: update this table, not the code.
    ps() {
        print -r -- "ps $*" >> "${CALLS}"
        local e i=0
        case "$*" in
            "-eo pid=,ppid=,comm=")
                [[ "${CHAR_PS_FAIL:-}" == "1" ]] && return 1
                for e in "${(@f)CHAR_EXECS}"; do
                    [[ -z "${e}" ]] && continue
                    i=$((i + 1))
                    print -r -- "$((9900000 + i)) 1 ${e}"
                done
                return 0 ;;
            "-eo comm=")
                [[ "${CHAR_PS_FAIL:-}" == "1" ]] && return 1
                print -r -- "${CHAR_EXECS}"
                return 0 ;;
            "-axo pid=,ppid=,stat=,etime=,comm=")
                [[ -z "${CHAR_ZOMBIE_TABLE:-}" ]] && return 1
                print -r -- "${CHAR_ZOMBIE_TABLE}"
                return 0 ;;
            "-axo pid=,ppid=,uid=,tty=,etime=,rss=,comm=")
                [[ -z "${CHAR_ORPHAN_TABLE:-}" ]] && return 1
                print -r -- "${CHAR_ORPHAN_TABLE}"
                return 0 ;;
            "-o "*" -p "*)
                if (( ${+CHAR_PS_P[$*]} )); then
                    print -r -- "${CHAR_PS_P[$*]}"
                    return 0
                fi
                return 1 ;;
        esac
        char_unexpected ps "$@"
    }

    lsappinfo() {
        print -r -- "lsappinfo $*" >> "${CALLS}"
        [[ "$1" == "list" ]] || { char_unexpected lsappinfo "$@"; return 1 }
        local b
        for b in "${(@f)CHAR_BUNDLES:-}"; do
            [[ -n "${b}" ]] && print -r -- "\"App\" ASN:0x0-0x1: bundleID=\"${b}\""
        done
        return "${CHAR_LSAPPINFO_RC:-0}"
    }

    defaults() {
        print -r -- "defaults $*" >> "${CALLS}"
        if [[ "$1" == "read" && "$3" == "CFBundleIdentifier" ]]; then
            local app="${2%/Contents/Info.plist}"
            if (( ${+CHAR_DEFAULTS[${app}]} )); then
                print -r -- "${CHAR_DEFAULTS[${app}]}"
                return 0
            fi
            return 1
        fi
        char_unexpected defaults "$@"
    }

    launchctl() {
        print -r -- "launchctl $*" >> "${CALLS}"
        [[ "$*" == "list" ]] || { char_unexpected launchctl "$@"; return 1 }
        print -r -- "${CHAR_LAUNCHCTL:-PID	Status	Label}"
        return 0
    }

    pgrep() {
        print -r -- "pgrep $*" >> "${CALLS}"
        [[ "$1" == "-P" ]] || { char_unexpected pgrep "$@"; return 1 }
        return 1
    }

    # kill -0 on the suite's own jobs (parallel wait, docker probe) is real;
    # every other kill is recorded and never sent
    kill() {
        if [[ "$1" == "-0" ]]; then
            builtin kill "$@"
            return
        fi
        print -r -- "kill $*" >> "${SIGNALS}"
        return 0
    }

    # Polling loops (parallel wait, docker probe) wait for real but briefly
    sleep() { command sleep 0.05 }

    rm() {
        print -r -- "rm $*" >> "${CALLS}"
        if _char_fixture_args "$@"; then command rm "$@"; else char_unexpected rm "$@"; fi
    }

    mv() {
        print -r -- "mv $*" >> "${CALLS}"
        if _char_fixture_args "$@"; then command mv "$@"; else char_unexpected mv "$@"; fi
    }

    cp() {
        print -r -- "cp $*" >> "${CALLS}"
        if _char_fixture_args "$@"; then command cp "$@"; else char_unexpected cp "$@"; fi
    }

    rmdir() {
        print -r -- "rmdir $*" >> "${CALLS}"
        if _char_fixture_args "$@"; then command rmdir "$@"; else char_unexpected rmdir "$@"; fi
    }

    # The trash's atomic rename (zsh/files builtin)
    zf_mv() {
        print -r -- "zf_mv $*" >> "${CALLS}"
        if _char_fixture_args "$@"; then builtin zf_mv "$@"; else char_unexpected zf_mv "$@"; fi
    }

    # Pinned clock: every date call without an explicit time (-r, -j) answers
    # for CHAR_NOW, so cutoffs computed by the modules do not drift
    date() {
        if (( ${@[(I)-r]} || ${@[(I)-j*]} )); then
            command date "$@"
        else
            command date -r "${CHAR_NOW}" "$@"
        fi
    }
}

# Exit 99 unless every stubbed name is a shell function and HOME is the fixture
char_require_stubs() {
    local n
    [[ "${HOME}" == "${TEST_TMPDIR}/"* && "${MAC_OPS_TRASH_DIR}" == "${TEST_TMPDIR}/"* ]] || exit 99
    for n in "${CHAR_STUBBED[@]}" date; do
        [[ "$(whence -w "${n}")" == *": function" ]] || exit 99
    done
}

# Replace mac_ops_trash_move with a recorder that accepts every path
char_record_trash() {
    mac_ops_trash_move() {
        print -r -- "${1}|${2}|${3}" >> "${MOVES}"
        return 0
    }
}

# Forget every per-run cache a module builds on first use
char_reset_caches() {
    _MAC_OPS_FC_OPEN_PATHS=""
    _MAC_OPS_FC_RUNNING_EXECS=""
    _MAC_OPS_FC_RUNNING_BUNDLES=""
    _MAC_OPS_FC_RUNNING_APP_NAMES=""
    _MAC_OPS_FC_RUNNING_APPS_STATE=""
    _MAC_OPS_OPEN_FILES_MEM=""
    _MAC_OPS_OPEN_FILES_MEM_TIME=0
    [[ -e "${MAC_OPS_HOME}/.tmp/open-files.list" ]] && command mv "${MAC_OPS_HOME}/.tmp/open-files.list" "${DISCARD}/open-files.$((++_CHAR_DISCARD_N))"
    return 0
}

# -----------------------------------------------------------------------------
# Run one case in a subshell: char_case <function>
# Afterwards: CASE_RC, CASE_OUT (log lines without timestamps), CASE_MOVES
# (sorted recorder lines), CASE_COUNTERS ("cleaned bytes killed data"),
# CASE_CALLS, CASE_UNEXPECTED, CASE_SIGNALS
# -----------------------------------------------------------------------------
char_case() {
    local fn="$1"
    local out="${TEST_TMPDIR}/case.out" counters="${TEST_TMPDIR}/case.counters"
    : > "${CALLS}"; : > "${UNEXPECTED}"; : > "${MOVES}"; : > "${SIGNALS}"; : > "${counters}"
    (
        char_require_stubs
        char_reset_caches
        MAC_OPS_CLEANED_COUNT=0
        MAC_OPS_CLEANED_BYTES=0
        MAC_OPS_KILLED_COUNT=0
        MAC_OPS_DATA_MOVED_COUNT=0
        mac_ops_ignore_load >/dev/null 2>&1
        "${fn}"
        print -r -- "${MAC_OPS_CLEANED_COUNT:-0} ${MAC_OPS_CLEANED_BYTES:-0} ${MAC_OPS_KILLED_COUNT:-0} ${MAC_OPS_DATA_MOVED_COUNT:-0}" > "${counters}"
    ) > "${out}" 2>&1
    CASE_RC=$?
    CASE_OUT=$(sed -E 's/^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\] //' "${out}")
    CASE_MOVES=$(LC_ALL=C sort "${MOVES}")
    CASE_COUNTERS=$(<"${counters}")
    CASE_CALLS=$(<"${CALLS}")
    CASE_UNEXPECTED=$(<"${UNEXPECTED}")
    CASE_SIGNALS=$(<"${SIGNALS}")
}

# The case reached no external command its stubs were not set up for
assert_no_unexpected() {
    assert_eq "${CASE_RC}:${CASE_UNEXPECTED}" "0:" "$1: no unexpected external call, case did not abort"
}

# First log line that names <name> as a whole path component or word
# Usage: first_line_for <name>
first_line_for() {
    local re="${1//./\\.}"
    print -r -- "${CASE_OUT}" | grep -E -- "(^|[ /:(])${re}([ /):,]|$)" | head -1
}

# A log line names the item and contains the reason token (and "[LEVEL]"
# when a level is given). Usage: assert_reason <name> <token> <message> [level]
assert_reason() {
    local name="$1" token="$2" msg="$3" level="${4:-}"
    local re="${1//./\\.}" hit
    hit=$(print -r -- "${CASE_OUT}" | grep -E -- "(^|[ /:(])${re}([ /):,]|$)" | grep -F -- "${token}")
    [[ -n "${level}" ]] && hit=$(print -r -- "${hit}" | grep -F -- "[${level}]")
    if [[ -n "${hit}" ]]; then
        _char_pass "${msg}"
    else
        _char_fail "${msg} (no line naming '${name}' with '${token}'${level:+ at ${level}})"
    fi
}

# Pin that no log line names the item
assert_no_line() {
    assert_eq "$(first_line_for "$1")" "" "$2"
}

# Pin the order of the per-item checks just before the move (security/in-use,
# protected path, size guard, user ignore): an item that fails several is
# refused by the first one, and the later ones log nothing for it.
#   <p4> fails all four (security keyword in its name), <p3> the last three,
#   <p2> the last two. <p4> may be empty where it is not reachable.
# Usage: assert_check_order <label> <p4> <p3> <p2>
assert_check_order() {
    local m="$1" p4="$2" p3="$3" p2="$4"
    if [[ -n "${p4}" ]]; then
        assert_reason "${p4:t}" "reason: security software path" "${m}: item failing every check, security reason"
        assert_not_contains "${CASE_OUT}" "Protected path: ${p4}" "${m}: item failing every check, no protected-path line"
        assert_not_contains "${CASE_OUT}" "Size guard: skipped ${p4}" "${m}: item failing every check, no size-guard line"
        assert_not_contains "${CASE_OUT}" "User ignore (path): ${p4}" "${m}: item failing every check, no user-ignore line"
    fi
    assert_reason "${p3:t}" "Protected path: ${p3}" "${m}: whitelisted, oversized and ignored item, protected-path reason" WARN
    assert_not_contains "${CASE_OUT}" "Size guard: skipped ${p3}" "${m}: whitelisted, oversized and ignored item, no size-guard line"
    assert_not_contains "${CASE_OUT}" "User ignore (path): ${p3}" "${m}: whitelisted, oversized and ignored item, no user-ignore line"
    assert_reason "${p2:t}" "Size guard: skipped ${p2}" "${m}: oversized and ignored item, size-guard reason" WARN
    assert_not_contains "${CASE_OUT}" "User ignore (path): ${p2}" "${m}: oversized and ignored item, no user-ignore line"
}
