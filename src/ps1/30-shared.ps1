# --- links (directory junctions; files: symlink if allowed, else hard link) ---
function Test-IsLink($p) {
	$i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if (-not $i) { return $false }
	if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $true }
	return ($i.LinkType -eq 'HardLink')
}

function Remove-Link($p) { # remove only the link, never what it points at
	$i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if (-not $i) { return }
	if ($i.PSIsContainer) { [IO.Directory]::Delete($p, $false) } else { [IO.File]::Delete($p) }
}

# Is item $name of account dir $dir still the shared one? A junction/symlink counts; a hard-link
# fallback counts while it is the same file (size + write time equal to the shared copy's).
function Test-Linked($dir, $name, $isDir) {
	$p = Join-Path $dir $name
	try { $at = [IO.File]::GetAttributes($p) } catch { return $false }
	if ($at -band [IO.FileAttributes]::ReparsePoint) { # it counts only when it reaches the shared copy, not a stray target
		$t = Get-LinkTarget $p
		return (-not $t -or [IO.Path]::GetFullPath($t).TrimEnd('\') -eq [IO.Path]::GetFullPath((Join-Path $SHARED $name)).TrimEnd('\'))
	}
	if ($isDir) { return $false }
	$a = New-Object IO.FileInfo($p)
	$b = New-Object IO.FileInfo((Join-Path $SHARED $name))
	($b.Exists -and $a.Length -eq $b.Length -and $a.LastWriteTimeUtc -eq $b.LastWriteTimeUtc)
}

function Get-LinkTarget($p) { # a junction's or symlink's target: .NET 6+ property (no cmdlet), else Get-Item's
	$i = New-Object IO.FileInfo($p)
	if ($i.PSObject.Properties['LinkTarget']) { return [string]$i.LinkTarget }
	[string]@((Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue).Target)[0]
}

function Test-SameFile($a, $b) { # same bytes (no Get-FileHash: its module may not load, see Get-DirAcl)
	$x = New-Object IO.FileInfo($a)
	$y = New-Object IO.FileInfo($b)
	if (-not $y.Exists -or $x.Length -ne $y.Length) { return $false }
	$h = [Security.Cryptography.SHA256]::Create()
	[BitConverter]::ToString($h.ComputeHash([IO.File]::ReadAllBytes($a))) -eq [BitConverter]::ToString($h.ComputeHash([IO.File]::ReadAllBytes($b)))
}

# move $src's entries into $dst without overwriting anything: folders merge (projects\ holds one folder per working
# directory, sessions inside are UUID-named), an identical file is dropped, a clashing one stays in $src
function Merge-Into($src, $dst) {
	foreach ($e in @(Get-ChildItem -LiteralPath $src -Force)) {
		$t = Join-Path $dst $e.Name
		$there = Get-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
		$isLink = [bool]($e.Attributes -band [IO.FileAttributes]::ReparsePoint)
		if (-not $there) { Move-Item -LiteralPath $e.FullName -Destination $t }
		elseif ($e.PSIsContainer -and -not $isLink -and $there.PSIsContainer) {
			Merge-Into $e.FullName $t
			if (@(Get-ChildItem -LiteralPath $e.FullName -Force).Count -eq 0) { [IO.Directory]::Delete($e.FullName, $false) }
		} elseif (-not $e.PSIsContainer -and -not $there.PSIsContainer -and (Test-SameFile $e.FullName $t)) { [IO.File]::Delete($e.FullName) }
	}
}

function Set-Aside($dir, $name) { # keep what could not be shared under $dir\.unshared, dated
	$u = Join-Path $dir '.unshared'
	Ensure-Dir $u
	Move-Item -LiteralPath (Join-Path $dir $name) -Destination (Join-Path $u ("$name." + (Get-Date -Format 'yyyyMMdd-HHmmss')))
	# a merged prompt history is expected there; anything else is worth a look
	if ($name -ne 'history.jsonl') { Warn "$(Split-Path $dir -Leaf)\$name clashed with the shared copy: kept in $u (csw doctor lists it)" }
}

function Get-Unshared($dir) { # shared items that are missing or no longer shared in account dir $dir
	$bad = @()
	foreach ($n in $SHARE_DIRS) { if (-not (Test-Linked $dir $n $true)) { $bad += $n } }
	foreach ($n in $SHARE_FILES) {
		# the history must always be linked (Link-Account makes it); the other files only when the shared copy exists
		if (($n -eq 'history.jsonl' -or [IO.File]::Exists((Join-Path $SHARED $n))) -and -not (Test-Linked $dir $n $false)) { $bad += $n }
	}
	$bad
}

# point item $name of account dir $dir at the shared copy. An account's own folder (a former standalone config dir,
# or Claude Code run before csw linked it) is merged in first, so its conversations stay listed in every account;
# only what clashes is kept aside, under .unshared (csw doctor lists it, csw rm keeps it)
function Share($dir, $name) {
	$p = Join-Path $dir $name
	if (Test-Linked $dir $name ($SHARE_DIRS -contains $name)) { return }
	if (Test-IsLink $p) { Remove-Link $p } # a stale hard link or a stray junction: drop it, relink below
	$target = Join-Path $SHARED $name
	$it = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if ($it -and $it.PSIsContainer -and [IO.Directory]::Exists($target)) {
		Merge-Into $p $target
		if (@(Get-ChildItem -LiteralPath $p -Force).Count -eq 0) { [IO.Directory]::Delete($p, $false) } else { Set-Aside $dir $name }
	} elseif ($it -and -not $it.PSIsContainer -and [IO.File]::Exists($target) -and (Test-SameFile $p $target)) {
		[IO.File]::Delete($p)
	} elseif ($it) { Set-Aside $dir $name }
	if (Test-Path -LiteralPath $target -PathType Container) {
		New-Item -ItemType Junction -Path $p -Value $target | Out-Null
	} else {
		try { New-Item -ItemType SymbolicLink -Path $p -Value $target | Out-Null } # needs Developer Mode or admin
		catch {
			try { New-Item -ItemType HardLink -Path $p -Value $target | Out-Null } # same drive only
			catch { Warn "could not share $name (needs a symlink or a hard link on the same drive as $SHARED)" }
		}
	}
}

function Get-DirAcl($p) { # no Get-Acl: its module may not load when PSModulePath is shared between editions
	$di = New-Object IO.DirectoryInfo($p)
	if ($di.PSObject.Methods['GetAccessControl']) { $di.GetAccessControl() } else { [IO.FileSystemAclExtensions]::GetAccessControl($di) }
}

function Set-DirAcl($p, $acl) {
	$di = New-Object IO.DirectoryInfo($p)
	if ($di.PSObject.Methods['SetAccessControl']) { $di.SetAccessControl($acl) } else { [IO.FileSystemAclExtensions]::SetAccessControl($di, $acl) }
}

function Ensure-Root { # the accounts folder holds logins: only you, SYSTEM and Administrators may use it
	if (Test-Path -LiteralPath $ROOT) { return }
	Ensure-Dir $ROOT
	try {
		$acl = Get-DirAcl $ROOT
		$acl.SetAccessRuleProtection($true, $false) # no inheritance, inherited rules dropped
		$me = [Security.Principal.WindowsIdentity]::GetCurrent().User
		$sids = @($me, (New-Object Security.Principal.SecurityIdentifier('S-1-5-18')), (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
		foreach ($s in $sids) {
			$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($s, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
		}
		Set-DirAcl $ROOT $acl
	} catch { Warn "could not restrict access to ${ROOT}: $($_.Exception.Message)" }
}

# add an account's own prompt history (older csw made one when ~/.claude had none) to the shared one: lines
# kept as they are, exact duplicates dropped, stable sort by "timestamp". Rewritten in place, not replaced: other
# accounts may share it through hard links, which a new file would leave on the old copy. Under the lock Claude
# Code's proper-lockfile takes (<file>.lock), so a running session's prompt is not lost meanwhile.
function Merge-History($p) {
	$h = Join-Path $SHARED 'history.jsonl'
	if (-not (Lock-Dir "$h.lock")) { throw 'the shared prompt history stays locked' }
	try { Merge-HistoryLocked $h $p } finally { Unlock-Dir "$h.lock" }
}

function Merge-HistoryLocked($h, $p) {
	$seen = New-Object 'Collections.Generic.HashSet[string]'
	$i = 0
	$rows = foreach ($l in @([IO.File]::ReadAllLines($h)) + @([IO.File]::ReadAllLines($p))) {
		if ($l.Trim() -and $seen.Add($l)) {
			$t = if ($l -match '"timestamp": *(\d+)') { [long]$Matches[1] } else { 0L }
			[pscustomobject]@{ T = $t; I = ($i++); L = $l }
		}
	}
	[IO.File]::WriteAllLines($h, [string[]]@($rows | Sort-Object T, I | ForEach-Object L), (New-Object Text.UTF8Encoding($false)))
}

function Link-Account($a) {
	Ensure-Root
	$d = Join-Path $ROOT $a
	Ensure-Dir $d
	foreach ($n in $SHARE_DIRS) {
		Ensure-Dir (Join-Path $SHARED $n)
		Share $d $n
	}
	# the prompt history is always shared: made when missing, or each account would start its own copy
	$h = Join-Path $SHARED 'history.jsonl'
	if (-not [IO.File]::Exists($h)) { [IO.File]::WriteAllText($h, '') }
	$own = Join-Path $d 'history.jsonl'
	if ([IO.File]::Exists($own) -and -not (Test-Linked $d 'history.jsonl' $false)) {
		try { Merge-History $own } catch { Warn "could not merge $own into ${h}: it stays under .unshared" }
	}
	foreach ($n in $SHARE_FILES) {
		if (Test-Path -LiteralPath (Join-Path $SHARED $n)) { Share $d $n }
	}
}
