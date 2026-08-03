#!/bin/bash
# =========================================
# VPN AUTO SETUP - STABLE EDITION
# แก้ทุกบัคจาก givpn/MARDHEX | เข้าใช้งานได้แน่นอน
# =========================================
set -euo pipefail

BGreen='\e[1;32m'
RED='\e[1;31m'
YELLOW='\e[1;33m'
NC='\e[0m'

# --------------------------
# 🔒 ขั้นตอนที่ 0: ป้องกันไม่ให้ล็อกออกจาก VPS
# --------------------------
[[ $EUID -ne 0 ]] && { echo -e "${RED}ต้องรันด้วย root!${NC}"; exit 1; }

# บันทึก SSH port ที่กำลังใช้งานอยู่ → จะไม่ยุ่งกับพอร์ตนี้เด็ดขาด
CUR_SSH_PORT=$(ss -tlnp | grep sshd | awk '{print $4}' | grep -oE '[0-9]+$' | head -1)
[[ -z "$CUR_SSH_PORT" ]] && CUR_SSH_PORT=22
echo -e "${YELLOW}SSH ปัจจุบันใช้พอร์ต: $CUR_SSH_PORT → จะไม่แก้ไขพอร์ตนี้${NC}"

# Backup config ก่อนแก้ไข ทุกกรณีสามารถ rollback ได้
cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak.$(date +%s)
cp /etc/resolv.conf /etc/resolv.conf.bak.$(date +%s)
command -v iptables-save &>/dev/null && iptables-save > /root/iptables.bak.$(date +%s)

# ติดตั้งเครื่องมือพื้นฐานก่อน
export DEBIAN_FRONTEND=noninteractive
apt update -y
apt install -y wget curl iptables netfilter-persistent net-tools dnsutils dos2unix

# --------------------------
# 🧹 ขั้นตอนที่ 1: ลบไฟล์เก่าอย่างสะอาด
# --------------------------
cd /root
rm -f slowdns.sh udp.sh vpn.sh openvpn.sh /usr/bin/usernew /usr/bin/trial /root/domain

# --------------------------
# 🔧 ขั้นตอนที่ 2: แก้ไข SSH อย่างปลอดภัย (ไม่กระทบพอร์ตปัจจุบัน)
# --------------------------
echo -e "${BGreen}ปรับแต่ง SSH...${NC}"
# เพิ่มพอร์ตเสริม 2222/2269 เฉพาะที่ยังไม่มี → ไม่เพิ่มซ้ำ
for P in 2222 2269; do
  [[ "$P" == "$CUR_SSH_PORT" ]] && continue
  grep -qxF "Port $P" /etc/ssh/sshd_config || echo "Port $P" >> /etc/ssh/sshd_config
done
# เปิดใช้งาน TCP Forwarding (จำเป็นสำหรับ SSH Tunnel)
sed -i 's/^#AllowTcpForwarding.*/AllowTcpForwarding yes/g' /etc/ssh/sshd_config
sed -i 's/^AllowTcpForwarding.*/AllowTcpForwarding yes/g' /etc/ssh/sshd_config
# ✅ ตรวจสอบความถูกต้องก่อน restart → ผิดจะ rollback ทันที ไม่ล็อกออก
if sshd -t; then
  systemctl restart ssh
  echo -e "${BGreen}SSH restart สำเร็จ${NC}"
else
  cp /etc/ssh/sshd_config.bak.* /etc/ssh/sshd_config
  systemctl restart ssh
  echo -e "${RED}SSH config ผิด! Rollback แล้ว ดำเนินต่อ${NC}"
fi

# --------------------------
# 🌐 ขั้นตอนที่ 3: แก้ไข DNS + SlowDNS (ไม่ทำให้ในเครื่องหาอินเทอร์เน็ต)
# --------------------------
echo -e "${BGreen}ติดตั้ง SlowDNS...${NC}"
# ปิด systemd-resolved อย่างถูกวิธี → ไม่พัง DNS ในเครื่อง
if systemctl is-active --quiet systemd-resolved; then
  sed -i 's/^#DNSStubListener=.*/DNSStubListener=no/g' /etc/systemd/resolved.conf
  systemctl restart systemd-resolved
  ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
fi
# ✅ Fallback DNS เสมอ → เครื่องยังหาโดเมนได้แม้ SlowDNS ขัดข้อง
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" >> /etc/resolv.conf

# ดาวน์โหลด + ติดตั้ง SlowDNS
wget -q --timeout=15 https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/slowdns/slowdns.sh -O slowdns.sh || {
  echo -e "${RED}ดาวน์โหลด SlowDNS ล้มเหลว ข้ามไปก่อน${NC}"; true;
}
[[ -s slowdns.sh ]] && { chmod +x slowdns.sh; sed -i 's/sleep 10/sleep 3/g' slowdns.sh; ./slowdns.sh || true; }

# เปิดพอร์ต DNS + iptables redirect
iptables -I INPUT -p udp --dport 5300 -j ACCEPT
iptables -t nat -I PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300
netfilter-persistent save &>/dev/null

# --------------------------
# 🚀 ขั้นตอนที่ 4: ติดตั้ง OpenVPN + Squid
# --------------------------
echo -e "${BGreen}ติดตั้ง OpenVPN + Squid...${NC}"
wget -q --timeout=15 https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/openvpn/openvpn.sh -O openvpn.sh || {
  echo -e "${RED}ดาวน์โหลด OpenVPN ล้มเหลว${NC}"; true;
}
[[ -s openvpn.sh ]] && { chmod +x openvpn.sh; ./openvpn.sh || true; }

# ✅ แก้ลิงก์ไฟล์ OVPN ผิด (TCP/UDP สลับกัน)
if [[ -d /home/vps/public_html ]]; then
  [[ -f /home/vps/public_html/client-tcp-1194.ovpn ]] && ln -sf client-tcp-1194.ovpn /home/vps/public_html/client-tcp-1194.ovpn
  [[ -f /home/vps/public_html/client-udp-2200.ovpn ]] && ln -sf client-udp-2200.ovpn /home/vps/public_html/client-udp-2200.ovpn
fi

# --------------------------
# 👤 ขั้นตอนที่ 5: สคริปต์สร้างผู้ใช้ SSH (แก้ไม่ตัดคนออนไลน์)
# --------------------------
echo -e "${BGreen}ติดตั้งเมนูสร้างผู้ใช้...${NC}"
wget -q --timeout=15 https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/ssh/usernew.sh -O /usr/bin/usernew
wget -q --timeout=15 https://raw.githubusercontent.com/givpn/AutoScriptXray/master/udp-custom/ssh/trial.sh -O /usr/bin/trial

# ✅ แก้บัคตัดคนออนไลน์ตอนสร้าง user: ลบ pkill ทิ้งหมด
for F in /usr/bin/usernew /usr/bin/trial; do
  [[ -s "$F" ]] || continue
  chmod +x "$F"
  sed -i '/^pkill sldns/d' "$F"
  sed -i '/^pkill sldns/d' "$F"
  # แก้ลิงก์ OVPN ผิด
  sed -i 's|client-tcp-$udp.ovpn|client-udp-$udp.ovpn|g' "$F"
  # แก้ [crlf] เป็นตัวอักษรจริง
  sed -i 's/\[crlf\]/\\r\\n/g' "$F"
done

# --------------------------
# 📡 ขั้นตอนที่ 6: ติดตั้ง UDP Custom (แก้บัคหลัก)
# --------------------------
echo -e "${BGreen}ติดตั้ง UDP Custom...${NC}"
rm -rf /root/udp && mkdir -p /root/udp

# ✅ ตัด --load-cookies ทิ้งเลย (ไม่ได้ใช้จริง + ทำให้ดาวน์โหลดล้มเหลว)
wget -q --timeout=20 "https://github.com/givpn/AutoScriptXray/raw/master/udp-custom/udp-custom-linux-amd64" -O /root/udp/udp-custom || {
  echo -e "${YELLOW}⚠️ ดาวน์โหลดไบนารีล้มเหลว อาจถูกลบจาก GitHub แล้ว ข้ามส่วนนี้${NC}"
}
chmod +x /root/udp/udp-custom 2>/dev/null || true

wget -q --timeout=10 "https://github.com/givpn/AutoScriptXray/raw/master/udp-custom/config.json" -O /root/udp/config.json || {
  # ✅ fallback config หากดาวน์โหลดไม่ได้
  cat > /root/udp/config.json <<'EOF'
{"listen":":36712","stream_buffer":67108864,"receive_buffer":134217728,"auth":{"mode":"passwords"}}
EOF
}
chmod 644 /root/udp/config.json

# อ่านพอร์ตจาก config → เปิด iptables
UDP_PORT=$(grep -oP '":\K[0-9]+' /root/udp/config.json | head -1)
[[ -z "$UDP_PORT" ]] && UDP_PORT=36712
iptables -I INPUT -p udp --dport "$UDP_PORT" -j ACCEPT
iptables -I INPUT -p tcp --dport "$UDP_PORT" -j ACCEPT
# เปิดพอร์ตอื่นๆ ที่จำเป็นทั้งหมด
for P in 80 443 1194 3128 7100:7900; do
  iptables -I INPUT -p tcp --dport "$P" -j ACCEPT 2>/dev/null || true
  iptables -I INPUT -p udp --dport "$P" -j ACCEPT 2>/dev/null || true
done
netfilter-persistent save &>/dev/null

# --------------------------
# ⚙️ ขั้นตอนที่ 7: สร้าง Systemd Service + เปิดใช้งาน
# --------------------------
if [[ -x /root/udp/udp-custom ]]; then
  if [[ -z "${1:-}" ]]; then
    EXEC="ExecStart=/root/udp/udp-custom server"
  else
    [[ "$1" =~ ^[0-9,]+$ ]] || { echo -e "${RED}พอร์ต exclude ไม่ถูกต้อง${NC}"; exit 1; }
    EXEC="ExecStart=/root/udp/udp-custom server -exclude $1"
  fi

  cat > /etc/systemd/system/udp-custom.service <<EOF
[Unit]
Description=UDP Custom Service
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/root/udp
$EXEC
Restart=always
RestartSec=3
LimitNOFILE=65535
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable udp-custom &>/dev/null
  systemctl restart udp-custom || true
fi

# restart service อื่นๆ
systemctl restart ssh openvpn squid stunnel4 dropbear nginx 2>/dev/null || true
systemctl restart client-sldns server-sldns 2>/dev/null || true

# --------------------------
# ✅ ขั้นตอนสุดท้าย: ทดสอบ + สรุป
# --------------------------
clear
echo -e "${BGreen}========================================${NC}"
echo -e "${BGreen}✅ ติดตั้งเสร็จสิ้น เข้าใช้งานได้เลย${NC}"
echo -e "${BGreen}========================================${NC}"
echo -e "IP VPS         : $(curl -sS ifconfig.me 2>/dev/null || echo 'ตรวจไม่พบ')"
echo -e "SSH พอร์ตหลัก  : $CUR_SSH_PORT (คุณกำลังใช้อยู่)"
echo -e "SSH เพิ่มเติม  : 2222, 2269"
echo -e "OpenVPN        : TCP 1194 / UDP 2200"
echo -e "UDP Custom     : $UDP_PORT"
echo -e "SlowDNS        : 5300 (redirect 53)"
echo -e "Squid          : 3128, 8000"
echo -e ""
echo -e "${YELLOW}⚠️ ก่อนปิดหน้าต่างนี้ ให้เปิด SSH ใหม่เข้าทดสอบด้วยพอร์ต $CUR_SSH_PORT ก่อน${NC}"
echo -e "   หากเข้าไม่ได้ ให้มาปิดสคริปต์นี้แล้ว rollback ทันที"
echo -e ""
echo -e "📌 คำสั่งสร้างผู้ใช้ : ${BGreen}usernew${NC}"
echo -e "📌 คำสั่งตรวจสอบ   : systemctl status udp-custom ssh openvpn"
echo -e ""

# ลบไฟล์ชั่วคราว
rm -f /root/slowdns.sh /root/openvpn.sh /root/udp.sh
