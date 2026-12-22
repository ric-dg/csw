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
