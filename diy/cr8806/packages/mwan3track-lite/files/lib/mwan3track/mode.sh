#!/bin/sh

mwan3track_mode()
{
	# An AP has no WAN interface at all; whether its LAN DHCP server is
	# disabled is only a deployment choice, not a mode indicator.
	if [ -z "$(uci -q get network.wan)" ] && \
	   [ -z "$(uci -q get network.wan6)" ]; then
		echo "ap"
	else
		echo "router"
	fi
}

mwan3track_active_interface()
{
	[ "$(mwan3track_mode)" = "ap" ] && echo "lan" || echo "wan"
}

mwan3track_active_uplinks()
{
	# AP: the uplink cable may sit in any jack, so watch every port.
	[ "$(mwan3track_mode)" = "ap" ] && echo "lan1 lan2 lan3 wan" || echo "wan"
}
