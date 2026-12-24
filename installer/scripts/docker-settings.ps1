# What was this container of n8n made with? For a container that Docker Compose did not make, so that Docker Compose can make
# the same one. It changes nothing of the container. To see what Docker gives every container by itself, it makes an empty one of
# the same image for a moment. The answer is an .ini file:
#   [container]  state = ok or error;  problem = why it cannot be made again;  running = 1 or 0;  paused = 1 when it is paused
#                (it runs then too);  temporary = 1 when Docker
#                deletes it as soon as it stops (docker run --rm);  folder = the one with its compose.yml, when Docker Compose made
#                it;  restart = when Docker starts it again, in the words of "docker run --restart";  image = its image;  version =
#                the n8n in it, or nothing when that cannot be known;  ip and port = where a browser reaches it on this
#                computer, no port when it does not;  timezone = the time zone of schedules;  unverified = its setting for
#                community nodes that n8n has not checked;  codenodes = inside when they have to go on running inside n8n, or
#                runner when a container of their own can do it;  innerfiles = 1 when files for workflows (/home/node/.n8n-files)
#                are only inside the container. With -Files, because Docker needs some seconds to find them
#   [other]      other1, other2...: what a new container does not have, in the words of "docker run". With -Files also all other
#                files that are only inside the container
# With -EnvFile, a .env that the installer has filled in, and -OverrideFile it also writes the settings into that .env, and
# everything else that the container had into compose.override.yml, when there is something. -Data is the place in the container
# where the volume or folder with n8n's data is, and -NoRunner says that compose.yml has no container for Code nodes. -RestartRule
# is when Docker starts the new one again, when the installer has told Docker not to start this one any more. -Copied says that the
# installer copies the folder -Data, with everything in it, into the volume of compose.yml, and -DatabaseFile is n8n's database when
# that comes from another folder:
#   [files]      names = the settings it wrote;  own = what compose.override.yml has besides;  runner = 0 when compose.yml has to
#                be without a container for Code nodes, because they run inside n8n
param(
    [string]$Container = '', [string]$Answer = '', [string]$EnvFile = '', [string]$OverrideFile = '',
    [string]$Data = '/home/node/.n8n', [switch]$Copied, [string]$DatabaseFile = '',
    [switch]$NoRunner, [switch]$Files, [string]$RestartRule = '',
    [string]$DockerPath = 'docker'       # for the tests, which put a stand-in in its place
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'docker-tag.ps1')
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'compose-files.ps1')

# What Docker Compose has with the same values, under another name.
$same = @{
    User = 'user'; Hostname = 'hostname'; Domainname = 'domainname'; WorkingDir = 'working_dir'; Entrypoint = 'entrypoint'
    Cmd = 'command'; StopSignal = 'stop_signal'; Annotations = 'annotations'; CapAdd = 'cap_add'; CapDrop = 'cap_drop'
    CgroupParent = 'cgroup_parent'; CgroupnsMode = 'cgroup'; CpuPeriod = 'cpu_period'; CpuQuota = 'cpu_quota'
    CpuShares = 'cpu_shares'; CpusetCpus = 'cpuset'; DeviceCgroupRules = 'device_cgroup_rules'; Dns = 'dns'; DnsOptions = 'dns_opt'
    DnsSearch = 'dns_search'; ExtraHosts = 'extra_hosts'; GroupAdd = 'group_add'; Init = 'init'; IpcMode = 'ipc'
    Memory = 'mem_limit'; MemoryReservation = 'mem_reservation'; MemorySwap = 'memswap_limit'; MemorySwappiness = 'mem_swappiness'
    OomKillDisable = 'oom_kill_disable'; OomScoreAdj = 'oom_score_adj'; PidMode = 'pid'; PidsLimit = 'pids_limit'
    Privileged = 'privileged'; ReadonlyRootfs = 'read_only'; Runtime = 'runtime'; SecurityOpt = 'security_opt'
    ShmSize = 'shm_size'; StorageOpt = 'storage_opt'; Sysctls = 'sysctls'; UsernsMode = 'userns_mode'; UTSMode = 'uts'
}
# These are read by themselves, or they say nothing about the n8n in the container.
$apart = 'Env', 'Labels', 'Image', 'ExposedPorts', 'Volumes', 'MacAddress', 'AttachStdin', 'AttachStdout', 'AttachStderr', 'Tty',
    'OpenStdin', 'StdinOnce', 'Binds', 'Mounts', 'VolumesFrom', 'PortBindings', 'PublishAllPorts', 'RestartPolicy', 'NetworkMode',
    'AutoRemove', 'ContainerIDFile', 'ConsoleSize', 'MaskedPaths', 'ReadonlyPaths', 'StopTimeout'

# Docker writes nothing as null, "", 0, false, [] or {}.
function Test-Nothing($Value) {
    if ($Value -is [array]) { return -not $Value.Count }
    if ($Value -is [string]) { return $Value -eq '' }
    return "$Value" -eq '' -or $Value -eq 0
}
function Get-Properties($Object) { if ($null -ne $Object) { return $Object.PSObject.Properties } }

# Whether Windows has a folder, so that Docker Compose can use it from here.
function Test-OnWindows([string]$Path) { return $env:OS -ne 'Windows_NT' -or $Path -match '^([a-z]:[\\/]|\\\\)|^/var/run/docker\.sock$' }

# How Docker made a container.
function Get-Container([string]$Name) { return ConvertFrom-Json (Read-Docker "container inspect --format `"{{json .}}`" $Name") }
# The same for an empty container of an image. One that is left of a run that was cut off goes too.
function Get-UsualContainer([string]$Image) {
    $mark = 'n8n-windows-community-installer=compare'
    try { return Get-Container (Read-Docker "create --pull never --label $mark $Image") }
    finally { foreach ($id in @(Read-Docker "ps -a -q --filter label=$mark")) { [void](Read-Docker "rm -v $id") } }
}

# Files that are only inside the container, and a new container does not have. A new folder counts as one, with everything in it.
# What n8n and npm make again by themselves does not count, and neither do the places of mounted folders, the folder that the
# container starts in, and data that is copied into a new volume. The files for workflows are for themselves, because the installer
# copies them.
function Test-Inside([string]$Path, [string]$Folder) { return $Path.StartsWith("$Folder/", [StringComparison]::Ordinal) }
function Get-Above([string]$Path) { while (($i = $Path.LastIndexOf('/')) -gt 0) { $Path = $Path.Substring(0, $i); $Path } }
function Get-InnerFiles {
    $again = '^/$|^/(tmp|run|dev|proc|sys)(/|$)|^/(home/node|root)/\.(cache|npm)(/|$)|/\.\w+_history$'
    $lines = @(Read-Docker "diff $Container" | Where-Object { $_ -match '^[AC] /' })
    $above = New-NameTable; $mounted = New-NameTable; $own = New-NameTable
    foreach ($line in $lines) { foreach ($path in (Get-Above $line.Substring(2))) { $above[$path] = $true } }
    $places = @($made.Mounts | ForEach-Object { $_.Destination })
    if ($Copied) { $places += $Data }
    if ($DatabaseFile) { $places += '', '-wal', '-shm', '-journal' | ForEach-Object { "$DatabaseFile$_" } }
    foreach ($place in $places) { $mounted[$place] = $true; foreach ($path in (Get-Above $place)) { $mounted[$path] = $true } }
    foreach ($path in $made.Config.WorkingDir, '/home/node/.n8n-files') { if (-not $above[$path]) { $mounted[$path] = $true } }
    foreach ($line in $lines) {
        $path = $line.Substring(2)
        if ($Copied -and (Test-Inside $path $Data)) { continue }
        if ($path -notmatch $again -and -not $mounted[$path] -and -not ($line[0] -eq 'C' -and $above[$path])) { $own[$path] = $true }
    }
    return @($own.Keys | Where-Object { -not (Get-Above $_ | Where-Object { $own[$_] }) } | Sort-Object)
}

$lines = @()
$other = @()
try {
    $made = Get-Container $Container
    $folders = Read-OwnFolders $Container
    if ((Invoke-Program $DockerPath "image inspect --format {{.Id}} $($made.Image)").Err -match 'No such image') {
        throw "The image of this container no longer exists in Docker. Run `"docker pull $($made.Config.Image -replace '(:[^:/@]*)?(@.*)?$'):$($made.Config.Labels.'org.opencontainers.image.version')`" to download it"
    }
    $usual = Get-UsualContainer $made.Image
    # n8n's images have their version in this label since 1.50, and before that in a setting. In an image that somebody made from
    # them, both can say something else.
    $version = ''
    if (Test-N8nImage $made.Config.Image) {
        $version = $usual.Config.Labels.'org.opencontainers.image.version'
        if (-not $version) { $version = @($usual.Config.Env | Where-Object { $_ -clike 'N8N_VERSION=*' })[0] -replace '^N8N_VERSION=' }
    }
    else { $other += "custom image $($made.Config.Image)" }
    # (A name without a = is not set in the container.)
    $value = New-NameTable
    foreach ($setting in $made.Config.Env) {
        if ($setting.Contains('=') -and $usual.Config.Env -cnotcontains $setting) { $name, $text = $setting -split '=', 2; $value[$name] = $text }
    }
    # (A name without a folder is a file in the data folder.)
    if ($DatabaseFile) { $value['DB_SQLITE_DATABASE'] = ($DatabaseFile -split '/')[-1] }
    $names = [string[]]@($value.Keys)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    $settings = @($names | ForEach-Object { "$_=$($value[$_])" })

    # Everything that somebody added, as compose.yml has it under the name n8n.
    $own = [ordered]@{}
    foreach ($part in 'Config', 'HostConfig') {
        foreach ($p in ($made.$part.PSObject.Properties | Sort-Object Name)) {
            $name = $p.Name; $v = $p.Value
            if ($apart -ccontains $name -or (Test-Nothing $v) -or
                (ConvertTo-Json $v -Depth 9 -Compress) -ceq (ConvertTo-Json $usual.$part.$name -Depth 9 -Compress)) { continue }
            # What Docker chose itself for this container.
            if (($name -eq 'Hostname' -and $made.Id.StartsWith($v)) -or ($name -eq 'IpcMode' -and $v -in 'private', 'shareable') -or
                ($name -eq 'MemorySwap' -and $v -eq 2 * $made.HostConfig.Memory) -or ($name -in 'PidsLimit', 'MemorySwappiness' -and $v -eq -1)) { continue }
            if ($name -eq 'SecurityOpt') {
                # (Docker keeps the contents of the file, and Docker Compose wants the file.)
                if ($v -like 'seccomp=*{*') { $other += '--security-opt seccomp'; $v = @($v | Where-Object { $_ -notlike 'seccomp=*{*' }) }
                if (-not $v.Count) { continue }
            }
            if ($same[$name]) { $own[$same[$name]] = $v; continue }
            switch ($name) {
                'NanoCpus' { $own.cpus = $v / 1e9 }
                'LogConfig' { $own.logging = [ordered]@{ driver = $v.Type; options = $v.Config } }
                'Tmpfs' { $own.tmpfs = @(Get-Properties $v | ForEach-Object { "$($_.Name):$($_.Value)".TrimEnd(':') }) }
                'Devices' { $own.devices = @($v | ForEach-Object { "$($_.PathOnHost):$($_.PathInContainer):$($_.CgroupPermissions)" }) }
                'Ulimits' { $own.ulimits = [ordered]@{}; foreach ($u in $v) { $own.ulimits[$u.Name] = [ordered]@{ soft = $u.Soft; hard = $u.Hard } } }
                'DeviceRequests' {
                    $own.deploy = @{ resources = @{ reservations = @{ devices = @(foreach ($d in $v) {
                        $device = [ordered]@{ capabilities = @($d.Capabilities | ForEach-Object { $_ }) }
                        if ($d.Driver) { $device.driver = $d.Driver }
                        if ($d.DeviceIDs) { $device.device_ids = $d.DeviceIDs } else { $device.count = $(if ($d.Count -eq -1) { 'all' } else { $d.Count }) }
                        if (@(Get-Properties $d.Options).Count) { $device.options = $d.Options }
                        $device
                    }) } } }
                }
                'Links' { $other += $v | ForEach-Object { '--link ' + ($_ -split ':')[0].TrimStart('/') } }
                'Healthcheck' {
                    if ($v.Test[0] -eq 'NONE') { $own.healthcheck = @{ disable = $true }; break }
                    $own.healthcheck = [ordered]@{ test = $v.Test }
                    if ($v.Retries) { $own.healthcheck.retries = $v.Retries }
                    $times = [ordered]@{ Interval = 'interval'; Timeout = 'timeout'; StartPeriod = 'start_period'; StartInterval = 'start_interval' }
                    foreach ($t in $times.Keys) { if ($v.$t) { $own.healthcheck[$times[$t]] = "$($v.$t)ns" } }
                }
                default { $other += "$name " + (ConvertTo-Json $v -Depth 9 -Compress).Trim('"') }
            }
        }
    }
    # n8n needs up to 32 seconds to stop, and compose.yml gives it 40.
    if ($made.Config.StopTimeout -gt 40) { $own.stop_grace_period = "$($made.Config.StopTimeout)s" }
    if (-not $made.HostConfig.Privileged -and $usual.HostConfig.MaskedPaths -and -not $made.HostConfig.MaskedPaths) {
        $own.security_opt = @($own.security_opt | Where-Object { $_ }) + 'systempaths=unconfined'
    }
    $labels = @(Get-Properties $made.Config.Labels | Where-Object { $_.Name -notmatch '^com\.docker\.|^desktop\.docker\.io/' -and $usual.Config.Labels.($_.Name) -cne $_.Value })
    if ($labels.Count) { $own.labels = @($labels | ForEach-Object { "$($_.Name)=$($_.Value)" }) }

    # The address in the browser: of several, one that this computer reaches as localhost. Start n8n opens that one, so when there
    # is none, it is added.
    $inside = if ($value['N8N_PORT']) { $value['N8N_PORT'] } else { '5678' }
    $ports = @(foreach ($p in (Get-Properties $made.HostConfig.PortBindings)) {
        foreach ($b in $p.Value) { [pscustomobject]@{ Ip = "$($b.HostIp)"; Port = "$($b.HostPort)"; Inside = $p.Name } }
    })
    $addresses = @($ports | Where-Object { $_.Inside -eq "$inside/tcp" -and $_.Port })
    $web = @($addresses | Where-Object { $_.Ip -in '', '0.0.0.0', '127.0.0.1' })[0]
    if ($web) { $ip = $web.Ip; $port = $web.Port } elseif ($addresses) { $ip = '127.0.0.1'; $port = $addresses[0].Port } else { $ip = ''; $port = '' }
    $network = $made.HostConfig.NetworkMode
    if ($network -eq 'host') { $port = $inside }
    if ($network -match '^(host|none|container:.{0,12})') { $other += "--network $($Matches[1])" }
    # All the others.
    $list = @($ports | Where-Object { $_ -ne $web } | ForEach-Object {
        $at = if ($_.Ip.Contains(':')) { "[$($_.Ip)]:" } elseif ($_.Ip) { "$($_.Ip):" } else { '' }
        if ($at -or $_.Port) { "$at$($_.Port):$($_.Inside)" } else { $_.Inside }
    })
    $exposed = @(Get-Properties $made.Config.ExposedPorts | ForEach-Object { $_.Name } | Where-Object { $ports.Inside -cnotcontains $_ -and -not $usual.Config.ExposedPorts.$_ })
    if ($made.HostConfig.PublishAllPorts) { $list += $exposed } elseif ($exposed.Count) { $own.expose = $exposed }
    if ($list.Count) { $own.ports = $list }

    # The networks. compose.yml has one of its own, where the two containers reach each other.
    $top = [ordered]@{}
    $networks = [ordered]@{}
    foreach ($p in (Get-Properties $made.NetworkSettings.Networks)) {
        if ($p.Name -in 'bridge', 'host', 'none') { continue }
        $networks[$p.Name] = [ordered]@{}
        $aliases = @($p.Value.Aliases | Where-Object { $_ -and -not $made.Id.StartsWith($_) })
        if ($aliases.Count) { $networks[$p.Name].aliases = $aliases }
        if ($p.Value.IPAMConfig.IPv4Address) { $networks[$p.Name].ipv4_address = $p.Value.IPAMConfig.IPv4Address }
        if ($p.Value.IPAMConfig.IPv6Address) { $networks[$p.Name].ipv6_address = $p.Value.IPAMConfig.IPv6Address }
    }
    if ($networks.Count) {
        # Each one gets a place of its own in the order. When two have the same, Docker Compose 2.24.6 leaves out one of the networks
        # now and then, and says nothing (corrected in 2.24.7).
        $place = $networks.Count + 1
        $own.networks = [ordered]@{ default = @{ priority = $place } }
        $top.networks = [ordered]@{}
        foreach ($name in $networks.Keys) {
            $place -= 1
            $networks[$name].priority = $place
            $own.networks[$name] = $networks[$name]
            $top.networks[$name] = @{ external = $true }
        }
    }

    # The folders and volumes. compose.yml has the volume with the data at its usual place, and the folder "n8n files".
    $volumes = New-Object Collections.Specialized.OrderedDictionary ([StringComparer]::Ordinal)
    $dataVolume = @($made.Mounts | Where-Object { -not $Copied -and $_.Destination -ceq $Data -and $_.Type -eq 'volume' })[0].Name
    $usualPlace = $Data -ceq '/home/node/.n8n'
    # Docker deletes the volumes without a name together with a container that was made with --rm.
    $deleted = @($made.Mounts | Where-Object {
        $made.HostConfig.AutoRemove -and $made.State.Running -and $_.Type -eq 'volume' -and $_.Name -cmatch '^[0-9a-f]{64}$' })
    $mounts = @(foreach ($m in $made.Mounts) {
        if ($usualPlace -and $m.Type -eq 'volume' -and $m.Destination -ceq $Data -and $m.RW) { continue }
        if ($Copied -and $m.Destination -ceq $Data) { continue }
        if ($deleted -contains $m) {
            if (-not $Copied -or -not (Test-Inside $m.Destination $Data)) { $other += "anonymous volume $($m.Destination)" }
            continue
        }
        if ($m.Type -notin 'volume', 'bind', 'tmpfs') { $other += "--mount type=$($m.Type),target=$($m.Destination)"; continue }
        $asked = $made.HostConfig.Mounts | Where-Object { $_.Target -ceq $m.Destination } | Select-Object -First 1
        $entry = [ordered]@{ type = $m.Type; target = $m.Destination }
        if (-not $m.RW) { $entry.read_only = $true }
        switch ($m.Type) {
            'volume' {
                if ($m.Name -ceq $dataVolume) { $entry.source = 'n8n_data' }
                else {
                    $entry.source = if ($m.Name -ceq 'n8n_data') { 'n8n_data_2' } else { $m.Name }
                    $volumes[$entry.source] = [ordered]@{ external = $true; name = $m.Name }
                }
                if ($asked.VolumeOptions.Subpath) { $entry.volume = @{ subpath = $asked.VolumeOptions.Subpath } }
            }
            'bind' {
                $entry.source = $folders[$m.Destination]
                $entry.bind = [ordered]@{ create_host_path = $true }
                if ($m.Propagation -and $m.Propagation -ne 'rprivate') { $entry.bind.propagation = $m.Propagation }
            }
            'tmpfs' {
                $entry.tmpfs = [ordered]@{}
                if ($asked.TmpfsOptions.SizeBytes) { $entry.tmpfs.size = $asked.TmpfsOptions.SizeBytes }
                if ($asked.TmpfsOptions.Mode) { $entry.tmpfs.mode = $asked.TmpfsOptions.Mode }
            }
        }
        if ($m.Type -eq 'bind' -and -not (Test-OnWindows $entry.source)) {
            if ($m.Destination -ceq $Data) { throw "The data folder $($entry.source) is in the Linux file system and cannot be used by Setup." }
            $other += "folder $($entry.source)"
            continue
        }
        $entry
    })
    if ($Copied -and -not $usualPlace) { $mounts = @([ordered]@{ type = 'volume'; target = $Data; source = 'n8n_data' }) + $mounts }
    if ($volumes.Count) { $top.volumes = $volumes }
    if (-not $usualPlace -and $made.Mounts.Destination -cnotcontains '/home/node/.n8n-files') {
        $mounts += [ordered]@{ type = 'bind'; target = '/home/node/.n8n-files'; source = './local-files' }
    }
    if ($mounts.Count) { $own.volumes = $mounts }

    $inner = @(if ($Files) { Get-InnerFiles })
    $forWorkflows = @($inner | Where-Object { $_ -match '^/home/node/\.n8n-files(/|$)' })
    $inner = @($inner | Where-Object { $forWorkflows -cnotcontains $_ })
    if ($inner.Count) {
        $more = if ($inner.Count -gt 3) { " and $($inner.Count - 3) more" } else { '' }
        $other += "files in the container ($(($inner | Select-Object -First 3) -join ', ')$more)"
    }

    $restart = $made.HostConfig.RestartPolicy.Name
    if ($made.HostConfig.RestartPolicy.MaximumRetryCount) { $restart += ":$($made.HostConfig.RestartPolicy.MaximumRetryCount)" }
    $lines += Format-Section 'container' @('state', 'ok', 'problem', '', 'running', [int]$made.State.Running, 'paused', [int][bool]$made.State.Paused,
        'temporary', [int]$made.HostConfig.AutoRemove, 'folder', $made.Config.Labels.'com.docker.compose.project.working_dir',
        'restart', $restart, 'image', $made.Image, 'version', $version, 'ip', $ip, 'port', $port,
        'timezone', $(if ($value['GENERIC_TIMEZONE']) { $value['GENERIC_TIMEZONE'] } else { 'America/New_York' }),
        'unverified', $value['N8N_UNVERIFIED_PACKAGES_ENABLED'], 'codenodes', $(if (Test-CodeInside $settings) { 'inside' } else { 'runner' }),
        'innerfiles', [int][bool]$forWorkflows.Count)
    $lines += '[other]'
    $lines += for ($i = 0; $i -lt $other.Count; $i++) { "other$($i + 1)=$($other[$i])" }

    if ($EnvFile) {
        if ($RestartRule) { $restart = $RestartRule }
        $lines += Write-ComposeFiles $EnvFile $OverrideFile $settings $own $restart $top (-not $usualPlace) (-not $NoRunner)
    }
}
catch { $lines = Format-Section 'container' @('state', 'error', 'problem', (Get-FailureReason $_.Exception)) }
Write-Answer $Answer $lines
exit 0
