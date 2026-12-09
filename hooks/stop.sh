#!/usr/bin/env bash
# Stop hook. While shepherd is in an active phase, block the turn from ending.
# Waiting phases (reviewer, CI, hosted review, the user, merge, done) let the
# turn end: a background command or the user wakes the session again.
#
# Blocks at most SHEPHERD_MAX_STOP_BLOCKS times in a row. Any `shepherd set`
# resets the counter, so a stuck loop ends instead of spinning.

source "$(dirname "${BASH_SOURCE[0]}")/../lib/state.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/fleet.sh"

command -v jq >/dev/null || exit 0
cli="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/shepherd.sh"

input=$(cat)
cwd=$(jq -r '.cwd // empty' <<<"$input")
[[ -n "$cwd" ]] && cd "$cwd" 2>/dev/null

if lead=$(fleet_lead_record "$(jq -r '.session_id // empty' <<<"$input")"); then
  phase=$(jq -r .lead.phase "$lead")
  slug=$(jq -r .slug "$lead")
  lead_cli="$cli fleet lead --fleet $slug"
  if shepherd_in_list "$phase" "$SHEPHERD_LEAD_ACTIVE_PHASES" \
    && (( $(jq -r '.lead.stop_blocks // 0' "$lead") < SHEPHERD_MAX_STOP_BLOCKS )); then
    if ! fleet_write "$lead" '.lead.stop_blocks = ((.lead.stop_blocks // 0) + 1)'; then
      jq -n --arg m "shepherd: the lead stopped in phase '$phase' because $lead is locked; resume it with /shepherd:lead" '{systemMessage: $m}'
      exit 0
    fi
    reason="shepherd lead phase is '$phase'; ending the turn is not allowed yet. If you need the user, run \`$lead_cli waiting_user\` and ask one question."
    jq -n --arg r "$reason" '{decision: "block", reason: $r}'
    exit 0
  fi
fi

shepherd_is_active || exit 0

phase=$(shepherd_get phase)
shepherd_in_list "$phase" "$SHEPHERD_ACTIVE_PHASES" || exit 0

blocks=$(shepherd_get stop_blocks)
(( ${blocks:-0} >= SHEPHERD_MAX_STOP_BLOCKS )) && exit 0
shepherd_state_apply '.stop_blocks = ((.stop_blocks // 0) + 1)'

reason="shepherd phase is '$phase'; ending the turn is not allowed yet. If you need the user, set phase=waiting_user and ask one question. If the work is complete, set phase=done."

jq -n --arg r "$reason" '{decision: "block", reason: $r}'
