# --- login storage (a file, or the macOS Keychain) ----------------------------
# Claude Code keeps an account's login in <config>/.credentials.json or, on macOS, in the
# Keychain item "Claude Code-credentials-<first 8 hex digits of sha256(config dir)>"
# (account: the user name), and then deletes the file. csw reads either. A Keychain login
# is copied into a private temp file (.refresh.PID.login, swept like refresh's own temp
# files) for one fetch or refresh, and a refreshed one is written back the way Claude Code
# writes it: hex, as a `security -i` command on stdin, so no token is ever on a command line.
# CSW_KEYCHAIN=0 turns the Keychain off (only .credentials.json is read).

keychain_item() { # keychain_item NAME: KC = NAME's Keychain item; 1 = no Keychain here
	local h
	[ "${CSW_KEYCHAIN-}" != 0 ] && has security || return 1
	h=$(printf %s "$ROOT/$1" | if has sha256sum; then sha256sum; else shasum -a 256; fi) || return 1
	KC="Claude Code-credentials-${h%"${h#????????}"}"
	KC_USER=${USER:-$(id -un)}
}

login_open() { # login_open NAME: LOGIN = a file holding NAME's login, KC = its Keychain item or ''; 1 = no login
	LOGIN=$ROOT/$1/.credentials.json KC=
	[ ! -s "$LOGIN" ] || return 0
	keychain_item "$1" || { KC=; return 1; }
	LOGIN=$ROOT/$1/.refresh.$$.login
	if security find-generic-password -a "$KC_USER" -s "$KC" -w >"$LOGIN" 2>/dev/null && [ -s "$LOGIN" ]; then return 0; fi
	rm -f "$LOGIN"
	KC=
	return 1
}

login_close() { [ -z "$KC" ] || rm -f "$LOGIN"; } # drop the temp copy of a Keychain login

# login_save NEW: make the file NEW the login that login_open found. A file: atomic rename.
# The Keychain: written as Claude Code does, then read back and compared; a login too long
# for one `security -i` line (Claude Code would split it) is refused rather than put in argv.
login_save() {
	local cmd
	if [ -z "$KC" ]; then chmod 600 "$1" && mv -f "$1" "$LOGIN"; return; fi
	cmd=$(printf 'add-generic-password -U -a "%s" -s "%s" -X "' "$KC_USER" "$KC"
		jq -cj . "$1" | od -An -v -tx1 | tr -d ' \n'
		printf '"') || return 1
	[ "${#cmd}" -le 4000 ] || return 1
	printf '%s\n' "$cmd" | security -i >/dev/null 2>&1 || return 1
	security find-generic-password -a "$KC_USER" -s "$KC" -w >"$LOGIN" 2>/dev/null &&
		jq -e --slurpfile n "$1" '. == $n[0]' "$LOGIN" >/dev/null 2>&1 || return 1
	rm -f "$1"
}

login_where() { # login_where NAME: WHERE = file | keychain | '' (no secret is read)
	WHERE=''
	if [ -s "$ROOT/$1/.credentials.json" ]; then
		WHERE='file'
	elif keychain_item "$1" && security find-generic-password -a "$KC_USER" -s "$KC" >/dev/null 2>&1; then
		WHERE='keychain'
	fi
}
