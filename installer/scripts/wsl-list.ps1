# Lists the Linux distributions installed in WSL, one per line as: name|version|state
# (docker-desktop and rancher-desktop are skipped, they are not general-purpose distros).
# Letters outside ASCII, % and | stand in a name as %uXXXX. So does a ! at its beginning.
# The last line is docker|running when the distribution of Docker Desktop is running.
# When it finds none, it prints one line instead, so that the installer can say why:
#   !none|<detail>       there is no Linux distribution. The detail is WSL's message, or the names of the skipped ones
#   !missing|<detail>    WSL is not installed
#   !timeout|<detail>    WSL did not answer in time
#   !failed|<message>    WSL gave another message
#   !error|<detail>      there is no message of WSL: Windows could not start wsl.exe, or it ended without a word
# With -Wait it does not say timeout: it asks WSL again until there is another answer.
# -WslPath is for the tests, which point it at a stand-in for wsl.exe.
param([int]$TimeoutSec = 15, [switch]$Wait, [string]$WslPath = '')
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

# One short line of plain ASCII, with no | in it. The end of a long message is kept.
function Tidy([string]$Text, [int]$Max = 300) {
    $t = ($Text -replace '\s+', ' ').Trim()
    $t = $t -replace '[^\x20-\x7E]', '?'
    $t = $t -replace '\|', '/'
    if ($t.Length -gt $Max) { $t = '...' + $t.Substring($t.Length - ($Max - 3)) }
    return $t
}

# The name of a distribution, whole. An earlier version of WSL has accepted every letter for it. The installer turns the other ones back
# (PathFromRecord in util.iss).
function Get-Name([string]$Name) {
    return [regex]::Replace($Name, '[^\x20-\x7E]|[%|]|^!', { param($m) '%u{0:X4}' -f [int]$m.Value[0] })
}

# Runs wsl.exe with the arguments. Returns Lines (what it printed, then what it wrote to its error output), its exit
# code, and Note: the answer when it could not be run or did not finish, or '' when it ran and finished.
function Invoke-Wsl([string]$WslArguments) {
    $run = Invoke-Limited $wsl $WslArguments $TimeoutSec
    $result = [pscustomobject]@{ Lines = @(); Code = $run.Code; Note = '' }
    if ($run.Problem) {
        $result.Note = '!error|wsl.exe could not be started: ' + (Tidy $run.Problem 200)
    } elseif ($run.TimedOut) {
        $result.Note = "!timeout|No response within $TimeoutSec seconds."
    } else {
        $result.Lines = @(Read-WslBytes $run.Out) + @(Read-WslBytes $run.Err)
    }
    return $result
}

$wsl = $WslPath
if (-not $wsl) {
    $found = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if ($found) { $wsl = $found.Source }
}
if (-not $wsl) { '!missing|wsl.exe was not found.'; exit 0 }

while ($true) {
    $names = Invoke-Wsl '-l -q'
    $table = $names
    if (-not $names.Note) { $table = Invoke-Wsl '-l -v' }
    if (-not $Wait -or $table.Note -notlike '!timeout*') { break }
    Start-Sleep -Seconds 2
}
if ($table.Note) { $table.Note; exit 0 }

# The version and the state of each distribution. A row begins with a name, and that can have spaces in it. So the row belongs to the longest
# name that it begins with. The words for the state are the same in every language.
$known = @{}
foreach ($r in $table.Lines) {
    $r = $r -replace '^\*\s*', ''
    $name = $names.Lines | Where-Object { $r.StartsWith("$_ ", [StringComparison]::Ordinal) } | Sort-Object Length | Select-Object -Last 1
    if ($name -and $r.Substring($name.Length) -match '^\s+(\S.*?)??\s+([12])\s*$') { $known[$name] = @($Matches[2], "$($Matches[1])") }
}

$listed = 0
$own = @()
$docker = $false
if ($names.Code -eq 0) {
    foreach ($d in $names.Lines) {
        $ver, $state = $known[$d]
        if ($d -match '^(docker-desktop|rancher-desktop)') {
            $own += $d
            if ($d -match '^docker' -and $state -eq 'Running') { $docker = $true }
            continue
        }
        # Older Windows has no table with versions (wsl -l -v is not understood); everything there is WSL1.
        if (-not $ver -and $table.Code -ne 0 -and $d -match '^[A-Za-z0-9][A-Za-z0-9._-]*$') { $ver = '1' }
        if ($ver) {
            if (-not $state) { $state = 'Unknown' }
            '{0}|{1}|{2}' -f (Get-Name $d), $ver, (Tidy $state 40)
            $listed++
        }
    }
}

if ($listed -eq 0) {
    # WSL's own code for "no distribution" is the same in every language. Its sentences are in the language of Windows, so in
    # another one a message can end up under failed, with all of its words.
    $said = ($names.Lines + $table.Lines) -join ' '
    if ($names.Lines.Count -gt 0) { $said = $names.Lines -join ' ' }
    if ($own.Count -gt 0 -and $own.Count -eq $names.Lines.Count) {
        '!none|Reserved for Docker Desktop or Rancher Desktop: ' + ($own -join ', ') + '.'
    } elseif ($said -match 'WSL_E_DEFAULT_DISTRO_NOT_FOUND|has no installed distributions') {
        '!none|' + (Tidy $said)
    } elseif ($said -match 'aka\.ms/wslinstall|Windows Subsystem for Linux is not installed') {
        '!missing|' + (Tidy $said)
    } elseif ($said) {
        '!failed|' + (Tidy $said)
    } else {
        "!error|wsl --list failed with exit code $($names.Code)."
    }
}
if ($docker) { 'docker|running' }
exit 0
