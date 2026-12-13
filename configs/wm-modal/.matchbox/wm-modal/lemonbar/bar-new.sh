#!/usr/bin/env bash

# ---------- config ----------
WEATHER_LOCATION="Canal%20Winchester%20Ohio"
MAX_TITLE=60
SEP="   "
COL_WARN="#ff5555"

WX_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/lemonbar"
WX_OK=900     # refetch interval when healthy (s)
WX_RETRY=60   # refetch interval when stale/missing (s)
WX_STALE=1800 # cache older than this = offline

# ---------- glyphs ----------
G_WINS=$''
G_BT_CONNECTED=$''
G_BT_IDLE=$""
G_WIFI_CONNECTED=$''
G_WIFI_AVAILABLE=$""
G_WIFI_DISCONNECTED=$""
G_VOLUME=$""
G_MUTED=$""
G_HEADPHONE=$""
G_SPEAKER=$""
G_BAT=$''
G_AC=$''
G_RAIN=$'󰖐'
G_SNOW=$""
G_CLOUD=$""
G_SUN=$""
G_DATE=$''
G_TIME=$""

mkdir -p "${WX_CACHE%/*}"

# ---------- state ----------
s_bt="" s_wifi="" s_bat="" s_output=""
last_wx_try=0

esc() {
  local t=${1:0:$MAX_TITLE}
  printf '%s' "${t//%/%%}"
}

window_count() {
  wmctrl -l 2>/dev/null | wc -l | tr -d ' '
}

window_title() {
  xdotool getactivewindow getwindowname 2>/dev/null | tr '\n' ' '
}

date_time() {
  date '+%a %b %d · %H:%M'
}

wifi_state() {
  local wifi state

  wifi=$(nmcli -t -f WIFI general 2>/dev/null) || {
    s_wifi="unavailable"
    return
  }

  [ "$wifi" = enabled ] || {
    s_wifi="off"
    return
  }

  state=$(nmcli -t -f TYPE,STATE device status 2>/dev/null |
    awk -F: '$1 == "wifi" { print $2; exit }')

  if [ "$state" = connected ]; then
    s_wifi="connected"
  elif nmcli -t -f SSID device wifi list 2>/dev/null |
    grep -q '[^[:space:]]'; then
    s_wifi="available"
  else
    s_wifi="disconnected"
  fi
}

bluetooth_state() {
  local powered

  powered=$(bluetoothctl show 2>/dev/null |
    awk '/Powered:/ { print $2; exit }')

  if [ "$powered" != yes ]; then
    s_bt="off"
  elif bluetoothctl devices Connected 2>/dev/null |
    grep -q '^Device '; then
    s_bt="connected"
  else
    s_bt="on-idle"
  fi
}

audio_output() {
  local sink port

  sink=$(pactl get-default-sink 2>/dev/null) || {
    printf 'unknown'
    return
  }

  port=$(pactl list sinks 2>/dev/null |
    awk -v sink="$sink" '
            $1 == "Name:" { in_sink = ($2 == sink) }
            in_sink && $1 == "Active" && $2 == "Port:" {
                print $3
                exit
            }')

  case "$sink $port" in
    *bluez* | *bluetooth*) printf 'bluetooth' ;;
    *headphone* | *headset*) printf 'headphones' ;;
    *) printf 'speakers' ;;
  esac
}

volume() {
  if command -v wpctl >/dev/null 2>&1; then
    wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null |
      awk '{
                if ($3 == "[MUTED]") print "muted"
                else printf "%d%%", ($2 * 100 + 0.5)
            }'
  elif command -v pactl >/dev/null 2>&1; then
    pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null |
      sed -n 's/.*\/ *\([0-9][0-9]*%\).*/\1/p' | head -n 1
  else
    printf 'unavailable'
  fi
}

power_status() {
  local battery info pct remaining on_battery

  battery=$(upower -e 2>/dev/null | grep -m1 '/battery_' || true)
  [ -n "$battery" ] || {
    printf 'unavailable'
    return
  }

  info=$(upower -i "$battery" 2>/dev/null)
  pct=$(printf '%s\n' "$info" |
    awk -F': *' '/percentage:/ { print $2; exit }')
  remaining=$(printf '%s\n' "$info" |
    awk -F': *' '/time to empty:/ { print $2; exit }')
  power_state=$(upower -i "$(upower -e | grep battery_)" | grep -i "state" 2>/dev/null |
    awk -F': *' '/state:/ { print $2; exit }')

  if [ "$power_state" != "charging" ]; then
    s_bat='battery %s' "${pct:-?}"
    [ -n "$remaining" ] && printf ' · %s' "$remaining"
  else
    s_bat='AC %s' "${pct:-?}"
  fi
}

weather() {
  [ -n "${WEATHER_LOCATION:-}" ] || {
    printf 'unavailable'
    return
  }

  curl -fsS --max-time 5 --get \
    --data-urlencode 'format=%C %t' \
    "https://wttr.in/${WEATHER_LOCATION}" 2>/dev/null ||
    printf 'unavailable'
}

debug() {
  echo "Weather: "
  echo ""
  echo "Power: "
  echo ""
  echo "Audio Output: "
  echo ""
  echo "Volume: "
  echo ""
  echo "Wifi State: "
  echo ""
  echo "Bluetooth State: "
  echo ""
  echo "Date Time: "
  echo ""
  echo "Window Title: "
  echo ""
  echo "Window Count: "
}

# ---------- weather (background, cache-only reads) ----------
weather_fetch() {
  local url t
  url="https://api.open-meteo.com/v1/forecast?latitude=$LAT&longitude=$LON&current=temperature_2m&temperature_unit=fahrenheit"
  t=$(curl -fs --max-time 10 "$url" | grep -o '"temperature_2m":[-0-9.]\+' | tail -1 | cut -d: -f2)
  [[ -n $t ]] && printf '%.0f' "$t" >"$WX_CACHE"
}

weather_tick() {
  local now age interval
  printf -v now '%(%s)T' -1
  if [[ -r $WX_CACHE ]]; then
    age=$((now - $(stat -c %Y "$WX_CACHE")))
    interval=$WX_OK
  else
    age=999999
    interval=$WX_RETRY
  fi
  ((age > WX_STALE)) && interval=$WX_RETRY
  if ((now - last_wx_try >= interval)); then
    last_wx_try=$now
    weather_fetch &
  fi
  # report
  s_temp=""
  [[ -r $WX_CACHE ]] && ((age < WX_STALE)) && s_temp="$G_TEMP $(<"$WX_CACHE")°F"
}

# ---------- assemble ----------
join() { # join non-empty args with $SEP
  local out="" s
  for s in "$@"; do [[ -n $s ]] && out+="${out:+$SEP}$s"; done
  printf '%s' "$out"
}

render() {
  local wins title left center right clock date_s
  wins=$(window_count)
  title=$(window_title)
  left=""
  ((${wins:-0} >= 2)) && left="$G_WINS "
  left+=$(esc "$title")

  #printf -v center i'%(%A %I:%M %p)T' -1
  #printf -v date_s '%(%m/%d/%Y)T' -1

  center=date_time
  s_vol=volume

  right=$(join "$s_bt" "$s_wifi" \
    "$s_output" "$s_vol" \
    "$s_temp")

  printf '%%{l} %s%%{c}%s%%{r}%s \n' "$left" "$center" "$right"
}

# ---------- main ----------
sleep 1
tick=0
while :; do
  ((tick % 10 == 0)) && {
    bluetooth_state
    wifi_state
    #power_status
  }
  volume
  audio_output
  weather_tick
  render
  ((tick++))
  sleep 1
done
