#!/bin/sh
# Tests for tools/upstream-values.py on small made-up "binaries" in both layouts it reads (plain JavaScript and a
# bytecode string table) and the cases it must refuse to guess. No network. Run: sh tests/upstream-values.sh
set -u
TOOL=$(cd "$(dirname "$0")/.." && pwd)/tools/upstream-values.py
ID=9d1c250a-e61b-44d9-88ed-5944d1962f5e
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
PASS=0 FAIL=0

# expect NAME EXIT TEXT [ID]: run the tool on $W/NAME with csw's id (or ID); the exit status and output (both
# streams) must match
expect() {
	out=$(python3 -I "$TOOL" "$W/$1" "${4:-$ID}" 2>&1)
	rc=$?
	if [ "$rc" = "$2" ] && printf '%s' "$out" | grep -q -- "$3"; then
		PASS=$((PASS + 1))
	else
		FAIL=$((FAIL + 1))
		printf '  FAIL %s: exit %s (want %s), output:\n%s\n' "$1" "$rc" "$2" "$out"
	fi
}

# layout 1: a staging object first, then production; values in quotes
printf '%s' 'x{BASE_API_URL:"https://api-staging.example",TOKEN_URL:"https://staging/v1/oauth/token",CLIENT_ID:"aaaaaaaa-0000-4000-8000-000000000000"}
{BASE_API_URL:"https://api.anthropic.com",TOKEN_URL:"https://platform.claude.com/v1/oauth/token",CLIENT_ID:"'$ID'",BASE_API_URL:"x"}
h={"anthropic-beta":"oauth-2025-04-20"};u="/api/oauth/usage";' >"$W/js"
expect js 0 "CLIENT_ID=$ID"
expect js 0 'TOKEN_URL=https://platform.claude.com/v1/oauth/token'
expect js 0 "CLIENT_ID=$ID" 11111111-2222-4333-8444-555555555555 # the object names it: csw's own id is not needed

# layout 2: strings packed end to end, no quotes, no keys (as in Claude Code bytecode builds, e.g. 2.1.340 to 2.1.352)
table() { # table EXTRA...: a packed string table plus EXTRA strings
	printf '%s' "settings.oauth-2025-04-20Example/api/oauth/usage?skip_spend=1/api/oauth/usagecli_menuhttps://platform.claude.com/v1/oauth/tokenactive_confighttps://platform.claude.com/oauth/code/callback00000000-0000-4000-8000-00000000c4a9${ID}https://platform.claude.com/oauth/authorize59637612-477b-4836-a601-b0589eda7704" "$@"
}
table >"$W/bc"
expect bc 0 'USAGE_URL=https://api.anthropic.com/api/oauth/usage'
expect bc 0 'TOKEN_URL=https://platform.claude.com/v1/oauth/token'
expect bc 0 "CLIENT_ID=$ID"
expect bc 0 'BETA=oauth-2025-04-20'
# csw's id gone: never picks another UUID, lists the candidates next to the OAuth URLs (not the 00000000 placeholder)
expect bc 1 "no longer in Claude Code; UUIDs next to its OAuth URLs: \['59637612-477b-4836-a601-b0589eda7704', '$ID'\]" 11111111-2222-4333-8444-555555555555
expect bc 1 'no longer in Claude Code' 'not-a-uuid'
# ambiguous: refuse, name what was found
table 'https://staging.claude.com/v1/oauth/token' >"$W/two-tokens"
expect two-tokens 1 'exactly one https://HOST/v1/oauth/token'
table 'oauth-2026-01-01' >"$W/two-betas"
expect two-betas 1 "beta header, found \['oauth-2025-04-20', 'oauth-2026-01-01'\]"
table '/api/oauth/model_usage' >"$W/two-paths"
expect two-paths 1 'exactly one /api/oauth/\*usage\* path'
# a renamed path is seen as the new value (the old one is gone); a run-on string is not a second path
table | sed 's#/api/oauth/usage#/api/oauth/usage_v2#g' >"$W/renamed"
expect renamed 0 'USAGE_URL=https://api.anthropic.com/api/oauth/usage_v2'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
