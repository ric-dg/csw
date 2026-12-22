# --- csw run ------------------------------------------------------------------
cmd_run() {
	local cur th u b a o m
	load_current
	if [ -z "$CUR" ]; then
		warn "no accounts yet (csw add NAME); starting plain Claude"
		has claude || die "claude is not installed: https://docs.claude.com/en/docs/claude-code/setup"
		exec claude "$@"
	fi
	if [ -r "$STATE/auto" ]; then
		if has jq && { has curl || has wget; }; then
			cur=$CUR
			read -r th <"$STATE/auto" || true
			# only the current account's reading decides whether to switch: one request at most, not one per account
			fetch_stale "$TTL" "$cur"
			u=$(jq -r '.five_hour.utilization // 0 | floor' "$CACHE/$cur.json" 2>/dev/null) || u=0
			if [ "${u:-0}" -ge "${th:-101}" ]; then
				# then the others, at most 30 s old (the endpoint rate-limits; the current one was just read)
				load_accounts
				o=
				for a in $ACCOUNTS; do [ "$a" = "$cur" ] || o="$o $a"; done
				m=$TTL
				[ "$m" -le 30 ] || m=30
				# shellcheck disable=SC2086 # a word list on purpose (names never contain spaces)
				fetch_stale "$m" $o
				b=$(best)
				if [ -n "$b" ] && [ "$b" != "$cur" ]; then
					warn "$cur is at $u% (>= $th%), switching to $b"
					set_current "$b"
				fi
			fi
		else
			warn "auto-switch skipped: needs jq and curl or wget ($(install_hint jq curl))"
		fi
	fi
	# two builtin tests: the account's conversations and prompt history are shared (link heals the rest)
	[ -L "$ROOT/$CUR/projects" ] && [ -L "$ROOT/$CUR/history.jsonl" ] || link "$CUR"
	if [ -e "$ROOT/$CUR/$LOCAL_MARK" ]; then # Claude Code on the local model, this account's (shared) folder
		has local-llm || die "'$CUR' is a local account and needs local-llm (the claude-best-practices kit)"
		local_hosts "$CUR"
		[ -z "$LOCAL_H" ] || { LOCAL_LLM_HOSTS=$LOCAL_H; export LOCAL_LLM_HOSTS; }
		LOCAL_LLM_CONFIG_DIR=$ROOT/$CUR
		export LOCAL_LLM_CONFIG_DIR
		exec local-llm code "$@"
	fi
	has claude || die "claude is not installed: https://docs.claude.com/en/docs/claude-code/setup"
	CLAUDE_CONFIG_DIR=$ROOT/$CUR
	export CLAUDE_CONFIG_DIR
	exec claude "$@"
}
