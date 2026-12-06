#!/usr/bin/env bash
# Why Claude did not finish, when its step failed: claude-code-action logs a
# run's result without its reason, so this reads the run's record (the
# execution file) for what the API answered and what the run was, and says
# it in the log, as an annotation and on the job's summary. Nothing Claude
# wrote is shown: the result's text only when the run errored, which is the
# error itself.
set -uo pipefail

DIR=${DIR:-${RUNNER_TEMP:-/tmp}}
out="$DIR/claude.md"
rm -f "$out"
file=${EXECUTION:-}
[ -s "$file" ] || file="${RUNNER_TEMP:-/tmp}/claude-execution-output.json"

# One line: no newline, backtick or pipe, at most $2 characters.
flat() { tr '\r\n`|' '    ' <<< "$1" | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//' | cut -c "1-${2:-300}"; }

if ! jq -e 'type == "array"' "$file" > /dev/null 2>&1; then
  reason="Claude Code did not start: the Claude step's log says why (the permission check, the install, or the step itself)"
  facts=""
else
  facts=$(jq -r '
    (map(select(.type == "system" and .subtype == "init")) | last // {}) as $init
    | (map(select(.type == "result")) | last // {}) as $r
    | (map(select(.type == "assistant" and .error != null)) | last | .error // "") as $error
    | [
        ["API status", (if $r.api_error_status then "\($r.api_error_status) \($r.api_error_type // "")" else "" end)],
        ["Error", $error],
        ["Ended", ($r.terminal_reason // (if $r.is_error == true and $r.subtype == "success" then "error" else $r.subtype end) // "")],
        ["Errors", (($r.errors // []) | join("; "))],
        ["Model", ($init.model // "")],
        ["Claude Code", ($init.claude_code_version // "")],
        ["Credential", ($init.apiKeySource // "")],
        ["MCP servers", (($init.mcp_servers // []) | map("\(.name): \(.status)") | join(", "))],
        ["Turns", ($r.num_turns // "" | tostring)],
        ["Duration", (if $r.duration_ms then "\($r.duration_ms) ms" + (if $r.duration_api_ms != null then ", \($r.duration_api_ms) ms in the API" else "" end) else "" end)],
        ["Cost", (if $r.total_cost_usd != null then "$\($r.total_cost_usd)" else "" end)],
        ["Permission denials", (($r.permission_denials // []) | length | if . > 0 then tostring else "" end)]
      ]
    | map(select(.[1] != "")) | .[] | "\(.[0])\t\(.[1])"' "$file" 2> /dev/null)
  message=$(jq -r 'map(select(.type == "result")) | last // {} | select(.is_error == true) | .result // empty' "$file" 2> /dev/null)
  status=$(jq -r 'map(select(.type == "result")) | last // {} | .api_error_status // empty' "$file" 2> /dev/null)
  if ! jq -e 'any(.type == "result")' "$file" > /dev/null 2>&1; then
    reason="Claude Code started but ended with no result"
  elif [ -n "$status" ]; then
    reason="the Claude API refused the request (HTTP $status): $(flat "${message:-no message}")"
  elif [ -n "$message" ]; then
    reason="Claude stopped: $(flat "$message")"
  elif jq -e 'map(select(.type == "result")) | last | .subtype == "success"' "$file" > /dev/null 2>&1; then
    reason="Claude finished without the structured answer the review asks for"
  else
    reason="Claude stopped: $(flat "$(jq -r 'map(select(.type == "result")) | last | [.subtype, (.errors // [] | join("; "))] | map(select(. != "")) | join(": ")' "$file")")"
  fi
fi

# The log: the annotation, then each fact, with workflow commands off, since
# the API's words are printed.
escape() { local s=${1//'%'/%25}; s=${s//$'\r'/%0D}; echo "${s//$'\n'/%0A}"; }
echo "::warning title=Claude did not finish::$(escape "$reason")"
token="bitbison-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
echo "::stop-commands::$token"
echo "bitbison: $reason"
[ -n "$facts" ] && while IFS=$'\t' read -r k v; do printf '  %-19s %s\n' "$k:" "$v"; done <<< "$facts"
echo "::$token::"

# The summary: the same, as a table.
{
  printf '%s\n\n' "**Claude did not finish.** ${reason^}."
  if [ -n "$facts" ]; then
    echo "| | |"
    echo "|---|---|"
    while IFS=$'\t' read -r k v; do printf '| %s | `%s` |\n' "$k" "$(flat "$v")"; done <<< "$facts"
    echo
  fi
} > "$out"
{
  echo "reason=$(flat "$reason" 500)"
  echo "details=$out"
} >> "$GITHUB_OUTPUT"
