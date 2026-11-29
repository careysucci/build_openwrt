#!/bin/sh
# =============================================================
# /root/setup-openclash.sh — OpenClash 一键首次配置脚本
#
# 用法：
#   ./setup-openclash.sh <Clash格式订阅URL>
# 或直接运行（无参数时交互输入）：
#   ./setup-openclash.sh
#
# 完成的工作：
#   1. 下载订阅节点写入 proxy-provider 缓存（立即生效）
#   2. 将真实订阅 URL 写入 YAML（mihomo 每 24h 自动更新）
#   3. 启用并启动 OpenClash
#
# 说明：
#   - OpenClash 出厂默认禁用，首次刷机后直接上网不受影响
#   - 运行本脚本后 OpenClash 接管流量，所有外网经代理走
#   - 自动更新由 mihomo 内核处理，无需 OpenClash UI 订阅管理
# =============================================================

YAML_CFG="/etc/openclash/config/clash-all-noicon-clash.yaml"
PROVIDER_PATH="/etc/openclash/config/providers/cc-auto.yaml"
RUNTIME_PROVIDER_PATH="/etc/openclash/proxy_provider/cc-auto.yaml"
CORE="/etc/openclash/core/clash_meta"
NODE_PARSER="/usr/share/openclash/openclash_sub_parser.lua"
PLACEHOLDER_URL="http://127.0.0.1:11111/subscription"
FIRST_RUN=0   # 首次配置标志：1=执行热重载使订阅自愈配置生效（步骤 4）
API_SECRET="oc_6Qf9v2LmP8xT4rN1kY7sDz3aH5uWc"   # 与 yaml 中 secret 一致

# ─── 颜色输出（busybox ash 兼容）────────────────────────────
_ok()   { echo "  [✓] $*"; }
_err()  { echo "  [✗] ERROR: $*" >&2; }
_info() { echo "  [·] $*"; }
_step() { echo ""; echo "── 步骤 $* ──────────────────────────────────────────"; }

echo ""
echo "================================================"
echo "  OpenClash 首次配置脚本"
echo "================================================"

# ─── 获取订阅 URL ─────────────────────────────────────────
SUB_URL="${1:-}"
if [ -z "$SUB_URL" ]; then
    echo ""
    echo "请输入你的 Clash 格式订阅 URL:"
    echo "（提示：URL 应返回含 'proxies:' 列表的 YAML，"
    echo "       如需 Clash 格式可在 URL 末尾加 ?client_type=clash 或 &flag=clash）"
    echo ""
    printf "订阅 URL > "
    read -r SUB_URL
fi

if [ -z "$SUB_URL" ]; then
    _err "订阅 URL 不能为空"
    exit 1
fi

_info "订阅 URL: $SUB_URL"

# ─── 步骤 0：停止 Nikki（与 OpenClash 互斥）─────────────
# 二者共享同一组端口（tproxy/mixed/http/socks），不能同时运行。
if [ -f /etc/init.d/nikki ]; then
    _NIKKI_RUNNING=0
    /etc/init.d/nikki status 2>/dev/null | grep -q "running" && _NIKKI_RUNNING=1
    if [ "$_NIKKI_RUNNING" -eq 1 ] || \
       [ "$(uci -q get nikki.config.enabled 2>/dev/null)" = "1" ]; then
        _info "检测到 Nikki 运行中，停止并禁用..."
        /etc/init.d/nikki stop 2>/dev/null || true
        /etc/init.d/nikki disable 2>/dev/null || true
        uci set nikki.config.enabled=0 2>/dev/null || true
        uci commit nikki 2>/dev/null || true
        _ok "Nikki 已停止并禁用开机自启"
    fi
fi
# ─── 步骤 1：下载订阅节点到 proxy-provider 缓存 ──────────
_step "1: 下载订阅节点"

mkdir -p "$(dirname "$PROVIDER_PATH")"
TMP_FILE="/tmp/oc_setup_$$.yaml"

_info "正在下载（-L 跟随跳转，机场迁移也能拿到最终地址）..."
CURL_ERR="/tmp/oc_setup_err.$$"
EFFECTIVE_URL=""
if ! EFFECTIVE_URL=$(curl -fsSL --connect-timeout 30 --max-time 120 \
        -w '%{url_effective}' -o "$TMP_FILE" "$SUB_URL" 2>"$CURL_ERR"); then
    rm -f "$TMP_FILE" "$CURL_ERR"
    _err "下载失败，请检查："
    echo "        1. 路由器当前能否上网（OpenClash 未启动时应可直接上网）"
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
if grep -q "^proxies:" "$TMP_FILE" 2>/dev/null; then
    PROXY_COUNT=$(grep -c "^  - " "$TMP_FILE" 2>/dev/null || true)
else
    if ! command -v lua >/dev/null 2>&1 || [ ! -r "$NODE_PARSER" ]; then
        rm -f "$TMP_FILE"
        _err "OpenClash 分享链接解析器不可用"
        exit 1
    fi
    PROXY_COUNT=$(lua "$NODE_PARSER" "$TMP_FILE" 2>/dev/null | wc -l | tr -d '[:space:]')
fi
case "$PROXY_COUNT" in
    ''|*[!0-9]*) PROXY_COUNT=0 ;;
esac
if [ "$PROXY_COUNT" -eq 0 ]; then
    rm -f "$TMP_FILE"
    _err "订阅中未找到受支持的代理节点"
    exit 1
fi

# Validate the actual downloaded provider before replacing the working cache.
if [ ! -f "$YAML_CFG" ] || [ ! -x "$CORE" ]; then
    rm -f "$TMP_FILE"
    _err "缺少 OpenClash YAML 或 mihomo 内核"
    exit 1
fi
TEST_YAML="/tmp/oc_setup_test_$$.yaml"
TEST_LOG="/tmp/oc_setup_test_$$.log"
cp "$YAML_CFG" "$TEST_YAML"
sed -i "s|path: \"$PROVIDER_PATH\"|path: \"$TMP_FILE\"|" "$TEST_YAML"
if ! grep -Fq "path: \"$TMP_FILE\"" "$TEST_YAML"; then
    rm -f "$TMP_FILE" "$TEST_YAML" "$TEST_LOG"
    _err "无法为临时 provider 生成校验配置"
    exit 1
fi
if ! SAFE_PATHS="$(dirname "$TMP_FILE")" "$CORE" -t -d /etc/openclash \
        -f "$TEST_YAML" >"$TEST_LOG" 2>&1; then
    tail -n 20 "$TEST_LOG" >&2
    rm -f "$TMP_FILE" "$TEST_YAML" "$TEST_LOG"
    _err "mihomo 配置校验失败，未启动 OpenClash"
    exit 1
fi
rm -f "$TEST_YAML" "$TEST_LOG"

cp "$TMP_FILE" "$PROVIDER_PATH"
mkdir -p "$(dirname "$RUNTIME_PROVIDER_PATH")"
cp "$TMP_FILE" "$RUNTIME_PROVIDER_PATH"
chmod 600 "$PROVIDER_PATH" "$RUNTIME_PROVIDER_PATH"
rm -f "$TMP_FILE"
_ok "节点缓存已写入：$PROVIDER_PATH（共 $PROXY_COUNT 条节点）"

# ─── 步骤 2：将真实 URL 写入 YAML（启用 mihomo 24h 自动更新）
_step "2: 更新 YAML proxy-provider URL（启用自动更新）"

if [ ! -f "$YAML_CFG" ]; then
    _err "找不到配置文件：$YAML_CFG"
    echo "        可能固件未正确打包，跳过此步骤"
else
    # 转义 URL 中对 sed 替换部分有特殊含义的字符：\ 和 &
    URL_ESC=$(printf '%s' "$SUB_URL" | sed 's/[\\&|]/\\\\&/g')

    if grep -Fq "url: \"$PLACEHOLDER_URL\"" "$YAML_CFG"; then
        FIRST_RUN=1
    fi

    # 仅修改 cc-auto 块内四空格缩进的 provider URL，不影响 health-check 或其他 provider。
    sed -i "/^  cc-auto:[[:space:]]*$/,/^[a-zA-Z_][a-zA-Z0-9_-]*:/ {
        s|^    url:.*$|    url: \"${URL_ESC}\"|
    }" "$YAML_CFG"
    if ! grep -Fq "url: \"$SUB_URL\"" "$YAML_CFG"; then
        _err "YAML proxy-provider URL 写入失败"
        exit 1
    fi
    _ok "YAML proxy-provider URL 已更新（使用最终生效地址）"
    _info "mihomo 将每 86400 秒（24h）自动拉取最新节点"

    if [ "$FIRST_RUN" -eq 1 ]; then
        SUB_DOMAIN=$(printf '%s' "$SUB_URL" | sed -e 's|^[a-zA-Z][a-zA-Z0-9+.-]*://||' -e 's|/.*$||' -e 's|:.*$||')
        if [ -n "$SUB_DOMAIN" ]; then
            sed -i "s|sub-placeholder-7f3a9c\.invalid|${SUB_DOMAIN}|g" "$YAML_CFG"
            _ok "订阅域名 ${SUB_DOMAIN} DNS → .7（nameserver-policy / fake-ip-filter）"
        fi
    fi
fi

# ─── 步骤 3：启用并启动 OpenClash ────────────────────────
_step "3: 启用并启动 OpenClash"

_info "停止并禁用其他透明代理..."
for service in homeproxy dae; do
    if [ -x "/etc/init.d/$service" ]; then
        "/etc/init.d/$service" stop >/dev/null 2>&1 || {
            _err "无法停止 $service"
            exit 1
        }
        "/etc/init.d/$service" disable >/dev/null 2>&1 || true
    fi
done
if uci -q get dae.config >/dev/null 2>&1; then
    uci set dae.config.enabled='0'
    uci commit dae
fi

_info "写入 UCI 配置..."
uci set openclash.config.enable=1
uci commit openclash

_info "设置 OpenClash 开机自启..."
/etc/init.d/openclash enable 2>/dev/null || true

_info "启动 OpenClash（mihomo 内核加载中，约需 5-15 秒）..."
rm -f /tmp/openclash.change
if /etc/init.d/openclash status 2>/dev/null | grep -q "running"; then
    if ! /etc/init.d/openclash restart; then
        _err "OpenClash 重启命令失败，请查看 /tmp/openclash.log"
        exit 1
    fi
elif ! /etc/init.d/openclash start; then
    _err "OpenClash 启动命令失败，请查看 /tmp/openclash.log"
    exit 1
fi
OPENCLASH_RUNNING=0
for _try in 1 2 3 4 5 6 7 8 9 10; do
    if /etc/init.d/openclash status 2>/dev/null | grep -q "running"; then
        OPENCLASH_RUNNING=1
        break
    fi
    sleep 2
done
if [ "$OPENCLASH_RUNNING" -ne 1 ]; then
    _err "OpenClash 未进入运行状态，请查看 /tmp/openclash.log"
    exit 1
fi
_ok "OpenClash 已进入运行状态"

# ─── 步骤 4（仅首次）：让订阅自愈配置生效 ────────────────────
# 设计（2026-10 实测修订）：firstboot 块不再删除——
#   · cc-auto 保持 proxy: DIRECT：机场订阅端点国内可直达，直连拉取永不依赖节点存活；
#   · 订阅域名保持 DNS → .7：无节点时也能解析（.6 上游经代理 → 节点全灭即解析死锁）。
#   代价：若某机场订阅端点必须经代理才能访问，需手动删掉 proxy: DIRECT 行。
# 此步仅热重载，让步骤 2 写入的 nameserver-policy / fake-ip-filter 生效。
if [ "$FIRST_RUN" -eq 1 ]; then
    _step "4: 热重载使订阅自愈配置生效（DIRECT 拉取 + .7 解析）"
    _info "订阅通道已固化：DIRECT 下载 + .7 解析，节点全灭时也能自愈拉新节点"
    sleep 3
    _RELOADED=0
    for _try in 1 2 3 4 5; do
        if curl -fsS -m 5 -X PUT \
            -H "Authorization: Bearer $API_SECRET" \
            -H "Content-Type: application/json" \
            -d "{\"path\":\"$YAML_CFG\"}" \
            "http://127.0.0.1:9090/configs?force=true" >/dev/null 2>&1; then
            _RELOADED=1
            break
        fi
        sleep 10
    done
    if [ "$_RELOADED" -eq 1 ]; then
        _ok "mihomo 已热重载，订阅自愈配置生效"
    else
        _info "热重载未响应，执行 OpenClash restart 使配置生效..."
        /etc/init.d/openclash restart
        _ok "OpenClash 已重启，订阅自愈配置生效"
    fi
fi

# ─── 完成 ────────────────────────────────────────────────
ROUTER_IP=$(uci get network.lan.ipaddr 2>/dev/null || echo '172.16.3.18')

echo ""
echo "================================================"
echo "  配置完成！"
echo "================================================"
echo "  节点数量   : $PROXY_COUNT"
echo "  自动更新   : 每 24 小时（mihomo 内核原生）"
echo "  控制面板   : http://${ROUTER_IP}:9090/ui/"
echo ""
echo "  等待 10-15 秒后在控制面板查看节点是否已加载。"
echo "  如节点未出现，运行：/etc/init.d/openclash status"
echo ""
echo "  切换到 Nikki：/root/setup-nikki.sh"
echo "================================================"
echo ""


