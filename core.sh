#!/bin/bash
# =====================================================================
#  ЛУПИК — движок шлюза для PS5 (версия 1)
#
#  Запускается приложением ЛУПИК с правами администратора.
#  Аргумент: номер процесса (PID) приложения. Пока приложение живо и нет
#  файла остановки — шлюз работает. Статус каждые пару секунд пишется
#  в /tmp/lupik-<PID>.status.json, приложение его читает.
#  При остановке (или если приложение закрылось) всё возвращается как было.
# =====================================================================

APP_PID="$1"
case "$APP_PID" in ''|*[!0-9]*) echo "нужен номер процесса приложения"; exit 2 ;; esac
[ "$(id -u)" -eq 0 ] || { echo "нужны права администратора"; exit 2; }
export PATH="${LUPIK_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}"   # при запуске через sudo путь может быть другим

# ---------- Настройки ----------
PS5_LAST_OCTET="${LUPIK_PS5_OCTET:-201}"   # последняя цифра адреса приставки
PS5_MTU=1280
PS5_DNS1="8.8.8.8"
PS5_DNS2="1.1.1.1"
ANCHOR="com.apple/lupik"            # «ящик» с правилами внутри pf
OLD_ANCHOR="com.apple/crossout"     # от ручных запусков — тоже чистим
TICK="${LUPIK_TICK:-2}"             # как часто проверять сеть, секунд
STATUS="/tmp/lupik-${APP_PID}.status.json"
STOP="/tmp/lupik-${APP_PID}.stop"
LOG="/tmp/lupik.log"
LOCK="/tmp/lupik.lock"
# --------------------------------

trap '' HUP
trap 'exit 0' INT TERM

CHANGED=0; OWN_LOCK=0; CLEANED=0; FAILED=0
PREV_FWD=0; PREV_PF=off
CAFF_PID=""
MAC_IP=""; MASK=""; MASK_HEX=""; WIFI_DEV=""; EXIT_IF=""; PS5_IP=""; SHOWN_GW=""
VPN=0; COUNTRY=""; COUNTRY_TRIED=0; CONNS=0; ALERT=""
START=$(date +%s)

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; chmod 644 "$LOG" 2>/dev/null; }

# state: starting | running | error | stopped
write_status() {
  local state="$1" msg="$2" up vpn_json
  up=$(( $(date +%s) - START ))
  if [ "$VPN" = 1 ]; then vpn_json=true; else vpn_json=false; fi
  printf '{"state":"%s","msg":"%s","alert":"%s","macIp":"%s","ps5Ip":"%s","mask":"%s","dns1":"%s","dns2":"%s","mtu":%s,"exitIf":"%s","vpn":%s,"country":"%s","conns":%s,"uptime":%s,"ts":%s}\n' \
    "$state" "$msg" "$ALERT" "$MAC_IP" "$PS5_IP" "$MASK" "$PS5_DNS1" "$PS5_DNS2" "$PS5_MTU" "$EXIT_IF" "$vpn_json" "$COUNTRY" "$CONNS" "$up" "$(date +%s)" \
    > "$STATUS.tmp" 2>/dev/null && chmod 644 "$STATUS.tmp" && mv -f "$STATUS.tmp" "$STATUS"
}

fail() {
  FAILED=1
  log "ОШИБКА: $1"
  write_status error "$1"
  exit 1
}

hex2ip() {
  local m=$(( $1 ))
  printf '%d.%d.%d.%d' $(( (m>>24)&255 )) $(( (m>>16)&255 )) $(( (m>>8)&255 )) $(( m&255 ))
}
ip2int() {
  local a b c d
  IFS=. read -r a b c d <<< "$1"
  echo $(( (a<<24)|(b<<16)|(c<<8)|d ))
}
find_wifi_dev() {
  networksetup -listallhardwareports 2>/dev/null \
    | awk '/Hardware Port: (Wi-Fi|AirPort)/{getline; print $2; exit}'
}
read_net() {
  WIFI_DEV=$(find_wifi_dev); [ -z "$WIFI_DEV" ] && WIFI_DEV=en0
  local line
  line=$(ifconfig "$WIFI_DEV" 2>/dev/null | awk '/inet /{print $2, $4; exit}')
  MAC_IP=""; MASK_HEX=""
  if [ -n "$line" ]; then MAC_IP=${line%% *}; MASK_HEX=${line##* }; fi
}
get_exit_if() {
  local i
  i=$(route -n get 8.8.8.8 2>/dev/null | awk '/interface:/{print $2; exit}')
  [ -z "$i" ] && i=$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')
  echo "$i"
}
set_vpn_flag() { case "$EXIT_IF" in utun*|ipsec*|ppp*|tun*|tap*|wg*) VPN=1 ;; *) VPN=0 ;; esac; }

pf_is_on()     { pfctl -s info 2>/dev/null | grep -q "Status: Enabled"; }
anchor_rules() { pfctl -a "$ANCHOR" -s nat 2>/dev/null; }

load_rules() {
  local rules="nat on ${EXIT_IF} inet from ${PS5_IP} to any -> (${EXIT_IF})"
  if [ "$EXIT_IF" != "$WIFI_DEV" ]; then
    rules="${rules}"$'\n'"nat on ${WIFI_DEV} inet from ${PS5_IP} to any -> (${WIFI_DEV})"
  fi
  printf '%s\n' "$rules" | pfctl -a "$ANCHOR" -f - >> "$LOG" 2>&1
}

check_country() {
  local cc
  cc=$(curl -s --max-time 3 https://ipinfo.io/country 2>/dev/null | tr -d '[:space:]')
  if [ -n "$cc" ] && [ ${#cc} -le 3 ]; then COUNTRY="$cc"; else COUNTRY="?"; fi
  COUNTRY_TRIED=1
}

cleanup() {
  [ "$CLEANED" = 1 ] && return
  CLEANED=1
  trap - EXIT INT TERM
  if [ "$CHANGED" = 1 ]; then
    [ -n "$CAFF_PID" ] && kill "$CAFF_PID" 2>/dev/null
    pfctl -a "$ANCHOR" -F all >/dev/null 2>&1
    pfctl -a "$OLD_ANCHOR" -F all >/dev/null 2>&1
    sysctl -w net.inet.ip.forwarding="$PREV_FWD" >/dev/null 2>&1
    [ "$PREV_PF" = "off" ] && pfctl -d >/dev/null 2>&1
    log "ВЫКЛЮЧЕНО, настройки Мака возвращены"
  fi
  if [ "$FAILED" = 0 ]; then
    ALERT=""; CONNS=0
    write_status stopped ""
  fi
  if [ "$OWN_LOCK" = 1 ] && [ "$(cat "$LOCK" 2>/dev/null)" = "$$" ]; then rm -f "$LOCK"; fi
  rm -f "$STOP"
}
trap cleanup EXIT

# ---------------- запуск ----------------
write_status starting "Проверяю сеть"
log "=== запуск (приложение $APP_PID) ==="

if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK" 2>/dev/null)" 2>/dev/null; then
  fail "ЛУПИК уже запущен в другом окне"
fi
echo $$ > "$LOCK"; OWN_LOCK=1

read_net
[ -z "$MAC_IP" ] && fail "Мак не подключён к Wi-Fi"
case "$MASK_HEX" in 0x*) ;; *) fail "Не удалось определить сеть" ;; esac

PS5_IP="${MAC_IP%.*}.${PS5_LAST_OCTET}"
[ "$PS5_IP" = "$MAC_IP" ] && PS5_IP="${MAC_IP%.*}.$((PS5_LAST_OCTET + 1))"
MASK=$(hex2ip "$MASK_HEX")
MI=$(( MASK_HEX ))
if [ $(( $(ip2int "$PS5_IP") & MI )) -ne $(( $(ip2int "$MAC_IP") & MI )) ]; then
  fail "Нестандартная сеть (маска $MASK) — нужна доработка"
fi
SHOWN_GW="$MAC_IP"

EXIT_IF=$(get_exit_if)
[ -z "$EXIT_IF" ] && fail "У Мака нет интернета"
set_vpn_flag

# что было до нас (чтобы вернуть)
if [ -n "$(anchor_rules)" ] || [ -n "$(pfctl -a "$OLD_ANCHOR" -s nat 2>/dev/null)" ]; then
  PREV_FWD=0; PREV_PF=off          # остатки прошлого запуска: «как было» = всё выключено
else
  PREV_FWD=$(sysctl -n net.inet.ip.forwarding 2>/dev/null); PREV_FWD=${PREV_FWD:-0}
  if pf_is_on; then PREV_PF=on; else PREV_PF=off; fi
fi
log "до запуска: forwarding=$PREV_FWD pf=$PREV_PF; Wi-Fi=$WIFI_DEV мак=$MAC_IP/$MASK приставка=$PS5_IP выход=$EXIT_IF"

write_status starting "Включаю туннель"
CHANGED=1
pfctl -a "$OLD_ANCHOR" -F all >/dev/null 2>&1
sysctl -w net.inet.ip.forwarding=1 >/dev/null 2>&1
load_rules
pfctl -e >/dev/null 2>&1
caffeinate -i -s >/dev/null 2>&1 &
CAFF_PID=$!

[ "$(sysctl -n net.inet.ip.forwarding 2>/dev/null)" = "1" ] || fail "Не удалось включить пересылку трафика"
anchor_rules | grep -q "$PS5_IP" || fail "Не удалось загрузить правила (подробности: /tmp/lupik.log)"

log "включено: приставка $PS5_IP, шлюз $SHOWN_GW, выход $EXIT_IF"
write_status running ""

# ---------------- работа ----------------
tick() {
  local new_exit
  read_net
  new_exit=$(get_exit_if)

  if [ -z "$MAC_IP" ]; then
    MAC_IP="$SHOWN_GW"
    ALERT="У Мака пропал Wi-Fi"
    write_status running ""
    return
  fi

  if [ "$MAC_IP" != "$SHOWN_GW" ]; then
    ALERT="Адрес Мака сменился! Основной шлюз на консоли → ${MAC_IP}"
  else
    ALERT=""
  fi

  [ "$(sysctl -n net.inet.ip.forwarding 2>/dev/null)" != "1" ] && sysctl -w net.inet.ip.forwarding=1 >/dev/null 2>&1
  pf_is_on || pfctl -e >/dev/null 2>&1

  if [ -n "$new_exit" ] && { [ "$new_exit" != "$EXIT_IF" ] || ! anchor_rules | grep -q "$PS5_IP"; }; then
    log "выход сменился: $EXIT_IF → $new_exit"
    [ "$new_exit" != "$EXIT_IF" ] && { COUNTRY=""; COUNTRY_TRIED=0; }
    EXIT_IF="$new_exit"
    load_rules
  fi
  set_vpn_flag

  CONNS=$(pfctl -ss 2>/dev/null | grep -c "$PS5_IP")
  write_status running ""
  if [ "$COUNTRY_TRIED" = 0 ] && [ "$VPN" = 1 ]; then
    check_country
    write_status running ""
  fi
}

n=0
while :; do
  [ -e "$STOP" ] && { log "получена команда «стоп»"; break; }
  kill -0 "$APP_PID" 2>/dev/null || { log "приложение закрылось — выключаюсь"; break; }
  sleep 1
  n=$((n + 1))
  if [ "$n" -ge "$TICK" ]; then n=0; tick; fi
done

exit 0
