# Delivery PIN commands (Termux). Token file: ~/.kc_pin_token (wahi value jo GitHub Secret DELIVERY_PIN_TOKEN mein hai)
_kc_pin() {
  if [ ! -s "$HOME/.kc_pin_token" ]; then echo "~/.kc_pin_token file nahi mili"; return 1; fi
  # token stdin se jata hai, is liye process list ya history mein nazar nahi aata
  printf 'header = "X-Pin-Token: %s"\n' "$(tr -d '\r\n' < "$HOME/.kc_pin_token")" |
    curl -sS --max-time 30 -K - "$@" https://khanewalconnect.store/api/system/delivery-pin/
  echo
}
pin_enable()  { _kc_pin -X POST --data state=on; }
pin_disable() { _kc_pin -X POST --data state=off; }
pin_status()  { _kc_pin; }
