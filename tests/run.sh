#!/bin/sh
# csw test suite: no network and no real logins. Fake curl / GNU wget / BusyBox wget /
# claude emulate Anthropic's endpoints (tests/fakes/). Every scenario runs under each
# available shell (dash, bash, busybox ash) and each HTTP client.
#
#   tests/run.sh            all shells x all clients
#   SHELLS=dash tests/run.sh
# shellcheck disable=SC2016 # sh -c snippets and generated fake scripts: their $ expand later, in that shell, on purpose
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
CSW=$HERE/../csw
FAKES=$HERE/fakes
export FAKES
PASS=0 FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL [%s/%s] %s\n' "$SH" "$CLIENT" "$*"; }
check() { # check DESCRIPTION COMMAND...
	d=$1; shift
	if "$@" >/dev/null 2>&1; then ok; else bad "$d"; fi
}
has_text() { printf '%s' "$1" | grep -q -- "$2"; }
fails_text() { ! has_text "$@"; }
# the installers never ask when CI is set (a CI runner has it): the tests decide that themselves (CSW_NO_PROMPT,
# CSW_TEST_ANSWERS), as at a person's terminal
unset CI
# the caller's Claude and local-llm settings must not reach the code under test
unset CLAUDE_CONFIG_DIR LOCAL_LLM_HOSTS LOCAL_LLM_CONFIG_DIR CSW_LOCAL
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # GNU/BusyBox stat, then BSD/macOS stat
# files readable or writable by group or others (-perm /077 is GNU only: BSD and macOS find reject it)
open_files() { find "$@" -type f \( -perm -040 -o -perm -020 -o -perm -010 -o -perm -004 -o -perm -002 -o -perm -001 \); }
ago() { # touch -t stamp for N seconds ago (GNU and BusyBox date -d @, BSD date -r)
	set -- $(($(date +%s) - $1))
	date -d "@$1" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$1" +%Y%m%d%H%M.%S
}

# a bin dir with real tools, minus any HTTP client (each run adds exactly one fake)
BASE=$(mktemp -d)
for t in sh dash bash date cat jq sed grep awk sort head cut tr mktemp mkdir rmdir rm mv cp chmod stat \
	kill ln basename dirname env sleep ls find touch wc printf readlink tail true sha256sum fish cmp zsh od; do
	p=$(command -v "$t" 2>/dev/null) && ln -s "$p" "$BASE/$t"
done
ln -s "$FAKES/claude" "$BASE/claude"

creds() { # creds DIR ACCESS REFRESH EXPIRES_IN_S
	printf '{"claudeAiOauth":{"accessToken":"%s","refreshToken":"%s","expiresAt":%s,"scopes":["user:inference","user:profile"]}}\n' \
		"$2" "$3" "$((($(date +%s) + $4) * 1000))" >"$1/.credentials.json"
	chmod 600 "$1/.credentials.json"
}

run_suite() { # run_suite SHELL CLIENT: runs in a subshell; prints its own counts
	SH=$1 CLIENT=$2 PASS=0 FAIL=0
	W=$(mktemp -d)
	mkdir -p "$W/bin" "$W/shared/projects" "$W/fake"
	case $CLIENT in
	curl) ln -s "$FAKES/curl" "$W/bin/curl" ;;
	gnu-wget) ln -s "$FAKES/wget-gnu" "$W/bin/wget" ;;
	busybox-wget) ln -s "$FAKES/wget-busybox" "$W/bin/wget" ;;
	esac
	export XDG_DATA_HOME="$W/data" XDG_STATE_HOME="$W/state" XDG_CACHE_HOME="$W/cache" \
		CSW_SHARED="$W/shared" CSW_TOKEN_URL=http://fake/token CSW_USAGE_URL=http://fake/usage \
		FAKE_STATE="$W/fake" PATH="$W/bin:$BASE" TMPDIR="$W"
	R=$W/data/claude-accounts
	c() { $SH "$CSW" "$@"; }
	# shellcheck disable=SC2329 # these helpers are called through check()
	# shellcheck disable=SC2329 # these helpers are called through check()
	fails() { ! c "$@"; }
	# shellcheck disable=SC2329
	# shellcheck disable=SC2329
	rm_wrong() { echo nope | c rm w; [ -d "$R/w" ]; }
	# shellcheck disable=SC2329
	# shellcheck disable=SC2329
	rm_right() { echo w | c rm w >/dev/null; [ ! -d "$R/w" ]; }

	check "ls with no accounts says how to add one" has_text "$(c ls 2>/dev/null)" 'no accounts yet: csw add NAME'

	# add: folders, privacy, shared links, first account becomes current
	for a in x y z w; do c add "$a" >/dev/null; done
	check "add creates private dirs" [ "$(mode "$R/x")" = 700 ]
	check "add links projects to the shared dir" [ "$(readlink "$R/y/projects")" = "$W/shared/projects" ]
	check "add links the user rules (~/.claude/rules) too" [ "$(readlink "$R/y/rules")" = "$W/shared/rules" ]
	echo '{}' >"$W/shared/keybindings.json" && c relink >/dev/null
	check "relink shares keybindings.json once it exists" [ "$(readlink "$R/y/keybindings.json")" = "$W/shared/keybindings.json" ]
	check "first account is current" [ "$(cat "$W/state/claude-accounts/current")" = x ]
	creds "$R/x" SECRET-old REFRESH-x -100 # expired: must be refreshed
	creds "$R/y" SECRET-busy REFRESH-y 3600
	creds "$R/z" SECRET-mid REFRESH-z 3600

	# the prompt history is always shared, even when the shared dir had none yet
	check "add links the prompt history though the shared dir had none" \
		[ "$(readlink "$R/x/history.jsonl")" = "$W/shared/history.jsonl" ]
	# an account's own copy (older csw) is merged on relink: time order, exact duplicates once, kept under .unshared
	printf '%s\n' '{"display":"b","timestamp":200}' '{"display":"d","timestamp":400}' >"$W/shared/history.jsonl"
	rm "$R/y/history.jsonl"
	printf '%s\n' '{"display":"a","timestamp":100}' '{"display":"d","timestamp":400}' '{"display":"c","timestamp": 300}' >"$R/y/history.jsonl"
	chmod 600 "$R/y/history.jsonl" # as Claude Code writes it
	mkdir -p "$W/home"
	check "doctor names an item an account does not share" has_text "$(HOME=$W/home c doctor 2>&1)" 'PROBLEM  y does not share: history.jsonl'
	c relink >/dev/null
	check "relink merges an account's own prompt history in time order, once" \
		[ "$(sed 's/.*"display":"\(.\)".*/\1/' "$W/shared/history.jsonl" | tr -d '\n')" = abcd ]
	check "relink links the merged history" [ "$(readlink "$R/y/history.jsonl")" = "$W/shared/history.jsonl" ]
	check "relink keeps the account's own copy under .unshared" sh -c 'ls "$0"/.unshared/history.jsonl.*' "$R/y"
	check "doctor: nothing unshared after relink" fails_text "$(HOME=$W/home c doctor 2>&1)" 'does not share'
	# the case older csw left behind: no shared history at all, an own copy in the account
	mv "$W/shared/history.jsonl" "$W/history.keep" && rm "$R/z/history.jsonl" && : >"$R/z/history.jsonl" && chmod 600 "$R/z/history.jsonl"
	check "doctor names an own history when the shared dir has none" has_text "$(HOME=$W/home c doctor 2>&1)" 'PROBLEM  z does not share: history.jsonl'
	c relink >/dev/null
	check "relink creates the shared history and links it" [ "$(readlink "$R/z/history.jsonl")" = "$W/shared/history.jsonl" ]
	mv -f "$W/history.keep" "$W/shared/history.jsonl"
	# a claude function copied from an older csw init is reported; the current one is not
	c init sh | sed 's/command claude/command  claude/' >"$W/home/.bashrc"
	check "doctor reports an older claude function" has_text "$(HOME=$W/home c doctor 2>&1)" 'bashrc has an older claude function'
	c init sh >"$W/home/.bashrc"
	check "doctor accepts the current claude function" fails_text "$(HOME=$W/home c doctor 2>&1)" 'older claude function'

	# ls: usage, refresh, rotation, privacy, no leaks
	out=$(c ls 2>"$W/err")
	check "ls shows refreshed x at 10%" has_text "$out" 'x .*10%'
	check "ls shows y at 92%" has_text "$out" 'y .*92%'
	check "ls shows z at 40%" has_text "$out" 'z .*40%'
	check "ls says w is not logged in" has_text "$out" 'w .*not logged in'
	check "ls shows the per-model column when an account has one" has_text "$out" 'MODEL 7-DAY'
	check "ls shows z's Fable weekly limit" has_text "$out" 'z .*Fable 7%'
	check "ls shows - for an account without per-model limits" has_text "$out" 'y .*33%.* - '
	check "ls footer names the time zone with its UTC offset" has_text "$out" 'times in .*(UTC[+-][0-9][0-9]:[0-9][0-9])'
	# the footer's UTC time is worked out from local time and offset (no second date call): a +05:30 zone is 330 min ahead
	# shellcheck disable=SC2329 # called through check()
	utc_math() {
		CSW_TTL=99999 TZ=XST-5:30 c ls 2>/dev/null | sed -n 's/.* \([0-9][0-9]\):\([0-9][0-9]\) here = \([0-9][0-9]\):\([0-9][0-9]\) UTC.*/\1 \2 \3 \4/p' |
			awk '{ d = ($1 * 60 + $2) - ($3 * 60 + $4); exit !((d + 1440) % 1440 == 330) }'
	}
	check "ls footer: UTC time = local time - offset" utc_math
	check "no local line without local-llm" fails_text "$out" '^  local '
	# claude-local line: a stand-in local-llm answers like `local-llm status --code`
	printf '#!/bin/sh\necho "coder @ http://127.0.0.1:11434"\n' >"$W/bin/local-llm"
	chmod +x "$W/bin/local-llm"
	check "ls ends with the local model line when local-llm is installed" has_text "$(c ls 2>/dev/null)" \
		'^  local      coder @ 127.0.0.1:11434 · no usage limits · claude-local$'
	check "CSW_LOCAL=0 hides the local line" fails_text "$(CSW_LOCAL=0 c ls 2>/dev/null)" '^  local '
	printf '#!/bin/sh\necho probed >>"$FAKE_STATE/probes"; echo "coder @ http://127.0.0.1:11434"\n' >"$W/bin/local-llm"
	c ls >/dev/null 2>&1
	check "the local model's answer is reused within TTL (no probe on each ls)" [ ! -e "$FAKE_STATE/probes" ]
	CSW_TTL=0 c ls >/dev/null 2>&1
	check "TTL 0 probes again" [ -s "$FAKE_STATE/probes" ]
	check "CSW_FOOTER=0 (picker reloads) leaves the footer out" fails_text "$(CSW_FOOTER=0 c ls 2>/dev/null)" '^times in'
	# the picker (plain menu: no terminal, no fzf here): typing local starts claude-local, the account stays
	printf '#!/bin/sh\ncase ${1-} in code) echo started >"$FAKE_STATE/local-started" ;; *) echo "coder @ http://127.0.0.1:11434" ;; esac\n' >"$W/bin/local-llm"
	before=$(cat "$W/state/claude-accounts/current")
	echo local | c >/dev/null 2>&1
	check "picker: local starts claude-local" [ -s "$FAKE_STATE/local-started" ]
	check "picker: local keeps the current account" [ "$(cat "$W/state/claude-accounts/current")" = "$before" ]
	# a local account: shared history like any account, Claude Code on the local model, no login, never "best"
	cat >"$W/bin/local-llm" <<'EOF'
#!/bin/sh
case ${1-} in
code) echo "${LOCAL_LLM_CONFIG_DIR-}" >"$FAKE_STATE/local-started"; echo "${LOCAL_LLM_HOSTS-}" >"$FAKE_STATE/local-hosts" ;;
*) h=${LOCAL_LLM_HOSTS:-http://127.0.0.1:11434}; echo "coder @ ${h%%,*}" ;;
esac
EOF
	c add loc --local >/dev/null
	check "add --local: shared links and the marker, no login" \
		sh -c '[ -L "$0/loc/projects" ] && [ -e "$0/loc/.csw-local" ] && [ ! -e "$0/loc/.credentials.json" ]' "$R"
	out=$(c ls 2>/dev/null)
	check "ls: the local account's row names the model" has_text "$out" '^  loc .*coder @ 127.0.0.1:11434 · no usage limits'
	check "ls: no separate local line once a local account exists" fails_text "$out" '^  local '
	check "login refuses a local account" fails login loc
	check "best never picks the local account" fails_text "$(c best 2>&1)" 'now using loc'
	c use loc >/dev/null
	rm -f "$FAKE_STATE/local-started"
	c run >/dev/null 2>&1
	check "run on a local account: local-llm code in that account's folder" grep -qx "$R/loc" "$FAKE_STATE/local-started"
	check "init sh: the fast path hands a local account to csw run" has_text "$(c init sh)" 'csw-local'
	# pinned URLs: local-pc on a tunnel, local-mac on this machine's own Ollama
	c add lpc --local http://127.0.0.1:11435 >/dev/null
	check "add --local URLS: the marker holds the URLs" grep -qx 'http://127.0.0.1:11435' "$R/lpc/.csw-local"
	check "ls: a pinned local account asks its own URLs" has_text "$(CSW_TTL=0 c ls 2>/dev/null)" '^  lpc .*coder @ 127.0.0.1:11435 · no usage limits'
	c use lpc >/dev/null
	c run >/dev/null 2>&1
	check "run on a pinned local account sets LOCAL_LLM_HOSTS" grep -qx 'http://127.0.0.1:11435' "$FAKE_STATE/local-hosts"
	check "add --local rejects odd URLs" fails add bad --local 'http://x;rm'
	check "csw local shows the URLs" has_text "$(c local lpc)" '^http://127.0.0.1:11435$'
	c local lpc http://127.0.0.1:11436 >/dev/null
	check "csw local changes them; ls asks the new ones at once (cached reading dropped)" \
		has_text "$(c ls 2>/dev/null)" '^. lpc .*coder @ 127.0.0.1:11436'
	c local lpc --auto >/dev/null
	check "csw local --auto: the order local-llm picks" has_text "$(c local lpc)" '^auto:'
	# shellcheck disable=SC2329 # called through check()
	bad_urls() { fails local lpc ftp://x && fails local lpc 'http://a:b' && fails local lpc http://x/path && fails local lpc 'http://x,' && fails add bad2 --local 'http://x y'; }
	check "csw local and add refuse anything but http(s)://host[:port]" bad_urls
	check "csw local refuses an account that is not local" fails local x
	echo lpc | c rm lpc >/dev/null
	c use "$before" >/dev/null
	echo loc | c rm loc >/dev/null
	printf '#!/bin/sh\nexit 3\n' >"$W/bin/local-llm"
	check "ls says when no local model answers (asked again: TTL 0)" has_text "$(CSW_TTL=0 c ls 2>/dev/null)" '^  local      no local model reachable'
	check "a failed probe is not reused: asked again on the next ls" has_text "$(c ls 2>/dev/null)" '^  local      no local model reachable'
	rm -f "$W/bin/local-llm"
	check "a shell on Windows says local time, not made-up initials" has_text "$(OS=Windows_NT c ls 2>/dev/null)" \
		'times in local time (UTC'
	out=$(CSW_TTL=99999 c ls --utc 2>/dev/null)
	check "ls --utc shows the reset date and time in UTC" has_text "$out" 'x .*Jan 01 00:00 (.*Jan 05 00:00 ('
	check "ls --utc footer says UTC" has_text "$out" '^times in UTC'
	check "refresh saved the new access token" grep -q SECRET-fresh "$R/x/.credentials.json"
	check "refresh saved the rotated refresh token" grep -q REFRESH-rotated "$R/x/.credentials.json"
	check "refreshed login stays mode 600" [ "$(mode "$R/x/.credentials.json")" = 600 ]
	check "no lock left behind" [ ! -e "$R/x/.oauth_refresh.lock" ] && check "no legacy lock left" [ ! -e "$R/x.lock" ]
	check "no temp files left" [ -z "$(find "$W" -type f \( -name '.refresh.*' -o -name '.request.*' -o -name '.headers.*' -o -name 'csw.*' -o -name '*.tmp' \))" ]
	check "all csw files private" [ -z "$(open_files "$W/data" "$W/state" "$W/cache")" ]
	chmod 644 "$R/z/.credentials.json"
	check "doctor finds a login file others can read (also on macOS)" has_text "$(HOME=$W/home c doctor 2>&1)" 'others can read .*z/.credentials.json'
	chmod 600 "$R/z/.credentials.json"
	# Claude Code writes its own logs 644 inside the account folder (700): out of others' reach, not a problem
	: >"$R/z/daemon.log" && chmod 644 "$R/z/daemon.log"
	check "doctor: a 644 file inside a private account folder is fine" fails_text "$(HOME=$W/home c doctor 2>&1)" 'others can read'
	chmod 755 "$R/z"
	check "doctor finds an account folder others can enter" has_text "$(HOME=$W/home c doctor 2>&1)" 'others can read .*claude-accounts/z'
	chmod 700 "$R/z"
	rm -f "$R/z/daemon.log"
	if [ "$CLIENT" = busybox-wget ]; then
		check "BusyBox wget warns about argv" grep -q 'BusyBox wget' "$W/err"
	else
		check "no token ever in argv" [ ! -s "$W/fake/leaks" ]
	fi

	# without any per-model limit the column is hidden (readings reused: no refetch)
	cp "$W/cache/claude-accounts/z.json" "$W/z.keep"
	jq 'del(.limits)' "$W/z.keep" >"$W/cache/claude-accounts/z.json"
	out=$(CSW_TTL=99999 c ls 2>/dev/null)
	check "per-model column hidden when no account has one" fails_text "$out" 'MODEL 7-DAY'
	mv "$W/z.keep" "$W/cache/claude-accounts/z.json"

	# data safety: an account's own folders (a former standalone config dir) are merged into the shared ones
	c add m >/dev/null
	rm "$R/m/projects" "$R/m/todos"
	mkdir -p "$R/m/projects/-home-p" "$R/m/projects/-home-q" "$R/m/todos" "$W/shared/projects/-home-p"
	echo own >"$R/m/projects/-home-p/aaaa.jsonl"
	echo own-q >"$R/m/projects/-home-q/bbbb.jsonl"
	echo same >"$R/m/projects/-home-p/same.jsonl" && echo same >"$W/shared/projects/-home-p/same.jsonl"
	echo mine >"$R/m/projects/-home-p/clash.jsonl" && echo theirs >"$W/shared/projects/-home-p/clash.jsonl"
	echo t >"$R/m/todos/t1.json"
	c relink >/dev/null 2>"$W/err"
	check "relink merges an account's own sessions into the shared folder" [ "$(cat "$W/shared/projects/-home-p/aaaa.jsonl")" = own ]
	check "relink merges a whole project folder the shared one lacks" [ "$(cat "$W/shared/projects/-home-q/bbbb.jsonl")" = own-q ]
	check "relink merges other shared folders too" [ -s "$W/shared/todos/t1.json" ]
	check "relink never overwrites a shared session" [ "$(cat "$W/shared/projects/-home-p/clash.jsonl")" = theirs ]
	check "relink keeps a clashing session aside" sh -c 'grep -qx mine "$0"/.unshared/projects.*/-home-p/clash.jsonl' "$R/m"
	check "relink says what it kept aside" grep -q 'clashed with the shared copy' "$W/err"
	check "relink links the merged folder" [ "$(readlink "$R/m/projects")" = "$W/shared/projects" ]
	check "doctor lists what was kept aside" has_text "$(HOME=$W/home c doctor 2>&1)" 'm kept aside .*projects\.'
	# a link that points somewhere else (or nowhere) is not "shared"; relink points it at the shared copy
	rm "$R/m/todos" && ln -s "$W/nowhere" "$R/m/todos"
	check "doctor: a stray link does not count as shared" has_text "$(HOME=$W/home c doctor 2>&1)" 'PROBLEM  m does not share: todos'
	c relink >/dev/null 2>&1
	check "relink repoints a stray link" [ "$(readlink "$R/m/todos")" = "$W/shared/todos" ]
	# rm keeps what was kept aside, and forgets the account as the current one
	c use m >/dev/null
	echo m | c rm m >/dev/null
	check "rm keeps an account's set-aside files" sh -c 'grep -qx mine "$0"/removed/m.*/projects.*/-home-p/clash.jsonl' "$W/state/claude-accounts"
	check "rm of the current account clears the choice" [ ! -e "$W/state/claude-accounts/current" ]
	c use x >/dev/null

	# macOS Keychain logins (a fake `security`): read, refresh written back on stdin, doctor, rm
	ln -s "$FAKES/security" "$W/bin/security"
	c add kc >/dev/null
	h=$(printf %s "$R/kc" | sha256sum | cut -c1-8)
	kcf="$W/fake/keychain/tester@Claude Code-credentials-$h"
	mkdir -p "$W/fake/keychain"
	creds "$W" SECRET-kcold REFRESH-kc -100
	jq -cj '. + {mcpOAuth: {s: {accessToken: "MCP-KEEP"}}}' "$W/.credentials.json" >"$kcf" && rm "$W/.credentials.json"
	: >"$W/fake/security-argv"
	out=$(USER=tester CSW_TTL=0 c ls 2>/dev/null)
	check "ls reads a Keychain login (expired: refreshed first)" has_text "$out" '^. kc .*10%'
	check "the refreshed login is written back to the Keychain item" grep -q SECRET-fresh "$kcf"
	check "the Keychain item gets the rotated refresh token" grep -q REFRESH-rotated "$kcf"
	check "a Keychain write keeps the item's other keys" grep -q MCP-KEEP "$kcf"
	check "no token on security's command line" fails_text "$(cat "$W/fake/security-argv")" 'SECRET\|REFRESH\|MCP'
	check "a Keychain login creates no login file" [ ! -e "$R/kc/.credentials.json" ]
	check "no temp copy of a Keychain login left" [ -z "$(find "$R/kc" -name '.refresh.*')" ]
	check "doctor shows a Keychain login" has_text "$(USER=tester HOME=$W/home c doctor 2>&1)" '^  kc  *login:keychain'
	check "CSW_KEYCHAIN=0 reads no Keychain" has_text "$(USER=tester CSW_KEYCHAIN=0 CSW_TTL=0 c ls 2>/dev/null)" '^. kc .*not logged in'
	check "the Keychain item is per user" has_text "$(USER=other CSW_TTL=0 c ls 2>/dev/null)" '^. kc .*not logged in'
	creds "$W" SECRET-kcstuck REFRESH-kc -100
	jq -cj . "$W/.credentials.json" >"$kcf" && rm "$W/.credentials.json"
	USER=tester FAKE_SECURITY_NOWRITE=1 CSW_TTL=0 c ls >/dev/null 2>&1
	check "a Keychain write that does not stick is not trusted" grep -q SECRET-kcstuck "$kcf"
	check "...and the server's new login is kept for recovery" sh -c 'ls "$0"/.refresh-reply.*.json' "$R/kc"
	rm -f "$R/kc"/.refresh-reply.*.json
	echo kc | USER=tester c rm kc >"$W/out" 2>&1
	check "rm removes the account's Keychain login" [ ! -e "$kcf" ]
	check "rm says it removed the Keychain login" grep -q 'removed kc.s login from the Keychain' "$W/out"
	rm -f "$W/bin/security"

	# refresh: a 2xx reply without a usable token is never saved as the login
	for reply in empty notoken; do
		creds "$R/z" SECRET-mid REFRESH-z -100
		out=$(FAKE_TOKEN_REPLY=$reply CSW_TTL=0 c ls 2>/dev/null)
		check "refresh: a $reply reply keeps the old login" grep -q '"refreshToken":"REFRESH-z"' "$R/z/.credentials.json"
		check "refresh: a $reply reply writes no null token" fails_text "$(cat "$R/z/.credentials.json")" 'null'
		check "refresh: a $reply reply says the login expired" has_text "$out" 'z .*login expired'
	done
	creds "$R/z" SECRET-mid REFRESH-z 3600
	# temp files a killed csw left (they hold tokens) are removed; those of a live process stay
	sleep 30 & live=$!
	: >"$W/cache/claude-accounts/.headers.x.999999" && : >"$W/cache/claude-accounts/.headers.x.$live"
	CSW_TTL=0 c ls >/dev/null 2>&1
	check "ls removes a dead process's header file" [ ! -e "$W/cache/claude-accounts/.headers.x.999999" ]
	check "ls keeps a live process's header file" [ -e "$W/cache/claude-accounts/.headers.x.$live" ]
	kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
	rm -f "$W/cache/claude-accounts/.headers.x.$live"
	# a host the fake endpoint does not know fails like a failed name lookup (curl exit 6); wget has no such code
	out=$(CSW_TTL=0 CSW_USAGE_URL=http://nohost.invalid/stats c ls 2>/dev/null)
	if [ "$CLIENT" = curl ]; then
		check "ls names a failed name lookup (curl exit 6)" has_text "$out" '^. x .*usage unavailable (DNS: cannot resolve nohost.invalid)'
	else
		check "ls keeps the general message when wget fails" has_text "$out" '^. x .*usage unavailable (network or rate limit)'
	fi
	rm -f "$W/cache/claude-accounts"/*.json # the next tests read real readings

	# best / use / auto / run
	check "best picks the emptiest account" has_text "$(c best)" 'now using x'
	c use y >/dev/null
	c auto 90 >/dev/null
	c auto 95 >/dev/null
	rm -f "$FAKE_STATE/usage-calls"
	CSW_TTL=0 c run >/dev/null 2>&1
	check "auto under the threshold asks only the current account's usage" [ "$(wc -l <"$FAKE_STATE/usage-calls")" -eq 1 ]
	c auto 90 >/dev/null
	rm -f "$FAKE_STATE/usage-calls"
	out=$(CSW_TTL=0 c run --flag 2>&1)
	check "auto-switch leaves y at 92%" has_text "$out" 'switching to x'
	check "auto-switch asks each logged-in account once" \
		[ "$(wc -l <"$FAKE_STATE/usage-calls")" -eq "$(sh -c 'set -- "$0"/*/.credentials.json; echo $#' "$R")" ]
	check "run starts claude in the chosen account" has_text "$out" "dir=$R/x args=--flag"
	check "auto-switch remembers the new account" [ "$(cat "$W/state/claude-accounts/current")" = x ]
	c auto off >/dev/null
	check "auto off" [ ! -e "$W/state/claude-accounts/auto" ]

	# plain menu without a terminal / fzf
	check "plain menu switches" has_text "$(echo z | c 2>&1)" 'now using z'

	# errors and names
	check "unknown account rejected" fails use nope
	check "bad name rejected" fails add "a b"
	check "unknown command fails" fails frobnicate
	check "version" has_text "$(c version)" '^csw [0-9]'

	# rm: wrong confirmation cancels, right one removes
	check "rm cancelled by a wrong name" rm_wrong
	check "rm removes after confirmation" rm_right

	# missing tools are named with an install hint
	out=$(PATH="$W/bin" $SH "$CSW" ls 2>&1 || true)
	check "missing jq is reported with a hint" has_text "$out" 'missing:.*jq'

	if [ "$CLIENT" = curl ]; then
		# csw init: the fast path starts claude directly; with auto on it defers to csw
		c use x >/dev/null
		printf '#!/bin/sh\necho CSW-CALLED "$@"\n' >"$W/bin/csw"
		chmod +x "$W/bin/csw"
		c init sh >"$W/init.sh"
		# shellcheck disable=SC2016 # expanded by the inner shell, on purpose
		out=$($SH -c '. "$1"; shift; claude "$@"' _ "$W/init.sh" --hi)
		check "init sh: fast path starts claude directly" has_text "$out" "dir=$R/x args=--hi"
		c auto 90 >/dev/null
		# shellcheck disable=SC2016
		out=$($SH -c '. "$1"; claude --hi' _ "$W/init.sh")
		check "init sh: auto on defers to csw run" has_text "$out" 'CSW-CALLED run --hi'
		c auto off >/dev/null
		# zsh: the macOS default shell; the function must parse and take the fast path there too
		if command -v zsh >/dev/null 2>&1; then
			out=$(zsh -fc '. "$1"; shift; claude "$@"' _ "$W/init.sh" --hi)
			check "init sh in zsh: fast path starts claude directly" has_text "$out" "dir=$R/x args=--hi"
		fi
		if command -v fish >/dev/null 2>&1; then
			c init fish >"$W/init.fish"
			out=$(fish --no-config -c "source $W/init.fish; claude --hi")
			check "init fish: fast path starts claude directly" has_text "$out" "dir=$R/x args=--hi"
		fi
		rm "$R/x/history.jsonl" && : >"$R/x/history.jsonl" && chmod 600 "$R/x/history.jsonl"
		# shellcheck disable=SC2016
		out=$($SH -c '. "$1"; claude --hi' _ "$W/init.sh")
		check "init sh: an unshared prompt history defers to csw run" has_text "$out" 'CSW-CALLED run --hi'
		rm -f "$W/bin/csw"
		c run >/dev/null 2>&1
		check "run re-links an unshared prompt history" [ -L "$R/x/history.jsonl" ]

		# stale lock from a crashed holder (2 minutes old) is taken over
		creds "$R/z" SECRET-mid REFRESH-z -100
		mkdir "$R/z/.oauth_refresh.lock"
		touch -t "$(ago 120)" "$R/z/.oauth_refresh.lock" # -t, not -d '-2 min': BusyBox touch has no relative dates
		CSW_TTL=0 c ls >/dev/null
		check "stale lock taken over and login refreshed" grep -q SECRET-fresh "$R/z/.credentials.json"

		# live lock: "Claude Code" holds it, refreshes, releases; csw waits and skips its refresh
		creds "$R/z" SECRET-mid REFRESH-z -100
		before=$(cat "$W/fake/refreshes")
		mkdir "$R/z.lock"
		(sleep 2; creds "$R/z" SECRET-mid REFRESH-z 3600; rmdir "$R/z.lock") &
		CSW_TTL=0 c ls >/dev/null
		wait
		check "csw waits for a live lock and skips a refresh Claude already did" [ "$(cat "$W/fake/refreshes")" = "$before" ]

		# edit safety: the same file is rewritten in place (same inode, shifted bytes)
		# while a slow login waits, as an editor or update would do
		cp "$CSW" "$W/csw-copy"
		{ head -n 30 "$CSW"; i=0; while [ $i -lt 300 ]; do echo "# padding $i"; i=$((i + 1)); done; tail -n +31 "$CSW"; } >"$W/csw-mod"
		(sleep 1; cat "$W/csw-mod" >"$W/csw-copy") &
		out=$(FAKE_SLOW_LOGIN=2 $SH "$W/csw-copy" add v 2>&1)
		wait
		# shellcheck disable=SC2016 # $0 expands in the inner sh, on purpose
		# shellcheck disable=SC2016 # $0 expands in the inner sh, on purpose
		check "editing csw during a run does not break it" sh -c '! printf "%s" "$0" | grep -qi "syntax error"' "$out"
	fi
	rm -rf "$W"
	echo "COUNTS $PASS $FAIL"
}

installer_tests() { # runs once, in a subshell, with a fake GitHub release
	SH=installer CLIENT=$1 PASS=0 FAIL=0
	W=$(mktemp -d)
	mkdir -p "$W/bin" "$W/release" "$W/home"
	cp "$CSW" "$W/release/csw"
	(cd "$W/release" && sha256sum csw >csw.sha256)
	# fake curl that serves the release folder for github.com/test/csw/releases/...
	cat >"$W/bin/curl" <<'FAKE'
#!/bin/sh
out= url=
while [ $# -gt 0 ]; do case $1 in -o) shift; out=$1 ;; -*) ;; --proto) shift ;; *) url=$1 ;; esac; shift; done
case $url in https://github.com/test/csw/releases/*/download/*|https://github.com/test/csw/releases/download/*/*) ;; *) exit 22 ;; esac
cp "$RELEASE/${url##*/}" "$out"
FAKE
	chmod +x "$W/bin/curl"
	mkdir -p "$W/tmp"
	export TMPDIR="$W/tmp" HOME="$W/home" PATH="$W/bin:$BASE" RELEASE="$W/release" CSW_REPO=test/csw \
		XDG_DATA_HOME="$W/home/data" XDG_STATE_HOME="$W/home/state" XDG_CACHE_HOME="$W/home/cache" \
		XDG_CONFIG_HOME="$W/home/.config" CSW_NO_PROMPT=1 # never waits for an answer, even run from a terminal
	unset ZDOTDIR
	B=$W/home/.local/bin
	i() { sh "$HERE/../install.sh" "$@"; }

	out=$(i --from "$CSW" 2>&1)
	check "installer: local install" [ -x "$B/csw" ]
	check "installer: warns when bin dir is not on PATH" has_text "$out" 'not on your PATH'
	out=$(i 2>&1)
	check "installer: release download verifies checksum" has_text "$out" 'checksum OK'
	check "installer: installed copy runs" has_text "$("$B/csw" version)" '^csw '
	check "installer: no temp file left in bin dir" [ ! -e "$B/.csw.new" ]
	echo '# tampered' >>"$W/release/csw"
	out=$(i 2>&1 || true)
	check "installer: refuses a tampered download" has_text "$out" 'checksum mismatch'
	check "installer: keeps the old copy on mismatch" sh -n "$B/csw"
	mkdir -p "$XDG_DATA_HOME/claude-accounts/a"
	i --uninstall >/dev/null
	check "installer: uninstall removes csw" [ ! -e "$B/csw" ]
	check "installer: uninstall keeps logins by default" [ -d "$XDG_DATA_HOME/claude-accounts/a" ]
	i --from "$CSW" >/dev/null && i --uninstall --purge >/dev/null
	check "installer: --purge deletes csw data" [ ! -e "$XDG_DATA_HOME/claude-accounts" ]
	check "installer: temp dirs cleaned up" [ -z "$(ls -A "$W/tmp")" ]
	# shellcheck disable=SC2016
	# shellcheck disable=SC2016
	check "installer: unknown option fails" sh -c '! sh "$0" --bogus' "$HERE/../install.sh"
	# questions (answers scripted): Enter = PATH yes, Enter = function yes; into ~/.bashrc for SHELL=bash
	unset CSW_NO_PROMPT
	printf '# mine\n' >"$HOME/.bashrc"
	out=$(SHELL=/bin/bash CSW_TEST_ANSWERS=.,. i --from "$CSW" 2>&1)
	check "installer: asks about PATH and the function" has_text "$out" 'PATH in .*bashrc.*\[Y/n\]'
	check "installer: rc block has PATH and the claude function" sh -c 'grep -q "PATH=$1:" "$0" && grep -q "^claude()" "$0" && grep -q "^# mine" "$0"' "$HOME/.bashrc" "$B"
	check "installer: rc block works in a new shell" sh -c '. "$0"; command -v csw && type claude' "$HOME/.bashrc"
	out=$(SHELL=/bin/bash CSW_TEST_ANSWERS=n i --from "$CSW" 2>&1)
	check "installer: rerun keeps the PATH line it added" sh -c 'grep -q "PATH=$1:" "$0" && [ "$(grep -c ">>> csw >>>" "$0")" = 1 ]' "$HOME/.bashrc" "$B"
	check "installer: answering n leaves the function out" sh -c '! grep -q "^claude()" "$0"' "$HOME/.bashrc"
	i --uninstall >/dev/null
	check "installer: uninstall removes the rc block, keeps the rest" sh -c '! grep -q "csw" "$0" && grep -q "^# mine" "$0"' "$HOME/.bashrc"
	# csw's folders mentioned, or claude-<name> functions, are not a csw setup: the installer still offers the function
	mkdir -p "$HOME/.config/zsh"
	printf '# accounts: ~/.local/share/claude-accounts\nclaude-w() { :; }\n' >"$HOME/.config/zsh/local.zsh"
	out=$(SHELL=/bin/bash CSW_TEST_ANSWERS=.,. i --from "$CSW" 2>&1)
	check "installer: a mention of claude-accounts or claude-NAME is not a csw setup" has_text "$out" 'fast .claude. function'
	i --uninstall >/dev/null
	rm "$HOME/.config/zsh/local.zsh"
	# a config that already sets up csw (dotfiles) is not asked about; a linked rc is never edited
	mkdir -p "$HOME/.config/fish/conf.d" "$W/dotfiles"
	echo 'csw init fish | source' >"$HOME/.config/fish/conf.d/mine.fish"
	echo '# dotfiles' >"$W/dotfiles/zshrc" && ln -sf "$W/dotfiles/zshrc" "$HOME/.zshrc"
	out=$(SHELL=/bin/zsh CSW_TEST_ANSWERS=y i --from "$CSW" 2>&1)
	check "installer: does not ask about the function when the config sets up csw" sh -c '! printf "%s" "$0" | grep -q "claude. function"' "$out"
	check "installer: never edits a linked rc file, prints the lines" sh -c '[ "$(cat "$1")" = "# dotfiles" ] && printf "%s" "$0" | grep -q "is a link"' "$out" "$W/dotfiles/zshrc"
	i --uninstall >/dev/null
	export CSW_NO_PROMPT=1
	rm -rf "$W"
	echo "COUNTS $PASS $FAIL"
}

SHELLS=${SHELLS:-}
if [ -z "$SHELLS" ]; then
	for s in dash bash; do command -v $s >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
	command -v busybox >/dev/null 2>&1 && SHELLS="$SHELLS busybox-ash"
fi
for s in $SHELLS; do
	# absolute path: some tests run csw with a PATH that has no shells on it
	if [ "$s" = busybox-ash ]; then sh_cmd="$(command -v busybox) ash"; else sh_cmd=$(command -v "$s"); fi
	for client in curl gnu-wget busybox-wget; do
		out=$( (run_suite "$sh_cmd" "$client") 2>&1)
		counts=$(printf '%s\n' "$out" | sed -n 's/^COUNTS //p')
		PASS=$((PASS + ${counts%% *})) FAIL=$((FAIL + ${counts##* }))
		if [ "${counts##* }" = 0 ]; then
			printf '  ok   [%s/%s] %s checks\n' "$s" "$client" "${counts%% *}"
		else
			printf '%s\n' "$out" | grep '^  FAIL'
		fi
	done
done
out=$( (installer_tests curl) 2>&1)
counts=$(printf '%s\n' "$out" | sed -n 's/^COUNTS //p')
PASS=$((PASS + ${counts%% *})) FAIL=$((FAIL + ${counts##* }))
if [ "${counts##* }" = 0 ]; then printf '  ok   [installer] %s checks\n' "${counts%% *}"; else printf '%s\n' "$out" | grep '^  FAIL'; fi

rm -rf "$BASE"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
