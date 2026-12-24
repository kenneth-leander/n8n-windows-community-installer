# Where does an n8n in Docker keep its data? It only asks and changes nothing. One of these says which n8n it is:
#   -Dir        the folder of an install with Docker Compose. The answer is what Docker Compose makes of its files, so it is what
#               the next start opens. With -File, that compose.yml counts in the place of the one in the folder. Then -Additions
#               is the folder with the compose.override.yml that counts, and -EnvFile is the .env, when they are not in -Dir either
#   -Container  a container that Docker Compose did not make. With -Volume, that volume counts when the container is gone
#   -Volume     a volume, for an n8n that is not there yet
# The answer is an .ini file:
#   [data]      state = ok or error;  problem = why Docker could not say it;  image = what the container runs, when that image is
#               on this computer;  container = the container of this n8n, or nothing when it has none;  start = the folder that
#               n8n starts in;  user = who n8n runs as;  home = the home folder of that user, or nothing when nobody knows it
#   [env]       the settings of n8n that say where its data is
#   [mount1]    and so on: each folder that comes from outside the container. type = volume or bind (a folder of this computer);
#               source = that volume or folder, as this computer names it;  target = its name in the container;  there = 1 when it exists already;
#               container = the container of this n8n again, when it has the same one;  fixed = readonly or file, when Docker cannot put
#               files into it because it is mounted read-only or is a single file, otherwise nothing
param(
    [string]$Dir = '', [string]$File = '', [string]$Additions = $Dir, [string]$EnvFile = '', [string]$Container = '',
    [string]$Volume = '', [string]$Answer = '',
    [string]$DockerPath = 'docker'       # for the tests, which put a stand-in in its place
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'docker-tag.ps1')
. (Join-Path $PSScriptRoot 'common.ps1')

$wanted = 'HOME', 'N8N_USER_FOLDER', 'DB_TYPE', 'DB_TYPE_FILE', 'DB_SQLITE_DATABASE', 'N8N_CUSTOM_EXTENSIONS', 'N8N_STORAGE_PATH',
    'N8N_BINARY_DATA_STORAGE_PATH'
$settings = @{}
$mounts = @()

function New-Mount([string]$Type, [string]$Source, [string]$Target, [string]$Id = '', [bool]$ReadOnly = $false) {
    return [pscustomobject]@{ Type = $Type; Source = $Source; Target = $Target; Container = $Id; ReadOnly = $ReadOnly }
}

# What a container was made with.
function Get-Container([string]$Name) {
    $format = '{{.Id}}|{{.Image}}|{{.Config.User}}|{{.Config.WorkingDir}}{{println}}{{json .Config.Env}}{{println}}{{json .Mounts}}'
    $about, $lines, $folders = Read-Docker "container inspect --format `"$format`" $Name"
    $id, $image, $user, $start = $about -split '\|'
    $own = Read-OwnFolders $Name
    return [pscustomobject]@{
        Id = $id; Image = $image; User = $user; Start = $start; Env = (ConvertFrom-Json $lines)
        Mounts = @(foreach ($m in (ConvertFrom-Json $folders)) {
            New-Mount $m.Type $(if ($m.Type -eq 'volume') { $m.Name } elseif ($m.Type -eq 'bind') { $own[$m.Destination] } else { $m.Source }) $m.Destination $id (-not $m.RW)
        })
    }
}

# Docker Compose writes a $ as $$.
function Get-Plain([string]$Text) { return $Text.Replace('$$', '$') }

# ConvertFrom-Json does not take two names that differ in their capital letters only, and http_proxy and HTTP_PROXY are often
# set together. So the settings that nobody asks for are taken out before.
$string = '"(?:[^"\\]|\\.)*"'
$pair = "($string)\s*:\s*(?:$string|null)"
function Read-ComposeSetup([string]$Json) {
    return ConvertFrom-Json ([regex]::Replace($Json, "(?<=`"environment`"\s*:\s*\{)(?:\s*$pair\s*,?)+", {
        param($found)
        ([regex]::Matches($found.Value, $pair) | Where-Object { $wanted -ccontains $_.Groups[1].Value.Trim('"') } |
            ForEach-Object { $_.Value }) -join ', '
    }))
}

try {
    $user = ''; $image = ''; $start = ''; $has = $null
    if ($Dir) {
        $folder = $Dir.TrimEnd('\', '/')
        $compose = "compose --project-directory `"$folder`""
        if ($File) {
            if (-not $EnvFile) { $EnvFile = Join-Path $folder '.env' }
            $compose += " --env-file `"$EnvFile`" -f `"$File`""
            $more = 'compose.override.yml', 'compose.override.yaml', 'docker-compose.override.yml', 'docker-compose.override.yaml' |
                ForEach-Object { Join-Path $Additions $_ } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if ($more) { $compose += " -f `"$more`"" }
        }
        $setup = Read-ComposeSetup ((Read-Docker "$compose config --format json") -join "`n")
        $n8n = $setup.services.n8n
        if (-not $n8n) { throw 'The Docker Compose configuration does not define the service n8n.' }
        # (What "docker compose run" has left behind has the same service name, and "docker compose ps -a" lists it too.)
        $labels = "project=$($setup.name)", 'service=n8n', 'oneoff=False' | ForEach-Object { "--filter label=com.docker.compose.$_" }
        $id = @(Read-Docker "ps -a -q $labels")[0]
        if ($id) { $has = Get-Container $id }

        foreach ($name in $wanted) { if ($null -ne $n8n.environment.$name) { $settings[$name] = Get-Plain $n8n.environment.$name } }
        foreach ($m in $n8n.volumes) {
            $source = Get-Plain $m.source
            if ($m.type -eq 'volume' -and $source) { $source = Get-Plain $setup.volumes.($m.source).name }
            $same = $has.Mounts | Where-Object { $_.Target -ceq $m.target }
            # A volume without a name is a new one for each container, but Docker Compose hands it on to the next.
            if (-not $source -and $same) { $source = $same.Source }
            if ("$($same.Type) $($same.Source)" -ne "$($m.type) $source") { $same = $null }
            $mounts += New-Mount $m.type $source (Get-Plain $m.target) $same.Container ([bool]$m.read_only)
        }
        $user = "$($n8n.user)"; $start = Get-Plain $n8n.working_dir
        if ($has) {
            $image = $has.Image
            if (-not $user) { $user = $has.User }
            if (-not $start) { $start = $has.Start }
        }
        else {
            $r = Invoke-Program $DockerPath "image inspect --format {{.Config.User}} $($n8n.image)"
            if ($r.Code -eq 0) {
                $image = $n8n.image
                if (-not $user) { $user = $r.Out.Trim() }
            }
        }
    }
    elseif ($Container -and (-not $Volume -or (Read-Docker "ps -a -q --filter name=^$([regex]::Escape($Container))`$"))) {
        $has = Get-Container $Container
        $user = $has.User; $image = $has.Image; $start = $has.Start; $mounts = $has.Mounts
        foreach ($line in $has.Env) {
            $name, $value = $line -split '=', 2
            if ($wanted -ccontains $name) { $settings[$name] = $value }
        }
    }
    else { $mounts = @(New-Mount 'volume' $Volume '/home/node/.n8n') }

    # The images of n8n have the user node, whose number is 1000.
    $user = ($user -split ':')[0]
    $folder = "$($settings['HOME'])"
    if (-not $folder) { $folder = @{ '' = '/home/node'; 'node' = '/home/node'; '1000' = '/home/node'; 'root' = '/root'; '0' = '/root' }[$user] }
    if (-not $start) { $start = '/home/node' }

    $lines = Format-Section 'data' @('state', 'ok', 'problem', '', 'image', $image, 'container', "$($has.Id)", 'start', $start, 'user', $user, 'home', $folder)
    $lines += '[env]'
    foreach ($name in $wanted) { if ($settings[$name]) { $lines += "$name=" + ($settings[$name] -replace '[\r\n]+', ' ') } }
    $volumes = @(Read-Docker 'volume ls -q')
    $i = 0
    foreach ($m in $mounts) {
        $i++
        if ($m.Container) { $there = 1 }
        elseif ($m.Type -eq 'volume') { $there = [int]($volumes -ccontains $m.Source) }
        else { $there = [int][bool]($m.Source -and (Test-Path -LiteralPath $m.Source)) }
        $fixed = ''
        if ($m.ReadOnly) { $fixed = 'readonly' }
        elseif ($m.Type -eq 'bind' -and $m.Source -and (Test-Path -LiteralPath $m.Source -PathType Leaf)) { $fixed = 'file' }
        $lines += "[mount$i]", "type=$($m.Type)", "source=$($m.Source)", "target=$($m.Target)", "there=$there", "container=$($m.Container)", "fixed=$fixed"
    }
}
catch { $lines = Format-Section 'data' @('state', 'error', 'problem', (Get-FailureReason $_.Exception)) }
Write-Answer $Answer $lines
exit 0
