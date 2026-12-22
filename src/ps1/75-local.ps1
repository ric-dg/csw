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
