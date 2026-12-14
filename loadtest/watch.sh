#!/usr/bin/env bash
# Counts response codes once per second, e.g. during a rollout or a drill:
#   bash loadtest/watch.sh https://<ip-dashes>.sslip.io/api/items
# Ctrl-C prints the totals: "zero failed requests" = no non-2xx line.
URL=${1:?url}
declare -A n
trap 'echo; for k in "${!n[@]}"; do echo "$k: ${n[$k]}"; done; exit' INT
while true; do
  code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$URL")
  n[$code]=$(( ${n[$code]:-0} + 1 ))
  printf '%s %s\n' "$(date +%T)" "$code"
  sleep 1
done
