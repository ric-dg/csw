# --- csw doctor ---------------------------------------------------------------
function Cmd-Doctor {
	$bad = $false
	"csw $CSW_VERSION (PowerShell $($PSVersionTable.PSVersion))"
	foreach ($c in 'claude', 'fzf') {
		$cmd = Get-Command $c -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
		if ($cmd) { '  ok       {0,-7} {1}' -f $c, $cmd.Source }
		elseif ($c -eq 'claude') { '  MISSING  {0,-7} https://docs.claude.com/en/docs/claude-code/setup' -f $c; $bad = $true }
		else { '  -        {0,-7} not installed (scoop install fzf)' -f $c }
	}
	$cur = Get-Current
	"accounts in ${ROOT}:"
	$all = Get-Accounts
	if ($all.Count -eq 0) { '  (none: csw add NAME)' }
	foreach ($a in $all) {
		$d = Join-Path $ROOT $a
		$cred = (Test-Path -LiteralPath (Join-Path $d '.credentials.json')) -and (Get-Item -LiteralPath (Join-Path $d '.credentials.json')).Length -gt 0
		$un = @(Get-Unshared $d)
		'  {0,-10} login:{1,-5} shared:{2,-4}{3}{4}' -f $a, $(if (Test-LocalAccount $a) { 'local' } elseif ($cred) { 'yes' } else { 'NO' }), $(if ($un.Count -eq 0) { 'yes' } else { 'NO' }), $(if ($a -eq $cur) { '  (current)' }), $(if ($un.Count) { "  not shared: $($un -join ' ') (csw relink)" })
		# what relink could not merge (it clashed with the shared copy); a merged prompt history is expected there
		foreach ($k in @(Get-ChildItem -LiteralPath (Join-Path $d '.unshared') -Force -ErrorAction SilentlyContinue)) {
			if ($k.Name -notlike 'history.jsonl.*') { "  note     $a kept aside (clashed with the shared copy): $($k.FullName)" }
		}
	}
	if (Test-Path -LiteralPath (Join-Path $STATE 'removed')) { "  note     files kept from removed accounts: $(Join-Path $STATE 'removed')" }
	# a `claude` function copied from an older `csw init pwsh` misses newer checks: compare each copy with this version's
	$want = (@((Cmd-Init 'pwsh') -split "\r?\n") -join "`n").TrimEnd()
	$files = @()
	if ($PROFILE) { $files += $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost }
	if ($env:CSW_PROFILE) { $files += $env:CSW_PROFILE } # test hook, as in install.ps1
	foreach ($f in @($files | Where-Object { $_ } | Select-Object -Unique)) {
		if (-not [IO.File]::Exists($f)) { continue }
		$on = $false
		$got = @(foreach ($l in [IO.File]::ReadAllLines($f)) {
			if ($l -eq '# csw: `claude` uses the current account (fast path: no extra process)') { $on = $true }
			if ($on) { $l; if ($l -eq '}') { break } }
		})
		if ($got.Count -and (($got -join "`n").TrimEnd() -ne $want)) {
			"  PROBLEM  $f has an older claude function: re-run the installer, or replace it with the output of csw init pwsh"
			$bad = $true
		}
	}
	if (Test-Path -LiteralPath $ROOT) {
		try {
			$okSids = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544')
			$other = @((Get-DirAcl $ROOT).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
				Where-Object { $_.AccessControlType -eq 'Allow' -and ($okSids -notcontains $_.IdentityReference.Value) } |
				ForEach-Object { $_.IdentityReference.Value } | Select-Object -Unique)
			if ($other.Count) { "  WARN     $ROOT (holds logins) is also accessible to: $($other -join ', '); restrict it to your user with icacls" }
		} catch { }
	}
	if (-not $bad) { 'all good' } else { exit 1 }
}
