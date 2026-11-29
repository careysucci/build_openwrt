#!/bin/sh
set -eu

SUB_URL="${1:-}"
case "$SUB_URL" in
    http://*|https://*) ;;
    *)
        echo "用法：$0 'https://你的订阅地址'" >&2
        exit 2
        ;;
esac
case "$SUB_URL" in
    *'
'*|*''*)
        echo "错误：订阅地址包含非法换行。" >&2
        exit 2
        ;;
esac

command -v uci >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 && \
    command -v nslookup >/dev/null 2>&1 && command -v sed >/dev/null 2>&1 && \
    command -v awk >/dev/null 2>&1 && command -v grep >/dev/null 2>&1 && \
    command -v mktemp >/dev/null 2>&1 && command -v pidof >/dev/null 2>&1 || {
    echo "错误：缺少 uci、curl、nslookup、sed、awk、grep、mktemp 或 pidof。" >&2
    exit 1
}
for executable in /etc/init.d/dae /usr/bin/dae; do
    [ -x "$executable" ] || {
        echo "错误：缺少可执行文件 $executable。" >&2
        exit 1
    }
done
[ -f /etc/dae/config.dae ] || {
    echo "错误：缺少 /etc/dae/config.dae。" >&2
    exit 1
}
[ -f /etc/config/dae ] && uci -q get dae.config >/dev/null 2>&1 || {
    echo "错误：dae UCI 尚未初始化。" >&2
    exit 1
}

STATE_DIR=$(mktemp -d /tmp/setup-dae.XXXXXX)
TRANSACTION_STARTED=0
SUCCESS=0
HOSTS_PINNED=0
INSTALL_TMP=''

service_running() {
    case "$1" in
        openclash|nikki) "/etc/init.d/$1" status 2>/dev/null | grep -q 'running' ;;
        *) "/etc/init.d/$1" running >/dev/null 2>&1 ;;
    esac
}

print_dae_log() {
    [ -f /var/log/dae/dae.log ] || return 0
    tail -n 20 /var/log/dae/dae.log | \
        sed 's#https\?://[^[:space:]]*#<URL>#g' >&2
}

save_service_state() {
    local service="$1" init_script="/etc/init.d/$1"
    [ -x "$init_script" ] || return 0
    if "$init_script" enabled >/dev/null 2>&1; then
        echo 1 > "$STATE_DIR/$service.enabled"
    else
        echo 0 > "$STATE_DIR/$service.enabled"
    fi
    if service_running "$service"; then
        echo 1 > "$STATE_DIR/$service.running"
    else
        echo 0 > "$STATE_DIR/$service.running"
    fi
}

restore_service() {
    local service="$1" init_script="/etc/init.d/$1" enabled running
    [ -x "$init_script" ] || return 0
    if [ ! -f "$STATE_DIR/$service.enabled" ] || [ ! -f "$STATE_DIR/$service.running" ]; then
        echo "警告：$service 的原服务状态文件缺失，无法恢复该服务。" >&2
        return 1
    fi
    enabled=$(cat "$STATE_DIR/$service.enabled") || return 1
    running=$(cat "$STATE_DIR/$service.running") || return 1
    if [ "$enabled" = '1' ]; then
        "$init_script" enable >/dev/null 2>&1 || return 1
    else
        "$init_script" disable >/dev/null 2>&1 || return 1
    fi
    if [ "$running" = '1' ]; then
        "$init_script" restart >/dev/null 2>&1 || return 1
    else
        "$init_script" stop >/dev/null 2>&1 || return 1
    fi
}

save_uci_state() {
    local service="$1"
    if [ -f "/etc/config/$service" ]; then
        cp -f "/etc/config/$service" "$STATE_DIR/$service.uci"
        chmod 600 "$STATE_DIR/$service.uci"
        : > "$STATE_DIR/$service.uci.present"
    else
        : > "$STATE_DIR/$service.uci.absent"
    fi
}

restore_uci() {
    local service="$1"
    uci -q revert "$service" >/dev/null 2>&1 || true
    if [ -f "$STATE_DIR/$service.uci.present" ]; then
        if [ ! -f "$STATE_DIR/$service.uci" ]; then
            echo "警告：$service 的原 UCI 备份缺失。" >&2
            return 1
        fi
        cp -f "$STATE_DIR/$service.uci" "/etc/config/$service" || return 1
    elif [ -f "$STATE_DIR/$service.uci.absent" ]; then
        rm -f "/etc/config/$service" || return 1
    else
        echo "警告：$service 的 UCI 存在性状态缺失，未改动其当前 UCI 文件。" >&2
        return 1
    fi
}

on_exit() {
    local rc="$?" rollback_failed=0 config_restored=0 service
    trap - EXIT HUP INT TERM
    if [ -n "$INSTALL_TMP" ]; then
        rm -f "$INSTALL_TMP" 2>/dev/null || true
    fi
    if [ "$HOSTS_PINNED" -eq 1 ] && [ -f "$STATE_DIR/hosts.bak" ]; then
        if cp -f "$STATE_DIR/hosts.bak" /etc/hosts; then
            HOSTS_PINNED=0
        else
            echo "警告：/etc/hosts 未恢复，备份在 $STATE_DIR/hosts.bak。" >&2
            rollback_failed=1
            SUCCESS=0
            rc=1
        fi
    fi
    if [ "$SUCCESS" -eq 1 ] || [ "$TRANSACTION_STARTED" -eq 0 ]; then
        if [ "$rollback_failed" -eq 0 ]; then
            rm -rf "$STATE_DIR"
        fi
        exit "$rc"
    fi

    echo "正在回滚 dae 配置及原代理服务状态……" >&2
    set +e
    /etc/init.d/dae stop >/dev/null 2>&1
    if [ -f "$STATE_DIR/dae.config" ]; then
        if cp -f "$STATE_DIR/dae.config" /etc/dae/config.dae && chmod 600 /etc/dae/config.dae; then
            config_restored=1
        else
            echo "警告：/etc/dae/config.dae 恢复失败。" >&2
            rollback_failed=1
        fi
    else
        echo "警告：原 dae 配置备份缺失，无法恢复 /etc/dae/config.dae。" >&2
        rollback_failed=1
    fi
    for service in dae openclash nikki homeproxy; do
        restore_uci "$service" || {
            echo "警告：$service 的 UCI 配置未完全恢复。" >&2
            rollback_failed=1
        }
    done

    if [ "$config_restored" -eq 1 ]; then
        restore_service dae || {
            echo "警告：dae 的原启用或运行状态恢复失败。" >&2
            rollback_failed=1
        }
    else
        /etc/init.d/dae disable >/dev/null 2>&1
        rollback_failed=1
    fi
    for service in openclash nikki homeproxy; do
        restore_service "$service" || {
            echo "警告：$service 的原启用或运行状态恢复失败。" >&2
            rollback_failed=1
        }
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

cp -f /etc/dae/config.dae "$STATE_DIR/dae.config"
chmod 600 "$STATE_DIR/dae.config"
for service in dae openclash nikki homeproxy; do
    save_service_state "$service"
    save_uci_state "$service"
done
TRANSACTION_STARTED=1

for service in dae openclash nikki homeproxy; do
    init_script="/etc/init.d/$service"
    if [ -x "$init_script" ] && service_running "$service"; then
        "$init_script" stop >/dev/null 2>&1 || {
            echo "错误：无法停止正在运行的 $service。" >&2
            exit 1
        }
    fi
done

# 旧透明代理停用时再直连公共 DNS，避免订阅解析被旧分流或 DNS 劫持影响。
pin_subscription_hosts() {
    local url="$1" host ip redirect server redirects=0
    cp -f /etc/hosts "$STATE_DIR/hosts.bak" || return 1
    chmod 600 "$STATE_DIR/hosts.bak" || return 1
    HOSTS_PINNED=1
    while [ "$redirects" -le 4 ]; do
        host=$(printf '%s' "$url" | sed -n 's|^https\?://\([^/:?#]*\).*|\1|p')
        [ -n "$host" ] || return 1
        case "$host" in
            *[!A-Za-z0-9._-]*) return 1 ;;
        esac
        case "$host" in
            *[!0-9.]*)
                ip=''
                for server in 223.5.5.5 119.29.29.29; do
                    ip=$(nslookup "$host" "$server" 2>/dev/null | \
                        awk -v server="$server" '$1 == "Address:" && $2 != server && $2 != server ":53" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')
                    [ -n "$ip" ] && break
                done
                [ -n "$ip" ] || return 1
                printf '%s %s\n' "$ip" "$host" >> /etc/hosts || return 1
                ;;
        esac
        redirect=$(curl -fsS --compressed -o /dev/null -w '%{redirect_url}' \
            --connect-timeout 10 --max-time 60 "$url" 2>/dev/null) || return 1
        [ -n "$redirect" ] || return 0
        [ "$redirects" -lt 4 ] || return 0
        url="$redirect"
        redirects=$((redirects + 1))
    done
    return 0
}

echo "正在通过公共 DNS 解析订阅域名……"
if ! pin_subscription_hosts "$SUB_URL"; then
    echo "错误：无法解析订阅域名或跟踪重定向，请检查网络。" >&2
    exit 1
fi

# 订阅内容及含令牌的地址均不输出；仅保留临时下载用于非空检查。
download_ok=0
EFFECTIVE_URL=''
for attempt in 1 2 3; do
    rm -f "$STATE_DIR/subscription.download"
    EFFECTIVE_URL=$(curl -fsSL --compressed --connect-timeout 10 --max-time 60 \
        -w '%{url_effective}' -o "$STATE_DIR/subscription.download" "$SUB_URL" 2>/dev/null) && \
        [ -s "$STATE_DIR/subscription.download" ] && download_ok=1 || download_ok=0
    if [ "$download_ok" -eq 1 ]; then
        chmod 600 "$STATE_DIR/subscription.download"
        [ -z "$EFFECTIVE_URL" ] || SUB_URL="$EFFECTIVE_URL"
        break
    fi
    if [ "$attempt" -lt 3 ]; then
        echo "订阅下载失败（第 $attempt/3 次），5 秒后重试……"
        sleep 5
    fi
done
if [ "$download_ok" -ne 1 ]; then
    echo "错误：订阅下载失败或内容为空（已尝试 3 次）。" >&2
    exit 1
fi

MY_SUB_COUNT=$(sed -n '/^[[:space:]]*subscription[[:space:]]*{[[:space:]]*$/,/^[[:space:]]*}[[:space:]]*$/p' \
    "$STATE_DIR/dae.config" | grep -c '^[[:space:]]*my_sub[[:space:]]*:' || true)
if [ "$MY_SUB_COUNT" -ne 1 ]; then
    echo "错误：subscription 块中必须且只能有一个 my_sub 配置项。" >&2
    exit 1
fi
ESCAPED_URL=$(printf '%s' "$SUB_URL" | sed 's/[\\&|]/\\&/g')
if ! sed "/^[[:space:]]*subscription[[:space:]]*{[[:space:]]*$/,/^[[:space:]]*}[[:space:]]*$/ s|^\([[:space:]]*my_sub:[[:space:]]*'\)[^']*\('.*\)$|\1$ESCAPED_URL\2|" \
    "$STATE_DIR/dae.config" > "$STATE_DIR/candidate.dae" 2>/dev/null; then
    echo "错误：无法生成 dae 候选配置。" >&2
    exit 1
fi
chmod 600 "$STATE_DIR/candidate.dae"
if ! /usr/bin/dae validate -c "$STATE_DIR/candidate.dae" >"$STATE_DIR/dae.validate.log" 2>&1; then
    sed -n '1,20p' "$STATE_DIR/dae.validate.log" | \
        sed 's#https\?://[^[:space:]]*#<URL>#g' >&2
    echo "错误：dae 候选配置校验失败，未替换现有配置。" >&2
    exit 1
fi

if /etc/init.d/dae running >/dev/null 2>&1; then
    /etc/init.d/dae stop >/dev/null 2>&1 || {
        echo "错误：无法停止旧 dae。" >&2
        exit 1
    }
fi
# 同目录 rename 才是原子替换，不能直接从 /tmp 跨文件系统 mv。
INSTALL_TMP=$(mktemp /etc/dae/.config.dae.setup.XXXXXX)
cp -f "$STATE_DIR/candidate.dae" "$INSTALL_TMP"
chmod 600 "$INSTALL_TMP"
mv -f "$INSTALL_TMP" /etc/dae/config.dae
INSTALL_TMP=''

uci set dae.config.enabled=1
uci commit dae
for service in openclash nikki homeproxy; do
    init_script="/etc/init.d/$service"
    if [ -x "$init_script" ]; then
        "$init_script" stop >/dev/null 2>&1 || {
            echo "错误：无法停止 $service。" >&2
            exit 1
        }
        "$init_script" disable >/dev/null 2>&1 || {
            echo "错误：无法禁用 $service。" >&2
            exit 1
        }
    fi
done
if uci -q get openclash.config >/dev/null 2>&1; then
    uci set openclash.config.enable=0
    uci commit openclash
fi
if uci -q get nikki.config >/dev/null 2>&1; then
    uci set nikki.config.enabled=0
    uci commit nikki
fi

/etc/init.d/dae enable >/dev/null 2>&1 || {
    echo "错误：无法启用 dae。" >&2
    exit 1
}
mkdir -p /var/log/dae
if ! /etc/init.d/dae start >/dev/null 2>&1; then
    print_dae_log
    echo "错误：dae 启动失败。" >&2
    exit 1
fi
DAE_RUNNING=0
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if /etc/init.d/dae running >/dev/null 2>&1 && pidof dae >/dev/null 2>&1; then
        DAE_RUNNING=1
        break
    fi
    sleep 1
done
if [ "$DAE_RUNNING" -ne 1 ]; then
    print_dae_log
    echo "错误：dae 未进入运行状态。" >&2
    exit 1
fi
sleep 3
if ! /etc/init.d/dae running >/dev/null 2>&1 || ! pidof dae >/dev/null 2>&1; then
    print_dae_log
    echo "错误：dae 启动后异常退出。" >&2
    exit 1
fi

SUCCESS=1
echo "dae 已校验配置、更新订阅地址并启动；其他透明代理已停止并禁用。"
