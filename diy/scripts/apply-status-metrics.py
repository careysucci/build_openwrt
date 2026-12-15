#!/usr/bin/env python3
import os
import re
import sys
from pathlib import Path

SYSTEM_VIEW = "feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/10_system.js"
RPC_FILE = "feeds/luci/modules/luci-base/root/usr/share/rpcd/ucode/luci"
ACL_FILE = "feeds/luci/modules/luci-mod-status/root/usr/share/rpcd/acl.d/luci-mod-status.json"
TEMPINFO_FILE = "package/base-files/files/sbin/tempinfo"

TEMPINFO = r'''#!/bin/sh

cpu_temp=""
for chip in coretemp k10temp; do
	for input in /sys/class/hwmon/hwmon*/temp1_input; do
		[ -r "$input" ] || continue
		hwmon="${input%/*}"
		name=""
		[ ! -r "$hwmon/name" ] || read -r name < "$hwmon/name"
		[ "$name" = "$chip" ] || continue
		cpu_temp="$(awk '{printf("%.1f°C", $0 / 1000)}' "$input" 2>/dev/null)"
		[ -z "$cpu_temp" ] || break 2
	done
done

if [ -z "$cpu_temp" ]; then
	cpu_temp="$(awk '{printf("%.1f°C", $0 / 1000)}' /sys/class/thermal/thermal_zone0/temp 2>/dev/null)"
fi
wifi_temp=""

for input in /sys/class/ieee80211/phy*/hwmon*/temp1_input /sys/class/ieee80211/phy*/device/hwmon/hwmon*/temp1_input; do
	[ -r "$input" ] || continue
	value="$(awk '{printf("%.1f°C", $0 / 1000)}' "$input" 2>/dev/null)"
	[ -z "$value" ] || wifi_temp="${wifi_temp:+$wifi_temp }$value"
done

if [ -n "$cpu_temp" ] && [ -z "$wifi_temp" ]; then
	echo -n "CPU: $cpu_temp"
elif [ -z "$cpu_temp" ] && [ -n "$wifi_temp" ]; then
	echo -n "WiFi: $wifi_temp"
elif [ -n "$cpu_temp" ] && [ -n "$wifi_temp" ]; then
	echo -n "CPU: $cpu_temp, WiFi: $wifi_temp"
else
	echo -n "No temperature info"
fi
'''

RPC_METHODS = {
	"getCPUUsage": r'''	getCPUUsage: {
		call: function() {
			const fd = popen('top -n1 | awk \'/^CPU/ {printf("%d%%", 100 - $8)}\'');
			if (fd) {
				let cpuusage = fd.read('all');
				if (!cpuusage)
					cpuusage = '?';
				fd.close();

				return { cpuusage: cpuusage };
			} else {
				return { cpuusage: error() };
			}
		}
	}''',
	"getTempInfo": r'''	getTempInfo: {
		call: function() {
			if (!access('/sbin/tempinfo'))
				return {};

			const fd = popen('/sbin/tempinfo');
			if (fd) {
				let tempinfo = fd.read('all');
				if (!tempinfo)
					tempinfo = '?';
				fd.close();

				return { tempinfo: tempinfo };
			} else {
				return { tempinfo: error() };
			}
		}
	}'''
}

METRICS = '''		var tempText = tempinfo.tempinfo || '',
		    cpuTemp = tempText.match(/CPU:\\s*([0-9.]+°C)/)?.[1] || '-',
		    wifiTemp = tempText.match(/WiFi:\\s*([^,]+)/)?.[1],
		    metrics = [
			E('span', { 'style': 'white-space: nowrap' }, [
				'CPU ', cpuusage.cpuusage || '?', ' / ', cpuTemp
			])
		    ];

		if (wifiTemp && L.hasSystemFeature('wifi')) {
			metrics.push(E('span', { 'style': 'white-space: nowrap' }, [
				'WiFi ', wifiTemp
			]));
		}

'''


def replace_once(text, old, new, path):
	if text.count(old) != 1:
		raise RuntimeError(f"unexpected source layout in {path}: {old[:60]!r}")
	return text.replace(old, new, 1)


def tempinfo_provided(root):
	# Lean's and ImmortalWrt's autocore installs /sbin/tempinfo for
	# ipq*/mediatek/filogic/qualcommax (and loongarch64) targets only;
	# installing our own copy there makes apk fail with "trying to overwrite
	# sbin/tempinfo owned by autocore". x86 autocore ships no tempinfo.
	provides = any(
		re.search(r"tempinfo.*\$\(1\)/sbin|\$\(1\)/sbin/tempinfo",
		          mk.read_text(errors="ignore"))
		for mk in root.glob("package/**/Makefile")
	)
	if not provides:
		return False

	paths = [root / ".config"]
	config_file = os.environ.get("CONFIG_FILE")
	if config_file:
		paths.append(Path(config_file))

	board = subtarget = ""
	for path in paths:
		if not path.is_file():
			continue
		for line in path.read_text(errors="ignore").splitlines():
			if line.startswith('CONFIG_TARGET_BOARD='):
				board = line.split('=', 1)[1].strip().strip('"')
			elif line.startswith('CONFIG_TARGET_SUBTARGET='):
				subtarget = line.split('=', 1)[1].strip().strip('"')
			elif not board:
				match = re.fullmatch(r"CONFIG_TARGET_([a-z0-9]+)=y", line)
				if match:
					board = match.group(1)
		if board:
			break

	target = f"{board}/{subtarget}"
	return (board == "loongarch64" or "filogic" in target
	        or target.startswith(("ipq", "mediatek", "qualcommax")))


def add_backend(root):
	rpc_path = root / RPC_FILE
	text = rpc_path.read_text()
	missing = [name for name in RPC_METHODS if f"\t{name}:" not in text]

	if missing:
		marker = "\n};\n\nreturn { luci: methods };\n"
		head, separator, tail = text.rpartition(marker)
		if not separator:
			raise RuntimeError(f"cannot locate RPC method list in {rpc_path}")

		head = head.rstrip() + ",\n\n" + ",\n\n".join(RPC_METHODS[name] for name in missing)
		rpc_path.write_text(head + separator + tail)

	# Lean already ships both RPC methods but its status ACL lacks getTempInfo,
	# so the ACL must be completed independently of the RPC insertion above.
	acl_path = root / ACL_FILE
	acl = acl_path.read_text()

	def add_acl_methods(match):
		methods = match.group(1).strip()
		changed = False
		for name in RPC_METHODS:
			if f'"{name}"' not in methods:
				methods += f', "{name}"'
				changed = True
		return f'"luci": [ {methods} ]' if changed else match.group(0)

	acl, count = re.subn(r'"luci": \[([^\]]*)\]', add_acl_methods, acl, count=1)
	if count != 1:
		raise RuntimeError(f"cannot locate status ACL in {acl_path}")
	acl_path.write_text(acl)

	tempinfo_path = root / TEMPINFO_FILE
	if not tempinfo_path.exists() and not tempinfo_provided(root):
		tempinfo_path.parent.mkdir(parents=True, exist_ok=True)
		tempinfo_path.write_text(TEMPINFO)
		tempinfo_path.chmod(0o755)


def add_frontend(root):
	view_path = root / SYSTEM_VIEW
	text = view_path.read_text()

	if "_('Usage / Temp')" in text:
		return

	if "method: 'getCPUUsage'" not in text:
		declaration = '''var callSystemInfo = rpc.declare({
	object: 'system',
	method: 'info'
});'''
		text = replace_once(text, declaration, declaration + '''

var callCPUUsage = rpc.declare({
	object: 'luci',
	method: 'getCPUUsage'
});

var callTempInfo = rpc.declare({
	object: 'luci',
	method: 'getTempInfo'
});''', view_path)

		text = replace_once(text, "\t\t\tuci.load('system')\n", "\t\t\tuci.load('system'),\n\t\t\tL.resolveDefault(callCPUUsage(), {}),\n\t\t\tL.resolveDefault(callTempInfo(), {})\n", view_path)

		data = '''		var boardinfo   = data[0],
		    systeminfo  = data[1],
		    luciversion = data[2],
		    unixtime    = data[3];'''
		text = replace_once(text, data, '''		var boardinfo   = data[0],
		    systeminfo  = data[1],
		    luciversion = data[2],
		    unixtime    = data[3],
		    cpuusage    = data[5],
		    tempinfo    = data[6];''', view_path)

	text = replace_once(text, "\t\tvar fields = [\n", METRICS + "\t\tvar fields = [\n", view_path)

	metrics_row = ("\t\t\t_('Usage / Temp'), E('div', {\n"
	               "\t\t\t\t'style': 'display: flex; flex-wrap: wrap; gap: 0.25em 1em;'\n"
	               "\t\t\t}, metrics)\n")
	lede_row = "\t\t\t_('CPU usage (%)'),    cpuUsageText\n"

	if lede_row in text:
		# Lean's LuCI already declares callCPUUsage and places cpuusage at
		# data[4], uci.load('system') at data[7]; only tempinfo is missing.
		if "method: 'getTempInfo'" not in text:
			declaration = '''var callCPUUsage = rpc.declare({
	object: 'luci',
	method: 'getCPUUsage'
});'''
			text = replace_once(text, declaration, declaration + '''

var callTempInfo = rpc.declare({
	object: 'luci',
	method: 'getTempInfo'
});''', view_path)
			text = replace_once(text, "\t\t\tuci.load('system')\n", "\t\t\tuci.load('system'),\n\t\t\tL.resolveDefault(callTempInfo(), {})\n", view_path)
			text = replace_once(text, "\t\t    unixtime    = data[6];", "\t\t    unixtime    = data[6],\n\t\t    tempinfo    = data[8];", view_path)
		text = replace_once(text, lede_row, metrics_row, view_path)
	elif "_('CPU usage (%)')" in text:
		text = replace_once(text, "\t\t\t_('CPU usage (%)'),    cpuusage.cpuusage\n", metrics_row, view_path)
		text = replace_once(text, '''
		if (tempinfo.tempinfo) {
			fields.splice(6, 0, _('Temperature'));
			fields.splice(7, 0, tempinfo.tempinfo);
		}
''', "", view_path)
	else:
		text = replace_once(text, "\t\t\t) : null\n\t\t];", "\t\t\t) : null,\n\t\t\t_('Usage / Temp'), E('div', {\n\t\t\t\t'style': 'display: flex; flex-wrap: wrap; gap: 0.25em 1em;'\n\t\t\t}, metrics)\n\t\t];", view_path)

	view_path.write_text(text)


def main():
	if len(sys.argv) != 2:
		raise SystemExit(f"usage: {sys.argv[0]} OPENWRT_SOURCE_DIR")

	root = Path(sys.argv[1]).resolve()
	add_backend(root)
	add_frontend(root)
	print(f"Status metrics updated in {root}")


if __name__ == "__main__":
	main()
