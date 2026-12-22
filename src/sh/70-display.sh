# --- display (rows, table, time zone, best account) ---------------------------
# one TSV row per account (name 5h% 5h-reset 7d% 7d-reset per-model note), one jq call for all.
# per-model = the reply's weekly_scoped limits (e.g. "Fable 3%"), by display name, so a
# model Anthropic adds later shows up too; "-" when the account has none.
rows() {
	local a running=' '
	load_accounts
	load_current
	set --
	for a in $ACCOUNTS; do
		[ -s "$CACHE/$a.json" ] || err_json "$CACHE/$a.json" "no reading yet"
		if in_use "$a"; then running="$running$a "; fi
		set -- "$@" "$CACHE/$a.json"
	done
	[ $# -gt 0 ] || return 0
	jq -r --arg cur "$CUR" --arg running "$running" '
		def rel($s): if $s < 0 then "now"
			elif $s < 3600 then "\($s / 60 | floor)m"
			elif $s < 86400 then "\($s / 3600 | floor)h\(($s % 3600) / 60 | floor | tostring | if length < 2 then "0" + . else . end)m"
			else "\($s / 86400 | floor)d\(($s % 86400) / 3600 | floor)h" end;
		# "Nov 13 13:20 (2h54m)": local time (or UTC with --utc, via TZ) plus the countdown
		def rst(w): (w.resets_at // null) as $r | if $r == null then "" else
			(try ($r | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) catch null) as $t |
			# round to the nearest minute: resets arrive as e.g. 19:59:59.8 (shown as 20:00, like /usage)
			if $t == null then $r else "\($t + 30 | strflocaltime("%b %d %H:%M")) (\(rel($t - now)))" end end;
		def pct(w): if (w.utilization // null) == null then "-" else "\(w.utilization | floor)%" end;
		def scoped: [.limits[]? | select(.kind == "weekly_scoped" and (.percent // null) != null)
			| "\(.scope.model.display_name // "model") \(.percent | floor)%"] | if length == 0 then "-" else join(" · ") end;
		(input_filename | sub(".*/"; "") | sub("\\.json$"; "")) as $a
		| ([if $a == $cur then "current" else empty end,
		    if ($running | contains(" " + $a + " ")) then "running" else empty end] | join(", ")) as $note
		| if .local then [$a, "-", "", "-", "", "-", ([.local, $note] | map(select(. != "")) | join(", "))]
		elif .error then [$a, "-", "", "-", "", "-", .error] else
			[$a, pct(.five_hour), rst(.five_hour), pct(.seven_day), rst(.seven_day), scoped, $note] end
		| @tsv' "$@"
}

# which clock the RESETS column uses; "PST" alone is ambiguous, so show the offset too
tz_note() {
	local z off name hm m o
	if [ "${CSW_UTC-}" = 1 ]; then echo "times in UTC (csw ls without --utc: local time)"; return; fi
	z=$(date '+%Z %z %H:%M')
	off=${z#* }
	off=${off%% *}
	name=${z%% *}
	hm=${z##* }
	# a shell on Windows (busybox-w32, Git Bash) makes %Z from the Windows zone name's initials ("MPST"),
	# which looks like a real abbreviation but is not one
	[ "${OS-}" != Windows_NT ] || name='local time'
	# UTC = local time - offset, in shell arithmetic (one date call, not two); 1x prefixes keep "08" from being octal
	m=$((1${hm%:*} * 60 + 1${hm#*:} - 6100))
	o=${off#?}
	o=$((1${o%??} * 60 + 1${o#??} - 6100))
	case $off in -*) m=$((m + o)) ;; *) m=$((m - o)) ;; esac
	m=$(((m + 1440) % 1440))
	printf 'times in %s (UTC%s:%s) · %s here = %02d:%02d UTC · csw ls --utc for UTC\n' \
		"$name" "${off%??}" "${off#???}" "$hm" $((m / 60)) $((m % 60))
}

table() { # table [color]
	rows | awk -F '\t' -v color="${1-}" '
		# buffer the rows: the MODEL 7-DAY column only appears if some account has one
		{ row[NR] = $0; if ($6 != "-") scoped = 1 }
		END {
			printf "  %-10s %-15s %-20s  %-15s %-20s  ", "ACCOUNT", "5-HOUR", "RESETS", "7-DAY", "RESETS"
			if (scoped) printf "%-14s", "MODEL 7-DAY"
			printf "\n"
			if (NR == 0) print "  (no accounts yet: csw add NAME)"
			for (i = 1; i <= NR; i++) {
				split(row[i], f, "\t")
				mark = (f[7] ~ /current/) ? "*" : " "
				printf "%s %-10s %s %4s  %-20s  %s %4s  %-20s  ", mark, f[1],
					col(f[2], bar(f[2])), f[2], f[3], col(f[4], bar(f[4])), f[4], f[5]
				if (scoped) printf "%-14s", f[6]
				printf "%s\n", f[7]
			}
		}
		function bar(p,  n, s, i) { if (p == "-") return "          "; n = int(p / 10 + 0.5); s = "";
			for (i = 0; i < 10; i++) s = s (i < n ? "#" : "."); return s }
		function col(p, s) { if (color == "" || p == "-") return s;
			p += 0; return (p >= 80 ? "\033[31m" : p >= 50 ? "\033[33m" : "\033[32m") s "\033[0m" }
'
}

best() { # print the logged-in account with the lowest 5h use (ties: lowest 7d), one jq call
	local a
	load_accounts
	set --
	for a in $ACCOUNTS; do [ ! -s "$CACHE/$a.json" ] || set -- "$@" "$CACHE/$a.json"; done
	[ $# -gt 0 ] || return 0
	jq -rn '[inputs as $d | (input_filename | sub(".*/"; "") | sub("\\.json$"; "")) as $a | $d
		| select(.error == null and (.five_hour.utilization // null) != null and (.seven_day.utilization // 0) < 100)
		| {a: $a, u: .five_hour.utilization, w: (.seven_day.utilization // 0)}]
		| sort_by(.u, .w) | .[0].a // empty' "$@"
}
