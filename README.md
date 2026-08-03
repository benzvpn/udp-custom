# install udp-custom + slowdns + OpenVPN
- (NOTE) Slowdns limit speed
- Upload : 200 Mbps
- Download : 200 Mbps
- ฉบับแก้ไข
```
apt update && apt install wget -y && wget -qO- -O udp.sh "https://raw.githubusercontent.com/benzvpn/udp-custom/master/udp.sh" && chmod +x udp.sh && ./udp.sh
```
- NS Pointing
![Service Status](https://raw.githubusercontent.com/benzvpn/udp-custom/master/slowdns/nspointing.png)


