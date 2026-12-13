# Verification at the setup site

Run these after provisioning and the admin console steps. Commands marked "Client" run on your computer. "Pi" commands run over SSH: `ssh <user>@exit-node`.

When the Pi and your computer are on the same network, they share a public IPv4 address, so an IP change can't show up. For the IP and direct-connection tests, put your computer on a phone hotspot. That makes it a remote client, the same as it will be once the Pi is installed elsewhere.

## 1. Baseline report

Pi:

```
sudo exitnode-diag
```

Check that the report shows:

- backend state `Running`, online `true`, key expiry `disabled`
- advertised routes `0.0.0.0/0 ::/0`, and "exit node: approved"
- both forwarding values `1`
- `rx-udp-gro-forwarding: on` on wlan0 if the driver supports it, and on eth0 while Ethernet is connected. The setting is part of the Ethernet profile, so eth0 shows `off` with no cable in.
- the Wi-Fi country you set, and RuntimeWatchdogUSec `15s`
- throttled `0x0`, read-write root, no SD errors
- no lines under "Watch timer", which means every check passed. If the timer restarted tailscaled while Tailscale was fine, `Self.Online` isn't reliable on this version, and the watch script needs a different check.

## 2. Direct connection, not DERP

Client, on the hotspot (or, once the Pi is installed, on any other network), with Tailscale running:

```
tailscale ping exit-node
```

"pong from exit-node ... via 1.2.3.4:41641" is a direct connection. "via DERP(<region>)" is a relay. The first ping or two often go via DERP while the connection is set up, so look at the last line.

```
tailscale status
```

The `exit-node` line shows `direct` or `relay "<region>"` while traffic is flowing.

This shows only that the setup site's network allows a direct connection. Once the Pi is installed, repeat it from a client on another network (see the README).

## 3. Public IP changes, IPv4 and IPv6

Client, on the hotspot (or, once the Pi is installed, on any other network), exit node off:

```
curl -4 https://ifconfig.co/json
```

```
curl -6 https://ifconfig.co/json
```

This shows the address of the network you're on, such as the mobile carrier's. Turn the exit node on:

```
tailscale set --exit-node=exit-node
```

Run both `curl` commands again. Both should now show the Pi's internet provider: the same IPv4 as the Pi's diag report, and an IPv6 address from that provider's range.

If `curl -6` shows your own network's IPv6 with the exit node on, that's a leak. If it fails with the exit node on, the Pi's network has no IPv6 and the client sends IPv6 nowhere, which is fine.

In a browser with the exit node on, check https://browserleaks.com/ip and https://browserleaks.com/webrtc. No address from your own network should appear.

Turn the exit node off afterwards:

```
tailscale set --exit-node=
```

## 4. Throughput

Client, on the same network or the hotspot: run a speed test once with the exit node off and once with it on.

At the setup site the result shows what the Pi itself can carry. Once installed, the limit is the install site's upload speed, because the Pi's upload is your download.

## 5. Recovery

For each test, have the client on the hotspot with the exit node on and a ping running, so you can see how long traffic stops:

```
ping 1.1.1.1
```

| Test | How | Expected |
|---|---|---|
| Reboot | Pi: `sudo reboot` | Traffic resumes within about 2 minutes, with no change on the client. |
| Cold power cycle | Pull the power cable for 10 seconds, plug it back in. | Same as the reboot. |
| Router reboot | Power-cycle the router. | The Pi rejoins once the router is back. |
| Ethernet plugged in | Start on Wi-Fi only, then plug in Ethernet. | After a few seconds, `exitnode-diag` shows the IPv4 default route on `eth0` and `rx-udp-gro-forwarding: on` for eth0. Traffic continues. |
| Ethernet unplugged | Unplug Ethernet. | Traffic moves back to `wlan0` within seconds. |
| Boot on Wi-Fi only | Power off, unplug Ethernet, power on. | The Pi comes up on its Wi-Fi profile (`exitnode-wifi-1`). |
| Boot on Ethernet only | With Ethernet in, Pi: `sudo nmcli connection modify exitnode-wifi-1 connection.autoconnect no && sudo reboot`. Afterwards: `sudo nmcli connection modify exitnode-wifi-1 connection.autoconnect yes && sudo nmcli connection up exitnode-wifi-1`. | The Pi comes up on `exitnode-eth` alone, and traffic resumes. Wi-Fi is never tried, so this doesn't test a Wi-Fi profile that fails to connect, such as after a password change. |
| tailscaled stopped | Pi: `sudo systemctl stop tailscaled` (over the LAN, `ssh <user>@exit-node.local`, because this cuts Tailscale SSH). | Within 10 to 15 minutes the watch timer restarts it. The dashboard shows status 1 for those checks, then 0. |
| Kernel panic | Pi: `sudo sh -c 'echo c > /proc/sysrq-trigger'` | The Pi reboots by itself about 10 seconds later (`kernel.panic = 10`). |
| Power off long enough to alert | Pull the power for more than 20 minutes. | The `exitnode-exit-node-missing` alarm emails you, then emails again once the Pi is back. |

The watchdog setting was already read back in step 1. A userspace hang can't be triggered safely, so there's no live test for it.

## 6. Updates

Pi:

```
sudo unattended-upgrade --dry-run --debug 2>&1 | grep -i 'allowed origins'
```

The list should include Debian, Debian-Security, the `-updates` suite, and Raspberry Pi Foundation.

```
apt-config dump | grep -i automatic-reboot
```

This should show `Automatic-Reboot "true"` and the reboot time.

## 7. Before the Pi leaves the setup site

At the install site, the Pi should only need to be plugged in, so it leaves already set up to get online there, over Ethernet or the install site's Wi-Fi.

1. In `secrets/exitnode.env`, set `WIFI_COUNTRY` to the install site's country if it differs, and add the install site's Wi-Fi as a `WIFI_<n>_SSID` and `WIFI_<n>_PSK` pair, unless the Pi will use only Ethernet there. Re-run provisioning (IMAGING.md step 5).
2. Reboot, and check that the report shows the install site's country and that the Pi still connects.
3. If you added the install site's Wi-Fi, check that its profile exists with the right network name, with `<n>` the number of its `WIFI_<n>_SSID`:

```
nmcli -f connection.id,802-11-wireless.ssid connection show exitnode-wifi-<n>
```

4. Make the same changes in `secrets/exitnode-spare.env`, the install site's `WIFI_COUNTRY` and Wi-Fi, then provision and test the spare card as in [SPARE-CARD.md](SPARE-CARD.md) and put the main card back.
5. Power off with `sudo poweroff`.
