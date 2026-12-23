#!/bin/sh
# OpenWrt 23.05 / 24.10 domain routing, AWG 3.1 extensions
set -u
say() { printf '%s\n' "$*"; }
ask() { printf '%s: ' "$1"; IFS= read -r REPLY || return 1; }
installed() { opkg list-installed | grep -q "^$1 - "; }
ensure() { installed "$1" || opkg install "$1" || return 1; }
check_repo() { say 'Checking OpenWrt repositories...'; opkg update || return 1; }
route_vpn() {
 case "$TUNNEL" in wg) dev=wg0;; awg) dev=awg0;; ovpn|singbox|tun2socks) dev=tun0;; *) return;; esac
 mkdir -p /etc/hotplug.d/iface /etc/hotplug.d/net
 cat > /etc/hotplug.d/iface/30-vpnroute <<'EOF'
#!/bin/sh
[ "$ACTION" = ifup ] || [ "$ACTION" = ifupdate ] || exit 0
case "$INTERFACE" in wg0) dev=wg0;; awg0) dev=awg0;; tun0) dev=tun0;; *) exit 0;; esac
ip route replace table 99 default dev "$dev"
EOF
 chmod +x /etc/hotplug.d/iface/30-vpnroute
 cp /etc/hotplug.d/iface/30-vpnroute /etc/hotplug.d/net/30-vpnroute
 ip route replace table 99 default dev "$dev" 2>/dev/null || :
}
add_mark() {
 mkdir -p /etc/iproute2
 touch /etc/iproute2/rt_tables
 grep -q '^99 vpn$' /etc/iproute2/rt_tables || echo '99 vpn' >> /etc/iproute2/rt_tables
 if ! uci show network | grep -q "name='mark0x1'"; then
  id=$(uci add network rule)
  uci set "network.$id.name=mark0x1"
  uci set "network.$id.mark=0x1"
  uci set "network.$id.priority=100"
  uci set "network.$id.lookup=99"
  uci commit network
 fi
}
read_awg31_options() {
 say 'Optional AWG 3.1 settings: press Enter to skip.'
 for item in HEADER_PROTECTION_KEY CONTENT_PADDING_ADDITION REKEY_AFTER_TIME REKEY_TIMEOUT REJECT_AFTER_TIME KEEPALIVE_TIMEOUT MAX_HANDSHAKE_ATTEMPTS RANDOM_TRAILERS DISABLE_COOKIES; do
  while :; do
   ask "$item (optional)" || return 1
   value=$REPLY
   case "$item" in RANDOM_TRAILERS|DISABLE_COOKIES)
    case "$value" in ''|0|1) :;; on|ON|On|yes|YES|true|TRUE|y|Y) value=1;; off|OFF|Off|no|NO|false|FALSE|n|N) value=0;; *) say 'Enter on/off, 0/1, or blank'; continue;; esac;; esac
   export "AWG_$item=$value"
   break
  done
 done
}
set_awg31_options() {
 iface=$1
 for item in header_protection_key content_padding_addition rekey_after_time rekey_timeout reject_after_time keepalive_timeout max_handshake_attempts random_trailers disable_cookies; do
  upper=$(printf '%s' "$item" | tr '[:lower:]' '[:upper:]')
  value=$(printenv "AWG_$upper")
  if [ -n "$value" ]; then uci set "network.$iface.awg_$item=$value"; else uci -q delete "network.$iface.awg_$item" || :; fi
 done
}
configure_awg_dns() {
 iface=$1
 ask 'DNS servers (comma or space separated, optional)' || return 1
 uci -q delete "network.$iface.dns" || :
 for dns in $(printf '%s' "$REPLY" | tr ',' ' '); do uci add_list "network.$iface.dns=$dns"; done
}
read_awg_base() {
 ask 'PrivateKey [Interface]' || return 1; KEY=$REPLY
 while :; do
  ask 'Address [Interface] (e.g. 192.168.100.5/24)' || return 1; IP=$REPLY
  printf '%s\n' "$IP" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$' && break
  say 'Invalid IPv4/CIDR; retry'
 done
 ask 'PublicKey [Peer]' || return 1; PUB=$REPLY
 ask 'PresharedKey [Peer] (optional)' || return 1; PSK=$REPLY
 ask 'Endpoint host [Peer] (without port)' || return 1; HOST=$REPLY
 ask 'Endpoint port [51820]' || return 1; PORT=${REPLY:-51820}
 ask 'PersistentKeepalive [25] (AWG 3.1 supports ranges)' || return 1; KEEP=${REPLY:-25}
 for item in JC JMIN JMAX S1 S2 S3 S4 H1 H2 H3 H4 I1 I2 I3 I4 I5; do
  ask "AWG $item (optional if absent in configuration)" || return 1
  export "AWG_$item=$REPLY"
 done
 read_awg31_options || return 1
}
configure_awg() {
 iface=$1; peer="amneziawg_$iface"; portlocal=$2
 read_awg_base || return 1
 uci set "network.$iface=interface"
 uci set "network.$iface.proto=amneziawg"
 uci set "network.$iface.private_key=$KEY"
 uci set "network.$iface.listen_port=$portlocal"
 uci set "network.$iface.addresses=$IP"
 for item in jc jmin jmax s1 s2 s3 s4 h1 h2 h3 h4 i1 i2 i3 i4 i5; do
  upper=$(printf '%s' "$item" | tr '[:lower:]' '[:upper:]')
  value=$(printenv "AWG_$upper")
  if [ -n "$value" ]; then uci set "network.$iface.awg_$item=$value"; else uci -q delete "network.$iface.awg_$item" || :; fi
 done
 set_awg31_options "$iface"
 configure_awg_dns "$iface" || return 1
 if ! uci show network | grep -q "=amneziawg_$iface$"; then uci add network "$peer" >/dev/null; fi
 uci set "network.@${peer}[0].name=${iface}_client"
 uci set "network.@${peer}[0].public_key=$PUB"
 if [ -n "$PSK" ]; then uci set "network.@${peer}[0].preshared_key=$PSK"; else uci -q delete "network.@${peer}[0].preshared_key" || :; fi
 uci set "network.@${peer}[0].route_allowed_ips=0"
 uci set "network.@${peer}[0].persistent_keepalive=$KEEP"
 uci set "network.@${peer}[0].endpoint_host=$HOST"
 uci set "network.@${peer}[0].endpoint_port=$PORT"
 uci set "network.@${peer}[0].allowed_ips=0.0.0.0/0"
 uci commit network
}
install_awg_packages() {
 version=$(ubus call system board | jsonfilter -e '@.release.version')
 target=$(ubus call system board | jsonfilter -e '@.release.target')
 arch=$(ubus call system board | jsonfilter -e '@.release.arch')
 [ -n "$arch" ] || arch=$(opkg print-architecture | awk 'BEGIN{m=0}{if($3>m){m=$3;a=$2}}END{print a}')
 platform=${target%%/*}; subtarget=${target#*/}
 postfix="_v${version}_${arch}_${platform}_${subtarget}.ipk"
 base="https://github.com/Slava-Shchipunov/awg-openwrt/releases/download/v${version}/"
 mkdir -p /tmp/amneziawg
 for pkg in kmod-amneziawg amneziawg-tools luci-proto-amneziawg; do
  if installed "$pkg"; then say "$pkg already installed"; continue; fi
  file="/tmp/amneziawg/${pkg}${postfix}"
  say "Downloading $pkg"
  curl -fL --retry 2 -o "$file" "${base}${pkg}${postfix}" && [ -s "$file" ] || { say "Download failed: ${base}${pkg}${postfix}"; return 1; }
  opkg install "$file" || { say "Installation failed: $pkg (check kernel ABI and architecture)"; return 1; }
 done
 rm -rf /tmp/amneziawg
}
configure_wg() {
 iface=$1; peer="wireguard_$iface"; localport=$2
 ask 'PrivateKey [Interface]' || return 1; key=$REPLY
 ask 'Address [Interface] (CIDR)' || return 1; address=$REPLY
 ask 'PublicKey [Peer]' || return 1; pub=$REPLY
 ask 'PresharedKey (optional)' || return 1; psk=$REPLY
 ask 'Endpoint host' || return 1; host=$REPLY
 ask 'Endpoint port [51820]' || return 1; port=${REPLY:-51820}
 uci set "network.$iface=interface"
 uci set "network.$iface.proto=wireguard"
 uci set "network.$iface.private_key=$key"
 uci set "network.$iface.listen_port=$localport"
 uci set "network.$iface.addresses=$address"
 if ! uci show network | grep -q "=wireguard_$iface$"; then uci add network "$peer" >/dev/null; fi
 uci set "network.@${peer}[0].name=${iface}_client"
 uci set "network.@${peer}[0].public_key=$pub"
 if [ -n "$psk" ]; then uci set "network.@${peer}[0].preshared_key=$psk"; else uci -q delete "network.@${peer}[0].preshared_key" || :; fi
 uci set "network.@${peer}[0].route_allowed_ips=0"
 uci set "network.@${peer}[0].persistent_keepalive=25"
 uci set "network.@${peer}[0].endpoint_host=$host"
 uci set "network.@${peer}[0].endpoint_port=$port"
 uci set "network.@${peer}[0].allowed_ips=0.0.0.0/0"
 uci commit network
}
zone() {
 name=$1; iface=$2
 if ! uci show firewall | grep -q "\.name='$name'"; then
  id=$(uci add firewall zone)
  uci set "firewall.$id.name=$name"
  case "$iface" in tun0) uci set "firewall.$id.device=tun0";; *) uci set "firewall.$id.network=$iface";; esac
  uci set "firewall.$id.input=REJECT"
  uci set "firewall.$id.output=ACCEPT"
  uci set "firewall.$id.forward=REJECT"
  uci set "firewall.$id.masq=1"
  uci set "firewall.$id.mtu_fix=1"
  uci set "firewall.$id.family=ipv4"
 fi
 if ! uci show firewall | grep -q "\.name='${name}-lan'"; then
  id=$(uci add firewall forwarding)
  uci set "firewall.$id.name=${name}-lan"
  uci set "firewall.$id.src=lan"
  uci set "firewall.$id.dest=$name"
  uci set "firewall.$id.family=ipv4"
 fi
 uci commit firewall
}
create_set() {
 name=$1; mark=$2; rulename=$3
 if ! uci show firewall | grep -q "\.name='$name'"; then
  id=$(uci add firewall ipset)
  uci set "firewall.$id.name=$name"
  uci set "firewall.$id.match=dst_net"
 fi
 if ! uci show firewall | grep -q "\.name='$rulename'"; then
  id=$(uci add firewall rule)
  uci set "firewall.$id.name=$rulename"
  uci set "firewall.$id.src=lan"
  uci set "firewall.$id.dest=*"
  uci set "firewall.$id.proto=all"
  uci set "firewall.$id.ipset=$name"
  uci set "firewall.$id.set_mark=$mark"
  uci set "firewall.$id.target=MARK"
  uci set "firewall.$id.family=ipv4"
 fi
 uci commit firewall
}
add_internal_wg() {
 protocol=$1
 if [ "$protocol" = awg ]; then
  install_awg_packages || return 1
  configure_awg awg1 51821 || return 1
  iface=awg1; zone_name=awg_internal
 else
  ensure wireguard-tools || return 1
  configure_wg wg1 51821 || return 1
  iface=wg1; zone_name=wg_internal
 fi
 grep -q '^110 vpninternal$' /etc/iproute2/rt_tables || echo '110 vpninternal' >> /etc/iproute2/rt_tables
 if ! uci show network | grep -q "name='mark0x2'"; then
  id=$(uci add network rule)
  uci set "network.$id.name=mark0x2"
  uci set "network.$id.mark=0x2"
  uci set "network.$id.priority=110"
  uci set "network.$id.lookup=110"
 fi
 uci set network.vpn_route_internal=route
 uci set network.vpn_route_internal.name=vpninternal
 uci set "network.vpn_route_internal.interface=$iface"
 uci set network.vpn_route_internal.table=110
 uci set network.vpn_route_internal.target=0.0.0.0/0
 uci commit network
 zone "$zone_name" "$iface"
 create_set vpn_domains_internal 0x2 mark_domains_internal
 if ! uci show dhcp | grep -q 'vpn_domains_internal'; then
  id=$(uci add dhcp ipset)
  uci add_list "dhcp.$id.name=vpn_domains_internal"
  for domain in youtube.com googlevideo.com youtubekids.com googleapis.com ytimg.com ggpht.com; do uci add_list "dhcp.$id.domain=$domain"; done
  uci commit dhcp
 fi
 INTERNAL_YOUTUBE=1
}
add_tunnel() {
 say 'Select tunnel: 1 WireGuard; 2 OpenVPN; 3 Sing-box; 4 tun2socks; 5 wgForYoutube; 6 AmneziaWG 3.1; 7 AmneziaWG for YouTube; 8 Skip'
 while :; do
  ask 'Choice [1-8]' || return 1
  case "$REPLY" in 1) TUNNEL=wg;; 2) TUNNEL=ovpn;; 3) TUNNEL=singbox;; 4) TUNNEL=tun2socks;; 5) TUNNEL=wgForYoutube;; 6) TUNNEL=awg;; 7) TUNNEL=awgForYoutube;; 8) TUNNEL=0;; *) say 'Choose 1-8'; continue;; esac
  break
 done
 case "$TUNNEL" in
  wg) ensure wireguard-tools && configure_wg wg0 51820 && route_vpn && zone wg wg0;;
  awg) install_awg_packages && configure_awg awg0 51820 && route_vpn && zone awg awg0;;
  ovpn) ensure openvpn-openssl && route_vpn && zone ovpn tun0; say 'Configure OpenVPN tun0 manually';;
  singbox) ensure sing-box && route_vpn && zone singbox tun0; say 'Configure Sing-box tun0 manually';;
  tun2socks) route_vpn && zone tun2socks tun0; say 'Configure tun2socks tun0 manually';;
  wgForYoutube) add_internal_wg wg;;
  awgForYoutube) add_internal_wg awg;;
  0) :;;
 esac
}
dnsmasqfull() {
 if ! installed dnsmasq-full; then
  (cd /tmp && opkg download dnsmasq-full) || return 1
  opkg remove dnsmasq || return 1
  opkg install dnsmasq-full --cache /tmp/ || return 1
  if [ -f /etc/config/dhcp-opkg ]; then cp /etc/config/dhcp /etc/config/dhcp-old; mv /etc/config/dhcp-opkg /etc/config/dhcp; fi
 fi
}
dnsmasqconfdir() {
 mkdir -p /tmp/dnsmasq.d
 uci set 'dhcp.@dnsmasq[0].confdir=/tmp/dnsmasq.d'
 uci commit dhcp
}
add_dns_resolver() {
 say 'DNS resolver: 1 No [default]; 2 DNSCrypt2; 3 Stubby'
 ask 'Choice' || return 1
 case "$REPLY" in
  2) ensure dnscrypt-proxy2 || return 1
   /etc/init.d/dnscrypt-proxy restart
   say 'Check DNSCrypt2 upstream port before redirecting dnsmasq'
   ;;
  3) ensure stubby || return 1
   uci set 'dhcp.@dnsmasq[0].noresolv=1'
   uci -q delete 'dhcp.@dnsmasq[0].server' || :
   uci add_list 'dhcp.@dnsmasq[0].server=127.0.0.1#5453'
   uci commit dhcp
   /etc/init.d/dnsmasq restart;;
  *) say 'DNS resolver unchanged';;
 esac
}
add_getdomains() {
 say 'Domain list: 1 Russia inside; 2 Russia outside; 3 Ukraine; 4 Skip'
 ask 'Choice' || return 1
 case "$REPLY" in
  1) url='https://raw.githubusercontent.com/itdoginfo/allow-domains/main/Russia/inside-dnsmasq-nfset.lst';;
  2) url='https://raw.githubusercontent.com/itdoginfo/allow-domains/main/Russia/outside-dnsmasq-nfset.lst';;
  3) url='https://raw.githubusercontent.com/itdoginfo/allow-domains/main/Ukraine/inside-dnsmasq-nfset.lst';;
  *) return 0;;
 esac
 cat > /etc/init.d/getdomains <<'EOF'
#!/bin/sh /etc/rc.common
START=99
DOMAINS_URL='URL_PLACEHOLDER'
start() {
 mkdir -p /tmp/dnsmasq.d
 curl -fLsS --retry 3 --connect-timeout 10 "$DOMAINS_URL" -o /tmp/dnsmasq.d/domains.new || return 1
 if [ -f /etc/config/domain-routing-youtube ] || [ -f /etc/domain-routing-youtube ]; then
  sed -i '/youtube.com\|ytimg.com\|ggpht.com\|googlevideo.com\|googleapis.com\|youtubekids.com/d' /tmp/dnsmasq.d/domains.new
 fi
 dnsmasq --conf-file=/tmp/dnsmasq.d/domains.new --test >/dev/null 2>&1 || { rm -f /tmp/dnsmasq.d/domains.new; return 1; }
 mv /tmp/dnsmasq.d/domains.new /tmp/dnsmasq.d/domains.lst
 /etc/init.d/dnsmasq restart
}
EOF
 sed -i "s|URL_PLACEHOLDER|$url|" /etc/init.d/getdomains
 if [ "${INTERNAL_YOUTUBE:-0}" = 1 ]; then touch /etc/domain-routing-youtube; fi
 chmod +x /etc/init.d/getdomains
 /etc/init.d/getdomains enable
 (crontab -l 2>/dev/null || :) | grep -q '/etc/init.d/getdomains start' || { (crontab -l 2>/dev/null || :; echo '0 */8 * * * /etc/init.d/getdomains start') | crontab -; }
 /etc/init.d/cron restart
 /etc/init.d/getdomains start
}
main() {
 . /etc/os-release
 major=${VERSION_ID%%.*}
 case "$major" in 23|24) :;; *) say 'Supported: OpenWrt 23.05 and 24.10 (opkg)'; exit 1;; esac
 command -v opkg >/dev/null || { say 'opkg is required'; exit 1; }
 say "OpenWrt: $PRETTY_NAME"
 say 'WARNING: Back up /etc/config before continuing. Changes are not automatically reversible.'
 check_repo || exit 1
 ensure curl || exit 1
 ensure nano || exit 1
 add_tunnel || exit 1
 add_mark
 create_set vpn_domains 0x1 mark_domains
 dnsmasqfull || exit 1
 dnsmasqconfdir
 add_dns_resolver || exit 1
 add_getdomains || say 'Warning: domain list was not updated'
 /etc/init.d/network restart
 say 'Done'
}
main "$@"
