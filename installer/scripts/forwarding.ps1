# Can other devices connect to n8n in WSL2? Starts a small web server in Linux in place of n8n, and opens it from Windows.
# Prints a line for each address:
#   loopback|ok, loopback|failed|<message>          http://[::1]:<port>, where Windows forwards the port to (with -Loopback)
#   lan|<address>|ok, lan|<address>|failed|<message>   the address of this computer in the network (with -Lan). It is not opened when [::1]
#                                                   has failed, and there is no line for it when this computer is in no network
# When the server does not run, there is only this line:
#   server|<message>
# -ArgumentsFile has the arguments for wsl.exe. The server prints READY or ERROR=<message>. It answers with n8n-installer, and it ends when
# its input is closed. -WslPath is for the tests.
param([string]$ArgumentsFile, [int]$Port, [switch]$Loopback, [switch]$Lan, [int]$TimeoutSec = 15, [string]$WslPath = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

# What went wrong, in one line. PowerShell and .NET wrap the error of Windows in errors of their own.
function Get-Reason($Record) {
    $e = $Record.Exception.GetBaseException()
    $text = ($e.Message -replace '\s+', ' ').Trim()
    if ($text) { $text } else { $e.GetType().Name }
}

# Waits until the server listens. Returns '', or why it does not.
function Wait-Server($Server) {
    $said = $Server.StandardError.ReadToEndAsync()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $printed = @()
    while ($true) {
        $line = $Server.StandardOutput.ReadLineAsync()
        $left = [int]($TimeoutSec * 1000 - $clock.ElapsedMilliseconds)
        if ($left -le 0 -or -not $line.Wait($left)) { return "No response within $TimeoutSec seconds." }
        if ($null -eq $line.Result) { break }
        if ($line.Result -eq 'READY') { return '' }
        if ($line.Result -match '^ERROR=(.+)$') { return $Matches[1] }
        $printed += $line.Result
    }
    # It has ended. What it wrote may still be on its way, so give it a moment.
    [void]$said.Wait(3000)
    if ($said.IsCompleted) { $printed += $said.Result }
    $text = ($printed -join ' ' -replace '\0', '' -replace '\s+', ' ').Trim()
    if ($text) { return $text }
    $Server.WaitForExit()
    return "wsl.exe ended with exit code $($Server.ExitCode)."
}

# Opens an address, every 2 seconds and for $TimeoutSec seconds at most: it takes WSL2 a moment to make a new port accessible from Windows.
# Returns '', or why there is no connection.
function Open-Address([string]$Url) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $request = [Net.WebRequest]::Create($Url)
            $request.Proxy = $null                         # a proxy server does not know the way back to this computer
            $request.KeepAlive = $false
            $request.Timeout = $request.ReadWriteTimeout = [int]($TimeoutSec * 1000 - $clock.ElapsedMilliseconds)
            $response = $request.GetResponse()
            try { $text = (New-Object IO.StreamReader $response.GetResponseStream()).ReadToEnd() } finally { $response.Close() }
            if ($text -eq 'n8n-installer') { return '' }
            $text = ($text -replace '\s+', ' ').Trim()
            if ($text.Length -gt 150) { $text = $text.Substring(0, 150) + '...' }
            $problem = "Unexpected response: $text"        # another program has this address
        }
        catch { $problem = Get-Reason $_ }
        # (A try with hardly any time left would only say that the time was up.)
        if ($clock.Elapsed.TotalSeconds + 4 -gt $TimeoutSec) { return $problem }
        Start-Sleep -Seconds 2
    }
}

# The address that this computer has in its network, or ''. Windows chooses the one that it would use for an address on the internet. Nothing
# is sent there, and nobody has 192.0.2.1: it is reserved for documentation.
function Get-LanAddress {
    $socket = New-Object Net.Sockets.Socket ([Net.Sockets.AddressFamily]::InterNetwork), ([Net.Sockets.SocketType]::Dgram), ([Net.Sockets.ProtocolType]::Udp)
    try {
        $socket.Connect('192.0.2.1', 9)
        if (-not [Net.IPAddress]::IsLoopback($socket.LocalEndPoint.Address)) { return "$($socket.LocalEndPoint.Address)" }
    }
    catch { }
    finally { $socket.Close() }
    return ''
}

if (-not $WslPath) { $WslPath = Join-Path $env:SystemRoot 'System32\wsl.exe' }
try { $server = Start-Reading $WslPath ([IO.File]::ReadAllText($ArgumentsFile)) -KeepInput }
catch { "server|wsl.exe could not be started: $(Get-Reason $_)"; exit 0 }
try {
    $problem = Wait-Server $server
    if ($problem) { "server|$problem"; return }
    if ($Loopback) {
        $problem = Open-Address "http://[::1]:$Port"
        if ($problem) { "loopback|failed|$problem"; return }
        'loopback|ok'
    }
    $address = if ($Lan) { Get-LanAddress } else { '' }
    if (-not $address) { return }
    $url = "http://${address}:$Port"
    $problem = Open-Address $url
    if ($problem) { "lan|$url|failed|$problem" } else { "lan|$url|ok" }
}
finally {
    try { $server.StandardInput.Close() } catch { }
    if (-not $server.WaitForExit($TimeoutSec * 1000)) { try { $server.Kill() } catch { } }
    $server.Dispose()
}
