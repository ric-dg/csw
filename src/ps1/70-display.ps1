# --- display (rows, table, time zone, best account) ---------------------------
function Format-Rel($s) {
	$s = [math]::Floor($s)
	if ($s -lt 0) { 'now' }
	elseif ($s -lt 3600) { "$([math]::Floor($s / 60))m" }
	elseif ($s -lt 86400) { '{0}h{1:00}m' -f [math]::Floor($s / 3600), [math]::Floor(($s % 3600) / 60) }
	else { "$([math]::Floor($s / 86400))d$([math]::Floor(($s % 86400) / 3600))h" }
}

function Get-Time($v) { # ISO timestamp (string or DateTime) -> DateTimeOffset, or $null
	try {
		if ($v -is [datetime]) { return (New-Object DateTimeOffset($v.ToUniversalTime())) }
		[DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture)
	} catch { $null }
}

# "Nov 13 13:20 (2h54m)": local time (or UTC with --utc) plus the countdown, rounded to the minute
function Format-Reset($w) {
	if (-not $w -or -not $w.resets_at) { return '' }
	$t = Get-Time $w.resets_at
	if (-not $t) { return [string]$w.resets_at }
	$shown = $t.AddSeconds(30)
	$when = if ($UTC) { $shown.UtcDateTime } else { $shown.LocalDateTime }
	'{0} ({1})' -f $when.ToString('MMM dd HH:mm', [Globalization.CultureInfo]::InvariantCulture), (Format-Rel (($t - [DateTimeOffset]::UtcNow).TotalSeconds))
}

function Format-Pct($w) {
	if (-not $w -or $null -eq $w.utilization) { '-' } else { "$([math]::Floor([double]$w.utilization))%" }
}

# one object per account: Name Five FiveReset Seven SevenReset Scoped Note
function Get-Rows {
	$cur = Get-Current
	foreach ($a in Get-Accounts) {
		$f = Join-Path $CACHE "$a.json"
		if (-not (Test-Path -LiteralPath $f) -or (Get-Item -LiteralPath $f).Length -eq 0) { Write-Err $f 'no reading yet' }
		$j = Read-Json $f
		$note = @()
		if ($a -eq $cur) { $note += 'current' }
		if (Test-InUse $a) { $note += 'running' }
		$note = $note -join ', '
		if ($j -and $j.local) {
			[pscustomobject]@{ Name = $a; Five = '-'; FiveReset = ''; Seven = '-'; SevenReset = ''; Scoped = '-'; Note = (@([string]$j.local, $note) | Where-Object { $_ }) -join ', ' }
			continue
		}
		if (-not $j -or $j.error) {
			$e = if ($j) { [string]$j.error } else { 'no reading yet' }
			[pscustomobject]@{ Name = $a; Five = '-'; FiveReset = ''; Seven = '-'; SevenReset = ''; Scoped = '-'; Note = $e }
			continue
		}
		$sc = @($j.limits | Where-Object { $_ -and $_.kind -eq 'weekly_scoped' -and $null -ne $_.percent } | ForEach-Object {
			$n = if ($_.scope.model.display_name) { $_.scope.model.display_name } else { 'model' }
			"$n $([math]::Floor([double]$_.percent))%"
		})
		[pscustomobject]@{ Name = $a; Five = (Format-Pct $j.five_hour); FiveReset = (Format-Reset $j.five_hour)
			Seven = (Format-Pct $j.seven_day); SevenReset = (Format-Reset $j.seven_day)
			Scoped = $(if ($sc.Count -eq 0) { '-' } else { $sc -join " $([char]0x00B7) " }); Note = $note }
	}
}

function Format-Bar($p, $color) {
	if ($p -eq '-') { return '          ' }
	$v = [double]$p.TrimEnd('%')
	$n = [int][math]::Floor($v / 10 + 0.5)
	$s = ('#' * $n) + ('.' * (10 - $n))
	if (-not $color) { return $s }
	$c = if ($v -ge 80) { '31' } elseif ($v -ge 50) { '33' } else { '32' }
	"$Esc[${c}m$s$Esc[0m"
}

function Show-Table($color) {
	$rows = @(Get-Rows)
	$scoped = @($rows | Where-Object { $_.Scoped -ne '-' }).Count -gt 0
	$h = '  {0,-10} {1,-15} {2,-20}  {3,-15} {4,-20}  ' -f 'ACCOUNT', '5-HOUR', 'RESETS', '7-DAY', 'RESETS'
	if ($scoped) { $h += '{0,-14}' -f 'MODEL 7-DAY' }
	$h
	if ($rows.Count -eq 0) { '  (no accounts yet: csw add NAME)' }
	foreach ($r in $rows) {
		$mark = if ($r.Note -match 'current') { '*' } else { ' ' }
		$l = '{0} {1,-10} {2} {3,4}  {4,-20}  {5} {6,4}  {7,-20}  ' -f $mark, $r.Name, (Format-Bar $r.Five $color), $r.Five, $r.FiveReset, (Format-Bar $r.Seven $color), $r.Seven, $r.SevenReset
		if ($scoped) { $l += '{0,-14}' -f $r.Scoped }
		$l + $r.Note
	}
}

function Get-Best { # the logged-in account with the lowest 5h use (ties: lowest 7d)
	$cands = foreach ($a in Get-Accounts) {
		$j = Read-Json (Join-Path $CACHE "$a.json")
		if (-not $j -or $j.error -or $null -eq $j.five_hour.utilization) { continue }
		$w = if ($null -eq $j.seven_day.utilization) { 0.0 } else { [double]$j.seven_day.utilization }
		if ($w -ge 100) { continue }
		[pscustomobject]@{ A = $a; U = [double]$j.five_hour.utilization; W = $w }
	}
	$b = @($cands | Sort-Object U, W | Select-Object -First 1)
	if ($b.Count -gt 0 -and $b[0]) { $b[0].A } else { '' }
}

# which clock the RESETS column uses; a bare zone name is ambiguous, so show the offset too
function Get-TzNote {
	if ($UTC) { return 'times in UTC (csw ls without --utc: local time)' }
	$now = Get-Date
	$tz = [TimeZoneInfo]::Local
	# Windows has no zone abbreviations ("Malay Peninsula Standard Time"): the IANA name (Asia/Singapore) is the
	# unambiguous one, available from .NET 6 (PowerShell 7.2+). Without it (5.1) "local time": initials of the
	# Windows name ("MPST") look like a real abbreviation but are not one. Linux/macOS ids are IANA already.
	$name = 'local time'
	if ($tz.Id -match '/') { $name = $tz.Id } else {
		$m = [TimeZoneInfo].GetMethod('TryConvertWindowsIdToIanaId', [Type[]]@([string], [string].MakeByRefType()))
		if ($m) { $ref = [object[]]@($tz.Id, $null); if ($m.Invoke($null, $ref)) { $name = $ref[1] } }
	}
	$off = $tz.GetUtcOffset($now)
	$sign = if ($off -lt [TimeSpan]::Zero) { '-' } else { '+' }
	$dot = [string][char]0x00B7
	'times in {0} (UTC{1}{2:00}:{3:00}) {4} {5} here = {6} UTC {4} csw ls --utc for UTC' -f $name, $sign, [math]::Abs($off.Hours), [math]::Abs($off.Minutes), $dot, $now.ToString('HH:mm'), $now.ToUniversalTime().ToString('HH:mm')
}
