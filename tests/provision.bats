#!/usr/bin/env bats

load helper

setup() {
  setup_stubs
  export EXITNODE_CONF_DIR=$BATS_TEST_TMPDIR/etc
  source "$REPO/pi/provision.sh"
}

@test "write_file creates the file with the given mode and reports a change" {
  run write_file "$BATS_TEST_TMPDIR/a/b.conf" 600 <<<"x=1"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/a/b.conf")" = "x=1" ]
  [ "$(file_mode "$BATS_TEST_TMPDIR/a/b.conf")" = 600 ]
}

@test "write_file returns 1 and leaves the file alone when the content is the same" {
  write_file "$BATS_TEST_TMPDIR/c.conf" <<<"x=1"
  touch -t 202001010000 "$BATS_TEST_TMPDIR/c.conf"
  run write_file "$BATS_TEST_TMPDIR/c.conf" <<<"x=1"
  [ "$status" -eq 1 ]
  [ -z "$(find "$BATS_TEST_TMPDIR/c.conf" -newermt 2020-01-02)" ]
}

@test "write_file rewrites the file when the content changes" {
  write_file "$BATS_TEST_TMPDIR/d.conf" <<<"x=1"
  run write_file "$BATS_TEST_TMPDIR/d.conf" <<<"x=2"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/d.conf")" = "x=2" ]
}

@test "an ethtool feature is changeable only when present and not fixed" {
  stub ethtool 'printf "rx-udp-gro-forwarding: off\nrx-gro-list: off [fixed]\n"'
  ethtool_feature_changeable eth0 rx-udp-gro-forwarding
  ! ethtool_feature_changeable eth0 rx-gro-list || false
  ! ethtool_feature_changeable eth0 tx-nocache-copy || false
}

@test "load_config installs the settings with mode 600 and reads them" {
  printf 'WIFI_COUNTRY=DE\nREBOOT_TIME=21:00\n' >"$BATS_TEST_TMPDIR/in.env"
  load_config "$BATS_TEST_TMPDIR/in.env"
  [ "$(file_mode "$CONF")" = 600 ]
  [ "$WIFI_COUNTRY" = DE ]
  [ "$REBOOT_TIME" = 21:00 ]
}

@test "load_config reuses the installed settings when given no file" {
  printf 'WIFI_COUNTRY=US\n' >"$BATS_TEST_TMPDIR/in.env"
  load_config "$BATS_TEST_TMPDIR/in.env"
  unset WIFI_COUNTRY
  load_config
  [ "$WIFI_COUNTRY" = US ]
}

@test "load_config fails without WIFI_COUNTRY" {
  printf 'REBOOT_TIME=21:00\n' >"$BATS_TEST_TMPDIR/in.env"
  run load_config "$BATS_TEST_TMPDIR/in.env"
  [ "$status" -ne 0 ]
}

@test "load_config fails on the first run without a settings file" {
  run load_config
  [ "$status" -ne 0 ]
  [[ $output == *"pass the path to exitnode.env"* ]]
}

@test "admin_user refuses root" {
  SUDO_USER=root run admin_user
  [ "$status" -ne 0 ]
}

@test "admin_user returns the sudo user" {
  SUDO_USER=alice run admin_user
  [ "$status" -eq 0 ]
  [ "$output" = alice ]
}

@test "configure_network sets up each numbered Wi-Fi network and skips the gaps" {
  stub nmcli 'echo "nmcli $*" >>"$CALLS"'
  stub ethtool 'exit 1'
  WIFI_1_SSID=home WIFI_1_PSK=secret1
  WIFI_3_SSID="site b" WIFI_3_PSK=secret3 WIFI_3_KEYMGMT=sae
  configure_network
  grep -q "con-name exitnode-wifi-1 ifname wlan0 ssid home" "$CALLS"
  grep -q "con-name exitnode-wifi-3 ifname wlan0 ssid site b" "$CALLS"
  grep -q "modify exitnode-wifi-3 wifi.ssid site b wifi-sec.key-mgmt sae" "$CALLS"
  ! grep -q "exitnode-wifi-2" "$CALLS" || false
}

@test "configure_network fails when a Wi-Fi network has no password" {
  stub nmcli 'true'
  stub ethtool 'exit 1'
  WIFI_1_SSID=home
  run configure_network
  [ "$status" -ne 0 ]
  [[ $output == *"no password set for Wi-Fi network 1"* ]]
}

@test "configure_network fails when a Wi-Fi network has a password but no name" {
  stub nmcli 'true'
  stub ethtool 'exit 1'
  WIFI_1_SSID=home WIFI_1_PSK=secret1
  WIFI_2_SSID="" WIFI_2_PSK=secret2
  run configure_network
  [ "$status" -ne 0 ]
  [[ $output == *"no network name set for Wi-Fi network 2"* ]]
}

update_system_stubs() {
  export HELD=$BATS_TEST_TMPDIR/held
  mkdir -p "$EXITNODE_CONF_DIR"
  stub dpkg '[[ ${TS_INSTALLED:-1} == 1 ]]'
  stub apt-mark '
echo "apt-mark $*" >>"$CALLS"
case $1 in
  showhold) [[ -f $HELD ]] && echo tailscale; true ;;
  hold) touch "$HELD" ;;
  unhold) rm -f "$HELD" ;;
esac'
  stub apt-get '
echo "apt-get $* held=$([[ -f $HELD ]] && echo 1 || echo 0)" >>"$CALLS"
[[ " $* " == *" full-upgrade "* && ${UPGRADE_KILLED:-0} == 1 ]] && kill -TERM $PPID && sleep 1
[[ " $* " != *" full-upgrade "* || ${UPGRADE_FAILS:-0} == 0 ]]'
}

@test "update_system holds tailscale during the upgrade and releases it after" {
  update_system_stubs
  run update_system
  [ "$status" -eq 0 ]
  grep -q 'full-upgrade held=1' "$CALLS"
  grep -q 'install curl jq ethtool unattended-upgrades held=0' "$CALLS"
  [ ! -f "$HELD" ]
  [ ! -f "$EXITNODE_CONF_DIR/tailscale-held" ]
}

@test "update_system releases the hold when the run is killed during the upgrade" {
  update_system_stubs
  UPGRADE_KILLED=1 run update_system
  [ "$status" -ne 0 ]
  [ ! -f "$HELD" ]
  [ ! -f "$EXITNODE_CONF_DIR/tailscale-held" ]
}

@test "update_system releases a hold an earlier run left behind" {
  update_system_stubs
  touch "$HELD" "$EXITNODE_CONF_DIR/tailscale-held"
  run update_system
  [ "$status" -eq 0 ]
  grep -q 'full-upgrade held=1' "$CALLS"
  [ ! -f "$HELD" ]
  [ ! -f "$EXITNODE_CONF_DIR/tailscale-held" ]
}

@test "update_system releases the hold when the upgrade fails" {
  update_system_stubs
  UPGRADE_FAILS=1 run update_system
  [ "$status" -eq 1 ]
  [[ $output == *"full-upgrade failed"* ]]
  [ ! -f "$HELD" ]
}

@test "update_system leaves a hold someone else set" {
  update_system_stubs
  touch "$HELD"
  run update_system
  [ "$status" -eq 0 ]
  ! grep -q 'apt-mark unhold' "$CALLS" || false
  [ -f "$HELD" ]
}

@test "update_system doesn't hold tailscale before it's installed" {
  update_system_stubs
  TS_INSTALLED=0 run update_system
  [ "$status" -eq 0 ]
  ! grep -q 'apt-mark' "$CALLS" || false
}

@test "configure_watchdog sets 15 s even when the OS already enables the watchdog" {
  export EXITNODE_SYSTEMD_DIR=$BATS_TEST_TMPDIR/systemd
  stub systemctl 'echo "systemctl $*" >>"$CALLS"; [[ $1 == show ]] && echo 1min; true'
  run configure_watchdog
  [ "$status" -eq 0 ]
  grep -qx 'RuntimeWatchdogSec=15s' "$EXITNODE_SYSTEMD_DIR/system.conf.d/90-exitnode-watchdog.conf"
  grep -qx 'systemctl daemon-reexec' "$CALLS"
}

@test "configure_watchdog doesn't re-exec systemd when nothing changed" {
  export EXITNODE_SYSTEMD_DIR=$BATS_TEST_TMPDIR/systemd
  stub systemctl 'echo "systemctl $*" >>"$CALLS"; [[ $1 == show ]] && echo 15s; true'
  configure_watchdog >/dev/null
  : >"$CALLS"
  run configure_watchdog
  [ "$status" -eq 0 ]
  ! grep -q 'daemon-reexec' "$CALLS" || false
}

imager_stubs() {
  export EXITNODE_NETPLAN_DIR=$BATS_TEST_TMPDIR/netplan EXITNODE_CLOUD_CFG_DIR=$BATS_TEST_TMPDIR/cloud
  mkdir -p "$EXITNODE_NETPLAN_DIR"
  export PROFILES=$BATS_TEST_TMPDIR/profiles
  stub nmcli '
case "$*" in
  *--active*) echo "exitnode-eth:802-3-ethernet" ;;
  *"connection show"*) cat "$PROFILES" ;;
  *"connection delete"*) echo "nmcli $*" >>"$CALLS" ;;
esac'
}

@test "remove_imager_wifi deletes Imager's profile and moves its netplan file" {
  imager_stubs
  printf 'network:\n  wifis:\n' >"$EXITNODE_NETPLAN_DIR/50-cloud-init.yaml"
  printf '%s\n' "802-11-wireless:/etc/NetworkManager/system-connections/preconfigured.nmconnection:preconfigured" \
    "802-11-wireless:/etc/NetworkManager/system-connections/exitnode-wifi-1.nmconnection:exitnode-wifi-1" \
    "802-3-ethernet:/etc/NetworkManager/system-connections/exitnode-eth.nmconnection:exitnode-eth" >"$PROFILES"
  run remove_imager_wifi
  [ "$status" -eq 0 ]
  grep -qx 'nmcli connection delete preconfigured' "$CALLS"
  ! grep -q 'exitnode-' "$CALLS" || false
  [ ! -e "$EXITNODE_NETPLAN_DIR/50-cloud-init.yaml" ]
  grep -q 'config: disabled' "$EXITNODE_CLOUD_CFG_DIR/99-exitnode-disable-network-config.cfg"
}

@test "remove_imager_wifi handles a colon in a profile name" {
  imager_stubs
  printf '%s\n' '802-11-wireless:/etc/NetworkManager/system-connections/cafe.nmconnection:Cafe\:5G' >"$PROFILES"
  run remove_imager_wifi
  [ "$status" -eq 0 ]
  grep -qx 'nmcli connection delete Cafe:5G' "$CALLS"
}

@test "remove_imager_wifi says what happens to profiles it leaves" {
  imager_stubs
  printf '%s\n' "802-11-wireless:/run/NetworkManager/system-connections/netplan.nmconnection:netplan-wlan0" \
    "802-11-wireless::in-memory" \
    "802-11-wireless:/usr/lib/NetworkManager/system-connections/vendor.nmconnection:vendor" >"$PROFILES"
  run remove_imager_wifi
  [ "$status" -eq 0 ]
  [[ $output == *"left netplan-wlan0, which goes away at the next boot"* ]]
  [[ $output == *"left in-memory, which goes away at the next boot"* ]]
  [[ $output == *"left vendor (/usr/lib/NetworkManager/system-connections/vendor.nmconnection); delete it with: sudo nmcli connection delete 'vendor'"* ]]
  [[ $output == *"exitnode-diag"* && $output == *"nmcli -f NAME,TYPE connection show"* ]]
  [ ! -s "$CALLS" ]
}

@test "configure_watchdog warns when another drop-in overrides the timeout" {
  export EXITNODE_SYSTEMD_DIR=$BATS_TEST_TMPDIR/systemd
  stub systemctl '[[ $1 == show ]] && echo 1min; true'
  run configure_watchdog
  [ "$status" -eq 0 ]
  [[ $output == *"WARNING: RuntimeWatchdogUSec=1min, not 15s"* ]]
}
