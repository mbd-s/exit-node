#!/usr/bin/env bash
# Health report for the exit node, installed as exitnode-diag.
#   ssh <user>@<hostname> sudo exitnode-diag

section() { printf '\n===== %s =====\n' "$1"; }
kv() { printf '%-28s %s\n' "$1" "$2"; }
indent() { sed 's/^/  /'; }
tabulate() { if command -v column >/dev/null; then column -t -s $'\t'; else cat; fi; }

describe_throttled() {
  local flags=$(($1)) bit
  local -a names=(
    [0]="under-voltage now" [1]="frequency capped now" [2]="throttled now" [3]="soft temp limit now"
    [16]="under-voltage since boot" [17]="frequency capped since boot"
    [18]="throttled since boot" [19]="soft temp limit since boot"
  )
  if ((flags == 0)); then
    echo "no throttling or under-voltage since boot"
    return
  fi
  for bit in 0 1 2 3 16 17 18 19; do
    if ((flags & (1 << bit))); then echo "! ${names[$bit]}"; fi
  done
}

describe_root_mount() {
  if [[ ,$1, == *,ro,* ]]; then
    echo "! root filesystem is READ-ONLY ($1)"
  else
    echo "root filesystem is read-write"
  fi
}

# Every boot logs the card being detected and mounted, and every power cut makes
# journald replace its file; neither is an error.
sd_errors() {
  grep -iE 'mmc[0-9]|mmcblk|ext4-fs (error|warning)|i/o error|remount.*read-only|corrupt' |
    grep -viE 'new .* card at address|mmcblk[0-9]+: mmc[0-9]|mmcblk[0-9]+: p[0-9]+( p[0-9]+)*$|controller on .*mmc|CQHCI version|EXT4-fs \(mmcblk[0-9p]+\): (mounted|re-mounted)|uncleanly shut down' |
    tail -20
}

exit_node_approved() { jq -e '.Self.AllowedIPs // [] | index("0.0.0.0/0")' >/dev/null; }

# CurAddr is only set while traffic flows directly; an idle peer looks the same as a relayed one.
peer_paths() {
  jq -r '(.Peer // {})[] | select(.Online) |
    .HostName + "\t" +
    (if (.CurAddr // "") != "" then "direct " + .CurAddr else "relay/idle " + (.Relay // "") end) +
    "\tExitNode=" + (.ExitNode | tostring)'
}

report_host() {
  section "Host"
  kv "hostname" "$(hostname)"
  kv "time" "$(date '+%F %T %Z')"
  kv "uptime" "$(uptime -p) (since $(uptime -s))"
  kv "OS" "$(. /etc/os-release && echo "$PRETTY_NAME")"
  kv "kernel" "$(uname -r)"
  kv "tailscale" "$(tailscale version 2>/dev/null | head -1)"
  echo "recent boots:"
  journalctl --list-boots --no-pager 2>/dev/null | tail -5 | indent
}

report_tailscale() {
  local status prefs
  status=$(timeout 15 tailscale status --json 2>/dev/null || echo '{}')
  prefs=$(tailscale debug prefs 2>/dev/null || echo '{}')
  section "Tailscale"
  kv "backend state" "$(jq -r '.BackendState // "?"' <<<"$status")"
  kv "online (coordination server)" "$(jq -r '.Self.Online // "?"' <<<"$status")"
  kv "tailscale IPs" "$(jq -r '(.Self.TailscaleIPs // []) | join(" ")' <<<"$status")"
  kv "key expiry" "$(jq -r '.Self.KeyExpiry // "disabled"' <<<"$status")"
  kv "advertised routes" "$(jq -r '(.AdvertiseRoutes // []) | join(" ")' <<<"$prefs")"
  kv "approved routes" "$(jq -r '(.Self.AllowedIPs // []) | join(" ")' <<<"$status")"
  kv "Tailscale SSH" "$(jq -r '.RunSSH' <<<"$prefs")"
  kv "auto-update" "$(jq -r '.AutoUpdate.Apply' <<<"$prefs")"
  if exit_node_approved <<<"$status"; then
    echo "exit node: approved"
  else
    echo "exit node: NOT approved (approve it in the admin console)"
  fi
  echo "health warnings:"
  jq -r '(.Health // [])[]' <<<"$status" | indent
  echo "online peers:"
  peer_paths <<<"$status" | tabulate | indent
  echo "netcheck:"
  timeout 30 tailscale netcheck 2>&1 | indent
}

report_forwarding() {
  local dev
  section "Forwarding and UDP GRO"
  kv "net.ipv4.ip_forward" "$(sysctl -n net.ipv4.ip_forward)"
  kv "net.ipv6.conf.all.forwarding" "$(sysctl -n net.ipv6.conf.all.forwarding)"
  for dev in eth0 wlan0; do
    ethtool -k "$dev" 2>/dev/null | grep -E '^(rx-udp-gro-forwarding|rx-gro-list):' | sed "s/^/  $dev /"
  done
}

report_network() {
  section "Network"
  kv "default route (IPv4)" "$(ip -4 route get 1.1.1.1 2>/dev/null | grep -o 'dev [^ ]*' | head -1)"
  kv "default route (IPv6)" "$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | grep -o 'dev [^ ]*' | head -1)"
  echo "devices:"
  nmcli -f DEVICE,TYPE,STATE,CONNECTION device status | indent
  echo "addresses:"
  ip -br addr show | grep -v '^lo' | indent
  echo "Wi-Fi in use (signal 0-100):"
  nmcli -f IN-USE,SSID,CHAN,RATE,SIGNAL device wifi list --rescan no 2>/dev/null | awk 'NR==1 || /^\*/' | indent
  kv "Wi-Fi country" "$(raspi-config nonint get_wifi_country 2>/dev/null || iw reg get 2>/dev/null | grep -m1 country)"
}

report_public_ip() {
  local v info
  section "Public IP as seen from the Pi"
  for v in 4 6; do
    info=$(curl -"$v" -fsS -m 10 https://ifconfig.co/json 2>/dev/null |
      jq -r '[.ip, .country, .region_name, .city, .asn_org] | map(. // "?") | join(" | ")' 2>/dev/null)
    kv "IPv$v" "${info:-none (no IPv$v connectivity)}"
  done
}

report_hardware() {
  local throttled fan
  section "Hardware"
  throttled=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
  kv "temperature" "$(vcgencmd measure_temp 2>/dev/null | cut -d= -f2)"
  kv "throttled" "${throttled:-?}"
  [[ -n $throttled ]] && describe_throttled "$throttled" | indent
  kv "input voltage (EXT5V)" "$(vcgencmd pmic_read_adc EXT5V_V 2>/dev/null | grep -o '[0-9.]*V$')"
  fan=$(cat /sys/devices/platform/cooling_fan/hwmon/*/fan1_input 2>/dev/null)
  kv "fan" "${fan:-?} rpm"
  kv "watchdog" "RuntimeWatchdogUSec=$(systemctl show -p RuntimeWatchdogUSec --value)"
  kv "memory" "$(free -h | awk '/^Mem:/ {print $3 " used of " $2}')"
}

report_storage() {
  local errors
  section "Storage"
  df -h / /boot/firmware | indent
  describe_root_mount "$(findmnt -no OPTIONS /)" | indent
  echo "SD card and filesystem errors (this boot and the previous one):"
  errors=$(for boot in -1 0; do journalctl -k -b "$boot" --no-pager -q 2>/dev/null; done | sd_errors)
  echo "${errors:-none}" | indent
}

report_updates() {
  local pending=no
  [[ -f /run/reboot-required ]] && pending="yes: $(paste -sd' ' /run/reboot-required.pkgs 2>/dev/null)"
  section "Updates"
  kv "reboot required" "$pending"
  kv "reboot time" "$(apt-config dump 2>/dev/null | awk -F'"' '/Automatic-Reboot-Time/ {print $2}')"
  echo "timers:"
  systemctl list-timers --no-pager apt-daily.timer apt-daily-upgrade.timer exitnode-watch.timer 2>/dev/null | head -4 | indent
  echo "recent unattended-upgrades log:"
  tail -n 15 /var/log/unattended-upgrades/unattended-upgrades.log 2>/dev/null | indent
}

report_logs() {
  section "Watch timer, last 24 h (empty means every check was healthy)"
  journalctl -u exitnode-watch --since -24h --no-pager -q -o short 2>/dev/null |
    grep -vE 'Starting|Finished|Deactivated|Consumed' | tail -15 | indent
  section "tailscaled warnings and errors, last 24 h"
  journalctl -u tailscaled --since -24h --no-pager -q -o short 2>/dev/null |
    grep -iE 'error|fail|warn|timeout|unable' | tail -25 | indent
}

main() {
  if [[ $EUID -ne 0 ]]; then
    echo "run with sudo (the kernel log and journal need it)" >&2
    exit 1
  fi
  report_host
  report_tailscale
  report_forwarding
  report_network
  report_public_ip
  report_hardware
  report_storage
  report_updates
  report_logs
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -uo pipefail
  main
fi
