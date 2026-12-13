# Imaging and first boot

Do this at the setup site for both cards: the main card (hostname `exit-node`) and the spare (`exit-node-spare`). See [SPARE-CARD.md](SPARE-CARD.md). The examples use those hostnames; use your own consistently.

## 1. Install Raspberry Pi Imager 2.x

With Homebrew:

```
brew install --cask raspberry-pi-imager
```

Or download it from https://www.raspberrypi.com/software/. Imager 1.x doesn't understand the cloud-init format that Trixie images use, and its Wi-Fi and SSH settings won't apply.

In Imager's App Options, turn off "Enable anonymous statistics (telemetry)" and save.

## 2. Choose device, OS, and storage

1. **Device:** Raspberry Pi 5.
2. **OS:** Raspberry Pi OS (other), then Raspberry Pi OS Lite (64-bit).
3. **Storage:** the microSD card. Keep "Exclude system drives" selected.

## 3. Customization

| Page | Setting |
|---|---|
| Hostname | `exit-node` (spare: `exit-node-spare`) |
| Localization | Pick the capital city of the country you're setting up in: it also sets the Wi-Fi regulatory domain, and there's no separate field for that. Then set the time zone to the install site's, so automatic reboots happen at the intended local time. The keyboard layout doesn't matter on a headless Pi. |
| User | A username of your choice. Set a long random password and store it in a password manager. SSH won't accept it, but `sudo` asks for it, and local console login and recovery need it. That's why every command here that runs `sudo` over SSH uses `ssh -t`: without a terminal, `sudo` can't ask for the password and fails. |
| Wi-Fi | The setup site's network, unless you'll use Ethernet there. The provisioning script adds the others. |
| Remote access | Enable SSH, choose "Use public key authentication", and add your ed25519 public key with Browse. |
| Raspberry Pi Connect | Off. |

Write the card.

## 4. First boot

1. Put the card in the Pi, then connect the power, and Ethernet if you're using it.
2. Wait about 3 minutes. The first boot expands the filesystem and applies the customization.
3. Connect:

```
ssh <user>@exit-node.local
```

If `.local` doesn't resolve, find the Pi's IP in the router's client list.

## 5. Provision

On your computer, in the repo:

1. Copy `pi/exitnode.env.example` to `secrets/exitnode.env` and fill it in. Set `WIFI_COUNTRY` for the setup site. Keep the Wi-Fi passwords, the AWS secret key, and the Tailscale auth key in 1Password, and put only their secret references in the file, so it holds no secrets. Set up the CloudWatch monitoring first, which stores this card's AWS access key in 1Password ([MONITORING.md](MONITORING.md)).
2. Copy the scripts to the Pi, then fill in the secrets with `op inject` and write the result straight to the Pi, so the filled-in file never exists on your computer:

```
rsync -a pi/ <user>@exit-node.local:exitnode/
```

```
op inject --in-file secrets/exitnode.env | ssh <user>@exit-node.local \
    'umask 077 && cat > exitnode/exitnode.env.new && test -s exitnode/exitnode.env.new && mv exitnode/exitnode.env.new exitnode/exitnode.env || { rm -f exitnode/exitnode.env.new; exit 1; }'
```

   If `op inject` fails, for example because 1Password is locked, the Pi gets no settings file and the command fails.

3. Run the script. It prints a Tailscale login URL; open it in the browser and log in.

```
ssh -t <user>@exit-node.local 'cd exitnode && sudo ./provision.sh exitnode.env'
```

4. The script installed the settings as `/etc/exitnode/exitnode.env`. Delete the copy in your home directory on the Pi:

```
ssh <user>@exit-node.local rm exitnode/exitnode.env
```

5. Do the admin console steps in [ADMIN-CONSOLE.md](ADMIN-CONSOLE.md), then reboot:

```
ssh -t <user>@exit-node.local sudo reboot
```

6. After the reboot, check the report. From here on the Pi is reachable by its tailnet name.

```
ssh -t <user>@exit-node sudo exitnode-diag
```

7. Once the report shows the Pi on one of the script's profiles (`exitnode-wifi-1` or `exitnode-eth`), remove the Wi-Fi profile Imager created, so the script's profiles are the only ones:

```
ssh -t <user>@exit-node 'cd exitnode && sudo ./provision.sh --remove-imager-wifi && sudo reboot'
```

8. After the reboot, check that the Pi is connected and that no other Wi-Fi profile is left. If the script said it kept a profile because it was in use, run step 7 again.

```
ssh -t <user>@exit-node sudo exitnode-diag
```

```
ssh <user>@exit-node nmcli -f NAME,TYPE connection show
```

To change a setting later, edit `secrets/exitnode.env` and repeat steps 2 to 4. Once the Pi is installed, run them over Tailscale from anywhere, with `exit-node` in place of `exit-node.local`.
