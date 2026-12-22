# --- local-model accounts (Ollama via local-llm) ------------------------------
# claude-local = Claude Code on a local Ollama model (`local-llm code`, a separate tool from the
# claude-best-practices kit): when local-llm is installed, ls ends with one line saying which model
# answers. Asked while the readings are fetched (fetch_all's wait covers it); CSW_LOCAL=0 hides it.
local_start() {
	local a
	LOCAL_OUT=
	if [ "${CSW_LOCAL-1}" = 0 ] || ! command -v local-llm >/dev/null 2>&1; then return 0; fi
	load_accounts
	for a in $ACCOUNTS; do [ ! -e "$ROOT/$a/$LOCAL_MARK" ] || return 0; done # its own row says it
	[ -d "$CACHE" ] || mkdir -p "$CACHE"
	LOCAL_OUT=$CACHE/local-llm.txt
	# a probe costs a round trip to Ollama (seconds when it is off): an answer is reused for TTL seconds, like a usage
	# reading; "nothing reachable" (an empty file) is asked again each time, so a model that comes up shows at once
	if [ "$TTL" -gt 0 ] && [ -s "$LOCAL_OUT" ] && a=$(mtime "$LOCAL_OUT") && [ $(($(date +%s) - a)) -lt "$TTL" ]; then
		return 0
	fi
	# || : because set -e would end this group at a failed probe, before the (empty) answer is saved
	{ local-llm status --code >"$LOCAL_OUT.$$" 2>/dev/null </dev/null || :; mv -f "$LOCAL_OUT.$$" "$LOCAL_OUT"; } &
}

local_line() {
	local s host
	[ -n "${LOCAL_OUT-}" ] || return 0
	wait
	s=$(cat "$LOCAL_OUT" 2>/dev/null) || s=
	case $s in
	*' @ '*)
		host=${s#* @ }
		printf '  %-10s %s @ %s · no usage limits · claude-local\n' local "${s%% @ *}" "${host#*://}"
		;;
	*) printf '  %-10s %s\n' local 'no local model reachable (Ollama not running?)' ;;
	esac
}

# set a local account's URLs ('' = local-llm's own order): written whole (temp + rename), and its cached reading
# dropped so the next ls asks the new servers instead of showing a reading up to TTL seconds old
local_set() {
	printf '%s\n' "$2" >"$ROOT/$1/$LOCAL_MARK.tmp" && mv -f "$ROOT/$1/$LOCAL_MARK.tmp" "$ROOT/$1/$LOCAL_MARK"
	rm -f "$CACHE/$1.json"
}

# a local account's pinned URLs (line 1 of its marker; empty = local-llm's own order) in LOCAL_H
local_hosts() {
	LOCAL_H=
	read -r LOCAL_H <"$ROOT/$1/$LOCAL_MARK" 2>/dev/null || true
}

# a local account's "reading": which model answers (one line, cached like a usage reading)
local_json() { # local_json OUT NAME
	local s host
	local_hosts "$2"
	if has local-llm; then
		if [ -n "$LOCAL_H" ]; then s=$(LOCAL_LLM_HOSTS=$LOCAL_H local-llm status --code 2>/dev/null </dev/null) || s=''
		else s=$(local-llm status --code 2>/dev/null </dev/null) || s=''; fi
	else s=''; fi
	case $s in
	*' @ '*) host=${s#* @ }; s="${s%% @ *} @ ${host#*://} · no usage limits" ;;
	'') if ! has local-llm; then s='local-llm not installed'
		elif [ -n "$LOCAL_H" ]; then s="not reachable at $LOCAL_H (Ollama off or tunnel paused?)"
		else s='no local model reachable (Ollama not running?)'; fi ;;
	esac
	jq -n --arg s "$s" '{local: $s}' >"$1"
}

# picking the local row starts claude-local (the current account stays); an account named "local" wins
pick_local() {
	[ "$1" = local ] && [ -n "${LOCAL_OUT-}" ] && [ ! -d "$ROOT/local" ] || return 0
	exec local-llm code
}
