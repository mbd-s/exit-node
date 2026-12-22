# Raspberry Pi Tailscale exit node

A Raspberry Pi running as a [Tailscale](https://tailscale.com) exit node at another location, so a device anywhere can use that location's internet connection and public IP address. It's built to run unattended, potentially at a site that's hard to get to: it recovers from power cuts, reboots, and network drops on its own, and reports its status to CloudWatch.

It's designed to be set up and tested at one site (the setup site), then installed at another (the install site).

## Design

- **Hardware:** a Raspberry Pi 5 (1 GB of RAM or more), a power supply, a case with a fan, two microSD cards (a main card and a spare), and an Ethernet cable.
- **OS:** Raspberry Pi OS Lite, 64-bit (Debian 13 "Trixie").
- **Tailscale:** an exit node on the free Personal plan. Tailscale's NAT traversal, with a relay as fallback, works behind most routers, so there's no port forwarding, DDNS, or self-hosted WireGuard.
- **Clients** pick the exit node in their Tailscale app. There's no router-level setup.
- **Network:** Ethernet when plugged in, otherwise Wi-Fi. Both stay connected, so Wi-Fi takes over within seconds if the cable comes out. The Pi can know several Wi-Fi networks, typically the setup site's and the install site's.
- **Self-healing:** a systemd timer restarts Tailscale or the network when they're stuck, and reboots as a last resort. The hardware watchdog and a panic reboot cover hangs.
- **Monitoring:** the Pi sends a status code to CloudWatch every 5 minutes, and alarms email you when it stops or reports a problem. The AWS side is OpenTofu, applied by GitHub Actions through OIDC roles.
- **Spare card:** provisioned and tested as its own Tailscale machine, ready to swap in if the main card fails.
- **Provisioning** is run by hand. CI never deploys to the Pi, because that would give CI root on a machine that's potentially hard to reach, and a bad run would go out on its own.
- **Remote access** is Tailscale only. When Tailscale is down but the internet works, recovery is the self-healing timer, a power cycle, or the spare card.

## Notes from the Raspberry Pi and Tailscale docs

- **Raspberry Pi Imager 2.x is required.** For Trixie images, Imager writes its settings as cloud-init files. Imager 1.x doesn't understand that format, and Wi-Fi and SSH settings silently don't apply. Imager takes one Wi-Fi network; the provisioning script adds the rest.
- **`tailscale set` replaces most `tailscale up` flags.** The script logs in once with `tailscale up`, then applies `--advertise-exit-node`, `--ssh`, and `--auto-update` with `tailscale set`, which is safe to re-run.
- **UDP GRO tuning** for exit nodes needs kernel 6.2+ and Tailscale 1.54+. On NetworkManager it's persisted per connection profile, so the script sets it on each profile where the driver allows it.
- **Sharing vs. inviting:** sharing the Pi to someone else's tailnet with "Allow use as an exit node" gives them that one machine and doesn't count toward the plan's user limit. Inviting them does both.
- **In-place OS major upgrades aren't supported** by Raspberry Pi. A new major version means a freshly imaged card, swapped in at the Pi.
- **Watchdog:** systemd only uses the hardware watchdog when `RuntimeWatchdogSec` is set, and the Pi's maximum is about 15 s.
- **Wi-Fi country:** the regulatory domain decides which channels the Pi can use. If the setup and install sites are in different countries, switch it before the Pi leaves the setup site.
- **Power:** a Pi 5 boots on its own when power returns.

## Setting up, in order

Where a step can be checked, it says how to tell it's done, so you can pick up where you left off.

1. **Monitoring and access keys** ([docs/MONITORING.md](docs/MONITORING.md), "First setup"). Done when:
   - `aws cloudwatch describe-alarms --alarm-name-prefix exitnode` lists both cards' alarms.
   - `aws sns list-subscriptions --query "Subscriptions[?contains(TopicArn, 'exitnode-alerts')].SubscriptionArn" --output text` shows an ARN, not `PendingConfirmation`.
   - `aws iam list-access-keys --user-name exitnode-pi` shows one key per card, each stored in 1Password.
2. **Settings files** ([docs/IMAGING.md](docs/IMAGING.md), step 5, and [docs/SPARE-CARD.md](docs/SPARE-CARD.md), step 2). Done when `secrets/exitnode.env` and `secrets/exitnode-spare.env` exist, with `WIFI_COUNTRY` set for the setup site and a 1Password reference for every secret. The install site's Wi-Fi can wait until step 7: leave its `WIFI_<n>` lines empty, or give its 1Password item a placeholder password of 8 to 63 characters, because NetworkManager rejects a shorter or longer one and provisioning stops.
3. **Image both cards** ([docs/IMAGING.md](docs/IMAGING.md), steps 1 to 3). This needs the cards and a card reader, but not the Pi.
4. **First boot, provisioning, and the admin console for the main card** ([docs/IMAGING.md](docs/IMAGING.md), steps 4 and 5, which include [docs/ADMIN-CONSOLE.md](docs/ADMIN-CONSOLE.md)). Done when:
   - `ssh -t <user>@exit-node sudo exitnode-diag` shows key expiry disabled and the exit node approved.
   - `ssh <user>@exit-node ls exitnode` doesn't list `exitnode.env`, the filled-in copy with the secrets.
   - `ssh <user>@exit-node nmcli -f NAME,TYPE connection show` lists no Wi-Fi profile other than `exitnode-wifi-<n>`.
   - If you share the Pi, the admin console shows `exit-node` shared. The command line can't show shares.
5. **Tests at the setup site** ([docs/VERIFY.md](docs/VERIFY.md), sections 1 to 6).
6. **Spare card** ([docs/SPARE-CARD.md](docs/SPARE-CARD.md), "Preparing it", from step 2, since the card is already imaged). Done when, before it's stored, `ssh -t <user>@exit-node-spare sudo exitnode-diag` shows key expiry disabled and the exit node approved, and, if you share the Pi, the admin console shows `exit-node-spare` shared. Once stored, `tailscale status` lists it as offline.
7. **Before the Pi leaves the setup site** ([docs/VERIFY.md](docs/VERIFY.md), section 7). Only the install site's Wi-Fi changes, and the country if it differs; the spare is re-provisioned, not prepared again. Done when `exitnode-diag` on each card shows the install site's country, and `nmcli` shows the install site's real network name, unless the Pi will use only Ethernet there.
8. **At the install site** ("On-site tasks at the install site", below).
9. **Running it** ([RUNBOOK.md](RUNBOOK.md)).

## On-site tasks at the install site

At the install site, the Pi should only need to be plugged in: everything that needs the repo happens before it leaves the setup site ([docs/VERIFY.md](docs/VERIFY.md), section 7). The checks below need only a device with the Tailscale app.

- Plug in Ethernet if the router has a free port, or add a small switch.
- Check whether the router hands out IPv6, and whether UPnP or NAT-PMP is on (it helps Tailscale connect directly instead of relaying).
- Check the whole path from a device on another network, such as a phone on mobile data: pick `exit-node` as the exit node in the Tailscale app, and open https://ifconfig.co in the browser. It should show the install site's internet provider. If it shows Cloudflare, Akamai, or Fastly instead, a privacy relay on the device is probably on: turn it off and check again.
- With the phone still on mobile data, check that the connection is direct: in the Tailscale app, long-press `exit-node` and choose Ping. It shows whether the connection is direct or relayed. A relayed connection works, but it's slower. The check before the Pi left tested the setup site's network, not the install site's.
- With the exit node still on, open https://browserleaks.com/ip in the phone's browser. No address from the mobile carrier should appear, IPv4 or IPv6.
- If `exit-node` doesn't come online within about 5 minutes, connect it to the router with a network cable if it's on Wi-Fi, then unplug its power for 10 seconds and plug it back in. If it still doesn't come online, swap in the spare card and pick `exit-node-spare`.
- Later, from a computer on another network, you can repeat the checks in [docs/VERIFY.md](docs/VERIFY.md) (sections 2 and 3).
- Check that the router itself comes back on its own after a power cut.

## More than one exit node

Each exit node is a Pi with its own main and spare card, at its own site. The docs use `exit-node` and `exit-node-spare` as example names. For another node, pick another pair, such as `exit-node-2` and `exit-node-2-spare`, and go through the setup steps again with those names. Each card gets its own settings file in `secrets/` and its own 1Password item for its AWS key, so name both after the card, such as `secrets/exit-node-2.env` and `exit-node-2-aws`. Add each card to `infra/monitoring/hosts.auto.tfvars` for its own alarms and dashboard line, and share each machine with the people who'll use it.

The nodes share the rest of the AWS setup: the SNS topic, the dashboard, the CI roles, and the IAM user the cards send their status with. An IAM user can hold only two access keys, and one node's two cards use both. A second node needs a second IAM user in `infra/bootstrap/main.tf`, and `bin/create-access-key` needs to take the user's name, since it uses `exitnode-pi`.

## Files

- [docs/IMAGING.md](docs/IMAGING.md): imaging a card and running the provisioning script.
- [docs/ADMIN-CONSOLE.md](docs/ADMIN-CONSOLE.md): approving the exit node, disabling key expiry, sharing.
- [docs/VERIFY.md](docs/VERIFY.md): tests at the setup site, and steps before the Pi leaves it.
- [docs/SPARE-CARD.md](docs/SPARE-CARD.md): preparing and using the spare card.
- [docs/MONITORING.md](docs/MONITORING.md): setting up and using the monitoring.
- [RUNBOOK.md](RUNBOOK.md): daily use, troubleshooting, maintenance.
- `pi/provision.sh`: idempotent provisioning, run on the Pi with sudo.
- `pi/exitnode-watch`: self-healing and the CloudWatch status report, run every 5 minutes by a systemd timer.
- `pi/diag.sh`: the diagnostics report, installed as `exitnode-diag`.
- `pi/exitnode.env.example`: settings template. Your copy goes in `secrets/`, which git ignores, and refers to secrets in 1Password instead of holding them.
- `bin/create-access-key`: creates a card's AWS access key straight into 1Password, run on your computer.
- `infra/bootstrap`: OpenTofu for GitHub Actions' AWS roles and the Pis' IAM user, applied by hand. It expects the account's state bucket and GitHub OIDC provider to exist already.
- `infra/monitoring`: OpenTofu for the CloudWatch alarms, SNS email, and dashboard, applied by CI on merge to `main`.
- `tests/`: bats tests for the scripts.
