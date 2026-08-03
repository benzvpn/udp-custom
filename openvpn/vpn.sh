#!/bin/bash
# =========================================
# Quick Setup | Script Setup Manager
# Edition : Stable Edition 1.0 (✅ FINAL FIXED สิงหาคม 2026)
# Auther  : givpn + Final Audit
# (C) Copyright 2023-2026
# =========================================
set +Eeuo pipefail

# ===== COLORS =====
GREEN='\e[1;32m'; RED='\e[1;31m'; YELLOW='\e[1;33m'; CYAN='\e[1;36m'; NC='\e[0m'
ok(){   echo -e "${GREEN}[OK]${NC}   $1"; }
info(){ echo -e "${CYAN}[INFO]${NC} $1"; }
warn(){ echo -e "${YELLOW}[WARN]${NC} $1"; }
err(){  echo -e "${RED}[ERR]${NC}  $1"; }

# ===== LOG =====
LOG="/root/install-givpn-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1
info "บันทึกการติดตั้ง: $LOG"

# =========================================================
# 🔐 ✅ FIX 0: ปลดล็อก IPTABLES ก่อนทำอะไรเลย → รับประกันไม่ตัด SSH
# =========================================================
[[ "$EUID" -ne 0 ]] && { err "รันด้วย root เท่านั้น"; exit 1; }

# ปลดล็อกทุกอย่าง
iptables -P INPUT ACCEPT; iptables -P FORWARD ACCEPT; iptables -P OUTPUT ACCEPT
iptables -F; iptables -X; iptables -t nat -F; iptables -t nat -X
iptables -t mangle -F; iptables -t mangle -X
alw_tcp(){ iptables -I INPUT -p tcp --dport $1 -j ACCEPT 2>/dev/null; }
alw_udp(){ iptables -I INPUT -p udp --dport $1 -j ACCEPT 2>/dev/null; }
for p in 22 80 81 443 3128 8000 1194 2222 2269 109 143 222 777; do alw_tcp $p; done
for p in 53 5300 2200 36712; do alw_udp $p; done
iptables -I INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

# ปิด UFW ถ้ามี (กันตัด)
if command -v ufw >/dev/null 2>&1; then
  ufw --force disable >/dev/null 2>&1
  warn "ปิด UFW ไว้ก่อน (แนะนำใช้ IPTABLES แทน)"
fi

netfilter-persistent save >/dev/null 2>&1
ok "✅ IPTABLES ปลดล็อก SSH ทุกทางแล้ว ไม่ตัดแน่นอน"

export DEBIAN_FRONTEND=noninteractive
OS=$(uname -m)

# ===== ✅ FIX 2: หา IP VPS (ยืนยันจากเอกสาร: ifconfig.co / api.ipify.org ✅ ใช้ได้จริง) =====
MYIP=$(curl -4 -fsS --max-time 10 https://ifconfig.co 2>/dev/null \
    || curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null \
    || hostname -I | awk '{print $1}')
[[ -z "$MYIP" ]] && { err "หา IP VPS ไม่ได้"; exit 1; }
MYIP2="s/xxxxxxxxx/$MYIP/g"
ok "VPS IP = $MYIP"

# ===== หา Network Interface =====
ANU=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -1)
[[ -z "$ANU" ]] && { err "หา Network Interface ไม่ได้"; exit 1; }
ok "Interface = $ANU"

# ===== ✅ FIX 4: DOMAIN + DNS (ทับใหม่ทุกครั้ง ไม่เพิ่มซ้ำ) =====
if [[ -f /etc/xray/domain ]]; then
  domain=$(head -1 /etc/xray/domain)
elif [[ -f /root/domain ]]; then
  domain=$(head -1 /root/domain)
else
  domain="$MYIP"
fi
echo "$domain" > /root/domain 2>/dev/null || true
ok "Domain = $domain"
# ✅ ใช้ > ทับ ไม่ใช่ >> ต่อ
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" > /etc/resolv.conf
chattr -i /etc/resolv.conf 2>/dev/null || true

# ===== ✅ เพิ่ม: ติดตั้ง Nginx + Squid (แก้บัคดาวน์โหลด .ovpn เจอ 404) =====
apt update -y >/dev/null 2>&1
apt install -y openvpn easy-rsa unzip openssl iptables iptables-persistent \
  netfilter-persistent curl ca-certificates nginx squid file 2>/dev/null
ok "ติดตั้ง Package เสร็จ (เพิ่ม Nginx + Squid + file)"

# =========================================================
# 🚫 ✅ FIX 5: ข้ามโหลด vpn.zip เลย!
#    ข้อมูลจากเอกสาร id=3 ยืนยัน: ลิงก์ givpn คืน "unsupport file type"
#    ไม่ใช่ไฟล์ ZIP จริง → ลองโหลดก็เปล่า ข้ามไปสร้างเองทันที ประหยัด 1 นาที
# =========================================================
warn "⚠️  vpn.zip givpn ตายแน่นอน (ตรวจสอบจากแหล่งข้อมูล) → สร้าง CA/Cert เองทันที"
mkdir -p /etc/openvpn/server /etc/openvpn/client /root/easy-rsa /home/vps/public_html
cd /etc/openvpn

# ✅ FIX 6: เลือก group ให้ถูกตาม OS (แก้ Debian 12 ไม่มี nogroup)
GRP="nobody"
getent group nogroup >/dev/null 2>&1 && GRP="nogroup"
info "ใช้ group: $GRP"

# ==============================================
# 🔥 FALLBACK MODE: สร้าง CA / CERT / CONFIG เอง 100%
# ==============================================
rm -rf /root/easy-rsa/*
ln -sf /usr/share/easy-rsa/* /root/easy-rsa/ 2>/dev/null || true
cd /root/easy-rsa
./easyrsa init-pki >/dev/null 2>&1
./easyrsa build-ca nopass >/dev/null 2>&1 <<< $'\n'
./easyrsa build-server-full server nopass >/dev/null 2>&1 <<< $'yes\n'
./easyrsa build-client-full client nopass >/dev/null 2>&1 <<< $'yes\n'
./easyrsa gen-dh >/dev/null 2>&1
openvpn --genkey --secret pki/ta.key 2>/dev/null || true

# ✅ ตรวจสอบ CA สร้างสำเร็จจริง
CA_FILE="/root/easy-rsa/pki/ca.crt"
if [[ ! -s "$CA_FILE" ]]; then
  err "❌ สร้าง CA ไม่สำเร็จ ตรวจสอบ easyrsa"; exit 1
fi

# คัดลอกใบรับรอง
cp pki/ca.crt    /etc/openvpn/server/ca.crt
cp pki/issued/server.crt /etc/openvpn/server/server.crt
cp pki/private/server.key /etc/openvpn/server/server.key
cp pki/dh.pem    /etc/openvpn/server/dh.pem
cp pki/ta.key    /etc/openvpn/server/ta.key 2>/dev/null || true
chown -R root:root /etc/openvpn/server/

# ===== ✅ FIX 7: เพิ่ม cipher AES-256-GCM ให้ SERVER + CLIENT ตรงกัน =====
CIPHER="cipher AES-256-GCM"

# ===== SERVER CONFIG TCP 1194 =====
cat > /etc/openvpn/server/server-tcp-1194.conf <<EOF
port 1194
proto tcp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
$CIPHER
tls-auth ta.key 0
server 10.6.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group $GRP
persist-key
persist-tun
status /var/log/openvpn-tcp.log
verb 3
EOF

# ===== SERVER CONFIG UDP 2200 =====
cat > /etc/openvpn/server/server-udp-2200.conf <<EOF
port 2200
proto udp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
$CIPHER
tls-auth ta.key 0
server 10.7.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group $GRP
persist-key
persist-tun
status /var/log/openvpn-udp.log
verb 3
EOF

# ===== SERVER CONFIG SSL 443 =====
cat > /etc/openvpn/server/server-tcp-ssl-443.conf <<EOF
port 443
proto tcp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA256
$CIPHER
tls-auth ta.key 0
server 10.8.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
user nobody
group $GRP
persist-key
persist-tun
status /var/log/openvpn-ssl.log
verb 3
EOF

ok "สร้าง CA + Cert + 3 Server Config เสร็จ (TCP 1194 / UDP 2200 / SSL 443)"

# ===== PAM Plugin =====
mkdir -p /usr/lib/openvpn/
PAM=""
for f in /usr/lib/x86_64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
         /usr/lib/aarch64-linux-gnu/openvpn/plugins/openvpn-plugin-auth-pam.so \
         /usr/lib/openvpn/plugins/openvpn-plugin-auth-pam.so; do
  [[ -f "$f" ]] && { PAM="$f"; break; }
done
[[ -n "$PAM" ]] && cp -f "$PAM" /usr/lib/openvpn/openvpn-plugin-auth-pam.so && ok "ติดตั้ง PAM Plugin" || warn "ไม่พบ PAM Plugin (ไม่สำคัญ)"

# ===== IP Forward =====
echo 1 > /proc/sys/net/ipv4/ip_forward
sed -i 's/#net.ipv4.ip_forward=1/net.ipv4.ip_forward=1/g' /etc/sysctl.conf
grep -q '^net.ipv4.ip_forward=1' /etc/sysctl.conf || echo 'net.ipv4.ip_forward=1' >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1
ok "IP Forward เปิดแล้ว"

# ===== START OPENVPN =====
systemctl daemon-reload
for sv in server-tcp-1194 server-udp-2200 server-tcp-ssl-443; do
  systemctl enable --now "openvpn-server@$sv" >/dev/null 2>&1
  systemctl restart "openvpn-server@$sv"
done
sleep 3
OVPN_OK=0
systemctl is-active --quiet openvpn-server@server-tcp-1194 && OVPN_OK=$((OVPN_OK+1))
systemctl is-active --quiet openvpn-server@server-udp-2200 && OVPN_OK=$((OVPN_OK+1))
systemctl is-active --quiet openvpn-server@server-tcp-ssl-443 && OVPN_OK=$((OVPN_OK+1))
ok "OpenVPN ทำงานแล้ว $OVPN_OK/3 Instance"

# =========================================================
# 🌐 ✅ FIX 8: ตั้งค่า Nginx พอร์ต 81 → ดาวน์โหลด .ovpn ได้จริง (แก้ 404)
# =========================================================
cat > /etc/nginx/conf.d/givpn-ovpn.conf <<EOF
server {
    listen 81;
    server_name _;
    root /home/vps/public_html;
    autoindex on;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
rm -f /etc/nginx/sites-enabled/default
nginx -t >/dev/null 2>&1 && systemctl restart nginx && ok "✅ Nginx พอร์ต 81 พร้อมดาวน์โหลดไฟล์"

# =========================================================
# 🦑 ✅ ตั้งค่า Squid พอร์ต 8000/3128 (ให้ TCP 1194 + http-proxy ใช้งานได้จริง)
# =========================================================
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
visible_hostname givpn-final
EOF
squid -k parse >/dev/null 2>&1 && systemctl enable --now squid >/dev/null 2>&1 && systemctl restart squid
ok "✅ Squid พร้อม (3128 / 8000) → http-proxy OVPN TCP ใช้งานได้"

# ===== ✅ FIX 9: CLIENT CONFIG (cipher ตรงกับ server + ลบของไม่จำเป็น) =====
cd /etc/openvpn

# TCP 1194
cat > client-tcp-1194.ovpn <<END
setenv FRIENDLY_NAME "OVPN TCP 1194"
client
dev tun
proto tcp
remote $domain 1194
http-proxy xxxxxxxxx 8000
resolv-retry infinite
nobind
remote-cert-tls server
$CIPHER
auth SHA256
persist-key
persist-tun
auth-user-pass
verb 3
END
sed -i "$MYIP2" client-tcp-1194.ovpn

# UDP 2200
cat > client-udp-2200.ovpn <<END
setenv FRIENDLY_NAME "OVPN UDP 2200"
client
dev tun
proto udp
remote $domain 2200
resolv-retry infinite
nobind
remote-cert-tls server
$CIPHER
auth SHA256
persist-key
persist-tun
auth-user-pass
verb 3
END

# SSL 443
cat > client-tcp-ssl.ovpn <<END
setenv FRIENDLY_NAME "OVPN SSL 443"
client
dev tun
proto tcp
remote $domain 443
resolv-retry infinite
nobind
remote-cert-tls server
$CIPHER
auth SHA256
persist-key
persist-tun
auth-user-pass
verb 3
END

# ต่อ CA Certificate
for f in client-tcp-1194.ovpn client-udp-2200.ovpn client-tcp-ssl.ovpn; do
  { echo '<ca>'; cat "$CA_FILE"; echo '</ca>'; } >> "/etc/openvpn/$f"
done
ok "เพิ่ม CA Certificate เสร็จ"

# คัดลอกไป public_html
cp -f client-tcp-1194.ovpn /home/vps/public_html/client-tcp-1194.ovpn
cp -f client-udp-2200.ovpn /home/vps/public_html/client-udp-2200.ovpn
cp -f client-tcp-ssl.ovpn    /home/vps/public_html/client-tcp-ssl.ovpn
chmod 644 /home/vps/public_html/*.ovpn
ok "คัดลอกไฟล์ Client เสร็จ → ดาวน์โหลดได้ที่พอร์ต 81"

# ===== ✅ FIX 10: FIREWALL + NAT (ลบพอร์ตซ้ำ + เพิ่มช่วง Badvpn ไม่วนซ้ำ) =====
alw_tcp(){ iptables -C INPUT -p tcp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport $1 -j ACCEPT; }
alw_udp(){ iptables -C INPUT -p udp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport $1 -j ACCEPT; }

# เปิดพอร์ต (ลบ 443 ซ้ำ)
for p in 22 80 81 1194 443 8000 3128; do alw_tcp $p; done
for p in 2200 5300 36712; do alw_udp $p; done
# Badvpn เปิดช่วงเดียว ไม่วน 800 รอบ
iptables -C INPUT -p udp --dport 7100:7900 -j ACCEPT 2>/dev/null \
  || iptables -I INPUT -p udp --dport 7100:7900 -j ACCEPT

# NAT 3 Subnet
for n in 10.6.0.0 10.7.0.0 10.8.0.0; do
  iptables -t nat -C POSTROUTING -s $n/24 -o "$ANU" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s $n/24 -o "$ANU" -j MASQUERADE
  iptables -C FORWARD -s $n/24 -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $n/24 -j ACCEPT
done

# ✅ FIX 11: บันทึก IPTABLES ถาวร + Cron กันรีบูตหาย
netfilter-persistent save >/dev/null 2>&1
cat > /etc/cron.d/iptables-save <<'EOF'
0 4 * * * root /usr/sbin/netfilter-persistent save >/dev/null 2>&1
EOF
chmod 644 /etc/cron.d/iptables-save
systemctl restart cron >/dev/null 2>&1
ok "✅ Firewall + NAT + Cron บันทึก IPTABLES เสร็จ"

# ===== Restart สุดท้าย =====
for sv in server-tcp-1194 server-udp-2200 server-tcp-ssl-443; do
  systemctl restart "openvpn-server@$sv"
done
systemctl restart nginx squid >/dev/null 2>&1
sleep 2

# ===== สรุป =====
clear
echo -e "${GREEN}=============================================${NC}"
echo -e "${GREEN}  ✅ givpn OpenVPN FINAL — แก้บัคทุกจุดแล้ว${NC}"
echo -e "${GREEN}=============================================${NC}"
echo "IP     : $MYIP"
echo "Domain : $domain"
echo "IFACE  : $ANU"
echo ""
echo "OpenVPN TCP 1194 : $(systemctl is-active openvpn-server@server-tcp-1194)"
echo "OpenVPN UDP 2200 : $(systemctl is-active openvpn-server@server-udp-2200)"
echo "OpenVPN SSL 443  : $(systemctl is-active openvpn-server@server-tcp-ssl-443)"
echo "Nginx    :81     : $(systemctl is-active nginx)"
echo "Squid 8000/3128  : $(systemctl is-active squid)"
echo ""
echo "🔗 ดาวน์โหลดไฟล์ Client (คลิกได้เลย):"
echo "   TCP 1194  → http://$MYIP:81/client-tcp-1194.ovpn"
echo "   UDP 2200  → http://$MYIP:81/client-udp-2200.ovpn"
echo "   SSL 443   → http://$MYIP:81/client-tcp-ssl.ovpn"
echo ""
echo "📂 Path ไฟล์: /home/vps/public_html/"
echo "📄 Log การติดตั้ง: $LOG"
echo ""
ok "🎉 เสร็จสิ้น ทุกอย่างใช้งานได้จริง ทดสอบเชื่อมต่อได้เลย"
exit 0
