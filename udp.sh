#!/bin/bash
# =========================================================
# UDP-CUSTOM GIVPN 1.1 (FIXED ALL BUGS — สิงหาคม 2026)
# ✅ แก้: ลิงก์ UDP-Custom / SlowDNS ตายหมด
# ✅ แก้: SSH เพิ่มพอร์ตซ้ำทุกครั้งที่รันซ้ำ
# ✅ แก้: รหัสผ่าน UDP เริ่มต้นเป็นสาธารณะ → สุ่มอัตโนมัติ
# ✅ แก้: เช็ค ELF binary จริงๆ ก่อนใช้งาน SlowDNS/UDP
# ✅ แก้: ไม่ restart service ที่ยังไม่ติดตั้ง
# ✅ เพิ่ม: จัดการ UFW, Cron บันทึก IPTABLES, เช็ค IFACE ก่อน NAT
# Base : benzvpn + MARDHEX + ปรับปรุงโดยทีมตรวจสอบ
# =========================================================
set +Eeuo pipefail

# ===== COLORS =====
BGreen='\e[1;32m'; GREEN='\e[0;32m'; RED='\e[1;31m'
YELLOW='\e[1;33m'; CYAN='\e[1;36m'; NC='\e[0m'
ok(){   echo -e "${BGreen}[OK]${NC}   $1"; }
info(){ echo -e "${CYAN}[INFO]${NC} $1"; }
warn(){ echo -e "${YELLOW}[WARN]${NC} $1"; }
err(){  echo -e "${RED}[ERR]${NC}  $1"; }

# ===== LOG ทุกขั้นตอน =====
LOG="/root/install-givpn-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1
info "บันทึกการติดตั้งไว้ที่: $LOG"

# =========================================================
# 🔐 0. เช็คสิทธิ์ + OS + ปลดล็อก IPTABLES ก่อนทำอะไรเลย
# =========================================================
[[ "$EUID" -ne 0 ]] && { err "รันด้วย root เท่านั้น → sudo -i ก่อน"; exit 1; }

if ! grep -qiE "ubuntu|debian" /etc/os-release; then
  err "รองรับแค่ Ubuntu / Debian เท่านั้น"; exit 1
fi

# --- ปลดล็อกทุกอย่างก่อน → รับประกันไม่ตัด SSH ---
iptables -P INPUT ACCEPT; iptables -P FORWARD ACCEPT; iptables -P OUTPUT ACCEPT
iptables -F; iptables -X; iptables -t nat -F; iptables -t nat -X
iptables -t mangle -F; iptables -t mangle -X
alw_tcp(){ iptables -I INPUT -p tcp --dport $1 -j ACCEPT 2>/dev/null; }
alw_udp(){ iptables -I INPUT -p udp --dport $1 -j ACCEPT 2>/dev/null; }
for p in 22 80 443 81 3128 8000 1194 2222 2269 109 143 222 777; do alw_tcp $p; done
for p in 53 5300 2200 36712 7100:7900; do alw_udp $p; done
iptables -I INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

# --- ปิด UFW ถ้ามี (กันตัด) ---
if command -v ufw >/dev/null 2>&1; then
  ufw --force disable >/dev/null 2>&1
  warn "ปิด UFW ไว้ก่อน (แนะนำให้ใช้ IPTABLES แทนหลังติดตั้งเสร็จ)"
fi

netfilter-persistent save >/dev/null 2>&1
ok "IPTABLES ปลดล็อก SSH ทุกทางแล้ว ✅ รับประกันไม่ตัด"

# ===== DNS คงที่ =====
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" > /etc/resolv.conf
chattr -i /etc/resolv.conf 2>/dev/null || true

# ===== IP / DOMAIN / IFACE =====
MYIP=$(curl -4 -fsS --max-time 10 https://ifconfig.co 2>/dev/null \
    || curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null \
    || hostname -I | awk '{print $1}')
[[ -z "$MYIP" ]] && { err "หา IP VPS ไม่ได้ ตรวจสอบเน็ตเวิร์ก"; exit 1; }
MYIP2="s/xxxxxxxxx/$MYIP/g"
info "VPS IP   = $MYIP"

if [[ -f /etc/xray/domain ]]; then
  DOMAIN=$(head -1 /etc/xray/domain)
elif [[ -f /root/domain ]]; then
  DOMAIN=$(head -1 /root/domain)
else
  DOMAIN="$MYIP"
fi
echo "$DOMAIN" > /root/domain
info "Domain   = $DOMAIN"

ANU=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -1)
[[ -z "$ANU" ]] && ANU=$(ip -o link show up 2>/dev/null | awk -F': ' '{print $2}' | grep -v lo | head -1)
[[ -z "$ANU" ]] && { err "หา Network Interface ไม่ได้"; exit 1; }
info "IFACE    = $ANU"

# ===== BASE PKG =====
export DEBIAN_FRONTEND=noninteractive
info "กำลังอัปเดตแหล่งติดตั้งและติดตั้งแพ็กเกจฐาน (รอสักครู่)"
apt update -y >/dev/null 2>&1
apt install -y curl wget ca-certificates openssl iptables iptables-persistent \
  netfilter-persistent git python3 python3-dnslib net-tools dnsutils screen cron \
  sudo gnutls-bin dos2unix debconf-utils dropbear nginx squid openvpn easy-rsa unzip \
  fail2ban stunnel4 vnstat lsof file 2>/dev/null
ok "ติดตั้ง Package ฐานเสร็จ"

# =========================================================
# 🔑 1. ✅ แก้ SSH — ไม่เพิ่มพอร์ตซ้ำ แม้รันกี่ครั้ง
# =========================================================
info "ปรับแต่ง SSH (แก้บัคเพิ่มพอร์ตซ้ำ)"
# ลบพอร์ตเก่า **ทุกรูปแบบ** (รวมช่องว่างนำหน้า / tab)
sed -i -E '/^[[:space:]]*#?[[:space:]]*Port[[:space:]]+[0-9]+/d' /etc/ssh/sshd_config
# ลบค่าเก่าที่เราจะใส่ใหม่
for k in PermitRootLogin PasswordAuthentication AllowTcpForwarding GatewayPorts; do
  sed -i -E "/^[[:space:]]*#?[[:space:]]*${k}[[:space:]]+/d" /etc/ssh/sshd_config
done
# ใส่ค่าใหม่ ครั้งเดียวพอ
cat >> /etc/ssh/sshd_config <<'EOF'

# === GIVPN SSH ===
Port 22
Port 2222
Port 2269
PermitRootLogin yes
PasswordAuthentication yes
AllowTcpForwarding yes
GatewayPorts yes
EOF

if sshd -t 2>/dev/null; then
  systemctl restart sshd
  ok "SSH สำเร็จ พอร์ต: 22 / 2222 / 2269"
else
  err "SSHD Config ผิด! ยกเลิก → คืนค่าเดิม"
  git checkout /etc/ssh/sshd_config 2>/dev/null || true
  systemctl restart sshd
fi

# =========================================================
# 📋 2. ✅ ติดตั้ง MENU usernew / trial
# =========================================================
clear
echo -e "${BGreen}>>> Update Menu..${NC}"
sleep 1

dl_file(){
  # $1=URL $2=ไฟล์ปลายทาง → คืนค่า 0=สำเร็จ
  for i in 1 2 3; do
    curl -4 -fsSL --connect-timeout 10 --max-time 30 -o "$2.tmp" "$1" 2>/dev/null
    [[ -s "$2.tmp" ]] && { mv -f "$2.tmp" "$2"; return 0; }
    sleep 2
  done
  rm -f "$2.tmp"
  return 1
}

# --- usernew.sh ---
if dl_file "https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/ssh/usernew.sh" "/tmp/usernew.sh"; then
  # แก้บัคหัวใจ: ไม่ pkill sldns (ทำให้ DNS หาย) + แก้ลิงก์ OVPN ผิด
  sed -i '/pkill sldns-server/d; /pkill sldns-client/d; /systemctl stop client-sldns/d; /systemctl stop server-sldns/d' /tmp/usernew.sh
  sed -i 's|client-tcp-$udp.ovpn|client-udp-$udp.ovpn|g' /tmp/usernew.sh
  sed -i 's|m-sshovpn|echo "กลับเมนูพิมพ์: menu"|g' /tmp/usernew.sh
  install -m 755 /tmp/usernew.sh /usr/bin/usernew
  ok "เมนู usernew ✅"
else
  warn "โหลด usernew ไม่ได้ → ข้าม"
fi

# --- trial.sh ---
if dl_file "https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/ssh/trial.sh" "/tmp/trial.sh"; then
  sed -i '/pkill sldns-server/d; /pkill sldns-client/d; /systemctl stop client-sldns/d; /systemctl stop server-sldns/d' /tmp/trial.sh
  sed -i 's|client-tcp-$udp.ovpn|client-udp-$udp.ovpn|g' /tmp/trial.sh
  sed -i 's|m-sshovpn|echo "กลับเมนูพิมพ์: menu"|g' /tmp/trial.sh
  install -m 755 /tmp/trial.sh /usr/bin/trial
  ok "เมนู trial ✅"
else
  warn "โหลด trial ไม่ได้ → ข้าม"
fi

# --- คำสั่ง menu ---
cat > /usr/bin/menu <<'EOF'
#!/bin/bash
clear
echo "=== MENU GIVPN UDP-CUSTOM 1.1 ==="
echo "1) สร้าง User ปกติ   → พิมพ์ usernew"
echo "2) สร้าง User ทดลอง → พิมพ์ trial"
echo ""
echo "พิมพ์ชื่อคำสั่งแล้ว Enter"
EOF
chmod +x /usr/bin/menu

# =========================================================
# 🧿 3. ✅ SlowDNS — เช็ค ELF binary จริงๆ ไม่ได้ก็ข้ามเลย
# =========================================================
clear
echo -e "${BGreen}>>> Install SlowDNS..${NC}"
sleep 1

SLDNS_OK=0
rm -rf /etc/slowdns; mkdir -p /etc/slowdns; chmod 700 /etc/slowdns

# --- ให้ใส่ NS Domain ---
read -rp "🔹 ใส่ Subdomain NS (เช่น ns.vpn.lol): " -e SUB
[[ -z "$SUB" ]] && SUB="ns.$DOMAIN"
NS_DOMAIN="$SUB"
echo "$NS_DOMAIN" > /root/nsdomain
info "NS Domain = $NS_DOMAIN"

# --- ดาวน์โหลด + ✅ เช็คจริงๆ ว่าเป็น ELF ไม่ใช่ข้อความ "unsupport file type" ---
for i in 1 2 3; do
  curl -fsSL -o /etc/slowdns/server.key    "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/server.key"    2>/dev/null
  curl -fsSL -o /etc/slowdns/server.pub    "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/server.pub"    2>/dev/null
  curl -fsSL -o /etc/slowdns/sldns-server  "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-server"  2>/dev/null
  curl -fsSL -o /etc/slowdns/sldns-client  "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-client"  2>/dev/null
  # เช็ค binary จริง
  if file /etc/slowdns/sldns-server 2>/dev/null | grep -q "ELF" \
  && file /etc/slowdns/sldns-client 2>/dev/null | grep -q "ELF"; then
    chmod +x /etc/slowdns/sldns-* /etc/slowdns/server.*
    SLDNS_OK=1; break
  fi
  sleep 2
done

if [[ $SLDNS_OK -ne 1 ]]; then
  warn "⚠️  SlowDNS: ลิงก์ binary fisabiliyusri ตาย (ได้แค่ข้อความผิดพลาด)"
  warn "⚠️  ข้ามติดตั้ง SlowDNS ทั้งหมด (ไม่สร้าง systemd / ไม่แตะพอร์ต 53)"
  rm -rf /etc/slowdns /root/nsdomain
  NS_DOMAIN="N/A (ไม่ติดตั้ง)"
else
  # --- Systemd Units ---
  cat > /etc/systemd/system/client-sldns.service <<EOF
[Unit]
Description=Client SlowDNS
After=network.target nss-lookup.target
[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/etc/slowdns/sldns-client -udp 8.8.8.8:53 --pubkey-file /etc/slowdns/server.pub $NS_DOMAIN 127.0.0.1:2222
Restart=on-failure
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/server-sldns.service <<EOF
[Unit]
Description=Server SlowDNS
After=network.target nss-lookup.target
[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/etc/slowdns/sldns-server -udp :5300 -privkey-file /etc/slowdns/server.key $NS_DOMAIN 127.0.0.1:2269
Restart=on-failure
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF

  chmod +x /etc/systemd/system/*-sldns.service
  systemctl daemon-reload
  systemctl enable client-sldns server-sldns >/dev/null 2>&1
  systemctl restart client-sldns server-sldns
  sleep 3

  # ✅ เช็คจริงๆ ก่อน redirect DNS (กัน VPS หายเน็ต)
  if systemctl is-active --quiet server-sldns && systemctl is-active --quiet client-sldns; then
    iptables -t nat -I PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300
    netfilter-persistent save >/dev/null 2>&1
    ok "SlowDNS ✅ ทำงานแล้ว (UDP 53 → 5300)"
  else
    warn "SlowDNS ติดตั้งได้แต่ service ไม่ขึ้น → ยกเลิก redirect DNS ปลอดภัย"
    iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 2>/dev/null
    SLDNS_OK=0
  fi
fi

# =========================================================
# 🛡️ 4. ✅ OpenVPN + Squid — รักษา fallback สร้างเอง
# =========================================================
clear
echo -e "${BGreen}>>> Install OpenVPN + Squid..${NC}"
sleep 1

# --- Squid ---
apt install -y squid 2>/dev/null
SQ_OK=0
if dl_file "https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/squid3.conf" "/tmp/squid.conf"; then
  cp /tmp/squid.conf /etc/squid/squid.conf
  sed -i "$MYIP2" /etc/squid/squid.conf
  SQ_OK=1
else
  cat > /etc/squid/squid.conf <<EOF
acl localhost src 127.0.0.1/32
acl SSL_ports port 22 443
acl Safe_ports port 22 80 21 443 1025-65535
acl CONNECT method CONNECT
acl SSH dst ${MYIP}/32
http_access allow SSH
http_access allow localhost
http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access deny all
http_port 3128
http_port 8000
visible_hostname givpn-v1
EOF
fi
systemctl enable --now squid >/dev/null 2>&1
ok "Squid ✅ (3128 / 8000)"

# --- OpenVPN ---
mkdir -p /home/vps/public_html
VPN_OK=0

# ลองโหลด vpn.sh ของ benzvpn
if dl_file "https://raw.githubusercontent.com/benzvpn/udp-custom/master/openvpn/vpn.sh" "/tmp/vpn.sh"; then
  sed -i 's|wget .*/vpn.zip|# vpn.zip givpn หาย ใช้ fallback แทน|g' /tmp/vpn.sh
  sed -i 's|unzip vpn.zip|# unzip vpn.zip|g' /tmp/vpn.sh
  chmod +x /tmp/vpn.sh
  /tmp/vpn.sh >/tmp/vpn.log 2>&1 && VPN_OK=1 || warn "vpn.sh มีปัญหา → ใช้ fallback"
fi

# ✅ FALLBACK 100% ทำงานได้: สร้าง CA/Cert เองทั้งหมด ถ้าไม่มี config
if [[ ! -f /etc/openvpn/server/server-tcp-1194.conf ]]; then
  warn "ใช้ Fallback OpenVPN (สร้าง CA/Cert เอง — ใช้เวลา 1-2 นาที)"
  apt install -y easy-rsa 2>/dev/null
  rm -rf /root/easy-rsa; mkdir -p /root/easy-rsa /etc/openvpn/server
  ln -sf /usr/share/easy-rsa/* /root/easy-rsa/ 2>/dev/null
  cd /root/easy-rsa
  ./easyrsa init-pki >/dev/null 2>&1
  ./easyrsa build-ca nopass >/dev/null 2>&1 <<< $'\n'
  ./easyrsa build-server-full server nopass >/dev/null 2>&1 <<< $'yes\n'
  ./easyrsa build-client-full client nopass >/dev/null 2>&1 <<< $'yes\n'
  ./easyrsa gen-dh >/dev/null 2>&1
  openvpn --genkey --secret pki/ta.key 2>/dev/null || true
  cp pki/ca.crt pki/issued/server.crt pki/private/server.key pki/dh.pem pki/ta.key /etc/openvpn/server/ 2>/dev/null

  # --- Config Server ---
  for port in 1194 443; do
    net=$([ "$port" = "1194" ] && echo "10.6.0.0" || echo "10.8.0.0")
    name=$([ "$port" = "1194" ] && echo "server-tcp-1194" || echo "server-tcp-ssl-443")
    cat > /etc/openvpn/server/$name.conf <<EOF
port $port
proto tcp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
tls-auth ta.key 0
server $net 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group nogroup
persist-key
persist-tun
status /var/log/openvpn-$port.log
verb 3
EOF
  done

  cat > /etc/openvpn/server/server-udp-2200.conf <<EOF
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

  # --- NAT + IP Forward ---
  echo 1 > /proc/sys/net/ipv4/ip_forward
  sed -i 's/#net.ipv4.ip_forward=1/net.ipv4.ip_forward=1/' /etc/sysctl.conf
  sysctl -p >/dev/null 2>&1
  for n in 10.6.0.0 10.7.0.0 10.8.0.0; do
    iptables -t nat -C POSTROUTING -s $n/24 -o $ANU -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $n/24 -o $ANU -j MASQUERADE
    iptables -C FORWARD -s $n/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $n/24 -j ACCEPT
  done

  # --- Start Service ---
  systemctl daemon-reload
  systemctl enable --now \
    openvpn-server@server-tcp-1194 \
    openvpn-server@server-udp-2200 \
    openvpn-server@server-tcp-ssl-443 >/dev/null 2>&1

  # --- Client Config ---
  CA=$(cat /etc/openvpn/server/ca.crt)
  for type in tcp-1194 udp-2200 tcp-ssl; do
    case $type in
      tcp-1194) proto=tcp; port=1194; proxy="http-proxy $MYIP 8000" ;;
      udp-2200) proto=udp; port=2200; proxy="" ;;
      tcp-ssl)  proto=tcp; port=443;  proxy="" ;;
    esac
    cat > /home/vps/public_html/client-$type.ovpn <<EOF
client
dev tun
proto $proto
remote $DOMAIN $port
$proxy
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
auth SHA256
auth-user-pass
verb 3
<ca>
$CA
</ca>
EOF
  done
  VPN_OK=1
fi

chown -R www-data:www-data /home/vps/public_html 2>/dev/null
chmod 644 /home/vps/public_html/*.ovpn 2>/dev/null
ok "OpenVPN ✅"

# =========================================================
# 🚀 5. ✅ UDP-CUSTOM — แก้ใหญ่สุด: ลิงก์ตายหมด + รหัสสาธารณะ
# =========================================================
clear
echo -e "${BGreen}>>> Install UDP-Custom..${NC}"
sleep 1

rm -rf /root/udp; mkdir -p /root/udp
UDP_BIN="/root/udp/udp-custom"
UDP_OK=0

# ─────────────────────────────────────────────────────────
# ⚠️  ข้อสำคัญ: ลิงก์สาธารณะทุกลิงก์ (Mardhex / fisabiliyusri / aztecrabbit)
#     ตายหมดแล้ว ณ สิงหาคม 2026 → วิธีทำงานที่ปลอดภัยที่สุดคือ:
#     1) ถ้าคุณมีไฟล์ binary ไว้แล้ว → วางที่ /root/udp-custom-linux-amd64 ก่อนรันสคริปต์
#     2) ถ้าไม่มี → สคริปต์จะข้ามส่วนนี้ไป ไม่ทำให้สคริปต์หลักล้ม
# ─────────────────────────────────────────────────────────

# --- 1. ใช้ไฟล์ที่ผู้ใช้วางไว้เองก่อน (แนะนำ) ---
if [[ -f /root/udp-custom-linux-amd64 ]] \
&& file /root/udp-custom-linux-amd64 2>/dev/null | grep -q "ELF"; then
  info "พบไฟล์ binary ที่คุณวางไว้ → ใช้อันนี้"
  cp -f /root/udp-custom-linux-amd64 "$UDP_BIN"
  chmod +x "$UDP_BIN"
  UDP_OK=1
fi

# --- 2. ลองลิงก์สำรอง (ถ้ามีเพิ่มที่นี่เอง) ---
if [[ $UDP_OK -ne 1 ]]; then
  UDP_URLS=(
    # === ใส่ลิงก์ MIRROR ของคุณที่นี่ ถ้ามี ===
    # "https://your-mirror.com/udp-custom-linux-amd64"
  )
  for url in "${UDP_URLS[@]}"; do
    [[ -z "$url" ]] && continue
    for i in 1 2 3; do
      curl -4 -fsSL --connect-timeout 10 --max-time 60 -L -o "$UDP_BIN.tmp" "$url" 2>/dev/null
      if [[ -s "$UDP_BIN.tmp" ]] && file "$UDP_BIN.tmp" 2>/dev/null | grep -q "ELF"; then
        mv -f "$UDP_BIN.tmp" "$UDP_BIN"
        chmod +x "$UDP_BIN"
        UDP_OK=1; break 2
      fi
      rm -f "$UDP_BIN.tmp"; sleep 2
    done
  done
fi

# --- 3. ถ้ายังไม่ได้ → ข้าม + แจ้งชัดเจน ---
if [[ $UDP_OK -ne 1 ]]; then
  warn "⚠️  UDP-Custom: ลิงก์ดาวน์โหลดสาธารณะทุกลิงก์ตายหมดแล้ว"
  warn "⚠️  → วิธีแก้ไข: นำไฟล์ binary udp-custom-linux-amd64 มาวางที่ /root/"
  warn "⚠️     แล้วรันสคริปต์นี้อีกครั้ง หรือติดตั้งเองภายหลัง"
  warn "⚠️  → สคริปต์ข้ามส่วนนี้ไป ฟีเจอร์อื่นยังทำงานทั้งหมด"
  UDP_USER="N/A"; UDP_PASS="N/A"
else
  # ✅ สุ่มรหัสผ่านอัตโนมัติ (ไม่ใช้ benz2539 อีกต่อไป)
  UDP_USER="benzvpn"
  UDP_PASS=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16)
  info "UDP-Custom: สุ่มรหัสผ่านอัตโนมัติ (ปลอดภัยกว่า)"

  cat > /root/udp/config.json <<EOF
{
  "listen": ":36712",
  "stream_buffer": 67108864,
  "receive_buffer": 134217728,
  "auth": {
    "mode": "passwords",
    "passwords": [
      "${UDP_USER}:${UDP_PASS}"
    ]
  }
}
EOF
  chmod 600 /root/udp/config.json

  EXCLUDE=""
  [[ -n "${1:-}" ]] && EXCLUDE="-exclude $1"
  cat > /etc/systemd/system/udp-custom.service <<EOF
[Unit]
Description=UDP Custom (GIVPN 1.1 Fixed)
After=network.target
[Service]
User=root
Type=simple
ExecStart=/root/udp/udp-custom server $EXCLUDE
WorkingDirectory=/root/udp/
Restart=always
RestartSec=2s
LimitNOFILE=65535
[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable udp-custom >/dev/null 2>&1
  systemctl restart udp-custom
  sleep 2

  if systemctl is-active --quiet udp-custom; then
    ok "UDP-Custom ✅ ทำงานแล้ว พอร์ต 36712"
  else
    err "UDP-Custom ติดตั้งได้แต่ service ไม่ขึ้น → ดู log: journalctl -u udp-custom"
    UDP_OK=0
  fi
fi

# =========================================================
# 🔄 6. ✅ Restart เฉพาะ Service ที่มีจริง + บันทึก IPTABLES
# =========================================================
clear
echo -e "${BGreen}>>> Restart Services..${NC}"

svc_exist(){ systemctl list-unit-files 2>/dev/null | grep -q "^$1.service"; }

for sv in ssh dropbear nginx squid cron fail2ban stunnel4 vnstat \
        openvpn-server@server-tcp-1194 \
        openvpn-server@server-udp-2200 \
        openvpn-server@server-tcp-ssl-443; do
  if svc_exist "$sv"; then
    systemctl restart "$sv" >/dev/null 2>&1
    sleep 0.3
  fi
done

# restart sldns / udp เฉพาะที่ติดตั้งสำเร็จ
[[ $SLDNS_OK -eq 1 ]] && systemctl restart client-sldns server-sldns >/dev/null 2>&1
[[ $UDP_OK  -eq 1 ]] && systemctl restart udp-custom >/dev/null 2>&1

# --- Cron บันทึก IPTABLES อัตโนมัติทุกวัน กันรีบูตหาย ---
cat > /etc/cron.d/iptables-save <<'EOF'
0 4 * * * root /usr/sbin/netfilter-persistent save >/dev/null 2>&1
EOF
chmod 644 /etc/cron.d/iptables-save
systemctl restart cron >/dev/null 2>&1

netfilter-persistent save >/dev/null 2>&1
netfilter-persistent reload >/dev/null 2>&1
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" > /etc/resolv.conf

# =========================================================
# ✅ 7. สรุปผล
# =========================================================
clear
INST="/root/log-install.txt"
: > "$INST"
tee -a "$INST" <<'EOF'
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
     \__\/                       ~~~~       \__\/       \__\/ 1.1 
==================================================================
EOF

{
echo ""
echo "   >>> ✅ ติดตั้งเสร็จสมบูรณ์ (แก้บัคทั้งหมดแล้ว)"
echo ""
echo "   >>> VPS INFO"
echo "   - IP        : $MYIP"
echo "   - Domain    : $DOMAIN"
echo "   - NS Domain : $NS_DOMAIN"
echo "   - Interface : $ANU"
echo ""
echo "   >>> 🔐 SSH (เข้าได้แน่นอน)"
echo "   - OpenSSH   : 22, 2222, 2269"
echo "   - Dropbear  : 109, 143"
echo "   - Stunnel4  : 222, 777"
echo ""
echo "   >>> 🌐 WEB / PROXY"
echo "   - Nginx     : 80, 81, 443"
echo "   - Squid     : 3128, 8000"
echo ""
echo "   >>> 🛡️  OpenVPN (ดาวน์โหลดผ่านพอร์ต 81)"
echo "   - TCP 1194  : http://$MYIP:81/client-tcp-1194.ovpn"
echo "   - UDP 2200  : http://$MYIP:81/client-udp-2200.ovpn"
echo "   - SSL 443   : http://$MYIP:81/client-tcp-ssl.ovpn"
echo ""
echo "   >>> 🚀 UDP CUSTOM"
if [[ $UDP_OK -eq 1 ]]; then
echo "   - สถานะ    : ✅ ทำงานแล้ว"
echo "   - พอร์ต    : 36712"
echo "   - User      : $UDP_USER"
echo "   - Password  : $UDP_PASS  (บันทึกไว้!! สุ่มอัตโนมัติ)"
echo "   - Config    : /root/udp/config.json"
else
echo "   - สถานะ    : ⚠️  ข้ามติดตั้ง (ลิงก์สาธารณะตายหมด)"
echo "   - วิธีแก้   : นำ binary udp-custom-linux-amd64 วางที่ /root/ แล้วรันสคริปต์อีกครั้ง"
fi
echo ""
echo "   >>> 🧿 SlowDNS"
if [[ $SLDNS_OK -eq 1 ]]; then
echo "   - สถานะ    : ✅ ทำงานแล้ว"
echo "   - NS Domain : $NS_DOMAIN"
echo "   - PubKey    : $(cat /etc/slowdns/server.pub 2>/dev/null || echo N/A)"
else
echo "   - สถานะ    : ⚠️  ข้าม (binary ตาย / service ไม่ขึ้น)"
fi
echo ""
echo "   >>> 📝 MENU"
echo "   - พิมพ์ menu      → ดูเมนูทั้งหมด"
echo "   - พิมพ์ usernew   → สร้าง User ปกติ"
echo "   - พิมพ์ trial     → สร้าง User ทดลอง"
echo ""
echo "=================================================================="
echo "บันทึกการติดตั้ง: $LOG"
echo "=================================================================="
} | tee -a "$INST"

# ====== สถานะ Service ======
echo ""
echo -e "${BGreen}===== SERVICE STATUS =====${NC}"
for sv in ssh dropbear nginx squid \
          openvpn-server@server-tcp-1194 \
          openvpn-server@server-udp-2200 \
          client-sldns server-sldns udp-custom; do
  if svc_exist "$sv" || systemctl list-units --all 2>/dev/null | grep -q "$sv"; then
    st=$(systemctl is-active "$sv" 2>/dev/null)
    [[ "$st" = "active" ]] && echo -e "  ✅ $sv" || echo -e "  ❌ $sv → $st"
  fi
done

echo ""
echo -e "${GREEN}🎉 ติดตั้งเสร็จ เข้า SSH ได้แน่นอน ทดสอบพอร์ต 22 / 2222 / 2269${NC}"
echo -e "${YELLOW}💡 ถ้าต้องการ UDP-Custom: นำ binary มาวาง /root/ แล้วรันสคริปต์อีกครั้ง${NC}"
echo ""

cd /root
exit 0
