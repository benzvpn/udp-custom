#!/bin/bash
# =========================================================
# VPN AUTO SETUP V2 - STABLE EDITION
# Ubuntu 20.04 / 22.04 / 24.04
#
# Services:
# SSH        : 22 / 2222 / 2269
# OpenVPN    : TCP 1194 / UDP 2200
# Squid      : 3128 / 8000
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
    echo -e "${GREEN}[ OK ]${NC} $1"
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
    error "กรุณารัน Script ด้วย root"
    exit 1
fi

# =========================================================
# OS CHECK
# =========================================================

if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS_NAME="${ID:-unknown}"
    OS_VERSION="${VERSION_ID:-unknown}"
else
    error "ไม่สามารถตรวจสอบ OS"
    exit 1
fi

info "OS: $OS_NAME $OS_VERSION"

if [[ "$OS_NAME" != "ubuntu" && "$OS_NAME" != "debian" ]]; then
    warn "Script นี้ทดสอบกับ Ubuntu / Debian"
fi

# =========================================================
# GET VPS IP
# =========================================================

MYIP=$(curl -4 -fsS --max-time 10 https://ifconfig.co 2>/dev/null || true)

if [[ -z "$MYIP" ]]; then
    MYIP=$(hostname -I 2>/dev/null | awk '{print $1}')
fi

if [[ -z "$MYIP" ]]; then
    error "ไม่พบ IP VPS"
    exit 1
fi

info "VPS IP: $MYIP"

# =========================================================
# GET DOMAIN
# =========================================================

DOMAIN=""

if [[ -f /etc/xray/domain ]]; then
    DOMAIN=$(head -n1 /etc/xray/domain | tr -d '[:space:]')
fi

if [[ -z "$DOMAIN" && -f /root/domain ]]; then
    DOMAIN=$(head -n1 /root/domain | tr -d '[:space:]')
fi

if [[ -z "$DOMAIN" ]]; then
    DOMAIN="$MYIP"
    warn "ไม่พบ Domain ใช้ IP แทน: $DOMAIN"
fi

echo "$DOMAIN" > /root/domain

info "Domain: $DOMAIN"

# =========================================================
# GET NETWORK INTERFACE
# =========================================================

NET_IFACE=$(ip -4 route show default 2>/dev/null |
    awk '{print $5}' |
    head -n1)

if [[ -z "$NET_IFACE" ]]; then
    error "ไม่พบ Network Interface"
    exit 1
fi

info "Network Interface: $NET_IFACE"

# =========================================================
# BACKUP
# =========================================================

BACKUP_DIR="/root/vpn-backup-$(date +%Y%m%d-%H%M%S)"

mkdir -p "$BACKUP_DIR"

if [[ -f /etc/ssh/sshd_config ]]; then
    cp -a /etc/ssh/sshd_config "$BACKUP_DIR/sshd_config"
fi

if [[ -f /etc/squid/squid.conf ]]; then
    cp -a /etc/squid/squid.conf "$BACKUP_DIR/squid.conf"
fi

if command -v iptables-save >/dev/null 2>&1; then
    iptables-save > "$BACKUP_DIR/iptables.rules" 2>/dev/null || true
fi

ok "Backup: $BACKUP_DIR"

# =========================================================
# APT UPDATE
# =========================================================

export DEBIAN_FRONTEND=noninteractive

info "Update Package"

apt-get update -y

# =========================================================
# INSTALL BASIC PACKAGE
# =========================================================

apt-get install -y \
    curl \
    wget \
    ca-certificates \
    iptables \
    iptables-persistent \
    netfilter-persistent \
    openssh-server \
    nginx

ok "ติดตั้ง Package พื้นฐานสำเร็จ"

# =========================================================
# INSTALL SQUID
# =========================================================

info "ติดตั้ง Squid"

apt-get install -y squid

if ! command -v squid >/dev/null 2>&1; then
    error "ติดตั้ง Squid ไม่สำเร็จ"
    exit 1
fi

# =========================================================
# DOWNLOAD SQUID CONFIG
# =========================================================

SQUID_URL="https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/squid3.conf"

info "ดาวน์โหลด Squid Config"

TMP_SQUID="/tmp/squid.conf"

if curl -fsSL \
    --connect-timeout 10 \
    --max-time 30 \
    "$SQUID_URL" \
    -o "$TMP_SQUID"; then

    if [[ -s "$TMP_SQUID" ]]; then

        cp "$TMP_SQUID" /etc/squid/squid.conf

        ok "ดาวน์โหลด Squid Config สำเร็จ"

    else

        warn "Squid Config ว่าง ใช้ Config เดิม"

    fi

else

    warn "ดาวน์โหลด Squid Config ไม่สำเร็จ"
    warn "ใช้ Config เดิมของระบบ"

fi

rm -f "$TMP_SQUID"

# =========================================================
# REPLACE VPS IP
# =========================================================

if [[ -f /etc/squid/squid.conf ]]; then

    sed -i \
        "s/xxxxxxxxx/${MYIP}/g" \
        /etc/squid/squid.conf

fi

# =========================================================
# SQUID CONFIG TEST
# =========================================================

info "ตรวจสอบ Squid Config"

if squid -k parse >/dev/null 2>&1; then

    ok "Squid Config ถูกต้อง"

else

    error "Squid Config มีปัญหา"

    squid -k parse || true

    if [[ -f "$BACKUP_DIR/squid.conf" ]]; then

        warn "กำลังกู้คืน Squid Config"

        cp "$BACKUP_DIR/squid.conf" \
            /etc/squid/squid.conf

    fi

fi

# =========================================================
# FIREWALL
# =========================================================

info "ตั้งค่า Firewall"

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

    fi
}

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

# Web
allow_tcp 80
allow_tcp 443

# Nginx Panel
allow_tcp 81

# SlowDNS
allow_udp 5300

# UDP Custom
allow_udp 36712

netfilter-persistent save >/dev/null 2>&1 || true

ok "Firewall สำเร็จ"

# =========================================================
# INSTALL OPENVPN SCRIPT
# =========================================================

info "ติดตั้ง OpenVPN"

cd /root

rm -f /root/vpn.sh

VPN_URL="https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/vpn.sh"

if curl -fsSL \
    --connect-timeout 10 \
    --max-time 60 \
    "$VPN_URL" \
    -o /root/vpn.sh; then

    chmod +x /root/vpn.sh

    if [[ -s /root/vpn.sh ]]; then

        ok "ดาวน์โหลด vpn.sh สำเร็จ"

        # รัน Installer
        if /root/vpn.sh; then

            ok "ติดตั้ง OpenVPN สำเร็จ"

        else

            warn "vpn.sh ทำงานไม่สมบูรณ์"
            warn "ตรวจสอบ Log ของ OpenVPN"

        fi

    else

        error "vpn.sh ว่าง"
    fi

else

    error "ดาวน์โหลด vpn.sh ไม่สำเร็จ"
fi

# =========================================================
# FIX WEB DIRECTORY
# =========================================================

if [[ -d /home/vps/public_html ]]; then

    chown -R www-data:www-data \
        /home/vps/public_html \
        2>/dev/null || true

    chmod -R 755 \
        /home/vps/public_html \
        2>/dev/null || true

    ok "ตั้งค่า Public HTML"

fi

# =========================================================
# SAFE SSH RESTART
# =========================================================

info "ตรวจสอบ SSH Config"

if sshd -t; then

    systemctl restart ssh

    ok "SSH Restart สำเร็จ"

else

    error "SSH Config ผิด"

    if [[ -f "$BACKUP_DIR/sshd_config" ]]; then

        cp "$BACKUP_DIR/sshd_config" \
            /etc/ssh/sshd_config

        systemctl restart ssh

        warn "กู้คืน SSH Config แล้ว"

    else

        error "ไม่พบ Backup SSH"
    fi

fi

# =========================================================
# RESTART SERVICES
# =========================================================

restart_service() {

    local SERVICE="$1"

    if systemctl list-unit-files \
        | grep -q "^${SERVICE}.service"; then

        if systemctl restart "$SERVICE" \
            >/dev/null 2>&1; then

            ok "Restart $SERVICE"

        else

            warn "$SERVICE Restart ไม่สำเร็จ"

        fi

    else

        warn "$SERVICE ไม่ได้ติดตั้ง"

    fi
}

restart_service squid
restart_service nginx
restart_service openvpn
restart_service dropbear
restart_service fail2ban
restart_service stunnel4
restart_service vnstat

# =========================================================
# WAIT
# =========================================================

sleep 3

# =========================================================
# CHECK PORTS
# =========================================================

echo ""
echo "======================================================"
echo "              SERVICE & PORT CHECK"
echo "======================================================"

ss -lntup 2>/dev/null |
    grep -E \
    ':(22|2222|2269|80|81|443|222|777|109|143|3128|8000|1194|2200|5300|36712)\b' \
    || true

# =========================================================
# SERVICE STATUS
# =========================================================

echo ""
echo "======================================================"
echo "              SERVICE STATUS"
echo "======================================================"

for SERVICE in ssh squid nginx openvpn; do

    if systemctl is-active --quiet "$SERVICE"; then

        echo -e "$SERVICE : ${GREEN}RUNNING${NC}"

    else

        echo -e "$SERVICE : ${RED}STOPPED${NC}"

    fi

done

# =========================================================
# FINAL
# =========================================================

echo ""
echo "======================================================"
echo "              VPN INSTALL COMPLETE"
echo "======================================================"

echo "VPS IP       : $MYIP"
echo "Domain       : $DOMAIN"
echo "Interface    : $NET_IFACE"

echo ""
echo "SSH"
echo "  TCP 22"
echo "  TCP 2222"
echo "  TCP 2269"

echo ""
echo "OpenVPN"
echo "  TCP 1194"
echo "  UDP 2200"

echo ""
echo "Squid"
echo "  TCP 3128"
echo "  TCP 8000"

echo ""
echo "Web"
echo "  TCP 80"
echo "  TCP 443"
echo "  TCP 81"

echo ""
echo "Backup"
echo "  $BACKUP_DIR"

echo ""
echo "======================================================"

echo "ติดตั้งเสร็จแล้ว"
echo "กรุณาทดสอบ SSH Port 22 ก่อนออกจาก Session ปัจจุบัน"

echo ""

# =========================================================
# SAVE LOG
# =========================================================

{
    echo "======================================"
    echo "VPN INSTALL LOG"
    echo "DATE       : $(date)"
    echo "IP         : $MYIP"
    echo "DOMAIN     : $DOMAIN"
    echo "INTERFACE  : $NET_IFACE"
    echo "BACKUP     : $BACKUP_DIR"
    echo "======================================"
} >> /root/log-install.txt

# ไม่ลบ vpn.sh เพื่อใช้ตรวจสอบย้อนหลัง
exit 0
