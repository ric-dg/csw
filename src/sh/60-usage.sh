# --- usage readings (fetch, cache, auto-switch counts) ------------------------
# readings are written to a temp file and renamed, so a concurrent ls (watch, a picker reload) never reads half of one
err_json() { printf '{"error":"%s"}\n' "$2" >"$1.$$.tmp" && mv -f "$1.$$.tmp" "$1"; }

fetch() { # fetch NAME: refresh the login if needed and store the usage reading
	local a=$1 out=$CACHE/$1.json st tok hf
	if [ -e "$ROOT/$a/$LOCAL_MARK" ]; then local_json "$out" "$a"; return 0; fi
	if ! login_open "$a"; then err_json "$out" "not logged in (csw login $a)"; return 0; fi
	st=$(login_state "$LOGIN") || st='ok '
	login_close
	if [ "${st%% *}" = expiring ]; then
		if ! refresh "$a"; then err_json "$out" "login expired (csw login $a)"; return 0; fi
		if login_open "$a"; then st=$(login_state "$LOGIN") || st='ok '; login_close; else st='ok '; fi
	fi
	tok=${st#* }
	[ -n "$tok" ] || { err_json "$out" "no token (csw login $a)"; return 0; }
	# printf is a builtin, so the token reaches the private header file without argv
	hf=$CACHE/.headers.$a.$$
	printf 'Authorization: Bearer %s\nanthropic-beta: %s\n' "$tok" "$BETA" >"$hf"
	if http "$USAGE_URL" "$hf" >"$out.$$.tmp" 2>/dev/null && jq -e . "$out.$$.tmp" >/dev/null 2>&1; then
		mv -f "$out.$$.tmp" "$out"
	else
		rm -f "$out.$$.tmp"
		err_json "$out" "usage unavailable (network or rate limit)"
	fi
	rm -f "$hf"
}

# shellcheck disable=SC2086 # a word list on purpose (names never contain spaces)
fetch_all() { load_accounts; fetch_stale "$TTL" $ACCOUNTS; } # every account, as ls shows them

# fetch_stale MAXAGE NAME...: refetch, in parallel, the readings that are missing or older than MAXAGE seconds
# (all of them when MAXAGE <= 0). Freshness comes from one stat call for every cached reading.
fetch_stale() {
	local max=$1 names a m f p now stale=''
	shift
	[ $# -gt 0 ] || return 0
	[ -d "$CACHE" ] || mkdir -p "$CACHE"
	# temp files a killed csw left behind (a header file holds a token): only those of processes that are gone
	for f in "$CACHE"/.headers.*.* "$CACHE"/*.json.*.tmp; do
		[ -e "$f" ] || continue
		p=${f%.tmp}
		kill -0 "${p##*.}" 2>/dev/null || rm -f "$f"
	done
	if [ "$max" -le 0 ]; then
		stale=" $* "
	else
		names=$*
		set --
		for a in $names; do
			if [ -s "$CACHE/$a.json" ]; then set -- "$@" "$CACHE/$a.json"; else stale="$stale $a "; fi
		done
		if [ $# -gt 0 ]; then
			now=$(date +%s)
			while read -r m f; do
				a=${f##*/}
				a=${a%.json}
				[ $((now - m)) -lt "$max" ] || stale="$stale $a "
			done <<EOF
$(stat -c '%Y %n' "$@" 2>/dev/null || stat -f '%m %N' "$@" 2>/dev/null)
EOF
		fi
	fi
	[ -n "${stale# }" ] || return 0
	need_http
	for a in $stale; do fetch "$a" & done
	wait
}
