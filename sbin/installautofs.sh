#!/bin/bash
# Installs the autofs map of the LoxBerry network shares into /etc.
#
# autofs maps are system configuration, so they are installed as files of root.
# Call it again whenever system/autofs/auto.smb changes.
#
# Usage (as root): installautofs.sh <auto.smb to install> [etc directory]

set -e
source="$1"
etc="${2:-/etc}"
map="auto.loxberry_smb"

[ -f "$source" ] || { echo "Usage: $0 <auto.smb to install> [etc directory]" >&2; exit 1; }

own() { if [ "$(id -u)" = 0 ]; then chown root:root "$1"; fi; }

cp "$source" "$etc/$map.tmp"
own "$etc/$map.tmp"
chmod 0755 "$etc/$map.tmp"
mv -fT "$etc/$map.tmp" "$etc/$map"
echo "Installed $etc/$map"

# Older installations name /etc/auto.smb in auto.master, linked into the home
# directory. A file or link of someone else is left alone.
case "$(readlink "$etc/auto.smb" || true)" in
	*/system/autofs/auto.smb)
		ln -sfn "$map" "$etc/auto.smb"
		echo "$etc/auto.smb now points to $map"
		;;
esac

# Newer installations link the map entry into the home directory as well
entry="$etc/auto.master.d/loxberry_smb.autofs"
if [ -d "$etc/auto.master.d" ]; then
	if [ -e "$entry" ] || [ -L "$entry" ] || ! grep -qs '^[[:space:]]*/media/smb[[:space:]]' "$etc/auto.master"; then
		echo "/media/smb /etc/$map --timeout=300 --ghost" > "$entry.tmp"
		own "$entry.tmp"
		chmod 0644 "$entry.tmp"
		mv -fT "$entry.tmp" "$entry"
		echo "Installed $entry"
	fi
fi

# A line written by hand with the map of the LoxBerry folder is not changed
if grep -qs '^[^#]*/system/autofs/auto\.smb' "$etc/auto.master" "$etc"/auto.master.d/*.autofs; then
	echo "WARNING: $etc/auto.master or $etc/auto.master.d still names system/autofs/auto.smb of the LoxBerry folder."
	echo "WARNING: Please change that line to $etc/$map by hand and restart autofs."
fi
