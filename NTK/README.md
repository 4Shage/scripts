# NTK: VM setup script

`setup-vm.sh` prepares an Ubuntu Server VM for labs 1 and 3. Run it on each VM.

## Requirements

- Ubuntu Server LTS installed (lab 1), user `pracus`
- Two network adapters: 1 = `wan` (Default Switch), 2 = `lan` (`lan switch`)
- Internet access on the first adapter

## Download

Replace `main` with your branch name if it differs.

```bash
sudo apt install -y curl
curl -fLO https://raw.githubusercontent.com/4Shage/scripts/main/NTK/setup-vm.sh
chmod +x setup-vm.sh
```

Or clone the repository:

```bash
sudo apt install -y git
git clone https://github.com/4Shage/scripts.git
cd scripts/NTK
chmod +x setup-vm.sh
```

## Usage

Run as `pracus`, without `sudo`:

```bash
./setup-vm.sh <role> [--clone]
```

| Role     | Address        | Extra account                  |
|----------|----------------|--------------------------------|
| `hawk`   | 172.31.0.200   | none                           |
| `klient` | 172.31.0.100   | `leniuch` (Jan Kowalski)       |
| `serwer` | 172.31.0.101   | none                           |
| `ca`     | 172.31.0.211   | `szef` (Adam Malinowski)       |

Examples:

```bash
./setup-vm.sh hawk
./setup-vm.sh klient --clone
```

Use `--clone` for machines copied from another VM. It also resets:

- `machine-id`
- the `pracus` password salt
- SSH host keys

Reboot when finished:

```bash
sudo reboot
```

## What the script does

1. Updates the system and installs `aptitude`, `mc`, `git`, `vim`, `curl`, `bash-completion`
2. Installs `yq` with bash completion
3. Installs McFly and adds it to `~/.bashrc`
4. Configures Vim (vim-plug, `~/.vim/vimrc`, ayu theme)
5. Prefers IPv4 in `/etc/gai.conf`
6. Extends the LVM volume to the full disk size, if there is free space
7. Sets the hostname, `/etc/hostname` and `/etc/hosts`
8. Writes netplan files: `20-wan-config.yaml` (DHCP) and `10-lan-config.yaml` (static IP); old files get `.old`
9. Creates the role account (`klient` and `ca` only)

## Verification

```bash
hostname -f
ip address
yq --version
cat /var/lib/dbus/machine-id
```

With `--clone`, `machine-id` must differ between machines.

## Notes

- NICs are detected by order: first = `wan`, second = `lan`.
- If you are connected over SSH via `wan`, the session may drop after the netplan change. Reboot the VM.
- Accounts get the lab passwords (`pwleniuch`, `pwszef`, `pwpracus`). Change them out
- side the lab environment.
