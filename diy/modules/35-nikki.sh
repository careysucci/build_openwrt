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

# LuCI Mixin 默认会覆盖 profile 的 API、端口、TUN 和 DNS 字段，必须显式对齐。
uci set nikki.mixin=mixin
uci set nikki.mixin.log_level='warning'
uci set nikki.mixin.mode='rule'
uci set nikki.mixin.ipv6='1'
uci set nikki.mixin.unify_delay='1'
uci set nikki.mixin.tcp_concurrent='0'
uci set nikki.mixin.api_listen='127.0.0.1:9091'
uci set nikki.mixin.api_secret='nk_7Xm2pQ9wR4tK8vL1nJ6cF3bA5yD0e'
uci set nikki.mixin.allow_lan='1'
uci set nikki.mixin.http_port='7900'
uci set nikki.mixin.socks_port='7901'
uci set nikki.mixin.mixed_port='7903'
uci set nikki.mixin.redir_port='7902'
uci set nikki.mixin.tproxy_port='7905'
uci set nikki.mixin.authentication='0'
uci set nikki.mixin.tun_enabled='0'
uci set nikki.mixin.dns_enabled='1'
uci set nikki.mixin.dns_listen='0.0.0.0:7884'
uci set nikki.mixin.dns_ipv6='1'
uci set nikki.mixin.dns_mode='redir-host'
uci set nikki.mixin.fake_ip_range='198.20.0.1/16'
uci set nikki.mixin.dns_respect_rules='0'
uci set nikki.mixin.dns_nameserver='0'
uci set nikki.mixin.dns_nameserver_policy='0'
uci set nikki.mixin.sniffer='1'
uci set nikki.mixin.sniffer_sniff_dns_mapping='1'
uci set nikki.mixin.sniffer_sniff_pure_ip='1'

# 其余 DNS 上游、分流规则和订阅地址仅由 nikki-config.yaml 管理。

# --- Disable auto-start until a subscription has been imported ---
# /root/setup-nikki.sh stops other transparent proxies before starting Nikki.
uci commit nikki
echo "[35-nikki] UCI pre-configured — profile: nikki-config.yaml (disabled by default)"
echo "[35-nikki] To activate: /root/setup-nikki.sh 'https://your-subscription-url'"


