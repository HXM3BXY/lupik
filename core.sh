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
VPN=0; COUNTRY=""; CONNS=0; ALERT=""
NET=1; NET_FAILS=0                  # идёт ли интернет через выход (VPN); 2 неудачных проверки подряд = «нет»
PROBE_PID=""; PROBE_AT=0; CC_AT=0
HB_AT=0; EXT_TAG=""; EXT_SHOW="?"; PREV_ALERT=""     # только для журнала: ничего не меняют в работе
SIG_PREV=""; DIAG_PID=""; DIAG_AT=0; DIAG_PREV=""; DIAG_LOGAT=0   # тоже только для журнала
DIAG_FILE="/tmp/lupik-${APP_PID}.diag"
POKE_AT=0; NOCONN_AT=0
SNAP_FILE="/tmp/lupik-${APP_PID}.pk"; SNAP_INIT=0; ACT_AT=0     # «приставка на связи»: прибавляются ли пакеты по её соединениям
CC_CAND=""; CC_N=0; CC_TRIO=""; CC_LOGAT=0     # выбор страны выхода (только для надёжности флага)
VPN_NAME=""; VPN_NAME_AT=0                    # название VPN-провайдера
FLAP_T=""; FLAPS=0; FLAP_WARN=0               # смены адреса выхода за последние 10 минут (для предупреждения «адрес нестабилен»)
PROBE_FILE="/tmp/lupik-${APP_PID}.probe"
PROBE_EVERY="${LUPIK_PROBE_EVERY:-3}"   # как часто проверять интернет через VPN, секунд
CC_EVERY=60                             # как часто уточнять страну выхода, секунд
START=$(date +%s)
NOCONN_AT=$START

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; chmod 644 "$LOG" 2>/dev/null; }

# Сколько раз за последние 10 минут менялся внешний адрес выхода. Больше двух = адрес нестабилен
# (VPN раздаёт новые соединения с разных адресов, игровой сервер может выкинуть из боя).
flaps_count() {
  local now t keep="" n=0
  now=$(date +%s)
  for t in $FLAP_T; do
    if [ $((now - t)) -le 600 ]; then keep="$keep $t"; n=$((n + 1)); fi
  done
  FLAP_T="${keep# }"; FLAPS=$n
  if [ "$n" -gt 2 ] && [ "$FLAP_WARN" = 0 ]; then
    FLAP_WARN=1; log "ВНИМАНИЕ: адрес выхода нестабилен: $n смен за 10 минут (показываю предупреждение)"
  elif [ "$n" -le 2 ] && [ "$FLAP_WARN" = 1 ]; then
    FLAP_WARN=0; log "адрес выхода снова стабилен (смен за 10 минут: $n)"
  fi
}

# state: starting | running | error | stopped
write_status() {
  local state="$1" msg="$2" up vpn_json net_json
  up=$(( $(date +%s) - START ))
  flaps_count
  if [ "$VPN" = 1 ]; then vpn_json=true; else vpn_json=false; fi
  if [ "$NET" = 1 ]; then net_json=true; else net_json=false; fi
  printf '{"state":"%s","msg":"%s","alert":"%s","macIp":"%s","ps5Ip":"%s","mask":"%s","dns1":"%s","dns2":"%s","mtu":%s,"exitIf":"%s","vpn":%s,"net":%s,"country":"%s","vpnName":"%s","conns":%s,"flaps":%s,"uptime":%s,"ts":%s}\n' \
    "$state" "$msg" "$ALERT" "$MAC_IP" "$PS5_IP" "$MASK" "$PS5_DNS1" "$PS5_DNS2" "$PS5_MTU" "$EXIT_IF" "$vpn_json" "$net_json" "$COUNTRY" "$VPN_NAME" "$CONNS" "$FLAPS" "$up" "$(date +%s)" \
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

# Фоновая проверка: идёт ли интернет через выход (VPN) и какая там страна.
# Работает отдельным процессом, чтобы не тормозить основной цикл.
# Проверяем по адресам без имён (1.1.1.1, 8.8.8.8), чтобы сломанный DNS устройства не давал ложной тревоги.
probe_start() {
  [ -n "$PROBE_PID" ] && kill -0 "$PROBE_PID" 2>/dev/null && return
  local now want_cc=0
  now=$(date +%s)
  [ $((now - PROBE_AT)) -lt "$PROBE_EVERY" ] && return
  PROBE_AT=$now
  if [ -z "$COUNTRY" ] || [ "$COUNTRY" = "?" ] || [ $((now - CC_AT)) -ge "$CC_EVERY" ]; then
    want_cc=1; CC_AT=$now
  fi
  (
    ok=fail; ca=-; cb=-; cf=-; ipm=-; iph=-
    w="$PROBE_FILE.w"
    # три сайта спрашиваем одновременно; Cloudflare спрашиваем всегда (по нему же проверяем, что интернет есть)
    curl -s --max-time 3 https://1.1.1.1/cdn-cgi/trace > "$w.cf" 2>/dev/null &
    if [ "$want_cc" = 1 ]; then
      curl -s --max-time 4 https://ipinfo.io/country > "$w.a" 2>/dev/null &
      curl -s --max-time 4 https://ifconfig.co/country-iso > "$w.b" 2>/dev/null &
    fi
    wait
    if grep -q '^ip=' "$w.cf" 2>/dev/null; then
      ok=ok
    elif curl -s -o /dev/null --max-time 3 https://8.8.8.8/ \
       || curl -s -o /dev/null --max-time 3 http://captive.apple.com/hotspot-detect.html; then
      ok=ok
    fi
    if [ "$ok" = ok ] && [ "$want_cc" = 1 ]; then
      ca=$(head -c 8 "$w.a" 2>/dev/null | tr -d '[:space:]')
      cb=$(head -c 8 "$w.b" 2>/dev/null | tr -d '[:space:]')
      cf=$(awk -F= '/^loc=/{print $2; exit}' "$w.cf" 2>/dev/null | tr -d '[:space:]')
      for v in ca cb cf; do
        eval "x=\$$v"
        case "$x" in XX|T1) x=- ;; [[:upper:]][[:upper:]]) ;; *) x=- ;; esac
        eval "$v=\$x"
      done
      ip=$(awk -F= '/^ip=/{print $2; exit}' "$w.cf" 2>/dev/null | tr -d '[:space:]')
      case "$ip" in
        *[!0-9a-fA-F.:]*|"") ;;
        *.*.*.*) ipm="${ip%.*}.*"; iph=$(printf '%s' "$ip" | cksum | cut -d' ' -f1) ;;
        *) ipm="IPv6"; iph=$(printf '%s' "$ip" | cksum | cut -d' ' -f1) ;;
      esac
    fi
    rm -f "$w.a" "$w.b" "$w.cf"
    printf '%s %s %s %s %s %s\n' "$ok" "$ca" "$cb" "$cf" "$ipm" "$iph" > "$PROBE_FILE.tmp" && mv -f "$PROBE_FILE.tmp" "$PROBE_FILE"
  ) >/dev/null 2>&1 &
  PROBE_PID=$!
}

# Выбор страны выхода из ответов трёх сайтов. Базы адресов у сайтов расходятся (один может сказать «Финляндия»,
# другой «Испания» про один и тот же адрес), поэтому: берём то, с чем согласны минимум двое; если согласия нет —
# верим Cloudflare, потом ipinfo, потом ifconfig. Флаг меняется только после двух одинаковых ответов подряд
# (или сразу, если адрес выхода реально новый и двое из трёх согласны).
country_vote() {
  local a="$1" b="$2" c="$3" ipchg="$4" cand="" n=0 x now trio
  if [ "$a" != "-" ] && { [ "$a" = "$b" ] || [ "$a" = "$c" ]; }; then cand="$a"
  elif [ "$b" != "-" ] && [ "$b" = "$c" ]; then cand="$b"
  else
    for x in "$c" "$a" "$b"; do [ "$x" != "-" ] && { cand="$x"; break; }; done
  fi
  [ -z "$cand" ] && return
  for x in "$a" "$b" "$c"; do [ "$x" = "$cand" ] && n=$((n + 1)); done
  now=$(date +%s)
  trio="ipinfo=$a ifconfig=$b cloudflare=$c"
  if [ "$trio" != "$CC_TRIO" ] || [ $((now - CC_LOGAT)) -ge 600 ]; then
    CC_TRIO="$trio"; CC_LOGAT=$now
    log "страна выхода, ответы сайтов: $trio → выбрано $cand (согласны: $n из 3; до этого показана ${COUNTRY:-?})"
  fi
  if [ -z "$COUNTRY" ] || [ "$COUNTRY" = "?" ]; then COUNTRY="$cand"; CC_CAND=""; CC_N=0; return; fi
  if [ "$cand" = "$COUNTRY" ]; then CC_CAND=""; CC_N=0; return; fi
  if [ "$cand" = "$CC_CAND" ]; then CC_N=$((CC_N + 1)); else CC_CAND="$cand"; CC_N=1; fi
  if [ "$CC_N" -ge 2 ] || { [ "$n" -ge 2 ] && [ "$ipchg" = 1 ]; }; then
    log "страна выхода сменилась: $COUNTRY → $cand"
    COUNTRY="$cand"; CC_CAND=""; CC_N=0
  fi
}

probe_collect() {
  [ -f "$PROBE_FILE" ] || return
  local r ca cb cf ipm iph ipchg=0
  read -r r ca cb cf ipm iph < "$PROBE_FILE" 2>/dev/null
  rm -f "$PROBE_FILE"
  case "$r" in
    ok)
      NET_FAILS=0
      [ "$NET" = 0 ] && log "интернет через выход $EXIT_IF снова есть"
      NET=1 ;;
    fail)
      NET_FAILS=$((NET_FAILS + 1))
      if [ "$NET_FAILS" -ge 2 ] && [ "$NET" = 1 ]; then NET=0; log "через выход $EXIT_IF нет интернета"; fi ;;
  esac
  if [ -n "$iph" ] && [ "$iph" != "-" ]; then
    [ -n "$EXT_TAG" ] && [ "$iph" != "$EXT_TAG" ] && ipchg=1
  fi
  if [ "$ca" != "-" ] || [ "$cb" != "-" ] || [ "$cf" != "-" ]; then
    country_vote "${ca:--}" "${cb:--}" "${cf:--}" "$ipchg"
  elif [ -z "$COUNTRY" ] && [ "$r" = ok ]; then
    COUNTRY="?"
  fi
  # для журнала: если адрес выхода поменялся посреди боя, это видно по метке
  if [ -n "$iph" ] && [ "$iph" != "-" ]; then
    if [ "$ipchg" = 1 ]; then
      log "ВНИМАНИЕ: внешний адрес выхода сменился: $EXT_SHOW (метка $EXT_TAG) → $ipm (метка $iph), страна ${COUNTRY:-?}"
      FLAP_T="$FLAP_T $(date +%s)"; FLAP_T="${FLAP_T# }"
    fi
    EXT_TAG="$iph"; EXT_SHOW="$ipm"
  fi
}

# Название VPN-провайдера: по запущенным программам (список известных), потом по системным VPN-службам.
# Не опознали — «неизвестный провайдер». Обновляем раз в 10 секунд, только пока VPN включён.
detect_vpn_name() {
  local now names pair k v
  now=$(date +%s)
  [ $((now - VPN_NAME_AT)) -lt 10 ] && return
  VPN_NAME_AT=$now
  if [ "$VPN" != 1 ]; then VPN_NAME=""; return; fi
  names=$(ps -axco command 2>/dev/null | tr '[:upper:]' '[:lower:]')
  VPN_NAME=""
  for pair in sota:Sota easygo:EasyGo velvet:Velvet nordvpn:NordVPN expressvpn:ExpressVPN protonvpn:ProtonVPN \
              surfshark:Surfshark mullvad:Mullvad windscribe:Windscribe cyberghost:CyberGhost ipvanish:IPVanish \
              tunnelbear:TunnelBear hotspotshield:"Hotspot Shield" privateinternetaccess:PIA adguardvpn:"AdGuard VPN" \
              hiddify:Hiddify amnezia:AmneziaVPN outline:Outline wireguard:WireGuard openvpn:OpenVPN \
              tunnelblick:Tunnelblick shadowsocks:Shadowsocks v2ray:V2Ray xray:Xray clash:Clash psiphon:Psiphon \
              lantern:Lantern urbanvpn:"Urban VPN" hideme:hide.me; do
    k=${pair%%:*}; v=${pair#*:}
    if printf '%s\n' "$names" | grep -q "$k"; then VPN_NAME="$v"; break; fi
  done
  if [ -z "$VPN_NAME" ]; then
    v=$(scutil --nc list 2>/dev/null | awk '/\(Connected\)/ { if (match($0, /"[^"]+"/)) { print substr($0, RSTART+1, RLENGTH-2); exit } }')
    VPN_NAME=$(printf '%s' "$v" | LC_ALL=C tr -cd 'A-Za-z0-9 ._+-' | head -c 24 | sed 's/^ *//;s/ *$//')   # только простые знаки: чтобы файл статуса всегда оставался корректным
  fi
  [ -z "$VPN_NAME" ] && VPN_NAME="неизвестный провайдер"
}

# «Консоль на связи» = от неё сейчас идёт трафик. Раньше считали просто записи о её соединениях в pf, но они
# живут долго (TCP до суток) и остаются после выключения приставки. Поэтому смотрим, меняются ли у них
# счётчики пакетов (или появились новые соединения): если ничего не менялось больше двух минут, консоль не на связи.
# Пинги самого устройства (icmp) не считаем. Если счётчики прочитать не удалось, считаем по-старому.
# Результат кладёт в CONNS (без подоболочки: иначе не запомнится прошлое состояние).
ps5_conns() {
  local raw sum ns hv now chg
  now=$(date +%s)
  raw=$(pfctl -ss -v 2>/dev/null | awk -v ip="$PS5_IP" '
    index($0, ip) && $0 !~ / icmp6? / { key=$0; st++; if (match($0, /[0-9]+:[0-9]+ pkts/)) { print key; have++; want=0 } else want=1; next }
    want && /pkts/ { p=""; if (match($0, /[0-9]+:[0-9]+ pkts/)) { p=substr($0, RSTART, RLENGTH); have++ } print key "|" p; want=0 }
    END { print "#" st+0 " " have+0 }')
  sum=$(printf '%s\n' "$raw" | tail -n 1)
  sum=${sum#\#}
  set -- $sum
  ns=${1:-0}; hv=${2:-0}
  if [ "$ns" -eq 0 ] 2>/dev/null; then
    : > "$SNAP_FILE"; SNAP_INIT=1
    CONNS=0; return
  fi
  if [ "$hv" -eq 0 ] 2>/dev/null; then CONNS=$ns; return; fi
  printf '%s\n' "$raw" | grep -v '^#' > "$SNAP_FILE.new"
  if [ "$SNAP_INIT" = 1 ]; then
    chg=$(grep -c -v -x -F -f "$SNAP_FILE" "$SNAP_FILE.new" 2>/dev/null)
    [ "${chg:-0}" -gt 0 ] 2>/dev/null && ACT_AT=$now
  fi
  mv -f "$SNAP_FILE.new" "$SNAP_FILE"; SNAP_INIT=1
  if [ $((now - ACT_AT)) -le 120 ]; then CONNS=$ns; else CONNS=0; fi
}

# Журнал: любое важное изменение (выход, VPN, интернет, консоль) пишется сразу отдельной строкой,
# а обычный «пульс» — раз в 10 минут. Так журнал хранит события за много часов, а не за три.
sig_log() {
  local c=0 s
  [ "$CONNS" -gt 0 ] 2>/dev/null && c=1
  s="выход=$EXIT_IF vpn=$VPN интернет=$NET консоль=$c"
  if [ "$s" != "$SIG_PREV" ]; then
    [ -n "$SIG_PREV" ] && log "изменение: $SIG_PREV → $s"
    SIG_PREV="$s"
  fi
}

# Пока консоль не подключилась: каждые 5 секунд (первые 20 минут, потом реже) «будим» приставку.
# Сбрасываем у себя запись о ней и пингуем: устройство рассылает в сеть запрос с собственным адресом,
# и приставка обновляет у себя запись о шлюзе. Это лечит случай, когда она «не находится» минут десять,
# пока у неё не обновится устаревшая запись.
poke_ps5() {
  local now age gap
  now=$(date +%s)
  if [ "$CONNS" -gt 0 ] 2>/dev/null; then NOCONN_AT=$now; return; fi
  age=$((now - NOCONN_AT))
  if [ "$age" -lt 1200 ]; then gap=5; else gap=30; fi
  [ $((now - POKE_AT)) -lt "$gap" ] && return
  POKE_AT=$now
  ( arp -d "$PS5_IP" >/dev/null 2>&1; ping -c 1 -t 1 "$PS5_IP" >/dev/null 2>&1 ) >/dev/null 2>&1 &
}

# Пока консоль не подключилась: видна ли приставка в сети и доходят ли от неё пакеты до устройства.
# Отдельным фоновым процессом (около 5 секунд), основной цикл не задерживает.
diag_start() {
  [ "$CONNS" -gt 0 ] 2>/dev/null && return
  [ -n "$DIAG_PID" ] && kill -0 "$DIAG_PID" 2>/dev/null && return
  local now; now=$(date +%s)
  [ $((now - DIAG_AT)) -lt 30 ] && return
  DIAG_AT=$now
  (
    ping -c 1 -t 1 "$PS5_IP" >/dev/null 2>&1
    a=$(arp -n "$PS5_IP" 2>/dev/null)
    case "$a" in ""|*incomplete*|*"no entry"*) am=нет ;; *) am=да ;; esac
    n=0
    if command -v tcpdump >/dev/null 2>&1; then
      cap="$DIAG_FILE.cap"
      tcpdump -l -n -i "$WIFI_DEV" -c 30 src host "$PS5_IP" > "$cap" 2>/dev/null &
      tp=$!
      sleep 4
      kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null
      n=$(grep -c "$PS5_IP" "$cap" 2>/dev/null); n=${n:-0}
      rm -f "$cap"
    fi
    printf '%s %s\n' "$am" "$n" > "$DIAG_FILE.tmp" && mv -f "$DIAG_FILE.tmp" "$DIAG_FILE"
  ) >/dev/null 2>&1 &
  DIAG_PID=$!
}
diag_collect() {
  [ -f "$DIAG_FILE" ] || return
  local am n sig now
  read -r am n < "$DIAG_FILE" 2>/dev/null
  rm -f "$DIAG_FILE"
  now=$(date +%s)
  if [ "${n:-0}" -gt 0 ] 2>/dev/null; then sig="$am:есть"; else sig="$am:нет"; fi
  if [ "$sig" != "$DIAG_PREV" ] || [ $((now - DIAG_LOGAT)) -ge 600 ]; then
    DIAG_PREV="$sig"; DIAG_LOGAT=$now
    log "проверка приставки $PS5_IP: видна в сети (ARP)=$am; пакетов от неё за 4 с=${n:-0}; соединений через нас=$CONNS"
  fi
}

cleanup() {
  [ "$CLEANED" = 1 ] && return
  CLEANED=1
  trap - EXIT INT TERM
  [ -n "$PROBE_PID" ] && kill "$PROBE_PID" 2>/dev/null
  [ -n "$DIAG_PID" ] && kill "$DIAG_PID" 2>/dev/null
  rm -f "$PROBE_FILE" "$PROBE_FILE.tmp" "$DIAG_FILE" "$DIAG_FILE.tmp" "$DIAG_FILE.cap" "$SNAP_FILE" "$SNAP_FILE.new"
  if [ "$CHANGED" = 1 ]; then
    [ -n "$CAFF_PID" ] && kill "$CAFF_PID" 2>/dev/null
    pfctl -a "$ANCHOR" -F all >/dev/null 2>&1
    pfctl -a "$OLD_ANCHOR" -F all >/dev/null 2>&1
    sysctl -w net.inet.ip.forwarding="$PREV_FWD" >/dev/null 2>&1
    [ "$PREV_PF" = "off" ] && pfctl -d >/dev/null 2>&1
    log "ВЫКЛЮЧЕНО, настройки устройства возвращены"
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
[ -z "$MAC_IP" ] && fail "Устройство не подключено к Wi-Fi"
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
[ -z "$EXIT_IF" ] && fail "У устройства нет интернета"
set_vpn_flag

# что было до нас (чтобы вернуть)
if [ -n "$(anchor_rules)" ] || [ -n "$(pfctl -a "$OLD_ANCHOR" -s nat 2>/dev/null)" ]; then
  PREV_FWD=0; PREV_PF=off          # остатки прошлого запуска: «как было» = всё выключено
else
  PREV_FWD=$(sysctl -n net.inet.ip.forwarding 2>/dev/null); PREV_FWD=${PREV_FWD:-0}
  if pf_is_on; then PREV_PF=on; else PREV_PF=off; fi
fi
log "до запуска: forwarding=$PREV_FWD pf=$PREV_PF; Wi-Fi=$WIFI_DEV устройство=$MAC_IP/$MASK приставка=$PS5_IP выход=$EXIT_IF"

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
    ALERT="У устройства пропал Wi-Fi"
    if [ "$ALERT" != "$PREV_ALERT" ]; then log "ТРЕВОГА: $ALERT"; PREV_ALERT="$ALERT"; fi
    write_status running ""
    return
  fi

  if [ "$MAC_IP" != "$SHOWN_GW" ]; then
    ALERT="Адрес устройства сменился! Основной шлюз на консоли → ${MAC_IP}"
  else
    ALERT=""
  fi
  if [ "$ALERT" != "$PREV_ALERT" ]; then
    if [ -n "$ALERT" ]; then log "ТРЕВОГА: $ALERT"; else log "тревога снята"; fi
    PREV_ALERT="$ALERT"
  fi

  if [ "$(sysctl -n net.inet.ip.forwarding 2>/dev/null)" != "1" ]; then
    log "ВНИМАНИЕ: система сама выключила пересылку трафика, включаю обратно"
    sysctl -w net.inet.ip.forwarding=1 >/dev/null 2>&1
  fi
  if ! pf_is_on; then
    log "ВНИМАНИЕ: система сама выключила pf (сетевой фильтр), включаю обратно"
    pfctl -e >/dev/null 2>&1
  fi

  if [ -n "$new_exit" ] && { [ "$new_exit" != "$EXIT_IF" ] || ! anchor_rules | grep -q "$PS5_IP"; }; then
    log "выход сменился: $EXIT_IF → $new_exit"
    [ "$new_exit" != "$EXIT_IF" ] && { COUNTRY=""; CC_AT=0; NET_FAILS=0; }
    EXIT_IF="$new_exit"
    load_rules
  fi
  set_vpn_flag
  detect_vpn_name

  ps5_conns
  probe_collect
  probe_start
  sig_log
  poke_ps5
  diag_collect
  diag_start
  # раз в десять минут короткая запись «всё как есть»: по ней потом видно, что было вокруг сбоя
  local hb_now
  hb_now=$(date +%s)
  if [ $((hb_now - HB_AT)) -ge 600 ]; then
    HB_AT=$hb_now
    log "пульс: выход=$EXIT_IF vpn=$VPN интернет=$NET страна=${COUNTRY:-?} провайдер=${VPN_NAME:--} адрес=$EXT_SHOW соединений=$CONNS"
  fi
  write_status running ""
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
