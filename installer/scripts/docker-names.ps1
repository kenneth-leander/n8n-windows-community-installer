# Which names are free in Docker for the container of n8n, for its volume and for its Compose project, and whose are the ones
# that are taken? It only asks and changes nothing. The answer is an .ini file:
#   [names]      state = ok or error;  problem = why Docker could not say it
#   [container]  state = free, ours (Docker Compose made it from this install folder), n8n (an n8n that this installer did not
#                make) or other (another program, or another n8n of this installer);  image = what it runs, when it is not
#                known already;  next = the next free name
#   [volume]     state = none, empty, data (it has data, and no container uses it) or used;  by = the containers that use it;
#                next = the next free name;  size = how many bytes are in it, about, when no container uses it
#   [project]    name = a name that no other folder has. Two folders with one name would replace each other's containers.
# -Dir is the install folder. When it was moved, the ones from before follow it: D:\n8n|C:\n8n
param(
    [string]$Container = '', [string]$Volume = '', [string]$Dir = '', [string]$Answer = '',
    [string]$Project = '',               # the name to begin with; without it, the one of the container
    [string]$Installs = '',              # the other n8n of this installer: container=volume;container=volume
    [string]$DockerPath = 'docker'       # for the tests, which put a stand-in in its place
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'docker-tag.ps1')
. (Join-Path $PSScriptRoot 'common.ps1')
$dirs = @($Dir -split '\|' | ForEach-Object { $_.TrimEnd('\', '/') })

# Every container that Docker knows, running or not. (One question for all of them: a container that ends a moment later cannot
# get in the way.)
function Get-Containers {
    $format = '{\"names\":{{json .Names}},\"mounts\":{{json .Mounts}},' +
        '\"project\":{{json (.Label \"com.docker.compose.project\")}},' +
        '\"folder\":{{json (.Label \"com.docker.compose.project.working_dir\")}}}'
    foreach ($line in Read-Docker "ps -a --no-trunc --format `"$format`"") {
        $c = ConvertFrom-Json $line
        [pscustomobject]@{
            Name = [string](@($c.names -split ',' | Where-Object { $_ -notmatch '/' })[0]); Installed = $false
            Volumes = $c.mounts -split ','; Project = $c.project
            Here = $dirs -contains $c.folder.TrimEnd('\', '/')
        }
    }
}

# The other n8n of this installer. Their names are taken also when somebody has deleted a container or a volume.
function Get-Installs {
    foreach ($pair in $Installs -split ';' | Where-Object { $_ }) {
        $name, $data = $pair -split '=', 2
        [pscustomobject]@{ Name = $name; Installed = $true; Volumes = @($data | Where-Object { $_ }); Project = ''; Here = $false }
    }
}

# The next name after this one that is not taken: n8n-2 after n8n, and n8n-4 after n8n-3.
function Get-NextName([string]$Name, [string]$Between, [string[]]$Taken) {
    $number = 1
    if ($Name -match "^(.+)$Between(\d{1,2})$") { $Name = $Matches[1]; $number = [int]$Matches[2] }
    do { $number++ } while ($Taken -contains "$Name$Between$number")
    return "$Name$Between$number"
}

# Docker says a size like "1.234GB". One kB is 1000 bytes there.
function Get-Bytes([string]$Size) {
    if ($Size -notmatch '^([\d.]+)\s*([kMGT]?)B$') { return '' }
    $number = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    return [long]($number * [Math]::Pow(1000, ' kMGT'.IndexOf("$($Matches[2]) "[0])))
}

$lines = @()
try {
    $containers = @(Get-Installs) + @(Get-Containers)
    $others = @($containers | Where-Object { -not $_.Here })

    $state = 'free'; $image = ''; $next = ''
    $found = @($containers | Where-Object { $_.Name -ceq $Container })
    if ($found.Count) {
        # (docker ps would show a number in place of the name when a newer image has got that name.)
        if (-not $found[0].Installed) { $image = [string](Read-Docker "container inspect --format {{.Config.Image}} $Container") }
        if ($found[0].Here) { $state = 'ours' }
        else {
            $state = if (Test-N8nImage $image) { 'n8n' } else { 'other' }
            $next = Get-NextName $Container '-' $containers.Name
        }
    }
    $lines += Format-Section 'container' @('state', $state, 'image', $image, 'next', $next)

    $state = 'none'; $next = ''; $size = ''
    $volumes = @(Read-Docker 'volume ls -q')
    $users = @($others | Where-Object { $_.Volumes -ccontains $Volume } | ForEach-Object { $_.Name } | Sort-Object -Unique)
    if ($users.Count) { $state = 'used' }
    elseif ($volumes -ccontains $Volume) {
        # Docker says how much is in a volume only together with everything else that it keeps.
        $sizes = (Read-Docker 'system df -v --format "{{json .Volumes}}"') -join '' | ConvertFrom-Json
        $size = Get-Bytes ($sizes | Where-Object { $_.Name -ceq $Volume }).Size
        $state = if ("$size" -eq '0') { 'empty' } else { 'data' }
    }
    if ($state -ne 'none') { $next = Get-NextName $Volume '_' ($volumes + @($others.Volumes)) }
    $lines += Format-Section 'volume' @('state', $state, 'by', ($users -join ', '), 'next', $next, 'size', $size)

    # Docker Compose takes small letters, digits, - and _ only.
    $name = if ($Project) { $Project } else { $Container.ToLowerInvariant() -replace '[^a-z0-9_-]', '-' }
    $taken = @($others | Where-Object { $_.Project } | ForEach-Object { $_.Project })
    if ($taken -contains $name) { $name = Get-NextName $name '-' $taken }
    $lines += Format-Section 'project' @('name', $name)
    $lines += Format-Section 'names' @('state', 'ok', 'problem', '')
}
catch { $lines = Format-Section 'names' @('state', 'error', 'problem', (Get-FailureReason $_.Exception)) }
Write-Answer $Answer $lines
exit 0
