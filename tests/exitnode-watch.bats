#!/usr/bin/env bats

load helper

setup() {
  setup_stubs
  export EXITNODE_RUN_DIR=$BATS_TEST_TMPDIR/run
  export EXITNODE_STATE_DIR=$BATS_TEST_TMPDIR/state
  export EXITNODE_CONF=$BATS_TEST_TMPDIR/exitnode.env
  export TS_STATUS=$BATS_TEST_TMPDIR/status.json
  export HTTP_CODE=200
  mkdir -p "$EXITNODE_RUN_DIR" "$EXITNODE_STATE_DIR"
  cat >"$EXITNODE_CONF" <<'CONF'
AWS_REGION=us-east-1
AWS_ACCESS_KEY_ID=AKIATEST
AWS_SECRET_ACCESS_KEY=secret
CONF

  stub timeout 'shift; exec "$@"'
  stub hostname 'echo exit-node'
  stub systemctl 'echo "systemctl $*" >>"$CALLS"'
  stub tailscale '
case $1 in
  status) [[ -f $TS_STATUS ]] && cat "$TS_STATUS" || exit 1 ;;
  *) echo "tailscale $*" >>"$CALLS" ;;
esac'
  stub curl '
args="$*"
if [[ $args == *controlplane.tailscale.com* ]]; then printf %s "$HTTP_CODE"; exit 0; fi
if [[ $args == *monitoring.* ]]; then
  for a in "$@"; do
    case $a in MetricData.member.1.Value=*) echo "status ${a#*=}" >>"$CALLS" ;; esac
  done
  echo "put $args" >>"$CALLS"
fi'
}

tailscale_state() { printf '{"BackendState":"%s","Self":{"Online":%s}}' "$1" "$2" >"$TS_STATUS"; }
set_count() { echo "$2" >"$EXITNODE_RUN_DIR/$1"; }
count() { cat "$EXITNODE_RUN_DIR/$1"; }
watch() { run "$REPO/pi/exitnode-watch"; }

@test "healthy: sends 0 and resets the counters" {
  tailscale_state Running true
  set_count ts_fails 3
  set_count net_fails 2
  watch
  [ "$status" -eq 0 ]
  grep -qx "status 0" "$CALLS"
  [ "$(count ts_fails)" -eq 0 ]
  [ "$(count net_fails)" -eq 0 ]
}

@test "the status request is signed for the region and tagged with the hostname" {
  tailscale_state Running true
  watch
  grep -q -- "--aws-sigv4 aws:amz:us-east-1:monitoring" "$CALLS"
  grep -q "Namespace=ExitNode" "$CALLS"
  grep -q "Dimensions.member.1.Value=exit-node" "$CALLS"
  grep -q "https://monitoring.us-east-1.amazonaws.com/" "$CALLS"
}

@test "no AWS keys: sends nothing" {
  : >"$EXITNODE_CONF"
  tailscale_state Running true
  watch
  [ "$status" -eq 0 ]
  ! grep -q "^put" "$CALLS" || false
}

@test "tailnet offline, internet up: sends 1 without restarting on the first check" {
  tailscale_state Running false
  watch
  grep -qx "status 1" "$CALLS"
  ! grep -q "systemctl" "$CALLS" || false
  [ "$(count ts_fails)" -eq 1 ]
}

@test "tailnet offline, internet up: restarts tailscaled on checks 2 and 4 only" {
  tailscale_state Running false
  for previous in 1 2 3; do
    set_count ts_fails "$previous"
    : >"$CALLS"
    watch
    if ((previous == 1 || previous == 3)); then
      grep -qx "systemctl restart tailscaled" "$CALLS"
    else
      ! grep -q "systemctl restart" "$CALLS" || false
    fi
  done
}

@test "tailnet offline, internet up: reboots on check 6 and records it" {
  tailscale_state Running false
  set_count ts_fails 5
  watch
  grep -qx "systemctl reboot" "$CALLS"
  [ -s "$EXITNODE_STATE_DIR/last-heal-reboot" ]
}

@test "no heal reboot within 12 hours of the last one" {
  tailscale_state Running false
  set_count ts_fails 5
  echo $(( $(date +%s) - 3600 )) >"$EXITNODE_STATE_DIR/last-heal-reboot"
  watch
  ! grep -q "systemctl reboot" "$CALLS" || false
  [[ $output == *"too recent"* ]]
}

@test "heal reboot allowed again after 12 hours" {
  tailscale_state Running false
  set_count ts_fails 5
  echo $(( $(date +%s) - 13 * 3600 )) >"$EXITNODE_STATE_DIR/last-heal-reboot"
  watch
  grep -qx "systemctl reboot" "$CALLS"
}

@test "no internet: sends nothing and counts separately from tailnet failures" {
  tailscale_state Running false
  export HTTP_CODE=000
  set_count ts_fails 4
  watch
  ! grep -q "^put" "$CALLS" || false
  [ "$(count net_fails)" -eq 1 ]
  [ "$(count ts_fails)" -eq 0 ]
}

@test "no internet: restarts NetworkManager on check 6" {
  tailscale_state Running false
  export HTTP_CODE=000
  set_count net_fails 5
  watch
  grep -qx "systemctl restart NetworkManager" "$CALLS"
  ! grep -q "systemctl reboot" "$CALLS" || false
}

@test "no internet: reboots on check 24" {
  tailscale_state Running false
  export HTTP_CODE=000
  set_count net_fails 23
  watch
  grep -qx "systemctl reboot" "$CALLS"
}

@test "tailscaled not responding counts as tailnet offline" {
  rm -f "$TS_STATUS"
  watch
  grep -qx "status 1" "$CALLS"
}

@test "needs login: sends 2 and doesn't restart anything" {
  tailscale_state NeedsLogin false
  set_count ts_fails 5
  watch
  grep -qx "status 2" "$CALLS"
  ! grep -q "systemctl" "$CALLS" || false
}

@test "stopped: runs tailscale up with the provisioned settings" {
  tailscale_state Stopped false
  watch
  grep -qx "tailscale up --reset --ssh --advertise-exit-node" "$CALLS"
  grep -qx "tailscale set --auto-update" "$CALLS"
}
