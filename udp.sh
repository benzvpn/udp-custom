#!/bin/bash
# ============================================================
# VPN AUTO SETUP V2 - STABLE + SSH SAFE + UDP PERFORMANCE
# ============================================================
#
# รองรับ:
# Ubuntu 20.04 / 22.04 / 24.04
#
# เป้าหมาย:
# VPS Bandwidth ~400 Mbps
# UDP Custom Target ~200 Mbps
#
# Services:
# SSH          : 22 / 2222 / 2269
# UDP Custom   : 36712
# OpenVPN      : TCP 1194 / UDP 2200
# SlowDNS      : UDP 5300
# HTTP         : 80
# HTTPS        : 443
# Squid        : 3128
# BadVPN       : UDP 7100-7900
#
# ============================================================

set -Eeuo pipefail

# ============================================================
# COLOR
# ============================================================

BGreen='\e[1;32m'
RED='\e[1;31m'
YELLOW='\e[1;33m'
CYAN='\e[1;36m'
NC='\e[0m'

# ============================================================
# BASIC CONFIG
# ============================================================

UDP_DIR="/root/udp"
UDP_BIN="${UDP_DIR}/udp-custom"
UDP_CONFIG="${UDP_DIR}/config.json"

UDP_PORT="36712"

SSH_EXTRA_PORT_1="2222"
SSH_EXTRA_PORT_2="2269"

BACKUP_DIR="/root/vpn-backup-$(date +%Y%m%d-%H%M%S)"

SYSCTL_FILE="/etc/sysctl.d/99-vpn-performance.conf"

SERVICE_FILE="/etc/systemd/system/udp-custom.service"

# ============================================================
# FUNCTIONS
# ============================================================

info() {
    echo -e "${CYAN}[INFO]${NC} $1"
}

ok() {
    echo -e "${BGreen}[OK]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

fail() {
    echo -e "${RED}[ERROR]${NC} $1"
}

die() {
    fail "$1"
    exit 1
}

# ============================================================
# ERROR HANDLER
# ============================================================

trap 'echo -e "${RED}[ERROR] เกิดข้อผิดพลาดบรรทัด $LINENO${NC}"' ERR

# ============================================================
# ROOT CHECK
# ============================================================

if [[ $EUID -ne 0 ]]; then
    die "กรุณารันสคริปต์ด้วย root"
fi

# ============================================================
# OS CHECK
# ============================================================

if [[ -f /etc/os-release ]]; then
    source /etc/os-release
else
    die "ไม่พบ /etc/os-release"
fi

if [[ "${ID:-}" != "ubuntu" ]]; then
    warn "สคริปต์นี้ออกแบบสำหรับ Ubuntu"
    warn "ระบบที่พบ: ${PRETTY_NAME:-Unknown}"
fi

# ============================================================
# CREATE BACKUP
# ============================================================

mkdir -p "$BACKUP_DIR"

info "สร้าง Backup"

if [[ -f /etc/ssh/sshd_config ]]; then
    cp -a \
        /etc/ssh/sshd_config \
        "$BACKUP_DIR/sshd_config"
fi

if [[ -f /etc/resolv.conf ]]; then
    cp -a \
        /etc/resolv.conf \
        "$BACKUP_DIR/resolv.conf"
fi

if command -v iptables-save >/dev/null 2>&1; then
    iptables-save \
        > "$BACKUP_DIR/iptables.rules"
fi

if [[ -f "$SYSCTL_FILE" ]]; then
    cp -a \
        "$SYSCTL_FILE" \
        "$BACKUP_DIR/sysctl.conf"
fi

ok "Backup อยู่ที่:"
echo "$BACKUP_DIR"

# ============================================================
# DETECT SSH PORT
# ============================================================

CUR_SSH_PORT=""

if command -v ss >/dev/null 2>&1; then

    CUR_SSH_PORT=$(
        ss -H -ltnp 2>/dev/null |
        grep -E 'sshd' |
        awk '{print $4}' |
        grep -oE '[0-9]+$' |
        head -1 || true
    )

fi

if [[ -z "$CUR_SSH_PORT" ]]; then

    CUR_SSH_PORT="22"

fi

info "SSH Port ที่ตรวจพบ: $CUR_SSH_PORT"

# ============================================================
# INSTALL PACKAGES
# ============================================================

export DEBIAN_FRONTEND=noninteractive

info "กำลังติดตั้ง Package"

apt-get update -y

apt-get install -y \
    wget \
    curl \
    ca-certificates \
    iptables \
    iptables-persistent \
    netfilter-persistent \
    net-tools \
    dnsutils \
    iproute2 \
    procps \
    ethtool \
    openssh-server \
    dos2unix

ok "ติดตั้ง Package สำเร็จ"

# ============================================================
# SSH BACKUP BEFORE CHANGE
# ============================================================

cp -a \
    /etc/ssh/sshd_config \
    "$BACKUP_DIR/sshd_config.before-change"

# ============================================================
# SSH PORT 22
# ============================================================

info "กำลังตั้งค่า SSH"

# ------------------------------------------------------------
# ฟังก์ชันเพิ่ม Port SSH โดยไม่ซ้ำ
# ------------------------------------------------------------

add_ssh_port() {

    local PORT="$1"

    if ! grep -Eq \
        "^[[:space:]]*Port[[:space:]]+$PORT[[:space:]]*$" \
        /etc/ssh/sshd_config; then

        echo "Port $PORT" >> /etc/ssh/sshd_config

        info "เพิ่ม SSH Port: $PORT"

    else

        info "SSH Port $PORT มีอยู่แล้ว"

    fi
}

# เปิด Port 22 เสมอ
add_ssh_port 22

# เปิด SSH Port ปัจจุบัน
add_ssh_port "$CUR_SSH_PORT"

# เปิด Port สำรอง
add_ssh_port "$SSH_EXTRA_PORT_1"
add_ssh_port "$SSH_EXTRA_PORT_2"

# ============================================================
# ENABLE TCP FORWARDING
# ============================================================

if grep -Eq \
    '^[[:space:]]*#?[[:space:]]*AllowTcpForwarding' \
    /etc/ssh/sshd_config; then

    sed -i \
        's/^[[:space:]]*#*[[:space:]]*AllowTcpForwarding.*/AllowTcpForwarding yes/' \
        /etc/ssh/sshd_config

else

    echo "AllowTcpForwarding yes" \
        >> /etc/ssh/sshd_config

fi

# ============================================================
# SSH CONFIG TEST
# ============================================================

if sshd -t; then

    ok "SSH Config ถูกต้อง"

else

    fail "SSH Config ผิดพลาด"

    cp -a \
        "$BACKUP_DIR/sshd_config.before-change" \
        /etc/ssh/sshd_config

    if sshd -t; then

        warn "Rollback SSH สำเร็จ"

    else

        die "Rollback SSH ไม่สำเร็จ"

    fi

fi

# ============================================================
# SSH FIREWALL
# ============================================================

info "เปิด Firewall สำหรับ SSH"

# ------------------------------------------------------------
# ฟังก์ชันเปิด TCP Port แบบไม่สร้างกฎซ้ำ
# ------------------------------------------------------------

allow_tcp() {

    local PORT="$1"

    if ! iptables \
        -C INPUT \
        -p tcp \
        --dport "$PORT" \
        -j ACCEPT 2>/dev/null; then

        iptables \
            -I INPUT \
            -p tcp \
            --dport "$PORT" \
            -j ACCEPT

        info "เปิด TCP Port $PORT"

    fi
}

# ------------------------------------------------------------
# เปิด SSH 22
# ------------------------------------------------------------

allow_tcp 22

# ------------------------------------------------------------
# เปิด SSH Port ปัจจุบัน
# ------------------------------------------------------------

allow_tcp "$CUR_SSH_PORT"

# ------------------------------------------------------------
# เปิด SSH สำรอง
# ------------------------------------------------------------

allow_tcp "$SSH_EXTRA_PORT_1"

allow_tcp "$SSH_EXTRA_PORT_2"

# ============================================================
# SSH RELOAD
# ============================================================

if systemctl reload ssh 2>/dev/null; then

    ok "SSH Reload สำเร็จ"

elif systemctl reload sshd 2>/dev/null; then

    ok "SSHD Reload สำเร็จ"

else

    warn "Reload SSH ไม่สำเร็จ แต่ Config ผ่านการตรวจสอบแล้ว"

fi

# ============================================================
# DNS
# ============================================================

info "กำลังตั้งค่า DNS"

if systemctl is-active --quiet systemd-resolved 2>/dev/null; then

    if [[ -f /etc/systemd/resolved.conf ]]; then

        if grep -q '^#DNSStubListener=' \
            /etc/systemd/resolved.conf; then

            sed -i \
                's/^#DNSStubListener=.*/DNSStubListener=no/' \
                /etc/systemd/resolved.conf

        elif ! grep -q '^DNSStubListener=' \
            /etc/systemd/resolved.conf; then

            echo "DNSStubListener=no" \
                >> /etc/systemd/resolved.conf

        fi

    fi

    systemctl restart systemd-resolved || true

    if [[ -e /run/systemd/resolve/resolv.conf ]]; then

        ln -sf \
            /run/systemd/resolve/resolv.conf \
            /etc/resolv.conf

    fi

fi

# ============================================================
# DNS FALLBACK
# ============================================================

if [[ -w /etc/resolv.conf ]]; then

    grep -q '^nameserver 8.8.8.8$' \
        /etc/resolv.conf ||
        echo "nameserver 8.8.8.8" >> /etc/resolv.conf

    grep -q '^nameserver 1.1.1.1$' \
        /etc/resolv.conf ||
        echo "nameserver 1.1.1.1" >> /etc/resolv.conf

fi

ok "DNS พร้อมใช้งาน"

# ============================================================
# KERNEL PERFORMANCE
# ============================================================

info "ปรับ Linux Kernel สำหรับ Network"

cat > "$SYSCTL_FILE" <<'EOF'
# ============================================================
# VPN NETWORK PERFORMANCE
# VPS ~400 Mbps
# UDP Custom Target ~200 Mbps
# ============================================================

# UDP Socket Buffers
net.core.rmem_max = 134217728
net.core.wmem_max = 134217728

net.core.rmem_default = 16777216
net.core.wmem_default = 16777216

# UDP Minimum Buffer
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384

# Network Backlog
net.core.netdev_max_backlog = 250000

# Socket Backlog
net.core.somaxconn = 65535

# TCP Buffers
net.ipv4.tcp_rmem = 4096 87380 134217728
net.ipv4.tcp_wmem = 4096 65536 134217728

# TCP Fast Open
net.ipv4.tcp_fastopen = 3

# MTU Probing
net.ipv4.tcp_mtu_probing = 1
EOF

sysctl --system \
    >/dev/null 2>&1 || true

ok "Kernel Network Tuning สำเร็จ"

# ============================================================
# BBR
# ============================================================

if sysctl \
    net.ipv4.tcp_available_congestion_control \
    2>/dev/null |
    grep -qw bbr; then

    sysctl \
        -w net.ipv4.tcp_congestion_control=bbr \
        >/dev/null

    ok "BBR เปิดใช้งานแล้ว"

else

    warn "Kernel ไม่รองรับ BBR"

fi

# ============================================================
# MTU CHECK
# ============================================================

DEFAULT_IFACE=$(
    ip route |
    awk '/default/ {print $5; exit}' || true
)

if [[ -n "$DEFAULT_IFACE" ]]; then

    CURRENT_MTU=$(
        ip link show "$DEFAULT_IFACE" |
        awk '
        /mtu/ {
            for(i=1;i<=NF;i++)
                if($i=="mtu")
                    print $(i+1)
        }'
    )

    info "Network Interface: $DEFAULT_IFACE"

    info "MTU: $CURRENT_MTU"

    warn "ไม่เปลี่ยน MTU อัตโนมัติ"

fi

# ============================================================
# SLOWDNS
# ============================================================

info "ติดตั้ง SlowDNS"

cd /root

rm -f slowdns.sh

if wget -q \
    --timeout=20 \
    "https://raw.githubusercontent.com/benzvpn/udp-custom/master/slowdns/slowdns.sh" \
    -O slowdns.sh; then

    chmod +x slowdns.sh

    sed -i \
        's/sleep 10/sleep 3/g' \
        slowdns.sh || true

    ./slowdns.sh || \
        warn "SlowDNS Script แจ้งข้อผิดพลาด"

else

    warn "ดาวน์โหลด SlowDNS ไม่สำเร็จ"

fi

# ============================================================
# SLOWDNS FIREWALL
# ============================================================

if ! iptables \
    -C INPUT \
    -p udp \
    --dport 5300 \
    -j ACCEPT 2>/dev/null; then

    iptables \
        -I INPUT \
        -p udp \
        --dport 5300 \
        -j ACCEPT

fi

# DNS Redirect
if ! iptables \
    -t nat \
    -C PREROUTING \
    -p udp \
    --dport 53 \
    -j REDIRECT \
    --to-ports 5300 2>/dev/null; then

    iptables \
        -t nat \
        -I PREROUTING \
        -p udp \
        --dport 53 \
        -j REDIRECT \
        --to-ports 5300

fi

# ============================================================
# OPENVPN
# ============================================================

info "ติดตั้ง OpenVPN"

cd /root

rm -f openvpn.sh

if wget -q \
    --timeout=20 \
    "https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/openvpn.sh" \
    -O openvpn.sh; then

    chmod +x openvpn.sh

    ./openvpn.sh || \
        warn "OpenVPN Script แจ้งข้อผิดพลาด"

else

    warn "ดาวน์โหลด OpenVPN Script ไม่สำเร็จ"

fi

# ============================================================
# USER SCRIPT
# ============================================================

info "ติดตั้ง User Management"

if wget -q \
    --timeout=20 \
    "https://raw.githubusercontent.com/benzvpn/udp-custom/master/ssh/usernew.sh" \
    -O /usr/bin/usernew; then

    chmod +x /usr/bin/usernew

else

    warn "ดาวน์โหลด usernew ไม่สำเร็จ"

fi

if wget -q \
    --timeout=20 \
    "https://raw.githubusercontent.com/benzvpn/udp-custom/master/ssh/trial.sh" \
    -O /usr/bin/trial; then

    chmod +x /usr/bin/trial

else

    warn "ดาวน์โหลด trial ไม่สำเร็จ"

fi

# ============================================================
# PATCH USER SCRIPTS
# ============================================================

for F in /usr/bin/usernew /usr/bin/trial; do

    if [[ -s "$F" ]]; then

        sed -i \
            '/^[[:space:]]*pkill[[:space:]]\+sldns/d' \
            "$F" || true

        sed -i \
            's|client-tcp-\$udp.ovpn|client-udp-\$udp.ovpn|g' \
            "$F" || true

        sed -i \
            's/\[crlf\]/\\r\\n/g' \
            "$F" || true

    fi

done

# ============================================================
# UDP CUSTOM
# ============================================================

info "ติดตั้ง UDP Custom"

rm -rf "$UDP_DIR"

mkdir -p "$UDP_DIR"

# ============================================================
# DOWNLOAD BINARY
# ============================================================

UDP_URL="https://github.com/benzvpn/udp-custom/raw/master/udp-custom-linux-amd64"

if wget -q \
    --timeout=30 \
    "$UDP_URL" \
    -O "$UDP_BIN"; then

    chmod +x "$UDP_BIN"

    if [[ -x "$UDP_BIN" ]]; then

        ok "UDP Custom Binary พร้อมใช้งาน"

    else

        die "UDP Custom Binary Execute ไม่ได้"

    fi

else

    die "ดาวน์โหลด UDP Custom ไม่สำเร็จ"

fi

# ============================================================
# CREATE CONFIG
# ============================================================

cat > "$UDP_CONFIG" <<'EOF'
{
  "listen": ":36712",
  "stream_buffer": 67108864,
  "receive_buffer": 134217728,
  "auth": {
    "mode": "passwords"
  }
}
EOF

chmod 644 "$UDP_CONFIG"

ok "สร้าง UDP Custom Config"

# ============================================================
# UDP CUSTOM FIREWALL
# ============================================================

# UDP
if ! iptables \
    -C INPUT \
    -p udp \
    --dport "$UDP_PORT" \
    -j ACCEPT 2>/dev/null; then

    iptables \
        -I INPUT \
        -p udp \
        --dport "$UDP_PORT" \
        -j ACCEPT

fi

# TCP เผื่อโปรแกรมใช้งาน TCP
if ! iptables \
    -C INPUT \
    -p tcp \
    --dport "$UDP_PORT" \
    -j ACCEPT 2>/dev/null; then

    iptables \
        -I INPUT \
        -p tcp \
        --dport "$UDP_PORT" \
        -j ACCEPT

fi

# ============================================================
# COMMON PORTS
# ============================================================

# HTTP
allow_tcp 80

# HTTPS
allow_tcp 443

# OpenVPN TCP
allow_tcp 1194

# OpenVPN UDP
if ! iptables \
    -C INPUT \
    -p udp \
    --dport 2200 \
    -j ACCEPT 2>/dev/null; then

    iptables \
        -I INPUT \
        -p udp \
        --dport 2200 \
        -j ACCEPT

fi

# Squid
allow_tcp 3128

# ============================================================
# BADVPN UDP RANGE
# ============================================================

if ! iptables \
    -C INPUT \
    -p udp \
    --dport 7100:7900 \
    -j ACCEPT 2>/dev/null; then

    iptables \
        -I INPUT \
        -p udp \
        --dport 7100:7900 \
        -j ACCEPT

fi

# ============================================================
# SAVE FIREWALL
# ============================================================

netfilter-persistent save \
    >/dev/null 2>&1 || true

ok "Firewall บันทึกแล้ว"

# ============================================================
# SYSTEMD UDP CUSTOM
# ============================================================

info "สร้าง UDP Custom Systemd Service"

if [[ -x "$UDP_BIN" ]]; then

    EXEC="$UDP_BIN server"

    if [[ -n "${1:-}" ]]; then

        if [[ "$1" =~ ^[0-9,]+$ ]]; then

            EXEC="$UDP_BIN server -exclude $1"

        else

            die "รูปแบบ exclude ไม่ถูกต้อง ตัวอย่าง: 53,80,443"

        fi

    fi

    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=UDP Custom V2
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root

WorkingDirectory=$UDP_DIR

ExecStart=$EXEC

Restart=always
RestartSec=3

LimitNOFILE=1048576
LimitNPROC=65535

CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload

    systemctl enable udp-custom \
        >/dev/null 2>&1

    systemctl restart udp-custom

    sleep 3

else

    die "ไม่พบ UDP Custom Binary"

fi

# ============================================================
# UDP CUSTOM CHECK
# ============================================================

if systemctl is-active --quiet udp-custom; then

    ok "UDP Custom Service ทำงานปกติ"

else

    fail "UDP Custom Service ไม่ทำงาน"

    journalctl \
        -u udp-custom \
        -n 30 \
        --no-pager || true

fi

# ============================================================
# RESTART SERVICES SAFELY
# ============================================================

info "ตรวจสอบ Services"

SERVICES=(
    ssh
    openvpn
    squid
    stunnel4
    dropbear
    nginx
    client-sldns
    server-sldns
)

for SERVICE in "${SERVICES[@]}"; do

    if systemctl list-unit-files \
        --type=service |
        grep -q "^${SERVICE}.service"; then

        systemctl restart "$SERVICE" \
            >/dev/null 2>&1 || true

    fi

done

# ============================================================
# SAVE FIREWALL AGAIN
# ============================================================

netfilter-persistent save \
    >/dev/null 2>&1 || true

# ============================================================
# FINAL CHECK
# ============================================================

VPS_IP=$(
    curl -4 \
        -sS \
        --max-time 5 \
        ifconfig.me \
        2>/dev/null ||
    echo "ตรวจไม่พบ"
)

BBR_STATUS=$(
    sysctl \
        -n \
        net.ipv4.tcp_congestion_control \
        2>/dev/null ||
    echo "Unknown"
)

# ============================================================
# FINAL OUTPUT
# ============================================================

clear

echo -e "${BGreen}"
echo "=================================================="
echo "        VPN AUTO SETUP V2 INSTALL COMPLETE"
echo "=================================================="
echo -e "${NC}"

echo "VPS IP          : $VPS_IP"

echo "SSH Port 22     : ENABLED"
echo "SSH Current     : $CUR_SSH_PORT"
echo "SSH Extra       : 2222 / 2269"

echo "UDP Custom      : $UDP_PORT"

echo "OpenVPN TCP     : 1194"
echo "OpenVPN UDP     : 2200"

echo "SlowDNS         : 5300"
echo "HTTP            : 80"
echo "HTTPS           : 443"
echo "Squid           : 3128"
echo "BadVPN UDP      : 7100-7900"

echo "BBR             : $BBR_STATUS"

echo "UDP Buffer      : 128 MB"
echo "Stream Buffer   : 64 MB"

echo ""
echo "Backup:"
echo "$BACKUP_DIR"

echo ""
echo -e "${BGreen}SSH Listening:${NC}"

ss -lntp 2>/dev/null |
    grep -E ':(22|2222|2269)\b' ||
    true

echo ""
echo -e "${BGreen}UDP Custom:${NC}"

ss -lunp 2>/dev/null |
    grep ":$UDP_PORT" ||
    true

echo ""
echo -e "${BGreen}UDP Custom Service:${NC}"

systemctl --no-pager --full status udp-custom |
    head -20 ||
    true

echo ""
echo -e "${YELLOW}คำสั่งตรวจสอบ:${NC}"

echo "systemctl status udp-custom"
echo "journalctl -u udp-custom -f"
echo "ss -lunp | grep 36712"
echo "ss -lntp | grep ':22'"
echo "iptables -L INPUT -n --line-numbers"
echo "sysctl net.core.rmem_max"
echo "sysctl net.core.wmem_max"
echo "sysctl net.ipv4.tcp_congestion_control"

echo ""
echo -e "${YELLOW}สำคัญ:${NC}"
echo "ให้เปิด SSH Session ใหม่ทดสอบ Port 22 ก่อนปิด Session เดิม"
echo "หาก VPS มี Cloud Firewall / Security Group ต้องเปิด TCP 22 ด้วย"

echo ""
echo -e "${BGreen}ติดตั้งเสร็จสิ้น${NC}"

# ============================================================
# CLEANUP
# ============================================================

rm -f \
    /root/slowdns.sh \
    /root/openvpn.sh

exit 0
