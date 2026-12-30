#!/bin/bash
# Installs the Perl, Python and PHP packages and Mosquitto of a LoxBerry into a Debian
# container, taken from the package list of the matching Debian release
# (packages12.txt for Bookworm, packages13.txt for Trixie).
#
# Usage (as root inside debian:<release>): .github/ci/install-deps.sh [packagesNN.txt]

set -eu
cd "$(dirname "$0")/../.."

list="${1:-}"
if [ -z "$list" ]; then
	. /etc/os-release
	list="packages${VERSION_ID%%.*}.txt"
fi
[ -f "$list" ] || { echo "Package list $list not found" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq

# Wanted: everything Perl, Python 3, PHP and Mosquitto from the LoxBerry list ...
awk '/^ii/ {print $2}' "$list" | sed 's/:.*//' \
	| grep -E '^(lib.*-perl|perl|python3(-.*)?|php.*|mosquitto|mosquitto-clients)$' | sort -u > /tmp/wanted.txt
# ... that this architecture's archive actually has (the list is from a
# Raspberry Pi and contains a few rpt/arm-only packages).
apt-cache pkgnames | sort -u > /tmp/available.txt
comm -12 /tmp/wanted.txt /tmp/available.txt > /tmp/install.txt
echo "Installing $(wc -l < /tmp/install.txt) of $(wc -l < /tmp/wanted.txt) packages from $list"
comm -23 /tmp/wanted.txt /tmp/available.txt | sed 's/^/  not available: /'

xargs -a /tmp/install.txt apt-get install -y -qq --no-install-recommends \
	git ca-certificates jq > /dev/null
