# Tailscale admin console steps

All steps are at https://login.tailscale.com/admin/machines. Repeat steps 1 to 3 for `exit-node-spare` after provisioning the spare card.

## 1. Approve the exit node

Machines, then `exit-node`, then the `...` menu, then Edit route settings. Check "Use as exit node" and save.

To check it: the machine shows an "Exit Node" badge, and `sudo exitnode-diag` reports "exit node: approved".

## 2. Disable key expiry

Machines, then `exit-node`, then the `...` menu, then Disable key expiry.

Without this, the node key expires after 180 days by default, and the Pi drops off the tailnet until someone logs it in again, which can't be done remotely. To check it: `exitnode-diag` shows "key expiry: disabled".

## 3. Optional: share the Pi

Each person you share it with needs a free Tailscale account of their own and the Tailscale app on their device.

Machines, then `exit-node`, then the `...` menu, then Share. Turn on "Allow use as an exit node", then send the invite link or email. Once they accept, `exit-node` shows up in their app as an exit node they can pick.

A shared machine doesn't count toward the plan's 6 users, and they can reach only this one machine. Sharing the spare is a separate share.

To revoke access, open Share on the same machine and remove them.

## Tailscale SSH

The default policy lets you SSH into your own machines in "check" mode. The first connection opens a browser to confirm your login, and the confirmation lasts 12 hours. Tailscale SSH doesn't apply to any people you share the Pi with.

## Not used

- **Inviting users:** an invited user counts toward the 6 users, and under the default policy can reach every device on the tailnet. Sharing is enough for using the exit node.
- **Tags:** a tagged machine has key expiry off by default, but tagging changes who can SSH into it. Disabling key expiry on the untagged machine is simpler.
