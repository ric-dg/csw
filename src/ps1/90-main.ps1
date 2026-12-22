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
