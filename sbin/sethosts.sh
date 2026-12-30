#!/bin/sh
# Keeps the current IPv4 address for our hostname in /etc/hosts.
# Symlinked into /etc/network/if-up.d/ (executed, sets $IFACE),
# /etc/dhcp/dhclient-exit-hooks.d/ (sourced by dhclient-script via its
# run_hook(), sets $interface) and as /etc/dhcpcd.exit-hook (sourced by
# dhcpcd-run-hooks, sets $interface) - no exit/return, since exiting a
# sourced script would abort the caller instead of just us.

PATH=/sbin:/bin:/usr/sbin:/usr/bin

HN=$(hostname)
IF="${IFACE:-${interface:-}}"

# IPv6 events do not change the IPv4 address. dhcpcd also reports every router
# advertisement, and dnsmasq must not be restarted each time.
case "${reason:-}" in
	ROUTERADVERT|*6) IF="" ;;
esac

if [ -n "$IF" ] && [ "$IF" != "lo" ] && [ -n "$HN" ] && [ "$HN" != "localhost" ]; then
	IP=$(ip -4 -o addr show dev "$IF" 2>/dev/null | \
		awk '{split($4,a,"/"); print a[1]; exit}')

	# A renewed lease with the same address changes nothing. Restarting dnsmasq
	# for it would interrupt name resolution on every renewal.
	case "${reason:-}" in
		RENEW|REBIND)
			if grep -qxF "$(printf '%s\t%s' "$IP" "$HN")" /etc/hosts; then IP=""; fi
			;;
	esac

	if [ -n "$IP" ]; then
		# Only remove entries for exactly our name, "loxberry" must not remove
		# "loxberry-test". The loopback lines only lose the name.
		HNRE=$(printf '%s' "$HN" | sed 's/\./\\./g')
		sed -i -E \
			-e "/^[[:space:]]*(127\.0\.0\.1|::1)[[:space:]]/{s/^([^#]*)[[:space:]]+$HNRE([[:space:]#]|\$)/\1\2/I;b}" \
			-e "/^[^#]*[[:space:]]$HNRE([[:space:]#]|\$)/Id" /etc/hosts
		printf '%s\t%s\n' "$IP" "$HN" >> /etc/hosts

		if pgrep -x dnsmasq >/dev/null 2>&1; then
			systemctl restart dnsmasq >/dev/null 2>&1
		fi
	fi
fi
