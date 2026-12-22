# --- the picker ---------------------------------------------------------------
cmd_pick() {
	local me out key a
	need_net
	load_accounts
	[ -n "$ACCOUNTS" ] || die "no accounts yet: csw add NAME"
	local_start
	fetch_all
	if has fzf && [ -t 0 ] && [ -t 1 ]; then
		me=$(self)
		out=$({ table color; local_line; } | fzf --ansi --header-lines=1 --no-sort --layout=reverse --height=60% \
			--prompt='account> ' --info=hidden \
			--header="enter: use · ctrl-o: use + start claude · local: start claude-local · ctrl-b: best · ctrl-r: refresh · esc: quit
$(tz_note)" \
			--bind "ctrl-r:reload(CSW_TTL=0 CSW_FOOTER=0 '$me' ls --color)" \
			--bind "ctrl-b:execute-silent('$me' best)+reload(CSW_FOOTER=0 '$me' ls --color)" \
			--expect=enter,ctrl-o) || return 0
		key=${out%%
*}
		a=$(printf '%s\n' "$out" | sed -n '2{s/\x1b\[[0-9;]*m//g;p;}' | awk '{ print ($1 == "*") ? $2 : $1 }')
		[ -n "$a" ] || return 0
		pick_local "$a"
		# only an account row can be picked (not a footer line or anything else the list shows)
		case $a in *[!A-Za-z0-9_-]*) return 0 ;; esac
		[ -d "$ROOT/$a" ] || return 0
		set_current "$a"
		echo "csw: now using $a"
		if [ "$key" = ctrl-o ]; then cmd_run; fi
	else
		has fzf || warn "tip: for an interactive picker: $(install_hint fzf)"
		table
		local_line
		load_current
		printf 'account to use (empty = keep %s%s): ' "$CUR" "${LOCAL_OUT:+; local = claude-local}"
		read -r a || return 0
		[ -n "$a" ] || return 0
		pick_local "$a"
		[ -d "$ROOT/$a" ] || die "no account '$a'"
		set_current "$a"
		echo "csw: now using $a"
	fi
}
