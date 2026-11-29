#!/bin/zsh
# =============================================================================
# mac-ops: read-only MCP server (mac-ops mcp)
# The JSON-RPC loop is lib/mcp/server.js, run by osascript -l JavaScript (JXA,
# part of every macOS). See that file for the protocol and the tool list.
# =============================================================================

MAC_OPS_MCP_OSASCRIPT="${MAC_OPS_MCP_OSASCRIPT:-/usr/bin/osascript}"

# -----------------------------------------------------------------------------
# Replace this shell with the MCP server on stdin/stdout. Returns 1 with a
# message on stderr (stdout carries MCP messages only) when JXA or the server
# script is missing.
# Usage: mac_ops_mcp_serve
# -----------------------------------------------------------------------------
mac_ops_mcp_serve() {
  local server="${MAC_OPS_ROOT}/lib/mcp/server.js"
  local bin="${MAC_OPS_ROOT}/bin/mac-ops"

  if [[ ! -x "${MAC_OPS_MCP_OSASCRIPT}" ]]; then
    print -r -- "[ERROR] mac-ops mcp needs ${MAC_OPS_MCP_OSASCRIPT} (JavaScript for Automation, part of macOS); it is not available" >&2
    return 1
  fi
  if [[ ! -r "${server}" ]]; then
    print -r -- "[ERROR] mac-ops mcp: server script not found: ${server}" >&2
    return 1
  fi
  exec "${MAC_OPS_MCP_OSASCRIPT}" -l JavaScript "${server}" "${bin}" "${MAC_OPS_VERSION}"
}
