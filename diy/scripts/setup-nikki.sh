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

_info "订阅 URL: $SUB_URL"

# ─── 步骤 1：下载订阅节点到 proxy-provider 缓存 ──────────
_step "1: 下载并校验订阅节点"

mkdir -p "$(dirname "$PROVIDER_PATH")"
TMP_FILE="/tmp/nk_setup_$$.yaml"

_info "正在下载（-L 跟随跳转，机场迁移也能拿到最终地址）..."
CURL_ERR="/tmp/nk_setup_err.$$"
EFFECTIVE_URL=""
if ! EFFECTIVE_URL=$(curl -fsSL --connect-timeout 30 --max-time 120 \
        -w '%{url_effective}' -o "$TMP_FILE" "$SUB_URL" 2>"$CURL_ERR"); then
    rm -f "$TMP_FILE" "$CURL_ERR"
    _err "下载失败，请检查："
    echo "        1. 路由器当前能否上网（Nikki/OpenClash 均未启动时应可直接上网）"
    echo "        2. 订阅 URL 是否正确"
    echo "        3. 手动测试：curl -v '$SUB_URL'"
    exit 1
fi
rm -f "$CURL_ERR"
# 以最终生效 URL 为准：机场迁移时旧地址会 301 到新域名，
# mihomo 的 provider 拉取不跟随跳转（报 EOF），必须写入最终地址。
[ -n "$EFFECTIVE_URL" ] && SUB_URL="$EFFECTIVE_URL"
_info "最终订阅地址: $SUB_URL"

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

URL_ESC=$(printf '%s' "$SUB_URL" | sed 's/[\\&|]/\\\\&/g')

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

