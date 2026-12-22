# --- help and command dispatch ------------------------------------------------
usage() { sed -n '4,/^set -eu/p' "$(self)" | sed '$d; s/^# \{0,1\}//'; }

main() {
	local b d ans sec
	if [ "${1-}" = --utc ]; then CSW_UTC=1; shift; fi
	case ${1-} in ls | list | watch) for b; do [ "$b" != --utc ] || CSW_UTC=1; done ;; esac
	if [ "${CSW_UTC-}" = 1 ]; then
		TZ=UTC0
		export TZ CSW_UTC
	fi
	case ${1-} in
	'') cmd_pick ;;
	ls | list)
		need_net
		local_start
		fetch_all
		case " $* " in *' --color '*) table color ;; *) if [ -t 1 ]; then table color; else table; fi ;; esac
		local_line
		# the picker's reloads leave the footer out: its header already says it, and a list row would be pickable
		[ "${CSW_FOOTER-1}" = 0 ] || tz_note
		;;
	watch)
		need_net
		sec=$TTL
		for b in "$@"; do case $b in '' | *[!0-9]*) ;; *) sec=$b ;; esac; done
		while :; do
			local_start
			fetch_all
			printf '\033[H\033[2J%s\n' "$(date '+%H:%M:%S')"
			table color
			local_line
			tz_note
			sleep "$sec"
		done
		;;
	use)
		valid_name "${2-}"
		[ -d "$ROOT/$2" ] || die "no account '$2' (csw ls)"
		set_current "$2"
		echo "csw: now using $2"
		;;
	best)
		need_net
		fetch_all
		b=$(best)
		[ -n "$b" ] || die "no account with a usage reading (csw ls)"
		set_current "$b"
		echo "csw: now using $b"
		;;
	run)
		shift
		cmd_run "$@"
		;;
	auto)
		[ -d "$STATE" ] || mkdir -p "$STATE"
		case ${2-} in
		off) rm -f "$STATE/auto"; echo "csw: auto-switch off" ;;
		'') if [ -r "$STATE/auto" ]; then echo "csw: auto-switch at $(cat "$STATE/auto")% (5-hour)"; else echo "csw: auto-switch off"; fi ;;
		*[!0-9]*) die "usage: csw auto [PERCENT|off]" ;;
		*) echo "$2" >"$STATE/auto"; echo "csw: on start, switch away at >= $2% 5-hour use" ;;
		esac
		;;
	add)
		valid_name "${2-}"
		need claude
		[ ! -e "$ROOT/$2" ] || die "account '$2' exists (csw login $2 to sign in again)"
		case ${3-} in '' | --local) ;; *) die "usage: csw add NAME [--local [URLS]]" ;; esac
		[ -z "${4-}" ] || [ "${3-}" = --local ] || die "usage: csw add NAME [--local [URLS]]"
		[ -z "${4-}" ] || valid_urls "$4"
		link "$2"
		[ -s "$STATE/current" ] || set_current "$2"
		if [ "${3-}" = --local ]; then
			local_set "$2" "${4-}"
			echo "csw: local account '$2' created: Claude Code on the local model (local-llm code), shared history"
			has local-llm || warn "local-llm is not installed yet (the claude-best-practices kit)"
			return 0
		fi
		echo "csw: account '$2' created; signing in..."
		CLAUDE_CONFIG_DIR=$ROOT/$2 claude auth login
		;;
	local)
		valid_name "${2-}"
		[ -e "$ROOT/$2/$LOCAL_MARK" ] || die "'$2' is not a local account (csw add $2 --local [URLS])"
		case ${3-} in
		'') local_hosts "$2"; echo "${LOCAL_H:-auto: the order local-llm picks}" ;;
		--auto) local_set "$2" ''; echo "csw: $2 uses local-llm's own order" ;;
		*) valid_urls "$3"; local_set "$2" "$3"; echo "csw: $2 uses $3" ;;
		esac
		;;
	login)
		valid_name "${2-}"
		need claude
		[ -d "$ROOT/$2" ] || die "no account '$2' (csw add $2)"
		[ ! -e "$ROOT/$2/$LOCAL_MARK" ] || die "'$2' is a local account: no login"
		CLAUDE_CONFIG_DIR=$ROOT/$2 claude auth login
		;;
	rm | remove)
		valid_name "${2-}"
		d=$ROOT/$2
		[ -d "$d" ] || die "no account '$2'"
		if in_use "$2"; then die "'$2' has a running Claude session; close it first"; fi
		printf 'Forget account %s (its login on this machine; shared history stays)? Type the name: ' "$2"
		read -r ans || ans=''
		[ "$ans" = "$2" ] || die "cancelled"
		# what relink kept aside is the account's own data (conversations that clashed, settings): never deleted here
		for b in "$d/.unshared"/*; do
			[ -e "$b" ] || continue
			mkdir -p "$STATE/removed"
			b=$STATE/removed/$2.$(date +%Y%m%d-%H%M%S)
			mv "$d/.unshared" "$b"
			echo "csw: kept $2's set-aside files in $b"
			break
		done
		# the saved choice, not load_current's fallback (which never names an account that is gone)
		ans=
		[ ! -r "$STATE/current" ] || read -r ans <"$STATE/current" || true
		# a Keychain login belongs to the folder's path: a new account of the same name must not inherit it
		if keychain_item "$2" && security delete-generic-password -a "$KC_USER" -s "$KC" >/dev/null 2>&1; then
			echo "csw: removed $2's login from the Keychain"
		fi
		rm -rf "$d" "$d.lock" "$CACHE/$2.json"
		[ "$ans" != "$2" ] || rm -f "$STATE/current"
		echo "csw: forgot $2"
		;;
	relink)
		load_accounts
		for d in $ACCOUNTS; do link "$d" && echo "shared: $d"; done
		;;
	doctor) cmd_doctor ;;
	init) cmd_init "${2-}" ;;
	version | --version | -V) echo "csw $CSW_VERSION" ;;
	-h | --help | help) usage ;;
	*) die "unknown command '$1' (csw help)" ;;
	esac
}

# Everything runs from main on the last line, so the shell has read the whole file
# before anything runs: a truncated download or an update while csw waits on a
# login can't make it run half-changed code.
{ main "$@" || exit 1; } && exit 0
