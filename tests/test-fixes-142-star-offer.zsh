#!/bin/zsh
# =============================================================================
# mac-ops: tests for the one-time star offer (#142)
# A fake gh script (first on PATH) logs its arguments; HOME and MAC_OPS_HOME
# are inside a mktemp -d fixture. The real gh is never called and nothing is
# ever starred. The terminal is simulated with MAC_OPS_STAR_TTY (a file with
# the answer); one case uses a real pty through script(1).
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

TEST_TMPDIR=$(mktemp -d) || { print "[FAIL] mktemp -d failed"; exit 1; }
TEST_TMPDIR="${TEST_TMPDIR:A}"
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export TMPDIR="${TEST_TMPDIR}/tmp"
mkdir -p "${HOME}" "${TMPDIR}" "${TEST_TMPDIR}/bin" "${TEST_TMPDIR}/emptybin"
unset MAC_OPS_NO_STAR MAC_OPS_STAR_TTY
SCRIPT_DIR="${0:A:h}"
source "${SCRIPT_DIR}/../lib/utils/star.zsh"
MAC_OPS_STAR_TIMEOUT_SECONDS=2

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
  hang) exec sleep 30 ;;
  *) echo "error connecting to api.github.com" >&2; exit 1 ;;
esac
GH
chmod +x "${TEST_TMPDIR}/bin/gh"
export GH_LOG
ANSWER="${TEST_TMPDIR}/answer"
LINK="https://github.com/seunggabi/mac-ops"
PUTS() { local n; n=$(grep -c -- "-X PUT" "${GH_LOG}" 2>/dev/null); print "${n:-0}"; }
CALLS() { if [[ -f "${GH_LOG}" ]]; then wc -l < "${GH_LOG}" | tr -d ' '; else print 0; fi; }
has() { [[ "$1" == *"$2"* ]] && print yes || print no; }
marker() { [[ -e "${MAC_OPS_HOME}/star-offered" ]] && print yes || print no; }

# run_again <get> <put> <answer|NOTTY> [nogh]; sets out, rc
run_again() {
    export FAKE_GH_GET="$1" FAKE_GH_PUT="$2"
    local path_save="${PATH}"
    if [[ "${4:-}" == nogh ]]; then
        export PATH="${TEST_TMPDIR}/emptybin:/usr/bin:/bin"
    else
        export PATH="${TEST_TMPDIR}/bin:/usr/bin:/bin"
    fi
    if [[ "$3" == NOTTY ]]; then
        export MAC_OPS_STAR_TTY="${TEST_TMPDIR}/does-not-exist"
    else
        print -r -- "$3" > "${ANSWER}"
        export MAC_OPS_STAR_TTY="${ANSWER}"
    fi
    out=$(mac_ops_star_offer </dev/null 2>&1); rc=$?
    export PATH="${path_save}"
}
# run_case: as run_again, from a clean state (no marker, empty gh log)
run_case() {
    rm -f "${GH_LOG}" "${MAC_OPS_HOME}/star-offered"
    run_again "$@"
}

print -- "--- already starred"
run_case starred ok y
assert_eq "${out}" "" "silent"
assert_eq "$(PUTS)" "0" "no PUT"
assert_eq "$(marker)" "yes" "marker written"
assert_eq "${rc}" "0" "returns 0"

print -- "--- not starred, y"
run_case notstarred ok y
assert_eq "$(PUTS)" "1" "exactly one PUT"
assert_eq "$(has "${out}" 'Thank you')" "yes" "thank-you printed"
assert_eq "$(sed -n 1p "${GH_LOG}")" "api --hostname github.com user/starred/seunggabi/mac-ops" "check command"
assert_eq "$(sed -n 2p "${GH_LOG}")" "api --hostname github.com -X PUT user/starred/seunggabi/mac-ops" "PUT command"

print -- "--- not starred, y but PUT fails"
run_case notstarred fail y
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line on PUT failure"
assert_eq "${rc}" "0" "returns 0"

print -- "--- not starred, Enter / other / EOF"
run_case notstarred ok ""
assert_eq "$(PUTS)" "0" "Enter: no PUT"
assert_eq "$(marker)" "yes" "Enter: marker written"
run_case notstarred ok "no"
assert_eq "$(PUTS)" "0" "'no': no PUT"
: > "${ANSWER}"
rm -f "${GH_LOG}" "${MAC_OPS_HOME}/star-offered"
export MAC_OPS_STAR_TTY="${ANSWER}" FAKE_GH_GET=notstarred
out=$(PATH="${TEST_TMPDIR}/bin:/usr/bin:/bin" mac_ops_star_offer </dev/null 2>&1)
assert_eq "$(PUTS)" "0" "EOF: no PUT"

print -- "--- gh missing"
run_case notstarred ok y nogh
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line"
assert_eq "$(has "${out}" '[y/N]')" "no" "no prompt"
assert_eq "$(marker)" "yes" "marker written"

print -- "--- check fails without 404"
run_case offline ok y
assert_eq "$(has "${out}" "${LINK}")" "yes" "link line"
assert_eq "$(has "${out}" '[y/N]')" "no" "no prompt"
assert_eq "$(PUTS)" "0" "no PUT"

print -- "--- check hangs"
run_case hang ok y
assert_eq "$(has "${out}" "${LINK}")" "yes" "timeout gives link line"
assert_eq "$(PUTS)" "0" "no PUT"

print -- "--- second run"
run_case starred ok y
rm -f "${GH_LOG}"
run_again notstarred ok y
assert_eq "${out}" "" "silent"
assert_eq "$(CALLS)" "0" "gh not called"

print -- "--- MAC_OPS_NO_STAR=1"
rm -f "${GH_LOG}" "${MAC_OPS_HOME}/star-offered"
MAC_OPS_NO_STAR=1 run_again notstarred ok y
assert_eq "${out}" "" "silent"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- no terminal"
run_case notstarred ok NOTTY
assert_eq "${out}" "" "silent"
assert_eq "$(CALLS)" "0" "gh not called"
assert_eq "$(marker)" "no" "no marker"

print -- "--- stdin is a terminal (pty via script)"
if command -v script >/dev/null 2>&1; then
    rm -f "${GH_LOG}" "${MAC_OPS_HOME}/star-offered"
    unset MAC_OPS_STAR_TTY
    out=$( (sleep 1.5; print y; sleep 1) | FAKE_GH_GET=notstarred FAKE_GH_PUT=ok PATH="${TEST_TMPDIR}/bin:/usr/bin:/bin" script -q /dev/null zsh -c "source '${SCRIPT_DIR}/../lib/utils/star.zsh'; mac_ops_star_offer" 2>&1)
    assert_eq "$(PUTS)" "1" "pty: y gives one PUT"
fi

print -- "--- strict mode does not abort the caller"
rm -f "${GH_LOG}" "${MAC_OPS_HOME}/star-offered"
export MAC_OPS_STAR_TTY="${ANSWER}" FAKE_GH_GET=offline
out=$(PATH="${TEST_TMPDIR}/bin:/usr/bin:/bin" zsh -c "setopt ERR_EXIT PIPE_FAIL; source '${SCRIPT_DIR}/../lib/utils/star.zsh'; mac_ops_star_offer || true; print reached" </dev/null 2>&1)
assert_eq "${out##*$'\n'}" "reached" "script continues under ERR_EXIT"

print ""
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="
[[ ${TESTS_FAILED} -eq 0 ]]
