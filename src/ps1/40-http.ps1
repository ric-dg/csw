# --- HTTP ---------------------------------------------------------------------
function Get-Http {
	if (-not $script:Http) {
		Add-Type -AssemblyName System.Net.Http
		try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
		$h = New-Object System.Net.Http.HttpClient
		$h.Timeout = [TimeSpan]::FromSeconds(15)
		$script:Http = $h
	}
	$script:Http
}

function New-Request($url, $headers, $body) { # headers go in the request object, never on a command line
	$null = Get-Http # loads System.Net.Http first (needed on Windows PowerShell)
	if ($url -notmatch '^(https://|http://(127\.0\.0\.1|localhost)[:/])') { Die "refusing non-HTTPS url $url" }
	$m = if ($null -ne $body) { [Net.Http.HttpMethod]::Post } else { [Net.Http.HttpMethod]::Get }
	$r = New-Object System.Net.Http.HttpRequestMessage($m, $url)
	[void]$r.Headers.TryAddWithoutValidation('User-Agent', $UA)
	foreach ($k in $headers.Keys) { [void]$r.Headers.TryAddWithoutValidation($k, [string]$headers[$k]) }
	if ($null -ne $body) { $r.Content = New-Object System.Net.Http.StringContent($body, $Utf8, 'application/json') }
	$r
}

function Receive-Response($task) { # response text, or throws on a network or HTTP error
	$resp = $task.GetAwaiter().GetResult()
	$text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
	if (-not $resp.IsSuccessStatusCode) { throw "HTTP $([int]$resp.StatusCode)" }
	$text
}
