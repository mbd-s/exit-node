# Runbook

A Raspberry Pi at the install site runs Tailscale as an exit node. Devices that use it reach the internet through that site's connection. The examples use `exit-node` for the main card's machine name and `exit-node-spare` for the spare's.

Setup is in [docs/IMAGING.md](docs/IMAGING.md). This file covers daily use, keeping it running, and fixing it.

## Using the exit node

In the Tailscale app, open the exit node menu and pick `exit-node`. To stop, pick None. Turn on "Allow Local Network Access" in the same menu to keep reaching printers and other devices on the local network while connected.

From the command line:

```
tailscale set --exit-node=exit-node
```

```
tailscale set --exit-node=
```

To check the IP that sites see:

```
curl https://ifconfig.co/json
```

While the exit node is on, all DNS lookups also go through the Pi.

If the Pi goes down while a device has it selected, that device has no internet at all, on any network, until the exit node is turned off. Pick None, or run `tailscale set --exit-node=`.

If the spare card is in use, pick `exit-node-spare` instead.

## Adding and removing a person

People get access through sharing, so they can use the exit node and nothing else on your tailnet.

- **Add:** they create a free Tailscale account and install the app. In the admin console, open Machines, then `exit-node`, then the `...` menu, then Share. Turn on "Allow use as an exit node" and send the invite. Share `exit-node-spare` the same way, so a card swap doesn't cut them off.
- **Remove:** open Share on each machine and remove them.

## Monitoring

**CloudWatch** emails you when the Pi stops reporting or reports a problem. Every 5 minutes the watch timer sends a status code: 0 when the Pi is connected to the tailnet, 1 when the tailnet is offline but the internet works, and 2 when Tailscale needs a login. One alarm fires after 20 minutes with no status (the Pi is off or the site has no internet), and another after 10 minutes of a status above 0. Both email again when they clear. The spare's alarms stay switched off while it's stored. Setup, testing, and switching the alarms after a card swap are in [docs/MONITORING.md](docs/MONITORING.md).

**Self-heal** (the `exitnode-watch` timer, every 5 minutes) handles these cases:

| Condition | Action |
|---|---|
| `tailscale down` was run | `tailscale up` with the provisioned settings |
| Internet up, tailnet offline | Restart tailscaled after 10 and 20 minutes, reboot after 30 minutes |
| No internet | Restart NetworkManager after 30 minutes, reboot after 2 hours |
| Kernel hang | Hardware watchdog resets the Pi within 15 seconds |
| Kernel panic | Reboot after 10 seconds |

The watch timer reboots the Pi at most once every 12 hours. It can't fix a logged-out node, which shows as `NeedsLogin`. With key expiry disabled, that only happens if the machine was removed from the tailnet.

## Diagnostics

```
ssh -t <user>@exit-node sudo exitnode-diag
```

The report covers Tailscale state and peers (direct or relay), netcheck, forwarding and approved routes, the public IPv4 and IPv6 as seen from the Pi, the active interface and Wi-Fi signal, temperature and throttling, disk use, read-only state, SD errors, recent boots and updates, and recent warnings from the watch timer and tailscaled.

To read the end of the previous boot, which is useful after an unexpected reboot:

```
ssh -t <user>@exit-node 'sudo journalctl -b -1 -n 80 --no-pager'
```

## When the Pi is unreachable

Check these first:

1. **CloudWatch:** which alarm fired tells you how it went down. "Missing" means the Pi is off or has no internet; "unhealthy" with value 1 means the internet works but Tailscale doesn't. The `exitnode` dashboard shows when the last status arrived.
2. **Admin console:** the machine's "last seen" time.
3. **Is the site's internet up?** If it's out, wait. The Pi reconnects by itself, and the watch timer restarts its network after 30 minutes.
4. **More than 2 hours down with the site's internet working:** the watch timer would already have rebooted the Pi if it were running. Power-cycle it: unplug its power for 10 seconds and plug it back in.
5. **Still down after a power cycle:** swap in the spare card, then pick `exit-node-spare` on each client. If the site's Wi-Fi changed since the spare was provisioned, also connect the Pi to the router with a network cable, because the spare only knows the old Wi-Fi.

## Troubleshooting by symptom

### The Pi shows offline in the admin console

1. Work through "When the Pi is unreachable" above.
2. Checks at the Pi, in this order: the lights, the power cable, whether the site's Wi-Fi works, restarting the router, a cold power cycle of the Pi, the network cable, and the card swap.
3. If it came back after a power cycle, read the previous boot's log, and check `exitnode-diag` for under-voltage (a faulty power supply or cable) and SD errors.

### The Pi is online but traffic through it fails

1. **Client:** is the exit node actually selected? `tailscale status` on the client shows `; exit node` on the `exit-node` line. Try turning it off and on again.
2. **Route approval:** `exitnode-diag` should show "exit node: approved". If not, approve it again in the admin console (Edit route settings).
3. **Forwarding:** both forwarding values should be `1`. If not, re-run `provision.sh`.
4. **The Pi's own internet:** the public IP section of `exitnode-diag` should show the install site's address. If it's empty, the Pi has no internet even though it reaches the tailnet. Look at the Wi-Fi signal and the network section.
5. **A shared user:** the share needs "Allow use as an exit node". If you shared without it, share again with it turned on.

### It's slow

1. **Relay instead of direct:** `tailscale ping exit-node` from the client. "via DERP" for more than the first ping or two means the traffic is relayed, which is slower. The cause is usually the router at one end. Turning on UPnP on the install site's router helps.
2. **The install site's upload speed:** the Pi sends everything a client downloads, so the client's speed is capped by that connection's upload. Many internet plans upload far less than they download. Run a speed test with the exit node off and on to compare.
3. **Wi-Fi:** a signal below about 50 in `exitnode-diag` limits speed. Ethernet fixes it.
4. **Thermal throttling:** `exitnode-diag` reports it under Hardware. If it shows up, the Pi needs more airflow: move it out of an enclosed space, or add a fan or heatsink.

### SD card corruption

Signs: `exitnode-diag` shows a read-only root, or `mmc`, `I/O error`, or `EXT4-fs error` lines; updates fail; or the Pi reboots and doesn't come back.

1. If the Pi is still reachable, read the report and the previous boot's log to confirm it's the card.
2. Swap in the spare card, and switch the clients to `exit-node-spare`. If the site's Wi-Fi changed since the spare was provisioned, also connect the Pi to the router with a network cable.
3. Switch the alarms to the spare ([docs/MONITORING.md](docs/MONITORING.md), "After a card swap").
4. Image and provision a new card as the next spare ([docs/SPARE-CARD.md](docs/SPARE-CARD.md)). Delete the dead machine in the admin console first if the new spare will reuse its name.

## Updates

- **Debian and Raspberry Pi packages:** unattended-upgrades installs them daily and reboots at `REBOOT_TIME` (the Pi's local time) when an update needs it.
- **Tailscale:** updates itself (`tailscale set --auto-update`), about a week after each release.
- **Major OS versions** (the next one after Trixie): Raspberry Pi doesn't support in-place upgrades between major versions. A failed upgrade on an unattended Pi can only be recovered at the Pi, so don't upgrade remotely. At the Pi, image a new card with the new version, provision it, test it, and swap it in, keeping the old card as the spare until the new one has run for a while. Trixie came out in October 2025 and gets Debian security updates until 2028, then LTS until 2030.

## Routine maintenance

**Quarterly, about 10 minutes:**

- Run `exitnode-diag`. Check the temperature, that throttled is `0x0`, disk use, SD errors, and that updates are recent.
- Check the `exitnode` dashboard for unexplained gaps or non-zero values, and that only the running card's alarms are switched on.
- In the admin console, check that both machines still show key expiry disabled, and that any shares are still in place.
- From a client with the exit node on, check that `curl https://ifconfig.co/json` shows the install site's internet provider.

**SD cards:** replace a card after any SD error in the report. Otherwise, the write load here is low enough that the cards should last for years; as a precaution, replace both cards about every 3 years.

**When you're at the Pi:** check the cables and dust, and if the router at the site changed, repeat the direct-connection and IPv6 checks from docs/VERIFY.md from a client afterwards.
