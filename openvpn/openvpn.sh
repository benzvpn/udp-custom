#!/bin/bash
# =========================================
# Quick Setup | Script Setup Manager
# Edition : Stable Edition 1.0 (FIXED)
# Auther  : givpn
# (C) Copyright 2023
# =========================================
set +Eeuo pipefail

# ====== COLORS ======
BGreen='\e[1;32m'; GREEN='\e[0;32m'; RED='\e[1;31m'
YELLOW='\e[1;33m'; CYAN='\e[1;36m'; NC='\e[0m'

info(){ echo -e "${CYAN}[INFO]${NC} $1"; }
ok(){ echo -e "${BGreen}[ OK ]${NC} $1"; }
warn(){ echo -e "${YELLOW}[WARN]${NC} $1"; }
err(){ echo -e "${RED}[ERR ]${NC} $1"; }

# ====== ROOT CHECK ======
[[ "$EUID" -ne 0 ]] && { err "กรุณารันด้วย root เท่านั้น"; exit 1; }

# ====== OS DETECT ======
. /etc/os-release 2>/dev/null
info "OS: ${ID:-unknown} ${VERSION_ID:-unknown}"

# ====== DOMAIN ======
if [[ -f /etc/xray/domain ]]; then
  domain=$(head -1 /etc/xray/domain)
elif [[ -f /root/domain ]]; then
  domain=$(head -1 /root/domain)
else
  domain=""
fi
echo "$domain" > /root/domain 2>/dev/null || true

# ====== VPS IP ======
MYIP=$(curl -4 -fsS --max-time 10 https://ifconfig.co 2>/dev/null \
    || curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null \
    || hostname -I | awk '{print $1}')
[[ -z "$MYIP" ]] && { err "หา IP VPS ไม่ได้"; exit 1; }
MYIP2="s/xxxxxxxxx/$MYIP/g"
info "VPS IP : $MYIP"
[[ -z "$domain" ]] && domain="$MYIP"
info "Domain : $domain"

# ====== NETWORK INTERFACE ======
ANU=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -1)
[[ -z "$ANU" ]] && { err "หา Network Interface ไม่ได้"; exit 1; }
info "IFACE  : $ANU"

# ====== DNS BACKUP ======
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" >> /etc/resolv.conf 2>/dev/null || true

# ====== UPDATE + BASE PKG ======
export DEBIAN_FRONTEND=noninteractive
apt update -y >/dev/null 2>&1
apt install -y curl ca-certificates openssl iptables iptables-persistent \
  netfilter-persistent nginx 2>/dev/null
ok "ติดตั้ง Package ฐานเสร็จ"

# =========================================
# 🔧 SQUID PROXY (FIXED)
# =========================================
clear
echo -e "${BGreen}>>> Proses Download & Install Squid..${NC}"
sleep 1

# ติดตั้งเฉพาะตัวที่ถูกต้องตาม OS
if [[ "$ID" == "ubuntu" ]]; then
  apt -y install squid
else
  apt -y install squid
fi

# ลองโหลด config จาก benz 3 ครั้ง
SQ_URL="https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/squid3.conf"
TMP_SQ="/tmp/squid.conf"
SQ_OK=0
for i in 1 2 3; do
  curl -4 -fsSL --connect-timeout 10 --max-time 30 "$SQ_URL" -o "$TMP_SQ" 2>/dev/null && { SQ_OK=1; break; }
  sleep 2
done

if [[ $SQ_OK -eq 1 && -s "$TMP_SQ" ]]; then
  cp "$TMP_SQ" /etc/squid/squid.conf
  sed -i "$MYIP2" /etc/squid/squid.conf
  ok "โหลด Squid Config จาก benz เสร็จ"
else
  warn "โหลดไม่ได้ สร้าง Squid Config เอง"
  cat > /etc/squid/squid.conf <<EOF
acl manager proto cache_object
acl localhost src 127.0.0.1/32 ::1
acl to_localhost dst 127.0.0.0/8 0.0.0.0/32 ::1
acl SSL_ports port 22 443
acl Safe_ports port 22 80 21 443 70 210 280 488 591 777 1025-65535
acl CONNECT method CONNECT
acl SSH dst ${MYIP}/32
http_access allow SSH
http_access allow manager localhost
http_access deny manager
http_access allow localhost
http_access deny to_localhost
http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access deny all
http_port 3128
http_port 8000
coredump_dir /var/spool/squid
refresh_pattern ^ftp: 1440 20% 10080
refresh_pattern ^gopher: 1440 0% 1440
refresh_pattern -i (/cgi-bin/|\?) 0 0% 0
refresh_pattern . 0 20% 4320
visible_hostname givpn
EOF
fi
rm -f "$TMP_SQ"
squid -k parse >/dev/null 2>&1 || warn "Squid Config มีเตือนเล็กน้อย"
ok "ติดตั้ง Squid เสร็จ"

# =========================================
# 🔧 OPENVPN (FIXED — NO MORE vpn.zip ERROR)
# =========================================
clear
echo -e "${BGreen}>>> Proses Download & Install OpenVPN..${NC}"
sleep 1

apt install -y openvpn easy-rsa unzip 2>/dev/null

# BACKUP
BACKUP="/root/openvpn-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP"
[[ -d /etc/openvpn ]] && cp -a /etc/openvpn "$BACKUP/" 2>/dev/null || true
ok "Backup → $BACKUP"

# IP FORWARD
echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-openvpn.conf
sysctl --system >/dev/null 2>&1

# ==== TRY DOWNLOAD vpn.zip FROM BENZ ====
cd /etc/openvpn
rm -f vpn.zip
ZIP_OK=0
for i in 1 2 3; do
  curl -4 -fsSL --connect-timeout 10 --max-time 60 \
    -o vpn.zip "https://github.com/benzvpn/udp-custom/raw/master/openvpn/vpn.zip" 2>/dev/null
  [[ -s vpn.zip ]] && { ZIP_OK=1; break; }
  sleep 2
done

if [[ $ZIP_OK -eq 1 ]]; then
  # ==== MODE A : ใช้ไฟล์ vpn.zip ของ benz ====
  unzip -o vpn.zip >/dev/null 2>&1
  rm -f vpn.zip
  chown -R root:root /etc/openvpn
  ok "ติดตั้ง OpenVPN จาก vpn.zip เสร็จ"

  # PAM PLUGIN
  mkdir -p /usr/lib/openvpn
  for f in /usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
           /usr/lib/aarch64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
           /usr/lib/openvpn/plugins/openvpn-plugin-auth-pam.so; do
    [[ -f "$f" ]] && { cp -f "$f" /usr/lib/openvpn/openvpn-plugin-auth-pam.so; break; }
  done

  # FIND CONFIG
  TCP_CONF=$(find /etc/openvpn -type f -name '*tcp*1194*.conf' | head -1)
  UDP_CONF=$(find /etc/openvpn -type f -name '*udp*2200*.conf' | head -1)
  [[ -z "$TCP_CONF" ]] && TCP_CONF="/etc/openvpn/server/server-tcp-1194.conf"
  [[ -z "$UDP_CONF" ]] && UDP_CONF="/etc/openvpn/server/server-udp-2200.conf"

else
  # ==== MODE B : FALLBACK — สร้างเองทั้งหมด ไม่ต้อง vpn.zip ====
  warn "โหลด vpn.zip ไม่ได้ → สร้าง OpenVPN + CA + Cert เองอัตโนมัติ"
  mkdir -p /etc/openvpn/server /etc/openvpn/client /root/easy-rsa
  ln -sf /usr/share/easy-rsa/* /root/easy-rsa/ 2>/dev/null || true

  cd /root/easy-rsa
  ./easyrsa init-pki >/dev/null 2>&1
  ./easyrsa build-ca nopass >/dev/null 2>&1 <<< $'\n'
  ./easyrsa build-server-full server nopass >/dev/null 2>&1 <<< $'yes\n'
  ./easyrsa build-client-full client nopass >/dev/null 2>&1 <<< $'yes\n'
  ./easyrsa gen-dh >/dev/null 2>&1
  openvpn --genkey --secret pki/ta.key 2>/dev/null || true

  cp pki/ca.crt pki/issued/server.crt pki/private/server.key pki/dh.pem pki/ta.key /etc/openvpn/server/ 2>/dev/null || true

  TCP_CONF="/etc/openvpn/server/server-tcp-1194.conf"
  UDP_CONF="/etc/openvpn/server/server-udp-2200.conf"

  cat > "$TCP_CONF" <<EOF
port 1194
proto tcp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
tls-auth ta.key 0
server 10.6.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group nogroup
persist-key
persist-tun
status /var/log/openvpn-tcp.log
verb 3
EOF

  cat > "$UDP_CONF" <<EOF
port 2200
proto udp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
tls-auth ta.key 0
server 10.7.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group nogroup
persist-key
persist-tun
status /var/log/openvpn-udp.log
verb 3
EOF
  ok "สร้าง OpenVPN เสร็จ (Fallback Mode)"
fi

# =========================================
# 🔥 FIREWALL + NAT
# =========================================
info "ตั้งค่า Firewall + NAT"
alw_tcp(){ iptables -C INPUT -p tcp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $1 -j ACCEPT; }
alw_udp(){ iptables -C INPUT -p udp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $1 -j ACCEPT; }

# SSH
for p in 22 222 109 143 2222 2269; do alw_tcp $p; done
# Squid
alw_tcp 3128; alw_tcp 8000
# OpenVPN
alw_tcp 1194; alw_udp 2200
# SlowDNS + UDP Custom
alw_udp 5300; alw_udp 36712
# Web / TLS
for p in 80 81 443 777; do alw_tcp $p; done
# Badvpn
for p in $(seq 7100 7900); do alw_udp $p 2>/dev/null; done

# NAT
iptables -t nat -C POSTROUTING -s 10.6.0.0/24 -o "$ANU" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.6.0.0/24 -o "$ANU" -j MASQUERADE
iptables -t nat -C POSTROUTING -s 10.7.0.0/24 -o "$ANU" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.7.0.0/24 -o "$ANU" -j MASQUERADE
iptables -C FORWARD -s 10.6.0.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s 10.6.0.0/24 -j ACCEPT
iptables -C FORWARD -s 10.7.0.0/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s 10.7.0.0/24 -j ACCEPT
netfilter-persistent save >/dev/null 2>&1 || true
ok "Firewall + NAT เสร็จ"

# =========================================
# 🚀 START OPENVPN
# =========================================
systemctl daemon-reload
if [[ -f "$TCP_CONF" ]]; then
  T=$(basename "$TCP_CONF" .conf)
  systemctl enable --now "openvpn-server@$T" >/dev/null 2>&1 || true
fi
if [[ -f "$UDP_CONF" ]]; then
  U=$(basename "$UDP_CONF" .conf)
  systemctl enable --now "openvpn-server@$U" >/dev/null 2>&1 || true
fi
sleep 2

# =========================================
# 📄 CLIENT .OVPN FILES
# =========================================
mkdir -p /home/vps/public_html
CA_FILE="/etc/openvpn/server/ca.crt"
[[ ! -f "$CA_FILE" && -f /root/easy-rsa/pki/ca.crt ]] && CA_FILE="/root/easy-rsa/pki/ca.crt"
CA=$( [[ -f "$CA_FILE" ]] && cat "$CA_FILE" || echo "" )

cat > /etc/openvpn/client-tcp-1194.ovpn <<EOF
setenv FRIENDLY_NAME "OVPN TCP 1194"
client
dev tun
proto tcp-client
remote $domain 1194
http-proxy $MYIP 8000
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
auth-user-pass
auth SHA256
verb 3
<ca>
$CA
</ca>
EOF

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
<ca>
$CA
</ca>
EOF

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
<ca>
$CA
</ca>
EOF

cp -f /etc/openvpn/client-tcp-1194.ovpn /home/vps/public_html/client-tcp-1194.ovpn
cp -f /etc/openvpn/client-udp-2200.ovpn /home/vps/public_html/client-udp-2200.ovpn
cp -f /etc/openvpn/client-tcp-ssl.ovpn    /home/vps/public_html/client-tcp-ssl.ovpn
chown -R www-data:www-data /home/vps/public_html 2>/dev/null || true
chmod 644 /home/vps/public_html/*.ovpn
ok "สร้างไฟล์ Client .ovpn เสร็จ"

# =========================================
# 🔄 RESTART ALL SERVICES (SYSTEMD)
# =========================================
clear
echo -e "$BGreen[SERVICE]$NC Restart All service SSH & OVPN"
for sv in nginx openvpn squid cron ssh dropbear fail2ban stunnel4 vnstat; do
  systemctl restart "$sv" >/dev/null 2>&1 && echo -e "[ ${BGreen}ok${NC} ] Restarting $sv" || true
  sleep 0.3
done
sleep 1

# =========================================
# 📝 LOG INSTALL + LOGO givpn
# =========================================
clear
LOG="/root/log-install.txt"
: > "$LOG"

logo(){
tee -a "$LOG" <<'EOF'
==================================================================
      ___                                    ___         ___      
     /  /\        ___           ___         /  /\       /__/\     
    /  /:/_      /  /\         /__/\       /  /::\      \  \:\    
   /  /:/ /\    /  /:/         \  \:\     /  /:/\:\      \  \:\   
  /  /:/_/::\  /__/::\          \  \:\   /  /:/~/:/  _____\__\:\  
 /__/:/__\/\:\ \__\/\:\__   ___  \__\:\ /__/:/ /:/  /__/::::::::\ 
 \  \:\ /~~/:/    \  \:\/\ /__/\ |  |:| \  \:\/:/   \  \:\~~\~~\/ 
  \  \:\  /:/      \__\::/ \  \:\|  |:|  \  \::/     \  \:\  ~~~  
   \  \:\/:/       /__/:/   \  \:\__|:|   \  \:\      \  \:\      
    \  \::/        \__\/     \__\::::/     \  \:\      \  \:\     
     \__\/                       ~~~~       \__\/       \__\/ 1.0 
==================================================================
EOF
}
logo

{
echo ""
echo "   >>> Service & Port"
echo "   - OpenSSH                  : 22"
echo "   - OpenVPN TCP              : 1194"
echo "   - OpenVPN UDP              : 2200"
echo "   - Squid Proxy              : 3128, 8000"
echo "   - SSH Websocket            : 80"
echo "   - SSH SSL Websocket        : 443"
echo "   - Stunnel4                 : 222, 777"
echo "   - Dropbear                 : 109, 143"
echo "   - Badvpn                   : 7100-7900"
echo "   - Nginx                    : 81"
echo "   - Vmess/Vless/Trojan/SS    : 443 (WS TLS / gRPC)"
echo "   - Vmess/Vless/Trojan/SS    : 80  (WS none TLS)"
echo ""
echo "   >>> VPS Info"
echo "   - IP        : $MYIP"
echo "   - Domain    : $domain"
echo "   - Interface : $ANU"
echo ""
echo "   >>> Client Files"
echo "   - /home/vps/public_html/client-tcp-1194.ovpn"
echo "   - /home/vps/public_html/client-udp-2200.ovpn"
echo "   - /home/vps/public_html/client-tcp-ssl.ovpn"
echo ""
echo "=============================Contact=============================="
echo "---------------------------t.me/givpn-----------------------------"
echo "=================================================================="
} | tee -a "$LOG"

# ====== FINAL STATUS ======
echo ""
echo -e "${BGreen}===== LISTEN PORTS =====${NC}"
ss -lntup 2>/dev/null | grep -E ':(22|109|143|222|443|777|80|81|3128|8000|1194|2200|5300|36712)\b' || true
echo ""
echo -e "${BGreen}===== OPENVPN STATUS =====${NC}"
systemctl --no-pager --type=service | grep -i openvpn || true
echo ""
ok "✅ ติดตั้ง givpn 1.0 เสร็จสมบูรณ์"
warn "⚠️  ทดสอบเชื่อม SSH ก่อนปิด Session นี้"
echo ""

rm -f /root/openvpn.sh 2>/dev/null || true
cd
sleep 3
clear
exit 0
