# Starts Docker Desktop and waits until Docker is ready. Used by Start n8n, the installer and the uninstaller.
#   docker-start.ps1 [-Answer <file>] [-Restart] [-Linux]
#   -Restart   restarts Docker Desktop, for a Docker that does not respond
#   -Linux     switches Docker Desktop from Windows containers to Linux containers, as soon as it is running
# Exit code 0 = Docker is ready, 1 = it is not.
#
# There is no time limit, like in Docker's own "docker desktop start": before its first start is complete, Docker Desktop waits
# until its license agreement is accepted. This script stops waiting when Docker Desktop is closed.
#
# -Answer is for the installer, which displays the elapsed time itself. Then only the errors of Docker are printed. The answer is an
# .ini file:
#   [start]  state = ready
#                    closed    Docker Desktop was closed before Docker was ready
#                    missing   Docker Desktop or its docker.exe was not found
#                    unknown   this version of Docker Desktop has no command to switch to Linux containers
#                    failed    Docker Desktop could not be started, restarted or switched
#            reason = the error message
# -DockerPath, -Folder (the folder of Docker Desktop) and -TimeoutSec (for one answer of Docker) are for the tests.
param(
    [string]$Answer = '',
    [switch]$Restart,
    [switch]$Linux,
    [string]$DockerPath = 'docker',
    [string]$Folder = '',
    [int]$TimeoutSec = 15
)
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
$clock = [System.Diagnostics.Stopwatch]::StartNew()
. (Join-Path $PSScriptRoot 'common.ps1')

# ---------------------------------------------------------------------------
# What is printed
# ---------------------------------------------------------------------------

$waiting = $false                 # from now on, the elapsed time is shown
$inLine = $false                  # the elapsed time is the last line, and the line has not ended

function Say([string]$Problem, [string]$Text) {
    if ($script:inLine) { Write-Host '' }
    $script:inLine = $false
    if ($Problem) { Write-Host "  $Problem" -ForegroundColor Yellow -NoNewline }
    Write-Host $Text
}

# It is one line that changes.
function Show-Time {
    if (-not $waiting -or $Answer) { return }
    if ($inLine) { Write-Host "`r" -NoNewline }
    Write-Host "  Elapsed time: $(Format-Seconds $clock.Elapsed.TotalSeconds)" -NoNewline
    $script:inLine = $true
}

function Exit-With([string]$State, [string]$Problem = '', [string]$Reason = '') {
    $Reason = ($Reason -replace '\s+', ' ').Trim()
    if ($Answer) { Write-Answer $Answer (Format-Section 'start' @('state', $State, 'reason', $Reason)) }
    elseif ($Problem) {
        if (-not $waiting) { Write-Host '' }
        $more = ''
        if ($State -eq 'closed') { $more = ' Run Start n8n again.' } elseif ($Reason) { $more = " Error: $Reason" }
        Say $Problem $more
    }
    elseif ($waiting) { Say '' '  Docker Desktop is running.' }
    exit $(if ($State -eq 'ready') { 0 } else { 1 })
}

# PowerShell wraps the error of Windows in one of its own.
function Get-Reason($Failure) {
    $e = $Failure.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    return $e.Message
}

# ---------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------

# Runs docker.exe, and displays the elapsed time meanwhile. When it does not end within $Seconds seconds, it is stopped, and there is
# no exit code. 0 is no limit.
function Invoke-Docker([string]$Arguments, [int]$Seconds) {
    $ErrorActionPreference = 'Stop'
    $p = Start-Reading $DockerPath $Arguments
    try {
        $since = [System.Diagnostics.Stopwatch]::StartNew()
        $printed = $p.StandardOutput.ReadToEndAsync()
        $said = $p.StandardError.ReadToEndAsync()
        while (-not $p.WaitForExit(2000)) {
            Show-Time
            if ($Seconds -and $since.Elapsed.TotalSeconds -ge $Seconds) {
                try { $p.Kill() } catch { }
                return [pscustomobject]@{ Code = $null; Out = ''; Err = '' }
            }
        }
        return [pscustomobject]@{ Code = $p.ExitCode; Out = $printed.Result.Trim(); Err = $said.Result.Trim() }
    }
    finally { $p.Dispose() }
}

$lastError = ''                   # the last message of Docker, whatever it is
$displayed = @()                  # the errors that were displayed: each of them once

# (-Any: with -Linux, it can still be using Windows containers.)
function Test-Ready([switch]$Any) {
    $r = Invoke-Docker 'version --format {{.Server.Version}}|{{.Server.Os}}' $TimeoutSec
    if ($r.Code -eq 0 -and $r.Out -match '^[^|]+\|([a-z]+)$') { return ($Any -or -not $Linux -or $Matches[1] -eq 'linux') }
    $script:lastError = $r.Err -replace '\s+', ' ' -replace '^Error response from daemon:\s*', ''
    if ($waiting -and $lastError -and $lastError -notmatch "$notRunning|$noMessage" -and $displayed -notcontains $lastError) {
        $script:displayed += $lastError
        if ($Answer) { Write-Host "Error: $lastError" } else { Say '' "  Error: $lastError" }
    }
    return $false
}

# ---------------------------------------------------------------------------
# Docker Desktop
# ---------------------------------------------------------------------------

# Its installer writes the folder to the registry. After that come the usual folders: for the current user, and for all users.
function Find-Desktop {
    $key = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop'
    $folders = @($Folder)
    if (-not $Folder) {
        $folders = @('HKCU:', 'HKLM:' | ForEach-Object { "$((Get-ItemProperty -LiteralPath "$_\$key").InstallLocation)" })
        $folders += "$env:LOCALAPPDATA\Programs\DockerDesktop", "$env:ProgramFiles\Docker\Docker"
    }
    foreach ($f in $folders) {
        if ($f -and (Test-Path -LiteralPath (Join-Path $f 'Docker Desktop.exe'))) { return $f.TrimEnd('\', '/') }
    }
}

# The running programs of Docker Desktop. The command-line tools in its folder and its Windows service also run without it.
function Get-DesktopPrograms {
    return @(Get-Process | Where-Object {
        $path = "$($_.Path)" -replace '/', '\'
        $path.StartsWith(($desktop -replace '/', '\') + '\', [StringComparison]::OrdinalIgnoreCase) -and
            $path -notmatch '\\resources\\bin\\|\\cli-plugins\\|\\com\.docker\.service[^\\]*$'
    })
}

function Start-Desktop {
    # (In a folder of its own: the folder that a program is started in cannot be deleted while the program is running.)
    try { Start-Process -FilePath (Join-Path $desktop 'Docker Desktop.exe') -WorkingDirectory $desktop -ErrorAction Stop }
    catch { Exit-With 'failed' 'Docker Desktop could not be started.' (Get-Reason $_) }
}

# An older Docker Desktop does not know the command, and one that does not respond may not answer it. Then its programs are ended.
function Restart-Desktop {
    if ((Invoke-Docker 'desktop restart --detach' $TimeoutSec).Code -eq 0) { return }
    while ($running = Get-DesktopPrograms) {
        foreach ($p in $running) {
            try { $p.Kill(); $p.WaitForExit() }
            catch { if (-not $p.HasExited) { Exit-With 'failed' 'Docker Desktop could not be restarted.' (Get-Reason $_) } }
        }
    }
    Start-Desktop
}

# An older Docker Desktop does not know the command. Docker then says so, or prints how "docker desktop" is used.
function Set-LinuxContainers {
    $r = Invoke-Docker 'desktop engine use linux' 0
    $message = @($r.Err, $r.Out | Where-Object { $_ })[0]
    if ("$($r.Out)`n$($r.Err)" -match '(?m)^Usage:|unknown (docker )?command|is not a docker command') { Exit-With 'unknown' '' $message }
    if ($r.Code -ne 0) { Exit-With 'failed' 'Docker Desktop could not be switched to Linux containers.' $message }
}

# Between the end of one of its programs and the start of the next, there can be a moment without any. So it is closed only when
# there is none twice in a row.
function Wait-Docker([switch]$Any) {
    $programs = @()
    $without = 0
    while (-not (Test-Ready -Any:$Any)) {
        $programs = @($programs | Where-Object { -not $_.HasExited })
        if (-not $programs) { $programs = Get-DesktopPrograms }
        if ($programs) { $without = 0 } else { $without++ }
        if ($without -eq 2) { Exit-With 'closed' 'Docker Desktop was closed before it was ready.' "$($displayed | Select-Object -Last 1)" }
        Start-Sleep -Seconds 2
        Show-Time
    }
}

# ---------------------------------------------------------------------------

$desktop = Find-Desktop
if ($Restart -or $Linux) { $waiting = $true }
try { $ready = -not $Restart -and (Test-Ready) } catch { Exit-With 'missing' 'Docker Desktop was not found.' (Get-Reason $_) }
if ($ready) { Exit-With 'ready' }
if (-not $desktop) { Exit-With 'missing' 'Docker Desktop was not found.' $lastError }

if ($Restart) { Restart-Desktop }
elseif (-not $Linux -or -not (Get-DesktopPrograms)) {
    # Docker Desktop has settings as soon as it has been started for the first time.
    $first = -not (Test-Path (Join-Path $env:APPDATA 'Docker\settings-store.json'))
    if (-not $Answer) { Write-Host "`n  Starting Docker Desktop..." }
    $waiting = $true
    if (-not (Get-DesktopPrograms)) { Start-Desktop }
    if (-not $Answer) {
        if ($first) { Write-Host '  Accept the license agreement in the Docker Desktop window to continue.' }
        else { Write-Host '  If Docker Desktop displays a message, respond to it in the Docker Desktop window.' }
    }
}
if ($Linux) {
    Wait-Docker -Any
    if (-not (Test-Ready)) { Set-LinuxContainers }
}
Wait-Docker
Exit-With 'ready'
