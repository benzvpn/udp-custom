#!/bin/bash
# =========================================================
# OpenVPN V2 Stable Edition
# Ubuntu 20.04 / 22.04 / 24.04
#
# TCP 1194  -> OpenVPN TCP
# UDP 2200  -> OpenVPN UDP
# Squid     -> 8000 (TCP OpenVPN Proxy)
#
# SSH:
# 22 / 2222 / 2269
#
# =========================================================

set -Eeuo pipefail

# =========================================================
# COLORS
# =========================================================

GREEN='\e[1;32m'
RED='\e[1;31m'
YELLOW='\e[1;33m'
CYAN='\e[1;36m'
NC='\e[0m'

info() {
    echo -e "${CYAN}[INFO]${NC} $1"
}

ok() {
    echo -e "${GREEN}[OK]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# =========================================================
# ROOT CHECK
# =========================================================

if [[ "$EUID" -ne 0 ]]; then
    error "กรุณารันด้วย root"
    exit 1
fi

# =========================================================
# DETECT VPS IP
# =========================================================

MYIP=$(curl -4 -s --max-time 10 https://ifconfig.co || true)

if [[ -z "$MYIP" ]]; then
    MYIP=$(hostname -I | awk '{print $1}')
fi

# =========================================================
# DETECT NETWORK INTERFACE
# =========================================================

ANU=$(ip -4 route show default 2>/dev/null |
    awk '{print $5}' |
    head -1)

if [[ -z "$ANU" ]]; then
    error "ไม่พบ Network Interface"
    exit 1
fi

info "VPS IP       : $MYIP"
info "Network      : $ANU"

# =========================================================
# DOMAIN
# =========================================================

if [[ -f /root/domain ]]; then

    domain=$(cat /root/domain | head -1)

elif [[ -f /etc/xray/domain ]]; then

    domain=$(cat /etc/xray/domain | head -1)

else

    domain="$MYIP"

fi

info "Domain       : $domain"

# =========================================================
# INSTALL PACKAGES
# =========================================================

export DEBIAN_FRONTEND=noninteractive

info "ติดตั้ง OpenVPN"

apt-get update -y

apt-get install -y \
    openvpn \
    easy-rsa \
    openssl \
    iptables \
    iptables-persistent \
    netfilter-persistent \
    curl \
    wget \
    unzip \
    ca-certificates

ok "ติดตั้ง Package สำเร็จ"

# =========================================================
# BACKUP
# =========================================================

BACKUP_DIR="/root/openvpn-backup-$(date +%Y%m%d-%H%M%S)"

mkdir -p "$BACKUP_DIR"

if [[ -d /etc/openvpn ]]; then
    cp -a /etc/openvpn "$BACKUP_DIR/" 2>/dev/null || true
fi

ok "Backup: $BACKUP_DIR"

# =========================================================
# ENABLE IP FORWARD
# =========================================================

info "เปิด IPv4 Forwarding"

cat > /etc/sysctl.d/99-openvpn.conf <<EOF
net.ipv4.ip_forward=1
EOF

sysctl --system >/dev/null

if [[ "$(sysctl -n net.ipv4.ip_forward)" == "1" ]]; then
    ok "IPv4 Forwarding เปิดแล้ว"
else
    warn "ไม่สามารถเปิด IPv4 Forwarding"
fi

# =========================================================
# DOWNLOAD VPN PACKAGE
# =========================================================

cd /etc/openvpn

rm -f vpn.zip

info "ดาวน์โหลด OpenVPN Package"

if ! wget -q \
    --timeout=30 \
    -O vpn.zip \
    "https://github.com/benzvpn/udp-custom/raw/master/openvpn/vpn.zip"; then

    error "ดาวน์โหลด vpn.zip ไม่สำเร็จ"
    exit 1
fi

if [[ ! -s vpn.zip ]]; then
    error "vpn.zip ว่างหรือไม่ถูกต้อง"
    exit 1
fi

unzip -o vpn.zip

rm -f vpn.zip

chown -R root:root /etc/openvpn

ok "ติดตั้ง OpenVPN Package สำเร็จ"

# =========================================================
# AUTH PAM PLUGIN
# =========================================================

mkdir -p /usr/lib/openvpn

PAM_PLUGIN=""

for FILE in \
    /usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
    /usr/lib/aarch64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
    /usr/lib/openvpn/plugins/openvpn-plugin-auth-pam.so
do

    if [[ -f "$FILE" ]]; then
        PAM_PLUGIN="$FILE"
        break
    fi

done

if [[ -n "$PAM_PLUGIN" ]]; then

    cp -f "$PAM_PLUGIN" \
        /usr/lib/openvpn/openvpn-plugin-auth-pam.so

    ok "ติดตั้ง PAM Plugin"

else

    warn "ไม่พบ OpenVPN PAM Plugin"

fi

# =========================================================
# CHECK OPENVPN CONFIG
# =========================================================

TCP_CONFIG="/etc/openvpn/server/server-tcp-1194.conf"
UDP_CONFIG="/etc/openvpn/server/server-udp-2200.conf"

# บางสคริปต์อาจใช้ path อื่น
if [[ ! -f "$TCP_CONFIG" ]]; then

    TCP_CONFIG=$(find /etc/openvpn \
        -type f \
        -name '*tcp*1194*.conf' \
        | head -1 || true)

fi

if [[ ! -f "$UDP_CONFIG" ]]; then

    UDP_CONFIG=$(find /etc/openvpn \
        -type f \
        -name '*udp*2200*.conf' \
        | head -1 || true)

fi

if [[ -z "${TCP_CONFIG:-}" || ! -f "$TCP_CONFIG" ]]; then
    warn "ไม่พบ TCP 1194 Config"
fi

if [[ -z "${UDP_CONFIG:-}" || ! -f "$UDP_CONFIG" ]]; then
    warn "ไม่พบ UDP 2200 Config"
fi

# =========================================================
# FIREWALL FUNCTIONS
# =========================================================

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

        info "เปิด TCP $PORT"

    fi
}

allow_udp() {

    local PORT="$1"

    if ! iptables \
        -C INPUT \
        -p udp \
        --dport "$PORT" \
        -j ACCEPT 2>/dev/null; then

        iptables \
            -I INPUT \
            -p udp \
            --dport "$PORT" \
            -j ACCEPT

        info "เปิด UDP $PORT"

    fi
}

# =========================================================
# FIREWALL
# =========================================================

info "ตั้งค่า Firewall"

# SSH
allow_tcp 22
allow_tcp 2222
allow_tcp 2269

# Squid
allow_tcp 3128
allow_tcp 8000

# OpenVPN
allow_tcp 1194
allow_udp 2200

# SlowDNS
allow_udp 5300

# UDP Custom
allow_udp 36712

# =========================================================
# NAT
# =========================================================

info "ตั้งค่า OpenVPN NAT"

# TCP VPN Network
if ! iptables \
    -t nat \
    -C POSTROUTING \
    -s 10.6.0.0/24 \
    -o "$ANU" \
    -j MASQUERADE 2>/dev/null; then

    iptables \
        -t nat \
        -A POSTROUTING \
        -s 10.6.0.0/24 \
        -o "$ANU" \
        -j MASQUERADE

fi

# UDP VPN Network
if ! iptables \
    -t nat \
    -C POSTROUTING \
    -s 10.7.0.0/24 \
    -o "$ANU" \
    -j MASQUERADE 2>/dev/null; then

    iptables \
        -t nat \
        -A POSTROUTING \
        -s 10.7.0.0/24 \
        -o "$ANU" \
        -j MASQUERADE

fi

# Forward
iptables -C FORWARD \
    -s 10.6.0.0/24 \
    -j ACCEPT 2>/dev/null || \
iptables -I FORWARD \
    -s 10.6.0.0/24 \
    -j ACCEPT

iptables -C FORWARD \
    -s 10.7.0.0/24 \
    -j ACCEPT 2>/dev/null || \
iptables -I FORWARD \
    -s 10.7.0.0/24 \
    -j ACCEPT

netfilter-persistent save >/dev/null 2>&1 || true

ok "NAT และ Firewall สำเร็จ"

# =========================================================
# SYSTEMD SERVICE
# =========================================================

systemctl daemon-reload

# =========================================================
# START TCP 1194
# =========================================================

if [[ -f "$TCP_CONFIG" ]]; then

    TCP_NAME=$(basename "$TCP_CONFIG" .conf)

    info "เริ่ม OpenVPN TCP 1194"

    systemctl enable \
        "openvpn-server@$TCP_NAME" \
        >/dev/null 2>&1 || true

    systemctl restart \
        "openvpn-server@$TCP_NAME" \
        || warn "TCP Service Start Failed"

fi

# =========================================================
# START UDP 2200
# =========================================================

if [[ -f "$UDP_CONFIG" ]]; then

    UDP_NAME=$(basename "$UDP_CONFIG" .conf)

    info "เริ่ม OpenVPN UDP 2200"

    systemctl enable \
        "openvpn-server@$UDP_NAME" \
        >/dev/null 2>&1 || true

    systemctl restart \
        "openvpn-server@$UDP_NAME" \
        || warn "UDP Service Start Failed"

fi

sleep 3

# =========================================================
# CREATE CLIENT CONFIG DIRECTORY
# =========================================================

mkdir -p /home/vps/public_html

# =========================================================
# CLIENT TCP 1194
# =========================================================

cat > /etc/openvpn/client-tcp-1194.ovpn <<EOF
setenv FRIENDLY_NAME "OVPN TCP 1194"

client
dev tun
proto tcp-client

remote $domain 1194

# Squid Proxy
http-proxy $MYIP 8000

resolv-retry infinite
nobind

persist-key
persist-tun

remote-cert-tls server

auth-user-pass

auth SHA256

verb 3
EOF

# =========================================================
# CLIENT UDP 2200
# =========================================================

cat > /etc/openvpn/client-udp-2200.ovpn <<EOF
setenv FRIENDLY_NAME "OVPN UDP 2200"

client
dev tun
proto udp

remote $domain 2200

resolv-retry infinite
nobind

persist-key
persist-tun

remote-cert-tls server

auth-user-pass

auth SHA256

verb 3
EOF

# =========================================================
# CLIENT SSL
# =========================================================

cat > /etc/openvpn/client-tcp-ssl.ovpn <<EOF
setenv FRIENDLY_NAME "OVPN SSL"

client
dev tun
proto tcp-client

remote $domain 443

resolv-retry infinite
nobind

persist-key
persist-tun

remote-cert-tls server

auth-user-pass

auth SHA256

verb 3
EOF

# =========================================================
# ADD CA CERTIFICATE
# =========================================================

CA_FILE="/etc/openvpn/server/ca.crt"

if [[ -f "$CA_FILE" ]]; then

    for CLIENT in \
        /etc/openvpn/client-tcp-1194.ovpn \
        /etc/openvpn/client-udp-2200.ovpn \
        /etc/openvpn/client-tcp-ssl.ovpn
    do

        if ! grep -q "<ca>" "$CLIENT"; then

            {
                echo "<ca>"
                cat "$CA_FILE"
                echo "</ca>"
            } >> "$CLIENT"

        fi

    done

    ok "เพิ่ม CA Certificate สำเร็จ"

else

    warn "ไม่พบ $CA_FILE"

fi

# =========================================================
# COPY CLIENT FILES
# =========================================================

cp -f \
    /etc/openvpn/client-tcp-1194.ovpn \
    /home/vps/public_html/client-tcp-1194.ovpn

cp -f \
    /etc/openvpn/client-udp-2200.ovpn \
    /home/vps/public_html/client-udp-2200.ovpn

cp -f \
    /etc/openvpn/client-tcp-ssl.ovpn \
    /home/vps/public_html/client-tcp-ssl.ovpn

chmod 644 /home/vps/public_html/*.ovpn

ok "สร้างไฟล์ Client สำเร็จ"

# =========================================================
# STATUS
# =========================================================

echo ""
echo "=========================================="
echo " OpenVPN V2 INSTALL COMPLETE"
echo "=========================================="

echo "VPS IP       : $MYIP"
echo "Domain       : $domain"
echo "Interface    : $ANU"

echo ""
echo "SSH:"
echo "TCP 22"
echo "TCP 2222"
echo "TCP 2269"

echo ""
echo "Squid:"
echo "TCP 3128"
echo "TCP 8000"

echo ""
echo "OpenVPN:"
echo "TCP 1194"
echo "UDP 2200"

echo ""
echo "SlowDNS:"
echo "UDP 5300"

echo ""
echo "UDP Custom:"
echo "UDP 36712"

echo ""
echo "Client Files:"
echo "/home/vps/public_html/client-tcp-1194.ovpn"
echo "/home/vps/public_html/client-udp-2200.ovpn"
echo "/home/vps/public_html/client-tcp-ssl.ovpn"

echo ""
echo "=========================================="

# =========================================================
# CHECK LISTEN PORTS
# =========================================================

echo ""
echo "===== LISTEN PORTS ====="

ss -lntup 2>/dev/null |
    grep -E \
    ':(22|2222|2269|3128|8000|1194|2200|5300|36712)\b' \
    || true

echo ""
echo "===== OPENVPN SERVICES ====="

systemctl --no-pager --type=service |
    grep -i openvpn ||
    true

echo ""
ok "ติดตั้งเสร็จสิ้น"
