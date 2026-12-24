# csw.ps1 test suite for Windows: no network and no real logins. A fake claude.cmd and an
# in-process HTTP listener emulate Claude Code and Anthropic's two endpoints. Every
# scenario runs under each available PowerShell (pwsh 7, Windows PowerShell 5.1).
# Everything happens in a temporary USERPROFILE; your real accounts are never touched.
#
#   pwsh -NoProfile -File tests\run.ps1
#   pwsh -NoProfile -File tests\run.ps1 -Shells pwsh -Work C:\some\temp\dir
param(
	[string[]]$Shells = @('pwsh', 'powershell'),
	[string]$Work = (Join-Path ([IO.Path]::GetTempPath()) ('csw-test.' + [guid]::NewGuid().ToString('N').Substring(0, 8)))
)
$ErrorActionPreference = 'Stop'
# a Windows PowerShell 5.1 started from pwsh 7 inherits PowerShell 7's module path, where its own modules (Get-FileHash) fail to load
if ($PSVersionTable.PSVersion.Major -le 5 -and $env:PSModulePath -match 'PowerShell\\7') { $env:PSModulePath = (($env:PSModulePath -split ';') | Where-Object { $_ -notmatch 'PowerShell\\7' }) -join ';' }
$Repo = Split-Path -Parent $PSScriptRoot
$Csw = Join-Path $Repo 'csw.ps1'
$Inst = Join-Path $Repo 'install.ps1'
$script:Pass = 0
$script:Fail = 0
$script:Label = ''
$OrigPath = $env:PATH

function Check($desc, [bool]$cond) {
	if ($cond) { $script:Pass++ } else { $script:Fail++; Write-Host "  FAIL [$script:Label] $desc" }
}
function Has($text, $rx) { [regex]::IsMatch([string]$text, $rx, 'Multiline') }

# --- fake Anthropic endpoints ------------------------------------------------------
$listenerScript = {
	param($port, $dir)
	$l = New-Object System.Net.HttpListener
	$l.Prefixes.Add("http://127.0.0.1:$port/")
	$l.Start()
	while ($true) {
		$ctx = $l.GetContext()
		$rq = $ctx.Request
		$code = 200
		$out = ''
		$path = $rq.Url.AbsolutePath
		$body = ''
		if ($rq.HasEntityBody) { $body = (New-Object IO.StreamReader($rq.InputStream)).ReadToEnd() }
		if ($path -eq '/stop') { $ctx.Response.Close(); break }
		if ($path -eq '/token') {
			if ($rq.HttpMethod -eq 'POST' -and $body -match '"grant_type":"refresh_token"' -and $body -match '"refresh_token":"REFRESH-' -and $rq.ContentType -match 'application/json') {
				$f = Join-Path $dir 'refreshes'
				$n = 1 + $(if (Test-Path $f) { [int](Get-Content $f) } else { 0 })
				Set-Content $f $n
				$out = '{"access_token":"SECRET-fresh-' + $n + '","expires_in":28800,"refresh_token":"REFRESH-rotated","scope":"user:inference user:profile"}'
			} else { $code = 400 }
		} elseif ($path -eq '/token-empty') { $out = ''
		} elseif ($path -eq '/token-notoken') { $out = '{"error":{"type":"overloaded_error"}}'
		} elseif ($path -eq '/usage') {
			Add-Content (Join-Path $dir 'usage-calls') 'u'
			$tok = "$($rq.Headers['Authorization'])" -replace '^Bearer ', ''
			if ($rq.Headers['anthropic-beta'] -ne 'oauth-2025-04-20' -or $tok -notmatch '^SECRET-' -or $tok -match 'fail') { $code = 500 }
			else {
				$u = if ($tok -match 'busy') { 92 } elseif ($tok -match 'mid') { 40 } else { 10 }
				$sc = ''
				if ($tok -match 'mid') { $sc = ',"limits":[{"kind":"session","percent":40},{"kind":"weekly_scoped","percent":7.4,"resets_at":"2099-01-05T00:00:00+00:00","scope":{"model":{"id":null,"display_name":"Fable"},"surface":null}}]' }
				$out = '{"five_hour":{"utilization":' + $u + ',"resets_at":"2099-01-01T00:00:00.000000+00:00"},"seven_day":{"utilization":33.0,"resets_at":"2099-01-05T00:00:00+00:00"}' + $sc + '}'
			}
		} elseif ($path -like '/rel/*' -and (Test-Path (Join-Path $dir ($path.TrimStart('/'))))) {
			$raw = [IO.File]::ReadAllBytes((Join-Path $dir ($path.TrimStart('/'))))
		} else { $code = 404 }
		$buf = if ($raw) { $raw } else { [Text.Encoding]::UTF8.GetBytes($out) }
		$raw = $null
		$ctx.Response.StatusCode = $code
		$ctx.Response.ContentType = 'application/json'
		$ctx.Response.OutputStream.Write($buf, 0, $buf.Length)
		$ctx.Response.Close()
	}
	$l.Stop()
}

New-Item -ItemType Directory -Force -Path $Work | Out-Null
$port = (Get-Random -Minimum 20000 -Maximum 60000)
$fakeDir = Join-Path $Work 'fake'
New-Item -ItemType Directory -Force -Path $fakeDir | Out-Null
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$ps = [powershell]::Create()
$ps.Runspace = $rs
$null = $ps.AddScript($listenerScript).AddArgument($port).AddArgument($fakeDir)
$async = $ps.BeginInvoke()
Start-Sleep -Milliseconds 500

function Creds($dir, $access, $refresh, $expiresIn) {
	$ms = [long](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $expiresIn) * 1000)
	$j = '{"claudeAiOauth":{"accessToken":"' + $access + '","refreshToken":"' + $refresh + '","expiresAt":' + $ms +
		',"scopes":["user:inference","user:profile"],"subscriptionType":"max"},"mcpOAuth":{"s":{"expiresAt":0,"note":"2099-01-01T00:00:00Z"}}}'
	[IO.File]::WriteAllText((Join-Path $dir '.credentials.json'), $j)
}

try {
	foreach ($sh in $Shells) {
		$exe = Get-Command $sh -ErrorAction SilentlyContinue
		if (-not $exe) { Write-Host "skipping $sh (not installed)"; continue }
		$script:Label = $sh
		$ErrorActionPreference = 'Stop' # setup must not fail silently; relaxed again before the checks
		$W = Join-Path $Work $sh
		New-Item -ItemType Directory -Force -Path "$W\bin", "$W\shared\projects", "$W\home" | Out-Null
		# the fake claude is a .ps1 (Get-Command finds it as an ExternalScript): a .cmd would re-parse the arguments
		$fakeLines = 'Write-Output "CLAUDE dir=$env:CLAUDE_CONFIG_DIR args=$($args -join '' '')"',
			'if ($env:CSW_FAKE_ARGS) { [IO.File]::WriteAllText($env:CSW_FAKE_ARGS, ((@($args) | ForEach-Object { "[$_]" }) -join '''')) }'
		[IO.File]::WriteAllText("$W\bin\claude.ps1", ($fakeLines -join "`r`n") + "`r`n")
		$env:CSW_FAKE_ARGS = "$W\fake-args.txt"
		$env:CSW_REG_ROOT = "HKCU:\Software\csw-test-$PID" # installer PATH/AutoRun edits go to this scratch key, never the real ones
		$env:CSW_NO_PROMPT = '1' # the installer never waits for an answer, even when the suite runs in a terminal
		$savedCI = $env:CI; $env:CI = $null # a CI runner sets CI (installers then never ask): the tests decide that themselves
		$env:CSW_LOCAL = '0' # a real local-llm on PATH must not add its line; the local-line checks turn it on
		[IO.File]::WriteAllText("$W\shared\settings.json", '{"theme":"dark"}')
		[IO.File]::WriteAllText("$W\shared\projects\canary.txt", 'keep me')
		$env:USERPROFILE = "$W\home"
		$env:XDG_DATA_HOME = "$W\data"; $env:XDG_STATE_HOME = "$W\state"; $env:XDG_CACHE_HOME = "$W\cache"
		$env:CSW_SHARED = "$W\shared"
		$env:CSW_TOKEN_URL = "http://127.0.0.1:$port/token"; $env:CSW_USAGE_URL = "http://127.0.0.1:$port/usage"
		$env:CSW_TTL = $null
		$env:PATH = "$W\bin;$Repo;$OrigPath"
		$R = "$W\data\claude-accounts"
		Remove-Item "$fakeDir\refreshes" -ErrorAction SilentlyContinue

		# When this runner itself runs on Windows PowerShell 5.1, a native command's stderr redirected with 2>&1
		# becomes a terminating NativeCommandError under 'Stop', and the checks below expect failures that print
		# to stderr. Check() is the assertion from here on.
		$ErrorActionPreference = 'Continue'

		function C { # run csw.ps1 in the shell under test; returns stdout+stderr as one string
			$o = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw @args 2>&1 | Out-String
			$script:Exit = $LASTEXITCODE
			$o
		}
		function Get-DirAcl($p) {
			$di = New-Object IO.DirectoryInfo($p)
			if ($di.PSObject.Methods['GetAccessControl']) { $di.GetAccessControl() } else { [IO.FileSystemAclExtensions]::GetAccessControl($di) }
		}
		function Set-DirAcl($p, $acl) {
			$di = New-Object IO.DirectoryInfo($p)
			if ($di.PSObject.Methods['SetAccessControl']) { $di.SetAccessControl($acl) } else { [IO.FileSystemAclExtensions]::SetAccessControl($di, $acl) }
		}
		function Fails { $null = C @args; $script:Exit -ne 0 }

		# basics
		Check 'version' ((C version) -match '^csw 0\.\d+\.\d+')
		$h = C help
		Check 'help lists commands' ((Has $h 'csw ls') -and (Has $h 'csw init pwsh') -and -not (Has $h 'csw.ps1:'))
		Check 'unknown command fails' (Fails nonsense)
		Check 'bad names fail' ((Fails add 'a b') -and (Fails add '..\x') -and (Fails use '') -and (Fails add NUL))
		Check 'ls with no accounts says how to add one' (Has (C ls) 'no accounts yet: csw add NAME')

		# add: folders, junctions, shared files, first account becomes current
		foreach ($a in 'x', 'y', 'z', 'w') { $null = C add $a }
		Check 'add creates the account dir' (Test-Path "$R\x" -PathType Container)
		$pj = Get-Item "$R\y\projects" -Force
		Check 'projects is a junction' ($pj.LinkType -eq 'Junction')
		Check 'junction points at the shared dir' (@($pj.Target)[0] -eq "$W\shared\projects")
		Check 'junction shows shared content' ((Get-Content "$R\y\projects\canary.txt") -eq 'keep me')
		Check 'settings.json is shared' ((Get-Content "$R\y\settings.json" -Raw) -eq '{"theme":"dark"}')
		Check 'the user rules folder is shared' ((Get-Item "$R\y\rules" -Force).LinkType -eq 'Junction')
		[IO.File]::WriteAllText("$W\shared\keybindings.json", '{"k":1}'); $null = C relink
		Check 'relink shares keybindings.json once it exists' ((Get-Content "$R\y\keybindings.json" -Raw) -eq '{"k":1}')
		Check 'first account is current' ((Get-Content "$W\state\claude-accounts\current" -Raw).Trim() -eq 'x')
		Check 'add existing fails' (Fails add x)
		Creds "$R\x" 'SECRET-old' 'REFRESH-x' -100 # expired: must be refreshed
		Creds "$R\y" 'SECRET-busy' 'REFRESH-y' 3600
		Creds "$R\z" 'SECRET-mid' 'REFRESH-z' 3600

		# ls: usage, refresh, rotation, no leftovers
		$out = C ls
		Check 'ls shows refreshed x at 10%' (Has $out 'x .*10%')
		Check 'ls shows y at 92%' (Has $out 'y .*92%')
		Check 'ls shows z at 40%' (Has $out 'z .*40%')
		Check 'ls says w is not logged in' (Has $out 'w .*not logged in')
		Check 'ls shows the per-model column' (Has $out 'MODEL 7-DAY')
		Check "ls shows z's Fable weekly limit" (Has $out 'z .*Fable 7%')
		Check 'ls shows - for an account without per-model limits' (Has $out 'y .*33%.* - ')
		Check 'ls marks the current account' (Has $out '^\* x ')
		Check 'ls footer names the zone with its UTC offset' (Has $out 'times in .*\(UTC[+-]\d\d:\d\d\)')
		if ($sh -eq 'pwsh') { Check 'ls footer uses the IANA zone name on PowerShell 7' (Has $out 'times in [A-Za-z_]+/[A-Za-z_/+-]+ \(UTC') }
		else { Check 'ls footer says local time on 5.1 (no IANA lookup), not made-up initials' (Has $out 'times in local time \(UTC') }
		Check 'ls table has no colour when piped' (-not (Has $out "$([char]27)\["))
		Check 'no local line without local-llm (or with CSW_LOCAL=0)' (-not (Has $out '^  local '))
		# claude-local line: a stand-in local-llm.cmd answers like `local-llm status --code`
		$env:CSW_LOCAL = $null
		[IO.File]::WriteAllText("$W\bin\local-llm.cmd", "@echo coder @ http://127.0.0.1:11434`r`n")
		Check 'ls ends with the local model line when local-llm is installed' (Has (C ls) '^  local      coder @ 127\.0\.0\.1:11434 . no usage limits . claude-local\r?$')
		# the picker (plain menu: input is redirected): typing local starts claude-local, the account stays
		[IO.File]::WriteAllText("$W\bin\local-llm.cmd", "@echo off`r`nif `"%1`"==`"code`" (echo started> `"%~dp0local-started.txt`"& exit /b 0)`r`necho coder @ http://127.0.0.1:11434`r`n")
		$before = (Get-Content "$W\state\claude-accounts\current" -Raw).Trim()
		$null = 'local' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw 2>&1
		Check 'picker: local starts claude-local' (Test-Path "$W\bin\local-started.txt")
		Check 'picker: local keeps the current account' ((Get-Content "$W\state\claude-accounts\current" -Raw).Trim() -eq $before)
		# a local account: shared history like any account, Claude Code on the local model, no login, never "best"
		[IO.File]::WriteAllText("$W\bin\local-llm.ps1", "if (`$args[0] -eq 'code') { [IO.File]::WriteAllText('$W\local-started.txt', [string]`$env:LOCAL_LLM_CONFIG_DIR); exit 0 }`r`n")
		$null = C add loc --local
		Check 'add --local: shared links and the marker, no login' (((Get-Item "$R\loc\projects" -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-Path "$R\loc\.csw-local") -and -not (Test-Path "$R\loc\.credentials.json"))
		$out = C ls
		Check "ls: the local account's row names the model" (Has $out '^  loc .*coder @ 127\.0\.0\.1:11434 . no usage limits')
		Check 'ls: no separate local line once a local account exists' (-not (Has $out '^  local '))
		Check 'login refuses a local account' (Fails login loc)
		Check 'best never picks the local account' (-not (Has (C best) 'now using loc'))
		$null = C use loc
		$null = C run
		Check "run on a local account: local-llm code in that account's folder" ((Test-Path "$W\local-started.txt") -and (Get-Content "$W\local-started.txt" -Raw) -eq "$R\loc")
		Check 'init pwsh: the fast path hands a local account to csw run' (Has (C init pwsh) 'csw-local')
		# pinned URLs: a tunnel's port, passed to local-llm as LOCAL_LLM_HOSTS
		[IO.File]::WriteAllText("$W\bin\local-llm.cmd", "@echo off`r`nif defined LOCAL_LLM_HOSTS (for /f `"tokens=1 delims=,`" %%h in (`"%LOCAL_LLM_HOSTS%`") do echo coder @ %%h) else (echo coder @ http://127.0.0.1:11434)`r`n")
		[IO.File]::WriteAllText("$W\bin\local-llm.ps1", "if (`$args[0] -eq 'code') { [IO.File]::WriteAllText('$W\local-hosts.txt', [string]`$env:LOCAL_LLM_HOSTS); exit 0 }`r`n")
		$null = C add lpc --local http://127.0.0.1:11435
		Check 'add --local URLS: the marker holds the URLs' ((Get-Content "$R\lpc\.csw-local" -TotalCount 1) -eq 'http://127.0.0.1:11435')
		$env:CSW_TTL = '0'
		Check 'ls: a pinned local account asks its own URLs' (Has (C ls) '^  lpc .*coder @ 127\.0\.0\.1:11435 . no usage limits')
		$env:CSW_TTL = $null
		$null = C use lpc
		$null = C run
		Check 'run on a pinned local account sets LOCAL_LLM_HOSTS' ((Get-Content "$W\local-hosts.txt" -Raw) -eq 'http://127.0.0.1:11435')
		Check 'add --local rejects odd URLs' (Fails add bad --local 'http://x;rm')
		Check 'csw local shows the URLs' ((C local lpc).Trim() -eq 'http://127.0.0.1:11435')
		$null = C local lpc http://127.0.0.1:11436
		Check 'csw local changes them; ls asks the new ones at once (cached reading dropped)' (Has (C ls) '^. lpc .*coder @ 127\.0\.0\.1:11436')
		$null = C local lpc --auto
		Check "csw local --auto: the order local-llm picks" ((C local lpc) -match '^auto:')
		Check 'csw local and add refuse anything but http(s)://host[:port]' ((Fails local lpc ftp://x) -and (Fails local lpc 'http://a:b') -and (Fails local lpc http://x/path) -and (Fails local lpc 'http://x,') -and (Fails add bad2 --local 'http://x y'))
		Check 'csw local refuses an account that is not local' (Fails local x)
		$null = 'lpc' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm lpc 2>&1
		$null = C use $before
		$null = 'loc' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm loc 2>&1
		Remove-Item -LiteralPath "$W\bin\local-llm.ps1"
		[IO.File]::WriteAllText("$W\bin\local-llm.cmd", "@exit /b 3`r`n")
		$env:CSW_TTL = '0' # the last answer is reused within TTL
		Check 'ls says when no local model answers' (Has (C ls) '^  local      no local model reachable')
		$env:CSW_TTL = $null
		Check 'a failed probe is not reused: asked again on the next ls' (Has (C ls) '^  local      no local model reachable')
		[IO.File]::WriteAllText("$W\bin\local-llm.cmd", "@echo off`r`necho probed>> `"%~dp0probes.txt`"`r`necho coder @ http://127.0.0.1:11434`r`n")
		$null = C ls
		$null = C ls
		Check "the local model's answer is reused within TTL (one probe for two ls)" (@(Get-Content "$W\bin\probes.txt").Count -eq 1)
		Check 'CSW_FOOTER=0 (picker reloads) leaves the footer out' (& { $env:CSW_FOOTER = '0'; $o = C ls; $env:CSW_FOOTER = $null; -not (Has $o '^times in') })
		Remove-Item -LiteralPath "$W\bin\local-llm.cmd"
		$env:CSW_LOCAL = '0'
		$env:CSW_TTL = '99999'
		$out = C ls --utc
		Check 'ls --utc shows reset date and time in UTC' (Has $out 'x .*Jan 01 00:00 \(.*Jan 05 00:00 \(')
		Check 'ls --utc footer says UTC' (Has $out '^times in UTC')
		Check 'cached reading is reused (one refresh in total)' ([int](Get-Content "$fakeDir\refreshes") -eq 1)
		$env:CSW_TTL = $null
		$cj = Get-Content "$R\x\.credentials.json" -Raw
		Check 'refresh saved the new access token' ($cj -match 'SECRET-fresh')
		Check 'refresh saved the rotated refresh token' ($cj -match 'REFRESH-rotated')
		Check 'refresh kept other fields and dates as text' (($cj -match '"subscriptionType"') -and ($cj -match '2099-01-01T00:00:00Z'))
		Check 'no lock left behind' (-not (Test-Path "$R\x\.oauth_refresh.lock") -and -not (Test-Path "$R\x.lock"))
		Check 'no temp files left' (@(Get-ChildItem $W\data, $W\cache -Recurse -Force -Filter '.refresh.*').Count -eq 0)
		$cache = Get-Content "$W\cache\claude-accounts\y.json" -Raw
		Check 'cache holds the raw reply' ($cache -match '"utilization":92')

		# usage endpoint failure, stale lock
		Creds "$R\w" 'SECRET-fail' 'REFRESH-w' 3600
		$env:CSW_TTL = '0'
		$out = C ls
		Check 'ls says usage unavailable on an HTTP error' (Has $out 'w .*usage unavailable \(network or rate limit\)')
		# .invalid never resolves (RFC 6761): the lookup fails on this machine, no request is sent
		$env:CSW_USAGE_URL = 'https://nohost.invalid/stats'
		$out = C ls
		$env:CSW_USAGE_URL = "http://127.0.0.1:$port/usage"
		Check 'ls names a failed name lookup' (Has $out 'x .*usage unavailable \(DNS: cannot resolve nohost\.invalid\)')
		Creds "$R\x" 'SECRET-old2' 'REFRESH-x2' -100
		$null = New-Item -ItemType Directory "$R\x\.oauth_refresh.lock"
		(Get-Item "$R\x\.oauth_refresh.lock").LastWriteTime = (Get-Date).AddMinutes(-5)
		$env:CSW_TTL = '0'
		$out = C ls
		Check 'a stale lock is taken over and the login refreshed' ((Has $out 'x .*10%') -and ((Get-Content "$R\x\.credentials.json" -Raw) -match 'SECRET-fresh'))
		$env:CSW_TTL = $null

		# data safety: an account's own folders (a former standalone config dir) are merged into the shared ones
		$null = C add m
		[IO.Directory]::Delete("$R\m\projects", $false)
		New-Item -ItemType Directory -Force -Path "$R\m\projects\C--p", "$R\m\projects\C--q", "$W\shared\projects\C--p" | Out-Null
		[IO.File]::WriteAllText("$R\m\projects\C--p\aaaa.jsonl", 'own')
		[IO.File]::WriteAllText("$R\m\projects\C--q\bbbb.jsonl", 'own-q')
		[IO.File]::WriteAllText("$R\m\projects\C--p\same.jsonl", 'same'); [IO.File]::WriteAllText("$W\shared\projects\C--p\same.jsonl", 'same')
		[IO.File]::WriteAllText("$R\m\projects\C--p\clash.jsonl", 'mine'); [IO.File]::WriteAllText("$W\shared\projects\C--p\clash.jsonl", 'theirs')
		$out = C relink
		Check 'relink merges an account''s own sessions into the shared folder' ((Get-Content "$W\shared\projects\C--p\aaaa.jsonl" -Raw) -eq 'own')
		Check 'relink merges a whole project folder the shared one lacks' ((Get-Content "$W\shared\projects\C--q\bbbb.jsonl" -Raw) -eq 'own-q')
		Check 'relink never overwrites a shared session' ((Get-Content "$W\shared\projects\C--p\clash.jsonl" -Raw) -eq 'theirs')
		Check 'relink keeps a clashing session aside and says so' ((@(Get-ChildItem "$R\m\.unshared\projects.*\C--p\clash.jsonl").Count -eq 1) -and (Has $out 'clashed with the shared copy'))
		Check 'relink links the merged folder' (((Get-Item "$R\m\projects" -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-Path "$R\m\projects\canary.txt"))
		Check 'doctor lists what was kept aside' (Has (C doctor) 'm kept aside .*projects\.')
		# a junction that points somewhere else is not "shared"; relink points it at the shared copy
		[IO.Directory]::Delete("$R\m\todos", $false)
		New-Item -ItemType Directory -Force -Path "$W\elsewhere" | Out-Null
		New-Item -ItemType Junction -Path "$R\m\todos" -Value "$W\elsewhere" | Out-Null
		Check 'doctor: a stray junction does not count as shared' (Has (C doctor) 'm .*not shared: todos')
		$null = C relink
		Check 'relink repoints a stray junction' (@((Get-Item "$R\m\todos" -Force).Target)[0] -eq "$W\shared\todos")
		# rm keeps what was kept aside, and forgets the account as the current one
		$null = C use m
		$null = 'm' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm m 2>&1
		Check 'rm keeps an account''s set-aside files' (@(Get-ChildItem "$W\state\claude-accounts\removed\m.*\projects.*\C--p\clash.jsonl").Count -eq 1)
		Check 'rm of the current account clears the choice' (-not (Test-Path "$W\state\claude-accounts\current"))
		Check 'shared sessions survive rm' ((Get-Content "$W\shared\projects\C--p\aaaa.jsonl" -Raw) -eq 'own')
		# refresh: a 2xx reply without a usable token is never saved as the login
		foreach ($reply in 'empty', 'notoken') {
			Creds "$R\z" 'SECRET-mid' 'REFRESH-z' -100
			$env:CSW_TOKEN_URL = "http://127.0.0.1:$port/token-$reply"; $env:CSW_TTL = '0'
			$out = C ls
			$env:CSW_TOKEN_URL = "http://127.0.0.1:$port/token"; $env:CSW_TTL = $null
			$cj = Get-Content "$R\z\.credentials.json" -Raw
			Check "refresh: a $reply reply keeps the old login" (($cj -match '"refreshToken":"REFRESH-z"') -and ($cj -notmatch 'null'))
			Check "refresh: a $reply reply says the login expired" (Has $out 'z .*login expired')
		}
		Creds "$R\z" 'SECRET-mid' 'REFRESH-z' 3600
		Check 'no reading temp files left' (@(Get-ChildItem "$W\cache" -Recurse -Force -Filter '*.tmp').Count -eq 0)

		# use, best, auto, run
		$null = C use y
		Check 'use switches the current account' ((Get-Content "$W\state\claude-accounts\current" -Raw).Trim() -eq 'y')
		Check 'use of an unknown account fails' (Fails use nope)
		$env:CSW_TTL = '99999'
		$null = C best
		Check 'best picks the account with the most 5-hour room' ((Get-Content "$W\state\claude-accounts\current" -Raw).Trim() -eq 'x')
		$null = C use z
		$out = C run --continue
		Check 'run starts claude in the current account dir' (Has $out ('dir=' + [regex]::Escape("$R\z") + ' '))
		Check 'run passes arguments through' (Has $out 'args=--continue')
		$null = C auto 95
		$env:CSW_TTL = '0'
		Remove-Item "$fakeDir\usage-calls" -ErrorAction SilentlyContinue
		$null = C run
		Check "auto under the threshold asks only the current account's usage" (@(Get-Content "$fakeDir\usage-calls").Count -eq 1)
		$env:CSW_TTL = '99999'
		$null = C use z
		$null = C auto 30
		Check 'auto shows its threshold' ((C auto) -match '30%')
		$out = C run
		Check 'auto switches away from a busy account' ((Has $out 'switching to x') -and (Has $out ('dir=' + [regex]::Escape("$R\x") + ' ')))
		Check 'auto rejects junk' (Fails auto abc)
		$null = C auto off
		Check 'auto off' ((C auto) -match 'off')
		$env:CSW_TTL = $null

		# claude function and shim
		$f = C init pwsh
		Check 'init pwsh prints a claude function' (Has $f '^function claude')
		Check 'init cmd prints a doskey macro' ((C init cmd) -match 'doskey claude=')
		$null = C use y
		$o = & $exe.Source -NoProfile -ExecutionPolicy Bypass -Command "csw.cmd init pwsh | Out-String | Invoke-Expression; claude --fast" 2>&1 | Out-String
		Check 'claude function fast path uses the current account' ((Has $o ('dir=' + [regex]::Escape("$R\y") + ' ')) -and (Has $o 'args=--fast'))
		$null = C auto 99
		$o = & $exe.Source -NoProfile -ExecutionPolicy Bypass -Command "csw.cmd init pwsh | Out-String | Invoke-Expression; claude --slow" 2>&1 | Out-String
		Check 'claude function hands over to csw run when auto is on' (Has $o 'args=--slow')
		# awkward arguments must arrive intact on both paths: multi-line with a double quote, an empty string, an & and a trailing backslash
		$fn = "$W\fn.ps1"
		[IO.File]::WriteAllText($fn, ('csw.cmd init pwsh | Out-String | Invoke-Expression' + "`r`n" + 'claude ("l1`nl2 `"q`" end") '''' ''a&b'' (''c:\dir\'') ''x y'''))
		$want = "[l1`nl2 `"q`" end][][a&b][c:\dir\][x y]"
		foreach ($mode in 'auto', 'fast') {
			if ($mode -eq 'fast') { $null = C auto off }
			Remove-Item $env:CSW_FAKE_ARGS -ErrorAction SilentlyContinue
			$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $fn 2>&1
			$got = if (Test-Path $env:CSW_FAKE_ARGS) { [IO.File]::ReadAllText($env:CSW_FAKE_ARGS) } else { '<none>' }
			Check "claude function passes awkward arguments intact ($mode path)" ($got -eq $want)
		}
		$null = C auto off
		$o = (cmd /c "csw.cmd version" 2>&1 | Out-String)
		Check 'csw.cmd runs csw.ps1' ($o -match '^csw 0\.')
		$null = cmd /c "csw.cmd nonsense" 2>&1
		Check 'csw.cmd passes the exit code on' ($LASTEXITCODE -eq 1)
		$dr = C doctor
		Check 'doctor is happy with a fake claude' ($dr -match 'all good')
		Check 'doctor says every shared item is shared' (-not (Has $dr 'not shared') -and -not (Has $dr 'WARN'))
		# a claude function copied from an older csw init pwsh is reported; the current one is not
		$env:CSW_PROFILE = Join-Path $W 'profile.ps1'
		[IO.File]::WriteAllText($env:CSW_PROFILE, ("# mine`n" + ((C init pwsh) -join "`n") + "`n"))
		Check 'doctor accepts the current claude function in the profile' (-not (Has (C doctor) 'older claude function'))
		[IO.File]::WriteAllText($env:CSW_PROFILE, ("# mine`n" + ((C init pwsh) -join "`n").Replace('$a = ''''', '$a = ""') + "`n"))
		Check 'doctor reports an older claude function in the profile' (Has (C doctor) 'profile\.ps1 has an older claude function')
		Remove-Item Env:CSW_PROFILE
		$acl = Get-DirAcl $R
		$others = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -notin @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544') })
		Check 'the accounts root has no inheritance and no other principals' ($acl.AreAccessRulesProtected -and $others.Count -eq 0)
		$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')), 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
		Set-DirAcl $R $acl
		Check 'doctor warns when others can access the accounts root' (Has (C doctor) 'WARN')
		$acl = Get-DirAcl $R
		[void]$acl.RemoveAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')), 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
		Set-DirAcl $R $acl

		# run notices a missing shared item or a hard-link fallback that went stale, and relinks; doctor reports it
		$null = C use z
		[IO.File]::Delete("$R\z\settings.json")
		Check 'doctor reports a missing shared file' ((C doctor) -match 'z .*not shared: settings\.json')
		$null = C run
		Check 'run relinks a missing shared file' ((Get-Content "$R\z\settings.json" -Raw) -eq '{"theme":"dark"}')
		[IO.File]::Delete("$R\z\settings.json")
		[IO.File]::WriteAllText("$R\z\settings.json", '{"stale":true,"x":1}') # a plain copy, as after a broken hard link
		$null = C run
		Check 'run relinks a stale copy and keeps it under .unshared' (((Get-Content "$R\z\settings.json" -Raw) -eq '{"theme":"dark"}') -and @(Get-ChildItem "$R\z\.unshared" -Filter 'settings.json.*').Count -eq 1)
		[IO.Directory]::Delete("$R\z\plugins", $false)
		$null = C run
		Check 'run relinks a missing junction' ((Get-Item "$R\z\plugins" -Force).LinkType -eq 'Junction')

		# a failed save keeps the freshly rotated login (never deletes the .new file) and names it without printing tokens
		Creds "$R\x" 'SECRET-old3' 'REFRESH-x3' -100
		$cl = [IO.File]::Open("$R\x\.credentials.json", 'Open', 'Read', 'Read') # locked: the swap must fail
		$env:CSW_TTL = '0'
		$out = C ls
		$cl.Dispose()
		$env:CSW_TTL = $null
		$kept = @(Get-ChildItem "$R\x" -Force -Filter '.refresh.*.new')
		Check 'a failed save keeps the new login file' ($kept.Count -eq 1 -and (Get-Content $kept[0].FullName -Raw) -match 'REFRESH-rotated')
		Check 'the warning names the kept file but not the tokens' ((($out -replace '\s+', '') -match 'keptthenewloginin.*\.refresh\.\d+\.new') -and -not (Has $out 'REFRESH-rotated') -and -not (Has $out 'SECRET-fresh'))
		$kept | Remove-Item -Force
		Creds "$R\x" 'SECRET-ok' 'REFRESH-ok' 3600

		# relink, rm
		[IO.Directory]::Delete("$R\y\projects", $false)
		$null = C relink
		Check 'relink restores a missing junction' ((Get-Item "$R\y\projects" -Force).LinkType -eq 'Junction')
		[IO.Directory]::Delete("$R\y\skills", $false)
		New-Item -ItemType Directory "$R\y\skills" | Out-Null
		[IO.File]::WriteAllText("$R\y\skills\mine.txt", 'x')
		$null = C relink
		Check 'relink merges a real folder into the shared one' ((Get-Item "$R\y\skills" -Force).LinkType -eq 'Junction' -and (Get-Content "$W\shared\skills\mine.txt" -Raw) -eq 'x' -and @(Get-ChildItem "$R\y\.unshared" -Filter 'skills.*' -ErrorAction SilentlyContinue).Count -eq 0)
		# an account's own prompt history (older csw) is merged on relink: time order, exact duplicates once
		Remove-Item -LiteralPath "$R\y\history.jsonl" -Force
		[IO.File]::WriteAllLines("$W\shared\history.jsonl", [string[]]@('{"display":"b","timestamp":200}', '{"display":"d","timestamp":400}'))
		[IO.File]::WriteAllLines("$R\y\history.jsonl", [string[]]@('{"display":"a","timestamp":100}', '{"display":"d","timestamp":400}', '{"display":"c","timestamp": 300}'))
		$null = C relink
		$order = -join @([IO.File]::ReadAllLines("$W\shared\history.jsonl") | ForEach-Object { ($_ | ConvertFrom-Json).display })
		Check "relink merges an account's own prompt history in time order, once (got $order)" ($order -eq 'abcd')
		Check 'relink keeps the merged history shared and the own copy under .unshared' (((Get-Content "$R\y\history.jsonl" -Raw) -eq (Get-Content "$W\shared\history.jsonl" -Raw)) -and @(Get-ChildItem "$R\y\.unshared" -Filter 'history.jsonl.*').Count -eq 1)
		$null = 'nope' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm w 2>&1
		Check 'rm with the wrong name cancels' (Test-Path "$R\w")
		$null = 'w' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm w 2>&1
		Check 'rm with the right name removes the account' (-not (Test-Path "$R\w") -and -not (Test-Path "$W\cache\claude-accounts\w.json"))
		$null = 'y' | & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Csw rm y 2>&1
		Check 'rm never follows links into the shared history' (-not (Test-Path "$R\y") -and (Get-Content "$W\shared\projects\canary.txt") -eq 'keep me' -and (Test-Path "$W\shared\settings.json"))

		# installer: from a local folder, and from a fake release with checksums
		$B = "$W\inst\bin"
		$env:CSW_PROFILE = "$W\inst\profile.ps1"
		$io = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B -AddProfile 2>&1 | Out-String
		Check 'installer -From installs csw.ps1 and csw.cmd' ((Test-Path "$B\csw.ps1") -and (Test-Path "$B\csw.cmd") -and (Has $io 'installed csw 0\.'))
		Check 'installer writes the claude function to the profile' ((Get-Content $env:CSW_PROFILE -Raw) -match 'function claude' -and (Get-Content $env:CSW_PROFILE -Raw) -match [regex]::Escape("$B\csw.ps1"))
		Check 'the profile function does not go through csw.cmd' (-not ((Get-Content $env:CSW_PROFILE -Raw) -match 'csw\.cmd run'))
		& $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B -AddProfile 2>&1 | Out-Null
		Check 'installer is idempotent on the profile' ((@(Select-String -Path $env:CSW_PROFILE -Pattern '# >>> csw >>>').Count) -eq 1)
		$rel = "$fakeDir\rel"
		New-Item -ItemType Directory -Force -Path $rel | Out-Null
		Copy-Item "$Repo\csw.ps1", "$Repo\csw.cmd" $rel
		$sums = foreach ($n in 'csw.ps1', 'csw.cmd') { "$((Get-FileHash "$rel\$n" -Algorithm SHA256).Hash.ToLower())  $n" }
		[IO.File]::WriteAllText("$rel\csw-windows.sha256", ($sums -join "`n") + "`n")
		$env:CSW_RELEASE_URL = "http://127.0.0.1:$port/rel"
		$B2 = "$W\inst\bin2"
		$io = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -BinDir $B2 2>&1 | Out-String
		Check 'installer downloads and verifies a release' ((Test-Path "$B2\csw.ps1") -and (Has $io 'checksum OK for csw.ps1'))
		[IO.File]::WriteAllText("$rel\csw.ps1", "# csw.ps1 tampered`n")
		$B3 = "$W\inst\bin3"
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -BinDir $B3 2>&1
		Check 'installer refuses a checksum mismatch' (($LASTEXITCODE -ne 0) -and -not (Test-Path "$B3\csw.ps1"))
		$env:CSW_RELEASE_URL = $null
		# PATH and the cmd AutoRun go to the scratch registry key (CSW_REG_ROOT), never the real values
		$cp = "$env:CSW_REG_ROOT\Software\Microsoft\Command Processor"
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B -AddToPath -CmdAlias 2>&1
		Check 'installer -AddToPath and -CmdAlias write to the scratch key' (((Get-ItemProperty "$env:CSW_REG_ROOT\Environment").PATH -split ';') -contains $B -and (Get-ItemProperty $cp).AutoRun -match 'doskey claude=')
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -BinDir $B -Uninstall 2>&1
		Check 'uninstall removes the files and the profile block' (-not (Test-Path "$B\csw.cmd") -and -not ((Get-Content $env:CSW_PROFILE -Raw) -match 'csw'))
		Check 'uninstall removes PATH and AutoRun entries from the scratch key' ((-not ((Get-ItemProperty "$env:CSW_REG_ROOT\Environment").PATH -split ';' -contains $B)) -and -not (Get-ItemProperty $cp -Name AutoRun -ErrorAction SilentlyContinue).AutoRun)
		# a profile behind a junction is never written; an existing BOM survives
		$real = "$W\inst\realprof"; New-Item -ItemType Directory -Force $real | Out-Null
		New-Item -ItemType Junction -Path "$W\inst\linkprof" -Value $real | Out-Null
		$env:CSW_PROFILE = "$W\inst\linkprof\profile.ps1"
		$io = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B -AddProfile 2>&1 | Out-String
		Check 'installer does not write a profile behind a junction and prints the line to add' ((-not (Test-Path "$real\profile.ps1")) -and ($LASTEXITCODE -eq 0) -and (Has $io 'Invoke-Expression') -and (Test-Path "$B\csw.ps1"))
		$env:CSW_PROFILE = "$W\inst\bom.ps1"
		[IO.File]::WriteAllText($env:CSW_PROFILE, "# mine`r`n", (New-Object Text.UTF8Encoding($true)))
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B -AddProfile 2>&1
		$bb = [IO.File]::ReadAllBytes($env:CSW_PROFILE)
		Check 'installer keeps the BOM and the existing profile content' (($bb[0] -eq 0xEF -and $bb[1] -eq 0xBB -and $bb[2] -eq 0xBF) -and ([IO.File]::ReadAllText($env:CSW_PROFILE) -match '# mine') -and ([IO.File]::ReadAllText($env:CSW_PROFILE) -match 'function claude') -and @(Get-ChildItem "$W\inst" -Force -Filter '.csw-profile.*').Count -eq 0)
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -BinDir $B -Uninstall 2>&1
		# no switches: the questions (answers scripted: Enter = PATH yes, n = no profile, y = cmd macro)
		$env:CSW_PROFILE = "$W\inst\asked.ps1"; $env:CSW_NO_PROMPT = $null; $env:CSW_TEST_ANSWERS = '.,n,y'
		$io = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B 2>&1 | Out-String
		$env:CSW_NO_PROMPT = '1'; $env:CSW_TEST_ANSWERS = $null
		Check 'installer asks: Enter adds PATH, n skips the profile, y adds the cmd macro' ((Has $io 'user PATH\? \[Y/n\]') -and
			(((Get-ItemProperty "$env:CSW_REG_ROOT\Environment").PATH -split ';') -contains $B) -and -not (Test-Path $env:CSW_PROFILE) -and
			((Get-ItemProperty $cp).AutoRun -match 'doskey claude='))
		$env:CSW_PROFILE = "$W\inst\linkprof\profile.ps1"; $env:CSW_NO_PROMPT = $null; $env:CSW_TEST_ANSWERS = '.,.'
		$io = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -From $Repo -BinDir $B 2>&1 | Out-String
		$env:CSW_NO_PROMPT = '1'; $env:CSW_TEST_ANSWERS = $null
		Check 'installer does not ask about a linked profile and prints the line instead' ((-not (Has $io 'profile.*\[Y/n\]')) -and (Has $io 'is a link') -and -not (Test-Path "$real\profile.ps1"))
		$null = & $exe.Source -NoProfile -ExecutionPolicy Bypass -File $Inst -BinDir $B -Uninstall 2>&1
		$env:CSW_PROFILE = $null
	}
	$shv = (Select-String -Path (Join-Path $Repo 'csw') -Pattern '^CSW_VERSION=(.*)$').Matches[0].Groups[1].Value
	$psv = (Select-String -Path $Csw -Pattern "^\`$CSW_VERSION = '(.*)'").Matches[0].Groups[1].Value
	$script:Label = 'repo'
	Check "csw ($shv) and csw.ps1 ($psv) have the same version" ($shv -eq $psv)
} finally {
	try { Invoke-WebRequest "http://127.0.0.1:$port/stop" -UseBasicParsing -TimeoutSec 5 | Out-Null } catch { }
	$ps.Dispose(); $rs.Dispose()
	$env:PATH = $OrigPath
	$env:CSW_LOCAL = $null
	if ($env:CSW_REG_ROOT -like 'HKCU:\Software\csw-test-*') { Remove-Item -LiteralPath $env:CSW_REG_ROOT -Recurse -Force -ErrorAction SilentlyContinue }
	$env:CSW_REG_ROOT = $null
	$env:CSW_NO_PROMPT = $null
	$env:CI = $savedCI
	if ($Work -like '*csw-test.*') { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host "$script:Pass passed, $script:Fail failed"
if ($script:Fail -gt 0) { exit 1 }