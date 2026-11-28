#!/bin/zsh
# =============================================================================
# mac-ops uninstall script
# Remove the crontab entry and both launchd agents (cleanup and monitor)
# through mac-ops itself: "mac-ops uninstall" and "mac-ops monitor unsetup".
# Both commands run with MAC_OPS_DRY_RUN=false: running this script is the
# request to remove the agents, so a DryRun setting (config.plist or the
# environment) does not turn it into a preview that removes nothing.
# Afterwards each agent's plist must be gone. A label that is still loaded
# after "launchctl unload" makes the command itself fail (it keeps the plist
# and logs an ERROR), so it is reported here as NOT removed as well.
# The data directory (~/.mac-ops) is never deleted.
# Exits non-zero, naming what was not removed, when the mac-ops binary is
# missing, either command fails or a plist is still there.
# =============================================================================

set -e

MAC_OPS_ROOT="$(cd "$(dirname "$0")" && pwd)"
MAC_OPS_BIN="${MAC_OPS_ROOT}/bin/mac-ops"

# --- Remove crontab ---
EXISTING_CRON=$(crontab -l 2>/dev/null || true)

if echo "${EXISTING_CRON}" | grep -q "mac-ops"; then
  echo "${EXISTING_CRON}" | grep -v "mac-ops" | crontab -
  echo "[OK] Removed mac-ops entry from crontab"
else
  echo "[SKIP] No mac-ops entry in crontab"
fi

# --- Remove launchd agents (cleanup, monitor) ---
if [[ ! -x "${MAC_OPS_BIN}" ]]; then
  echo "[ERROR] mac-ops binary not found or not executable: ${MAC_OPS_BIN}" >&2
  echo "[ERROR] NOT removed: launchd agents com.mac-ops.cleanup and com.mac-ops.monitor" >&2
  echo "        (~/Library/LaunchAgents/com.mac-ops.cleanup.plist, com.mac-ops.monitor.plist)." >&2
  echo "        Remove them with an installed mac-ops: mac-ops uninstall && mac-ops monitor unsetup" >&2
  exit 1
fi

if [[ "${MAC_OPS_DRY_RUN:-}" == "true" ]]; then
  echo "[INFO] MAC_OPS_DRY_RUN=true is ignored here: uninstall.sh removes the agents for real"
fi

LAUNCH_AGENTS="${HOME}/Library/LaunchAgents"
NOT_REMOVED=()
if MAC_OPS_DRY_RUN=false "${MAC_OPS_BIN}" uninstall; then
  if [[ -e "${LAUNCH_AGENTS}/com.mac-ops.cleanup.plist" ]]; then
    NOT_REMOVED+=("cleanup agent com.mac-ops.cleanup (${LAUNCH_AGENTS}/com.mac-ops.cleanup.plist is still there)")
  else
    echo "[OK] Cleanup agent removed (mac-ops uninstall)"
  fi
else
  NOT_REMOVED+=("cleanup agent com.mac-ops.cleanup (mac-ops uninstall failed; see its ERROR above)")
fi
if MAC_OPS_DRY_RUN=false "${MAC_OPS_BIN}" monitor unsetup; then
  if [[ -e "${LAUNCH_AGENTS}/com.mac-ops.monitor.plist" ]]; then
    NOT_REMOVED+=("monitor agent com.mac-ops.monitor (${LAUNCH_AGENTS}/com.mac-ops.monitor.plist is still there)")
  else
    echo "[OK] Monitor agent removed (mac-ops monitor unsetup)"
  fi
else
  NOT_REMOVED+=("monitor agent com.mac-ops.monitor (mac-ops monitor unsetup failed; see its ERROR above)")
fi

if [[ ${#NOT_REMOVED[@]} -gt 0 ]]; then
  for item in "${NOT_REMOVED[@]}"; do
    echo "[ERROR] NOT removed: ${item}" >&2
  done
  exit 1
fi

echo ""
echo "=========================================="
echo " mac-ops uninstalled"
echo "=========================================="
echo ""
echo " Data directory (~/.mac-ops) will be preserved."
echo " Complete removal: rm -rf ~/.mac-ops"
echo "=========================================="
