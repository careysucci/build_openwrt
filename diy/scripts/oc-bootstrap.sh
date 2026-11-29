#!/bin/sh
# =============================================================
# oc-bootstrap.sh — First-time OpenClash setup helper
# Installed at: /usr/lib/wyhome/oc-bootstrap.sh
#
# Usage:
#   oc-bootstrap.sh <subscription_url>
#
# What it does:
#   Downloads Clash YAML, plain share links, or a Base64 share-link list
#   and saves it as the proxy-provider cache file that mihomo reads.
#   OpenClash must be DISABLED while running this (default on first boot).
#
# After running, enable OpenClash:
#   uci set openclash.config.enable=1 && uci commit openclash
#   /etc/init.d/openclash enable && /etc/init.d/openclash start
# =============================================================

PROVIDER_PATH="/etc/openclash/config/providers/cc-auto.yaml"
RUNTIME_PROVIDER_PATH="/etc/openclash/proxy_provider/cc-auto.yaml"
SUB_URL="${1:-}"
STATE_DIR=$(mktemp -d /tmp/oc-bootstrap.XXXXXX)
HOSTS_PINNED=0

on_exit() {
    local rc="$?"
    trap - EXIT HUP INT TERM
    if [ "$HOSTS_PINNED" -eq 1 ] && [ -f "$STATE_DIR/hosts.bak" ]; then
        if ! cp -f "$STATE_DIR/hosts.bak" /etc/hosts; then
            echo "WARNING: hosts backup retained at $STATE_DIR/hosts.bak" >&2
            [ "$rc" -ne 0 ] || rc=1
            exit "$rc"
        fi
    fi
    rm -rf "$STATE_DIR"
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

_print_usage() {
    echo "Usage: $0 <subscription_url>"
    echo ""
    echo "Example:"
    echo "  $0 'https://your-airport.com/api/subscribe?token=xxx'"
    echo ""
    echo "Requirements:"
    echo "  - OpenClash must be DISABLED (it is by default on first boot)"
    echo "  - The subscription must be Clash YAML, plain share links, or Base64 share links"
    echo "  - Some providers need ?client_type=clash or similar parameter"
    echo ""
    echo "After running this script, enable OpenClash:"
    echo "  uci set openclash.config.enable=1 && uci commit openclash"
    echo "  /etc/init.d/openclash enable && /etc/init.d/openclash start"
    echo ""
    echo "Alternatively, use OpenClash UI → 订阅设置 to manage subscriptions,"
    echo "then set the subscription to enabled and restart OpenClash."
}

if [ -z "$SUB_URL" ]; then
    _print_usage
    exit 1
fi

# Check if OpenClash is running (warn but don't abort)
if /etc/init.d/openclash status 2>/dev/null | grep -q "running"; then
    echo "[oc-bootstrap] WARNING: OpenClash appears to be running."
    echo "[oc-bootstrap] Stop it first to avoid race conditions:"
    echo "  /etc/init.d/openclash stop"
    echo "[oc-bootstrap] Continuing anyway..."
    echo ""
fi

echo "[oc-bootstrap] Subscription URL received (sensitive parameters hidden)"
echo "[oc-bootstrap] Target: $PROVIDER_PATH"
echo "[oc-bootstrap] Resolving subscription host through public DNS..."
if ! pin_subscription_hosts "$SUB_URL"; then
    echo "[oc-bootstrap] ERROR: Unable to resolve the subscription host."
    exit 1
fi
echo ""

mkdir -p "$(dirname "$PROVIDER_PATH")"

TMP_FILE="/tmp/oc_bootstrap_$$.yaml"

if ! curl -fsSL --compressed --retry 3 --retry-all-errors --retry-delay 2 \
        --connect-timeout 30 --max-time 120 "$SUB_URL" -o "$TMP_FILE"; then
    rm -f "$TMP_FILE"
    echo "[oc-bootstrap] ERROR: Download failed after retries."
    echo "  Check direct network connectivity, DNS and the subscription URL."
    exit 1
fi

# mihomo accepts Clash YAML as well as plain or Base64 share-link lists.
if grep -q "^proxies:" "$TMP_FILE" 2>/dev/null; then
    PROXY_COUNT=$(grep -c "^  - " "$TMP_FILE" 2>/dev/null || true)
else
    NODE_PARSER="/usr/share/openclash/openclash_sub_parser.lua"
    if ! command -v lua >/dev/null 2>&1 || [ ! -r "$NODE_PARSER" ]; then
        rm -f "$TMP_FILE"
        echo "[oc-bootstrap] ERROR: OpenClash share-link parser is unavailable."
        exit 1
    fi
    PROXY_COUNT=$(lua "$NODE_PARSER" "$TMP_FILE" 2>/dev/null | wc -l | tr -d '[:space:]')
fi
case "$PROXY_COUNT" in
    ''|*[!0-9]*) PROXY_COUNT=0 ;;
esac
if [ "$PROXY_COUNT" -eq 0 ]; then
    rm -f "$TMP_FILE"
    echo "[oc-bootstrap] ERROR: No supported proxy nodes found in the subscription."
    exit 1
fi

cp "$TMP_FILE" "$PROVIDER_PATH"
mkdir -p "$(dirname "$RUNTIME_PROVIDER_PATH")"
cp "$TMP_FILE" "$RUNTIME_PROVIDER_PATH"
chmod 600 "$PROVIDER_PATH" "$RUNTIME_PROVIDER_PATH"
rm -f "$TMP_FILE"
echo "[oc-bootstrap] ✓ Success: $PROXY_COUNT node entries imported"
echo "[oc-bootstrap] ✓ Provider file saved: $PROVIDER_PATH"
echo ""
echo "Now enable and start OpenClash:"
echo "  uci set openclash.config.enable=1 && uci commit openclash"
echo "  /etc/init.d/openclash enable && /etc/init.d/openclash start"
echo ""
echo "Then open the OpenClash dashboard to verify nodes appear:"
echo "  http://$(uci get network.lan.ipaddr 2>/dev/null || echo '172.16.3.18'):9090/ui/"

