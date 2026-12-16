# csw installer for Windows: puts csw.ps1 and csw.cmd in ~\.local\bin. No admin needed.
#
#   irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1 | iex
#
# In a terminal it asks (Enter = the default in capitals): add ~\.local\bin to PATH [Y/n], add the fast `claude`
# function to your profile [Y/n] (not asked when the profile is a link, e.g. into a dotfiles repo), `claude` in
# cmd.exe too [y/N]. Any of the switches below, -NoPrompt, CSW_NO_PROMPT=1 or CI=1, or redirected input: no
# questions, only what the switches say (scripts, CI):
#
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/ric-dg/csw/main/install.ps1))) -AddProfile -AddToPath
#   pwsh install.ps1 [-Version X.Y.Z] [-BinDir DIR] [-From DIR] [-AddProfile] [-AddToPath] [-CmdAlias] [-NoPrompt]
#                    [-Uninstall [-Purge]]
#
#   -Version X.Y.Z   install that release (default: the latest)
#   -BinDir DIR      where to put csw (default: ~\.local\bin)
#   -From DIR        install csw.ps1 and csw.cmd from a local folder instead of downloading (development)
#   -AddProfile      add the fast `claude` function to your PowerShell profile (all hosts, this edition)
#   -AddToPath       add BinDir to your user PATH
#   -CmdAlias        make `claude` run csw in cmd.exe too (doskey macro via the cmd AutoRun registry value)
#   -NoPrompt        never ask; do only what the switches say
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
	[switch]$NoPrompt,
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

	# Test hook: CSW_REG_ROOT=HKCU:\Software\csw-test-<x> redirects the PATH and AutoRun edits to a scratch key.
	$regRoot = $env:CSW_REG_ROOT
	if ($regRoot -and $regRoot -notmatch '^HKCU:\\Software\\csw-test-[\w.-]+$') { Fail 'CSW_REG_ROOT must look like HKCU:\Software\csw-test-NAME' }
	$cpKey = if ($regRoot) { "$regRoot\Software\Microsoft\Command Processor" } else { 'HKCU:\Software\Microsoft\Command Processor' }
	function Get-UserPath {
		if ($regRoot) { (Get-ItemProperty "$regRoot\Environment" -Name PATH -ErrorAction SilentlyContinue).PATH }
		else { [Environment]::GetEnvironmentVariable('PATH', 'User') }
	}
	function Set-UserPath($v) {
		if ($regRoot) {
			if (-not (Test-Path "$regRoot\Environment")) { New-Item "$regRoot\Environment" -Force | Out-Null }
			Set-ItemProperty "$regRoot\Environment" -Name PATH -Value $v
		} else { [Environment]::SetEnvironmentVariable('PATH', $v, 'User') }
	}
	function Get-AutoRun { (Get-ItemProperty $cpKey -Name AutoRun -ErrorAction SilentlyContinue).AutoRun }

	function Test-LinkedPath($p) { # is $p, or a folder above it, a symlink or junction?
		while ($p) {
			$i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
			if ($i -and $null -ne $i.LinkType) { return $true }
			$q = Split-Path -Parent $p
			if (-not $q -or $q -eq $p) { break }
			$p = $q
		}
		$false
	}
	function Write-Safe($path, $text) { # keep an existing UTF-8 BOM; write a temp file next to it, then swap
		$bom = $false
		if ([IO.File]::Exists($path)) {
			$b = [IO.File]::ReadAllBytes($path)
			$bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
		}
		$enc = New-Object System.Text.UTF8Encoding($bom)
		$tmp = Join-Path (Split-Path -Parent $path) ".csw-profile.$PID.new"
		[IO.File]::WriteAllText($tmp, $text, $enc)
		if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
	}
	function Remove-ProfileBlock($path) {
		if (-not (Test-Path -LiteralPath $path)) { return }
		$t = [IO.File]::ReadAllText($path)
		$n = [regex]::Replace($t, "(?s)\r?\n?" + [regex]::Escape($mark1) + ".*?" + [regex]::Escape($mark2) + "\r?\n?", "`n")
		if ($n -eq $t) { return }
		if (Test-LinkedPath $path) { Say "$path is (or is inside) a link: not edited; remove the csw block ($mark1 ... $mark2) by hand"; return }
		Write-Safe $path $n
	}

	if ($Uninstall) {
		foreach ($f in $files) { Remove-Item -LiteralPath (Join-Path $BinDir $f) -Force -ErrorAction SilentlyContinue }
		Say "removed csw from $BinDir"
		Remove-ProfileBlock $profilePath
		$u = Get-UserPath
		if ($u) {
			$keep = @($u.Split(';') | Where-Object { $_ -and ($_.TrimEnd('\') -ne $BinDir.TrimEnd('\')) })
			if ($keep.Count -ne @($u.Split(';') | Where-Object { $_ }).Count) { Set-UserPath ($keep -join ';'); Say 'removed BinDir from your user PATH' }
		}
		$ar = Get-AutoRun
		if ($ar -and $ar.Contains($autorun)) {
			$left = ($ar.Replace($autorun, '') -replace '^\s*&\s*|\s*&\s*$', '').Trim()
			if ($left) { Set-ItemProperty $cpKey -Name AutoRun -Value $left }
			else { Remove-ItemProperty $cpKey -Name AutoRun }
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
			$new = Join-Path $BinDir ".$f.new"
			$dest = Join-Path $BinDir $f
			Copy-Item -LiteralPath (Join-Path $tmp $f) -Destination $new -Force
			if ([IO.File]::Exists($dest)) { [IO.File]::Replace($new, $dest, [NullString]::Value) } else { [IO.File]::Move($new, $dest) }
		}
		$v = & (Join-Path $BinDir 'csw.cmd') version
		Say "installed $v to $BinDir"
	} finally {
		Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
	}

	$onPath = @(((Get-UserPath) + ';' + $env:PATH).Split(';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') }).Count -gt 0
	# no switch given, a person at the keyboard: ask, with the usual choices as defaults
	# test hook: CSW_TEST_ANSWERS="y,.,n" answers the questions in order ("." = Enter)
	$ask = -not ($AddToPath -or $AddProfile -or $CmdAlias -or $NoPrompt -or $env:CSW_NO_PROMPT -or $env:CI) -and
		(([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) -or $env:CSW_TEST_ANSWERS)
	# assigned inside the branch: `$x = if (...) { $queue }` would unroll the queue into its items
	$script:testAnswers = $null
	if ($env:CSW_TEST_ANSWERS) { $script:testAnswers = [Collections.Queue]::new([string[]]($env:CSW_TEST_ANSWERS -split ',')) }
	function Ask($q, $def) {
		$prompt = "csw-install: $q " + $(if ($def) { '[Y/n]' } else { '[y/N]' })
		if ($null -ne $script:testAnswers) { # test hook: none left = n, never the keyboard (an empty queue is falsy)
			$x = if ($script:testAnswers.Count) { $script:testAnswers.Dequeue() } else { 'n' }
			Say "$prompt $x"; $a = $x.Trim('.')
		} else {
			try { $a = Read-Host $prompt } catch { $a = 'n' } # no console to read from: no, not the default
		}
		if (-not $a) { $def } else { $a -match '^\s*[yY]' }
	}
	if ($ask) {
		if (-not $onPath) { $AddToPath = Ask "add $BinDir to your user PATH?" $true }
		$cur = if (Test-Path -LiteralPath $profilePath) { [IO.File]::ReadAllText($profilePath) } else { '' }
		if (Test-LinkedPath $profilePath) {
			Say "your PowerShell profile is a link ($profilePath): not asked, not edited. If it does not set up csw"
			Say '  already (a dotfiles repo may), add this line to it: csw init pwsh | Out-String | Invoke-Expression'
			$skipProfileHint = $true
		} elseif (-not $cur.Contains($mark1)) { $AddProfile = Ask "add the fast ``claude`` function to $profilePath?" $true }
		else { $AddProfile = $true } # already there: refresh it (the csw path inside may have changed)
		$ar = Get-AutoRun
		if (-not ($ar -and $ar.Contains($autorun))) { $CmdAlias = Ask '`claude` in cmd.exe runs csw too?' $false }
	}
	if ($AddToPath) {
		$u = Get-UserPath
		if (-not ($u -and @($u.Split(';') | Where-Object { $_.TrimEnd('\') -eq $BinDir.TrimEnd('\') }).Count)) {
			Set-UserPath (($u, $BinDir | Where-Object { $_ }) -join ';')
			Say "added $BinDir to your user PATH (new terminals pick it up)"
		}
		if (-not ($env:PATH.Split(';') -contains $BinDir)) { $env:PATH = "$BinDir;$env:PATH" }
	} elseif (-not $onPath) {
		Say "$BinDir is not on your PATH. Add it: re-run with -AddToPath, or:"
		Say "  [Environment]::SetEnvironmentVariable('PATH', `"`$([Environment]::GetEnvironmentVariable('PATH','User'));$BinDir`", 'User')"
	}
	if ($AddProfile) {
		$p = $profilePath
		if (Test-LinkedPath $p) {
			Say "$p is (or is inside) a symlink or junction: not written. Add this line to it by hand:"
			Say '  csw init pwsh | Out-String | Invoke-Expression'
		} else {
			New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
			Remove-ProfileBlock $p
			$fn = (& (Join-Path $BinDir 'csw.cmd') init pwsh) -join "`n"
			$block = "$mark1`n$fn`n$mark2`n"
			$cur = if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p) } else { '' }
			if ($cur -and -not $cur.EndsWith("`n")) { $cur += "`n" }
			Write-Safe $p ($cur + $block)
			Say "added the claude function to $p (open a new terminal)"
		}
	} elseif ($skipProfileHint) {
	} elseif (Test-LinkedPath $profilePath) {
		Say "your PowerShell profile is a link ($profilePath): if it does not set up csw already, add to it:"
		Say '  csw init pwsh | Out-String | Invoke-Expression'
	} else {
		Say 'for the fast `claude` function: re-run with -AddProfile (or add: csw init pwsh | Out-String | Invoke-Expression)'
	}
	if ($CmdAlias) {
		$ar = Get-AutoRun
		if (-not ($ar -and $ar.Contains($autorun))) {
			$new = if ($ar) { "$ar & $autorun" } else { $autorun }
			if (-not (Test-Path $cpKey)) { New-Item $cpKey -Force | Out-Null }
			Set-ItemProperty $cpKey -Name AutoRun -Value $new
		}
		Say 'cmd.exe: `claude` now runs csw (new cmd windows)'
	}
	if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { Say 'csw runs Claude Code, not found yet: https://docs.claude.com/en/docs/claude-code/setup' }
	if (-not (Get-Command fzf -ErrorAction SilentlyContinue)) { # optional: the interactive picker (csw with no arguments)
		# per-user managers first (scoop, mise: nothing system-wide), then winget, then Chocolatey (needs an
		# administrator shell; UAC does not prompt for it)
		$pm = if (Get-Command scoop -ErrorAction SilentlyContinue) { 'scoop install fzf' }
			elseif (Get-Command mise -ErrorAction SilentlyContinue) { 'mise use -g fzf' }
			elseif (Get-Command winget -ErrorAction SilentlyContinue) { 'winget install --id junegunn.fzf -e --source winget' }
			elseif (Get-Command choco -ErrorAction SilentlyContinue) { 'choco install fzf -y' }
		if (-not $pm) { Say 'optional: fzf for the interactive picker (github.com/junegunn/fzf)' }
		elseif ($ask -and (Ask "install fzf (optional: the interactive picker) with ``$pm``?" $true)) {
			$exe, $pmArgs = $pm -split ' '
			& $exe @pmArgs
			if ($LASTEXITCODE) { Say "install failed; run it yourself: $pm" }
		} else { Say "optional: fzf for the interactive picker: $pm" }
	}
	Say 'next: csw add NAME (sign in), then: csw help'
}

try { Install-Csw } catch { [Console]::Error.WriteLine($_.Exception.Message); if ($PSCommandPath) { exit 1 } else { return } } # irm | iex: exit would close the terminal
