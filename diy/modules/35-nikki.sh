#!/bin/sh
# =============================================================
# Module: 35-nikki.sh
# Scope:  Nikki (luci-app-nikki / mihomo) UCI pre-configuration
# Runs:   First boot via zzz-default-settings orchestrator
#
# Purpose: Set nikki UCI values to use our pre-installed profile
#          and prevent the UI from overwriting critical settings.
#          Config mirrors clash-all-noicon-clash.yaml logic exactly.
# =============================================================

[ -f /etc/init.d/nikki ] || {
    echo "[35-nikki] nikki not installed — skipping"
    return 0 2>/dev/null || exit 0
}

# --- Use the pre-installed profile (current Nikki uses config.profile) ---
uci set nikki.config=config
uci set nikki.config.enabled='0'
uci set nikki.config.profile='file:nikki-config.yaml'
uci -q delete nikki.config.profile_name

# --- Transparent proxy: tproxy for TCP/UDP on LAN and router ---
uci set nikki.proxy=proxy
uci set nikki.proxy.enabled='1'
uci set nikki.proxy.tcp_mode='tproxy'
uci set nikki.proxy.udp_mode='tproxy'
uci set nikki.proxy.ipv4_proxy='1'
uci set nikki.proxy.ipv6_proxy='1'
uci set nikki.proxy.lan_proxy='1'
uci set nikki.proxy.router_proxy='1'
uci set nikki.proxy.ipv4_dns_hijack='1'
uci set nikki.proxy.ipv6_dns_hijack='1'
uci set nikki.proxy.proxy_tcp_dport='0-65535'
uci set nikki.proxy.proxy_udp_dport='0-65535'
uci set nikki.proxy.bypass_china_mainland_ip='1'

# DNS, inbound ports and API settings remain in nikki-config.yaml.
# Only explicitly configured LuCI Mixin values override that profile.

# --- Disable auto-start until a subscription has been imported ---
# /root/setup-nikki.sh stops other transparent proxies before starting Nikki.
uci commit nikki
echo "[35-nikki] UCI pre-configured — profile: nikki-config.yaml (disabled by default)"
echo "[35-nikki] To activate: /root/setup-nikki.sh 'https://your-subscription-url'"


