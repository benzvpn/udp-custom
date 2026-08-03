#!/bin/bash
# ==============================================
# ✅ SlowDNS + SSH SAFE EDITION
# แก้ไขจาก givpn script: SSH ไม่ตาย, DNS ไม่พัง
# ใช้เมื่อ: จะติดตั้งใหม่ หรือใช้งาน slowdns จริงๆ
# ==============================================
clear
BGreen='\e[1;32m'
BYellow='\e[1;33m'
BRed='\e[1;31m'
BBlue='\e[1;34m'
NC='\e[0m'

echo -e "${BBlue}======================================${NC}"
echo -e "${BGreen} ✅ SlowDNS Safe Installer${NC}"
echo -e "${BBlue}======================================${NC}"
echo ""

# ===== 0. ล้าง rules เก่าทิ้งหมดก่อน =====
echo -e "${BBlue}[1/9] ล้าง iptables เก่า...${NC}"
iptables -F
iptables -X
iptables -t nat -F
iptables -t nat -X
iptables -t mangle -F
iptables -t mangle -X
iptables -P INPUT ACCEPT
iptables -P FORWARD ACCEPT
iptables -P OUTPUT ACCEPT
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 1. เปิดพอร์ตสำคัญก่อนทุกอย่าง =====
echo -e "${BBlue}[2/9] เปิดพอร์ตสำคัญใน iptables...${NC}"
iptables -I INPUT -p tcp --dport 22 -j ACCEPT
iptables -I INPUT -p tcp --dport 2222 -j ACCEPT
iptables -I INPUT -p tcp --dport 2269 -j ACCEPT
iptables -I INPUT -p udp --dport 5300 -j ACCEPT
iptables -I INPUT -p udp --dport 53 -j ACCEPT
# ✅ สำคัญที่สุด: Redirect DNS เฉพาะจากภายนอก ยกเว้น localhost
iptables -t nat -I PREROUTING ! -s 127.0.0.0/8 ! -d 127.0.0.0/8 -p udp --dport 53 -j REDIRECT --to-ports 5300
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 2. ตั้งค่า SSH ให้ปลอดภัย =====
echo -e "${BBlue}[3/9] ตั้งค่า SSH (รับประกันไม่ตาย)...${NC}"
sed -i '/^Port /d' /etc/ssh/sshd_config
sed -i '/^#Port /d' /etc/ssh/sshd_config
{
echo "Port 22"
echo "Port 2222"
echo "Port 2269"
} >> /etc/ssh/sshd_config

sed -i '/^UseDNS/d' /etc/ssh/sshd_config
sed -i '/^GSSAPIAuthentication/d' /etc/ssh/sshd_config
sed -i '/^AllowTcpForwarding/d' /etc/ssh/sshd_config
sed -i '/^PermitRootLogin/d' /etc/ssh/sshd_config
{
echo "UseDNS no"
echo "GSSAPIAuthentication no"
echo "AllowTcpForwarding yes"
echo "PermitRootLogin yes"
} >> /etc/ssh/sshd_config

# ตรวจสอบ SSH config ไม่ผิด ก่อนรีสตาร์ท
if sshd -t 2>/dev/null; then
  systemctl restart sshd 2>/dev/null || service ssh restart
  echo -e "${BGreen} ✅ SSH config OK รีสตาร์ทสำเร็จ${NC}"
else
  echo -e "${BRed} ❌ SSH config มีปัญหา หยุดการติดตั้งก่อนที่ SSH จะตาย${NC}"
  exit 1
fi

# ===== 3. รับค่าชื่อโดเมน =====
echo ""
read -rp "🔗 Masukkan Subdomain Yang Dipakai Host: " -e sub
if [ -z "$sub" ]; then
  echo -e "${BRed} ❌ ไม่ได้กรอกโดเมน ยกเลิกการติดตั้ง${NC}"
  exit 1
fi
SUB_DOMAIN=${sub}
NS_DOMAIN=ns-${SUB_DOMAIN}
echo $NS_DOMAIN > /root/nsdomain
nameserver=$(cat /root/nsdomain)
domen=$(cat /etc/xray/domain 2>/dev/null || echo $SUB_DOMAIN)
echo -e "${BGreen} ✅ โดเมน: $NS_DOMAIN → $domen${NC}"

# ===== 4. ติดตั้งแพ็กเกจ =====
echo -e "${BBlue}[4/9] ติดตั้งแพ็กเกจที่จำเป็น...${NC}"
apt update -y > /dev/null 2>&1
apt install -y python3 python3-dnslib net-tools ncurses-utils dnsutils git curl wget screen cron iptables sudo gnutls-bin dos2unix debconf-utils > /dev/null 2>&1
service cron reload > /dev/null 2>&1 && service cron restart > /dev/null 2>&1
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 5. ดาวน์โหลดไฟล์ SlowDNS =====
echo -e "${BBlue}[5/9] ดาวน์โหลดไฟล์ SlowDNS...${NC}"
rm -rf /etc/slowdns
mkdir -m 777 /etc/slowdns
wget -q -O /etc/slowdns/server.key "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/server.key"
wget -q -O /etc/slowdns/server.pub "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/server.pub"
wget -q -O /etc/slowdns/sldns-server "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-server"
wget -q -O /etc/slowdns/sldns-client "https://raw.githubusercontent.com/fisabiliyusri/SLDNS/main/slowdns/sldns-client"
chmod +x /etc/slowdns/*
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 6. สร้าง Systemd Service =====
echo -e "${BBlue}[6/9] สร้างบริการ Systemd...${NC}"
cat > /etc/systemd/system/client-sldns.service << END
[Unit]
Description=Client SlowDNS SAFE
After=network.target nss-lookup.target
[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/etc/slowdns/sldns-client -udp 8.8.8.8:53 --pubkey-file /etc/slowdns/server.pub $nameserver 127.0.0.1:2222
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
END

cat > /etc/systemd/system/server-sldns.service << END
[Unit]
Description=Server SlowDNS SAFE
After=network.target nss-lookup.target
[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/etc/slowdns/sldns-server -udp :5300 -privkey-file /etc/slowdns/server.key $nameserver 127.0.0.1:2269
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
END

chmod +x /etc/systemd/system/*-sldns.service
pkill -9 sldns-server sldns-client 2>/dev/null
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 7. เปิดใช้งานบริการ SlowDNS =====
echo -e "${BBlue}[7/9] เปิดใช้งาน SlowDNS...${NC}"
systemctl daemon-reload
systemctl enable server-sldns client-sldns > /dev/null 2>&1
systemctl restart server-sldns
systemctl restart client-sldns
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 8. บันทึก iptables (ไว้บรรทัดสุดท้าย) =====
echo -e "${BBlue}[8/9] บันทึก iptables...${NC}"
netfilter-persistent save > /dev/null 2>&1
netfilter-persistent reload > /dev/null 2>&1
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== 9. ตั้งค่า DNS ภายในเครื่อง =====
echo -e "${BBlue}[9/9] ตั้งค่า DNS ภายในเครื่อง...${NC}"
chattr -i /etc/resolv.conf 2>/dev/null
echo "nameserver 8.8.8.8" > /etc/resolv.conf
echo "nameserver 1.1.1.1" >> /etc/resolv.conf
echo -e "${BGreen} ✅ เสร็จสิ้น${NC}"

# ===== สรุปผล =====
clear
echo ""
echo -e "${BGreen}==============================================${NC}"
echo -e "${BGreen} ✅ ติดตั้งสำเร็จ ปลอดภัย SSH ไม่ตายอีกต่อไป${NC}"
echo -e "${BGreen}==============================================${NC}"
echo ""
echo -e "${BBlue}🌐 NS Domain   :${NC} $NS_DOMAIN"
echo -e "${BBlue}🎯 Pointing    :${NC} NS $NS_DOMAIN → $domen"
echo -e "${BBlue}🔑 SSH Ports   :${NC} 22 (หลัก), 2222, 2269 (สำรอง)"
echo -e "${BBlue}🟢 SSH Status  :${NC} $(systemctl is-active sshd 2>/dev/null)"
echo -e "${BBlue}🟢 Server DNS  :${NC} $(systemctl is-active server-sldns 2>/dev/null)"
echo -e "${BBlue}🟢 Client DNS  :${NC} $(systemctl is-active client-sldns 2>/dev/null)"
echo ""
echo -e "${BYellow}⚠️  ข้อควรจำสำคัญมาก:${NC}"
echo -e "   ❌ อย่าปิด Session SSH นี้เลย!"
echo -e "   ✅ เปิดอีกหน้าต่าง ทดสอบเชื่อมต่อ SSH ใหม่"
echo -e "   📌 ทดสอบ: ssh -p 22 root@IP-VPS-ของคุณ"
echo -e "   📌 ทดสอบ: ssh -p 2222 root@IP-VPS-ของคุณ"
echo ""
