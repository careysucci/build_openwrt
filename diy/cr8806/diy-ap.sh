#!/bin/bash
#
# File name: diy/cr8806/diy-ap.sh
# Description: Build-time customization for the CR8806 ImmortalWrt router build
#
# Standalone script — the shared diy-part1.sh / diy-part2.sh are NOT
# touched, so LEDE and official builds keep working exactly as before.
#
# What it does:
#   1. Brand the banner / openwrt_release / os-release
#   2. Install 99-ap-bridge (first-boot branding + WiFi provisioning;
#      network/DHCP/firewall/WAN stay stock router defaults)
#   3. Install netopt.sh (boot-time tuning: CPU governor, GRO, bridge-nf)
#
# Requires env: TARGET_MATRIX, AUTHORED_BY, RELEASE_NAME, DATE4
# (all provided by the workflow env + 'Get current date' step)
#

set -e

TARGET_DIR="${TARGET_MATRIX:-.}"
echo "[DIY-AP] Starting AP customization for: $TARGET_DIR"

if [ ! -d "$TARGET_DIR" ]; then
    echo "[ERROR] Target directory not found: $TARGET_DIR"
    exit 1
fi

# ===== Git commit ID (for release branding) =====
SHORT_COMMIT=$(git -C "$TARGET_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown")
PROJECT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
RELEASE_COMMIT="${SHORT_COMMIT}+${PROJECT_COMMIT}"
echo "[DIY-AP] Source commit: $SHORT_COMMIT; project commit: $PROJECT_COMMIT"

# ===== Customize banner (selectable per build) =====
# BANNER_FILE (workflow dispatch input, default per build family) picks
# the diy/banner* file that ships:
#   banner             - static text -> /etc/banner (legacy path)
#   banner-wyhousewrt  - executable script -> /etc/profile.d/
#                        99-wyhouse-banner.sh: /etc/profile sources it
#                        on each interactive login with stdout kept on
#                        the terminal (true on official main/25.12, Lean
#                        and ImmortalWrt), so it reports live data;
#                        /etc/banner is emptied to avoid a second logo.
BANNER_FILE="${BANNER_FILE:-banner}"
if [ -f "diy/${BANNER_FILE}" ] && [ -d "$TARGET_DIR/package/base-files/files/etc" ]; then
    if [ "${BANNER_FILE}" = "banner-wyhousewrt" ]; then
        mkdir -p "$TARGET_DIR/package/base-files/files/etc/profile.d"
        sed -e 's/\r$//' \
            -e "s#__AUTHORED_BY__#${AUTHORED_BY:-Wy.House}#g" \
            -e "s#__BUILD_DATE__#$(date +'%Y-%m-%d')#g" \
            "diy/${BANNER_FILE}" \
            > "$TARGET_DIR/package/base-files/files/etc/profile.d/99-wyhouse-banner.sh" || true
        chmod +x "$TARGET_DIR/package/base-files/files/etc/profile.d/99-wyhouse-banner.sh"
        : > "$TARGET_DIR/package/base-files/files/etc/banner"
        echo "[DIY-AP] dynamic banner installed (etc/profile.d/99-wyhouse-banner.sh)"
    else
        cp -f "diy/${BANNER_FILE}" "$TARGET_DIR/package/base-files/files/etc/banner"
        sed -i "s/%D %V, %C/OpenWrt AP by ${AUTHORED_BY} $(date +'%Y-%m-%d')/g" \
            "$TARGET_DIR/package/base-files/files/etc/banner" || true
        echo "[DIY-AP] static banner installed (diy/${BANNER_FILE} -> /etc/banner)"
    fi
fi

# ===== Brand openwrt_release =====
if [ -f "$TARGET_DIR/package/base-files/files/etc/openwrt_release" ]; then
    sed -i "s/%D/${RELEASE_NAME}/g" "$TARGET_DIR/package/base-files/files/etc/openwrt_release" || true
    sed -i "s/%V/${DATE4}/g" "$TARGET_DIR/package/base-files/files/etc/openwrt_release" || true
    sed -i "s/%C/git-${RELEASE_COMMIT}/g" "$TARGET_DIR/package/base-files/files/etc/openwrt_release" || true
    sed -i "s/Openwrt/${RELEASE_NAME}/g" "$TARGET_DIR/package/base-files/files/etc/openwrt_release" || true
    echo "[DIY-AP] openwrt_release branded: ${RELEASE_NAME} ${DATE4} git-${RELEASE_COMMIT}"
fi

# ===== Brand os-release =====
if [ -f "$TARGET_DIR/package/base-files/files/usr/lib/os-release" ]; then
    sed -i "s/%D/${RELEASE_NAME}/g" "$TARGET_DIR/package/base-files/files/usr/lib/os-release" || true
    sed -i "s/%V/${DATE4}/g" "$TARGET_DIR/package/base-files/files/usr/lib/os-release" || true
    sed -i "s/%C/git-${RELEASE_COMMIT}/g" "$TARGET_DIR/package/base-files/files/usr/lib/os-release" || true
fi

# ===== Install native tracker and board-specific xqled packages =====
for pkg in mwan3track-lite xqled; do
    mkdir -p "$TARGET_DIR/package/$pkg"
    cp -a "diy/cr8806/packages/$pkg/." "$TARGET_DIR/package/$pkg/"
done
echo "[DIY-AP] mwan3track-lite and CR881x/CR880x xqled packages installed"

# ===== Install first-boot AP provisioning =====
mkdir -p "$TARGET_DIR/package/base-files/files/etc/uci-defaults"
if [ -f "diy/cr8806/99-ap-bridge" ]; then
    sed 's/\r$//' diy/cr8806/99-ap-bridge \
        > "$TARGET_DIR/package/base-files/files/etc/uci-defaults/99-ap-bridge"
    chmod +x "$TARGET_DIR/package/base-files/files/etc/uci-defaults/99-ap-bridge"
    echo "[DIY-AP] 99-ap-bridge installed (stock router defaults + WiFi roaming at first boot)"
else
    echo "[ERROR] diy/cr8806/99-ap-bridge not found"
    exit 1
fi

# ===== Install network optimization (boot-time, exits after tuning) =====
# Benefits: CPU governor=performance, GRO on ethernet ports, bridge-nf
# calls disabled (intra-LAN bridged frames skip netfilter → less CPU;
# routed WAN traffic still filtered by firewall4 as usual).
if [ -f "diy/common/netopt.sh" ] && [ -d "$TARGET_DIR/package/base-files/files/etc/init.d" ]; then
    sed 's/\r$//' diy/common/netopt.sh > "$TARGET_DIR/package/base-files/files/etc/init.d/netopt"
    chmod +x "$TARGET_DIR/package/base-files/files/etc/init.d/netopt"
    mkdir -p "$TARGET_DIR/package/base-files/files/etc/rc.d"
    ln -sf /etc/init.d/netopt "$TARGET_DIR/package/base-files/files/etc/rc.d/S99netopt"
    echo "[DIY-AP] netopt installed and enabled (S99netopt)"
fi

echo "[DIY-AP] AP customization completed"
