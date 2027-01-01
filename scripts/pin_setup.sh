# Ek dafa chalayein:  bash scripts/pin_setup.sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
cp "$here/pin_commands.sh" "$HOME/.kc_pin.sh"
if [ ! -s "$HOME/.kc_pin_token" ]; then
  (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$HOME/.kc_pin_token")
  echo "Naya token ban gaya."
fi
chmod 600 "$HOME/.kc_pin_token"
line='[ -f "$HOME/.kc_pin.sh" ] && . "$HOME/.kc_pin.sh"'
grep -qxF "$line" "$HOME/.bashrc" 2>/dev/null || printf '\n%s\n' "$line" >> "$HOME/.bashrc"
echo "Ho gaya. Ab:  source ~/.bashrc"
echo "Token dekhne ke liye:  cat ~/.kc_pin_token   (GitHub Secret DELIVERY_PIN_TOKEN mein dalein, kisi ko na bhejein)"
