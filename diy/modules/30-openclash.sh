#!/bin/sh
# =============================================================
# Module: 30-openclash.sh
# Scope:  OpenClash UCI pre-configuration
# Runs:   First boot via zzz-default-settings orchestrator
#
# Purpose: Keep OpenClash UCI values consistent with
#          /etc/openclash/config/clash-all-noicon-clash.yaml.
#          Without this, the LuCI web UI writes default UCI
#          values on first access and overwrites YAML settings.
#
# Reference YAML: clash-all-noicon-clash.yaml (project root)
# =============================================================

[ -f /etc/init.d/openclash ] || {
    echo "[30-openclash] openclash not installed — skipping"
    return 0 2>/dev/null || exit 0
}

# ── Startup delay ─────────────────────────────────────────────
# Wait for the independently started .6/.7 AdGuard Home guests before DNS takeover.
uci set openclash.config.delay_start='120'

# ── Config file path ──────────────────────────────────────────
uci set openclash.config.config_path='/etc/openclash/config/clash-all-noicon-clash.yaml'

# ── Operation mode ────────────────────────────────────────────
# yaml: enhanced-mode: redir-host
uci set openclash.config.operation_mode='redir-host'
uci set openclash.config.en_mode='redir-host'
uci set openclash.config.proxy_mode='rule'

# ── Ports ─────────────────────────────────────────────────────
# yaml: port/socks-port/redir-port/mixed-port/tproxy-port/dns.listen/external-controller
uci set openclash.config.http_port='7890'
uci set openclash.config.socks_port='7891'
uci set openclash.config.proxy_port='7892'
uci set openclash.config.mixed_port='7893'
uci set openclash.config.tproxy_port='7895'
uci set openclash.config.dns_port='7874'
uci set openclash.config.cn_port='9090'

# ── IPv6 ──────────────────────────────────────────────────────
# yaml: ipv6: true, dns.ipv6: true
uci set openclash.config.ipv6_enable='1'
uci set openclash.config.ipv6_dns='1'

# ── respect-rules ─────────────────────────────────────────────
# yaml: respect-rules: false
# Disabled for performance: prevents double rule-matching per DNS query.
# .6 AdGuardHome upstream traffic is protected by nftables tproxy (kernel layer).
uci set openclash.config.enable_respect_rules='0'

# ── DNS: fully controlled by yaml ─────────────────────────────
# Disable all UI DNS overrides; nameserver/policy defined in yaml only.
uci set openclash.config.enable_custom_dns='0'
uci set openclash.config.enable_custom_clash_rules='0'
uci set openclash.config.enable_custom_domain_dns_server='0'
uci set openclash.config.append_wan_dns='0'
uci set openclash.config.append_default_dns='0'

# ── DNS redirection (CRITICAL for requirement 8: all DNS → .7/.6) ──
# enable_redirect_dns=1: OpenClash hijacks ALL port 53 traffic on the router
# to Clash DNS (port 7874). This ensures every client query passes through
# Clash's nameserver-policy, splitting CN→.7 and foreign→.6 correctly.
# Without this, dnsmasq may use ISP DNS directly → breaks ad blocking + leaks DNS.
uci set openclash.config.enable_redirect_dns='1'
uci set openclash.config.redirect_dns='1'

# Prevent dnsmasq from also querying ISP DNS (resolv.conf.auto contains ISP servers).
# NOTE (verified on live router, 2026-10): in current OpenClash this UCI key is a
# takeover/status field — /etc/init.d/openclash:255 reads it at start, :195
# back-fills it from dhcp. The effective guard is dhcp.@dnsmasq[0].noresolv='1'
# + list server '127.0.0.1#7874', written by the redirect-dns takeover and
# enforced every 30s by openclash_watchdog.sh. Keeping '1' keeps UCI state
# aligned; queries always flow: client → dnsmasq → Clash DNS → .7/.6 AdGuardHome.
uci set openclash.config.dnsmasq_noresolv='1'

# ── Router self proxy ─────────────────────────────────────────
# Route the router's own outbound traffic through Clash rules.
uci set openclash.config.router_self_proxy='1'

    # --- Performance ───────────────────────────────────────────────
    # yaml: tcp-concurrent: true
    uci set openclash.config.disable_udp_quic='1'
    uci set openclash.config.cachesize_dns='1'
    uci set openclash.config.disable_masq_cache='1'

    # --- China IP bypass (CRITICAL for 2000Mbps) ──────────────────
    # When enabled: OpenClash adds all China IPs to an nftables bypass set.
    # Packets destined to China IPs are RETURNED from tproxy chain BEFORE
    # reaching Clash userspace → kernel-speed forwarding → full 2000Mbps.
    # Chinese speedtest/download traffic never enters Clash process.
    uci set openclash.config.china_ip_route='1'

    # --- China IPv6 bypass (aligned with china_ip_route) ──────────
    # Inserts `ip6 daddr @china_ip6_route return` into openclash_mangle_v6:
    # CN-destined v6 skips the mihomo userspace hop, same as v4. Foreign v6
    # (not in set) still tproxies into mihomo → proxy; DNS path unchanged.
    # Leak analysis (verified on live router 2026-10): CN v6 outbound is
    # already DIRECT per yaml rules, so only the userspace hop is removed —
    # no new exposure. The set is loaded even when this is '0' if
    # disable_udp_quic='1' (QUIC reject references it), so enabling adds
    # no extra maintenance cost.
    uci set openclash.config.china_ip6_route='1'

    # --- Bypass LAN (performance) ─────────────────────────────────
    # skip_proxy_address=0: DISABLE automatic address bypass.
    # When enabled, OpenClash may add nftables bypass rules for DNS server IPs
    # (including .6), causing .6's upstream traffic (8.8.4.4) to go DIRECT → timeout.
    # We handle bypass manually via yaml rules (SRC-IP-CIDR for .7 DIRECT, .6 proxy).
    uci set openclash.config.bypass_gateway_compatible='0'
    uci set openclash.config.skip_proxy_address='0'

# ── TUN / stack ───────────────────────────────────────────────
# yaml: tun.enable: false  (tproxy-only mode, TUN disabled)
# stack_type retained for reference; TUN is disabled in yaml.
uci set openclash.config.stack_type='system'

# ── Core: Meta (mihomo) ───────────────────────────────────────
# linux-amd64-v1 = compatible build (broadest x86_64 support,
# works without SSE4.2/AVX2; covers Intel 4th gen and all modern AMD).
# The actual VM (PVE, i3-8100T = Haswell) supports AVX2 — switching to
# linux-amd64-v3 via OpenClash UI (版本更新) is a safe optional upgrade.
uci set openclash.config.core_type='Meta'
uci set openclash.config.core_version='linux-amd64-v1'

# ── Core auto-update: ENABLED ────────────────────────────────
# OpenClash checks for core updates daily (01:00). Alpha cores are accepted
# on purpose: 2026-10 re-test showed alpha-gbc76c13 runs the redir-host DNS
# chain correctly; a single bad build (alpha-94b13ae) was the actual culprit
# of the DNS outage. If a bad core ever lands, rollback = reinstall previous
# binary + /etc/init.d/openclash restart (symlink semantics: restart required).
uci set openclash.config.auto_update='1'

# ── Logging ───────────────────────────────────────────────────
# yaml: log-level: warning → OpenClash UI level 0
uci set openclash.config.log_level='0'

# ── GEO database auto-update ──────────────────────────────────
# Update every Monday at 01:00
uci set openclash.config.geo_auto_update='1'
uci set openclash.config.geoip_auto_update='1'
uci set openclash.config.geosite_auto_update='1'
uci set openclash.config.geoasn_auto_update='1'
uci set openclash.config.geo_update_week_time='1'
uci set openclash.config.geo_update_day_time='1'

# ── Dashboard ─────────────────────────────────────────────────
# yaml: external-ui-name: metacubed → metacubexd
uci set openclash.config.dashboard_type='Official'
uci set openclash.config.yacd_type='Meta'

# ── Default state: DISABLED ───────────────────────────────────
# OpenClash requires a subscription before it can proxy traffic.
# Ship as disabled so no empty proxy configuration is started. The fallback
# helper keeps dnsmasq on .7 for China/Private/Apple-CN and .6 for everything
# else; it never enables ISP/public DNS or a foreign .7 fallback.
uci set openclash.config.enable='0'

uci commit openclash
echo "[30-openclash] UCI pre-configured to match clash-all-noicon-clash.yaml"
/etc/init.d/openclash disable 2>/dev/null || true
echo "[30-openclash] OpenClash disabled by default — enable after adding subscription URL"

if [ -x /usr/share/openclash/openclash_dns_fallback.sh ]; then
    /usr/share/openclash/openclash_dns_fallback.sh
    echo "[30-openclash] Stopped-mode DNS configured: China=.7, default=.6, no WAN fallback"
fi

# ── Subscription (OpenClash native management) ────────────────
# DESIGN: This build uses mihomo proxy-providers (YAML: proxy-providers.cc-auto)
# for node management. The proxy-provider cache file is at:
#   /etc/openclash/config/providers/cc-auto.yaml
#
# CRITICAL: The placeholder subscription entry is set to enabled='0'.
# If enabled='1' with an empty URL, OpenClash's startup script tries to
# process the subscription and may write an empty/error state that overwrites
# the manually placed provider cache file, resulting in "no nodes" after restart.
#
# First-time node setup (two options):
#
# Option A — Use the pre-installed bootstrap helper (recommended):
#   /usr/lib/wyhome/oc-bootstrap.sh 'https://your-airport.com/subscribe?token=xxx'
#   uci set openclash.config.enable=1 && uci commit openclash
#   /etc/init.d/openclash enable && /etc/init.d/openclash start
#
# Option B — Manual: place a Clash-format YAML (with 'proxies:' list) at:
#   /etc/openclash/config/providers/cc-auto.yaml
#   then: uci set openclash.config.enable=1 && uci commit openclash
#         /etc/init.d/openclash enable && /etc/init.d/openclash start
#
# Option C — OpenClash subscription management (UI-driven):
#   OpenClash UI → 订阅设置 → add URL → save
#   uci set openclash.@subscribe[0].enabled=1 && uci commit openclash
#   /etc/init.d/openclash restart
#   (OpenClash injects nodes into proxies: list; include-all:true picks them up)
_oc_sub_idx=0
while uci -q get "openclash.@subscribe[$_oc_sub_idx]" > /dev/null 2>&1; do
    uci delete "openclash.@subscribe[$_oc_sub_idx]"
done
uci add openclash subscribe
uci set openclash.@subscribe[-1].name='机场订阅'
uci set openclash.@subscribe[-1].url=''
uci set openclash.@subscribe[-1].type='0'
# MUST remain disabled (0) while URL is empty — an enabled entry with empty URL
# causes OpenClash startup to overwrite the proxy-provider cache with empty data.
uci set openclash.@subscribe[-1].enabled='0'
uci set openclash.@subscribe[-1].auto_update='0'
uci set openclash.@subscribe[-1].auto_update_time='2'
uci commit openclash
echo "[30-openclash] Subscription placeholder created (DISABLED — fill URL then set enabled=1)"

