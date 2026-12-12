. /lib/functions.sh

mi_dualboot_check_image() {
	local ret=0
	local file_type="$( head -c 3 "$1" )"

	if [ "${file_type}" != UBI ]; then
		# Device/UbiFit emits a tar containing kernel + rootfs, not a raw UBI.
		# Validate the board-specific CONTROL member and the complete archive
		# before any service is stopped or the inactive slot is erased.
		local board="$(board_name)"
		# stage2 does not copy tr, so normalize the board name in ash.
		local expected_dir="sysupgrade-${board//,/_}"
		if ! tar tf "$1" | grep -q "^${expected_dir}/CONTROL$"; then
			v "Invalid sysupgrade tar or board mismatch: expected ${expected_dir}"
			ret=1
		else
			nand_do_platform_check "$board" "$1" || ret=1
		fi
	fi

	local mtd="$( grep -oE 'ubi.mtd=[a-zA-Z0-9\-\_]*' /proc/cmdline | cut -d'=' -f2 )"
	if [[ "${mtd}" != "rootfs" ]] && [[ "${mtd}" != "rootfs_1" ]]; then
		v "Unable to determine UBIPART: ubi.mtd=${mtd}"
		ret=1
	fi

	if ! fw_printenv >/dev/null; then
		v "Fail to read U-Boot env"
		ret=1
	fi

	return ${ret}
}

mi_dualboot_do_upgrade() {
	mkdir -p /var/lock
	fw_printenv >/dev/null || return 1
	# stage2 can call platform_do_upgrade directly. Never rely solely on the
	# earlier LuCI/platform check before modifying the inactive slot.
	mi_dualboot_check_image "$1" || return 1

	# Determine UBIPART
	local mtd="$( grep -oE 'ubi.mtd=[a-zA-Z0-9\-\_]*' /proc/cmdline | cut -d'=' -f2 )"
	case "${mtd}" in
		rootfs)
			CI_UBIPART="rootfs_1"
			local current=0
			;;
		rootfs_1)
			CI_UBIPART="rootfs"
			local current=1
			;;
		*)
			v "Unable to determine UBIPART: ubi.mtd=$mtd"
			return 1
			;;
	esac

	local mtdnum="$( find_mtd_index "${CI_UBIPART}" )"
	[ -n "${mtdnum}" ] || {
		v "Unable to find MTD for ${CI_UBIPART}"
		return 1
	}
	v "Flashing to ${CI_UBIPART}(mtd${mtdnum})"
	CI_KERNPART=kernel
	CI_ROOTPART=rootfs
	# nand_do_flash_file dispatches raw UBI to ubiformat and Device/UbiFit
	# tar images to nand_upgrade_tar. Passing every image to ubiformat made
	# the generated sysupgrade.bin fail after services had already stopped.
	nand_do_flash_file "$1" cat || return 1
	sync

	# Check both required volumes before changing any boot selector.
	local ubidev="$( nand_find_ubi "${CI_UBIPART}" )"
	if [ -z "${ubidev}" ] || [ -z "$( nand_find_volume "${ubidev}" "kernel" )" ] || \
	   [ -z "$( nand_find_volume "${ubidev}" "rootfs" )" ]; then
		v "The inactive slot lacks the required kernel/rootfs volumes"
		return 1
	fi

	# A raw factory UBI has no rootfs_data. Create it when preserving settings;
	# nand_restore_config otherwise tries to mount the squashfs root as UBIFS.
	if [ -f "${UPGRADE_BACKUP}" ]; then
		if [ -z "$( nand_find_volume "${ubidev}" "rootfs_data" )" ]; then
			ubimkvol "/dev/${ubidev}" -N rootfs_data -m || return 1
		fi
		CI_UBIPART="${CI_UBIPART}" nand_restore_config "${UPGRADE_BACKUP}" || return 1
	fi

	# Clean the failed flag. So we can boot to them.
	fw_setenv flag_try_sys1_failed 0 || return 1
	fw_setenv flag_try_sys2_failed 0 || return 1

	# This vendor U-Boot can select flag_last_success even on the normal
	# boot_success=1 path. Keep both selectors on the newly written slot;
	# retaining the old last_success flashes successfully but reboots the
	# old firmware.
	local target=$((1 - current))
	fw_setenv flag_last_success ${target} || return 1
	fw_setenv flag_boot_rootfs ${target} || return 1
	fw_setenv flag_boot_success 1 || return 1
	fw_setenv flag_ota_reboot 0 || return 1
}