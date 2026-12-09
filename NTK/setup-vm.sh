#!/bin/bash
# Użycie: ./setup-vm.sh <hawk|klient|serwer|ca> [--clone]
# Uruchamiać jako zwykły użytkownik (pracus), nie przez sudo.
set -euo pipefail

ROLE=${1:-}
CLONE=${2:-}

declare -A IP=([hawk]=172.31.0.200 [klient]=172.31.0.100 [serwer]=172.31.0.101 [ca]=172.31.0.211)
[ -n "${IP[$ROLE]:-}" ] || { echo "Użycie: $0 <hawk|klient|serwer|ca> [--clone]"; exit 1; }
[ "$EUID" -ne 0 ] || { echo "Nie uruchamiaj jako root"; exit 1; }

install_packages() {
    sudo apt-get update
    sudo DEBIAN_FRONTEND=noninteractive apt-get -y upgrade
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
        aptitude mc git vim curl bash-completion cloud-guest-utils
}

install_yq() {
    sudo curl -fLS https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 -o /usr/bin/yq
    sudo chmod +x /usr/bin/yq
    sudo mkdir -p /usr/local/share/bash-completion/completions
    yq completion bash | sudo tee /usr/local/share/bash-completion/completions/yq >/dev/null
}

install_mcfly() {
    command -v mcfly >/dev/null ||
        curl -LSfs https://raw.githubusercontent.com/cantino/mcfly/master/ci/install.sh |
            sudo sh -s -- --git cantino/mcfly
    grep -q 'mcfly init bash' ~/.bashrc || echo 'eval "$(mcfly init bash)"' >> ~/.bashrc
}

configure_vim() {
    mkdir -p ~/.vim/autoload
    curl -fLo ~/.vim/autoload/plug.vim \
        https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    cat > ~/.vim/vimrc <<'EOF'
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
    vim -es -u ~/.vim/vimrc -i NONE -c PlugInstall -c qa || true
}

prefer_ipv4() {
    sudo sed -i 's|^#\(precedence ::ffff:0:0/96 *100\)|\1|' /etc/gai.conf
}

grow_disk() {
    sudo lvs ubuntu-vg/ubuntu-lv &>/dev/null || return 0
    sudo growpart /dev/sda 3 || true
    sudo pvresize /dev/sda3
    sudo lvextend --resizefs -l +100%FREE /dev/mapper/ubuntu--vg-ubuntu--lv || true
}

set_hostname() {
    echo "$ROLE" | sudo tee /etc/hostname >/dev/null
    sudo hostname "$ROLE"
    sudo sed -i -e '/home\.arpa/d' -e '/^127\.0\.1\.1/d' /etc/hosts
    sudo tee -a /etc/hosts >/dev/null <<EOF
172.31.0.200 hawk.home.arpa hawk
172.31.0.250 boss.home.arpa boss
172.31.0.100 klient.home.arpa klient
172.31.0.101 serwer.home.arpa serwer
172.31.0.211 ca.home.arpa ca
EOF
}

configure_network() {
    local nics=() n
    for n in $(ls /sys/class/net); do
        [ -e "/sys/class/net/$n/device" ] && nics+=("$n")
    done
    [ "${#nics[@]}" -ge 2 ] || { echo "Potrzebne 2 karty sieciowe"; exit 1; }

    local wan_mac lan_mac
    wan_mac=$(cat "/sys/class/net/${nics[0]}/address")
    lan_mac=$(cat "/sys/class/net/${nics[1]}/address")

    for f in /etc/netplan/*.yaml; do
        case $f in
            */10-lan-config.yaml|*/20-wan-config.yaml) ;;
            *) sudo mv "$f" "$f.old" ;;
        esac
    done

    sudo tee /etc/netplan/20-wan-config.yaml >/dev/null <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    eth0:
      dhcp4: true
      dhcp6: false
      link-local: [ ipv4 ]
      match:
        macaddress: $wan_mac
      set-name: wan
EOF
    sudo tee /etc/netplan/10-lan-config.yaml >/dev/null <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    eth1:
      optional: true
      addresses:
        - "${IP[$ROLE]}/17"
      match:
        macaddress: $lan_mac
      set-name: lan
EOF
    sudo chmod 600 /etc/netplan/10-lan-config.yaml /etc/netplan/20-wan-config.yaml
}

reset_clone_identity() {
    sudo rm -f /etc/machine-id /var/lib/dbus/machine-id
    sudo dbus-uuidgen --ensure
    sudo systemd-machine-id-setup
    echo "pracus:pwpracus" | sudo chpasswd
    sudo rm -f /etc/ssh/ssh_host_*
    sudo dpkg-reconfigure -f noninteractive openssh-server
}

create_user() {
    local user=$1 fullname=$2 pass=$3
    id "$user" &>/dev/null || sudo adduser --disabled-password --gecos "$fullname" "$user"
    echo "$user:$pass" | sudo chpasswd
}

install_packages
install_yq
install_mcfly
configure_vim
prefer_ipv4
grow_disk
set_hostname
configure_network
[ "$CLONE" = "--clone" ] && reset_clone_identity

case $ROLE in
    klient) create_user leniuch "Jan Kowalski" pwleniuch ;;
    ca)     create_user szef "Adam Malinowski" pwszef ;;
esac

echo "Gotowe. Restart: sudo reboot"
