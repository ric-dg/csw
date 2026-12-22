# --- accounts (results in globals: no subshell forks) -------------------------
load_accounts() { # ACCOUNTS = space-separated names (names never contain spaces)
	local d
	[ -z "$ACCOUNTS_LOADED" ] || return 0
	for d in "$ROOT"/*/; do
		[ -d "$d" ] || continue
		d=${d%/}
		ACCOUNTS="$ACCOUNTS ${d##*/}"
	done
	ACCOUNTS=${ACCOUNTS# }
	ACCOUNTS_LOADED=1
}

load_current() { # CUR = the current account, or the first one, or ''
	CUR=''
	if [ -r "$STATE/current" ]; then read -r CUR <"$STATE/current" || true; fi
	if [ -z "$CUR" ] || [ ! -d "$ROOT/$CUR" ]; then
		load_accounts
		CUR=${ACCOUNTS%% *}
	fi
}

set_current() {
	[ -d "$STATE" ] || mkdir -p "$STATE"
	echo "$1" >"$STATE/current"
	CUR=$1
}

# A running Claude Code registers itself as sessions/<pid>.json in its config dir.
# The pid must be alive and, where /proc exists, still be Claude (pids get reused):
# the native build's process name is "claude", the npm build's is "node".
in_use() {
	local f pid comm
	for f in "$ROOT/$1"/sessions/*.json; do
		[ -e "$f" ] || continue
		pid=${f##*/}
		pid=${pid%.json}
		case $pid in '' | *[!0-9]*) continue ;; esac
		kill -0 "$pid" 2>/dev/null || continue
		[ -r "/proc/$pid/comm" ] || return 0
		comm=''
		read -r comm <"/proc/$pid/comm" || true
		case $comm in claude* | node*) return 0 ;; esac
	done
	return 1
}
