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

# --- helpers ------------------------------------------------------------------
function Die($m) { throw (New-Object System.InvalidOperationException($m)) }

function Warn($m) { [Console]::Error.WriteLine("csw: $m") }

function Test-Cmd($n) { [bool](Get-Command $n -ErrorAction SilentlyContinue) }

function Test-Name($n) {
	if (-not $n -or $n -notmatch '^[A-Za-z0-9_-]+\z' -or $n -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)$') {
		Die 'account names: letters, digits, - and _'
	}
}

function Get-Claude { # the real claude program (never a function or alias)
	$c = Get-Command claude -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
	if (-not $c) { Die 'claude is not installed: https://docs.claude.com/en/docs/claude-code/setup' }
	$c.Source
}

function Write-Text($path, $text) { [IO.File]::WriteAllText($path, $text, $Utf8) }

function Read-Line1($path) { # first line, trimmed, or ''
	if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
	$l = Get-Content -LiteralPath $path -TotalCount 1 -ErrorAction SilentlyContinue
	if ($null -eq $l) { '' } else { "$l".Trim() }
}

function Now-Epoch { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

function Ensure-Dir($p) { if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Force -Path $p | Out-Null } }

$JsonDateKind = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')

function ConvertFrom-JsonText($t) { # keep ISO timestamps as strings on PowerShell 7
	if ($JsonDateKind) { $t | ConvertFrom-Json -DateKind String } else { $t | ConvertFrom-Json }
}

function Read-Json($path) {
	# UTF-8 like Write-Text (Windows PowerShell 5.1's Get-Content reads the ANSI code page: "·" became "Â·")
	try { ConvertFrom-JsonText ([IO.File]::ReadAllText($path, $Utf8)) } catch { $null }
}

# --- accounts -----------------------------------------------------------------
function Get-Accounts { # names of the account folders, sorted
	if (-not (Test-Path -LiteralPath $ROOT)) { return @() }
	@(Get-ChildItem -LiteralPath $ROOT -Directory -Force | Where-Object { $_.Name -match '^[A-Za-z0-9_-]+$' } |
		Sort-Object Name | ForEach-Object Name)
}

function Get-Current { # the current account, or the first one, or ''
	$c = Read-Line1 (Join-Path $STATE 'current')
	if ($c -and $c -match '^[A-Za-z0-9_-]+$' -and (Test-Path -LiteralPath (Join-Path $ROOT $c) -PathType Container)) { return $c }
	$all = Get-Accounts
	if ($all.Count -gt 0) { $all[0] } else { '' }
}

function Set-Current($a) {
	Ensure-Dir $STATE
	Write-Text (Join-Path $STATE 'current') "$a`n"
}

# A running Claude Code registers itself as sessions/<pid>.json in its config dir.
function Test-InUse($a) {
	$s = Join-Path (Join-Path $ROOT $a) 'sessions'
	if (-not (Test-Path -LiteralPath $s)) { return $false }
	foreach ($f in Get-ChildItem -LiteralPath $s -Filter '*.json' -File -ErrorAction SilentlyContinue) {
		if ($f.BaseName -notmatch '^\d+$') { continue }
		$p = Get-Process -Id ([int]$f.BaseName) -ErrorAction SilentlyContinue
		if ($p -and $p.ProcessName -match '^(claude|node)') { return $true }
	}
	$false
}

$script:Http = $null

# --- links (directory junctions; files: symlink if allowed, else hard link) ---
function Test-IsLink($p) {
	$i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if (-not $i) { return $false }
	if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $true }
	return ($i.LinkType -eq 'HardLink')
}

function Remove-Link($p) { # remove only the link, never what it points at
	$i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if (-not $i) { return }
	if ($i.PSIsContainer) { [IO.Directory]::Delete($p, $false) } else { [IO.File]::Delete($p) }
}

# Is item $name of account dir $dir still the shared one? A junction/symlink counts; a hard-link
# fallback counts while it is the same file (size + write time equal to the shared copy's).
function Test-Linked($dir, $name, $isDir) {
	$p = Join-Path $dir $name
	try { $at = [IO.File]::GetAttributes($p) } catch { return $false }
	if ($at -band [IO.FileAttributes]::ReparsePoint) { # it counts only when it reaches the shared copy, not a stray target
		$t = Get-LinkTarget $p
		return (-not $t -or [IO.Path]::GetFullPath($t).TrimEnd('\') -eq [IO.Path]::GetFullPath((Join-Path $SHARED $name)).TrimEnd('\'))
	}
	if ($isDir) { return $false }
	$a = New-Object IO.FileInfo($p)
	$b = New-Object IO.FileInfo((Join-Path $SHARED $name))
	($b.Exists -and $a.Length -eq $b.Length -and $a.LastWriteTimeUtc -eq $b.LastWriteTimeUtc)
}

function Get-LinkTarget($p) { # a junction's or symlink's target: .NET 6+ property (no cmdlet), else Get-Item's
	$i = New-Object IO.FileInfo($p)
	if ($i.PSObject.Properties['LinkTarget']) { return [string]$i.LinkTarget }
	[string]@((Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue).Target)[0]
}

function Test-SameFile($a, $b) { # same bytes (no Get-FileHash: its module may not load, see Get-DirAcl)
	$x = New-Object IO.FileInfo($a)
	$y = New-Object IO.FileInfo($b)
	if (-not $y.Exists -or $x.Length -ne $y.Length) { return $false }
	$h = [Security.Cryptography.SHA256]::Create()
	[BitConverter]::ToString($h.ComputeHash([IO.File]::ReadAllBytes($a))) -eq [BitConverter]::ToString($h.ComputeHash([IO.File]::ReadAllBytes($b)))
}

# move $src's entries into $dst without overwriting anything: folders merge (projects\ holds one folder per working
# directory, sessions inside are UUID-named), an identical file is dropped, a clashing one stays in $src
function Merge-Into($src, $dst) {
	foreach ($e in @(Get-ChildItem -LiteralPath $src -Force)) {
		$t = Join-Path $dst $e.Name
		$there = Get-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
		$isLink = [bool]($e.Attributes -band [IO.FileAttributes]::ReparsePoint)
		if (-not $there) { Move-Item -LiteralPath $e.FullName -Destination $t }
		elseif ($e.PSIsContainer -and -not $isLink -and $there.PSIsContainer) {
			Merge-Into $e.FullName $t
			if (@(Get-ChildItem -LiteralPath $e.FullName -Force).Count -eq 0) { [IO.Directory]::Delete($e.FullName, $false) }
		} elseif (-not $e.PSIsContainer -and -not $there.PSIsContainer -and (Test-SameFile $e.FullName $t)) { [IO.File]::Delete($e.FullName) }
	}
}

function Set-Aside($dir, $name) { # keep what could not be shared under $dir\.unshared, dated
	$u = Join-Path $dir '.unshared'
	Ensure-Dir $u
	Move-Item -LiteralPath (Join-Path $dir $name) -Destination (Join-Path $u ("$name." + (Get-Date -Format 'yyyyMMdd-HHmmss')))
	# a merged prompt history is expected there; anything else is worth a look
	if ($name -ne 'history.jsonl') { Warn "$(Split-Path $dir -Leaf)\$name clashed with the shared copy: kept in $u (csw doctor lists it)" }
}

function Get-Unshared($dir) { # shared items that are missing or no longer shared in account dir $dir
	$bad = @()
	foreach ($n in $SHARE_DIRS) { if (-not (Test-Linked $dir $n $true)) { $bad += $n } }
	foreach ($n in $SHARE_FILES) {
		# the history must always be linked (Link-Account makes it); the other files only when the shared copy exists
		if (($n -eq 'history.jsonl' -or [IO.File]::Exists((Join-Path $SHARED $n))) -and -not (Test-Linked $dir $n $false)) { $bad += $n }
	}
	$bad
}

# point item $name of account dir $dir at the shared copy. An account's own folder (a former standalone config dir,
# or Claude Code run before csw linked it) is merged in first, so its conversations stay listed in every account;
# only what clashes is kept aside, under .unshared (csw doctor lists it, csw rm keeps it)
function Share($dir, $name) {
	$p = Join-Path $dir $name
	if (Test-Linked $dir $name ($SHARE_DIRS -contains $name)) { return }
	if (Test-IsLink $p) { Remove-Link $p } # a stale hard link or a stray junction: drop it, relink below
	$target = Join-Path $SHARED $name
	$it = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if ($it -and $it.PSIsContainer -and [IO.Directory]::Exists($target)) {
		Merge-Into $p $target
		if (@(Get-ChildItem -LiteralPath $p -Force).Count -eq 0) { [IO.Directory]::Delete($p, $false) } else { Set-Aside $dir $name }
	} elseif ($it -and -not $it.PSIsContainer -and [IO.File]::Exists($target) -and (Test-SameFile $p $target)) {
		[IO.File]::Delete($p)
	} elseif ($it) { Set-Aside $dir $name }
	if (Test-Path -LiteralPath $target -PathType Container) {
		New-Item -ItemType Junction -Path $p -Value $target | Out-Null
	} else {
		try { New-Item -ItemType SymbolicLink -Path $p -Value $target | Out-Null } # needs Developer Mode or admin
		catch {
			try { New-Item -ItemType HardLink -Path $p -Value $target | Out-Null } # same drive only
			catch { Warn "could not share $name (needs a symlink or a hard link on the same drive as $SHARED)" }
		}
	}
}

function Get-DirAcl($p) { # no Get-Acl: its module may not load when PSModulePath is shared between editions
	$di = New-Object IO.DirectoryInfo($p)
	if ($di.PSObject.Methods['GetAccessControl']) { $di.GetAccessControl() } else { [IO.FileSystemAclExtensions]::GetAccessControl($di) }
}

function Set-DirAcl($p, $acl) {
	$di = New-Object IO.DirectoryInfo($p)
	if ($di.PSObject.Methods['SetAccessControl']) { $di.SetAccessControl($acl) } else { [IO.FileSystemAclExtensions]::SetAccessControl($di, $acl) }
}

function Ensure-Root { # the accounts folder holds logins: only you, SYSTEM and Administrators may use it
	if (Test-Path -LiteralPath $ROOT) { return }
	Ensure-Dir $ROOT
	try {
		$acl = Get-DirAcl $ROOT
		$acl.SetAccessRuleProtection($true, $false) # no inheritance, inherited rules dropped
		$me = [Security.Principal.WindowsIdentity]::GetCurrent().User
		$sids = @($me, (New-Object Security.Principal.SecurityIdentifier('S-1-5-18')), (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
		foreach ($s in $sids) {
			$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($s, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
		}
		Set-DirAcl $ROOT $acl
	} catch { Warn "could not restrict access to ${ROOT}: $($_.Exception.Message)" }
}

# add an account's own prompt history (older csw made one when ~/.claude had none) to the shared one: lines
# kept as they are, exact duplicates dropped, stable sort by "timestamp". Rewritten in place, not replaced: other
# accounts may share it through hard links, which a new file would leave on the old copy. Under the lock Claude
# Code's proper-lockfile takes (<file>.lock), so a running session's prompt is not lost meanwhile.
function Merge-History($p) {
	$h = Join-Path $SHARED 'history.jsonl'
	if (-not (Lock-Dir "$h.lock")) { throw 'the shared prompt history stays locked' }
	try { Merge-HistoryLocked $h $p } finally { Unlock-Dir "$h.lock" }
}

function Merge-HistoryLocked($h, $p) {
	$seen = New-Object 'Collections.Generic.HashSet[string]'
	$i = 0
	$rows = foreach ($l in @([IO.File]::ReadAllLines($h)) + @([IO.File]::ReadAllLines($p))) {
		if ($l.Trim() -and $seen.Add($l)) {
			$t = if ($l -match '"timestamp": *(\d+)') { [long]$Matches[1] } else { 0L }
			[pscustomobject]@{ T = $t; I = ($i++); L = $l }
		}
	}
	[IO.File]::WriteAllLines($h, [string[]]@($rows | Sort-Object T, I | ForEach-Object L), (New-Object Text.UTF8Encoding($false)))
}

function Link-Account($a) {
	Ensure-Root
	$d = Join-Path $ROOT $a
	Ensure-Dir $d
	foreach ($n in $SHARE_DIRS) {
		Ensure-Dir (Join-Path $SHARED $n)
		Share $d $n
	}
	# the prompt history is always shared: made when missing, or each account would start its own copy
	$h = Join-Path $SHARED 'history.jsonl'
	if (-not [IO.File]::Exists($h)) { [IO.File]::WriteAllText($h, '') }
	$own = Join-Path $d 'history.jsonl'
	if ([IO.File]::Exists($own) -and -not (Test-Linked $d 'history.jsonl' $false)) {
		try { Merge-History $own } catch { Warn "could not merge $own into ${h}: it stays under .unshared" }
	}
	foreach ($n in $SHARE_FILES) {
		if (Test-Path -LiteralPath (Join-Path $SHARED $n)) { Share $d $n }
	}
}

# --- HTTP ---------------------------------------------------------------------
function Get-Http {
	if (-not $script:Http) {
		Add-Type -AssemblyName System.Net.Http
		try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
		$h = New-Object System.Net.Http.HttpClient
		$h.Timeout = [TimeSpan]::FromSeconds(15)
		$script:Http = $h
	}
	$script:Http
}

function New-Request($url, $headers, $body) { # headers go in the request object, never on a command line
	$null = Get-Http # loads System.Net.Http first (needed on Windows PowerShell)
	if ($url -notmatch '^(https://|http://(127\.0\.0\.1|localhost)[:/])') { Die "refusing non-HTTPS url $url" }
	$m = if ($null -ne $body) { [Net.Http.HttpMethod]::Post } else { [Net.Http.HttpMethod]::Get }
	$r = New-Object System.Net.Http.HttpRequestMessage($m, $url)
	[void]$r.Headers.TryAddWithoutValidation('User-Agent', $UA)
	foreach ($k in $headers.Keys) { [void]$r.Headers.TryAddWithoutValidation($k, [string]$headers[$k]) }
	if ($null -ne $body) { $r.Content = New-Object System.Net.Http.StringContent($body, $Utf8, 'application/json') }
	$r
}

function Receive-Response($task) { # response text, or throws on a network or HTTP error
	$resp = $task.GetAwaiter().GetResult()
	$text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
	if (-not $resp.IsSuccessStatusCode) { throw "HTTP $([int]$resp.StatusCode)" }
	$text
}

# --- login refresh (Claude Code's proper-lockfile protocol) -------------------
# A lock is a directory; a holder older than 60 s is stale.
function Lock-Dir($p) {
	for ($i = 0; $i -le 20; $i++) {
		try { New-Item -ItemType Directory -Path $p -ErrorAction Stop | Out-Null; return $true } catch { }
		$it = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
		if ($it -and ((Get-Date) - $it.LastWriteTime).TotalSeconds -gt 60) {
			Remove-Item -LiteralPath $p -Force -Recurse -ErrorAction SilentlyContinue
		} else { Start-Sleep -Seconds 1 }
	}
	$false
}

function Unlock-Dir($p) { Remove-Item -LiteralPath $p -Force -Recurse -ErrorAction SilentlyContinue }

# returns @{ Expiring = bool; Token = string }
function Get-LoginState($file) {
	$j = Read-Json $file
	$o = if ($j) { $j.claudeAiOauth } else { $null }
	$exp = if ($o -and $o.expiresAt) { [double]$o.expiresAt } else { 0 }
	@{ Expiring = (($exp / 1000) -le ((Now-Epoch) + 300)); Token = if ($o -and $o.accessToken) { [string]$o.accessToken } else { '' } }
}

function Set-Prop($o, $name, $value) { # set or add a property without a cmdlet parameter carrying the value
	$p = $o.PSObject.Properties[$name]
	if ($p) { $p.Value = $value } else { $o.PSObject.Properties.Add((New-Object Management.Automation.PSNoteProperty($name, $value))) }
}

function Invoke-Refresh($a) {
	$d = Join-Path $ROOT $a
	$c = Join-Path $d '.credentials.json'
	if (-not (Lock-Dir (Join-Path $d '.oauth_refresh.lock'))) { return $false }
	if (-not (Lock-Dir "$d.lock")) { Unlock-Dir (Join-Path $d '.oauth_refresh.lock'); return $false }
	$ok = $true
	$tmp = Join-Path $d ".refresh.$PID.new" # same folder as the login file, so the swap below is atomic
	try {
		if ((Get-LoginState $c).Expiring) { # still expiring after taking the lock (Claude may have just refreshed)
			$j = Read-Json $c
			$body = @{ grant_type = 'refresh_token'; refresh_token = $j.claudeAiOauth.refreshToken; client_id = $CLIENT_ID } | ConvertTo-Json -Compress
			$r = ConvertFrom-JsonText (Receive-Response ((Get-Http).SendAsync((New-Request $TOKEN_URL @{} $body))))
			if (-not ($r.access_token -is [string]) -or -not $r.access_token -or $null -eq $r.expires_in) { throw 'no access_token' }
			# tokens are assigned to properties, never passed as cmdlet parameters (Module Logging would record them)
			$o = $j.claudeAiOauth
			Set-Prop $o 'accessToken' ([string]$r.access_token)
			Set-Prop $o 'expiresAt' ([long][math]::Floor(((Now-Epoch) + [double]$r.expires_in) * 1000))
			if ($r.refresh_token) { Set-Prop $o 'refreshToken' ([string]$r.refresh_token) }
			if ($r.scope) { Set-Prop $o 'scopes' @(([string]$r.scope).Split(' ')) }
			[IO.File]::WriteAllText($tmp, (($j | ConvertTo-Json -Depth 20) + "`n"), $Utf8)
			# The old refresh token is dead once the server answered: never delete $tmp on failure.
			if ([IO.File]::Exists($c)) { [IO.File]::Replace($tmp, $c, [NullString]::Value) } else { [IO.File]::Move($tmp, $c) }
		}
	} catch {
		$ok = $false
		if ([IO.File]::Exists($tmp)) { Warn "could not save the refreshed login for '$a'; kept the new login in $tmp (do not delete it; copy it over $c)" }
	} finally {
		Unlock-Dir "$d.lock"
		Unlock-Dir (Join-Path $d '.oauth_refresh.lock')
	}
	$ok
}

# --- usage readings (fetch, cache, auto-switch counts) ------------------------
# a reading is written to a temp file and swapped in, so a concurrent ls (watch, a picker reload) never reads half of one
function Write-Reading($file, $text) {
	$tmp = "$file.$PID.tmp"
	Write-Text $tmp $text
	if ([IO.File]::Exists($file)) { [IO.File]::Replace($tmp, $file, [NullString]::Value) } else { [IO.File]::Move($tmp, $file) }
}

function Write-Err($file, $msg) { Write-Reading $file ((@{ error = $msg } | ConvertTo-Json -Compress) + "`n") }

# A failed name lookup somewhere in the exception chain: a DNS problem on this machine, not the service.
# .NET (pwsh 7) reports a SocketException, .NET Framework (Windows PowerShell 5.1) a WebException.
function Test-DnsFailure($e) {
	for (; $e; $e = $e.InnerException) {
		if ($e -is [Net.Sockets.SocketException] -and $e.SocketErrorCode -in 'HostNotFound', 'TryAgain', 'NoData') { return $true }
		if ($e -is [Net.WebException] -and $e.Status -eq 'NameResolutionFailure') { return $true }
	}
	$false
}

# Refetch the readings (of every account, or of -Only's) that are missing or older than -MaxAge seconds (default
# $TTL; all of them when <= 0), the requests in parallel. Refreshing a login happens first, one account at a time.
function Update-Readings([string[]]$Only, $MaxAge = $TTL) {
	$all = if ($PSBoundParameters.ContainsKey('Only')) { @($Only | Where-Object { $_ }) } else { Get-Accounts }
	if ($all.Count -eq 0) { return }
	Ensure-Dir $CACHE
	$pending = @{}
	foreach ($a in $all) {
		$out = Join-Path $CACHE "$a.json"
		$fi = New-Object IO.FileInfo($out)
		if ($MaxAge -gt 0 -and $fi.Exists -and $fi.Length -gt 0 -and ([DateTime]::UtcNow - $fi.LastWriteTimeUtc).TotalSeconds -lt $MaxAge) { continue }
		if (Test-LocalAccount $a) { Write-LocalJson $out $a; continue }
		$c = Join-Path (Join-Path $ROOT $a) '.credentials.json'
		if (-not (Test-Path -LiteralPath $c) -or (Get-Item -LiteralPath $c).Length -eq 0) { Write-Err $out "not logged in (csw login $a)"; continue }
		$st = Get-LoginState $c
		if ($st.Expiring) {
			if (-not (Invoke-Refresh $a)) { Write-Err $out "login expired (csw login $a)"; continue }
			$st = Get-LoginState $c
		}
		if (-not $st.Token) { Write-Err $out "no token (csw login $a)"; continue }
		$req = New-Request $USAGE_URL @{ Authorization = "Bearer $($st.Token)"; 'anthropic-beta' = $BETA } $null
		$pending[$a] = (Get-Http).SendAsync($req)
	}
	foreach ($a in @($pending.Keys)) {
		$out = Join-Path $CACHE "$a.json"
		try {
			$text = Receive-Response $pending[$a]
			$null = $text | ConvertFrom-Json # must be JSON
			Write-Reading $out $text
		} catch {
			if (Test-DnsFailure $_.Exception) { Write-Err $out "usage unavailable (DNS: cannot resolve $(([Uri]$USAGE_URL).Host))" }
			else { Write-Err $out 'usage unavailable (network or rate limit)' }
		}
	}
}

# --- display (rows, table, time zone, best account) ---------------------------
function Format-Rel($s) {
	$s = [math]::Floor($s)
	if ($s -lt 0) { 'now' }
	elseif ($s -lt 3600) { "$([math]::Floor($s / 60))m" }
	elseif ($s -lt 86400) { '{0}h{1:00}m' -f [math]::Floor($s / 3600), [math]::Floor(($s % 3600) / 60) }
	else { "$([math]::Floor($s / 86400))d$([math]::Floor(($s % 86400) / 3600))h" }
}

function Get-Time($v) { # ISO timestamp (string or DateTime) -> DateTimeOffset, or $null
	try {
		if ($v -is [datetime]) { return (New-Object DateTimeOffset($v.ToUniversalTime())) }
		[DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture)
	} catch { $null }
}

# "Nov 13 13:20 (2h54m)": local time (or UTC with --utc) plus the countdown, rounded to the minute
function Format-Reset($w) {
	if (-not $w -or -not $w.resets_at) { return '' }
	$t = Get-Time $w.resets_at
	if (-not $t) { return [string]$w.resets_at }
	$shown = $t.AddSeconds(30)
	$when = if ($UTC) { $shown.UtcDateTime } else { $shown.LocalDateTime }
	'{0} ({1})' -f $when.ToString('MMM dd HH:mm', [Globalization.CultureInfo]::InvariantCulture), (Format-Rel (($t - [DateTimeOffset]::UtcNow).TotalSeconds))
}

function Format-Pct($w) {
	if (-not $w -or $null -eq $w.utilization) { '-' } else { "$([math]::Floor([double]$w.utilization))%" }
}

# one object per account: Name Five FiveReset Seven SevenReset Scoped Note
function Get-Rows {
	$cur = Get-Current
	foreach ($a in Get-Accounts) {
		$f = Join-Path $CACHE "$a.json"
		if (-not (Test-Path -LiteralPath $f) -or (Get-Item -LiteralPath $f).Length -eq 0) { Write-Err $f 'no reading yet' }
		$j = Read-Json $f
		$note = @()
		if ($a -eq $cur) { $note += 'current' }
		if (Test-InUse $a) { $note += 'running' }
		$note = $note -join ', '
		if ($j -and $j.local) {
			[pscustomobject]@{ Name = $a; Five = '-'; FiveReset = ''; Seven = '-'; SevenReset = ''; Scoped = '-'; Note = (@([string]$j.local, $note) | Where-Object { $_ }) -join ', ' }
			continue
		}
		if (-not $j -or $j.error) {
			$e = if ($j) { [string]$j.error } else { 'no reading yet' }
			[pscustomobject]@{ Name = $a; Five = '-'; FiveReset = ''; Seven = '-'; SevenReset = ''; Scoped = '-'; Note = $e }
			continue
		}
		$sc = @($j.limits | Where-Object { $_ -and $_.kind -eq 'weekly_scoped' -and $null -ne $_.percent } | ForEach-Object {
			$n = if ($_.scope.model.display_name) { $_.scope.model.display_name } else { 'model' }
			"$n $([math]::Floor([double]$_.percent))%"
		})
		[pscustomobject]@{ Name = $a; Five = (Format-Pct $j.five_hour); FiveReset = (Format-Reset $j.five_hour)
			Seven = (Format-Pct $j.seven_day); SevenReset = (Format-Reset $j.seven_day)
			Scoped = $(if ($sc.Count -eq 0) { '-' } else { $sc -join " $([char]0x00B7) " }); Note = $note }
	}
}

function Format-Bar($p, $color) {
	if ($p -eq '-') { return '          ' }
	$v = [double]$p.TrimEnd('%')
	$n = [int][math]::Floor($v / 10 + 0.5)
	$s = ('#' * $n) + ('.' * (10 - $n))
	if (-not $color) { return $s }
	$c = if ($v -ge 80) { '31' } elseif ($v -ge 50) { '33' } else { '32' }
	"$Esc[${c}m$s$Esc[0m"
}

function Show-Table($color) {
	$rows = @(Get-Rows)
	$scoped = @($rows | Where-Object { $_.Scoped -ne '-' }).Count -gt 0
	$h = '  {0,-10} {1,-15} {2,-20}  {3,-15} {4,-20}  ' -f 'ACCOUNT', '5-HOUR', 'RESETS', '7-DAY', 'RESETS'
	if ($scoped) { $h += '{0,-14}' -f 'MODEL 7-DAY' }
	$h
	if ($rows.Count -eq 0) { '  (no accounts yet: csw add NAME)' }
	foreach ($r in $rows) {
		$mark = if ($r.Note -match 'current') { '*' } else { ' ' }
		$l = '{0} {1,-10} {2} {3,4}  {4,-20}  {5} {6,4}  {7,-20}  ' -f $mark, $r.Name, (Format-Bar $r.Five $color), $r.Five, $r.FiveReset, (Format-Bar $r.Seven $color), $r.Seven, $r.SevenReset
		if ($scoped) { $l += '{0,-14}' -f $r.Scoped }
		$l + $r.Note
	}
}

function Get-Best { # the logged-in account with the lowest 5h use (ties: lowest 7d)
	$cands = foreach ($a in Get-Accounts) {
		$j = Read-Json (Join-Path $CACHE "$a.json")
		if (-not $j -or $j.error -or $null -eq $j.five_hour.utilization) { continue }
		$w = if ($null -eq $j.seven_day.utilization) { 0.0 } else { [double]$j.seven_day.utilization }
		if ($w -ge 100) { continue }
		[pscustomobject]@{ A = $a; U = [double]$j.five_hour.utilization; W = $w }
	}
	$b = @($cands | Sort-Object U, W | Select-Object -First 1)
	if ($b.Count -gt 0 -and $b[0]) { $b[0].A } else { '' }
}

# which clock the RESETS column uses; a bare zone name is ambiguous, so show the offset too
function Get-TzNote {
	if ($UTC) { return 'times in UTC (csw ls without --utc: local time)' }
	$now = Get-Date
	$tz = [TimeZoneInfo]::Local
	# Windows has no zone abbreviations ("Malay Peninsula Standard Time"): the IANA name (Asia/Singapore) is the
	# unambiguous one, available from .NET 6 (PowerShell 7.2+). Without it (5.1) "local time": initials of the
	# Windows name ("MPST") look like a real abbreviation but are not one. Linux/macOS ids are IANA already.
	$name = 'local time'
	if ($tz.Id -match '/') { $name = $tz.Id } else {
		$m = [TimeZoneInfo].GetMethod('TryConvertWindowsIdToIanaId', [Type[]]@([string], [string].MakeByRefType()))
		if ($m) { $ref = [object[]]@($tz.Id, $null); if ($m.Invoke($null, $ref)) { $name = $ref[1] } }
	}
	$off = $tz.GetUtcOffset($now)
	$sign = if ($off -lt [TimeSpan]::Zero) { '-' } else { '+' }
	$dot = [string][char]0x00B7
	'times in {0} (UTC{1}{2:00}:{3:00}) {4} {5} here = {6} UTC {4} csw ls --utc for UTC' -f $name, $sign, [math]::Abs($off.Hours), [math]::Abs($off.Minutes), $dot, $now.ToString('HH:mm'), $now.ToUniversalTime().ToString('HH:mm')
}

# --- local-model accounts (Ollama via local-llm) ------------------------------
# claude-local = Claude Code on a local Ollama model (`local-llm code`, a separate tool from the
# claude-best-practices kit): when local-llm.cmd is installed, ls ends with one line saying which model answers.
# Started before the readings are fetched and read after the table; CSW_LOCAL=0 hides it. cmd /d: no AutoRun.
function Get-LocalCmd { (Get-Command local-llm.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }

function Test-LocalAccount($a) { Test-Path -LiteralPath (Join-Path (Join-Path $ROOT $a) $LOCAL_MARK) }

# comma-separated http(s)://host[:port]: a local account's Ollama servers
function Test-Urls($urls) {
	if (-not $urls -or $urls -notmatch '^[A-Za-z0-9:/._,-]+$') { Die 'URLS: comma-separated http(s)://host[:port], e.g. http://127.0.0.1:11435' }
	foreach ($u in $urls.Split(',')) {
		if ($u -notmatch '^https?://[A-Za-z0-9._-]+(:\d+)?$') { Die "URLS: '$u' is not http(s)://host[:port]" }
	}
}

# set a local account's URLs ('' = local-llm's own order): written whole (temp + replace, as the logins are), and its cached
# reading dropped so the next ls asks the new servers instead of showing a reading up to TTL seconds old
function Set-LocalHosts($a, $urls) {
	$m = Join-Path (Join-Path $ROOT $a) $LOCAL_MARK
	$tmp = "$m.tmp"
	[IO.File]::WriteAllText($tmp, $(if ($urls) { "$urls`n" } else { '' }), $Utf8)
	if ([IO.File]::Exists($m)) { [IO.File]::Replace($tmp, $m, [NullString]::Value) } else { [IO.File]::Move($tmp, $m) }
	Remove-Item -LiteralPath (Join-Path $CACHE "$a.json") -Force -ErrorAction SilentlyContinue
}

function Get-LocalHosts($a) { Read-Line1 (Join-Path (Join-Path $ROOT $a) $LOCAL_MARK) } # its pinned URLs, or ''

# a local account's "reading": which model answers (one line, cached like a usage reading)
function Write-LocalJson($out, $a) {
	$c = Get-LocalCmd
	$h = Get-LocalHosts $a
	$p = if ($c) { New-LocalStatus $c $h } else { $null }
	$s = if ($p) { $o = $p.StandardOutput.ReadToEnd().Trim(); $p.WaitForExit(); $o } else { '' }
	$dot = [string][char]0x00B7
	$s = if ($s -match '^(\S+) @ (?:\w+://)?(\S+)$') { '{0} @ {1} {2} no usage limits' -f $Matches[1], $Matches[2], $dot }
		elseif (-not $c) { 'local-llm not installed' } elseif ($h) { "not reachable at $h (Ollama off or tunnel paused?)" }
		else { 'no local model reachable (Ollama not running?)' }
	Write-Text $out ((@{ local = $s } | ConvertTo-Json -Compress) + "`n")
}

function Start-LocalStatus {
	if ($env:CSW_LOCAL -eq '0') { return $null }
	foreach ($a in Get-Accounts) { if (Test-LocalAccount $a) { return $null } } # its own row says it
	$c = Get-Command local-llm.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
	if (-not $c) { return $null }
	$script:LocalCmd = $c.Source
	# a probe costs a round trip to Ollama (seconds when it is off): an answer is reused for TTL seconds, like a usage
	# reading; "nothing reachable" (an empty file) is asked again each time, so a model that comes up shows at once
	$f = New-Object IO.FileInfo((Join-Path $CACHE 'local-llm.txt'))
	if ($TTL -gt 0 -and $f.Exists -and $f.Length -gt 0 -and ([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds -lt $TTL) {
		return @{ Cached = [IO.File]::ReadAllText($f.FullName).Trim() }
	}
	New-LocalStatus $c.Source
}

# `local-llm.cmd status --code` as a process with its output redirected (an argument string of our own: calling
# cmd.exe through PowerShell 5.1's native-argument passing mangles the nested quotes)
function New-LocalStatus($cmdPath, $hosts) {
	$psi = New-Object Diagnostics.ProcessStartInfo $env:ComSpec, ('/d /c ""{0}" status --code 2>nul"' -f $cmdPath)
	if ($hosts) { $psi.EnvironmentVariables['LOCAL_LLM_HOSTS'] = $hosts }
	$psi.UseShellExecute = $false
	$psi.RedirectStandardOutput = $true
	$psi.CreateNoWindow = $true
	try { [Diagnostics.Process]::Start($psi) } catch { $null }
}

function Show-LocalLine($p) {
	if (-not $p) { return }
	if ($p -is [hashtable]) { $out = $p.Cached } else {
		$out = $p.StandardOutput.ReadToEnd().Trim()
		$p.WaitForExit()
		Ensure-Dir $CACHE
		# no answer is saved as an empty file, which is asked again next time (only an answer is reused)
		Write-Reading (Join-Path $CACHE 'local-llm.txt') $(if ($out) { "$out`n" } else { '' })
	}
	$dot = [string][char]0x00B7
	if ($out -match '^(\S+) @ (?:\w+://)?(\S+)$') { '  {0,-10} {1} @ {2} {3} no usage limits {3} claude-local' -f 'local', $Matches[1], $Matches[2], $dot }
	else { '  {0,-10} {1}' -f 'local', 'no local model reachable (Ollama not running?)' }
}

# picking the local row starts claude-local (the current account stays); an account named "local" wins
function Select-Local($a) {
	if ($a -ne 'local' -or -not $script:LocalCmd -or (Test-Path -LiteralPath (Join-Path $ROOT 'local'))) { return }
	& $script:LocalCmd code
	exit $LASTEXITCODE
}

# --- csw run ------------------------------------------------------------------
function ConvertTo-NativeArgs($list) { # Windows PowerShell 5.1 and PowerShell < 7.3 mangle quotes and drop '' for programs
	$list = @($list)
	$v = $PSVersionTable.PSVersion
	if ($v.Major -gt 7 -or ($v.Major -eq 7 -and $v.Minor -ge 3)) { return $list }
	@(foreach ($z in $list) {
		$z = [string]$z
		if ($z -eq '') { '""' }
		elseif ($z -match '[\s"]') { '"' + ($z -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
		else { $z }
	})
}

function Invoke-Claude($arguments) { # run claude with this process's environment, pass its exit code on
	$exe = Get-Claude
	if ($exe -notlike '*.ps1') { $arguments = ConvertTo-NativeArgs $arguments }
	& $exe @arguments
	if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }
	exit 0
}

function Cmd-Run($arguments) {
	$cur = Get-Current
	if (-not $cur) {
		Warn 'no accounts yet (csw add NAME); starting plain Claude'
		Invoke-Claude $arguments
	}
	$autoFile = Join-Path $STATE 'auto'
	if (Test-Path -LiteralPath $autoFile) {
		$th = 101
		$t = Read-Line1 $autoFile
		if ($t -match '^\d+$') { $th = [int]$t }
		# only the current account's reading decides whether to switch: one request at most, not one per account
		Update-Readings -Only $cur
		$j = Read-Json (Join-Path $CACHE "$cur.json")
		$u = if ($j -and $null -ne $j.five_hour.utilization) { [math]::Floor([double]$j.five_hour.utilization) } else { 0 }
		if ($u -ge $th) {
			# then the others, at most 30 s old (the endpoint rate-limits; the current one was just read)
			Update-Readings -Only @(Get-Accounts | Where-Object { $_ -ne $cur }) -MaxAge ([math]::Min($TTL, 30))
			$b = Get-Best
			if ($b -and $b -ne $cur) {
				Warn "$cur is at $u% (>= $th%), switching to $b"
				Set-Current $b
				$cur = $b
			}
		}
	}
	if (@(Get-Unshared (Join-Path $ROOT $cur)).Count -gt 0) { Link-Account $cur } # cheap: attribute reads only, no processes
	if (Test-LocalAccount $cur) { # Claude Code on the local model, in this account's (shared) folder
		# the .ps1 launcher runs in this process (arguments intact); the .cmd one as a fallback
		$l = Get-Command local-llm.ps1 -CommandType ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
		if (-not $l) { $l = Get-Command local-llm.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 }
		if (-not $l) { Die "'$cur' is a local account and needs local-llm (the claude-best-practices kit)" }
		$h = Get-LocalHosts $cur
		if ($h) { $env:LOCAL_LLM_HOSTS = $h }
		$env:LOCAL_LLM_CONFIG_DIR = Join-Path $ROOT $cur
		& $l.Source code @arguments
		exit $LASTEXITCODE
	}
	$null = Get-Claude
	$env:CLAUDE_CONFIG_DIR = Join-Path $ROOT $cur
	Invoke-Claude $arguments
}

# --- the picker ---------------------------------------------------------------
function Cmd-Pick {
	$all = Get-Accounts
	if ($all.Count -eq 0) { Die 'no accounts yet: csw add NAME' }
	$lp = Start-LocalStatus
	Update-Readings
	if ((Test-Cmd fzf) -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
		$me = Join-Path $PSScriptRoot 'csw.cmd'
		if (-not (Test-Path -LiteralPath $me)) { $me = $null }
		$hdr = 'enter: use | ctrl-o: use + start claude | local: start claude-local | ctrl-b: best | ctrl-r: refresh | esc: quit' + "`n" + (Get-TzNote)
		$fz = @('--ansi', '--header-lines=1', '--no-sort', '--layout=reverse', '--height=60%', '--prompt=account> ', '--info=hidden', "--header=$hdr", '--expect=enter,ctrl-o')
		if ($me) {
			$u = if ($UTC) { ' --utc' } else { '' }
			# reloads leave the footer out: the header already says it, and a list row would be pickable
			$fz += "--bind=ctrl-r:reload(set CSW_TTL=0&& set CSW_FOOTER=0&& `"$me`" ls --color$u)"
			$fz += "--bind=ctrl-b:execute-silent(`"$me`" best)+reload(set CSW_FOOTER=0&& `"$me`" ls --color$u)"
		}
		$out = @(& { Show-Table $true; Show-LocalLine $lp } | & fzf @fz)
		if ($out.Count -lt 2) { return }
		$key = $out[0]
		$a = ($out[1] -replace "$Esc\[[0-9;]*m", '').Trim() -split '\s+'
		$a = if ($a[0] -eq '*') { $a[1] } else { $a[0] }
		if (-not $a) { return }
		Select-Local $a
		# only an account row can be picked (not a footer line or anything else the list shows)
		if ($a -notmatch '^[A-Za-z0-9_-]+$' -or -not (Test-Path -LiteralPath (Join-Path $ROOT $a) -PathType Container)) { return }
		Set-Current $a
		Write-Output "csw: now using $a"
		if ($key -eq 'ctrl-o') { Cmd-Run @() }
	} else {
		if (-not (Test-Cmd fzf)) { Warn 'tip: for an interactive picker: scoop install fzf (or winget install fzf)' }
		Show-Table $false
		Show-LocalLine $lp
		Write-Host -NoNewline ("account to use (empty = keep {0}{1}): " -f (Get-Current), $(if ($lp) { '; local = claude-local' } else { '' }))
		$a = [Console]::In.ReadLine()
		if (-not $a) { return }
		$a = $a.Trim()
		Select-Local $a
		if (-not (Test-Path -LiteralPath (Join-Path $ROOT $a) -PathType Container) -or $a -notmatch '^[A-Za-z0-9_-]+$') { Die "no account '$a'" }
		Set-Current $a
		Write-Output "csw: now using $a"
	}
}

# --- csw init (the fast `claude` function) ------------------------------------
# `csw init pwsh` prints a `claude` function. With auto-switch off and the current
# account set up, it starts Claude directly without starting csw (no extra process).
# Otherwise it hands over to `csw run`.
function Cmd-Init($shell) {
	switch -Regex ($shell) {
		'^(pwsh|powershell|ps)$' {
			@'
# csw: `claude` uses the current account (fast path: no extra process)
function claude {
	$s = Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local\state' }) 'claude-accounts'
	$r = Join-Path $(if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path $HOME '.local\share' }) 'claude-accounts'
	$a = ''
	if (-not (Test-Path (Join-Path $s 'auto')) -and (Test-Path (Join-Path $s 'current'))) { $a = "$(Get-Content (Join-Path $s 'current') -TotalCount 1)".Trim() }
	$p = if ($a -match '^[A-Za-z0-9_-]+$') { Get-Item (Join-Path $r "$a\projects") -Force -ErrorAction SilentlyContinue }
	$h = if ($p) { Get-Item (Join-Path $r "$a\history.jsonl") -Force -ErrorAction SilentlyContinue }
	# projects is a junction; the history a symlink, or a hard link (the fallback without symlink rights)
	if ($p -and ($p.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $h -and (($h.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $h.LinkType -eq 'HardLink') -and
		-not (Test-Path (Join-Path $r "$a\.csw-local"))) {
		$exe = (Get-Command claude -CommandType Application, ExternalScript -ErrorAction Stop | Select-Object -First 1).Source
		$old = $env:CLAUDE_CONFIG_DIR
		$env:CLAUDE_CONFIG_DIR = Join-Path $r $a
		try { & $exe @args } finally { if ($null -eq $old) { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue } else { $env:CLAUDE_CONFIG_DIR = $old } }
	} else {
		# call csw.ps1 directly (not csw.cmd: cmd.exe would re-parse the arguments)
		$q = @(foreach ($z in $args) {
			$z = [string]$z
			if ($PSVersionTable.PSVersion.Major -gt 7 -or ($PSVersionTable.PSVersion.Major -eq 7 -and $PSVersionTable.PSVersion.Minor -ge 3)) { $z }
			elseif ($z -eq '') { '""' }
			elseif ($z -match '[\s"]') { '"' + ($z -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
			else { $z }
		})
		& (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File '__CSW_PS1__' run @q
	}
}
'@.Replace('__CSW_PS1__', $PSCommandPath.Replace("'", "''"))
		}
		'^cmd$' {
			'doskey claude=csw.cmd run $*'
		}
		default { Die 'usage: csw init pwsh|cmd   (then add to your profile: csw init pwsh | Out-String | Invoke-Expression; for cmd see README)' }
	}
}

# --- csw doctor ---------------------------------------------------------------
function Cmd-Doctor {
	$bad = $false
	"csw $CSW_VERSION (PowerShell $($PSVersionTable.PSVersion))"
	foreach ($c in 'claude', 'fzf') {
		$cmd = Get-Command $c -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
		if ($cmd) { '  ok       {0,-7} {1}' -f $c, $cmd.Source }
		elseif ($c -eq 'claude') { '  MISSING  {0,-7} https://docs.claude.com/en/docs/claude-code/setup' -f $c; $bad = $true }
		else { '  -        {0,-7} not installed (scoop install fzf)' -f $c }
	}
	$cur = Get-Current
	"accounts in ${ROOT}:"
	$all = Get-Accounts
	if ($all.Count -eq 0) { '  (none: csw add NAME)' }
	foreach ($a in $all) {
		$d = Join-Path $ROOT $a
		$cred = (Test-Path -LiteralPath (Join-Path $d '.credentials.json')) -and (Get-Item -LiteralPath (Join-Path $d '.credentials.json')).Length -gt 0
		$un = @(Get-Unshared $d)
		'  {0,-10} login:{1,-5} shared:{2,-4}{3}{4}' -f $a, $(if (Test-LocalAccount $a) { 'local' } elseif ($cred) { 'yes' } else { 'NO' }), $(if ($un.Count -eq 0) { 'yes' } else { 'NO' }), $(if ($a -eq $cur) { '  (current)' }), $(if ($un.Count) { "  not shared: $($un -join ' ') (csw relink)" })
		# what relink could not merge (it clashed with the shared copy); a merged prompt history is expected there
		foreach ($k in @(Get-ChildItem -LiteralPath (Join-Path $d '.unshared') -Force -ErrorAction SilentlyContinue)) {
			if ($k.Name -notlike 'history.jsonl.*') { "  note     $a kept aside (clashed with the shared copy): $($k.FullName)" }
		}
	}
	if (Test-Path -LiteralPath (Join-Path $STATE 'removed')) { "  note     files kept from removed accounts: $(Join-Path $STATE 'removed')" }
	# a `claude` function copied from an older `csw init pwsh` misses newer checks: compare each copy with this version's
	$want = (@((Cmd-Init 'pwsh') -split "\r?\n") -join "`n").TrimEnd()
	$files = @()
	if ($PROFILE) { $files += $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost }
	if ($env:CSW_PROFILE) { $files += $env:CSW_PROFILE } # test hook, as in install.ps1
	foreach ($f in @($files | Where-Object { $_ } | Select-Object -Unique)) {
		if (-not [IO.File]::Exists($f)) { continue }
		$on = $false
		$got = @(foreach ($l in [IO.File]::ReadAllLines($f)) {
			if ($l -eq '# csw: `claude` uses the current account (fast path: no extra process)') { $on = $true }
			if ($on) { $l; if ($l -eq '}') { break } }
		})
		if ($got.Count -and (($got -join "`n").TrimEnd() -ne $want)) {
			"  PROBLEM  $f has an older claude function: re-run the installer, or replace it with the output of csw init pwsh"
			$bad = $true
		}
	}
	if (Test-Path -LiteralPath $ROOT) {
		try {
			$okSids = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544')
			$other = @((Get-DirAcl $ROOT).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
				Where-Object { $_.AccessControlType -eq 'Allow' -and ($okSids -notcontains $_.IdentityReference.Value) } |
				ForEach-Object { $_.IdentityReference.Value } | Select-Object -Unique)
			if ($other.Count) { "  WARN     $ROOT (holds logins) is also accessible to: $($other -join ', '); restrict it to your user with icacls" }
		} catch { }
	}
	if (-not $bad) { 'all good' } else { exit 1 }
}

# --- help and command dispatch ------------------------------------------------
function Show-Usage {
	$on = $false
	foreach ($l in Get-Content -LiteralPath $PSCommandPath -TotalCount 60) {
		if ($l -notmatch '^#') { break }
		if ($l -match '^# csw: ') { $on = $true }
		if ($on) { $l -replace '^# ?', '' }
	}
}

function Remove-Account($a) { # delete an account folder; links are removed first so shared history is never followed
	$d = Join-Path $ROOT $a
	foreach ($i in Get-ChildItem -LiteralPath $d -Force) {
		if (Test-IsLink $i.FullName) { Remove-Link $i.FullName }
	}
	Remove-Item -LiteralPath $d -Recurse -Force
	Remove-Item -LiteralPath "$d.lock" -Recurse -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath (Join-Path $CACHE "$a.json") -Force -ErrorAction SilentlyContinue
}

function Invoke-Login($a) {
	$exe = Get-Claude
	$env:CLAUDE_CONFIG_DIR = Join-Path $ROOT $a
	& $exe auth login
	if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

function Main($argv) {
	$argv = @($argv)
	if ($argv.Count -gt 0 -and $argv[0] -eq '--utc') { $script:UTC = $true; $argv = @($argv | Select-Object -Skip 1) }
	$cmd = if ($argv.Count -gt 0) { [string]$argv[0] } else { '' }
	$rest = @($argv | Select-Object -Skip 1)
	if ($cmd -in 'ls', 'list', 'watch' -and $rest -contains '--utc') { $script:UTC = $true }
	switch ($cmd) {
		'' { Cmd-Pick }
		{ $_ -in 'ls', 'list' } {
			$lp = Start-LocalStatus
			Update-Readings
			Show-Table ($rest -contains '--color' -or -not [Console]::IsOutputRedirected)
			Show-LocalLine $lp
			if ($env:CSW_FOOTER -ne '0') { Get-TzNote } # the picker's reloads leave it out
		}
		'watch' {
			$sec = $TTL
			foreach ($b in $rest) { if ($b -match '^\d+$') { $sec = [int]$b } }
			while ($true) {
				$lp = Start-LocalStatus
				Update-Readings
				Write-Host -NoNewline "$Esc[H$Esc[2J"
				Get-Date -Format 'HH:mm:ss'
				Show-Table $true
				Show-LocalLine $lp
				Get-TzNote
				Start-Sleep -Seconds $sec
			}
		}
		'use' {
			Test-Name $(if ($rest.Count) { $rest[0] })
			if (-not (Test-Path -LiteralPath (Join-Path $ROOT $rest[0]) -PathType Container)) { Die "no account '$($rest[0])' (csw ls)" }
			Set-Current $rest[0]
			"csw: now using $($rest[0])"
		}
		'best' {
			Update-Readings
			$b = Get-Best
			if (-not $b) { Die 'no account with a usage reading (csw ls)' }
			Set-Current $b
			"csw: now using $b"
		}
		'run' { Cmd-Run $rest }
		'auto' {
			Ensure-Dir $STATE
			$f = Join-Path $STATE 'auto'
			$v = if ($rest.Count) { [string]$rest[0] } else { '' }
			if ($v -eq 'off') { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue; 'csw: auto-switch off' }
			elseif ($v -eq '') { if (Test-Path -LiteralPath $f) { "csw: auto-switch at $(Read-Line1 $f)% (5-hour)" } else { 'csw: auto-switch off' } }
			elseif ($v -notmatch '^\d+$') { Die 'usage: csw auto [PERCENT|off]' }
			else { Write-Text $f "$v`n"; "csw: on start, switch away at >= $v% 5-hour use" }
		}
		'add' {
			$n = if ($rest.Count) { [string]$rest[0] } else { '' }
			Test-Name $n
			$null = Get-Claude
			if (Test-Path -LiteralPath (Join-Path $ROOT $n)) { Die "account '$n' exists (csw login $n to sign in again)" }
			$opt = if ($rest.Count -gt 1) { [string]$rest[1] } else { '' }
			if ($opt -and $opt -ne '--local') { Die 'usage: csw add NAME [--local [URLS]]' }
			$urls = if ($rest.Count -gt 2) { [string]$rest[2] } else { '' }
			if ($urls -and $opt -ne '--local') { Die 'usage: csw add NAME [--local [URLS]]' }
			if ($urls) { Test-Urls $urls }
			Link-Account $n
			if (-not (Test-Path -LiteralPath (Join-Path $STATE 'current') -PathType Leaf) -or (Get-Item -LiteralPath (Join-Path $STATE 'current')).Length -eq 0) { Set-Current $n }
			if ($opt -eq '--local') {
				Set-LocalHosts $n $urls
				"csw: local account '$n' created: Claude Code on the local model (local-llm code), shared history"
				if (-not (Get-LocalCmd)) { Warn 'local-llm is not installed yet (the claude-best-practices kit)' }
				return
			}
			"csw: account '$n' created; signing in..."
			Invoke-Login $n
		}
		'local' {
			$n = if ($rest.Count) { [string]$rest[0] } else { '' }
			Test-Name $n
			if (-not (Test-LocalAccount $n)) { Die "'$n' is not a local account (csw add $n --local [URLS])" }
			$v = if ($rest.Count -gt 1) { [string]$rest[1] } else { '' }
			if (-not $v) { $h = Get-LocalHosts $n; if ($h) { $h } else { 'auto: the order local-llm picks' } }
			elseif ($v -eq '--auto') { Set-LocalHosts $n ''; "csw: $n uses local-llm's own order" }
			else { Test-Urls $v; Set-LocalHosts $n $v; "csw: $n uses $v" }
		}
		'login' {
			$n = if ($rest.Count) { [string]$rest[0] } else { '' }
			Test-Name $n
			$null = Get-Claude
			if (-not (Test-Path -LiteralPath (Join-Path $ROOT $n) -PathType Container)) { Die "no account '$n' (csw add $n)" }
			if (Test-LocalAccount $n) { Die "'$n' is a local account: no login" }
			Invoke-Login $n
		}
		{ $_ -in 'rm', 'remove' } {
			$n = if ($rest.Count) { [string]$rest[0] } else { '' }
			Test-Name $n
			if (-not (Test-Path -LiteralPath (Join-Path $ROOT $n) -PathType Container)) { Die "no account '$n'" }
			if (Test-InUse $n) { Die "'$n' has a running Claude session; close it first" }
			Write-Host -NoNewline "Forget account $n (its login on this machine; shared history stays)? Type the name: "
			$ans = [Console]::In.ReadLine()
			if ($ans -ne $n) { Die 'cancelled' }
			$was = Get-Current
			# what relink kept aside is the account's own data (conversations that clashed, settings): never deleted here
			$u = Join-Path (Join-Path $ROOT $n) '.unshared'
			if (@(Get-ChildItem -LiteralPath $u -Force -ErrorAction SilentlyContinue).Count) {
				$k = Join-Path (Join-Path $STATE 'removed') ("$n." + (Get-Date -Format 'yyyyMMdd-HHmmss'))
				Ensure-Dir (Split-Path $k)
				Move-Item -LiteralPath $u -Destination $k
				"csw: kept $n's set-aside files in $k"
			}
			Remove-Account $n
			if ($was -eq $n) { Remove-Item -LiteralPath (Join-Path $STATE 'current') -Force -ErrorAction SilentlyContinue }
			"csw: forgot $n"
		}
		'relink' { foreach ($a in Get-Accounts) { Link-Account $a; "shared: $a" } }
		'doctor' { Cmd-Doctor }
		'init' { Cmd-Init $(if ($rest.Count) { [string]$rest[0] } else { '' }) }
		{ $_ -in 'version', '--version', '-V' } { "csw $CSW_VERSION" }
		{ $_ -in '-h', '--help', 'help' } { Show-Usage }
		default { Die "unknown command '$cmd' (csw help)" }
	}
}

try {
	try { [Console]::OutputEncoding = $Utf8 } catch { }
	Main $args
} catch {
	Warn $_.Exception.Message
	exit 1
}
exit 0
