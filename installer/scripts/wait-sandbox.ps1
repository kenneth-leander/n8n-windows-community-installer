# Waits until the sandbox for the n8n Assistant can run code, and says why when it cannot. n8n itself runs already.
#   wait-sandbox.ps1 -Compose <install folder>  [-TimeoutSec 240] [-Answer <file>]
# The first time, the sandbox downloads one more image into its own container, about 355 MB. This shows how far that is.
# Exit code 0 = it is ready, 1 = gave up, because nothing has changed for that many seconds, 3 = it cannot start.
#
# -Answer is for the installer. Then this prints "2 of 355 MB" for its window, and nothing for people. The answer is an .ini file:
#   [sandbox]  state = ready, late or failed;  reason = why it does not run, in the words of the part that does not
param(
    [string]$Compose = '', [int]$TimeoutSec = 240, [string]$Answer = '',
    # For the tests, which put stand-ins in their place.
    [string]$HubUrl = 'https://hub.docker.com', [string]$DockerPath = 'docker'
)
$ErrorActionPreference = 'Stop'
$clock = [System.Diagnostics.Stopwatch]::StartNew()
$patience = $TimeoutSec                                   # (docker-tag.ps1 has a time limit of its own under that name.)
. (Join-Path $PSScriptRoot 'docker-tag.ps1') -HubUrl $HubUrl
. (Join-Path $PSScriptRoot 'common.ps1')

$showing = $false                                         # the last line in the window is about the amount

function Exit-With([int]$Code, [string]$State, [string]$Reason = '', $Container = $null) {
    if ($showing) { Write-Host '' }
    if ($Answer) { Write-Answer $Answer (Format-Section 'sandbox' @('state', $State, 'reason', $Reason)) }
    elseif ($Code) {
        Write-Host ''
        Write-Host '  The n8n Assistant sandbox is not running.' -ForegroundColor Yellow -NoNewline
        Write-Host ' n8n is not affected.' -NoNewline
        if ($State -eq 'late') { Write-Host " $Reason" } elseif ($Reason) { Write-Host " Error: $Reason" } else { Write-Host ' No error message is available.' }
        if ($Container) { Write-Host "  Container log: docker logs $($Container.Name)" }
    }
    exit $Code
}

# ---------------------------------------------------------------------------
# Is it ready, and if not, why?
# ---------------------------------------------------------------------------

# Asks it from inside the container of n8n, the way n8n does. Runner: there is one that can run code. Search: the web search answers.
function Read-Sandbox {
    $code = "const ask = (url, headers) => fetch(url, { headers, signal: AbortSignal.timeout(3000) }).then(r => r.text()).then(t => console.log(t.trim()), () => console.log('')); " +
        "ask(process.env.N8N_SANDBOX_SERVICE_URL + '/admin/runners', { 'X-Api-Key': process.env.N8N_SANDBOX_SERVICE_API_KEY })" +
        ".then(() => ask('http://sandbox-searxng:8080/healthz'))"
    $said = (Invoke-Program $DockerPath "exec $($n8n.Id) node -e `"$code`"").Out -split "`r?`n"
    $healthy = @()
    try { $healthy = @((ConvertFrom-Json "$($said[0])").runners | Where-Object { $_.healthy }) } catch { }
    return [pscustomobject]@{ Runner = $healthy.Count -gt 0; Search = -not $search -or "$($said[1])" -eq 'OK' }
}

# The last thing that a part said before it ended. Two of the parts write objects, with the reason in "error".
function Get-LastWords($Container) {
    $lines = @(@(Read-EndedLog $Container).Text | Where-Object { $_ -match '^\S' })
    $errors = @($lines -match '"level":"ERROR"')
    if ($errors.Count) { $lines = $errors }
    $last = "$($lines[-1])"
    try { $said = ConvertFrom-Json $last } catch { return $last }
    return (@($said.msg, $said.error) | Where-Object { $_ }) -join ': '
}

# The runner tries to download its image again and again, a little later each time, and counts that. As with a container that ends,
# the first two times can be a fault that passes. Returns the reason in the words of the Docker inside it, or ''.
function Get-PullProblem {
    $lines = (Invoke-Program $DockerPath "logs --since $began $($runner.Id)").Out -split "`r?`n"
    $last = "$(@($lines -match 'sandbox image pull failed, retrying')[-1])"
    try { $said = ConvertFrom-Json $last } catch { return '' }
    if ($said.attempt -lt $tries) { return '' }
    return $said.error -replace '^docker pull \S+: ', '' -replace '^Error response from daemon: ', '' -replace ': exit status \d+$', ''
}

# ---------------------------------------------------------------------------
# How far the download of its image is
# ---------------------------------------------------------------------------

# How many bytes the Docker inside the runner has downloaded, with what is there from before.
function Get-Downloaded {
    $r = Invoke-Program $DockerPath "exec $($runner.Id) du -sk /var/lib/docker/containerd/daemon/io.containerd.content.v1.content"
    if ($r.Out -match '^(\d+)\s') { return [long]$Matches[1] * 1024 }
    return 0
}

# How big that image is, for this processor. ghcr.io, where the runner gets it, does not say it. Docker Hub has the same one.
function Get-FullSize {
    $name = @(Read-Docker "inspect --format `"{{range .Config.Env}}{{println .}}{{end}}`" $($runner.Id)") -match '^SANDBOX_RUNNER_DOCKER_SANDBOX_IMAGE='
    if ("$name" -notmatch '=ghcr\.io/n8n-io/([^:/]+):([^:/]+)$') { return 0 }
    $image, $tag = $Matches[1], $Matches[2]
    $sum = 0
    foreach ($layer in Get-Layers "n8nio/$image" $tag "$(Read-Docker 'version --format {{.Server.Arch}}')" $HubUrl) { $sum += $layer.size }
    return $sum
}

function Show-Amount([long]$Got, [long]$Full) {
    # Docker counts 1000 * 1000 bytes as one MB.
    $text = "$([math]::Floor([math]::Min($Got, $Full) / 1000000)) of $([math]::Floor($Full / 1000000)) MB"
    if ($Answer) { Write-Host $text; return }
    Write-Host "`r  Downloading the n8n Assistant sandbox: $text" -NoNewline
    $script:showing = $true
}

# ---------------------------------------------------------------------------

try {
    # (What the runner said before this moment is about tries that are over. The clock of Docker can differ from the one of Windows.)
    $began = "$(Read-Docker 'info --format "{{.SystemTime}}"')"
    $first = Get-FirstLook @(Read-Docker "compose --project-directory `"$($Compose.TrimEnd('\', '/'))`" ps -a -q")
    $n8n, $api, $runner, $search = 'n8n', 'sandbox-api', 'sandbox-runner-1', 'sandbox-searxng' | ForEach-Object {
        $service = $_
        , @($first.Values | Where-Object { $_.Service -eq $service })[0]
    }
    if (-not $runner) { throw 'The container of the n8n Assistant sandbox was not found.' }
}
catch { Exit-With 3 'failed' $_.Exception.Message }

$got = -1; $full = 0
$changed = 0                                              # the second in which something changed the last time
while ($true) {
    $now = Read-Sandbox
    if ($now.Runner -and $now.Search) {
        if ($full) { Show-Amount $full $full }
        Exit-With 0 'ready'
    }
    # (When Docker does not answer this time, it is asked again.)
    $parts = @($api, $runner, $search | Where-Object { $_ })
    $failing = $null; $problem = ''
    try {
        $failing = @(Get-ContainerStates $parts.Id | Where-Object { Test-Failing $_ })[0]
        if ($failing) { $problem = Get-LastWords $failing } else { $problem = Get-PullProblem }
    }
    catch { }
    if ($failing) { Exit-With 3 'failed' $problem $failing }
    if ($problem) { Exit-With 3 'failed' $problem $runner }

    $more = Get-Downloaded
    if ($more -gt $got) {
        # It gets more, so that image is not there yet.
        if ($got -ge 0 -and -not $full) {
            $full = -1
            try { $full = Get-FullSize } catch { if ($Answer) { Write-Host "The download size could not be determined. Error: $($_.Exception.Message)" } }
        }
        $got = $more
        $changed = $clock.Elapsed.TotalSeconds
    }
    if ($clock.Elapsed.TotalSeconds - $changed -ge $patience) {
        if ($now.Runner) { Exit-With 1 'late' "The web search service has not responded for $(Format-Seconds $patience)." $search }
        Exit-With 1 'late' "The sandbox has not responded for $(Format-Seconds $patience)." $runner
    }
    # (The installer hears that everything is there too. Then its bar does not stand still while the image is extracted.)
    if ($full -gt $got -or ($Answer -and $full -gt 0)) { Show-Amount $got $full }
    Start-Sleep -Seconds 2
}
