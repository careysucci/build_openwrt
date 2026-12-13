#!/bin/sh

mwan3track_mode()
{
	if [ -z "$(uci -q get network.wan)" ] && \
	   [ -z "$(uci -q get network.wan6)" ] && \
	   [ "$(uci -q get dhcp.lan.ignore)" = "1" ]; then
		echo "ap"
	else
		echo "router"
	fi
}

mwan3track_active_interface()
{
	[ "$(mwan3track_mode)" = "ap" ] && echo "lan" || echo "wan"
}

mwan3track_active_uplink()
{
	[ "$(mwan3track_mode)" = "ap" ] && echo "lan3" || echo "wan"
}
