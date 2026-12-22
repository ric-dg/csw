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
