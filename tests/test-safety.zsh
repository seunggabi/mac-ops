#!/bin/zsh
# =============================================================================
# mac-ops: safety system tests
# =============================================================================
setopt NO_ERR_EXIT NO_PIPE_FAIL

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

assert_file_exists() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ -e "$1" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $2"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $2 (file not found: $1)"
    fi
}

assert_exit_code() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    if [[ "$1" == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        print "  [PASS] $3"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        print "  [FAIL] $3 (expected exit code: '$2', got: '$1')"
    fi
}

# --- Project root ---
MAC_OPS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# --- Test environment ---
TEST_TMPDIR=$(mktemp -d)
export MAC_OPS_HOME="${TEST_TMPDIR}/mac-ops-home"
export MAC_OPS_TRASH_DIR="${MAC_OPS_HOME}/.trash"
export MAC_OPS_META_DIR="${MAC_OPS_HOME}/.metadata"
export MAC_OPS_LOG_DIR="${MAC_OPS_HOME}/.logs"
export MAC_OPS_LOCK_FILE="${MAC_OPS_HOME}/mac-ops.lock"
export MAC_OPS_CONFIG_FILE="${MAC_OPS_HOME}/config.plist"
export MAC_OPS_DRY_RUN=false
export MAC_OPS_VERBOSE=false
export MAC_OPS_FORCE=false
export MAC_OPS_SCHEDULED=true

# --- Load modules ---
source "${MAC_OPS_ROOT}/lib/core/config.zsh"
source "${MAC_OPS_ROOT}/lib/core/logger.zsh"
source "${MAC_OPS_ROOT}/lib/core/lock.zsh"
source "${MAC_OPS_ROOT}/lib/core/trash.zsh"
source "${MAC_OPS_ROOT}/lib/core/safety.zsh"
source "${MAC_OPS_ROOT}/lib/core/disk.zsh"
source "${MAC_OPS_ROOT}/lib/utils/format.zsh"

mac_ops_init_dirs

print "=== mac-ops safety system tests ==="
print ""

# =============================================================================
# test_whitelist
# mac_ops_is_path_safe: 0 when safe, 1 when protected (unsafe)
# =============================================================================
print "[TEST] test_whitelist"

# /System/Library/test -> protected (1)
mac_ops_is_path_safe "/System/Library/test" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe /System/Library/test returns 1 (protected)"

# /tmp/test -> safe (0)
mac_ops_is_path_safe "/tmp/test" 2>/dev/null
assert_exit_code "$?" "0" "is_path_safe /tmp/test returns 0 (safe)"

# ~/Library/Keychains/test -> protected (1)
mac_ops_is_path_safe "${HOME}/Library/Keychains/test" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe ~/Library/Keychains/test returns 1 (protected)"

# ~/Library/Caches/test -> safe (0) (Caches is not on the whitelist)
mac_ops_is_path_safe "${HOME}/Library/Caches/test" 2>/dev/null
assert_exit_code "$?" "0" "is_path_safe ~/Library/Caches/test returns 0 (safe)"

# /bin/bash -> protected (1)
mac_ops_is_path_safe "/bin/bash" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe /bin/bash returns 1 (protected)"

# /usr/local/bin/test -> protected (1) (/usr is whitelisted)
mac_ops_is_path_safe "/usr/local/bin/test" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe /usr/local/bin/test returns 1 (under /usr)"

# ~/Documents/test -> protected (1)
mac_ops_is_path_safe "${HOME}/Documents/test" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe ~/Documents/test returns 1 (protected)"

# / -> protected (1)
mac_ops_is_path_safe "/" 2>/dev/null
assert_exit_code "$?" "1" "is_path_safe / returns 1 (root protected)"

print ""

# =============================================================================
# test_process_protection
# mac_ops_is_process_protected: 1 for a protected process, otherwise 0
# =============================================================================
print "[TEST] test_process_protection"

# kernel_task -> protected (return 1)
mac_ops_is_process_protected "kernel_task" 2>/dev/null
assert_exit_code "$?" "1" "is_process_protected kernel_task returns 1 (protected)"

# some_random_app -> not protected (return 0)
mac_ops_is_process_protected "some_random_app" 2>/dev/null
assert_exit_code "$?" "0" "is_process_protected some_random_app returns 0 (not protected)"

# launchd -> protected (return 1)
mac_ops_is_process_protected "launchd" 2>/dev/null
assert_exit_code "$?" "1" "is_process_protected launchd returns 1 (protected)"

# WindowServer -> protected (return 1)
mac_ops_is_process_protected "WindowServer" 2>/dev/null
assert_exit_code "$?" "1" "is_process_protected WindowServer returns 1 (protected)"

# Finder -> protected (return 1)
mac_ops_is_process_protected "Finder" 2>/dev/null
assert_exit_code "$?" "1" "is_process_protected Finder returns 1 (protected)"

# my_custom_daemon -> not protected (return 0)
mac_ops_is_process_protected "my_custom_daemon" 2>/dev/null
assert_exit_code "$?" "0" "is_process_protected my_custom_daemon returns 0 (not protected)"

print ""

# =============================================================================
# test_size_guard
# mac_ops_check_size_guard: 0 passes, 1 blocks
# =============================================================================
print "[TEST] test_size_guard"

# Create a small file (1KB)
local small_file="${TEST_TMPDIR}/small_file.bin"
dd if=/dev/zero of="${small_file}" bs=1024 count=1 2>/dev/null

# Small file under the default limit (2GB) -> passes (0)
mac_ops_check_size_guard "${small_file}" 2>/dev/null
assert_exit_code "$?" "0" "size_guard: 1KB file passes default 2GB limit"

# Set MAC_OPS_MAX_SINGLE_FILE_BYTES to a small value (100)
MAC_OPS_MAX_SINGLE_FILE_BYTES=100

# 1KB file -> blocked (1)
mac_ops_check_size_guard "${small_file}" 2>/dev/null
assert_exit_code "$?" "1" "size_guard: 1KB file blocked with 100-byte limit"

# MAC_OPS_FORCE=true -> ignored, passes (0)
MAC_OPS_FORCE=true
mac_ops_check_size_guard "${small_file}" 2>/dev/null
assert_exit_code "$?" "0" "size_guard: force mode bypasses limit"

# Restore
MAC_OPS_FORCE=false
MAC_OPS_MAX_SINGLE_FILE_BYTES=2147483648

print ""

# =============================================================================
# test_sip_check
# mac_ops_check_sip: 1 when SIP protected, otherwise 0
# =============================================================================
print "[TEST] test_sip_check"

# /System -> SIP protected (1)
mac_ops_check_sip "/System" 2>/dev/null
assert_exit_code "$?" "1" "check_sip /System returns 1 (SIP protected)"

# /usr/local/bin -> SIP exception (0)
mac_ops_check_sip "/usr/local/bin" 2>/dev/null
assert_exit_code "$?" "0" "check_sip /usr/local/bin returns 0 (SIP exception)"

# /tmp -> not SIP (0)
mac_ops_check_sip "/tmp" 2>/dev/null
assert_exit_code "$?" "0" "check_sip /tmp returns 0 (not SIP)"

# /usr/bin -> SIP protected (1)
mac_ops_check_sip "/usr/bin" 2>/dev/null
assert_exit_code "$?" "1" "check_sip /usr/bin returns 1 (SIP protected)"

# /bin -> SIP protected (1)
mac_ops_check_sip "/bin" 2>/dev/null
assert_exit_code "$?" "1" "check_sip /bin returns 1 (SIP protected)"

# /var/log -> SIP protected (1) (/var is SIP protected)
mac_ops_check_sip "/var/log" 2>/dev/null
assert_exit_code "$?" "1" "check_sip /var/log returns 1 (SIP protected)"

# /Applications -> not SIP (0)
mac_ops_check_sip "/Applications" 2>/dev/null
assert_exit_code "$?" "0" "check_sip /Applications returns 0 (not SIP)"

print ""

# =============================================================================
# Test cleanup
# =============================================================================
rm -rf "${TEST_TMPDIR}"

# --- Summary ---
print "========================================="
print "Test results: ${TESTS_PASSED}/${TESTS_TOTAL} passed, ${TESTS_FAILED} failed"
print "========================================="

if [[ ${TESTS_FAILED} -gt 0 ]]; then
    exit 1
fi
exit 0
