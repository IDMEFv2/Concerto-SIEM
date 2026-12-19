#!/usr/bin/env bash
set -euo pipefail

# Ensure jq is installed before building or formatting JSON
if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required but was not found." >&2
  exit 1
fi

# Require a non-empty IP argument
if [[ $# -lt 1 || -z "$1" ]]; then
  echo "Usage: $0 <ip>" >&2
  exit 1
fi

URL=

# Build a safely escaped JSON payload from the IP argument
PAYLOAD=$(jq -n --arg ip "$1" --arg id "$2" '{
  ip: $ip,
  "idmefv2.id": $id,
  action: "analyze"
}')

# Send the POST request silently on stdout while surfacing curl errors on stderr
RESPONSE=$(curl --max-time 60 -sS -X POST "$URL" \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD")

# Print confirmation and pretty-printed JSON (falling back to raw output if invalid JSON)
printf "Request sent\n"
if ! printf '%s\n' "$RESPONSE" | jq .; then
  printf '%s\n' "$RESPONSE"
fi
