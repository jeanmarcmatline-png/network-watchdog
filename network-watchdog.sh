#!/bin/bash
export LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONIOENCODING=utf-8
# =============================================================================
# network-watchdog.sh — Surveillance internet + Tailscale/DNS + température
#
# Vérifie toutes les 10 minutes (via cron) :
#   1. Connectivité internet (ping 8.8.8.8)
#   2. Démon tailscaled (BackendState == Running)
#   3. DNS MagicDNS (requête UDP directe vers 100.100.100.100)
#   4. Température CPU (alerte si > TEMP_ALERT_C)
#   5. Throttling actif (sous-tension ou surchauffe temps réel)
# En cas de problème Tailscale : redémarre tailscaled et reverifie.
# =============================================================================

set -euo pipefail

PING_TARGET="8.8.8.8"
PING_COUNT=3
PING_TIMEOUT=5
ETH_IFACE="eth0"
TAILSCALE_DNS="100.100.100.100"
# Nom de machine Tailscale connue à résoudre pour tester le DNS
TS_TEST_HOST="raspberrypi"

TEMP_ALERT_C=82
TEMP_ALERT_DURATION_SECS=$(( 20 * 60 ))
LOG_FILE="$HOME/watchdog/watchdog.log"
STATE_INTERNET="$HOME/watchdog/.down_internet.flag"
STATE_TAILSCALE="$HOME/watchdog/.down_tailscale.flag"
STATE_TEMP="$HOME/watchdog/.high_temp.flag"
STATE_TEMP_ALERTED="$HOME/watchdog/.high_temp_alerted.flag"
MAIL_SCRIPT="$HOME/watchdog/network-watchdog-mail.py"
HOSTNAME_SHORT="$(hostname -s)"

# -----------------------------------------------------------------------------

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"; }

send_email() {
    local subject="$1" body="$2"
    if python3 "$MAIL_SCRIPT" "$subject" "$body" > /dev/null 2>> "$LOG_FILE"; then
        log "Email envoyé : $subject"
    else
        log "AVERTISSEMENT : échec envoi email (réseau peut-être encore instable)"
    fi
}

seconds_since() {
    local then
    then=$(date -d "$1" +%s 2>/dev/null || echo 0)
    echo $(( $(date +%s) - then ))
}

format_duration() {
    local secs="$1"
    local h=$(( secs / 3600 )) m=$(( (secs % 3600) / 60 )) s=$(( secs % 60 ))
    (( h > 0 )) && echo "${h}h ${m}min" || (( m > 0 )) && echo "${m}min ${s}s" || echo "${s}s"
}

get_temp_c() {
    local raw
    raw=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo 0)
    echo $(( raw / 1000 ))
}

get_throttled_mask() {
    vcgencmd get_throttled 2>/dev/null | grep -oP '0x[0-9a-fA-F]+' || echo "0x0"
}

check_internet() {
    ping -I "$ETH_IFACE" -c "$PING_COUNT" -W "$PING_TIMEOUT" "$PING_TARGET" > /dev/null 2>&1
}

# Vérifie l'état du démon Tailscale via tailscale status --json
check_tailscale_daemon() {
    local state
    state=$(tailscale status --json 2>/dev/null \
        | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('BackendState',''))" \
        2>/dev/null || echo "")
    [ "$state" = "Running" ]
}

restart_tailscale() {
    log "Redémarrage tailscaled..."
    sudo systemctl restart tailscaled
    sleep 10
}

# Durée de panne + suppression du flag + email de rétablissement
handle_recovery() {
    local state_file="$1" label="$2" subject_prefix="$3"
    local down_since duration_s duration_fmt up_at
    down_since=$(cat "$state_file")
    duration_s=$(seconds_since "$down_since")
    duration_fmt=$(format_duration "$duration_s")
    up_at=$(date '+%Y-%m-%d %H:%M:%S')
    log "$label RESTAURÉ — durée panne : $duration_fmt (depuis $down_since)"
    rm -f "$state_file"
    send_email \
        "[Watchdog $HOSTNAME_SHORT] $subject_prefix restauré" \
        "Hôte         : $HOSTNAME_SHORT
$label restauré à   : $up_at
Panne depuis : $down_since
Durée totale : $duration_fmt

-- Network Watchdog"
}

# -----------------------------------------------------------------------------

main() {
    mkdir -p "$(dirname "$LOG_FILE")"

    # --- 1. Vérification internet ---
    if check_internet; then
        if [ -f "$STATE_INTERNET" ]; then
            handle_recovery "$STATE_INTERNET" "INTERNET" "Connexion internet"
        fi
    else
        local now; now=$(date '+%Y-%m-%d %H:%M:%S')
        if [ ! -f "$STATE_INTERNET" ]; then
            echo "$now" > "$STATE_INTERNET"
            log "PANNE INTERNET DÉTECTÉE — ping $PING_TARGET échoué ($ETH_IFACE)"
            send_email \
                "[Watchdog $HOSTNAME_SHORT] Panne internet détectée" \
                "Hôte : $HOSTNAME_SHORT
Interface : $ETH_IFACE
Panne détectée à : $now
Ping $PING_TARGET échoué.

-- Network Watchdog"
        else
            log "Internet toujours DOWN (panne depuis $(cat "$STATE_INTERNET"))"
        fi
    fi

    # --- 2. Vérification Tailscale démon ---
    local ts_daemon_ok=true
    if ! check_tailscale_daemon; then
        ts_daemon_ok=false
        local now; now=$(date '+%Y-%m-%d %H:%M:%S')
        if [ ! -f "$STATE_TAILSCALE" ]; then
            echo "$now" > "$STATE_TAILSCALE"
            log "PANNE TAILSCALE DÉTECTÉE — démon non Running ($now)"
        else
            log "Tailscale toujours DOWN — tentative de redémarrage"
        fi
        restart_tailscale
        if check_tailscale_daemon; then
            ts_daemon_ok=true
            handle_recovery "$STATE_TAILSCALE" "TAILSCALE" "Tailscale"
        else
            log "Tailscale TOUJOURS DOWN après redémarrage"
            send_email \
                "[Watchdog $HOSTNAME_SHORT] Tailscale ne répond pas" \
                "Hôte : $HOSTNAME_SHORT
tailscaled redémarré mais BackendState != Running.
Vérification manuelle requise.

-- Network Watchdog"
        fi
    else
        if [ -f "$STATE_TAILSCALE" ]; then
            handle_recovery "$STATE_TAILSCALE" "TAILSCALE" "Tailscale"
        fi
    fi

    # --- 3. Vérification température CPU ---
    local temp_c
    temp_c=$(get_temp_c)
    if (( temp_c >= TEMP_ALERT_C )); then
        if [ ! -f "$STATE_TEMP" ]; then
            echo "$(date '+%Y-%m-%d %H:%M:%S')" > "$STATE_TEMP"
            log "Température élevée : ${temp_c}°C — surveillance démarrée (seuil : ${TEMP_ALERT_C}°C)"
        else
            local elapsed high_since
            high_since=$(cat "$STATE_TEMP")
            elapsed=$(seconds_since "$high_since")
            if (( elapsed >= TEMP_ALERT_DURATION_SECS )) && [ ! -f "$STATE_TEMP_ALERTED" ]; then
                touch "$STATE_TEMP_ALERTED"
                log "SURCHAUFFE CONFIRMÉE ($(format_duration $elapsed)) — température : ${temp_c}°C"
                send_email \
                    "[Watchdog $HOSTNAME_SHORT] Surchauffe CPU détectée" \
                    "Hôte        : $HOSTNAME_SHORT
Température : ${temp_c}°C (seuil : ${TEMP_ALERT_C}°C)
Surchauffe depuis : $high_since (durée : $(format_duration $elapsed))

Vérifiez le ventilateur et la ventilation du boîtier.
-- Network Watchdog"
            else
                log "Température élevée : ${temp_c}°C (depuis $high_since, $(format_duration $elapsed))"
            fi
        fi
    else
        if [ -f "$STATE_TEMP" ]; then
            local high_since duration_fmt
            high_since=$(cat "$STATE_TEMP")
            duration_fmt=$(format_duration $(seconds_since "$high_since"))
            if [ -f "$STATE_TEMP_ALERTED" ]; then
                rm -f "$STATE_TEMP" "$STATE_TEMP_ALERTED"
                log "Température normalisée : ${temp_c}°C (durée : $duration_fmt depuis $high_since)"
                send_email \
                    "[Watchdog $HOSTNAME_SHORT] Température normalisée" \
                    "Hôte        : $HOSTNAME_SHORT
Température : ${temp_c}°C
Durée alerte : $duration_fmt (depuis $high_since)

-- Network Watchdog"
            else
                rm -f "$STATE_TEMP"
                log "Spike température résorbé : ${temp_c}°C (durée : $duration_fmt) — pas d'alerte envoyée"
            fi
        else
            log "Température OK : ${temp_c}°C"
        fi
    fi

    # --- 3b. Vérification throttling actif ---
    local throttled_hex throttled_val current_bits
    throttled_hex=$(get_throttled_mask)
    throttled_val=$(( throttled_hex ))
    current_bits=$(( throttled_val & 0xF ))
    if (( current_bits != 0 )); then
        local reasons=""
        (( current_bits & 0x1 )) && reasons+="sous-tension "
        (( current_bits & 0x2 )) && reasons+="fréquence-bridée "
        (( current_bits & 0x4 )) && reasons+="throttling-actif "
        (( current_bits & 0x8 )) && reasons+="limite-température-douce "
        log "THROTTLING ACTIF (${throttled_hex}) : ${reasons}— température : ${temp_c}°C"
        send_email \
            "[Watchdog $HOSTNAME_SHORT] Throttling CPU actif" \
            "Hôte        : $HOSTNAME_SHORT
Code        : ${throttled_hex}
Causes      : ${reasons}
Température : ${temp_c}°C
Détecté à   : $(date '+%Y-%m-%d %H:%M:%S')

-- Network Watchdog"
    fi

    # --- 4. Vérification DNS MagicDNS (seulement si démon OK et internet OK) ---
    if $ts_daemon_ok && check_internet; then
        if ! python3 - <<PYEOF 2>/dev/null
import socket, struct
def build_query(name):
    tid = 0xAB12; flags = 0x0100
    parts = name.encode().split(b'.')
    qname = b''.join(bytes([len(p)]) + p for p in parts) + b'\x00'
    return struct.pack('>HHHHHH', tid, flags, 1, 0, 0, 0) + qname + struct.pack('>HH', 1, 1)
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(4)
    s.sendto(build_query('${TS_TEST_HOST}'), ('${TAILSCALE_DNS}', 53))
    data, _ = s.recvfrom(512)
    exit(0 if (data[3] & 0x0F) in (0, 3) else 1)
except Exception: exit(1)
PYEOF
        then
            log "DNS MagicDNS NE RÉPOND PAS (100.100.100.100) — redémarrage tailscaled"
            restart_tailscale
            if python3 - <<PYEOF2 2>/dev/null
import socket, struct
def build_query(name):
    tid = 0xAB12; flags = 0x0100
    parts = name.encode().split(b'.')
    qname = b''.join(bytes([len(p)]) + p for p in parts) + b'\x00'
    return struct.pack('>HHHHHH', tid, flags, 1, 0, 0, 0) + qname + struct.pack('>HH', 1, 1)
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(4)
    s.sendto(build_query('${TS_TEST_HOST}'), ('${TAILSCALE_DNS}', 53))
    data, _ = s.recvfrom(512)
    exit(0 if (data[3] & 0x0F) in (0, 3) else 1)
except Exception: exit(1)
PYEOF2
            then
                log "DNS MagicDNS restauré après redémarrage tailscaled"
                send_email \
                    "[Watchdog $HOSTNAME_SHORT] DNS Tailscale restauré" \
                    "Hôte : $HOSTNAME_SHORT
MagicDNS (100.100.100.100) ne répondait plus.
Restauré automatiquement par redémarrage de tailscaled.

-- Network Watchdog"
            else
                log "DNS MagicDNS TOUJOURS KO après redémarrage — vérification manuelle requise"
                send_email \
                    "[Watchdog $HOSTNAME_SHORT] DNS Tailscale KO" \
                    "Hôte : $HOSTNAME_SHORT
MagicDNS (100.100.100.100) ne répond pas même après redémarrage de tailscaled.
Vérification manuelle requise.

-- Network Watchdog"
            fi
        fi
    fi
}

main "$@"
