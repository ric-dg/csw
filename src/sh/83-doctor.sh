# --- csw doctor ---------------------------------------------------------------
cmd_doctor() {
	local c v bad=0 a f l s os
	echo "csw $CSW_VERSION"
	for c in claude jq curl wget fzf; do
		if has "$c"; then
			v=$("$c" --version 2>/dev/null | head -n 1) || v=''
			printf '  ok       %-7s %s\n' "$c" "$v"
		else
			case $c in
			claude | jq) printf '  MISSING  %-7s %s\n' "$c" "$(install_hint "$c")"; bad=1 ;;
			*) printf '  -        %-7s not installed\n' "$c" ;;
			esac
		fi
	done
	has curl || has wget || { echo "  MISSING  curl or wget: $(install_hint curl)"; bad=1; }
	if has jq && ! jq -n '"2026-01-01T00:00:00Z" | fromdateiso8601 | strflocaltime("%H")' >/dev/null 2>&1; then
		echo "  PROBLEM  jq is older than 1.6: $(install_hint jq)"
		bad=1
	fi
	load_accounts
	load_current
	os=$(uname -s 2>/dev/null) || os=
	echo "accounts in $ROOT:"
	[ -n "$ACCOUNTS" ] || echo "  (none: csw add NAME)"
	for a in $ACCOUNTS; do
		if [ -e "$ROOT/$a/$LOCAL_MARK" ]; then l=local; else
			login_where "$a"
			case $WHERE in file) l=yes ;; keychain) l=keychain ;; *) l=NO ;; esac
		fi
		if unshared "$ROOT/$a"; then s=yes; else s=NO; fi
		printf '  %-10s login:%-8s shared:%-4s%s\n' "$a" "$l" "$s" "$([ "$a" = "$CUR" ] && echo '  (current)' || true)"
		[ "$s" = yes ] || { echo "  PROBLEM  $a does not share: $UNSHARED (csw relink)"; bad=1; }
		[ "$l" != NO ] || [ "$os" != Darwin ] || [ "${CSW_KEYCHAIN-}" != 0 ] ||
			echo "  note     $a: CSW_KEYCHAIN=0, so csw reads only $a/.credentials.json, not the Keychain"
		# what relink could not merge (it clashed with the shared copy); a merged prompt history is expected there
		for f in "$ROOT/$a/.unshared"/*; do
			[ -e "$f" ] || continue
			case ${f##*/} in history.jsonl.*) ;; *) echo "  note     $a kept aside (clashed with the shared copy): $f" ;; esac
		done
	done
	[ ! -d "$STATE/removed" ] || echo "  note     files kept from removed accounts: $STATE/removed"
	# a `claude` function copied from an older `csw init` misses newer checks: compare each copy with this version's
	for f in "${XDG_CONFIG_HOME:-$HOME/.config}/fish/functions/claude.fish" \
		"${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/csw.fish" "${ZDOTDIR:-$HOME}/.zshrc" "$HOME/.bashrc" \
		"$HOME/.profile" "$HOME/.shrc"; do
		[ -f "$f" ] || continue
		case $f in *.fish) s=fish ;; *) s='sh' ;; esac
		c=$(awk '/^# csw: `claude` uses the current account/ { p = 1 } p { print } p && /^(}|end)$/ { exit }' "$f")
		[ -z "$c" ] || [ "$c" = "$(cmd_init "$s")" ] ||
			{ echo "  PROBLEM  $f has an older claude function: replace it with the output of csw init $s"; bad=1; }
	done
	# What keeps logins private is the folders (700): a file inside one is out of others' reach whatever its mode, and
	# Claude Code writes its own logs and caches there 644. So: the three folders and their direct subfolders (the
	# accounts), and every login file as a second line of defence. -perm /077 is GNU only (BSD and macOS find reject
	# it): any group or other bit, spelled the portable way.
	f=$(find "$ROOT" "$STATE" "$CACHE" -maxdepth 1 -type d \( -perm -040 -o -perm -020 -o -perm -010 -o -perm -004 -o \
		-perm -002 -o -perm -001 \) 2>/dev/null | head -n 1)
	[ -n "$f" ] || f=$(find "$ROOT" -maxdepth 2 -name .credentials.json -type f \( -perm -040 -o -perm -020 -o -perm -010 -o \
		-perm -004 -o -perm -002 -o -perm -001 \) 2>/dev/null | head -n 1)
	if [ -n "$f" ]; then
		echo "  PROBLEM  others can read $f: chmod -R go-rwx $ROOT $STATE $CACHE"
		bad=1
	fi
	[ "$bad" = 0 ] && echo "all good" || return 1
}
