#!/bin/sh
# =============================================================
# /root/setup-nikki.sh — Nikki (mihomo) 一键首次配置脚本
#
# 用法：
#   ./setup-nikki.sh <Clash格式订阅URL>
# 或直接运行（无参数时交互输入）：
#   ./setup-nikki.sh
#
# 完成的工作：
#   1. 下载并校验 Clash YAML、纯分享链接或 Base64 分享链接订阅
#   2. 将最终订阅 URL 写入 YAML（每次运行都会更新）
#   3. 停止其他透明代理，启用并启动 Nikki
#   4. 通过运行状态和 provider API 核验实际节点
#
# 说明：
#   - 同一时刻只能由一个透明代理接管流量
#   - 如需切换回 OpenClash：/root/setup-openclash.sh <url>
#   - 自动更新由 mihomo 内核处理，无需 Nikki UI 订阅管理
# =============================================================

YAML_CFG="/etc/nikki/profiles/nikki-config.yaml"
PROVIDER_PATH="/etc/nikki/run/providers/cc-auto.yaml"
CORE="/usr/bin/mihomo"
NODE_PARSER="/usr/share/openclash/openclash_sub_parser.lua"
API_SECRET="nk_7Xm2pQ9wR4tK8vL1nJ6cF3bA5yD0e"   # 与 yaml 中 secret 一致

STATE_DIR=$(mktemp -d /tmp/setup-nikki.XXXXXX)
TRANSACTION_STARTED=0
SUCCESS=0
HOSTS_PINNED=0

service_running() {
    case "$1" in
        openclash|nikki) "/etc/init.d/$1" status 2>/dev/null | grep -q 'running' ;;
        *) "/etc/init.d/$1" running >/dev/null 2>&1 ;;
    esac
}

save_service_state() {
    local service="$1" init_script="/etc/init.d/$1"
    [ -x "$init_script" ] || return 0
    "$init_script" enabled >/dev/null 2>&1
    echo $? > "$STATE_DIR/$service.enabled"
    service_running "$service"
    echo $? > "$STATE_DIR/$service.running"
}

restore_service() {
    local service="$1" init_script="/etc/init.d/$1"
    [ -x "$init_script" ] || return 0
    if [ "$(cat "$STATE_DIR/$service.enabled")" = '0' ]; then
        "$init_script" enable >/dev/null 2>&1 || return 1
    else
        "$init_script" disable >/dev/null 2>&1 || return 1
    fi
    if [ "$(cat "$STATE_DIR/$service.running")" = '0' ]; then
        "$init_script" restart >/dev/null 2>&1 || return 1
    else
        "$init_script" stop >/dev/null 2>&1 || return 1
    fi
}

on_exit() {
    local rc="$?" rollback_failed=0 service
    trap - EXIT HUP INT TERM
    if [ "$HOSTS_PINNED" -eq 1 ] && [ -f "$STATE_DIR/hosts.bak" ]; then
        if ! cp -f "$STATE_DIR/hosts.bak" /etc/hosts; then
            echo "警告：/etc/hosts 未恢复，备份在 $STATE_DIR/hosts.bak" >&2
            rollback_failed=1
            [ "$rc" -ne 0 ] || rc=1
        fi
    fi
    if [ "$SUCCESS" -eq 1 ] || [ "$TRANSACTION_STARTED" -eq 0 ]; then
        [ "$rollback_failed" -eq 1 ] || rm -rf "$STATE_DIR"
        exit "$rc"
    fi

    echo "正在恢复 Nikki 配置及原代理服务状态……" >&2
    set +e
    for service in openclash nikki homeproxy dae; do
        [ -x "/etc/init.d/$service" ] && "/etc/init.d/$service" stop >/dev/null 2>&1
    done
    cp -f "$STATE_DIR/nikki.yaml" "$YAML_CFG" || rollback_failed=1
    cp -f "$STATE_DIR/nikki.uci" /etc/config/nikki || rollback_failed=1
    [ ! -f "$STATE_DIR/openclash.uci" ] || cp -f "$STATE_DIR/openclash.uci" /etc/config/openclash || rollback_failed=1
    [ ! -f "$STATE_DIR/dae.uci" ] || cp -f "$STATE_DIR/dae.uci" /etc/config/dae || rollback_failed=1
    if [ -f "$STATE_DIR/provider.exists" ]; then
        cp -f "$STATE_DIR/provider" "$PROVIDER_PATH" || rollback_failed=1
    else
        rm -f "$PROVIDER_PATH"
    fi
    for service in openclash nikki homeproxy dae; do
        restore_service "$service" || rollback_failed=1
    done
    if [ "$rollback_failed" -eq 0 ]; then
        rm -rf "$STATE_DIR"
        echo "回滚完成。" >&2
    else
        echo "警告：回滚未完全成功，原配置和状态保留在 $STATE_DIR。" >&2
    fi
    exit "$rc"
}
trap on_exit EXIT
trap 'exit 1' HUP INT TERM

pin_subscription_hosts() {
    local url="$1" host ip redirect server i=0
    cp -f /etc/hosts "$STATE_DIR/hosts.bak" || return 1
    while [ "$i" -lt 4 ]; do
        i=$((i + 1))
        host=$(printf '%s' "$url" | sed -n 's|^https\?://\([^/:?#]*\).*|\1|p')
        [ -n "$host" ] || return 1
        case "$host" in
            *[!0-9.]*) ;;
            *) return 0 ;;
        esac
        ip=''
        for server in 223.5.5.5 119.29.29.29; do
            ip=$(nslookup "$host" "$server" 2>/dev/null | \
                awk '$1 == "Address:" && $2 !~ /:53$/ && $2 ~ /^[0-9.]+$/ { print $2 }' | head -1)
            [ -n "$ip" ] && break
        done
        [ -n "$ip" ] || return 1
        printf '%s %s\n' "$ip" "$host" >> /etc/hosts
        HOSTS_PINNED=1
        redirect=$(curl -fsS -o /dev/null -w '%{redirect_url}' \
            --connect-timeout 8 --max-time 20 "$url" 2>/dev/null)
        [ -n "$redirect" ] || return 0
        url="$redirect"
    done
    return 0
}

# ─── 输出辅助（busybox ash 兼容）────────────────────────────
_ok()   { echo "  [✓] $*"; }
_err()  { echo "  [✗] ERROR: $*" >&2; }
_info() { echo "  [·] $*"; }
_step() { echo ""; echo "── 步骤 $* ──────────────────────────────────────────"; }

echo ""
echo "================================================"
echo "  Nikki (mihomo) 首次配置脚本"
echo "================================================"

# ─── 获取订阅 URL ─────────────────────────────────────────
SUB_URL="${1:-}"
if [ -z "$SUB_URL" ]; then
    echo ""
    echo "请输入订阅 URL（支持 Clash YAML、纯分享链接和 Base64 分享链接）:"
    echo ""
    printf "订阅 URL > "
    read -r SUB_URL
fi

if [ -z "$SUB_URL" ]; then
    _err "订阅 URL 不能为空"
    exit 1
fi

_info "订阅 URL 已接收（不回显敏感参数）"

# ─── 步骤 0：保存原状态并解除旧代理劫持 ─────────────────
_step "0: 保存原状态并暂停其他透明代理"
[ -f "$YAML_CFG" ] && [ -x "$CORE" ] || {
    _err "缺少 Nikki YAML 或 mihomo 内核"
    exit 1
}
command -v jsonfilter >/dev/null 2>&1 || {
    _err "缺少 jsonfilter，无法核验 provider 节点"
    exit 1
}
cp -f "$YAML_CFG" "$STATE_DIR/nikki.yaml" || exit 1
cp -f /etc/config/nikki "$STATE_DIR/nikki.uci" || exit 1
[ ! -f /etc/config/openclash ] || cp -f /etc/config/openclash "$STATE_DIR/openclash.uci" || exit 1
[ ! -f /etc/config/dae ] || cp -f /etc/config/dae "$STATE_DIR/dae.uci" || exit 1
if [ -f "$PROVIDER_PATH" ]; then
    cp -f "$PROVIDER_PATH" "$STATE_DIR/provider" || exit 1
    touch "$STATE_DIR/provider.exists"
fi
for _service in openclash nikki homeproxy dae; do
    save_service_state "$_service"
done
TRANSACTION_STARTED=1
for _service in openclash nikki homeproxy dae; do
    if [ -x "/etc/init.d/$_service" ]; then
        "/etc/init.d/$_service" stop >/dev/null 2>&1 || {
            _err "无法暂停 $_service"
            exit 1
        }
    fi
done
_info "正在通过公共 DNS 解析订阅域名……"
if ! pin_subscription_hosts "$SUB_URL"; then
    _err "无法解析订阅域名，请检查网络或订阅地址"
    exit 1
fi

# ─── 步骤 1：下载订阅节点到 proxy-provider 缓存 ──────────
_step "1: 下载并校验订阅节点"

mkdir -p "$(dirname "$PROVIDER_PATH")"
TMP_FILE="/tmp/nk_setup_$$.yaml"

_info "正在下载（-L 跟随跳转，机场迁移也能拿到最终地址）..."
CURL_ERR="/tmp/nk_setup_err.$$"
EFFECTIVE_URL=""
if ! EFFECTIVE_URL=$(curl -fsSL --compressed --retry 3 --retry-all-errors --retry-delay 2 \
        --connect-timeout 30 --max-time 120 \
        -w '%{url_effective}' -o "$TMP_FILE" "$SUB_URL" 2>"$CURL_ERR"); then
    _err "下载失败：$(tail -n 1 "$CURL_ERR")"
    rm -f "$TMP_FILE" "$CURL_ERR"
    _err "请检查路由器直连网络、订阅地址和 DNS"
    exit 1
fi
rm -f "$CURL_ERR"
# 以最终生效 URL 为准：机场迁移时旧地址会 301 到新域名，
# mihomo 的 provider 拉取不跟随跳转（报 EOF），必须写入最终地址。
[ -n "$EFFECTIVE_URL" ] && SUB_URL="$EFFECTIVE_URL"
_info "已获得最终订阅地址（不回显敏感参数）"

# mihomo accepts Clash YAML as well as plain or Base64 share-link lists.
PROXY_COUNT=""
if grep -q "^proxies:" "$TMP_FILE" 2>/dev/null; then
    PROXY_COUNT=$(grep -c "^  - " "$TMP_FILE" 2>/dev/null || true)
elif command -v lua >/dev/null 2>&1 && [ -r "$NODE_PARSER" ]; then
    PROXY_COUNT=$(lua "$NODE_PARSER" "$TMP_FILE" 2>/dev/null | wc -l | tr -d '[:space:]')
fi
case "$PROXY_COUNT" in
    '') _info "节点数量将在启动后通过 provider API 核验" ;;
    *[!0-9]*) PROXY_COUNT=0 ;;
esac
if [ "$PROXY_COUNT" = "0" ]; then
    rm -f "$TMP_FILE"
    _err "订阅中未找到受支持的代理节点"
    exit 1
fi

# Validate the downloaded provider before replacing the working cache.
if [ ! -f "$YAML_CFG" ] || [ ! -x "$CORE" ]; then
    rm -f "$TMP_FILE"
    _err "缺少 Nikki YAML 或 mihomo 内核"
    exit 1
fi
if ! command -v jsonfilter >/dev/null 2>&1; then
    rm -f "$TMP_FILE"
    _err "缺少 jsonfilter，无法核验 provider 节点"
    exit 1
fi
TEST_YAML="/tmp/nk_setup_test_$$.yaml"
TEST_LOG="/tmp/nk_setup_test_$$.log"
cp "$YAML_CFG" "$TEST_YAML"
sed -i "s|path: \"$PROVIDER_PATH\"|path: \"$TMP_FILE\"|" "$TEST_YAML"
if ! grep -Fq "path: \"$TMP_FILE\"" "$TEST_YAML"; then
    rm -f "$TMP_FILE" "$TEST_YAML" "$TEST_LOG"
    _err "无法为临时 provider 生成校验配置"
    exit 1
fi
if ! SAFE_PATHS="$(dirname "$TMP_FILE")" "$CORE" -t -d /etc/nikki \
        -f "$TEST_YAML" >"$TEST_LOG" 2>&1; then
    tail -n 20 "$TEST_LOG" >&2
    rm -f "$TMP_FILE" "$TEST_YAML" "$TEST_LOG"
    _err "mihomo 配置校验失败，未切换透明代理"
    exit 1
fi
rm -f "$TEST_YAML" "$TEST_LOG"

cp "$TMP_FILE" "$PROVIDER_PATH"
chmod 600 "$PROVIDER_PATH"
rm -f "$TMP_FILE"
_ok "订阅内容已通过 mihomo 校验并写入 provider 缓存"

# ─── 步骤 2：将真实 URL 写入 YAML（启用 mihomo 24h 自动更新）
_step "2: 更新 YAML proxy-provider URL（启用自动更新）"

URL_ESC=$(printf '%s' "$SUB_URL" | sed -e 's/\\/\\\\/g' -e 's/&/\\&/g' -e 's/|/\\|/g')

# Only replace the provider URL inside the cc-auto block.
sed -i "/^  cc-auto:[[:space:]]*$/,/^[a-zA-Z_][a-zA-Z0-9_-]*:/ {
    s|^    url:.*$|    url: \"${URL_ESC}\"|
}" "$YAML_CFG"
if ! grep -Fq "url: \"$SUB_URL\"" "$YAML_CFG"; then
    _err "YAML proxy-provider URL 写入失败"
    exit 1
fi
_ok "YAML proxy-provider URL 已更新（使用最终生效地址）"
_info "mihomo 将每 86400 秒（24h）自动拉取最新节点"

if grep -Fq 'sub-placeholder-7f3a9c.invalid' "$YAML_CFG"; then
    SUB_DOMAIN=$(printf '%s' "$SUB_URL" | sed -e 's|^[a-zA-Z][a-zA-Z0-9+.-]*://||' -e 's|/.*$||' -e 's|:.*$||')
    if [ -n "$SUB_DOMAIN" ]; then
        sed -i "s|sub-placeholder-7f3a9c\.invalid|${SUB_DOMAIN}|g" "$YAML_CFG"
        _ok "订阅域名 ${SUB_DOMAIN} DNS → .7（nameserver-policy / fake-ip-filter）"
    fi
fi

# ─── 步骤 3：互斥切换并启动 Nikki ─────────────────────────
_step "3: 启用并启动 Nikki"

_info "停止并禁用其他透明代理..."
for service in openclash homeproxy dae; do
    if [ -x "/etc/init.d/$service" ]; then
        "/etc/init.d/$service" stop >/dev/null 2>&1 || {
            _err "无法停止 $service"
            exit 1
        }
        "/etc/init.d/$service" disable >/dev/null 2>&1 || true
    fi
done
if uci -q get openclash.config >/dev/null 2>&1; then
    uci set openclash.config.enable='0'
    uci commit openclash
fi
if uci -q get dae.config >/dev/null 2>&1; then
    uci set dae.config.enabled='0'
    uci commit dae
fi

_info "写入当前版本 Nikki UCI 配置..."
uci set nikki.config.enabled='1'
uci set nikki.config.profile='file:nikki-config.yaml'
uci -q delete nikki.config.profile_name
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
UCI_API_SECRET=$(uci -q get nikki.mixin.api_secret 2>/dev/null || true)
if [ -n "$UCI_API_SECRET" ]; then
    API_SECRET="$UCI_API_SECRET"
else
    uci set nikki.mixin.api_secret="$API_SECRET"
fi
uci set nikki.mixin=mixin
uci set nikki.mixin.log_level='warning'
uci set nikki.mixin.mode='rule'
uci set nikki.mixin.ipv6='1'
uci set nikki.mixin.unify_delay='1'
uci set nikki.mixin.tcp_concurrent='0'
uci set nikki.mixin.api_listen='127.0.0.1:9091'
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
uci commit nikki

_info "设置 Nikki 开机自启..."
/etc/init.d/nikki enable 2>/dev/null || true

_info "启动 Nikki（mihomo 内核加载中，约需 5-15 秒）..."
if /etc/init.d/nikki status 2>/dev/null | grep -q "running"; then
    if ! /etc/init.d/nikki restart; then
        _err "Nikki 重启命令失败，请查看 logread"
        exit 1
    fi
elif ! /etc/init.d/nikki start; then
    _err "Nikki 启动命令失败，请查看 logread"
    exit 1
fi
NIKKI_RUNNING=0
for _try in 1 2 3 4 5 6 7 8 9 10; do
    if /etc/init.d/nikki status 2>/dev/null | grep -q "running"; then
        NIKKI_RUNNING=1
        break
    fi
    sleep 2
done
if [ "$NIKKI_RUNNING" -ne 1 ]; then
    _err "Nikki 未进入运行状态，请查看 logread"
    exit 1
fi

_info "核验 cc-auto provider 实际节点..."
PROVIDER_JSON="/tmp/nk_setup_provider_$$.json"
API_COUNT=0
for _try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if curl -fsS -m 5 -H "Authorization: Bearer $API_SECRET" \
            -o "$PROVIDER_JSON" "http://127.0.0.1:9091/providers/proxies/cc-auto" 2>/dev/null; then
        API_COUNT=$(jsonfilter -i "$PROVIDER_JSON" -e '@.proxies[*].name' 2>/dev/null | wc -l | tr -d '[:space:]')
        case "$API_COUNT" in
            ''|*[!0-9]*) API_COUNT=0 ;;
        esac
        [ "$API_COUNT" -gt 0 ] && break
    fi
    sleep 2
done
rm -f "$PROVIDER_JSON"
if [ "$API_COUNT" -eq 0 ]; then
    _err "Nikki 已运行，但 cc-auto 未加载有效节点，请查看 logread"
    exit 1
fi
PROXY_COUNT="$API_COUNT"
_ok "Nikki 运行正常，cc-auto 已加载 $PROXY_COUNT 条节点"

# ─── 完成 ────────────────────────────────────────────────
SUCCESS=1
ROUTER_IP=$(uci get network.lan.ipaddr 2>/dev/null || echo '172.16.3.18')

echo ""
echo "================================================"
echo "  配置完成！"
echo "================================================"
echo "  节点数量   : $PROXY_COUNT"
echo "  自动更新   : 每 24 小时（mihomo 内核原生）"
echo "  控制面板   : http://${ROUTER_IP}:9091/ui/"
echo "  运行状态   : 已运行，provider 节点核验通过"
echo ""
echo "  切换回 OpenClash：/root/setup-openclash.sh"
echo "================================================"
echo ""

