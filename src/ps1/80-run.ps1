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
