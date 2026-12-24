# Which container, or which Linux distribution, uses a port of this computer? On Windows, Docker Desktop and WSL2 have one program for all of
# theirs, and that is the only one that Windows knows. This asks Docker or WSL, and changes nothing. The answer is an .ini file:
#   [port]  names = the containers or the distributions, with a ; between them;  problem = why they are not known
param(
    [int]$Port = 0,
    [string]$Of = '',                                                     # docker or wsl
    [string]$Answer = '',
    [int]$TimeoutSec = 15,                                                # for each question
    [string]$DockerPath = 'docker.exe', [string]$WslPath = 'wsl.exe'      # for the tests, which put a stand-in in their place
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

# The lines that a program prints. When it does not work, its own words are the reason.
function Read-Lines([string]$Path, [string]$What, [string]$Arguments) {
    $run = Invoke-Limited $Path $Arguments $TimeoutSec
    if ($run.Problem) { throw "$(($What -split ' ')[0]).exe could not be started: $($run.Problem)" }
    if ($run.TimedOut) { throw "No response within $TimeoutSec seconds." }
    $lines = @(Read-WslBytes $run.Out)
    if ($run.Code -ne 0) {
        $said = (@(Read-WslBytes $run.Err) + $lines) -join ' '
        if (-not $said) { $said = "$What failed with exit code $($run.Code)." }
        throw ($said -replace '^Error response from daemon:\s*', '')
    }
    return $lines
}

# Prints "found" when a program of the distribution has the port. All distributions share one network, so each of them shows the port in /proc/net.
# But only the one that the program runs in has the program itself, and with it the open socket, under /proc. (0A is a port that is listened on.)
$look = 'for f in /proc/net/tcp /proc/net/tcp6; do [ -r $f ] && while read -r n here there state queue timer retry user wait inode rest; do ' +
    'case $here$state in *:PORT0A) case $(ls -l /proc/[0-9]*/fd 2>/dev/null) in *''socket:[''$inode'']''*) echo found;; esac;; esac; done < $f; done; exit 0'

$names = @()
$problem = ''
try {
    if ($Of -eq 'docker') {
        # A container has more names when others are linked to it. Those have a / in them.
        $names = @(Read-Lines $DockerPath 'docker ps' "ps --filter publish=$Port --format {{.Names}}" |
            ForEach-Object { $_ -split ',' } | Where-Object { $_ -notmatch '/' })
        if (-not $names) { $problem = "No container uses port $Port." }
    }
    else {
        $command = $look.Replace('PORT', $Port.ToString('X4'))
        foreach ($name in Read-Lines $WslPath 'wsl --list' '--list --running --quiet') {
            if ($name -match '^(docker-desktop|rancher-desktop)') { continue }
            try { if (@(Read-Lines $WslPath 'wsl --exec' "-d $name -u root --exec sh -c `"$command`"") -contains 'found') { $names += $name } }
            catch { $problem = "${name}: $($_.Exception.Message)" }
        }
        if ($names) { $problem = '' } elseif (-not $problem) { $problem = "No Linux distribution uses port $Port." }
    }
}
catch { $problem = $_.Exception.Message }
Write-Answer $Answer (Format-Section 'port' @('names', ($names -join ';'), 'problem', $problem))
