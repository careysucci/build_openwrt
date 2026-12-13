#!/bin/bash
#
# File name: fix-kmod-nf-ipt-linux612.sh
# Description: Force the legacy iptables kmods off for Linux 6.12+
#
# The kernel series is read from the target's KERNEL_PATCHVER, never from .config.
# The build tree's .config is edited when it exists; otherwise the source config,
# which build Step 06 copies into the tree later.

set -euo pipefail

TARGET_DIR="${TARGET_MATRIX:-.}"
OPENWRT_DIR="$GITHUB_WORKSPACE/$TARGET_DIR"

CONFIG="$OPENWRT_DIR/.config"
if [ ! -f "$CONFIG" ]; then
    if [ -z "${CONFIG_FILE:-}" ] || [ ! -f "$GITHUB_WORKSPACE/$CONFIG_FILE" ]; then
        echo "[ERROR] Neither $OPENWRT_DIR/.config nor \$CONFIG_FILE exists"
        exit 1
    fi
    CONFIG="$GITHUB_WORKSPACE/$CONFIG_FILE"
fi

echo "[INFO] Checking legacy iptables kmods for Linux 6.12+..."
echo "[INFO] Target: $TARGET_DIR, config: $CONFIG"

# ===== KERNEL SERIES DETECTION =====
KERNEL_SERIES=""
BOARD=$(sed -n 's/^CONFIG_TARGET_BOARD="\([^"]*\)".*/\1/p' "$CONFIG" | head -1)

# Method 1: target/linux/<board>/Makefile (KERNEL_PATCHVER:=6.12)
if [ -n "$BOARD" ] && [ -f "$OPENWRT_DIR/target/linux/$BOARD/Makefile" ]; then
    KERNEL_SERIES=$(sed -n 's/^KERNEL_PATCHVER[[:space:]]*[:?]*=[[:space:]]*\([0-9]\+\.[0-9]\+\).*/\1/p' \
        "$OPENWRT_DIR/target/linux/$BOARD/Makefile" | head -1)
    [ -n "$KERNEL_SERIES" ] && echo "[INFO] Kernel series from target/linux/$BOARD/Makefile: $KERNEL_SERIES"
fi

# Method 2: include/kernel-version.mk (older trees keep x.y.z inline)
if [ -z "$KERNEL_SERIES" ] && [ -f "$OPENWRT_DIR/include/kernel-version.mk" ]; then
    KERNEL_SERIES=$(grep "KERNEL_VERSION" "$OPENWRT_DIR/include/kernel-version.mk" \
        | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)
    [ -n "$KERNEL_SERIES" ] && echo "[INFO] Kernel series from kernel-version.mk: $KERNEL_SERIES"
fi

if [ -z "$KERNEL_SERIES" ]; then
    echo "[ERROR] Could not determine the kernel series of $TARGET_DIR; leaving $CONFIG untouched"
    exit 1
fi

MAJOR=${KERNEL_SERIES%%.*}
MINOR=${KERNEL_SERIES#*.}
echo "[INFO] Detected kernel series: $MAJOR.$MINOR"

# ===== CONFIGURATION =====
if [ "$MAJOR" -lt 6 ] || { [ "$MAJOR" -eq 6 ] && [ "$MINOR" -lt 12 ]; }; then
    echo "[INFO] Linux $MAJOR.$MINOR is older than 6.12 - no changes needed"
    exit 0
fi

echo "[ACTION] Linux $MAJOR.$MINOR detected (>= 6.12) - forcing legacy iptables kmods off..."
for pkg in kmod-nf-ipt kmod-nf-ipt6 kmod-ipt-core kmod-iptables kmod-ip6tables; do
    if grep -q "^CONFIG_PACKAGE_${pkg}=[ym]$" "$CONFIG"; then
        sed -i "s/^CONFIG_PACKAGE_${pkg}=[ym]$/CONFIG_PACKAGE_${pkg}=n/" "$CONFIG"
        echo "[ACTION] CONFIG_PACKAGE_${pkg}=n"
    fi
done

echo "[SUCCESS] Legacy iptables kmods are disabled for Linux $MAJOR.$MINOR; run 'make defconfig' next"
