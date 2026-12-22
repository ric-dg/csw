# --- helpers ------------------------------------------------------------------
function Die($m) { throw (New-Object System.InvalidOperationException($m)) }

function Warn($m) { [Console]::Error.WriteLine("csw: $m") }

function Test-Cmd($n) { [bool](Get-Command $n -ErrorAction SilentlyContinue) }

function Test-Name($n) {
	if (-not $n -or $n -notmatch '^[A-Za-z0-9_-]+\z' -or $n -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)$') {
		Die 'account names: letters, digits, - and _'
	}
}

function Get-Claude { # the real claude program (never a function or alias)
	$c = Get-Command claude -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
	if (-not $c) { Die 'claude is not installed: https://docs.claude.com/en/docs/claude-code/setup' }
	$c.Source
}

function Write-Text($path, $text) { [IO.File]::WriteAllText($path, $text, $Utf8) }

function Read-Line1($path) { # first line, trimmed, or ''
	if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
	$l = Get-Content -LiteralPath $path -TotalCount 1 -ErrorAction SilentlyContinue
	if ($null -eq $l) { '' } else { "$l".Trim() }
}

function Now-Epoch { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

function Ensure-Dir($p) { if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Force -Path $p | Out-Null } }

$JsonDateKind = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')

function ConvertFrom-JsonText($t) { # keep ISO timestamps as strings on PowerShell 7
	if ($JsonDateKind) { $t | ConvertFrom-Json -DateKind String } else { $t | ConvertFrom-Json }
}

function Read-Json($path) {
	# UTF-8 like Write-Text (Windows PowerShell 5.1's Get-Content reads the ANSI code page: "·" became "Â·")
	try { ConvertFrom-JsonText ([IO.File]::ReadAllText($path, $Utf8)) } catch { $null }
}
