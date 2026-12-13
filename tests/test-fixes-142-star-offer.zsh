#!/bin/zsh
# =============================================================================
# mac-ops: tests for the one-time star offer (#142)
# A fake gh script (first on PATH) logs its arguments; HOME and MAC_OPS_HOME
# are inside a mktemp -d fixture. The real gh is never called and nothing is
# ever starred. The terminal is a real pty from script(1): the answer is typed
# into it, as a person would. "No terminal" runs in a new session (perl setsid).
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

TEST_TMPDIR=$(mktemp -d) || { print "[FAIL] mktemp -d failed"; exit 1; }
TEST_TMPDIR="${TEST_TMPDIR:A}"
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export TMPDIR="${TEST_TMPDIR}/tmp"
mkdir -p "${HOME}" "${TMPDIR}" "${TEST_TMPDIR}/bin" "${TEST_TMPDIR}/emptybin"
unset MAC_OPS_NO_STAR CI
SCRIPT_DIR="${0:A:h}"
LIB="${SCRIPT_DIR}/../lib/utils/star.zsh"

TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0
assert_eq() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1)); print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1)); print "  [FAIL] $3 (expected: '$2', got: '$1')"
    fi
}

GH_LOG="${TEST_TMPDIR}/gh.log"
GH_PID="${TEST_TMPDIR}/gh.pid"
# The fake gh: the check answers by FAKE_GH_GET (starred|notstarred|offline|hang),
# a PUT by FAKE_GH_PUT (ok|fail)
cat > "${TEST_TMPDIR}/bin/gh" <<'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$*" in
  *"-X PUT"*)
    [ "$FAKE_GH_PUT" = fail ] && { echo "gh: boom (HTTP 500)" >&2; exit 1; }
    exit 0 ;;
esac
case "$FAKE_GH_GET" in
  starred) exit 0 ;;
  notstarred) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  hang) echo $$ > "$GH_PID"; exec sleep 30 ;;
  *) echo "error connecting to api.github.com" >&2; exit 1 ;;
esac
GH
chmod +x "${TEST_TMPDIR}/bin/gh"

# What the install does after the install steps: call the offer, then go on
# under the entry point's strict options
cat > "${TEST_TMPDIR}/driver.zsh" <<EOF
setopt ERR_EXIT PIPE_FAIL
source '${LIB}'
[[ -z "\${FAKE_ROOT:-}" ]] || _mac_ops_star_is_root() { return 0; }
mac_ops_star_offer || true
print "driver-finished"
EOF
cat > "${TEST_TMPDIR}/nosession.pl" <<'PL'
use POSIX;
my $p = fork();
if (!$p) { POSIX::setsid(); exec @ARGV; exit 127 }
waitpid($p, 0);
exit($? >> 8);
PL

ANSWER_DELAY=1.2
# run_case <get> <put> <input|NONE> [nogh|notty|stdin-notty|stdout-notty|nostar|ci|root]
#   input: bytes typed after the prompt appears (printf format); sets out
#   Clean state each time unless KEEP=1 (marker and gh log)
run_case() {
    [[ "${KEEP:-}" == 1 ]] || rm -f "${GH_LOG}" "${GH_PID}" "${MAC_OPS_HOME}/star-offered"
    local ghpath="${TEST_TMPDIR}/bin:/usr/bin:/bin"
    [[ "${4:-}" == nogh ]] && ghpath="${TEST_TMPDIR}/emptybin:/usr/bin:/bin"
    local -a envs=(FAKE_GH_GET="$1" FAKE_GH_PUT="$2" GH_LOG="${GH_LOG}" GH_PID="${GH_PID}" PATH="${ghpath}" MAC_OPS_STAR_TIMEOUT_SECONDS="${TIMEOUT:-2}")
    [[ "${4:-}" == nostar ]] && envs+=(MAC_OPS_NO_STAR=1)
    local input="$3"; [[ "${input}" == NONE ]] && input=""
    [[ "${4:-}" == ci ]] && envs+=(CI=true)
    [[ "${4:-}" == root ]] && envs+=(FAKE_ROOT=1)
    case "${4:-}" in
        stdout-notty)
            out=$( (sleep ${ANSWER_DELAY}; printf "${input}"; sleep 1) | env "${envs[@]}" script -q /dev/null sh -c "zsh '${TEST_TMPDIR}/driver.zsh' | cat" 2>&1) ;;
        notty)
            out=$(env "${envs[@]}" /usr/bin/perl "${TEST_TMPDIR}/nosession.pl" zsh "${TEST_TMPDIR}/driver.zsh" </dev/null 2>&1) ;;
        stdin-notty)
            out=$( (sleep ${ANSWER_DELAY}; printf "${input}"; sleep 1) | env "${envs[@]}" script -q /dev/null sh -c "zsh '${TEST_TMPDIR}/driver.zsh' </dev/null" 2>&1) ;;
        *)
            out=$( (sleep ${ANSWER_DELAY}; printf "${input}"; sleep 1) | env "${envs[@]}" script -q /dev/null zsh "${TEST_TMPDIR}/driver.zsh" 2>&1) ;;
    esac
}
PUTS() { local n; n=$(grep -c -- "-X PUT" "${GH_LOG}" 2>/dev/null); print "${n:-0}"; }
CALLS() { if [[ -f "${GH_LOG}" ]]; then wc -l < "${GH_LOG}" | tr -d ' '; else print 0; fi; }
has() { [[ "$1" == *"$2"* ]] && print yes || print no; }
marker() { [[ -e "${MAC_OPS_HOME}/star-offered" ]] && print yes || print no; }
LINK="https://github.com/seunggabi/mac-ops"
FIN="driver-finished"

print -- "--- already starred"
run_case starred ok 'y\n'
assert_eq "$(has "${out}" 'Star ')" "no" "no prompt"
assert_eq "$(has "${out}" "${LINK}")" "no" "no link line"
assert_eq "$(PUTS)" "0" "no PUT"
assert_eq "$(marker)" "yes" "marker written"
assert_eq "$(has "${out}" "${FIN}")" "yes" "caller continues"

print -- "--- not starred, y"
run_case notstarred ok 'y\n'
assert_eq "$(PUTS)" "1" "exactly one PUT"
assert_eq "$(has "${out}" 'Thank you')" "yes" "thank-you printed"
assert_eq "$(sed -n 1p "${GH_LOG}")" "api --hostname github.com user/starred/seunggabi/mac-ops" "check command"
assert_eq "$(sed -n 2p "${GH_LOG}")" "api --hostname github.com -X PUT user/starred/seunggabi/mac-ops" "PUT command"
assert_eq "$(has "${out}" "${FIN}")" "yes" "caller continues"

print -- "--- not starred, Y"
run_case notstarred ok 'Yes\n'
assert_eq "$(PUTS)" "1" "capital Y: one PUT"

print -- "--- not starred, y but PUT fails"
run_case notstarred fail 'y\n'
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line on PUT failure"
assert_eq "$(has "${out}" "${FIN}")" "yes" "caller continues"

print -- "--- not starred, Enter / other / EOF"
run_case notstarred ok '\n'
assert_eq "$(PUTS)" "0" "Enter: no PUT"
assert_eq "$(has "${out}" 'Star ')" "yes" "Enter: was asked"
assert_eq "$(marker)" "yes" "Enter: marker written"
run_case notstarred ok 'no\n'
assert_eq "$(PUTS)" "0" "'no': no PUT"
run_case notstarred ok '\004'
assert_eq "$(PUTS)" "0" "EOF: no PUT"
assert_eq "$(has "${out}" "${FIN}")" "yes" "EOF: caller continues"

print -- "--- Ctrl-C at the prompt"
run_case notstarred ok '\003'
assert_eq "$(PUTS)" "0" "no PUT"
assert_eq "$(has "${out}" 'Star ')" "yes" "was asked"
assert_eq "$(has "${out}" "${FIN}")" "yes" "caller continues, install result unchanged"

print -- "--- stdin is not a terminal, /dev/tty is (pty)"
run_case notstarred ok 'y\n' stdin-notty
assert_eq "$(PUTS)" "1" "answer read from /dev/tty: one PUT"
assert_eq "$(has "${out}" 'Star ')" "yes" "prompt shown on the terminal"
run_case notstarred ok '\n' stdin-notty
assert_eq "$(PUTS)" "0" "Enter: no PUT"

print -- "--- gh missing"
run_case notstarred ok 'y\n' nogh
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line"
assert_eq "$(has "${out}" 'Star ')" "no" "no prompt"
assert_eq "$(marker)" "yes" "marker written"

print -- "--- check fails without 404"
run_case offline ok 'y\n'
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line"
assert_eq "$(has "${out}" 'Star ')" "no" "no prompt"
assert_eq "$(PUTS)" "0" "no PUT"

print -- "--- check hangs"
run_case hang ok 'y\n'
assert_eq "$(has "${out}" "${LINK}")" "yes" "timeout gives link line"
assert_eq "$(PUTS)" "0" "no PUT"
hung_pid=$(cat "${GH_PID}" 2>/dev/null)
assert_eq "$([[ -n "${hung_pid}" ]] && ! kill -0 "${hung_pid}" 2>/dev/null && print killed)" "killed" "the hung gh was killed"

print -- "--- invalid MAC_OPS_STAR_TIMEOUT_SECONDS"
for bad in '1+' 'abc' '0' '-3' ''; do
    got=$(MAC_OPS_STAR_TIMEOUT_SECONDS="${bad}" zsh -c "source '${LIB}'; print \${MAC_OPS_STAR_TIMEOUT_SECONDS}" 2>&1)
    assert_eq "${got}" "15" "'${bad}' falls back to 15"
done
got=$(MAC_OPS_STAR_TIMEOUT_SECONDS=7 zsh -c "source '${LIB}'; print \${MAC_OPS_STAR_TIMEOUT_SECONDS}" 2>&1)
assert_eq "${got}" "7" "'7' is kept"
run_case offline ok NONE
TIMEOUT='1+' run_case offline ok NONE
assert_eq "$(has "${out}" 'bad math')" "no" "no math error output"
assert_eq "$(has "${out}" "${LINK}")" "yes" "still works"

print -- "--- second run"
run_case starred ok 'y\n'
rm -f "${GH_LOG}"
KEEP=1 run_case notstarred ok 'y\n'
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(CALLS)" "0" "gh not called"

print -- "--- MAC_OPS_NO_STAR=1"
run_case notstarred ok 'y\n' nostar
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- no terminal (new session, stdin /dev/null)"
run_case notstarred ok NONE notty
assert_eq "$(has "${out}" "${FIN}")" "yes" "driver ran"
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(has "${out}" "${LINK}")" "no" "no link line"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- stdout is not a terminal (stdin is)"
run_case notstarred ok 'y\n' stdout-notty
assert_eq "$(has "${out}" "${FIN}")" "yes" "driver ran"
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(has "${out}" "${LINK}")" "no" "no link line"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- CI is set"
run_case notstarred ok 'y\n' ci
assert_eq "$(has "${out}" "${FIN}")" "yes" "driver ran"
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(has "${out}" "${LINK}")" "no" "no link line"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- running as root (check overridden)"
run_case notstarred ok 'y\n' root
assert_eq "$(has "${out}" "${FIN}")" "yes" "driver ran"
assert_eq "$(has "${out}" 'Star ')" "no" "silent"
assert_eq "$(has "${out}" "${LINK}")" "no" "no link line"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"
got=$(zsh -c "source '${LIB}'; _mac_ops_star_is_root && print root || print user" 2>&1)
assert_eq "${got}" "$([[ $(id -u) == 0 ]] && print root || print user)" "real check follows the uid"

# --- Teardown ---
rm -rf -- "${TEST_TMPDIR}"

print ""
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
[[ ${TESTS_FAILED} -eq 0 ]]
