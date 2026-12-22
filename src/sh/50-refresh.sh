# --- login refresh (Claude Code's proper-lockfile protocol) -------------------
# A lock is a directory; a holder older than 60 s is stale. Claude Code takes
# <config>/.oauth_refresh.lock and then the legacy <config>.lock, re-reads the
# credentials (file or Keychain, see login_open), refreshes and saves. Doing the same means a running session and csw
# never refresh the same login at once.
lock() {
	local i=0 m
	while ! mkdir "$1" 2>/dev/null; do
		i=$((i + 1))
		[ "$i" -le 20 ] || return 1
		m=$(mtime "$1") || continue
		if [ $(($(date +%s) - m)) -gt 60 ]; then rmdir "$1" 2>/dev/null || true; else sleep 1; fi
	done
}

unlock() { rmdir "$1" 2>/dev/null || true; }

# "expiring TOKEN" or "ok TOKEN" for a login file, in one jq call using jq's own clock
login_state() {
	jq -r '.claudeAiOauth // {} | "\(if ((.expiresAt // 0) / 1000) <= (now + 300) then "expiring" else "ok" end) \(.accessToken // "")"' "$1" 2>/dev/null
}

refresh() {
	local d=$ROOT/$1 rc=0 st tmp f p keep
	lock "$d/.oauth_refresh.lock" || return 1
	if ! lock "$d.lock"; then unlock "$d/.oauth_refresh.lock"; return 1; fi
	if login_open "$1"; then st=$(login_state "$LOGIN") || st=expiring; else st=gone rc=1; fi
	if [ "${st%% *}" = expiring ]; then # still expiring after taking the lock (Claude may have just refreshed)
		# temp files a killed csw left (they hold tokens): only those of processes that are gone
		for f in "$d"/.refresh.*.*; do
			[ -e "$f" ] || continue
			p=${f#"$d"/.refresh.}
			kill -0 "${p%%.*}" 2>/dev/null || rm -f "$f"
		done
		tmp=$d/.refresh.$$
		echo 'Content-Type: application/json' >"$tmp.headers"
		if jq -c --arg id "$CLIENT_ID" \
			'{grant_type: "refresh_token", refresh_token: .claudeAiOauth.refreshToken, client_id: $id}' "$LOGIN" >"$tmp.request" &&
			http "$TOKEN_URL" "$tmp.headers" "$tmp.request" >"$tmp.response" 2>/dev/null; then
			# a 2xx reply without a usable token (empty, an error object) must never be saved as the login
			if jq --slurpfile r "$tmp.response" '
				($r[0] // {}) as $t
				| if ($t.access_token | type) != "string" or ($t.expires_in | type) != "number" then error("no token") else . end
				| .claudeAiOauth.accessToken = $t.access_token
				| .claudeAiOauth.expiresAt = ((now + $t.expires_in) * 1000 | floor)
				| if $t.refresh_token then .claudeAiOauth.refreshToken = $t.refresh_token else . end
				| if $t.scope then .claudeAiOauth.scopes = ($t.scope | split(" ")) else . end' "$LOGIN" >"$tmp.new" 2>/dev/null &&
				[ -s "$tmp.new" ] && login_save "$tmp.new"; then
				:
			else
				rc=1
				# the server may have rotated the refresh token, which makes the saved one useless: keep its reply
				if jq -e '.refresh_token | type == "string"' "$tmp.response" >/dev/null 2>&1; then
					keep=$d/.refresh-reply.$(date +%Y%m%d-%H%M%S).json
					mv "$tmp.response" "$keep" && warn "could not save $1's new login; the server's reply (new refresh token) is kept in $keep"
				fi
			fi
		else
			rc=1
		fi
		rm -f "$tmp.headers" "$tmp.request" "$tmp.response" "$tmp.new"
	fi
	[ "$st" = gone ] || login_close
	unlock "$d.lock"
	unlock "$d/.oauth_refresh.lock"
	return $rc
}
