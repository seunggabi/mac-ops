#!/bin/zsh
# =============================================================================
# mac-ops: tests for the read-only MCP server (mac-ops mcp, #79)
# JSON-RPC lines are piped into bin/mac-ops mcp with HOME and every MAC_OPS_*
# root inside a mktemp -d fixture; the file aborts if HOME is still the real
# home directory. Only the tmp module is enabled, pointed at fixture
# directories, and the only run is --dry-run. status reads launchd with
# "launchctl list <label>" (read-only); nothing is loaded or unloaded.
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

# --- Fixture (before running anything) ---
TEST_TMPDIR=$(mktemp -d) || { print "[FAIL] mktemp -d failed"; exit 1; }
TEST_TMPDIR="${TEST_TMPDIR:A}"
if [[ -z "${TEST_TMPDIR}" || ! -d "${TEST_TMPDIR}" ]]; then
  print "[FAIL] cannot create fixture directory"
  exit 1
fi
_real_home=$(print -r -- ~"$(id -un)")
export HOME="${TEST_TMPDIR}/home"
export MAC_OPS_HOME="${HOME}/.mac-ops"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_TMP_DIR="${TEST_TMPDIR}/scan-tmp"
export MAC_OPS_VAR_FOLDERS_DIR="${TEST_TMPDIR}/scan-var-folders"
export MAC_OPS_SCHEDULED=false MAC_OPS_DRY_RUN=false
export MAC_OPS_MODULE_CACHE_CLEANUP_ENABLED=false
export MAC_OPS_MODULE_LOG_CLEANUP_ENABLED=false
export MAC_OPS_MODULE_ORPHAN_APP_CLEANUP_ENABLED=false
export MAC_OPS_MODULE_TMP_CLEANUP_ENABLED=true
if [[ "${HOME}" == "${_real_home}" || "${HOME}" != "${TEST_TMPDIR}/"* ]]; then
  print "[FAIL] HOME is not inside the fixture (${HOME}); aborting"
  exit 1
fi
mkdir -p "${HOME}" "${MAC_OPS_TRASH_DIR}" "${MAC_OPS_TMP_DIR}" "${MAC_OPS_VAR_FOLDERS_DIR}"

SCRIPT_DIR="${0:A:h}"
MAC_OPS_BIN="${SCRIPT_DIR:h}/bin/mac-ops"

# --- Test framework ---
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

assert_eq() {
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if [[ "$1" == "$2" ]]; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    print "  [PASS] $3"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    print "  [FAIL] $3 (expected: '$2', got: '$1')"
  fi
}

assert_output_contains() {
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if [[ "$1" == *"$2"* ]]; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    print "  [PASS] $3"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    print "  [FAIL] $3 (output does not contain: '$2')"
    print -r -- "$1" | sed 's/^/         | /' | head -20
  fi
}

assert_output_not_contains() {
  TESTS_TOTAL=$((TESTS_TOTAL + 1))
  if [[ "$1" != *"$2"* ]]; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    print "  [PASS] $3"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    print "  [FAIL] $3 (output contains: '$2')"
  fi
}

# -----------------------------------------------------------------------------
# Pipe the given JSON-RPC lines into "mac-ops mcp" and wait for it to exit at
# EOF (killed after 180 s). Sets MCP_OUT (stdout), MCP_ERR (stderr), MCP_RC.
# Usage: mcp_session <line>...
# -----------------------------------------------------------------------------
mcp_session() {
  local out_file="${TEST_TMPDIR}/mcp.out" err_file="${TEST_TMPDIR}/mcp.err"
  local pid waited=0
  print -rl -- "$@" | "${MAC_OPS_BIN}" mcp > "${out_file}" 2> "${err_file}" &
  pid=$!
  while kill -0 "${pid}" 2>/dev/null && (( waited < 1800 )); do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${pid}" 2>/dev/null; then
    kill "${pid}" 2>/dev/null
    print "  [WARN] mac-ops mcp did not exit at EOF; killed"
  fi
  wait "${pid}" 2>/dev/null
  MCP_RC=$?
  MCP_OUT=$(<"${out_file}")
  MCP_ERR=$(<"${err_file}")
}

# Every stdout line is one JSON-RPC message (osascript parses each one)
mcp_lines_are_json() {
  print -r -- "${MCP_OUT}" | /usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation");
function run() {
  var s = $.NSString.alloc.initWithDataEncoding($.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile, $.NSUTF8StringEncoding).js;
  s.replace(/\n$/, "").split("\n").forEach(function (l) { JSON.parse(l); });
}' >/dev/null 2>&1
}

trash_snapshot() {
  find "${MAC_OPS_TRASH_DIR}" -exec stat -f '%N %z %m' {} + 2>/dev/null | sort
}

# The trash and its index (.metadata): paths, sizes, mtimes
store_snapshot() {
  find "${MAC_OPS_TRASH_DIR}" "${MAC_OPS_META_DIR}" -exec stat -f '%N %z %m' {} + 2>/dev/null | sort
}

# Every path below MAC_OPS_HOME
home_paths() {
  (cd "${MAC_OPS_HOME}" 2>/dev/null && find . | sort)
}

INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}'
INITIALIZED='{"jsonrpc":"2.0","method":"notifications/initialized"}'

# Fixtures: an item in the trash, an old file a real tmp run would move
print -r -- "trashed" > "${MAC_OPS_TRASH_DIR}/item.txt"
old_tmp="${MAC_OPS_TMP_DIR}/old-file.tmp"
print -r -- "old" > "${old_tmp}"
touch -t 202001010000 "${old_tmp}"
trash_before=$(trash_snapshot)

print "=== Test: initialize, initialized, ping ==="
mcp_session "${INIT}" "${INITIALIZED}" '{"jsonrpc":"2.0","id":2,"method":"ping"}'
assert_eq "${MCP_RC}" "0" "server exits 0 at EOF"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"mac-ops"' "initialize result: version, tools capability, serverInfo"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":2,"result":{}}' "ping returns an empty result"
assert_eq "$(print -r -- "${MCP_OUT}" | wc -l | tr -d ' ')" "2" "the notification gets no response (2 lines for 2 requests)"
mcp_lines_are_json
assert_eq "$?" "0" "every stdout line is valid JSON"

print ""
print "=== Test: protocol version negotiation ==="
mcp_session '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1900-01-01","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}'
assert_output_contains "${MCP_OUT}" '"id":1,"result":{"protocolVersion":"2025-06-18"' "a supported older version is echoed"
assert_output_contains "${MCP_OUT}" '"id":2,"result":{"protocolVersion":"2025-11-25"' "an unknown version gets the latest supported one"

print ""
print "=== Test: JSON-RPC errors ==="
mcp_session '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "${INIT}" 'not json' '[1,2]' \
  '{"jsonrpc":"2.0","id":3,"method":"resources/list"}' '{"jsonrpc":"2.0","id":4,"method":"server/discover"}' \
  '{"id":5,"method":"ping"}' '{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":9}}'
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":1,"error":{"code":-32600,' "tools/list before initialize is refused"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}' "invalid JSON: parse error with id null"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Invalid Request"}}' "a batch array is an invalid request"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":3,"error":{"code":-32601,' "unknown method: method not found"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":4,"error":{"code":-32601,' "server/discover: method not found (client falls back to initialize)"
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":5,"error":{"code":-32600,' "missing jsonrpc 2.0: invalid request"
assert_eq "$(print -r -- "${MCP_OUT}" | wc -l | tr -d ' ')" "7" "7 responses for 7 requests/bad lines (notification unanswered)"

print ""
print "=== Test: tools/list exposes only the read-only tools ==="
mcp_session "${INIT}" "${INITIALIZED}" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
tools_line=$(print -r -- "${MCP_OUT}" | grep '"id":2,')
tool_names=$(print -r -- "${tools_line}" | grep -o '"name":"[^"]*"' | sed 's/"name":"//; s/"$//' | tr '\n' ' ')
assert_eq "${tool_names}" "status config runs list-trash run-dry-run " "tools: status config runs list-trash run-dry-run"
for forbidden in run purge restore install uninstall monitor analyze mcp; do
  assert_output_not_contains "${tools_line}" "\"name\":\"${forbidden}\"" "no ${forbidden} tool"
done
assert_eq "$(print -r -- "${tools_line}" | grep -o '"readOnlyHint":true' | wc -l | tr -d ' ')" "5" "every tool is annotated readOnlyHint"
# purge --all (#89) is CLI-only: no tool, no tool description or argument offers it
assert_output_not_contains "${tools_line}" "--all" "no tool offers purge --all"
assert_output_not_contains "$(<"${MAC_OPS_ROOT}/lib/mcp/server.js")" "'--all'" "server.js never passes --all to mac-ops"

print ""
print "=== Test: forbidden and unknown tools are refused ==="
calls=()
i=10
for forbidden in run purge restore install uninstall monitor "run --dry-run" "status; rm -rf /" "purge --all"; do
  calls+=("{\"jsonrpc\":\"2.0\",\"id\":${i},\"method\":\"tools/call\",\"params\":{\"name\":\"${forbidden}\",\"arguments\":{}}}")
  i=$((i + 1))
done
calls+=('{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"arguments":{}}}')
mcp_session "${INIT}" "${INITIALIZED}" "${calls[@]}"
i=10
for forbidden in run purge restore install uninstall monitor "run --dry-run" "status; rm -rf /" "purge --all"; do
  assert_output_contains "${MCP_OUT}" "{\"jsonrpc\":\"2.0\",\"id\":${i},\"error\":{\"code\":-32602,\"message\":\"Unknown tool: ${forbidden}\"}}" "tools/call ${forbidden}: unknown tool (-32602)"
  i=$((i + 1))
done
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":30,"error":{"code":-32602,' "tools/call without a name: invalid params"

print ""
print "=== Test: tool arguments are allowlisted ==="
mcp_session "${INIT}" "${INITIALIZED}" \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"runs","arguments":{"count":"5; touch /tmp/x"}}}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"runs","arguments":{"count":0}}}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"runs","arguments":{"count":2.5}}}' \
  '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"status","arguments":{"module":"cache"}}}' \
  '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"runs","arguments":{"count":3}}}' \
  '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"run-dry-run","arguments":{"force":true}}}'
assert_output_contains "${MCP_OUT}" '{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"Invalid arguments: count must be an integer from 1 to 1000"}],"isError":true}}' "runs: a string count is rejected"
assert_output_contains "${MCP_OUT}" '"id":3,"result":{"content":[{"type":"text","text":"Invalid arguments: count' "runs: count 0 is rejected"
assert_output_contains "${MCP_OUT}" '"id":4,"result":{"content":[{"type":"text","text":"Invalid arguments: count' "runs: a fractional count is rejected"
assert_output_contains "${MCP_OUT}" '"id":5,"result":{"content":[{"type":"text","text":"Invalid arguments: unknown argument: module"}],"isError":true}}' "status: an unknown argument is rejected"
assert_output_contains "${MCP_OUT}" '"id":6,"result":{"content":[{"type":"text","text":"No runs recorded in ' "runs with count 3 runs mac-ops runs"
assert_output_contains "${MCP_OUT}" '"id":7,"result":{"content":[{"type":"text","text":"Invalid arguments: unknown argument: force"}],"isError":true}}' "run-dry-run: --force cannot be passed"

print ""
print "=== Test: read tools return the command output ==="
mcp_session "${INIT}" "${INITIALIZED}" \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"config"}}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list-trash","arguments":{}}}'
assert_output_contains "${MCP_OUT}" '"id":2,"result":{"content":[{"type":"text","text":"' "status returns text content"
assert_output_contains "${MCP_OUT}" '=== Disk Status ===' "status text is the status output"
assert_output_contains "${MCP_OUT}" "MAC_OPS_HOME                     = ${MAC_OPS_HOME}" "config text names the fixture MAC_OPS_HOME"
assert_output_contains "${MCP_OUT}" '"id":4,"result":{"content":[{"type":"text","text":"' "list-trash returns text content"
assert_output_not_contains "${MCP_OUT}" $'\e[' "no ANSI colour codes in the output"
mcp_lines_are_json
assert_eq "$?" "0" "every stdout line is valid JSON (multi-line tool output escaped)"

print ""
print "=== Test: run-dry-run previews and changes nothing that matters ==="
store_before=$(store_snapshot)
paths_before=$(home_paths)
mcp_session "${INIT}" "${INITIALIZED}" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"run-dry-run","arguments":{}}}'
# New paths outside the log directory: only the empty .tmp directory and the
# lock guard file (README, "MCP server")
new_paths=$(comm -13 <(print -r -- "${paths_before}") <(home_paths) | grep -v '^\./\.logs' | grep -vxE '\./\.tmp|\./mac-ops\.lock\.guard')
assert_eq "${new_paths}" "" "run-dry-run adds nothing to MAC_OPS_HOME but the log, .tmp and the lock guard"
assert_eq "$(store_snapshot)" "${store_before}" "the trash and its index are unchanged by run-dry-run"
assert_output_contains "${MCP_OUT}" '"id":2,"result":{"content":[{"type":"text","text":"' "run-dry-run returns text content"
assert_output_contains "${MCP_OUT}" "[DRY_RUN] Will move to trash: ${old_tmp}" "the old tmp file is listed as a dry-run move"
assert_output_contains "${MCP_OUT}" '"isError":false}}' "run-dry-run exits 0"
assert_eq "$([[ -f "${old_tmp}" ]] && print yes)" "yes" "the old tmp file is still in place"
assert_eq "$(trash_snapshot)" "${trash_before}" "the trash is unchanged (same files, sizes and mtimes)"
assert_eq "$(ls "${MAC_OPS_HOME}/runs" 2>/dev/null | wc -l | tr -d ' ')" "0" "no run manifest is written"
assert_eq "$([[ -e "${MAC_OPS_LOCK_FILE}" ]] && print held || print free)" "free" "the run lock is released afterwards"

print ""
print "=== Test: a request is answered while stdin stays open ==="
stream_out="${TEST_TMPDIR}/stream.out"
{ print -r -- "${INIT}"; sleep 5; } | "${MAC_OPS_BIN}" mcp > "${stream_out}" 2>/dev/null &
stream_pid=$!
waited=0
while [[ "$(<"${stream_out}")" != *'"id":1,"result"'* ]] && (( waited < 40 )); do
  sleep 0.1
  waited=$((waited + 1))
done
assert_output_contains "$(<"${stream_out}")" '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25"' "initialize is answered before EOF (within 4 s, stdin still open)"
wait "${stream_pid}" 2>/dev/null
assert_eq "$?" "0" "the server exits 0 when stdin closes later"

print ""
print "=== Test: a clear error when JXA is unavailable ==="
out=$(MAC_OPS_MCP_OSASCRIPT="${TEST_TMPDIR}/no-osascript" "${MAC_OPS_BIN}" mcp 2>"${TEST_TMPDIR}/err" </dev/null)
rc=$?
assert_eq "${rc}" "1" "exit 1 without osascript"
assert_eq "${out}" "" "nothing on stdout"
assert_output_contains "$(<"${TEST_TMPDIR}/err")" "mac-ops mcp needs ${TEST_TMPDIR}/no-osascript" "stderr names the missing program"

print ""
print "=== Test: help lists mcp ==="
assert_output_contains "$("${MAC_OPS_BIN}" help)" "mcp              Read-only MCP server" "help text has the mcp command"

# --- Cleanup (fixture under the system temp directory only) ---
if [[ "${TEST_TMPDIR}" == /private/var/folders/* || "${TEST_TMPDIR}" == /var/folders/* ]]; then
  mkdir -p "/tmp${TEST_TMPDIR:h}" && mv "${TEST_TMPDIR}" "/tmp${TEST_TMPDIR}" 2>/dev/null
fi

print ""
print "=== Results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed ==="
(( TESTS_FAILED == 0 ))
