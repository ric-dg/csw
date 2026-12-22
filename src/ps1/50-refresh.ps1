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
