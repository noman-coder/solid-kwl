#!/usr/bin/env bash
# Workflow ka result ntfy par bhejta hai (pass ho ya fail). Notification fail ho to workflow fail nahi hota.
#   notify.sh <naam> <success|failure|cancelled>
# Secret NTFY_TOPIC (repo public hai, is liye topic code mein na likhein).
set -u
name="${1:-App}"; status="${2:-failure}"
if [ -z "${NTFY_TOPIC:-}" ]; then echo "::warning::GitHub Secret NTFY_TOPIC nahi mila, notification nahi bheji."; exit 0; fi

run_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
case "$status" in
  success)   title="$name complete"; tags="white_check_mark"; priority=default
             url="${RELEASE_URL:-$run_url}"
             if [ -n "${APK_NAME:-}" ]; then msg="$APK_NAME tayyar hai. Download: $url"; else msg="Kaam mukammal ho gaya. Log: $url"; fi
             if [ -n "${AAB_URL:-}" ]; then msg="$msg"$'\n\n'"$AAB_NAME (Play Store). Download: $AAB_URL"; fi ;;
  cancelled) title="$name cancel"; tags="warning"; priority=default
             url="$run_url"; msg="Cancel ya time out hua. Log: $url" ;;
  *)         title="$name FAIL"; tags="x"; priority=high
             url="$run_url"; msg="Fail hua. Log: $url" ;;
esac

curl -fsS --max-time 20 --retry 3 -o /dev/null \
  -H "Title: $title" -H "Tags: $tags" -H "Priority: $priority" -H "Click: $url" \
  -d "$msg" "https://ntfy.sh/$NTFY_TOPIC" || echo "::warning::ntfy notification nahi gayi."
exit 0
