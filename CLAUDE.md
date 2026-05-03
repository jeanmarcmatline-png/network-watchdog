# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this project does

Bash/Python watchdog running every 10 minutes via cron on a Raspberry Pi. Monitors internet connectivity (ping via eth0), Tailscale daemon state, MagicDNS, CPU temperature, and throttling. Sends Gmail alerts on detection and recovery.

## Running and testing

```bash
# Run manually (writes to watchdog.log)
bash ~/watchdog/network-watchdog.sh

# Syntax check
bash -n network-watchdog.sh

# Test email sending
python3 network-watchdog-mail.py "Test sujet" "Test corps"

# Watch the log live
tail -f ~/watchdog/watchdog.log
```

## Configuration

`config.conf` (excluded from git) holds Gmail credentials: `gmail_address`, `gmail_app_password`, `recipient`. Read by `network-watchdog-mail.py` via `configparser`.

Key thresholds in `network-watchdog.sh`:
- `TEMP_ALERT_C=82` — alert threshold (°C)
- `TEMP_ALERT_DURATION_SECS=1200` — sustained duration before alerting (20 min)
- `ETH_IFACE=eth0` — interface used for ping
- `TS_TEST_HOST=raspberrypi` — Tailscale hostname used to test MagicDNS

## Architecture

All logic is in `network-watchdog.sh`. State is tracked via flag files in `~/watchdog/` (excluded from git via `*.flag`):

| Flag file | Meaning |
|---|---|
| `.down_internet.flag` | Internet has been down since timestamp inside |
| `.down_tailscale.flag` | Tailscale daemon has been down since timestamp inside |
| `.high_temp.flag` | Temperature has been above threshold since timestamp inside |
| `.high_temp_alerted.flag` | Alert email has already been sent for this heat event |

**Alert lifecycle for temperature** (differs from internet/Tailscale):
1. First check above threshold → write `.high_temp.flag`, no email
2. Subsequent checks → if elapsed ≥ 20 min and `.high_temp_alerted.flag` absent → send alert + touch `.high_temp_alerted.flag`
3. Recovery → if `.high_temp_alerted.flag` exists: send recovery email + remove both flags; otherwise just remove `.high_temp.flag` silently (brief spike)

**Internet and Tailscale** use a simpler pattern: alert on first detection, recovery email when restored, via `handle_recovery()`.

**Tailscale self-healing**: when the daemon is down or MagicDNS fails, `restart_tailscale` runs `sudo systemctl restart tailscaled` and re-checks before sending an alert.

**MagicDNS check** uses a raw UDP DNS query in an inline Python heredoc (no external dependencies) — only runs if both internet and Tailscale daemon are OK.

## Cron

```
*/10 * * * * /home/jean-marc/watchdog/network-watchdog.sh >> /home/jean-marc/watchdog/watchdog.log 2>&1
```

`install.sh` adds this entry (idempotent). The script also uses `log()` which writes directly to `watchdog.log` — stdout from the cron redirect and `log()` writes both land in the same file without duplication since `log()` uses `>>` and produces no stdout.

## Deployment notes

- `sudo systemctl restart tailscaled` requires passwordless sudo for `jean-marc` (configured separately)
- `vcgencmd` is Raspberry Pi specific — throttling check will silently return `0x0` on other hardware
- Temperature source: `/sys/class/thermal/thermal_zone0/temp`
