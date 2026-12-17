# NTK: VM setup scripts

Scripts for the "Nowoczesne techniki konteneryzacji" labs (Ubuntu Server VMs on Hyper-V).

| Script         | Purpose                                                                 |
|----------------|-------------------------------------------------------------------------|
| `setup-lab.sh` | Labs 1 and 3: tests every step first, fixes only what fails             |
| `setup-vm.sh`  | Older, simpler script (no tests). Prefer `setup-lab.sh`                 |

## Requirements

- Ubuntu Server LTS installed as in lab 1 (user `pracus`, LVM, OpenSSH)
- Two network adapters: 1 = `wan` (Default Switch), 2 = `lan` (`lan switch`)
- Static MACs set in Hyper-V (lab 3, v1.5 table): `00:15:5d:ff:0N:0X`
- Internet access on the `wan` adapter

| VM       | Address       | N (MAC)  |
|----------|---------------|----------|
| `hawk`   | 172.31.0.200  | 1        |
| `klient` | 172.31.0.100  | 2        |
| `serwer` | 172.31.0.101  | 3        |
| `ca`     | 172.31.0.211  | 4        |

`X` is `01` for `wan` and `02` for `lan`.

## Download

Replace `main` with your branch name if it differs.

```bash
sudo apt install -y curl
curl -fLO https://raw.githubusercontent.com/4Shage/scripts/main/NTK/setup-lab.sh
chmod +x setup-lab.sh
```

Or clone the repository:

```bash
sudo apt install -y git
git clone https://github.com/4Shage/scripts.git
cd scripts/NTK
chmod +x setup-lab.sh
```

## Usage

Run as `pracus`, without `sudo`:

```bash
./setup-lab.sh <hawk|klient|serwer|ca> [base|ssh|all] [--clone] [--check]
```

| Argument  | Meaning                                                                        |
|-----------|--------------------------------------------------------------------------------|
| `base`    | Labs 1 and 3: system, network, tools, accounts (default)                       |
| `ssh`     | Lab 3 SSH certificates                                                         |
| `all`     | `base` and `ssh`                                                               |
| `--clone` | VM copied from hawk: reset `machine-id`, `pracus` password salt, SSH host keys |
| `--check` | Only test, change nothing                                                      |

Examples:

```bash
./setup-lab.sh hawk
./setup-lab.sh klient --clone
./setup-lab.sh ca --check
./setup-lab.sh serwer ssh
```

## Recommended order

1. In Hyper-V: create `hawk`, install Ubuntu (lab 1), set static MACs.
2. On `hawk`: `./setup-lab.sh hawk`, then `sudo poweroff`.
3. In Hyper-V: export `hawk` and import copies as `klient`, `serwer`, `ca` (lab 3, section 4). Set static MACs for each.
4. On each copy: `./setup-lab.sh <role> --clone`, then `sudo reboot`.
5. SSH certificates, in this order:
   1. `./setup-lab.sh ca ssh`
   2. `./setup-lab.sh serwer ssh`
   3. `./setup-lab.sh klient ssh`
6. Verify: `./setup-lab.sh <role> all --check` on every VM.

## Output

```
[ OK ] packages installed
[ .. ] vim: vim-plug, vimrc, ayu theme
[ OK ] vim: vim-plug, vimrc, ayu theme (fixed)
[FAIL] Hyper-V MACs are 00:15:5d:ff:02:01 / 00:15:5d:ff:02:02
       -> set static MACs in Hyper-V (lab 3, task 5)
== 11 ok, 1 fixed, 1 failed ==
```

The exit code is `0` when nothing failed, `1` otherwise.

## What `base` checks and fixes

1. Packages: `openssh-server aptitude mc git vim curl bash-completion cloud-guest-utils`
2. System upgrade
3. Hostname (short name in `/etc/hostname`)
4. `--clone` only: machine-id, `pracus` password salt, SSH host keys
5. Hyper-V MACs (test only)
6. Netplan: `10-lan-config.yaml` (static IP) and `20-wan-config.yaml` (DHCP); other `.yaml` files get `.old`
7. `/etc/hosts` entries and `hostname -f`
8. IPv4 preferred in `/etc/gai.conf`
9. LVM extended to the full disk size
10. Vim: vim-plug, `~/.vim/vimrc`, ayu theme
11. McFly and its `.bashrc` entry
12. `yq` >= 4.54 with bash completion
13. bash-completion enabled in `.bashrc`
14. Accounts: `leniuch` (klient), `szef` (ca)

## What `ssh` checks and fixes

| VM       | Steps                                                                                          |
|----------|------------------------------------------------------------------------------------------------|
| `ca`     | CA and CA_USER key pairs (perms 400/500), signing helpers in `~szef/certs/bin`                 |
| `serwer` | Host key, host certificate signed by CA, sshd config, CA_USER key, `get_authorized_principals` |
| `klient` | CA public key, `ssh_known_hosts`, `leniuch` key pair and certificate, `~/.ssh/config`          |

The last `klient` step tests that the `serwer` host certificate is trusted.
`serwer` restarts sshd only when something changed.

## Manual steps

- Key passphrases and the `szef` password are typed by you.
- When ssh shows a host key fingerprint, compare it with the one on the other VM before answering `yes`.
- Hyper-V work stays manual: static MACs, disk expansion, export/import, `Set-VHD -ResetDiskIdentifier`.
- Not covered: `grupa.txt` (lab 1) and the lab 2 exercises.
- A netplan change may drop an SSH session on `wan`. Reboot the VM if that happens.

## Troubleshooting

- `[FAIL] Hyper-V MACs ...`: the script falls back to adapter order (1 = `wan`, 2 = `lan`), but set the MACs in Hyper-V anyway.
- `[FAIL] CA reachable on port 22`: run the `ssh` stage on `ca` first, check `/etc/hosts` and the `lan` address.
- `[FAIL] disk extended ...`: enlarge the `.vhdx` in Hyper-V, then run the script again.
- Login still asks for the system password: run `ssh -vvv pracus@serwer.home.arpa` on `klient` and check the principal in the certificate (`ssh-keygen -L -f ~/.ssh/ssh_serwer.home.arpa-cert.pub`).
- Passwords (`pwpracus`, `pwleniuch`, `pwszef`) are the lab defaults. Do not use them outside the lab environment.
