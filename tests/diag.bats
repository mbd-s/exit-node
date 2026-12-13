#!/usr/bin/env bats

load helper

setup() {
  source "$REPO/pi/diag.sh"
}

@test "throttled 0x0 reports nothing wrong" {
  run describe_throttled 0x0
  [ "$output" = "no throttling or under-voltage since boot" ]
}

@test "throttled flags are decoded per bit" {
  run describe_throttled 0x50005
  [ "${lines[0]}" = "! under-voltage now" ]
  [ "${lines[1]}" = "! throttled now" ]
  [ "${lines[2]}" = "! under-voltage since boot" ]
  [ "${lines[3]}" = "! throttled since boot" ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "a read-only root mount is flagged" {
  run describe_root_mount "ro,noatime"
  [[ $output == "! root filesystem is READ-ONLY"* ]]
}

@test "errors=remount-ro doesn't count as read-only" {
  run describe_root_mount "rw,noatime,errors=remount-ro"
  [ "$output" = "root filesystem is read-write" ]
}

@test "sd_errors keeps SD and filesystem errors and drops the rest" {
  run sd_errors <<'LOG'
mmc0: error -110 whilst initialising SD card
brcmfmac: wlan0 connected
EXT4-fs error (device mmcblk0p2): ext4_find_entry
usb 1-1: new high-speed USB device
 mmcblk0: p2 size 62333952 extends beyond EOD, truncated
LOG
  [ "${#lines[@]}" -eq 3 ]
  [[ ${lines[0]} == "mmc0: error -110"* ]]
  [[ ${lines[1]} == "EXT4-fs error"* ]]
  [[ ${lines[2]} == *"extends beyond EOD"* ]]
}

@test "sd_errors drops the card detection and mount lines of a normal boot" {
  run sd_errors <<'LOG'
Dec 09 15:29:16 exit-node kernel: mmc1: CQHCI version 5.10
Dec 09 15:29:16 exit-node kernel: mmc0: SDHCI controller on 1000fff000.mmc [1000fff000.mmc] using ADMA 64-bit
Dec 09 15:29:16 exit-node kernel: mmc0: new UHS-I speed SDR104 SDHC card at address aaaa
Dec 09 15:29:16 exit-node kernel: mmcblk0: mmc0:aaaa SN32G 29.7 GiB
Dec 09 15:29:16 exit-node kernel:  mmcblk0: p1 p2
Dec 09 15:29:16 exit-node kernel: mmcblk0: mmc0:aaaa SN32G 29.7 GiB (quirks 0x00004000)
Dec 09 15:29:16 exit-node kernel: mmc1: new UHS-I speed DDR50 SDIO card at address 0001
Dec 09 15:29:16 exit-node kernel: EXT4-fs (mmcblk0p2): mounted filesystem 752ef9bc ro with ordered data mode. Quota mode: none.
Dec 09 15:29:17 exit-node kernel: EXT4-fs (mmcblk0p2): re-mounted 752ef9bc r/w.
Dec 09 15:29:17 exit-node systemd-journald[286]: File /var/log/journal/0f10/system.journal corrupted or uncleanly shut down, renaming and replacing.
LOG
  [ -z "$output" ]
}

@test "exit node approval is read from the approved routes" {
  exit_node_approved <<<'{"Self":{"AllowedIPs":["100.1.2.3/32","0.0.0.0/0","::/0"]}}'
  ! exit_node_approved <<<'{"Self":{"AllowedIPs":["100.1.2.3/32"]}}' || false
  ! exit_node_approved <<<'{}' || false
}

@test "peer paths show direct, relay, and offline peers correctly" {
  run peer_paths <<'JSON'
{"Peer":{
  "a":{"HostName":"mac","Online":true,"CurAddr":"1.2.3.4:41641","Relay":"xyz","ExitNode":true},
  "b":{"HostName":"phone","Online":true,"CurAddr":"","Relay":"xyz","ExitNode":false},
  "c":{"HostName":"old","Online":false,"CurAddr":"","Relay":"nyc","ExitNode":false}}}
JSON
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = $'mac\tdirect 1.2.3.4:41641\tExitNode=true' ]
  [ "${lines[1]}" = $'phone\trelay/idle xyz\tExitNode=false' ]
}
