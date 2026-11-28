# =============================================================================
# mac-ops: JSON line helpers and ISO 8601 times
# Escaping and extraction for the line-based JSON files mac-ops writes (the
# trash index, run manifests), and UTC ISO 8601 <-> epoch conversion.
# No subshells in the JSON helpers: the trash index is parsed while holding
# the index lock. Sourced by lib/core/trash.zsh and lib/core/run.zsh.
# =============================================================================

# -----------------------------------------------------------------------------
# Escape a string for safe JSON embedding (result in REPLY, no subshell)
# Handles backslashes and double quotes
# -----------------------------------------------------------------------------
_mac_ops_json_escape() {
  local str="${1}"
  str="${str//\\/\\\\}"
  str="${str//\"/\\\"}"
  REPLY="${str}"
  return 0
}

# -----------------------------------------------------------------------------
# Escape a string for JSON including control characters (newline, tab, ...),
# so the result is always one valid line. Result in REPLY.
# Used for the run manifest and the trash index (both are line-based).
# -----------------------------------------------------------------------------
_mac_ops_json_escape_line() {
  _mac_ops_json_escape "${1}"
  local str="${REPLY}"
  str="${str//$'\n'/\\n}"
  str="${str//$'\r'/\\r}"
  str="${str//$'\t'/\\t}"
  if [[ "${str}" == *[[:cntrl:]]* ]]; then
    local out="" c u i
    for (( i = 1; i <= ${#str}; i++ )); do
      c="${str[i]}"
      if [[ "${c}" == [[:cntrl:]] ]]; then
        printf -v u '\\u%04x' "'${c}"
        out+="${u}"
      else
        out+="${c}"
      fi
    done
    str="${out}"
  fi
  REPLY="${str}"
  return 0
}

# -----------------------------------------------------------------------------
# Extract a JSON string value from a line like:  "key": "value",
# Result in REPLY (no subshell: the index is parsed while holding the lock,
# and a fork per field made large indexes take longer than the lock timeout)
# -----------------------------------------------------------------------------
_mac_ops_json_extract_string() {
  local line="${1}"
  local -a match mbegin mend
  REPLY=""
  # shellcheck disable=SC2076
  if [[ "${line}" =~ ':[[:space:]]*"(.*)"' ]]; then
    local val="${match[1]}"
    # Unescape in one pass (\\n stays backslash + n): \\ \" \/ \n \r \t \uXXXX
    if [[ "${val}" == *\\* ]]; then
      local out="" c h
      local -i i n=${#val}
      for (( i = 1; i <= n; i++ )); do
        c="${val[i]}"
        if [[ "${c}" == "\\" && i -lt n ]]; then
          i+=1
          c="${val[i]}"
          case "${c}" in
            n) out+=$'\n' ;;
            r) out+=$'\r' ;;
            t) out+=$'\t' ;;
            u)
              h="${val[i+1,i+4]}"
              if [[ "${h}" =~ ^[0-9a-fA-F]{4}$ ]]; then
                printf -v c "\\u${h}"
                out+="${c}"
                i+=4
              else
                out+="\\u"
              fi
              ;;
            *) out+="${c}" ;;
          esac
        else
          out+="${c}"
        fi
      done
      val="${out}"
    fi
    REPLY="${val}"
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Extract a JSON number value from a line like:  "key": 12345,
# Result in REPLY
# -----------------------------------------------------------------------------
_mac_ops_json_extract_number() {
  local line="${1}"
  local -a match mbegin mend
  REPLY=""
  # shellcheck disable=SC2076
  if [[ "${line}" =~ ':[[:space:]]*([0-9]+)' ]]; then
    REPLY="${match[1]}"
  fi
  return 0
}

# -----------------------------------------------------------------------------
# ISO 8601 (UTC) <-> epoch. Result in REPLY (empty when it cannot be parsed).
# -----------------------------------------------------------------------------
_mac_ops_iso_to_epoch() {
  REPLY=$(date -u -jf '%Y-%m-%dT%H:%M:%SZ' "${1}" '+%s' 2>/dev/null) || REPLY=""
  [[ "${REPLY}" =~ ^[0-9]+$ ]] || REPLY=""
  return 0
}

_mac_ops_epoch_to_iso() {
  REPLY=$(date -u -r "${1}" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null) || REPLY=""
  return 0
}
