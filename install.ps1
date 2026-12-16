# csw installer for Windows: puts csw.ps1 and csw.cmd in ~\.local\bin. No admin needed.
#
#   irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1 | iex
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1))) -AddProfile -AddToPath
#
#   pwsh install.ps1 [-Version X.Y.Z] [-BinDir DIR] [-From DIR] [-AddProfile] [-AddToPath] [-CmdAlias] [-Uninstall [-Purge]]
#
#   -Version X.Y.Z   install that release (default: the latest)
#   -BinDir DIR      where to put csw (default: ~\.local\bin)
#   -From DIR        install csw.ps1 and csw.cmd from a local folder instead of downloading (development)
#   -AddProfile      add the fast `claude` function to your PowerShell profile (all hosts, this edition)
#   -AddToPath       add BinDir to your user PATH
#   -CmdAlias        make `claude` run csw in cmd.exe too (doskey macro via the cmd AutoRun registry value)
#   -Uninstall       remove csw (and what -AddProfile/-AddToPath/-CmdAlias added); -Purge also deletes
#                    its accounts, logins and caches
#
# Re-running updates. Downloads the release's csw.ps1, csw.cmd and csw-windows.sha256 over
# HTTPS (TLS 1.2+) and refuses to install unless the SHA-256 matches. Everything runs from
# Install-Csw on the last line, so a download cut off half-way can't run half a script.
param(
	[string]$Version = '',
	[string]$BinDir = '',
	[string]$From = '',
	[switch]$AddProfile,
	[switch]$AddToPath,
	[switch]$CmdAlias,
	[switch]$Uninstall,
	[switch]$Purge
)

function Install-Csw {
	$ErrorActionPreference = 'Stop'
	$ProgressPreference = 'SilentlyContinue'
	$repo = if ($env:CSW_REPO) { $env:CSW_REPO } else { 'ric-dg/csw' }
	$home_ = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
	if (-not $BinDir) { $BinDir = Join-Path $home_ '.local\bin' }
	$utf8 = New-Object System.Text.UTF8Encoding($false)
	$files = 'csw.ps1', 'csw.cmd'
	$mark1 = '# >>> csw >>>'
	$mark2 = '# <<< csw <<<'
	$profilePath = if ($env:CSW_PROFILE) { $env:CSW_PROFILE } else { $PROFILE.CurrentUserAllHosts } # CSW_PROFILE: test hook
	$autorun = 'doskey claude=csw.cmd run $*'

	function Say($m) { Write-Host "csw-install: $m" }
	function Fail($m) { throw "csw-install: error: $m" }

	function Remove-ProfileBlock($path) {
		if (-not (Test-Path -LiteralPath $path)) { return }
		$t = [IO.File]::ReadAllText($path)
		$n = [regex]::Replace($t, "(?s)\r?\n?" + [regex]::Escape($mark1) + ".*?" + [regex]::Escape($mark2) + "\r?\n?", "`n")
		if ($n -ne $t) { [IO.File]::WriteAllText($path, $n, $utf8) }
	}
	function Get-AutoRun { (Get-ItemProperty 'HKCU:\Software\Microsoft\Command Processor' -Name AutoRun -ErrorAction SilentlyContinue).AutoRun }

	if ($Uninstall) {
		foreach ($f in $files) { Remove-Item -LiteralPath (Join-Path $BinDir $f) -Force -ErrorAction SilentlyContinue }
		Say "removed csw from $BinDir"
		Remove-ProfileBlock $profilePath
		$u = [Environment]::GetEnvironmentVariable('PATH', 'User')
		if ($u) {
			$keep = @($u.Split(';') | Where-Object { $_ -and ($_.TrimEnd('\') -ne $BinDir.TrimEnd('\')) })
			if ($keep.Count -ne @($u.Split(';') | Where-Object { $_ }).Count) { [Environment]::SetEnvironmentVariable('PATH', ($keep -join ';'), 'User'); Say 'removed BinDir from your user PATH' }
		}
		$ar = Get-AutoRun
		if ($ar -and $ar.Contains($autorun)) {
			$left = ($ar.Replace($autorun, '') -replace '^\s*&\s*|\s*&\s*$', '').Trim()
			if ($left) { Set-ItemProperty 'HKCU:\Software\Microsoft\Command Processor' -Name AutoRun -Value $left }
			else { Remove-ItemProperty 'HKCU:\Software\Microsoft\Command Processor' -Name AutoRun }
			Say 'removed the cmd claude macro'
		}
		if ($Purge) {
			$data = Join-Path $(if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path $home_ '.local\share' }) 'claude-accounts'
			$state = Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $home_ '.local\state' }) 'claude-accounts'
			$cache = Join-Path $(if ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME } else { Join-Path $home_ '.cache' }) 'claude-accounts'
			foreach ($d in $data, $state, $cache) {
				if (-not (Test-Path -LiteralPath $d)) { continue }
				# remove links first: Windows PowerShell 5.1 would otherwise follow junctions into ~\.claude
				foreach ($i in Get-ChildItem -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue) {
					if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { if ($i.PSIsContainer) { [IO.Directory]::Delete($i.FullName, $false) } else { [IO.File]::Delete($i.FullName) } }
				}
				Remove-Item -LiteralPath $d -Recurse -Force
			}
			Say "deleted csw's accounts and logins ($data), state and cache"
			Say 'your conversations in ~\.claude were not touched'
		} else {
			Say "kept csw's accounts and logins (delete with -Uninstall -Purge)"
		}
		return
	}

	try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
	$tmp = Join-Path ([IO.Path]::GetTempPath()) ('csw-install.' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	New-Item -ItemType Directory -Path $tmp | Out-Null
	try {
		if ($From) {
			foreach ($f in $files) {
				$src = Join-Path $From $f
				if (-not (Test-Path -LiteralPath $src)) { Fail "no such file: $src" }
				Copy-Item -LiteralPath $src -Destination (Join-Path $tmp $f)
			}
			Say "installing local files from $From"
		} else {
			$url = if ($env:CSW_RELEASE_URL) { $env:CSW_RELEASE_URL } elseif ($Version) { "https://github.com/$repo/releases/download/v$($Version.TrimStart('v'))" } else { "https://github.com/$repo/releases/latest/download" }
			foreach ($f in $files + 'csw-windows.sha256') {
				Say "downloading $url/$f"
				try { Invoke-WebRequest -UseBasicParsing -Uri "$url/$f" -OutFile (Join-Path $tmp $f) } catch { Fail "download failed: $url/$f" }
			}
			$sums = @{}
			foreach ($l in Get-Content -LiteralPath (Join-Path $tmp 'csw-windows.sha256')) {
				if ($l -match '^([0-9a-fA-F]{64})\s+\*?(\S+)\s*$') { $sums[$Matches[2]] = $Matches[1].ToLower() }
			}
			foreach ($f in $files) {
				$got = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $tmp $f)).Hash.ToLower()
				if (-not $sums[$f] -or $got -ne $sums[$f]) { Fail "checksum mismatch for $f (expected $($sums[$f]), got $got); not installing" }
				Say "checksum OK for $f ($got)"
			}
		}

		$errs = $null
		[void][Management.Automation.Language.Parser]::ParseFile((Join-Path $tmp 'csw.ps1'), [ref]$null, [ref]$errs)
		if ($errs -and $errs.Count) { Fail 'downloaded csw.ps1 has a syntax error; not installing' }
		if ((Get-Content -LiteralPath (Join-Path $tmp 'csw.ps1') -TotalCount 1) -notmatch '^# csw\.ps1') { Fail 'downloaded file is not csw.ps1' }

		New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
		# copy next to the target, then rename: an update never leaves a half-written file
		foreach ($f in $files) {
			Copy-Item -LiteralPath (Join-Path $tmp $f) -Destination (Join-Path $BinDir ".$f.new") -Force
			Move-Item -LiteralPath (Join-Path $BinDir ".$f.new") -Destination (Join-Path $BinDir $f) -Force
		}
		$v = & (Join-Path $BinDir 'csw.cmd') version
		Say "installed $v to $BinDir"
	} finally {
		Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
	}

	$onPath = @(([Environment]::GetEnvironmentVariable('PATH', 'User') + ';' + $env:PATH).Split(';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') }).Count -gt 0
	if ($AddToPath) {
		$u = [Environment]::GetEnvironmentVariable('PATH', 'User')
		if (-not ($u -and @($u.Split(';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') }).Count)) {
			[Environment]::SetEnvironmentVariable('PATH', (($u, $BinDir | Where-Object { $_ }) -join ';'), 'User')
			Say "added $BinDir to your user PATH (new terminals pick it up)"
		}
		if (-not ($env:PATH.Split(';') -contains $BinDir)) { $env:PATH = "$BinDir;$env:PATH" }
	} elseif (-not $onPath) {
		Say "$BinDir is not on your PATH. Add it: re-run with -AddToPath, or:"
		Say "  [Environment]::SetEnvironmentVariable('PATH', `"`$([Environment]::GetEnvironmentVariable('PATH','User'));$BinDir`", 'User')"
	}
	if ($AddProfile) {
		$p = $profilePath
		New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
		Remove-ProfileBlock $p
		$fn = ((& (Join-Path $BinDir 'csw.cmd') init pwsh) -join "`n").Replace('csw.cmd run', "& '$(Join-Path $BinDir 'csw.cmd')' run")
		$block = "$mark1`n$fn`n$mark2`n"
		$cur = if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p) } else { '' }
		if ($cur -and -not $cur.EndsWith("`n")) { $cur += "`n" }
		[IO.File]::WriteAllText($p, $cur + $block, $utf8)
		Say "added the claude function to $p (open a new terminal)"
	} else {
		Say 'for the fast `claude` function: re-run with -AddProfile (or add: csw init pwsh | Out-String | Invoke-Expression)'
	}
	if ($CmdAlias) {
		$ar = Get-AutoRun
		if (-not ($ar -and $ar.Contains($autorun))) {
			$new = if ($ar) { "$ar & $autorun" } else { $autorun }
			if (-not (Test-Path 'HKCU:\Software\Microsoft\Command Processor')) { New-Item 'HKCU:\Software\Microsoft\Command Processor' -Force | Out-Null }
			Set-ItemProperty 'HKCU:\Software\Microsoft\Command Processor' -Name AutoRun -Value $new
		}
		Say 'cmd.exe: `claude` now runs csw (new cmd windows)'
	}
	$missing = @()
	if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { $missing += 'claude' }
	if ($missing.Count) { Say "csw also needs: $($missing -join ' ') (https://docs.claude.com/en/docs/claude-code/setup)" }
	if (-not (Get-Command fzf -ErrorAction SilentlyContinue)) { Say 'optional: install fzf for the interactive picker (scoop install fzf)' }
	Say 'next: csw add NAME (sign in), then: csw help'
}

try { Install-Csw } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
