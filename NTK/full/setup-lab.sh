#!/bin/bash
# Usage: ./setup-lab.sh <hawk|klient|serwer|ca> [base|ssh|all] [--clone] [--check]
#   base    labs 1 and 3 (system, network, tools, accounts)  [default]
#   ssh     lab 3 SSH certificates (run base on all VMs first, ca before serwer/klient)
#   all     base + ssh
#   --clone reset machine-id, pracus password salt and SSH host keys (VM copied from hawk)
#   --check only test, change nothing
# Run as pracus, without sudo.
set -u

DOMAIN=home.arpa
PKGS=(openssh-server aptitude mc git vim curl bash-completion cloud-guest-utils)
declare -A IP=([hawk]=172.31.0.200 [klient]=172.31.0.100 [serwer]=172.31.0.101 [ca]=172.31.0.211)
declare -A NUM=([hawk]=1 [klient]=2 [serwer]=3 [ca]=4)

usage() { sed -n '2,9p' "$0"; exit 1; }

[ $# -ge 1 ] || usage
ROLE=$1; shift
[ -n "${IP[$ROLE]:-}" ] || usage
STAGE=base; CLONE=0; CHECK_ONLY=0
for arg in "$@"; do
    case $arg in
        base|ssh|all) STAGE=$arg ;;
        --clone)      CLONE=1 ;;
        --check)      CHECK_ONLY=1 ;;
        *)            usage ;;
    esac
done
[ "$EUID" -ne 0 ] || { echo "Do not run as root"; exit 1; }

FQDN=$ROLE.$DOMAIN
WAN_MAC=00:15:5d:ff:0${NUM[$ROLE]}:01
LAN_MAC=00:15:5d:ff:0${NUM[$ROLE]}:02
PASSED=0; FAILED=0; APPLIED=0

# ---------- test runner ----------

step() { # description, check, [apply], [hint]
    local desc=$1 check=$2 apply=${3:-} hint=${4:-}
    if eval "$check" &>/dev/null; then
        echo "[ OK ] $desc"; PASSED=$((PASSED + 1)); return
    fi
    if [ "$CHECK_ONLY" = 1 ] || [ -z "$apply" ]; then
        echo "[FAIL] $desc"; [ -z "$hint" ] || echo "       -> $hint"
        FAILED=$((FAILED + 1)); return
    fi
    echo "[ .. ] $desc"
    ( set -e; eval "$apply" ); local rc=$?
    if [ $rc -eq 0 ] && eval "$check" &>/dev/null; then
        echo "[ OK ] $desc (fixed)"; PASSED=$((PASSED + 1)); APPLIED=$((APPLIED + 1))
    else
        echo "[FAIL] $desc"; [ -z "$hint" ] || echo "       -> $hint"
        FAILED=$((FAILED + 1))
    fi
}

file_is() { sudo cat "$1" 2>/dev/null | cmp -s - <("$2"); }

put_file() { # path, mode, content_fn, [owner]
    "$3" | sudo tee "$1" >/dev/null
    sudo chmod "$2" "$1"
    [ -z "${4:-}" ] || sudo chown "$4:$4" "$1"
}

fp() { sudo ssh-keygen -l -f "$1" 2>/dev/null | awk '{print $2}'; }

# ---------- system ----------

packages_ok()      { local p; for p in "${PKGS[@]}"; do dpkg -s "$p" &>/dev/null || return 1; done; }
packages_install() { sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${PKGS[@]}"; }
upgrade_ok()       { ! apt-get -s upgrade 2>/dev/null | grep -q '^Inst'; }
upgrade_apply()    { sudo DEBIAN_FRONTEND=noninteractive apt-get -y upgrade; }

hostname_ok() { [ "$(hostname)" = "$ROLE" ] && [ "$(cat /etc/hostname)" = "$ROLE" ]; }
hostname_apply() {
    echo "$ROLE" | sudo tee /etc/hostname >/dev/null
    sudo hostname "$ROLE"
}

hosts_lines() {
    local h
    for h in hawk klient serwer ca; do echo "${IP[$h]} $h.$DOMAIN $h"; done
    echo "172.31.0.250 boss.$DOMAIN boss"
}
hosts_ok() {
    local l
    while read -r l; do grep -qxF "$l" /etc/hosts || return 1; done < <(hosts_lines)
    [ "$(hostname -f 2>/dev/null)" = "$FQDN" ]
}
hosts_apply() {
    sudo sed -i -e '/home\.arpa/d' -e '/^127\.0\.1\.1/d' /etc/hosts
    hosts_lines | sudo tee -a /etc/hosts >/dev/null
}

clone_ok() { [ "$(cat /var/lib/setup-lab.cloned 2>/dev/null)" = "$ROLE" ]; }
clone_apply() {
    sudo rm -f /etc/machine-id /var/lib/dbus/machine-id
    sudo dbus-uuidgen --ensure
    sudo systemd-machine-id-setup
    echo "pracus:pwpracus" | sudo chpasswd
    sudo rm -f /etc/ssh/ssh_host_*
    sudo dpkg-reconfigure -f noninteractive openssh-server
    echo "$ROLE" | sudo tee /var/lib/setup-lab.cloned >/dev/null
}

# ---------- network ----------

physical_macs() {
    local n
    for n in /sys/class/net/*; do
        [ -e "$n/device" ] && echo "$(cat "$n/ifindex") $(cat "$n/address")"
    done | sort -n | awk '{print $2}'
}
has_mac() { ip -o link | grep -qi "link/ether $1 "; }
resolve_macs() {
    local m; mapfile -t m < <(physical_macs)
    W=${m[0]:-}; L=${m[1]:-}
    has_mac "$WAN_MAC" && W=$WAN_MAC
    has_mac "$LAN_MAC" && L=$LAN_MAC
}
mac_ok() { has_mac "$WAN_MAC" && has_mac "$LAN_MAC"; }

wan_yaml() { cat <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    eth0:
      dhcp4: true
      dhcp6: false
      link-local: [ ipv4 ]
      match:
        macaddress: $W
      set-name: wan
EOF
}
lan_yaml() { cat <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    eth1:
      optional: true
      addresses:
        - "${IP[$ROLE]}/17"
      match:
        macaddress: $L
      set-name: lan
EOF
}

netplan_ok() {
    resolve_macs
    [ -n "$W" ] && [ -n "$L" ] || return 1
    [ "$(ls /etc/netplan/*.yaml 2>/dev/null | wc -l)" = 2 ] || return 1
    file_is /etc/netplan/20-wan-config.yaml wan_yaml && file_is /etc/netplan/10-lan-config.yaml lan_yaml
}
netplan_apply() {
    resolve_macs
    local f
    for f in /etc/netplan/*.yaml; do
        [ -e "$f" ] || continue
        case $f in
            */10-lan-config.yaml|*/20-wan-config.yaml) ;;
            *) sudo mv "$f" "$f.old" ;;
        esac
    done
    put_file /etc/netplan/20-wan-config.yaml 600 wan_yaml
    put_file /etc/netplan/10-lan-config.yaml 600 lan_yaml
    sudo netplan apply
}

gai_ok()    { grep -qE '^precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100' /etc/gai.conf; }
gai_apply() { sudo sed -i -E 's|^#(precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100)|\1|' /etc/gai.conf; }

# ---------- disk ----------

disk_info() {
    PV=$(sudo pvs --noheadings -o pv_name 2>/dev/null | xargs | cut -d' ' -f1)
    [ -n "$PV" ] || return 1
    PART=${PV##*[!0-9]}
    DISK=${PV%"$PART"}
}
disk_ok() {
    disk_info && command -v growpart >/dev/null || return 0
    sudo growpart --dry-run "$DISK" "$PART" &>/dev/null && return 1
    local free
    free=$(sudo vgs --noheadings --units m --nosuffix -o vg_free | xargs | cut -d. -f1)
    [ "${free:-0}" -lt 1 ]
}
disk_apply() {
    disk_info
    sudo growpart "$DISK" "$PART" || true
    sudo pvresize "$PV"
    sudo lvextend --resizefs -l +100%FREE "$(findmnt -no SOURCE /)" || true
}

# ---------- user tools ----------

vimrc_content() { cat <<'EOF'
call plug#begin()
Plug 'ayu-theme/ayu-vim'
call plug#end()

autocmd FileType yaml setlocal et ts=2 ai sw=2 nu sts=0
set cursorline
set cursorcolumn
set number
set termguicolors
syntax on
let ayucolor = 'dark'
autocmd ColorScheme * highlight CursorColumn guibg=#506b85 ctermbg=67
autocmd ColorScheme * highlight Visual guibg=#008888 ctermbg=67 guifg=#000000 ctermfg=0
colorscheme ayu
EOF
}
vim_ok() {
    [ -f ~/.vim/autoload/plug.vim ] && cmp -s <(vimrc_content) ~/.vim/vimrc && [ -d ~/.vim/plugged/ayu-vim ]
}
vim_apply() {
    mkdir -p ~/.vim/autoload
    curl -fLo ~/.vim/autoload/plug.vim https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    vimrc_content > ~/.vim/vimrc
    vim -es -u ~/.vim/vimrc -i NONE -c PlugInstall -c qa || true
}

mcfly_ok() { command -v mcfly && grep -qF 'mcfly init bash' ~/.bashrc; }
mcfly_apply() {
    command -v mcfly >/dev/null ||
        curl -LSfs https://raw.githubusercontent.com/cantino/mcfly/master/ci/install.sh | sudo sh -s -- --git cantino/mcfly
    grep -qF 'mcfly init bash' ~/.bashrc || echo 'eval "$(mcfly init bash)"' >> ~/.bashrc
}

yq_ok() {
    local v
    v=$(yq --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)
    [ -n "$v" ] && [ "$(printf '%s\n4.54.0\n' "$v" | sort -V | head -n1)" = 4.54.0 ] &&
        [ -s /usr/local/share/bash-completion/completions/yq ]
}
yq_apply() {
    sudo curl -fLS https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 -o /usr/bin/yq
    sudo chmod +x /usr/bin/yq
    sudo mkdir -p /usr/local/share/bash-completion/completions
    yq completion bash | sudo tee /usr/local/share/bash-completion/completions/yq >/dev/null
}

bashrc_completion_ok()    { grep -qE '^[^#]*\. /usr/share/bash-completion/bash_completion' ~/.bashrc; }
bashrc_completion_apply() { echo '[ -r /usr/share/bash-completion/bash_completion ] && . /usr/share/bash-completion/bash_completion' >> ~/.bashrc; }

user_exists() { id "$1" &>/dev/null; }
create_user() { # user, full name, password
    sudo adduser --disabled-password --gecos "$2" "$1"
    echo "$1:$3" | sudo chpasswd
}

# ---------- SSH: common ----------

CA=szef@ca.$DOMAIN
SERWER_FQDN=serwer.$DOMAIN

ca_reachable() { timeout 3 bash -c "</dev/tcp/ca.$DOMAIN/22"; }

fetch_from_ca() { # path relative to szef home, destination, mode, [owner]
    local rel=$1 dest=$2 mode=$3 owner=${4:-root} tmp
    tmp=$(mktemp)
    ssh -o VisualHostKey=yes "$CA" cat "$rel" > "$tmp"
    sudo install -m "$mode" -o "$owner" -g "$owner" "$tmp" "$dest"
    rm -f "$tmp"
}

# ---------- SSH: ca ----------

CAH=/home/szef/certs
as_szef() { sudo -u szef -H "$@"; }

sign_host_script() { cat <<'EOF'
#!/bin/bash
set -euo pipefail
short=$1
fqdn=$short.home.arpa
dir=$HOME/certs/ssh/hosts
serial=$(printf '%s%s' "$(date +%Y%m%d%H%M%S)" "$(shuf -i 100000-999999 -n1)" | head -c18)
ssh-keygen -s "$dir/ca/SSH_HOST_CA" -h -I "$fqdn-host" -n "$short,$fqdn" \
    -z "$serial" -V +52w "$dir/ssh_$fqdn.pub"
EOF
}
sign_user_script() { cat <<'EOF'
#!/bin/bash
set -euo pipefail
email=$1
principal=$2
dir=$HOME/certs/ssh/users
id_dir=$dir/${email//[@.]/_}/id
serial=$(printf '%s%s' "$(date +%Y%m%d%H%M%S)" "$(shuf -i 100000-999999 -n1)" | head -c18)
ssh-keygen -s "$dir/ca/SSH_USER_CA" -I "$email" -n "$principal" \
    -z "$serial" -V +52w "$id_dir/id_ed25519.pub"
EOF
}

ca_keys_ok() {
    local k
    for k in "$CAH/ssh/hosts/ca/SSH_HOST_CA" "$CAH/ssh/users/ca/SSH_USER_CA"; do
        sudo test -f "$k" && sudo test -f "$k.pub" && [ "$(sudo stat -c %a "$k")" = 400 ] || return 1
    done
}
ca_keys_apply() {
    local k dir
    for k in "$CAH/ssh/hosts/ca/SSH_HOST_CA" "$CAH/ssh/users/ca/SSH_USER_CA"; do
        dir=$(dirname "$k")
        as_szef mkdir -p "$dir"
        as_szef chmod 700 "$dir"
        sudo test -f "$k" || as_szef ssh-keygen -t ed25519 -f "$k" -C "$(basename "$k" | tr _ ' ')"
        as_szef chmod 500 "$dir"
        as_szef chmod 400 "$k"
        as_szef chmod 444 "$k.pub"
    done
}

ca_helpers_ok() {
    file_is "$CAH/bin/sign-host" sign_host_script && file_is "$CAH/bin/sign-user" sign_user_script
}
ca_helpers_apply() {
    as_szef mkdir -p "$CAH/bin"
    put_file "$CAH/bin/sign-host" 700 sign_host_script szef
    put_file "$CAH/bin/sign-user" 700 sign_user_script szef
}

# ---------- SSH: serwer ----------

HK=/etc/ssh/ssh_host_ed25519_key

host_key_ok()    { sudo test -f "$HK" && ssh-keygen -l -f "$HK.pub" | grep -q "$FQDN (ED25519)"; }
host_key_apply() {
    sudo rm -f "$HK" "$HK.pub" "$HK-cert.pub"
    sudo ssh-keygen -t ed25519 -f "$HK" -C "$FQDN" -N ""
}

host_cert_ok() { [ -f "$HK-cert.pub" ] && [ "$(fp "$HK.pub")" = "$(fp "$HK-cert.pub")" ]; }
host_cert_apply() {
    local tmp
    scp -o VisualHostKey=yes "$HK.pub" "$CA:certs/ssh/hosts/ssh_$FQDN.pub"
    ssh -t -o VisualHostKey=yes "$CA" certs/bin/sign-host "$ROLE"
    tmp=$(mktemp)
    scp -o VisualHostKey=yes "$CA:certs/ssh/hosts/ssh_$FQDN-cert.pub" "$tmp"
    sudo install -m 644 -o root -g root "$tmp" "$HK-cert.pub"
    rm -f "$tmp"
}

present_cert_conf()  { echo "HostCertificate $HK-cert.pub"; }
present_cert_ok()    { file_is /etc/ssh/sshd_config.d/10-present-cert-during-login.conf present_cert_conf; }
present_cert_apply() { put_file /etc/ssh/sshd_config.d/10-present-cert-during-login.conf 644 present_cert_conf; }

user_ca_ok()    { [ -s /etc/ssh/SSH_USER_CA.pub ]; }
user_ca_apply() { fetch_from_ca certs/ssh/users/ca/SSH_USER_CA.pub /etc/ssh/SSH_USER_CA.pub 644; }

principals_script() {
    cat <<'EOF'
#!/bin/sh
if [ "$#" -eq 0 ]; then
    echo "Usage: $0 <username>" >&2
    exit 1
fi
username="$1"
if [ "${#username}" -gt 255 ]; then
    exit 2
fi
EOF
    echo "host=\"$FQDN\""
    echo 'echo "$1@$host"'
}
principals_ok() {
    file_is /etc/ssh/get_authorized_principals principals_script &&
        [ "$(sudo stat -c '%a %U' /etc/ssh/get_authorized_principals)" = "555 root" ]
}
principals_apply() { put_file /etc/ssh/get_authorized_principals 555 principals_script root; }

accept_certs_conf() { cat <<'EOF'
PubkeyAuthentication yes
TrustedUserCAKeys /etc/ssh/SSH_USER_CA.pub
AuthorizedPrincipalsCommand /etc/ssh/get_authorized_principals %u
AuthorizedPrincipalsCommandUser nobody
EOF
}
accept_certs_ok()    { file_is /etc/ssh/sshd_config.d/20-accept-user-certs-for-login.conf accept_certs_conf; }
accept_certs_apply() { put_file /etc/ssh/sshd_config.d/20-accept-user-certs-for-login.conf 644 accept_certs_conf; }

# ---------- SSH: klient ----------

UH=/home/leniuch
EMAIL=JanKowalski@firma.pl
UDIR=${EMAIL//[@.]/_}
PRINCIPAL=pracus@$SERWER_FQDN
USER_CERT=$UH/.ssh/ssh_$SERWER_FQDN-cert.pub

ca_pub_ok()    { [ -s /etc/ssh/SSH_HOST_CA.pub ]; }
ca_pub_apply() { fetch_from_ca certs/ssh/hosts/ca/SSH_HOST_CA.pub /etc/ssh/SSH_HOST_CA.pub 644; }

known_hosts_line() { printf '@cert-authority *.%s %s\n' "$DOMAIN" "$(cat /etc/ssh/SSH_HOST_CA.pub)"; }
known_hosts_ok()   { grep -qxF "$(known_hosts_line)" /etc/ssh/ssh_known_hosts; }
known_hosts_apply() {
    sudo touch /etc/ssh/ssh_known_hosts
    sudo chmod 644 /etc/ssh/ssh_known_hosts
    sudo sed -i '/^@cert-authority \*\./d' /etc/ssh/ssh_known_hosts
    known_hosts_line | sudo tee -a /etc/ssh/ssh_known_hosts >/dev/null
}

user_key_ok()    { sudo test -f "$UH/.ssh/id_ed25519"; }
user_key_apply() {
    sudo -u leniuch -H mkdir -p -m 700 "$UH/.ssh"
    sudo -u leniuch -H ssh-keygen -t ed25519 -f "$UH/.ssh/id_ed25519" -C "$EMAIL"
}

user_cert_ok() {
    sudo test -f "$USER_CERT" &&
        [ "$(fp "$UH/.ssh/id_ed25519.pub")" = "$(fp "$USER_CERT")" ] &&
        sudo ssh-keygen -L -f "$USER_CERT" | grep -q "$PRINCIPAL"
}
user_cert_apply() {
    local tmp
    tmp=$(mktemp)
    sudo cat "$UH/.ssh/id_ed25519.pub" > "$tmp"
    ssh -o VisualHostKey=yes "$CA" \
        "mkdir -p certs/ssh/users/$UDIR/id && cat > certs/ssh/users/$UDIR/id/id_ed25519.pub" < "$tmp"
    rm -f "$tmp"
    ssh -t -o VisualHostKey=yes "$CA" certs/bin/sign-user "$EMAIL" "$PRINCIPAL"
    fetch_from_ca "certs/ssh/users/$UDIR/id/id_ed25519-cert.pub" "$USER_CERT" 400 leniuch
}

ssh_config_content() { cat <<EOF
Host $SERWER_FQDN serwer
    HostName $SERWER_FQDN
    User pracus
    IdentityFile ~/.ssh/id_ed25519
    CertificateFile ~/.ssh/ssh_$SERWER_FQDN-cert.pub

Host praca
    HostName $SERWER_FQDN
    User pracus
    IdentityFile ~/.ssh/id_ed25519
    CertificateFile ~/.ssh/ssh_$SERWER_FQDN-cert.pub
EOF
}
ssh_config_ok()    { file_is "$UH/.ssh/config" ssh_config_content; }
ssh_config_apply() { put_file "$UH/.ssh/config" 600 ssh_config_content leniuch; }

host_trust_ok() {
    ssh -v -o BatchMode=yes -o PreferredAuthentications=none -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "pracus@$SERWER_FQDN" exit 2>&1 |
        grep -q 'matches the ED25519-CERT host certificate'
}

# ---------- stages ----------

stage_base() {
    step "packages installed" packages_ok packages_install
    step "system upgraded" upgrade_ok upgrade_apply
    step "hostname is $ROLE" hostname_ok hostname_apply
    [ "$CLONE" = 1 ] && step "clone identity reset" clone_ok clone_apply
    step "Hyper-V MACs are $WAN_MAC / $LAN_MAC" mac_ok "" "set static MACs in Hyper-V (lab 3, task 5)"
    step "netplan: wan DHCP, lan ${IP[$ROLE]}/17" netplan_ok netplan_apply
    step "/etc/hosts entries and FQDN" hosts_ok hosts_apply
    step "IPv4 preferred in gai.conf" gai_ok gai_apply
    step "disk extended to full size" disk_ok disk_apply "enlarge the disk in Hyper-V first (lab 1, tasks 48-49)"
    step "vim: vim-plug, vimrc, ayu theme" vim_ok vim_apply
    step "McFly installed and in .bashrc" mcfly_ok mcfly_apply
    step "yq >= 4.54 with bash completion" yq_ok yq_apply
    step "bash-completion enabled in .bashrc" bashrc_completion_ok bashrc_completion_apply
    case $ROLE in
        klient) step "account leniuch" "user_exists leniuch" "create_user leniuch 'Jan Kowalski' pwleniuch" ;;
        ca)     step "account szef" "user_exists szef" "create_user szef 'Adam Malinowski' pwszef" ;;
    esac
}

stage_ssh() {
    local before=$APPLIED
    case $ROLE in
        hawk)
            echo "hawk has no SSH certificate steps" ;;
        ca)
            step "account szef exists" "user_exists szef" "" "run base stage first"
            step "CA and CA_USER key pairs (400/500 perms)" ca_keys_ok ca_keys_apply
            step "signing helpers in ~szef/certs/bin" ca_helpers_ok ca_helpers_apply ;;
        serwer)
            step "CA reachable on port 22" ca_reachable "" "run ssh stage on ca first"
            step "host key $HK" host_key_ok host_key_apply
            step "host certificate signed by CA" host_cert_ok host_cert_apply
            step "sshd presents host certificate" present_cert_ok present_cert_apply
            step "CA_USER public key in /etc/ssh" user_ca_ok user_ca_apply
            step "get_authorized_principals" principals_ok principals_apply
            step "sshd accepts user certificates" accept_certs_ok accept_certs_apply
            if [ "$APPLIED" -gt "$before" ]; then
                sudo sshd -t && sudo systemctl restart ssh
            fi ;;
        klient)
            step "account leniuch exists" "user_exists leniuch" "" "run base stage first"
            step "CA reachable on port 22" ca_reachable "" "run ssh stage on ca first"
            step "CA public key in /etc/ssh" ca_pub_ok ca_pub_apply
            step "CA trusted in ssh_known_hosts" known_hosts_ok known_hosts_apply
            step "leniuch key pair" user_key_ok user_key_apply
            step "leniuch certificate signed by CA_USER" user_cert_ok user_cert_apply
            step "~leniuch/.ssh/config" ssh_config_ok ssh_config_apply
            step "serwer host certificate trusted by klient" host_trust_ok "" "run ssh stage on serwer first" ;;
    esac
}

# ---------- main ----------

sudo -v || exit 1
echo "== $ROLE ($STAGE)$([ "$CHECK_ONLY" = 1 ] && echo ' [check only]') =="
sudo apt-get update -qq

case $STAGE in
    base) stage_base ;;
    ssh)  stage_ssh ;;
    all)  stage_base; stage_ssh ;;
esac

echo "== $PASSED ok, $APPLIED fixed, $FAILED failed =="
[ "$APPLIED" -gt 0 ] && echo "Consider: sudo reboot"
[ "$FAILED" -eq 0 ]
