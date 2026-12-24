# Asks Docker whether it is ready to run n8n. Prints exactly one line:
#   ready|<docker version>|<version of Docker Compose>   Docker is running and set to Linux containers
#   windows|<docker version>    Docker is running but set to Windows containers
#   nocompose|<docker version>  Docker is running, but it has no Docker Compose, which n8n is started with
#   stopped|<Docker's message>  Docker is not running
#   timeout|<what happened>     Docker did not answer in time, or with an error without a message
#   failed|<Docker's message>   Docker gave another error
#   error|<what happened>       there is no message of Docker: Windows could not start docker.exe, or it printed
#                               something that makes no sense
#   missing                     docker.exe is not on the PATH (Setup has put the folder of Docker Desktop on it before)
# Nothing fails quietly: whatever went wrong is in the line, as one line of plain ASCII.
# -DockerPath is for the tests, which point it at a stand-in for docker.exe.
param([int]$TimeoutSec = 15, [string]$DockerPath = '')
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

# One short line of plain ASCII. The end of a long message is kept, as that is where Docker says what is wrong.
function Tidy([string]$Text, [int]$Max = 400) {
    $t = ($Text -replace '\s+', ' ').Trim()
    $t = $t -replace '[^\x20-\x7E]', '?'
    $t = $t -replace '\|', '/'
    if ($t.Length -gt $Max) { $t = '...' + $t.Substring($t.Length - ($Max - 3)) }
    return $t
}

$docker = $DockerPath
if (-not $docker) {
    $found = Get-Command docker.exe -ErrorAction SilentlyContinue
    if ($found) { $docker = $found.Source }
}
if (-not $docker) { 'missing'; exit 0 }

# The first line with something in it.
function Get-FirstLine([byte[]]$Bytes) {
    foreach ($l in ([Text.Encoding]::UTF8.GetString($Bytes) -split "`r?`n")) {
        if ($l.Trim()) { return $l.Trim() }
    }
    return ''
}

# Docker is running. Does it have Docker Compose too? That is a part of its own, which an old Docker does not have.
function Get-ComposeAnswer([string]$Version) {
    $run = Invoke-Limited $docker 'compose version --short' $TimeoutSec
    if ($run.TimedOut) { return "timeout|No response from Docker Compose within $TimeoutSec seconds." }
    $line = Get-FirstLine $run.Out
    if ($run.Code -ne 0 -or -not $line) { return "nocompose|$Version" }
    if ($line -match '^v?(\d+\.[^\s|]+)$') { return "ready|$Version|$($Matches[1])" }
    return 'error|Unexpected output of docker compose version: ' + (Tidy $line 200)
}

$run = Invoke-Limited $docker 'version --format {{.Server.Version}}|{{.Server.Os}}' $TimeoutSec
if ($run.Problem) {
    $answer = 'error|docker.exe could not be started: ' + (Tidy $run.Problem 250)
} elseif ($run.TimedOut) {
    $answer = "timeout|No response within $TimeoutSec seconds."
} else {
    $line = Get-FirstLine $run.Out
    $said = [Text.Encoding]::UTF8.GetString($run.Err).Trim()
    if ($run.Code -eq 0 -and $line -match '^[^|]+\|[a-z]+$') {
        $parts = $line.Split('|')
        if ($parts[1] -eq 'linux') { $answer = Get-ComposeAnswer $parts[0] } else { $answer = "windows|$($parts[0])" }
    } elseif ($said) {
        if ($said -match $notRunning) { $answer = 'stopped|' + (Tidy $said) }
        elseif ($said -match $noMessage) { $answer = 'timeout|' + (Tidy $said) }
        else { $answer = 'failed|' + (Tidy $said) }
    } elseif ($line) {
        $answer = 'error|Unexpected output of docker version: ' + (Tidy $line 200)
    } else {
        $answer = "error|docker version failed with exit code $($run.Code)."
    }
}
$answer
exit 0
