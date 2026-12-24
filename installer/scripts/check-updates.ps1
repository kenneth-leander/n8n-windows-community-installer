# Finds out whether there is a newer n8n, or a newer version of this installer, and says so. It never installs anything.
#
# In the Start n8n window (wait-n8n.ps1 calls it when n8n is ready):
#   check-updates.ps1 -Dir <install folder>
#   Prints a few lines for people, at most once every 24 hours. Exit code 0 = nothing to say, 2 = something was printed.
#   N8N_CHECK_UPDATES=0 in n8n-env.cmd switches it off, or in .env when n8n runs in Docker.
#
# For the installer:
#   check-updates.ps1 -Installs <file with one install folder per line> -Installer <its version> -Answer <file> [-SizeOf <address>] [-InstalledOnly]
#   When the folder was moved, the ones from before follow it in its line: D:\n8n|C:\n8n. Docker still has these.
#   Writes the answer as an .ini file:
#     [installer]  state = newer, same or error;  newest;  problem;  and with newer the address, sha256 and size of its file. They
#                  are empty when GitHub does not give all of them
#     [1], [2]...  folder;  have = the installed n8n;  node = its Node.js;  newest;  needs;  problem;  state =
#       update    newest can be installed. needs is given when Setup has to bring a newer Node.js with it.
#       newest    the newest one is there
#       ahead     the installed one is higher than the newest stable one
#       none      nothing newer can run in this install
#       other     nothing is offered for this version: an n8n v0, or an n8n v1 when no n8n v2 can run in this install
#       special   this has no plain version number, like a nightly
#       error     it could not be found out, problem says why
#     For an n8n v1 the newest one is the newest n8n v2, because n8n v1 cannot go to n8n v3 directly.
#     An n8n v2 in Docker can go on to n8n v3. For that one newest3 is the newest n8n v3, or problem3 says why it is not known.
#     [n8n]        the newest n8n, also when nothing is installed: npm = the newest n8n v2 for n8n without Docker, docker2 and docker3 = the
#                  newest n8n v2 and n8n v3 for Docker. npm_problem, docker2_problem and docker3_problem say why one is not known
#     [download]   with -SizeOf: size = the size of the file at that address in bytes, or problem says why it is not known. The file is
#                  not downloaded
#   -InstalledOnly asks no website and fills in only have, node and problem.
#
# What is newest comes from the place the installer downloads from: npm for n8n without Docker, Docker Hub for n8n with
# Docker, GitHub for this installer. Nobody is told about a version that their install cannot use, and nobody on n8n v2 is
# told to go to n8n v3.
# Nothing fails quietly: when a check does not work, the reason is printed, or stands in the answer.
param(
    [string]$Dir = '',
    [string]$Installs = '', [string]$Installer = '', [string]$Answer = '', [string]$SizeOf = '', [switch]$InstalledOnly,
    [int]$TimeoutSec = 20, [int]$ProgramSec = 15,
    # For the tests, which put stand-ins in their place.
    [string]$NpmUrl = 'https://registry.npmjs.org', [string]$HubUrl = 'https://hub.docker.com', [string]$GitHubUrl = 'https://api.github.com',
    [string]$DockerPath = 'docker.exe', [string]$WslPath = 'wsl.exe', [string]$Now = '',
    [string]$LxssKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
)
$ErrorActionPreference = 'Stop'

# The line of Node.js that the installer uses. It has to be the same as PrivateNodeLine in installer\code\settings.iss.
$nodeLine = 24

. (Join-Path $PSScriptRoot 'docker-tag.ps1') -HubUrl $HubUrl -TimeoutSec $TimeoutSec

# ---------------------------------------------------------------------------
# Versions
# ---------------------------------------------------------------------------

function Test-PlainVersion([string]$Version) { return $Version -match '^\d+\.\d+\.\d+$' }

# Whether a version of Node.js fits the rule in a package.json, for example ">=20.19 <= 24.x" or ">=22.16 <23 || >=24.5".
# A rule with anything else in it is not guessed at.
function Test-NodeRule([string]$Rule, [string]$Node) {
    $version = [version]$Node
    $problem = "The Node.js version requirement could not be read: $Rule."
    $fits = $false
    foreach ($part in ($Rule -split '\|\|')) {
        $partFits = $true
        foreach ($word in (($part -replace '(<=|>=|<|>|=)\s+', '$1').Trim() -split '\s+')) {
            if ($word -notmatch '^(<=|>=|<|>|=)?v?(\d+|x|\*|$)(?:\.(\d+|x|\*))?(?:\.(\d+|x|\*))?$') { throw $problem }
            $sign = $Matches[1]
            $numbers = @(@($Matches[2], $Matches[3], $Matches[4]) | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
            if ($numbers.Count -eq 0) { continue }                   # "x", "*" and an empty rule fit every version
            # A short number stands for all versions that start with it: from $first up to, but not with, $after.
            $first = [version]('{0}.{1}.{2}' -f ($numbers + @(0, 0))[0..2])
            $last = $numbers.Count - 1
            $numbers[$last]++
            $after = [version]('{0}.{1}.{2}' -f ($numbers + @(0, 0))[0..2])
            switch ("$sign") {
                '>=' { $ok = $version -ge $first }
                '>' { $ok = $version -ge $after }
                '<=' { $ok = $version -lt $after }
                '<' { $ok = $version -lt $first }
                default { $ok = $version -ge $first -and $version -lt $after }
            }
            if (-not $ok) { $partFits = $false }
        }
        if ($partFits) { $fits = $true }
    }
    return $fits
}

# The lowest version of our line of Node.js that the rule asks for: 24.5.0 for ">=24.5.0", 24.5.1 for ">24.5.0".
function Get-NeededNode([string]$Rule) {
    $found = @()
    foreach ($m in [regex]::Matches($Rule, "(?<![\d.])$nodeLine(?:\.(\d+))?(?:\.(\d+))?")) {
        foreach ($more in 0, 1) {
            $v = '{0}.{1}.{2}' -f $nodeLine, [int]$m.Groups[1].Value, ([int]$m.Groups[2].Value + $more)
            if (Test-NodeRule $Rule $v) { $found += [version]$v }
        }
    }
    return "$($found | Sort-Object | Select-Object -First 1)"
}

# ---------------------------------------------------------------------------
# What is installed
# ---------------------------------------------------------------------------

# Runs a program and returns what it printed. When that does not work it stops with the reason, in the program's own words.
# (Not with Start-Process: in Windows PowerShell 5.1 the exit code of a program that Start-Process started comes back empty.)
function Read-Program([string]$Name, [string]$Path, [string]$Arguments) {
    $info = New-Object System.Diagnostics.ProcessStartInfo $Path, $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    try { $p = [System.Diagnostics.Process]::Start($info) }
    catch { throw "$Name could not be started: $(Get-FailureReason $_.Exception)" }
    try {
        $out = New-Object System.IO.MemoryStream
        $err = New-Object System.IO.MemoryStream
        $reading = @($p.StandardOutput.BaseStream.CopyToAsync($out), $p.StandardError.BaseStream.CopyToAsync($err))
        $p.StandardInput.Close()                                     # a program that waits for a key ends instead
        if (-not $p.WaitForExit($ProgramSec * 1000)) {
            try { $p.Kill() } catch { }
            throw "$Name did not respond within $ProgramSec seconds."
        }
        [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$reading, 3000)
        # wsl.exe writes its own messages in UTF-16; everything else is UTF-8.
        $texts = foreach ($bytes in $out.ToArray(), $err.ToArray()) {
            if ($bytes -contains 0) { [Text.Encoding]::Unicode.GetString($bytes) } else { [Text.Encoding]::UTF8.GetString($bytes) }
        }
        if ($p.ExitCode -ne 0) {
            $said = "$($texts[1])".Trim(); if (-not $said) { $said = "$($texts[0])".Trim() }
            if (-not $said) { throw "$Name failed with exit code $($p.ExitCode)." }
            throw "${Name}: $(Get-FailureReason (New-Object Exception $said))"
        }
        return "$($texts[0])"
    }
    finally { $p.Dispose() }
}

function Read-NodeVersion([string]$Printed) {
    if ($Printed.Trim() -match '^v(\d+\.\d+\.\d+)$') { return $Matches[1] }
    return ''
}

function Read-PackageVersion([string]$Path) {
    return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).version
}

# The values in an .ini file that has only one part.
function Read-IniValues([string]$Path) {
    $values = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::Default)) {
        if ($line -match '^\s*(\w+)\s*=(.*)$') { $values[$Matches[1]] = $Matches[2].Trim() }
    }
    return $values
}

# The record that every install keeps about itself: n8n-installer.ini in its folder.
function Read-Record([string]$Folder) {
    $file = Join-Path $Folder 'n8n-installer.ini'
    if (-not (Test-Path -LiteralPath $file)) { throw 'n8n-installer.ini was not found in this folder.' }
    return Read-IniValues $file
}

# A folder or a name in the record. Windows writes the record in the letters of its own language, so other ones stand in it as numbers, like
# %u5F20.
function ConvertFrom-RecordText([string]$Text) {
    return [regex]::Replace($Text, '%u([0-9A-Fa-f]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
}

# A file in a folder that the record names, or '' when it is not there.
function Find-FromRecord([string]$Folder, [string[]]$Names) {
    if (-not $Folder) { return '' }
    $path = ConvertFrom-RecordText $Folder
    foreach ($name in $Names) { $path = [IO.Path]::Combine($path, $name) }
    if ([IO.File]::Exists($path)) { return $path }
    return ''
}

# When the computer goes off while Setup puts a backup back, the next update starts with that data again. So the n8n of that backup is
# the one to update. Returns its version, or '' when nothing like that has happened or when the backup does not say it.
function Read-RestoredVersion([string]$Folder, $Record) {
    if (-not $Record.change_restore -or -not $Record.change_data) { return '' }
    $file = Join-Path (Join-Path (Join-Path $Folder 'backups') $Record.change_data) 'backup.ini'
    if (-not (Test-Path -LiteralPath $file)) { return '' }
    $version = (Read-IniValues $file).version
    if (Test-PlainVersion $version) { return $version }
    return ''
}

# The n8n that an install folder with Docker Compose runs. People can give its container another name in .env, but Docker
# Compose also writes the folder into the container. $Folders is the one of today, and the ones that it was in before.
function Read-ComposeVersion([string[]]$Folders) {
    $dirs = @($Folders | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\', '/') })
    $format = '{\"folder\":{{json (.Label \"com.docker.compose.project.working_dir\")}},' +
        '\"service\":{{json (.Label \"com.docker.compose.service\")}},\"oneoff\":{{json (.Label \"com.docker.compose.oneoff\")}},' +
        '\"version\":{{json (.Label \"org.opencontainers.image.version\")}}}'
    foreach ($line in (Read-Program 'docker' $DockerPath "ps -a --format `"$format`"") -split "`n" | Where-Object { $_.Trim() }) {
        $c = ConvertFrom-Json $line
        # (What "docker compose run" has left behind is not what Start n8n starts.)
        if ($c.service -eq 'n8n' -and $c.oneoff -ne 'True' -and $dirs -contains $c.folder.TrimEnd('\', '/')) { return $c.version }
    }
    throw 'The n8n container was not found.'
}

# The parameter that names the distribution to wsl.exe. It ends a name at the first space, so a distribution with a name that WSL does not
# take today is called by its ID, which is the name of its key in the registry. (WslArg in detect.iss does the same.)
function Get-WslArgument([string]$Distro) {
    if ($Distro -match '^[A-Za-z0-9._-]{1,256}$') { return "-d $Distro" }
    foreach ($key in Get-ChildItem -LiteralPath $LxssKey -ErrorAction SilentlyContinue) {
        if ($key.GetValue('DistributionName') -eq $Distro) { return "--distribution-id $($key.PSChildName)" }
    }
    throw "The Linux distribution `"$Distro`" is not installed in WSL2."
}

# A text as one word for a Linux shell. What Windows or the shell could change stands in it as the bytes of its UTF-8 text:
# '/home/J'$(printf '\303\266')'rg'. (LinuxQ in util.iss does the same.)
function Get-LinuxWord([string]$Text) {
    if ($Text -match '^[A-Za-z0-9._/:-]+$') { return $Text }
    $word = [regex]::Replace($Text, '[^\t\x20!#$&\x28-\x7E]+', { param($m)
            $bytes = [Text.Encoding]::UTF8.GetBytes($m.Value) | ForEach-Object { '\' + [Convert]::ToString($_, 8).PadLeft(3, '0') }
            "'`$(printf '$(-join $bytes)')'" })
    return "'$word'".Replace("''", '')
}

# Looks at one install, a line of -Installs. Returns Folder, Method, Have (its n8n), Node (its Node.js, '' when it could not be read) and Problem.
function Get-Install([string]$Line) {
    $folders = $Line -split '\|'
    $folder = $folders[0]
    $found = [pscustomobject]@{ Folder = $folder; Method = ''; Have = ''; Node = ''; Problem = ''; Failed = $false }
    try {
        $record = Read-Record $folder
        $found.Method = $record.method
        $found.Have = $record.n8n_version
    }
    catch {
        $found.Problem = $_.Exception.Message
        $found.Failed = $true
        return $found
    }
    try {
        $restored = Read-RestoredVersion $folder $record
        if ($found.Method -eq 'folder') {
            $found.Node = Read-NodeVersion (Read-Program 'node.exe' (Join-Path $folder 'node\node.exe') '--version')
            # (The n8n of a backup is in its place before anything else of it is put back.)
            if (-not $restored -and (Test-Path -LiteralPath (Join-Path $folder 'node_modules.old'))) {
                $found.Problem = 'The last update was interrupted. The n8n version was read from n8n-installer.ini.'
                return $found
            }
            $found.Have = Read-PackageVersion (Join-Path $folder 'node_modules\n8n\package.json')
        }
        elseif ($found.Method -eq 'global') {
            # The one on the PATH, when the record does not say which Node.js it is, or when that one is gone.
            $node = Find-FromRecord $record.node_dir 'node.exe'
            if ($node) { $found.Node = Read-NodeVersion (Read-Program 'node.exe' $node '--version') }
            else { $found.Node = Read-NodeVersion (Read-Program 'node' $env:ComSpec '/S /C "node --version"') }
            $package = Find-FromRecord $record.npm_root @('n8n', 'package.json')
            if (-not $package) { $package = Join-Path (Read-Program 'npm' $env:ComSpec '/S /C "npm root -g"').Trim() 'n8n\package.json' }
            $found.Have = Read-PackageVersion $package
        }
        elseif ($found.Method -eq 'wsl') {
            $distro = ConvertFrom-RecordText $record.wsl_distro
            $folders = ConvertFrom-RecordText $record.wsl_binpath
            if (-not $distro -or $folders -notmatch '^/') { throw 'n8n-installer.ini does not specify the Linux distribution.' }
            # The PATH is the one that n8n is started with. Nothing may wait for a key, and / always exists.
            $script = "exec </dev/null; cd /; PATH=$(Get-LinuxWord $folders):/usr/local/bin:/usr/bin:/bin:`$PATH; export PATH; " +
                'echo NODEVER=$(node --version 2>/dev/null); echo N8NVER=$(n8n --version 2>/dev/null)'
            $lines = (Read-Program 'wsl' $WslPath "$(Get-WslArgument $distro) --exec sh -c `"$script`"") -split "`r?`n"
            $found.Node = Read-NodeVersion "$(@($lines -like 'NODEVER=*') -replace '^NODEVER=', '')"
            # The version is the last word, in case n8n has more to say.
            if ("$(@($lines -like 'N8NVER=*'))" -notmatch '[= ](\d+\.\d+\.\d+\S*)\s*$') { throw "n8n could not be run in $distro." }
            $found.Have = $Matches[1]
        }
        elseif ($found.Method -eq 'docker' -and $record.compose_sha256) {
            $have = $restored
            if (-not $have) { $have = Read-ComposeVersion $folders }
            if (-not $have) { throw 'The n8n container does not specify the n8n version.' }
            $found.Have = $have
        }
        elseif ($found.Method -eq 'docker') {
            if ($record.docker_name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { throw 'n8n-installer.ini does not specify the container.' }
            $labels = Read-Program 'docker' $DockerPath "container inspect --format `"{{json .Config.Labels}}`" $($record.docker_name)" | ConvertFrom-Json
            $have = $labels.'org.opencontainers.image.version'
            if (-not $have) { throw "The container $($record.docker_name) does not specify the n8n version." }
            $found.Have = $have
        }
        else {
            throw "n8n-installer.ini contains an unknown install option: $($found.Method)"
        }
    }
    catch {
        $found.Problem = 'The n8n version could not be determined and was read from n8n-installer.ini. Error: ' + (Get-FailureReason $_.Exception)
    }
    return $found
}

# ---------------------------------------------------------------------------
# What is newest
# ---------------------------------------------------------------------------

# The newest n8n on npm: Version, and Rule for its Node.js.
function Get-NpmNewest {
    $latest = Read-Web "$NpmUrl/n8n/latest"
    if (-not (Test-PlainVersion $latest.version)) { throw (([Uri]$NpmUrl).Host + ': The response did not contain a version number.') }
    return [pscustomobject]@{ Version = $latest.version; Rule = "$($latest.engines.node)" }
}

# The newest release of this installer. GitHub leaves out drafts and test versions here. Setup downloads its file only when it can check
# the file, so there is no address without a checksum and a size.
function Get-InstallerNewest {
    $release = Read-Web "$GitHubUrl/repos/kenneth-leander/n8n-windows-community-installer/releases/latest"
    if ($release.tag_name -notmatch '^v(\d+\.\d+\.\d+)$') { throw (([Uri]$GitHubUrl).Host + ': The response did not contain a version number.') }
    $newest = [pscustomobject]@{ Version = $Matches[1]; Address = ''; Sha256 = ''; Size = '' }
    $file = @($release.assets | Where-Object { $_.name -eq 'n8n-Windows-Community-Installer.exe' })[0]
    $address = "$($file.browser_download_url)"
    if ($address.StartsWith('https://github.com/kenneth-leander/n8n-windows-community-installer/releases/download/') -and
        "$($file.digest)" -match '^sha256:([0-9a-f]{64})$' -and $file.size -gt 0) {
        $newest.Address = $address
        $newest.Sha256 = $Matches[1]
        $newest.Size = "$($file.size)"
    }
    return $newest
}

# A test version of the installer, such as 0.3.2-dev, counts as 0.3.2.
function Get-InstallerNumber([string]$Version) { return $Version -replace '-.*$', '' }

# The size of a file on a website in bytes. Only the headers are asked for.
function Get-FileSize {
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try { return [long]"$((Invoke-WebRequest -Uri $SizeOf -Method Head -TimeoutSec $TimeoutSec -UseBasicParsing).Headers['Content-Length'])" }
    catch { throw (([Uri]$SizeOf).Host + ': ' + (Get-FailureReason $_.Exception)) }
}

# The main version whose newest release an n8n gets. n8n v1 goes on to n8n v2.
function Get-UpdateMajor([string]$Version) { return $Version.Split('.')[0] -replace '^1$', '2' }

# Which question an install needs: npm, docker2, docker3, or '' when its n8n cannot be compared.
function Get-Question($Install) {
    if ($Install.Failed -or -not (Test-PlainVersion $Install.Have)) { return '' }
    $major = Get-UpdateMajor $Install.Have
    if ($Install.Method -eq 'docker') { if ($major -in '2', '3') { return "docker$major" } }
    elseif ($major -eq '2') { return 'npm' }
    return ''
}

function Get-Newest([string]$Question) {
    switch ($Question) {
        'npm' { return Get-NpmNewest }
        'docker2' { return [pscustomobject]@{ Version = Get-DockerTag 2 $HubUrl } }
        'docker3' { return [pscustomobject]@{ Version = Get-DockerTag 3 $HubUrl } }
        'installer' { return Get-InstallerNewest }
        'size' { return Get-FileSize }
    }
}

# Does several things at the same time: calls the function once for every item. Returns a table item -> its answer, or
# item -> the exception when it did not work.
function Invoke-ForEach([string]$Function, [string[]]$Items) {
    $settings = @{ TimeoutSec = $TimeoutSec; ProgramSec = $ProgramSec; NpmUrl = $NpmUrl; HubUrl = $HubUrl; GitHubUrl = $GitHubUrl; DockerPath = $DockerPath; WslPath = $WslPath; SizeOf = $SizeOf }
    $work = foreach ($item in $Items) {
        $ps = [PowerShell]::Create()
        [void]$ps.AddScript('param($File, $Settings, $Function, $Item) . $File @Settings; & $Function $Item').AddArgument($PSCommandPath).AddArgument($settings).AddArgument($Function).AddArgument($item)
        [pscustomobject]@{ Item = $item; Shell = $ps; Run = $ps.BeginInvoke() }
    }
    $answers = @{}
    foreach ($w in $work) {
        try { $answers[$w.Item] = @($w.Shell.EndInvoke($w.Run))[0] }
        catch {
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            $answers[$w.Item] = $e
        }
        finally { $w.Shell.Dispose() }
    }
    return $answers
}

# ---------------------------------------------------------------------------
# Comparing
# ---------------------------------------------------------------------------

# Compares one install with what is newest. Returns State, Newest, Needs and Problem (see the top of this file).
function Compare-Install($Install, $Newest) {
    $result = [pscustomobject]@{ State = ''; Newest = ''; Needs = ''; Problem = '' }
    if ($Install.Failed) { $result.State = 'error'; return $result }
    if (-not (Test-PlainVersion $Install.Have)) { $result.State = 'special'; return $result }
    if (-not (Get-Question $Install)) { $result.State = 'other'; return $result }
    if ($Newest -is [Exception]) { $result.State = 'error'; $result.Problem = $Newest.Message; return $result }
    $nothing = if ($Install.Have -like '1.*') { 'other' } else { 'none' }
    # npm offers one newest n8n for everybody. Another main version is not for this install.
    if ($Newest.Version.Split('.')[0] -ne (Get-UpdateMajor $Install.Have)) { $result.State = $nothing; return $result }
    $result.Newest = $Newest.Version
    if ([version]$Install.Have -eq [version]$Newest.Version) { $result.State = 'newest'; return $result }
    if ([version]$Install.Have -gt [version]$Newest.Version) { $result.State = 'ahead'; return $result }
    $result.State = 'update'
    if ($Install.Method -eq 'docker') { return $result }             # the image brings its own Node.js

    try {
        if ($Install.Node -and (Test-NodeRule $Newest.Rule $Install.Node)) { return $result }
        # A later Node.js of our line, whichever number it has.
        $later = Test-NodeRule $Newest.Rule "$nodeLine.$([int]::MaxValue).0"
    }
    catch {
        $result.State = 'error'
        $result.Problem = ([Uri]$NpmUrl).Host + ': ' + $_.Exception.Message
        return $result
    }
    if (-not $later) { $result.State = $nothing; $result.Newest = ''; return $result }
    $result.Needs = Get-NeededNode $Newest.Rule
    return $result
}

# The newest n8n v3 for an n8n v2 in Docker, because only that one can go on to it. Returns Newest and Problem.
function Compare-Upgrade($Install, $Newest) {
    $result = [pscustomobject]@{ Newest = ''; Problem = '' }
    if ((Get-Question $Install) -ne 'docker2' -or $Install.Have -like '1.*') { return $result }
    if ($Newest -is [Exception]) { $result.Problem = $Newest.Message } else { $result.Newest = $Newest.Version }
    return $result
}

# Whether there is a newer installer than this version.
function Compare-Installer([string]$Version, $Newest) {
    $result = [pscustomobject]@{ State = 'same'; Newest = ''; Problem = ''; Address = ''; Sha256 = ''; Size = '' }
    if ($Newest -is [Exception]) { $result.State = 'error'; $result.Problem = $Newest.Message; return $result }
    $result.Newest = $Newest.Version
    if ([version]$Newest.Version -gt [version](Get-InstallerNumber $Version)) {
        $result.State = 'newer'
        foreach ($name in 'Address', 'Sha256', 'Size') { $result.$name = $Newest.$name }
    }
    return $result
}

# ---------------------------------------------------------------------------
# In the Start n8n window
# ---------------------------------------------------------------------------

# Two spaces in front, like the other lines of the start scripts. The first words can be yellow.
function Write-Line([string]$Yellow, [string]$Text) {
    Write-Host '  ' -NoNewline
    if ($Yellow) { Write-Host $Yellow -ForegroundColor Yellow -NoNewline; if ($Text) { Write-Host ' ' -NoNewline } }
    Write-Host $Text
}

function Show-Updates {
    if ("$env:N8N_CHECK_UPDATES".Trim() -eq '0') { return 0 }
    $time = [DateTimeOffset]::UtcNow
    if ($Now) { $time = [DateTimeOffset]::Parse($Now, [Globalization.CultureInfo]::InvariantCulture) }
    $timeFile = Join-Path $Dir 'support\last-update-check.txt'
    if (Test-Path -LiteralPath $timeFile -PathType Leaf) {
        $last = [DateTimeOffset]::MinValue
        $text = "$(Get-Content -LiteralPath $timeFile -Raw)".Trim()
        if ([DateTimeOffset]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$last)) {
            if ($last -le $time -and ($time - $last).TotalHours -lt 24) { return 0 }
        }
    }

    $problems = @()
    $news = @()
    $install = Get-Install $Dir
    if ($install.Failed) { throw $install.Problem }
    $used = Get-InstallerNumber (Read-Record $Dir).installer_version
    if (-not (Test-PlainVersion $used)) { throw 'n8n-installer.ini does not specify the installer version.' }
    $question = Get-Question $install
    $answers = Invoke-ForEach 'Get-Newest' @(@($question, 'installer') | Where-Object { $_ })

    $n8n = Compare-Install $install $answers[$question]
    if ($n8n.State -eq 'update') { $news += "n8n version $($n8n.Newest) (installed version: $($install.Have))" }
    if ($n8n.State -eq 'error') { $problems += $n8n.Problem }
    $own = Compare-Installer $used $answers['installer']
    if ($own.State -eq 'newer') { $news += "n8n Windows Community Installer version $($own.Newest) (current version: $used)" }
    if ($own.State -eq 'error') { $problems += $own.Problem }

    $lines = @()
    if ($problems.Count -gt 0) {
        # Without internet every website gives the same reason. Once is enough then.
        $reasons = @()
        foreach ($p in $problems) {
            $reason = $p -replace '^\S+: ', ''
            if ($reasons -notcontains $reason) { $reasons += $reason; $lines += , @('The update check failed.', "Error: $p") }
        }
    }
    else {
        try { [IO.File]::WriteAllText($timeFile, $time.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture)) }
        catch { $lines += , @('The time of the update check could not be saved.', "Error: $(Get-FailureReason $_.Exception)") }
    }
    if ($news.Count -eq 0 -and $lines.Count -eq 0) { return 0 }

    Write-Host ''
    if ($news.Count -gt 0) {
        foreach ($n in $news) { Write-Line 'Update available:' $n }
        Write-Line '' 'To update, select Update n8n in the Start menu.'
        Write-Line '' 'Workflows, credentials and settings are preserved.'
    }
    foreach ($l in $lines) { Write-Line $l[0] $l[1] }
    if ($lines.Count -gt 0) { Write-Line '' 'n8n is not affected. The next check runs when n8n is started again.' }
    return 2
}

# ---------------------------------------------------------------------------
# For the installer
# ---------------------------------------------------------------------------

function Write-Answer([string[]]$Lines) {
    # Written under another name first, so that a half-written answer is never read. UTF-16 is what Windows reads an .ini
    # file in when it has letters of every language.
    [IO.File]::WriteAllText("$Answer.new", ($Lines -join "`r`n") + "`r`n", [Text.Encoding]::Unicode)
    if (Test-Path -LiteralPath $Answer) { Remove-Item -LiteralPath $Answer }
    [IO.File]::Move("$Answer.new", $Answer)
}

function Format-Section([string]$Name, [object[]]$Pairs) {
    "[$Name]"
    for ($i = 0; $i -lt $Pairs.Count; $i += 2) { "$($Pairs[$i])=" + ("$($Pairs[$i + 1])" -replace '\s+', ' ').Trim() }
}

function Write-Updates {
    $folders = @([IO.File]::ReadAllLines($Installs) | Where-Object { $_.Trim() })
    $installed = @{}
    if ($folders.Count -gt 0) { $installed = Invoke-ForEach 'Get-Install' $folders }
    $answers = @{}
    if (-not $InstalledOnly) {
        $questions = @('installer', 'npm', 'docker2', 'docker3')
        if ($SizeOf) { $questions += 'size' }
        $answers = Invoke-ForEach 'Get-Newest' $questions
    }
    $lines = @()
    if ($InstalledOnly) { $lines += Format-Section 'installer' @('state', '') }
    else {
        $own = Compare-Installer $Installer $answers['installer']
        $lines += Format-Section 'installer' @('state', $own.State, 'newest', $own.Newest, 'problem', $own.Problem,
            'address', $own.Address, 'sha256', $own.Sha256, 'size', $own.Size)
        $found = @()
        foreach ($question in 'npm', 'docker2', 'docker3') {
            $newest = $answers[$question]
            if ($newest -is [Exception]) { $found += @($question, '', "${question}_problem", $newest.Message) }
            else { $found += @($question, $newest.Version, "${question}_problem", '') }
        }
        $lines += Format-Section 'n8n' $found
        $size = $answers['size']
        if ($size -is [Exception]) { $lines += Format-Section 'download' @('size', '', 'problem', $size.Message) }
        elseif ($SizeOf) { $lines += Format-Section 'download' @('size', $size, 'problem', '') }
    }
    for ($i = 0; $i -lt $folders.Count; $i++) {
        $install = $installed[$folders[$i]]
        $n8n = [pscustomobject]@{ State = ''; Newest = ''; Needs = ''; Problem = '' }
        $n8n3 = [pscustomobject]@{ Newest = ''; Problem = '' }
        if (-not $InstalledOnly) {
            $n8n = Compare-Install $install $answers[(Get-Question $install)]
            $n8n3 = Compare-Upgrade $install $answers['docker3']
        }
        $problem = @(@($n8n.Problem, $install.Problem) | Where-Object { $_ }) -join ' '
        $lines += Format-Section "$($i + 1)" @('folder', $install.Folder, 'have', $install.Have, 'node', $install.Node, 'state', $n8n.State,
            'newest', $n8n.Newest, 'needs', $n8n.Needs, 'problem', $problem, 'newest3', $n8n3.Newest, 'problem3', $n8n3.Problem)
    }
    Write-Answer $lines
}

# ---------------------------------------------------------------------------

if ($MyInvocation.InvocationName -eq '.') { return }

if ($Dir) {
    try { exit (Show-Updates) }
    catch {
        Write-Host ''
        Write-Line 'The update check failed.' "Error: $(Get-FailureReason $_.Exception)"
        Write-Line '' 'n8n is not affected. The next check runs when n8n is started again.'
        exit 2
    }
}
try { Write-Updates }
catch {
    # The installer still gets an answer, with the reason in it.
    Write-Answer (Format-Section 'installer' @('state', 'error', 'problem', (Get-FailureReason $_.Exception)))
}
exit 0
