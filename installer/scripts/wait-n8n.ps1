# Waits until n8n is ready, then optionally opens it in the default browser and looks for newer versions. When n8n cannot
# start, it says why.
#   wait-n8n.ps1 -Url http://localhost:5678    an n8n that runs on Windows or in Linux
#   wait-n8n.ps1 -Compose <install folder>     an n8n in Docker. Its address and its settings come from its container.
#   wait-n8n.ps1 -ContainerName <name>         one that runs there without Docker Compose, as it was up to version 0.3.1
#   All take  [-TimeoutSec 240] [-Open] [-CheckUpdates <install folder>] [-Answer <file>]
#   -ProcessId <number> -Log <file>            the program that runs n8n, and the file that it writes to. When it ends before
#                                              n8n is ready, n8n cannot start.
# Exit code 0 = n8n is ready, 1 = gave up waiting (or the window that started this script went away),
# 2 = n8n is ready, and there is something to read: a newer version, or why the check for one did not work,
# 3 = n8n cannot start, 4 = n8n is ready, but the container for Code nodes does not start.
#
# -Answer is for the installer. Nothing is printed for people then. The answer is an .ini file:
#   [start]  state = ready, late, failed (3) or runners (4);  seconds = how long it took;  reason = why it does not start, in
#            the words of n8n or of that container;  last = with late, the last line that n8n wrote
#
# The start scripts run this in the background, in the same window that n8n writes to. So it must never be
# started with -WindowStyle Hidden: that hides the shared window, with n8n still running inside it.
param(
    [string]$Url = '',
    [string]$Compose = '',
    [string]$ContainerName = '',
    [int]$ProcessId = 0,
    [string]$Log = '',
    [int]$TimeoutSec = 240,
    [switch]$Open,
    [string]$CheckUpdates = '',
    [string]$Answer = '',
    [string]$DockerPath = 'docker'
)
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'          # no progress bar in the window that n8n writes to
$clock = [System.Diagnostics.Stopwatch]::StartNew()
try { $Host.UI.RawUI.WindowTitle = 'n8n' } catch { }
# (It changes how the window shows letters outside English, so it is not loaded in a window that n8n writes to.)
if ($Compose -or $ContainerName -or $Answer) { . (Join-Path $PSScriptRoot 'common.ps1') }

# Docker takes a container for started when it has run for this many seconds:
# https://docs.docker.com/engine/containers/start-containers-automatically/
$startedSec = 10

# ---------------------------------------------------------------------------
# What is said at the end
# ---------------------------------------------------------------------------

function Exit-With([int]$Code, [string]$State, [string]$Reason = '', [string]$Last = '') {
    if ($Answer) {
        $pairs = 'state', $State, 'seconds', [int]$clock.Elapsed.TotalSeconds, 'reason', $Reason, 'last', $Last
        Write-Answer $Answer (Format-Section 'start' $pairs)
    }
    exit $Code
}

# Says in the window of Start n8n what does not start, and where to look.
function Write-Problem([string]$Problem, [string]$Reason, [string]$Container) {
    if ($Answer) { return }
    Write-Host ''
    Write-Host "  $Problem" -ForegroundColor Yellow -NoNewline
    if ($Reason) { Write-Host " Error: $Reason" } else { Write-Host ' No error message is available.' }
    Write-Host '  If a setting was changed recently, correct it in n8n settings (Start menu), then run Start n8n again.'
    Write-Host "  Container log: docker logs $Container"
}

# Runs check-updates.ps1 for an install folder and returns its exit code: 2 when it printed something. A check that
# cannot even start is not hidden either.
function Invoke-UpdateCheck([string]$Dir) {
    try {
        & (Join-Path $PSScriptRoot 'check-updates.ps1') -Dir $Dir | Out-Host
        return $LASTEXITCODE
    }
    catch {
        Write-Host ''
        Write-Host '  The update check failed.' -ForegroundColor Yellow -NoNewline
        Write-Host " Error: $($_.Exception.Message -replace '\s+', ' ')"
        Write-Host '  n8n is not affected. The next check runs when n8n is started again.'
        return 2
    }
}

# ---------------------------------------------------------------------------
# Why it does not start, from what it wrote
# ---------------------------------------------------------------------------

# A line without its colours. The program for Code nodes also puts the time and the kind of line in front.
function Get-PlainLine([string]$Line) {
    return ($Line -replace '\x1b\[[0-9;]*m', '' -replace '^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d (ERROR|WARN|INFO|DEBUG)\s+', '').TrimEnd()
}

# The last line that is not empty and does not belong to the one before it (those begin with a space).
function Get-LastLine([string[]]$Lines) {
    return [string](@($Lines | ForEach-Object { Get-PlainLine $_ } | Where-Object { $_ -match '^\S' })[-1])
}

# The reason is in the last line that begins with a word ending in "Error:". What n8n writes after that, such as "Last session
# crashed" or "Error: Exiting due to an error.", only says that there was one.
function Get-LogReason([string[]]$Lines) {
    $found = @($Lines | ForEach-Object { Get-PlainLine $_ } |
        Where-Object { $_ -cmatch '^\w*Error(?: \[\w+\])?: (?!Failed to load command|Exiting due to an error\.)\S' })
    if ($found.Count) { return $found[-1] -creplace '^\w*Error(?: \[\w+\])?: ', '' }
    return Get-LastLine $Lines
}

# What n8n has written into its log so far. It may still have the file open.
function Read-Log {
    $text = ''
    try {
        $file = [IO.File]::Open($Log, 'Open', 'Read', 'ReadWrite, Delete')
        try { $text = (New-Object IO.StreamReader $file).ReadToEnd() } finally { $file.Close() }
    }
    catch { }                                             # nothing was written yet
    return $text -split "`n"
}

# ---------------------------------------------------------------------------
# The containers of an install
# ---------------------------------------------------------------------------

# Why a container does not start.
function Get-ContainerReason($Container) { return Get-LogReason @(Read-EndedLog $Container).Text }

# Where n8n answers, and its setting for the check for updates. They come from the container and not from .env, which may have
# been changed since.
function Read-Settings($Container) {
    $format = '{{range $inside, $ports := .HostConfig.PortBindings}}{{range $ports}}port {{$inside}} {{.HostIp}} {{println .HostPort}}{{end}}{{end}}' +
        '{{range .Config.Env}}env {{println .}}{{end}}'
    $ports = @()
    $set = @{ N8N_PORT = '5678'; N8N_ENDPOINT_HEALTH = 'healthz' }
    foreach ($line in Read-Docker "inspect --format `"$format`" $($Container.Id)") {
        if ($line -match '^port (\d+)/tcp (\S*) (\d+)$') { $ports += [pscustomobject]@{ Inside = $Matches[1]; Name = $Matches[2]; Port = $Matches[3] } }
        elseif ($line -cmatch '^env (N8N_[A-Z_]+)=(.+)$') { $set[$Matches[1]] = $Matches[2] }
    }
    $env:N8N_CHECK_UPDATES = $set['N8N_CHECK_UPDATES']
    # (With only the first of these three settings n8n still answers with http, for a proxy that does the https.)
    $scheme = if ($set['N8N_PROTOCOL'] -ceq 'https' -and $set['N8N_SSL_KEY'] -and $set['N8N_SSL_CERT']) { 'https' } else { 'http' }
    $script:health = '/' + $set['N8N_ENDPOINT_HEALTH'].TrimStart('/')
    $script:inside = "${scheme}://localhost:$($set['N8N_PORT'])"
    foreach ($port in $ports | Where-Object { $_.Inside -eq $set['N8N_PORT'] }) {
        $name = $port.Name
        if ($name -match '^(|0\.0\.0\.0|127\.0\.0\.1|::1?)$') { $name = 'localhost' } elseif ($name -match ':') { $name = "[$name]" }
        $script:Url = "${scheme}://${name}:$($port.Port)"
        if ($name -eq 'localhost') { break }
    }
}

# A container for Code nodes that does not start, or nothing. n8n answers without it as usual, so it is looked at by itself,
# until it is certain that it runs.
function Find-FailingRunner {
    while ($true) {
        $runners = @(Get-ContainerStates $ids | Where-Object { $_.Service -eq 'runners' })
        $failing = @($runners | Where-Object { Test-Failing $_ })
        if ($failing.Count) { return $failing[0] }
        # (The clock of Docker can differ from the one of Windows.)
        $now = [DateTimeOffset]::Parse("$(Read-Docker 'info --format "{{.SystemTime}}"')", [Globalization.CultureInfo]::InvariantCulture)
        $limit = $now.UtcDateTime.AddSeconds(-$startedSec).ToString("yyyy-MM-dd'T'HH:mm:ss.fffffff'00Z'", [Globalization.CultureInfo]::InvariantCulture)
        $unsure = @($runners | Where-Object { $_.Status -ne 'running' -or -not (Test-Before $_.Started $limit) })
        if ($unsure.Count -eq 0 -or $clock.Elapsed.TotalSeconds -ge $TimeoutSec) { return }
        Start-Sleep -Seconds 1
    }
}

# ---------------------------------------------------------------------------

$health = '/healthz'                                      # the health page of n8n, and its address inside its container
$inside = ''
$n8n = $null                                              # the container of n8n, when it runs in Docker
if ($Compose -or $ContainerName) {
    try {
        $ids = @($ContainerName)
        if ($Compose) { $ids = @(Read-Docker "compose --project-directory `"$($Compose.TrimEnd('\', '/'))`" ps -a -q") }
        $first = Get-FirstLook $ids
        $n8n = @($first.Values | Where-Object { $ContainerName -or $_.Service -eq 'n8n' })[0]
        if (-not $n8n) { throw 'The n8n container was not found.' }
        Read-Settings $n8n
    }
    catch {
        $problem = $_.Exception.Message -replace '\s+', ' '
        if (-not $Answer) {
            Write-Host "`n  The n8n status could not be determined." -ForegroundColor Yellow -NoNewline
            Write-Host " Error: $problem"
        }
        Exit-With 3 'failed' $problem
    }
    if (-not $Answer -and $Url) {
        Write-Host "  Address: $Url"
        Write-Host '  The web browser opens when n8n is ready.'
    }
}

# What n8n answers when it is asked for a page: 200, 404, 503 and so on, and 0 when it does not answer.
function Get-Status([string]$Page) {
    # A container may have no port on this computer, and a certificate is for the name that n8n has elsewhere. Then n8n is asked
    # from inside its container, with the Node.js that is in there.
    if ($inside -and ($Url -notmatch '^http:')) {
        $code = "const ask = require('$($inside.Split(':')[0])').get('$inside$Page', { rejectUnauthorized: false, timeout: 3000 }, " +
            "r => { console.log(r.statusCode); process.exit() }); " +
            "ask.on('timeout', () => ask.destroy()).on('error', () => process.exit(1))"
        return [int](Invoke-Program $DockerPath "exec $($n8n.Id) node -e `"$code`"").Out
    }
    try { return [int](Invoke-WebRequest -Uri "$($Url.TrimEnd('/'))$Page" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop).StatusCode }
    catch {
        try { return [int]$_.Exception.Response.StatusCode } catch { return 0 }
    }
}

# n8n answers its plain health page as soon as it listens, while it is still setting up its database and its
# web page is not there yet. The readiness page answers 200 only once the page can be opened. An n8n without a
# readiness page (404) is waited for on the plain health page.
$check = "$health/readiness"
function Test-Ready {
    $status = Get-Status $check
    if ($status -eq 404) { $script:check = $health }
    return $status -eq 200
}

# Once the start script that started this one has ended (n8n stopped, or its window was closed), there is
# nothing left to wait for.
$parent = 0
try { $parent = [int](Get-CimInstance Win32_Process -Filter "ProcessId = $PID").ParentProcessId } catch { }

while (-not (Test-Ready)) {
    if ($n8n) {
        # (When Docker does not answer this time, it is asked again.)
        try { $now = @(Get-ContainerStates $n8n.Id)[0] } catch { $now = $null }
        if ($now -and (Test-Failing $now)) {
            $reason = Get-ContainerReason $now
            Write-Problem 'n8n could not be started.' $reason $n8n.Name
            Exit-With 3 'failed' $reason
        }
    }
    if ($ProcessId -and -not (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) {
        Exit-With 3 'failed' (Get-LogReason (Read-Log))
    }
    if (($parent -gt 0) -and -not (Get-Process -Id $parent -ErrorAction SilentlyContinue)) { exit 1 }
    if ($clock.Elapsed.TotalSeconds -ge $TimeoutSec) {
        if ($n8n) {
            if (-not $Answer) {
                Write-Host "`n  n8n did not respond within $(Format-Seconds $TimeoutSec)."
                Write-Host "  Container log: docker logs $($n8n.Name)"
            }
            Exit-With 1 'late' '' (Get-LastLine (Read-ContainerLog $n8n).Text)
        }
        Exit-With 1 'late' '' (Get-LastLine (Read-Log))
    }
    Start-Sleep -Seconds 2
}

if ($Open -and $Url) { Start-Process $Url }
$failing = $null
if ($n8n) {
    try { $failing = Find-FailingRunner } catch { }
    if ($failing) {
        $reason = Get-ContainerReason $failing
        Write-Problem 'n8n is running, but the task runner container could not be started. Code nodes are not available.' $reason $failing.Name
    }
}
$code = 0
if ($CheckUpdates) { $code = Invoke-UpdateCheck $CheckUpdates }
if ($failing) { Exit-With 4 'runners' $reason }
Exit-With $code 'ready'
