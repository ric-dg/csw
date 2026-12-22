#!/bin/sh
# build.sh [--check]: join the source files into the two scripts that are installed and released:
#   src/sh/*.sh   -> csw      (POSIX sh: Linux, macOS, WSL, BusyBox)
#   src/ps1/*.ps1 -> csw.ps1  (native Windows)
# Files are joined in name order (00-header first, 90-main last), one blank line between them.
# Edit src/, then run this; csw and csw.ps1 are committed so installs stay one file each.
# --check: change nothing; fail if csw or csw.ps1 differs from what src/ builds (CI runs this).
set -eu
cd "$(dirname "$0")/.."
check=0
case ${1-} in --check) check=1 ;; '') ;; *) echo "usage: $0 [--check]" >&2; exit 2 ;; esac
bad=0

join() { # join OUT MODE DIR/*.EXT...
	out=$1 mode=$2 tmp=$1.build.$$ sep=
	shift 2
	[ -r "$1" ] || { echo "build: no source files for $out" >&2; exit 1; }
	for f; do
		printf '%s' "$sep"
		cat "$f"
		sep='
'
	done >"$tmp"
	if [ "$check" = 1 ]; then
		if cmp -s "$tmp" "$out"; then :; else echo "build: $out is out of date: run sh tools/build.sh" >&2; bad=1; fi
		rm -f "$tmp"
	else
		chmod "$mode" "$tmp"
		mv -f "$tmp" "$out"
	fi
}

join csw 755 src/sh/*.sh
join csw.ps1 644 src/ps1/*.ps1
[ "$bad" = 0 ] && [ "$check" = 0 ] && echo "built csw and csw.ps1 from src/"
exit "$bad"
