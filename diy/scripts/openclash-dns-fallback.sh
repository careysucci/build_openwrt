#!/bin/sh

SOURCE="/etc/openclash/dnsmasq-fallback.conf"
DEFAULT_DNSMASQ_CFGID="$(uci -q show "dhcp.@dnsmasq[0]" | awk 'NR==1 {split($0, conf, /[.=]/); print conf[2]}')"
if [ -f "/tmp/etc/dnsmasq.conf.$DEFAULT_DNSMASQ_CFGID" ]; then
   DNSMASQ_CONF_DIR="$(awk -F '=' '/^conf-dir=/ {print $2}' "/tmp/etc/dnsmasq.conf.$DEFAULT_DNSMASQ_CFGID")"
else
   DNSMASQ_CONF_DIR="/tmp/dnsmasq.d"
fi
DNSMASQ_CONF_DIR=${DNSMASQ_CONF_DIR%*/}
TARGET="$DNSMASQ_CONF_DIR/dnsmasq_openclash_fallback.conf"

[ -s "$SOURCE" ] || {
   logger -t openclash "DNS fallback rules are missing; keeping the current dnsmasq state"
   exit 1
}

changed=0
mkdir -p "$DNSMASQ_CONF_DIR"
if ! cmp -s "$SOURCE" "$TARGET"; then
   cp "$SOURCE" "$TARGET"
   changed=1
fi

[ "$(uci -q get dhcp.@dnsmasq[0].server)" = "172.16.3.6" ] || changed=1
[ "$(uci -q get dhcp.@dnsmasq[0].noresolv)" = "1" ] || changed=1
[ -z "$(uci -q get dhcp.@dnsmasq[0].resolvfile)" ] || changed=1
[ "$(uci -q get dhcp.@dnsmasq[0].localuse)" = "1" ] || changed=1

[ "$changed" -eq 1 ] || exit 0

uci -q delete dhcp.@dnsmasq[0].server
uci -q add_list dhcp.@dnsmasq[0].server='172.16.3.6'
uci -q set dhcp.@dnsmasq[0].noresolv='1'
uci -q delete dhcp.@dnsmasq[0].resolvfile
uci -q set dhcp.@dnsmasq[0].localuse='1'
uci commit dhcp
/etc/init.d/dnsmasq restart
logger -t openclash "DNS fallback active: China/Private/Apple-CN via 172.16.3.7, default via 172.16.3.6"
