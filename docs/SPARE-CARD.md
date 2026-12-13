# Spare card

The spare is a second card, imaged and provisioned the same way as the main one but as its own Tailscale machine, `exit-node-spare`. With key expiry disabled, it stays in the tailnet while it's stored and comes straight back when it boots, and its own name in the admin console shows which card is running. After a swap, clients pick `exit-node-spare` instead of `exit-node`, and anyone the main card is shared with needs the spare shared too. (A byte copy of the main card would keep the name `exit-node`, but it would share the main card's Tailscale identity, so the two could never be online at the same time, and it couldn't be tested without taking over as the main machine.)

## Preparing it

1. Image the second card as in [IMAGING.md](IMAGING.md), with hostname `exit-node-spare`.
2. Copy `secrets/exitnode.env` to `secrets/exitnode-spare.env`, point its AWS key references at the spare's own 1Password item ([MONITORING.md](MONITORING.md), step 7), and provision the spare with that file. Use `exitnode-spare.env` in place of `exitnode.env` in the provisioning commands.
3. Do the admin console steps for `exit-node-spare`: approve the exit node, disable key expiry, and share it if the main card is shared.
4. Run the verification steps with the spare in the Pi.
5. Power off with `sudo poweroff`, take the card out, and label it "SPARE".

The spare's CloudWatch alarms stay switched off while it's stored. When it's swapped in, switch the alarms over ([MONITORING.md](MONITORING.md), "After a card swap").

## After a swap

The spare boots with old packages. unattended-upgrades installs the backlog on its first daily run and reboots at the configured time if needed, and Tailscale updates itself. To catch up at once instead, re-run provisioning with the installed settings. It holds tailscale back during the upgrade, so the Tailscale SSH session survives:

```
ssh -t <user>@exit-node-spare 'cd exitnode && sudo ./provision.sh && sudo reboot'
```

Then reimage the faulty card, or a new one, as the next spare. Name it `exit-node` again only after deleting the old `exit-node` machine in the admin console. Otherwise give it a new name.
