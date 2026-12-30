#!/data/data/com.termux/files/usr/bin/sh
# Use:  sh set_app_version.sh 33 1.2.11      (sirf jab wo build Play Store par LIVE ho)
# Token file:  ~/.kc_token  (wahi value jo GitHub Secret APP_VERSION_TOKEN mein hai)
[ $# -eq 2 ] || { echo "Use: sh set_app_version.sh <code> <version>"; exit 1; }
[ -s "$HOME/.kc_token" ] || { echo "~/.kc_token file nahi mili"; exit 1; }
printf 'header = "X-Update-Token: %s"\n' "$(tr -d '\r\n' < "$HOME/.kc_token")" |
  curl -sS -K - -X POST --data-urlencode "code=$1" --data-urlencode "version=$2" \
    https://khanewalconnect.store/api/customer/app-version/set/
echo
