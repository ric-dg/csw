# csw.ps1: csw for native Windows (PowerShell 7, also Windows PowerShell 5.1).
#
# csw: one shared Claude Code across several accounts. See every account's limits,
# pick one, and keep going in the same conversations.
#
#   csw [--utc]         interactive picker with every account's limits (fzf; plain menu without it)
#   csw ls [--utc]      table: 5-hour, 7-day and per-model usage, reset date/time + countdown
#                       (local time with its UTC offset; --utc shows UTC)
#   csw watch [SEC] [--utc]  live table, refreshed every SEC seconds (default 120)
#   csw use NAME        make NAME the account `claude` uses
#   csw best            switch to the account with the most 5-hour room left
#   csw run [ARGS]      start Claude with the current account (the `claude` function does this)
#   csw auto [PCT|off]  on start, switch away when the current account's 5h use >= PCT
#   csw add NAME        add an account (shares the ~/.claude history), then sign in
#   csw add NAME --local [URLS]  a local-model account: Claude Code on Ollama (local-llm code),
#                       same shared history, no login, no usage limits; URLS (comma-separated)
#                       pins it to those Ollama servers, e.g. a tunnel's http://127.0.0.1:11435
#   csw local NAME [URLS|--auto]  show or change a local account's Ollama servers (--auto: local-llm's order)
#   csw login NAME      sign in again
#   csw rm NAME         forget an account (asks you to retype the name)
#   csw relink          re-apply the shared links
#   csw init pwsh|cmd   print a fast `claude` function (PowerShell) or doskey macro (cmd)
#   csw doctor          check dependencies and accounts
#   csw version         print the version
#
# How it works: same layout as the POSIX csw, under %USERPROFILE%: each account is its
# own CLAUDE_CONFIG_DIR in ~\.local\share\claude-accounts\NAME with its own login.
# Conversations, memory, settings, rules, skills and plugins there are links into ~\.claude
# (directory junctions: no admin rights or Developer Mode needed), so every account
# can continue every conversation. Nothing is copied between accounts. Expired logins
# are refreshed under Claude Code's own lock protocol; tokens never appear on a
# command line.
#
# Needs: PowerShell 7 (or Windows PowerShell 5.1) and claude. Optional: fzf. No jq,
# curl or wget. Uses the same unofficial endpoints as Claude Code's /usage.
# Not affiliated with Anthropic. MIT licence. https://github.com/ric-dg/csw

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$CSW_VERSION = '0.3.2'
$HomeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
function Get-Dir($xdg, $rel) { $b = if ($xdg) { $xdg } else { Join-Path $HomeDir $rel }; Join-Path $b 'claude-accounts' }
$SHARED = if ($env:CSW_SHARED) { $env:CSW_SHARED } else { Join-Path $HomeDir '.claude' }
$ROOT = Get-Dir $env:XDG_DATA_HOME '.local\share'
$STATE = Get-Dir $env:XDG_STATE_HOME '.local\state'
$CACHE = Get-Dir $env:XDG_CACHE_HOME '.cache'
$TTL = if ($env:CSW_TTL) { [int]$env:CSW_TTL } else { 120 } # seconds a usage reading is reused (the endpoint rate-limits)
$UA = "csw/$CSW_VERSION"
$TOKEN_URL = if ($env:CSW_TOKEN_URL) { $env:CSW_TOKEN_URL } else { 'https://platform.claude.com/v1/oauth/token' }
$USAGE_URL = if ($env:CSW_USAGE_URL) { $env:CSW_USAGE_URL } else { 'https://api.anthropic.com/api/oauth/usage' }
$CLIENT_ID = '9d1c250a-e61b-44d9-88ed-5944d1962f5e' # Claude Code's public OAuth client id
$BETA = 'oauth-2025-04-20'
$SHARE_DIRS = 'projects file-history session-env todos plans skills agents commands rules output-styles plugins paste-cache'.Split(' ')
$SHARE_FILES = 'history.jsonl settings.json CLAUDE.md keybindings.json'.Split(' ')
$LOCAL_MARK = '.csw-local' # in an account folder: a local-model account (csw add NAME --local); line 1 = its URLs or empty
$UTC = $false
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$Esc = [char]27
