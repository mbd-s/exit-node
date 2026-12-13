#!/usr/bin/env bash
# Provisions Raspberry Pi OS Lite as an unattended Tailscale exit node. Safe to
# re-run. It never restarts the network: new profiles apply at the next reconnect.
#
#   sudo ./provision.sh exitnode.env           first run, or after changing settings
#   sudo ./provision.sh                        re-run with the installed settings
#   sudo ./provision.sh --remove-imager-wifi   once the Pi has connected through
#                                              this script's own Wi-Fi profile

CONF_DIR=${EXITNODE_CONF_DIR:-/etc/exitnode}
CONF=$CONF_DIR/exitnode.env
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PROFILE_PREFIX=exitnode
MAX_WIFI_NETWORKS=9

log() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Returns 1 when the file already has this content, so callers can reload only on change.
write_file() {
  local path=$1 mode=${2:-644} tmp
  tmp=$(mktemp)
  cat >"$tmp"
  if [[ -f $path ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    return 1
  fi
  install -D -m "$mode" "$tmp" "$path"
  rm -f "$tmp"
  note "wrote $path"
}

nm_profile_exists() { grep -qxF "$1" <<<"$(nmcli -t -f NAME connection show)"; }

ethtool_feature_changeable() {
  local dev=$1 feature=$2 line
  line=$(ethtool -k "$dev" 2>/dev/null | grep "^$feature:") || return 1
  [[ $line != *'[fixed]'* ]]
}

load_config() {
  local src=${1:-}
  if [[ -n $src ]]; then
    [[ -f $src ]] || die "config file not found: $src"
    if write_file "$CONF" 600 <"$src"; then :; fi
  fi
  [[ -f $CONF ]] || die "no config: pass the path to exitnode.env on the first run"
  # shellcheck source=/dev/null
  source "$CONF"
  : "${WIFI_COUNTRY:?set WIFI_COUNTRY in $CONF}"
  : "${REBOOT_TIME:=04:00}"
  : "${AWS_REGION:=}"
  : "${AWS_ACCESS_KEY_ID:=}"
  : "${AWS_SECRET_ACCESS_KEY:=}"
  : "${TS_AUTHKEY:=}"
}

admin_user() {
  local user=${SUDO_USER:-}
  [[ -n $user && $user != root ]] || die "run with sudo from your own account, not as root"
  printf '%s' "$user"
}

# A hold left in place would stop Tailscale's auto-update for good, so the
# marker file records that this script set it, even across a power cut.
release_tailscale() {
  if [[ -f $CONF_DIR/tailscale-held ]]; then
    apt-mark unhold tailscale >/dev/null
    rm -f "$CONF_DIR/tailscale-held"
  fi
}

update_system() {
  log "Updating the system"
  export DEBIAN_FRONTEND=noninteractive
  release_tailscale
  apt-get update -q
  # Upgrading tailscale restarts tailscaled, which kills a run started over
  # Tailscale SSH partway through. Tailscale updates itself instead.
  local status=0
  if dpkg -s tailscale >/dev/null 2>&1 && [[ -z $(apt-mark showhold tailscale) ]]; then
    mkdir -p "$CONF_DIR"
    touch "$CONF_DIR/tailscale-held"
    trap release_tailscale EXIT
    trap 'exit 1' HUP INT TERM
    apt-mark hold tailscale >/dev/null
  fi
  apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade || status=$?
  release_tailscale
  trap - EXIT HUP INT TERM
  ((status == 0)) || die "apt-get full-upgrade failed"
  apt-get -y -q install curl jq ethtool unattended-upgrades
}

install_tailscale() {
  log "Installing Tailscale"
  local codename keyring=/usr/share/keyrings/tailscale-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/tailscale.list
  codename=$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")
  if [[ ! -s $keyring ]]; then
    curl -fsSL "https://pkgs.tailscale.com/stable/debian/$codename.noarmor.gpg" -o "$keyring"
    chmod 644 "$keyring"
  fi
  if [[ ! -s $list ]]; then
    curl -fsSL "https://pkgs.tailscale.com/stable/debian/$codename.tailscale-keyring.list" -o "$list"
    apt-get update -q
  fi
  if ! dpkg -s tailscale >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get -y -q install tailscale
  fi
  systemctl enable --now tailscaled
}

configure_sysctl() {
  log "Enabling IP forwarding"
  # The kernel ignores router advertisements once IPv6 forwarding is on, but
  # NetworkManager handles them itself, so the Pi keeps its IPv6 address.
  write_file /etc/sysctl.d/99-exitnode.conf <<'EOF' || true
# Managed by provision.sh
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
kernel.panic = 10
EOF
  sysctl -q -p /etc/sysctl.d/99-exitnode.conf
}

configure_wifi_country() {
  log "Setting the Wi-Fi country to $WIFI_COUNTRY"
  local current
  current=$(raspi-config nonint get_wifi_country 2>/dev/null || true)
  if [[ $current != "$WIFI_COUNTRY" ]]; then
    raspi-config nonint do_wifi_country "$WIFI_COUNTRY"
    note "changed from '${current:-unset}' (full effect after the next reboot)"
  fi
}

apply_gro() {
  local con=$1 dev=$2 args=()
  if ethtool_feature_changeable "$dev" rx-udp-gro-forwarding; then
    args+=(ethtool.feature-rx-udp-gro-forwarding on)
    ethtool -K "$dev" rx-udp-gro-forwarding on 2>/dev/null || warn "$dev: could not set rx-udp-gro-forwarding now"
  else
    note "$dev: rx-udp-gro-forwarding not changeable, skipped"
  fi
  if ethtool_feature_changeable "$dev" rx-gro-list; then
    args+=(ethtool.feature-rx-gro-list off)
    ethtool -K "$dev" rx-gro-list off 2>/dev/null || warn "$dev: could not set rx-gro-list now"
  else
    note "$dev: rx-gro-list not changeable, skipped"
  fi
  if ((${#args[@]})); then
    nmcli connection modify "$con" "${args[@]}"
  fi
}

configure_ethernet() {
  log "Configuring the Ethernet profile"
  local con=$PROFILE_PREFIX-eth
  if ! nm_profile_exists "$con"; then
    nmcli connection add type ethernet con-name "$con" ifname eth0 >/dev/null
    note "added $con"
  fi
  # The lower metric makes Ethernet win whenever it's plugged in, with Wi-Fi
  # staying connected as the fallback.
  nmcli connection modify "$con" \
    connection.autoconnect yes connection.autoconnect-priority 10 \
    ipv4.method auto ipv6.method auto \
    ipv4.route-metric 100 ipv6.route-metric 100
  apply_gro "$con" eth0
}

configure_wifi() {
  local n=$1 ssid=$2 psk=$3 keymgmt=$4 con=$PROFILE_PREFIX-wifi-$1
  [[ -n $psk ]] || die "no password set for Wi-Fi network $n ($ssid)"
  if ! nm_profile_exists "$con"; then
    nmcli connection add type wifi con-name "$con" ifname wlan0 ssid "$ssid" >/dev/null
    note "added $con"
  fi
  # powersave 2 means off. Power saving on the Pi's Wi-Fi chip adds latency and drops.
  nmcli connection modify "$con" \
    wifi.ssid "$ssid" wifi-sec.key-mgmt "$keymgmt" wifi-sec.psk "$psk" \
    connection.autoconnect yes connection.autoconnect-priority 10 \
    wifi.powersave 2 \
    ipv4.method auto ipv6.method auto \
    ipv4.route-metric 600 ipv6.route-metric 600
  apply_gro "$con" wlan0
}

configure_network() {
  configure_ethernet
  log "Configuring the Wi-Fi profiles"
  local i ssid psk keymgmt other
  for i in $(seq 1 "$MAX_WIFI_NETWORKS"); do
    ssid=WIFI_${i}_SSID psk=WIFI_${i}_PSK keymgmt=WIFI_${i}_KEYMGMT
    if [[ -z ${!ssid:-} ]]; then
      [[ -z ${!psk:-} ]] || die "no network name set for Wi-Fi network $i (WIFI_${i}_SSID is empty)"
      continue
    fi
    configure_wifi "$i" "${!ssid}" "${!psk:-}" "${!keymgmt:-wpa-psk}"
  done
  other=$(nmcli -t -f NAME,TYPE connection show | awk -F: -v p="$PROFILE_PREFIX-" \
    '$2=="802-11-wireless" && index($1,p)!=1 {print $1}')
  if [[ -n $other ]]; then
    note "other Wi-Fi profiles (from Imager): $(paste -sd, <<<"$other")"
    note "they stay as a fallback until you run: sudo ./provision.sh --remove-imager-wifi"
  fi
}

configure_tailscale() {
  log "Configuring Tailscale"
  local state
  state=$(tailscale status --json 2>/dev/null | jq -r '.BackendState' 2>/dev/null || true)
  if [[ $state != Running ]]; then
    local args=(up --reset --ssh --advertise-exit-node)
    [[ -n $TS_AUTHKEY ]] && args+=(--auth-key="$TS_AUTHKEY")
    note "logging in: open the URL below in your browser if one appears"
    tailscale "${args[@]}"
  fi
  tailscale set --ssh --advertise-exit-node --auto-update
  note "approve the exit node and disable key expiry in the admin console (docs/ADMIN-CONSOLE.md)"
}

configure_unattended_upgrades() {
  log "Configuring unattended-upgrades (reboots at $REBOOT_TIME local time when needed)"
  write_file /etc/apt/apt.conf.d/20auto-upgrades <<'EOF' || true
// Managed by provision.sh
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
  # The Tailscale repository is left out on purpose: tailscale set --auto-update
  # owns Tailscale updates.
  write_file /etc/apt/apt.conf.d/52exitnode-unattended-upgrades <<EOF || true
// Managed by provision.sh
Unattended-Upgrade::Origins-Pattern {
        "origin=Debian,codename=\${distro_codename}-updates";
        "origin=Raspberry Pi Foundation,codename=\${distro_codename},label=Raspberry Pi Foundation";
};
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "$REBOOT_TIME";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null
  note "allowed origins:"
  unattended-upgrade --dry-run --debug 2>&1 | grep -A8 -i '^allowed origins' | sed 's/^/      /' || true
}

configure_watchdog() {
  log "Enabling the hardware watchdog"
  local dropin=${EXITNODE_SYSTEMD_DIR:-/etc/systemd}/system.conf.d/90-exitnode-watchdog.conf
  # Set even when the OS already enables it, so every card has the same
  # timeout. The Pi's watchdog can't count past about 15 s.
  if write_file "$dropin" <<'EOF'; then
# Managed by provision.sh
[Manager]
RuntimeWatchdogSec=15s
EOF
    systemctl daemon-reexec
  fi
  local now
  now=$(systemctl show -p RuntimeWatchdogUSec --value)
  if [[ $now == 15s ]]; then
    note "now: RuntimeWatchdogUSec=$now"
  else
    note "WARNING: RuntimeWatchdogUSec=$now, not 15s; another system.conf.d drop-in that sorts later overrides it"
  fi
}

reduce_sd_writes() {
  log "Reducing SD card writes"
  # Persistent, so the logs from before a crash or watchdog reset survive it.
  mkdir -p /var/log/journal
  if write_file /etc/systemd/journald.conf.d/90-exitnode.conf <<'EOF'; then
# Managed by provision.sh
[Journal]
Storage=persistent
SystemMaxUse=50M
RuntimeMaxUse=20M
SyncIntervalSec=5m
EOF
    systemctl restart systemd-journald
  fi
  if systemctl is-enabled --quiet rsyslog 2>/dev/null; then
    systemctl disable --now rsyslog
    note "disabled rsyslog (journald already keeps the same logs)"
  fi
  if systemctl is-enabled --quiet dphys-swapfile 2>/dev/null; then
    warn "dphys-swapfile is enabled and swaps to the SD card; Trixie normally uses zram instead"
  fi
  grep -q noatime <<<"$(findmnt -no OPTIONS /)" || warn "root filesystem isn't mounted noatime"
}

harden_ssh() {
  log "Hardening OpenSSH"
  local user keys
  user=$(admin_user)
  keys=$(getent passwd "$user" | cut -d: -f6)/.ssh/authorized_keys
  [[ -s $keys ]] || die "$keys is empty; refusing to turn off password login"
  # sshd uses the first value it reads for each setting, and reads
  # sshd_config.d in name order, so 00- wins over anything Imager wrote.
  if write_file /etc/ssh/sshd_config.d/00-exitnode.conf <<EOF; then
# Managed by provision.sh
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
PermitRootLogin no
AllowUsers $user
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
EOF
    sshd -t || die "sshd config test failed; fix /etc/ssh/sshd_config.d/00-exitnode.conf"
    if systemctl is-active --quiet ssh; then systemctl reload ssh; fi
  fi
}

install_tools() {
  log "Installing the watch timer and diagnostics"
  local changed=0
  install -m 755 "$SCRIPT_DIR/exitnode-watch" /usr/local/sbin/exitnode-watch
  install -m 755 "$SCRIPT_DIR/diag.sh" /usr/local/bin/exitnode-diag
  write_file /etc/systemd/system/exitnode-watch.service <<'EOF' && changed=1
# Managed by provision.sh
[Unit]
Description=Check tailnet connection, self-heal, and report status to CloudWatch
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/exitnode-watch
EOF
  write_file /etc/systemd/system/exitnode-watch.timer <<'EOF' && changed=1
# Managed by provision.sh
[Unit]
Description=Run exitnode-watch every 5 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min
AccuracySec=30s

[Install]
WantedBy=timers.target
EOF
  if ((changed)); then systemctl daemon-reload; fi
  systemctl enable --now exitnode-watch.timer >/dev/null
  if [[ -z $AWS_REGION || -z $AWS_ACCESS_KEY_ID || -z $AWS_SECRET_ACCESS_KEY ]]; then
    warn "AWS_REGION or the AWS keys are empty; no status will be sent to CloudWatch"
  fi
}

remove_imager_wifi() {
  log "Removing Wi-Fi profiles not created by this script"
  local active
  active=$(nmcli -t -f NAME,TYPE connection show --active)
  if ! grep -q "^$PROFILE_PREFIX-" <<<"$active"; then
    die "no $PROFILE_PREFIX-* profile is active; reboot first and check that the Pi connects through one"
  fi
  # Imager's profiles come from netplan, which regenerates them on every boot.
  local f backup=$CONF_DIR/netplan-backup
  for f in "${EXITNODE_NETPLAN_DIR:-/etc/netplan}"/*.yaml; do
    [[ -e $f ]] || continue
    if grep -q 'wifis:' "$f"; then
      install -d -m 700 "$backup"
      mv "$f" "$backup/"
      note "moved $f to $backup/ (takes effect at the next boot)"
    fi
  done
  write_file "${EXITNODE_CLOUD_CFG_DIR:-/etc/cloud/cloud.cfg.d}/99-exitnode-disable-network-config.cfg" <<'EOF' || true
# Managed by provision.sh
network: {config: disabled}
EOF
  # NAME goes last because nmcli -t escapes a colon in it as \:, so read leaves
  # it whole in the last variable.
  local type file name plain
  while IFS=: read -r type file name; do
    [[ $type == 802-11-wireless && $name != "$PROFILE_PREFIX-"* ]] || continue
    plain=${name//\\:/:}
    if grep -qxF "$name:802-11-wireless" <<<"$active"; then
      note "kept $plain because it's in use; reboot and run this again"
    elif [[ $file == /etc/* ]]; then
      nmcli connection delete "$plain" >/dev/null
      note "deleted profile $plain"
    elif [[ -z $file || $file == /run/* ]]; then
      note "left $plain, which goes away at the next boot"
    else
      note "left $plain ($file); delete it with: sudo nmcli connection delete '$plain'"
    fi
  done < <(nmcli -t -f TYPE,FILENAME,NAME connection show)
  note "reboot, then check that exitnode-diag shows the Pi connected and 'nmcli -f NAME,TYPE connection show' lists no other Wi-Fi profile"
}

main() {
  [[ $EUID -eq 0 ]] || die "run with sudo"
  if [[ ${1:-} == --remove-imager-wifi ]]; then
    remove_imager_wifi
    exit 0
  fi
  admin_user >/dev/null
  load_config "${1:-}"
  update_system
  install_tailscale
  configure_sysctl
  configure_wifi_country
  configure_network
  configure_unattended_upgrades
  configure_watchdog
  reduce_sd_writes
  harden_ssh
  install_tools
  configure_tailscale
  log "Done"
  if [[ -f /run/reboot-required ]]; then
    note "a reboot is needed to finish updates: sudo reboot"
  fi
  note "run 'sudo exitnode-diag' to check the result"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -euo pipefail
  main "$@"
fi
