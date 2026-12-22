#!/bin/sh
# apply-upstream.sh FILE: write KEY=VALUE lines from tools/upstream-values.py into the
# constants csw copies from Claude Code (USAGE_URL, TOKEN_URL, CLIENT_ID, BETA), in both
# src/sh/00-header.sh and src/ps1/00-header.ps1, then rebuild csw and csw.ps1. Values are
# checked against a strict character set first, so nothing odd from a binary can reach
# the scripts. Used by .github/workflows/upstream.yml before it opens a PR.
set -eu
TOP=$(cd "$(dirname "$0")/.." && pwd)
SH=$TOP/src/sh/00-header.sh
PS=$TOP/src/ps1/00-header.ps1
[ -r "${1-}" ] || { echo "usage: $0 KEY=VALUE-file" >&2; exit 2; }
while IFS='=' read -r key value; do
	case $value in '' | *[!A-Za-z0-9:/._-]*) echo "refusing unsafe value for $key: $value" >&2; exit 1 ;; esac
	case $key in
	USAGE_URL | TOKEN_URL)
		sed -i "s|^$key=\${CSW_$key:-[^}]*}|$key=\${CSW_$key:-$value}|" "$SH"
		sed -i "s|^\(\$$key = if (\$env:CSW_$key) { \$env:CSW_$key } else { '\)[^']*'|\1$value'|" "$PS" ;;
	CLIENT_ID | BETA)
		sed -i "s|^$key=[A-Za-z0-9:/._-]*|$key=$value|" "$SH"
		sed -i "s|^\(\$$key = '\)[^']*'|\1$value'|" "$PS" ;;
	*) echo "unknown key: $key" >&2; exit 1 ;;
	esac
	grep -q "^$key=.*$value" "$SH" || { echo "could not update $key in $SH" >&2; exit 1; }
	grep -q "^\$$key = .*'$value'" "$PS" || { echo "could not update $key in $PS" >&2; exit 1; }
	echo "updated $key=$value"
done <"$1"
sh "$TOP/tools/build.sh"
