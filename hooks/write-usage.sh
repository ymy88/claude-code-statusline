#!/bin/bash
# Writes ~/.claude/usage/<session id>.json from a hook, for hosts that never run the status line
# (Agent SDK hosts such as T3 Code). Same format as statusline.sh writes.
#   context%    -> last assistant usage in the transcript / context window
#   rate_limits -> GET api.anthropic.com/api/oauth/usage (undocumented; what /usage shows)
input=$(cat)
SID=$(echo "$input" | jq -r '.session_id // empty')
TRANSCRIPT=$(echo "$input" | jq -r '.transcript_path // empty')
[ -n "$SID" ] || exit 0
CONFIG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
OUT="$CONFIG/usage/$SID.json"

# Skip if the file is under 60s old: the status line keeps it fresh in the terminal, and this limits API calls.
[ -f "$OUT" ] && [ $(( $(date +%s) - $(stat -f %m "$OUT" 2>/dev/null || stat -c %Y "$OUT") )) -lt 60 ] && exit 0

# ponytail: window is 1M only when settings.json model has [1m]; read the real window if the hook input ever carries it.
WINDOW=200000
jq -r '.model // ""' "$CONFIG/settings.json" 2>/dev/null | grep -q '\[1m\]' && WINDOW=1000000
CTX=null
if [ -f "$TRANSCRIPT" ]; then
  CTX=$(tail -n 200 "$TRANSCRIPT" | jq -Rn --argjson w "$WINDOW" '
    [inputs | fromjson? | select(.type == "assistant" and .message.model != "<synthetic>") | .message.usage] | last
    | if . then ((.input_tokens + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)) * 100 / $w | floor) else null end')
fi

# Plan quota: subscription login only.
RL=null
case "$(echo "$CLAUDE_CODE_USE_VERTEX$CLAUDE_CODE_USE_BEDROCK$ANTHROPIC_BASE_URL" | tr -d 0)" in
  "")
    CRED=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null || cat "$CONFIG/.credentials.json" 2>/dev/null)
    TOKEN=$(echo "$CRED" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
    if [ -n "$TOKEN" ]; then
      RL=$(curl -sf -m 10 https://api.anthropic.com/api/oauth/usage \
        -H "Authorization: Bearer $TOKEN" -H "anthropic-beta: oauth-2025-04-20" | jq '
        def lim: if . then {used_percentage: (.utilization | floor),
          resets_at: (.resets_at | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdate)} else null end;
        {five_hour: (.five_hour | lim), seven_day: (.seven_day | lim)}') || RL=null
    fi ;;
esac

mkdir -p "$CONFIG/usage" &&
  jq -n --argjson c "${CTX:-null}" --argjson r "${RL:-null}" \
    '{updated_at: (now | floor), context_used_percentage: $c, rate_limits: $r}' > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"
