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
