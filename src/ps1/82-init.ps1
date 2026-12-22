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
