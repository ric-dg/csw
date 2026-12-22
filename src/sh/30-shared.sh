# --- shared data --------------------------------------------------------------
# share DIR ITEM: point DIR/ITEM at the shared copy. An account's own folder (a former standalone config dir, or
# Claude Code run before csw linked it) is merged in first, so its conversations stay listed in every account; only
# what clashes with the shared copy is kept aside, under DIR/.unshared/ (csw doctor lists it, csw rm keeps it).
share() {
	if [ -L "$1/$2" ]; then
		[ ! "$1/$2" -ef "$SHARED/$2" ] || return 0
		warn "${1##*/}/$2 pointed at $(readlink "$1/$2"); it now points at $SHARED/$2"
		rm -f "$1/$2"
	elif [ -d "$1/$2" ] && [ -d "$SHARED/$2" ]; then
		merge_into "$1/$2" "$SHARED/$2"
		rmdir "$1/$2" 2>/dev/null || set_aside "$1" "$2"
	elif [ -e "$1/$2" ]; then
		if [ -f "$SHARED/$2" ] && cmp -s "$1/$2" "$SHARED/$2"; then rm -f "$1/$2"; else set_aside "$1" "$2"; fi
	fi
	ln -s "$SHARED/$2" "$1/$2"
}

# merge_into SRC DST: move SRC's entries into DST without overwriting anything. Folders merge recursively (projects/
# holds one folder per working directory, sessions inside are UUID-named); an identical file is dropped; a clashing
# one stays in SRC.
merge_into() {
	local e n
	for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		n=${e##*/}
		if [ ! -e "$2/$n" ] && [ ! -L "$2/$n" ]; then
			mv "$e" "$2/$n"
		elif [ -d "$e" ] && [ ! -L "$e" ] && [ -d "$2/$n" ]; then
			merge_into "$e" "$2/$n"
			rmdir "$e" 2>/dev/null || true
		elif [ -f "$e" ] && cmp -s "$e" "$2/$n"; then
			rm -f "$e"
		fi
	done
}

set_aside() { # set_aside DIR ITEM: keep what could not be shared under DIR/.unshared/, dated
	mkdir -p "$1/.unshared"
	mv "$1/$2" "$1/.unshared/$2.$(date +%Y%m%d-%H%M%S)"
	# a merged prompt history is expected here; anything else is worth a look
	[ "$2" = history.jsonl ] || warn "${1##*/}/$2 clashed with the shared copy: kept in $1/.unshared/ (csw doctor lists it)"
}

# merge_history FILE: add an account's own prompt history (older csw made one when ~/.claude had none) to the
# shared one. Lines are kept byte for byte: exact duplicates dropped, then a stable sort by "timestamp", so up-arrow
# and ctrl-r see one timeline. Running sessions append to the shared file, so it is merged under the lock Claude
# Code's proper-lockfile takes (<file>.lock), and redone if the file still grew meanwhile; then renamed into place
# (Claude Code opens the file per write, so no writer keeps the old one). The account's copy goes to .unshared/.
merge_history() {
	local h=$SHARED/history.jsonl t=$SHARED/history.jsonl.csw.$$ n=0 size
	if ! lock "$h.lock"; then warn "the shared prompt history stays locked: $1 is kept under .unshared/"; return 0; fi
	while :; do
		size=$(wc -c <"$h")
		awk 'NF && !seen[$0]++ {
			t = 0
			if (match($0, /"timestamp": *[0-9]+/)) { t = substr($0, RSTART, RLENGTH); sub(/.*: */, "", t) }
			printf "%s\t%d\t%s\n", t, NR, $0
		}' "$h" "$1" | sort -t '	' -k1,1n -k2,2n | cut -f3- >"$t"
		n=$((n + 1))
		[ "$(wc -c <"$h")" != "$size" ] && [ "$n" -lt 5 ] || break
	done
	# a pipeline reports only its last command: an empty result for non-empty input means a step failed
	if [ -s "$t" ] || { [ ! -s "$h" ] && [ ! -s "$1" ]; }; then
		# a linked history (dotfiles) is written through, not replaced by a plain file
		if [ -L "$h" ]; then cat "$t" >"$h" && rm -f "$t"; else mv -f "$t" "$h"; fi
	else
		rm -f "$t"
		warn "could not merge $1 into $h: it stays under .unshared/"
	fi
	unlock "$h.lock"
}

link() {
	local d=$ROOT/$1 n
	mkdir -p "$d"
	chmod 700 "$d"
	for n in $SHARE_DIRS; do
		[ -d "$SHARED/$n" ] || mkdir -p "$SHARED/$n"
		share "$d" "$n"
	done
	# the prompt history is always shared: made when missing, or each account would start its own copy
	[ -e "$SHARED/history.jsonl" ] || : >>"$SHARED/history.jsonl"
	if [ -f "$d/history.jsonl" ] && [ ! -L "$d/history.jsonl" ]; then merge_history "$d/history.jsonl"; fi
	for n in $SHARE_FILES; do
		if [ -e "$SHARED/$n" ]; then share "$d" "$n"; fi
	done
}

# unshared DIR: the shared items DIR does not link (space-separated) in UNSHARED; status 0 when there are none
unshared() {
	local n
	UNSHARED=
	# a link counts only when it reaches the shared copy (-ef: a test builtin, no fork); a dangling or stray one does not
	for n in $SHARE_DIRS; do [ -L "$1/$n" ] && [ "$1/$n" -ef "$SHARED/$n" ] || UNSHARED="$UNSHARED $n"; done
	# the history must always be linked (link makes it); the other files only when the shared copy exists
	for n in $SHARE_FILES; do
		{ [ -L "$1/$n" ] && [ "$1/$n" -ef "$SHARED/$n" ]; } || { [ "$n" != history.jsonl ] && [ ! -e "$SHARED/$n" ]; } ||
			UNSHARED="$UNSHARED $n"
	done
	UNSHARED=${UNSHARED# }
	[ -z "$UNSHARED" ]
}
