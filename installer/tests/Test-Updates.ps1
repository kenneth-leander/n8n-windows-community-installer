# Runs the scripts that look for newer versions against a stand-in for the websites they ask (npm, Docker Hub and GitHub),
# and checks every way these can answer: a newer version, the same, an older one, a refusal, a page that is not an answer,
# and silence. Nothing may fail quietly: a check that did not work says why.
#
# On Windows, run it with Windows PowerShell 5.1, which is what the installer uses on a user's computer:
#   powershell -NoProfile -ExecutionPolicy Bypass -File installer\tests\Test-Updates.ps1
# It also runs with PowerShell 7 on Linux. No real website is asked.
# -Only runs one part, for example -Only docker-tag.
[CmdletBinding()]
param([string]$Only = '')

$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$work = Join-Path ([IO.Path]::GetTempPath()) ('n8n-updates-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$script:problems = @()
$script:checks = 0

# The program that runs the scripts: the one this script runs in.
$shell = (Get-Process -Id $PID).Path

# ---------------------------------------------------------------------------
# The stand-in for the websites
# ---------------------------------------------------------------------------

Add-Type -Path (Join-Path $PSScriptRoot 'WebStandIn.cs')
$web = New-Object WebStandIn
$site = "http://127.0.0.1:$($web.Port)"

# An address where nothing answers: a port that was free a moment ago.
$free = New-Object System.Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$free.Start()
$nobody = "http://127.0.0.1:$($free.LocalEndpoint.Port)"
$free.Stop()

function Add-Json([string]$path, $body) { $web.Add($path, 200, 'application/json', (ConvertTo-Json $body -Depth 6 -Compress), 0) }
function Add-Refusal([string]$path, [int]$code) { $web.Add($path, $code, 'application/json', '{"message":"no"}', 0) }
function Add-LoginPage([string]$path) { $web.Add($path, 200, 'text/html', '<html><title>Welcome to our network</title><body>Sign in</body></html>', 0) }

# ---------------------------------------------------------------------------
# Running a script and looking at what it said
# ---------------------------------------------------------------------------

# Runs one of the scripts in a PowerShell of its own, as the installer does. Whatever it writes to its error output is in
# Lines too, so an unexpected error is seen.
function Invoke-Script([string]$script, [string[]]$arguments) {
    $flags = @('-NoProfile', '-NonInteractive'); if ($onWindows) { $flags += @('-ExecutionPolicy', 'Bypass') }
    $started = Get-Date
    $ErrorActionPreference = 'Continue'
    if (-not [IO.Path]::IsPathRooted($script)) { $script = Join-Path $scripts $script }
    $lines = @(& $shell @flags -File $script @arguments 2>&1 | ForEach-Object { "$_" })
    return [pscustomobject]@{ Lines = $lines; Code = $LASTEXITCODE; Seconds = ((Get-Date) - $started).TotalSeconds }
}

function Fail-Check([string]$name, [string]$why) {
    Write-Host "  FAIL  $name`n        $why"
    $script:problems += $name
}

# The whole output has to match the expression, and the exit code has to be the expected one.
function Check([string]$name, $result, [string]$expected, [int]$code = 0) {
    $script:checks++
    $got = ($result.Lines -join "`n")
    if ($result.Code -eq $code -and $got -cmatch "\A(?:$expected)\z") { Write-Host "  ok    $name" }
    else { Fail-Check $name "expected /$expected/ and exit code $code, got exit code $($result.Code): [$got]" }
}

function Check-Same([string]$name, $got, $expected) {
    $script:checks++
    if ("$got" -ceq "$expected") { Write-Host "  ok    $name" }
    else { Fail-Check $name "expected [$expected], got [$got]" }
}

function Start-Part([string]$name) {
    if ($Only -and $Only -ne $name) { return $false }
    Write-Host "=== $name"
    return $true
}

# ---------------------------------------------------------------------------
# Docker Hub, as far as docker-tag.ps1 asks it
# ---------------------------------------------------------------------------

$tags = '/v2/repositories/n8nio/n8n/tags'

# A tag such as "stable" and the digest it stands for.
function Add-Tag([string]$name, [string]$digest) { Add-Json "$tags/$name" @{ name = $name; digest = "sha256:$digest" } }

# The list of names that contain "2." or "3.", in pages. Each page is a list of "name digest".
function Add-TagList([string]$part, [object[]]$pages) {
    for ($i = 0; $i -lt $pages.Count; $i++) {
        $path = "$tags`?page_size=100&name=$part"
        if ($i -gt 0) { $path = "$tags`?name=$part&page=$($i + 1)&page_size=100" }
        $next = $null
        if ($i + 1 -lt $pages.Count) { $next = "$site$tags`?name=$part&page=$($i + 2)&page_size=100" }
        $results = @($pages[$i] | ForEach-Object { $n, $d = $_ -split ' '; @{ name = $n; digest = "sha256:$d" } })
        Add-Json $path @{ count = 0; next = $next; previous = $null; results = $results }
    }
}

function Set-DockerHub([hashtable]$digests, [object[]]$pages2, [object[]]$pages3) {
    $web.Clear()
    foreach ($name in $digests.Keys) { Add-Tag $name $digests[$name] }
    if ($pages2) { Add-TagList '2.' $pages2 }
    if ($pages3) { Add-TagList '3.' $pages3 }
}

# As it was on 22 December 2026: n8n v3 is the stable one, its newest number is a beta, and "2" is the newest n8n v2.
function Set-DockerHubNormal {
    Set-DockerHub @{ '2' = 'aa'; 'stable' = 'bb' } @(, @('2.50.17-amd64 aa', '2.50.17 aa', '2.50.16 cc', '2.46.6 dd')) `
        @(, @('3.7.4 ee', '3.7.4-exp.0 bb', '3.6.8 bb', '3.6.7 ff'))
}

if (Start-Part 'docker-tag') {
    $noNumber = 'error=127\.0\.0\.1: The response did not contain a version number\.'

    Set-DockerHubNormal
    Check 'the number behind the tag 2' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'v2=2\.50\.17'
    Check 'n8n v3 is the stable one, not the highest number' (Invoke-Script 'docker-tag.ps1' @('-Major', '3', '-HubUrl', $site)) 'v3=3\.6\.8'
    Check 'both' (Invoke-Script 'docker-tag.ps1' @('-HubUrl', $site)) 'v2=2\.50\.17\nv3=3\.6\.8'

    Set-DockerHub @{ '2' = 'aa'; 'stable' = 'bb' } @(@('2.51.0 cc', '3.2.1 xx'), @('2.50.18 dd'), @('2.50.17 aa')) $null
    Check 'the number is on the third page' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'v2=2\.50\.17'

    Set-DockerHub @{ 'stable' = 'bb' } @(, @('2.51.0 cc', '2.50.17 bb')) $null
    Check 'no tag 2, and stable is an n8n v2' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'v2=2\.50\.17'

    Set-DockerHub @{ 'stable' = 'bb' } @(@('2.9.0 cc', '2.50.9 dd', '2.50.17-exp.1 ee'), @('2.50.17 ff', '2.46.6 gg')) $null
    Check 'no tag 2, and stable is an n8n v3: the highest n8n v2' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'v2=2\.50\.17'

    Set-DockerHub @{ 'stable' = 'bb'; '3' = 'aa' } $null @(@('3.9.0 cc'), @('3.8.2 aa'))
    Check 'stable is an n8n 4, and there is a tag 3' (Invoke-Script 'docker-tag.ps1' @('-Major', '3', '-HubUrl', $site)) 'v3=3\.8\.2'

    Set-DockerHub @{ 'stable' = 'bb' } $null @(, @('3.7.4 cc'))
    Check 'no number belongs to stable: no guess, so no beta' (Invoke-Script 'docker-tag.ps1' @('-Major', '3', '-HubUrl', $site)) $noNumber

    $web.Clear(); Add-Refusal "$tags/2" 429
    Check 'Docker Hub refuses' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'error=127\.0\.0\.1: [^\n]*429[^\n]*\.'

    Set-DockerHub @{ '2' = 'aa' } $null $null; Add-Refusal "$tags`?page_size=100&name=2." 429
    Check 'Docker Hub refuses the list' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) 'error=127\.0\.0\.1: [^\n]*429[^\n]*\.'

    Check 'nobody answers' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $nobody)) 'error=127\.0\.0\.1: [^\n]+\.'

    $web.Clear(); Add-LoginPage "$tags/2"; Add-LoginPage "$tags`?page_size=100&name=2."
    Check 'a login page instead of an answer' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) $noNumber

    Set-DockerHub @{ '2' = 'aa' } $null $null; Add-LoginPage "$tags`?page_size=100&name=2."
    Check 'a login page instead of the list' (Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site)) $noNumber

    Set-DockerHubNormal; Add-Refusal "$tags/stable" 500
    Check 'one of the two does not work, the other is still there' (Invoke-Script 'docker-tag.ps1' @('-HubUrl', $site)) `
        'v2=2\.50\.17\nerror=127\.0\.0\.1: [^\n]*500[^\n]*\.'

    $web.Clear(); $web.Add("$tags/2", 200, 'application/json', '{}', 30)
    $r = Invoke-Script 'docker-tag.ps1' @('-Major', '2', '-HubUrl', $site, '-TimeoutSec', '2')
    Check 'Docker Hub never answers' $r 'error=127\.0\.0\.1: [^\n]+\.'
    if ($r.Seconds -gt 20) { Fail-Check 'Docker Hub never answers: the time' "it took $([int]$r.Seconds) seconds" }

    # The sandbox for the n8n Assistant has images and numbers of its own. "stable" is its newest one that is finished.
    $boxes = '/v2/repositories/n8nio/n8n-sandbox-service-api/tags'
    $web.Clear()
    Add-Json "$boxes/stable" @{ name = 'stable'; digest = 'sha256:aa' }
    Add-Json "$boxes`?page_size=100" @{ next = $null; results = @(@{ name = '1.20.0-rc.1'; digest = 'sha256:cc' }, @{ name = 'stable'; digest = 'sha256:aa' },
            @{ name = '1.19.0'; digest = 'sha256:aa' }, @{ name = '1.18.1'; digest = 'sha256:bb' }) }
    Check 'the newest sandbox for the n8n Assistant' (Invoke-Script 'docker-tag.ps1' @('-ForSandbox', '-HubUrl', $site)) 'sandbox=1\.19\.0'
    Add-Json "$boxes`?page_size=100" @{ next = $null; results = @(@{ name = '1.20.0'; digest = 'sha256:cc' }, @{ name = 'stable'; digest = 'sha256:aa' }) }
    Check '... no number belongs to stable: no guess' (Invoke-Script 'docker-tag.ps1' @('-ForSandbox', '-HubUrl', $site)) $noNumber
    Add-Refusal "$boxes/stable" 429
    Check '... Docker Hub refuses' (Invoke-Script 'docker-tag.ps1' @('-ForSandbox', '-HubUrl', $site)) 'error=127\.0\.0\.1: [^\n]*429[^\n]*\.'

    # Another script loads the file for its functions. Then it asks nothing and prints nothing.
    $web.Clear()
    $printed = @(. (Join-Path $scripts 'docker-tag.ps1') -HubUrl $site)
    Check-Same 'loaded for its functions: nothing printed' ($printed -join '|') ''
    Check-Same 'loaded for its functions: nothing asked' ($web.Asked -join '|') ''

    function Reason([string]$outer, [string]$inner) {
        $e = New-Object Exception $outer
        if ($inner) { $e = New-Object Exception $outer, (New-Object Exception $inner) }
        Get-FailureReason $e
    }
    Check-Same 'reason: the website is not named twice' (Reason "The remote name could not be resolved: 'hub.docker.com'") 'The remote name could not be resolved.'
    Check-Same 'reason: the same in French' (Reason "Impossible de resoudre le nom distant : 'hub.docker.com'") 'Impossible de resoudre le nom distant.'
    Check-Same 'reason: the innermost one' (Reason 'Unable to connect to the remote server' 'The connection was refused') 'The connection was refused.'
    Check-Same 'reason: one line' (Reason "First line`r`n  second line.") 'First line second line.'
}

# ---------------------------------------------------------------------------
# Stand-ins for the programs that check-updates.ps1 asks (docker, wsl, npm, node)
# ---------------------------------------------------------------------------

# A stand-in reads what to do from files next to itself: <program>.out and .err are what it prints, .code is its exit code,
# .sleep how many seconds it waits first. It writes down how it was called in <program>.log.
if ($onWindows) {
    $standIn = Join-Path $work 'stand-in.exe'
    Add-Type -OutputAssembly $standIn -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Threading;
public static class StandIn
{
    public static int Main(string[] args)
    {
        string me = Assembly.GetEntryAssembly().Location;
        File.AppendAllText(me + ".log", string.Join(" ", args) + "\n");
        if (File.Exists(me + ".sleep")) { Thread.Sleep(int.Parse(File.ReadAllText(me + ".sleep")) * 1000); }
        if (File.Exists(me + ".out")) { using (Stream o = Console.OpenStandardOutput()) { byte[] b = File.ReadAllBytes(me + ".out"); o.Write(b, 0, b.Length); } }
        if (File.Exists(me + ".err")) { using (Stream o = Console.OpenStandardError()) { byte[] b = File.ReadAllBytes(me + ".err"); o.Write(b, 0, b.Length); } }
        return File.Exists(me + ".code") ? int.Parse(File.ReadAllText(me + ".code")) : 0;
    }
}
'@
}

function New-StandIn([string]$path, [string]$out = '', [string]$err = '', [int]$code = 0, [int]$sleep = 0) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
    if ($onWindows) { Copy-Item $standIn $path -Force }
    else {
        $text = '#!/bin/sh', 'printf "%s\n" "$*" >> "$0.log"', '[ -f "$0.sleep" ] && sleep $(cat "$0.sleep")', '[ -f "$0.out" ] && cat "$0.out"',
            '[ -f "$0.err" ] && cat "$0.err" >&2', '[ -f "$0.code" ] && exit $(cat "$0.code")', 'exit 0', ''
        [IO.File]::WriteAllText($path, ($text -join "`n"))
        & chmod +x $path
    }
    foreach ($kind in 'out', 'err', 'code', 'sleep', 'log') { Remove-Item "$path.$kind" -ErrorAction SilentlyContinue }
    if ($out) { [IO.File]::WriteAllText("$path.out", $out) }
    if ($err) { [IO.File]::WriteAllText("$path.err", $err) }
    if ($code) { [IO.File]::WriteAllText("$path.code", "$code") }
    if ($sleep) { [IO.File]::WriteAllText("$path.sleep", "$sleep") }
    return $path
}

$exe = if ($onWindows) { '.exe' } else { '' }
$bin = Join-Path $work 'bin'
if (-not $onWindows) {
    # The scripts run npm through cmd.exe, as npm is a batch file. Here a shell takes its place:  cmd /S /C "npm root -g"
    New-Item -ItemType Directory -Path $bin -Force | Out-Null
    [IO.File]::WriteAllText("$bin/cmd", "#!/bin/sh`nexec /bin/sh -c `"`$3`"`n")
    & chmod +x "$bin/cmd"
    $env:ComSpec = "$bin/cmd"
}
$env:PATH = $bin + [IO.Path]::PathSeparator + $env:PATH

# ---------------------------------------------------------------------------
# Installs, as this installer leaves them
# ---------------------------------------------------------------------------

function Set-Record([string]$dir, [hashtable]$values, [hashtable]$more) {
    New-Item -ItemType Directory -Path (Join-Path $dir 'support') -Force | Out-Null
    $all = @{ installer_version = '0.3.2'; port = '5678'; lan = '0' }
    foreach ($k in $values.Keys) { $all[$k] = $values[$k] }
    foreach ($k in $more.Keys) { $all[$k] = $more[$k] }
    Set-Content -Path (Join-Path $dir 'n8n-installer.ini') -Value (@('[install]') + @($all.Keys | Sort-Object | ForEach-Object { "$_=$($all[$_])" })) -Encoding ascii
}

function Set-Package([string]$folder, [string]$version) {
    New-Item -ItemType Directory -Path (Join-Path $folder 'n8n') -Force | Out-Null
    Set-Content -Path (Join-Path $folder 'n8n/package.json') -Value (ConvertTo-Json @{ name = 'n8n'; version = $version; license = 'x' }) -Encoding ascii
}

function New-FolderInstall([string]$name, [string]$n8n, [string]$node, [hashtable]$record = @{}) {
    $dir = Join-Path $work $name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Set-Record $dir @{ method = 'folder'; n8n_version = $n8n; node_version = "v$node" } $record
    if ($n8n) { Set-Package (Join-Path $dir 'node_modules') $n8n }
    if ($node) { $null = New-StandIn (Join-Path $dir "node/node.exe") "v$node`n" }
    return $dir
}

# A user account install shares the Node.js and the npm of the computer.
function New-AccountInstall([string]$name, [string]$n8n, [string]$node, [hashtable]$record = @{}) {
    $dir = Join-Path $work $name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Set-Record $dir @{ method = 'global'; n8n_version = $n8n } $record
    $root = Join-Path $work "$name-npm"
    if ($n8n) { Set-Package $root $n8n }
    $null = New-StandIn (Join-Path $bin "npm$exe") "$root`n"
    $null = New-StandIn (Join-Path $bin "node$exe") "v$node`n"
    return $dir
}

$wsl = Join-Path $work "programs/wsl$exe"
function New-WslInstall([string]$name, [string]$n8n, [string]$node, [hashtable]$record = @{}) {
    $dir = Join-Path $work $name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Set-Record $dir @{ method = 'wsl'; n8n_version = $n8n; wsl_distro = 'Ubuntu'; wsl_binpath = '/usr/bin'; wsl_n8n = '/usr/bin/n8n' } $record
    $null = New-StandIn $wsl "N8NVER=$n8n`nNODEVER=v$node`n"
    return $dir
}

$docker = Join-Path $work "programs/docker$exe"
function New-DockerInstall([string]$name, [string]$n8n, [hashtable]$record = @{}) {
    $dir = Join-Path $work $name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Set-Record $dir @{ method = 'docker'; n8n_version = $n8n; docker_name = 'n8n'; docker_image = "docker.n8n.io/n8nio/n8n:$n8n" } $record
    $null = New-StandIn $docker ((ConvertTo-Json @{ 'org.opencontainers.image.version' = $n8n; 'org.opencontainers.image.title' = 'n8n' } -Compress) + "`n")
    return $dir
}

# The same with Docker Compose. Docker lists the containers of every folder: its own ones run $runs, or are not there.
function New-ComposeInstall([string]$name, [string]$n8n, [string]$runs = $n8n) {
    $dir = New-DockerInstall $name $n8n @{ compose_sha256 = 'ab' * 32 }
    function Line($folder, $service, $oneOff, $version) { (ConvertTo-Json @{ folder = $folder; service = $service; oneoff = $oneOff; version = $version } -Compress) + "`n" }
    $all = (Line '' '' '' '2.40.0') + (Line "$dir-2" 'n8n' 'False' '2.40.1')
    # (Windows does not care about capital letters. The second one is left over from "docker compose run".)
    if ($runs) { $all += (Line $dir 'runners' 'False' '2.40.2') + (Line $dir 'n8n' 'True' '2.40.3') + (Line $dir.ToUpper() 'n8n' 'False' $runs) }
    $null = New-StandIn $docker $all
    return $dir
}

# ---------------------------------------------------------------------------
# npm and GitHub, as far as check-updates.ps1 asks them
# ---------------------------------------------------------------------------

$gitHubPath = '/repos/kenneth-leander/n8n-windows-community-installer/releases/latest'
function Set-Npm([string]$version, [string]$rule = '>=24.0.0') { Add-Json '/n8n/latest' @{ name = 'n8n'; version = $version; engines = @{ node = $rule } } }
function Set-GitHub([string]$tag, [object[]]$files = @()) { Add-Json $gitHubPath @{ tag_name = $tag; name = $tag; draft = $false; prerelease = $false; assets = $files } }

$sites = @('-NpmUrl', $site, '-HubUrl', $site, '-GitHubUrl', $site, '-DockerPath', $docker, '-WslPath', $wsl)

# ---------------------------------------------------------------------------
# check-updates.ps1: the rule for Node.js
# ---------------------------------------------------------------------------

if (Start-Part 'node-rule') {
    . (Join-Path $scripts 'check-updates.ps1')
    function Rule([string]$rule, [string]$node) {
        try { return [string](Test-NodeRule $rule $node) } catch { return $_.Exception.Message }
    }
    foreach ($c in @(
            @('>=24.0.0', '24.11.0', 'True'), @('>=24.0.0', '24.0.0', 'True'), @('>=24.0.0', '22.22.0', 'False'), @('>=24.0.0', '25.1.0', 'True'),
            @('>=20.19 <= 24.x', '20.18.9', 'False'), @('>=20.19 <= 24.x', '20.19.0', 'True'), @('>=20.19 <= 24.x', '24.99.1', 'True'), @('>=20.19 <= 24.x', '25.0.0', 'False'),
            @('>= 24.5.0', '24.4.9', 'False'), @('>= 24.5.0', '24.10.0', 'True'),
            @('24.x', '24.0.0', 'True'), @('24.x', '25.0.0', 'False'), @('24', '24.11.0', 'True'), @('24.5', '24.5.3', 'True'), @('24.5', '24.6.0', 'False'),
            @('=24.5.0', '24.5.0', 'True'), @('v24.5.0', '24.5.1', 'False'),
            @('>=22.16 <23 || >=24.5', '22.20.1', 'True'), @('>=22.16 <23 || >=24.5', '23.1.0', 'False'), @('>=22.16 <23 || >=24.5', '24.4.0', 'False'), @('>=22.16 <23 || >=24.5', '24.5.0', 'True'),
            @('>24', '24.11.0', 'False'), @('>24', '25.0.0', 'True'), @('>24.5.0', '24.5.0', 'False'), @('>24.5.0', '24.5.1', 'True'), @('<=24.5.0', '24.5.0', 'True'), @('<24', '24.0.0', 'False'),
            @('', '24.0.0', 'True'), @('*', '24.0.0', 'True'),
            @('^24.0.0', '24.0.0', 'The Node.js version requirement could not be read: ^24.0.0.'), @('>=24 || lts', '24.0.0', 'The Node.js version requirement could not be read: >=24 || lts.'))) {
        Check-Same "Node.js $($c[1]) with the rule [$($c[0])]" (Rule $c[0] $c[1]) $c[2]
    }
    foreach ($c in @(@('>=24.0.0', '24.0.0'), @('>=22.16 <23 || >=24.5', '24.5.0'), @('>24.5.0', '24.5.1'), @('24.x', '24.0.0'), @('>=20.19', ''))) {
        Check-Same "the lowest Node.js for the rule [$($c[0])]" (Get-NeededNode $c[0]) $c[1]
    }
    $settings = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) 'code/settings.iss') -Raw
    Check-Same 'the line of Node.js is the one of the installer' ($settings -match "PrivateNodeLine = '$nodeLine';") $true
}

# ---------------------------------------------------------------------------
# check-updates.ps1: in the Start n8n window
# ---------------------------------------------------------------------------

$newN8n = '  Update available: n8n version 2\.50\.17 \(installed version: 2\.46\.6\)'
$newInstaller = '  Update available: n8n Windows Community Installer version 99\.0\.0 \(current version: 0\.3\.2\)'
$how = '  To update, select Update n8n in the Start menu\.\n  Workflows, credentials and settings are preserved\.'
$noHarm = '  n8n is not affected\. The next check runs when n8n is started again\.'
$now = '2026-12-22T12:00:00Z'
$timeFile = 'support/last-update-check.txt'
function Websites([string]$n8n, [string]$installer) { $web.Clear(); Set-Npm $n8n; Set-GitHub $installer }

if (Start-Part 'window') {
    function Window([string]$dir, [string[]]$more = @()) { Invoke-Script 'check-updates.ps1' (@('-Dir', $dir, '-Now', $now) + $sites + $more) }

    $dir = New-FolderInstall 'window' '2.46.6' '24.11.0'
    Websites '2.50.17' 'v0.3.2'
    Check 'a newer n8n' (Window $dir) "\n$newN8n\n$how" 2
    Check-Same 'the time of the check is kept' (Get-Content (Join-Path $dir $timeFile) -Raw).Trim() $now
    $web.Clear()
    Check 'checked just now: silent' (Window $dir) ''
    Check-Same 'checked just now: nobody is asked' ($web.Asked -join '|') ''

    Websites '2.50.17' 'v99.0.0'
    Set-Content (Join-Path $dir $timeFile) '2026-12-22T11:00:00Z'
    Check 'checked 1 hour ago: silent' (Window $dir) ''
    Set-Content (Join-Path $dir $timeFile) '2026-12-21T11:00:00Z'
    Check 'checked 25 hours ago: both are newer' (Window $dir) "\n$newN8n\n$newInstaller\n$how" 2
    Set-Content (Join-Path $dir $timeFile) '2027-01-22T11:00:00Z'
    Check 'a time in the future does not count' (Window $dir) "\n$newN8n\n$newInstaller\n$how" 2
    Set-Content (Join-Path $dir $timeFile) 'hello'
    Check 'a time that cannot be read does not count' (Window $dir) "\n$newN8n\n$newInstaller\n$how" 2

    Remove-Item (Join-Path $dir $timeFile)
    $env:N8N_CHECK_UPDATES = '0'
    try { Check 'switched off: silent' (Window $dir) '' } finally { Remove-Item Env:N8N_CHECK_UPDATES }
    $env:N8N_CHECK_UPDATES = '1'
    try { Check 'switched on' (Window $dir) "\n$newN8n\n$newInstaller\n$how" 2 } finally { Remove-Item Env:N8N_CHECK_UPDATES }

    # Each of these has a folder of its own, so no earlier check is in the way.
    $script:n = 0
    function Folder-Window([string]$n8n, [string]$node, [hashtable]$record = @{}) { $script:n++; Window (New-FolderInstall "window-$($script:n)" $n8n $node $record) }

    Websites '2.46.6' 'v99.0.0'
    Check 'only a newer installer' (Folder-Window '2.46.6' '24.11.0') "\n$newInstaller\n$how" 2
    Websites '2.50.17' 'v0.3.2'
    Check 'nothing newer: silent' (Folder-Window '2.50.17' '24.11.0') ''
    Check 'the installed one is higher: silent' (Folder-Window '2.51.0' '24.11.0') ''
    Check 'made with a test version of the same installer: silent' (Folder-Window '2.50.17' '24.11.0' @{ installer_version = '0.3.2-dev' }) ''
    Check '2.9.0 is older than 2.50.17' (Folder-Window '2.9.0' '24.11.0') "\n  Update available: n8n version 2\.50\.17 \(installed version: 2\.9\.0\)\n$how" 2
    Check 'a nightly is not compared: silent' (Folder-Window '2.51.0-nightly' '24.11.0') ''
    Check 'n8n v1 goes on to n8n v2' (Folder-Window '1.123.4' '24.11.0') "\n  Update available: n8n version 2\.50\.17 \(installed version: 1\.123\.4\)\n$how" 2
    Check 'an n8n v0 is not compared: silent' (Folder-Window '0.236.3' '24.11.0') ''

    # Never tell people about a version that their install cannot use.
    Websites '3.0.0' 'v0.3.2'
    Check 'npm has an n8n v3: silent' (Folder-Window '2.46.6' '24.11.0') ''
    Check 'npm has an n8n v3: silent for n8n v1 too' (Folder-Window '1.123.4' '24.11.0') ''
    $web.Clear(); Set-Npm '2.60.0' '>=26.0.0'; Set-GitHub 'v0.3.2'
    Check 'it needs another line of Node.js: silent' (Folder-Window '2.46.6' '24.11.0') ''
    $web.Clear(); Set-Npm '2.60.0' '>=24.12.0'; Set-GitHub 'v0.3.2'
    Check 'own folder: Setup brings a newer Node.js v24' (Folder-Window '2.46.6' '24.11.0') "\n  Update available: n8n version 2\.60\.0 \(installed version: 2\.46\.6\)\n$how" 2
    Check 'user account: Setup brings a newer Node.js v24' (Window (New-AccountInstall 'window-account' '2.46.6' '24.11.0')) "\n  Update available: n8n version 2\.60\.0 \(installed version: 2\.46\.6\)\n$how" 2
    Check 'user account: its Node.js will do' (Window (New-AccountInstall 'window-account' '2.46.6' '24.12.0')) "\n  Update available: n8n version 2\.60\.0 \(installed version: 2\.46\.6\)\n$how" 2
    Check 'Linux: Setup brings a newer Node.js v24' (Window (New-WslInstall 'window-wsl' '2.46.6' '24.11.0')) "\n  Update available: n8n version 2\.60\.0 \(installed version: 2\.46\.6\)\n$how" 2

    # A check that did not work says so, and the next start tries again.
    Websites '2.50.17' 'v0.3.2'
    $dir = New-FolderInstall 'window-offline' '2.46.6' '24.11.0'
    $offline = @('-NpmUrl', $nobody, '-GitHubUrl', $nobody, '-HubUrl', $nobody)
    $r = Invoke-Script 'check-updates.ps1' (@('-Dir', $dir, '-Now', $now) + $offline)
    Check 'no internet: one reason, once' $r "\n  The update check failed\. Error: 127\.0\.0\.1: [^\n]+\.\n$noHarm" 2
    Check-Same 'no internet: the time is not kept' (Test-Path (Join-Path $dir $timeFile)) $false
    Add-LoginPage '/n8n/latest'; Add-LoginPage $gitHubPath
    Check 'a login page instead of an answer' (Window $dir) "\n  The update check failed\. Error: 127\.0\.0\.1: The response did not contain a version number\.\n$noHarm" 2
    Websites '2.50.17' 'v0.3.2'; Add-Refusal $gitHubPath 403
    Check 'GitHub refuses, and n8n has news: both are said' (Window $dir) "\n$newN8n\n$how\n  The update check failed\. Error: 127\.0\.0\.1: [^\n]*403[^\n]*\n$noHarm" 2
    Check-Same 'one website did not answer: the time is not kept' (Test-Path (Join-Path $dir $timeFile)) $false
    $web.Clear(); Set-GitHub 'v0.3.2'; Set-Npm '2.50.17' '^24.0.0'
    Check 'a rule for Node.js that cannot be read' (Window $dir) "\n  The update check failed\. Error: 127\.0\.0\.1: The Node\.js version requirement could not be read: \^24\.0\.0\.\n$noHarm" 2
    Websites '2.50.17' 'v0.3.2'; New-Item -ItemType Directory -Path (Join-Path $dir $timeFile) | Out-Null
    Check 'the time cannot be written' (Window $dir) "\n$newN8n\n$how\n  The time of the update check could not be saved\. Error: [^\n]+\n$noHarm" 2

    # Docker and Linux.
    Set-DockerHubNormal; Set-GitHub 'v0.3.2'
    Check 'Docker with n8n v2' (Window (New-DockerInstall 'window-docker2' '2.46.6')) "\n$newN8n\n$how" 2
    Check 'Docker with n8n v3' (Window (New-DockerInstall 'window-docker3' '3.6.7')) "\n  Update available: n8n version 3\.6\.8 \(installed version: 3\.6\.7\)\n$how" 2
    Check 'Docker with the newest n8n v2: nobody is told to go to n8n v3' (Window (New-DockerInstall 'window-docker2-new' '2.50.17')) ''
    Check 'Docker with a beta of n8n v3: silent' (Window (New-DockerInstall 'window-docker3-beta' '3.7.4')) ''
    # (start-n8n.cmd puts a dot behind its folder.)
    Check 'Docker Compose' (Window ((New-ComposeInstall 'window-compose' '2.46.5' '2.46.6') + [IO.Path]::DirectorySeparatorChar + '.')) "\n$newN8n\n$how" 2
    Websites '2.50.17' 'v0.3.2'
    Check 'Linux' (Window (New-WslInstall 'window-wsl' '2.46.6' '24.11.0')) "\n$newN8n\n$how" 2
}

# ---------------------------------------------------------------------------
# wait-n8n.ps1: the check comes when n8n is ready
# ---------------------------------------------------------------------------

if (Start-Part 'wait') {
    # The scripts as an install has them in its support folder. The check there is the real one, only it asks the stand-in.
    $dir = New-FolderInstall 'wait' '2.46.6' '24.11.0'
    $wait = Join-Path $dir 'support/wait-n8n.ps1'
    $check = Join-Path $dir 'support/check-updates.ps1'
    Copy-Item (Join-Path $scripts 'wait-n8n.ps1') $wait
    Set-Content -Path $check -Encoding ascii -Value 'param([string]$Dir)',
        "& '$(Join-Path $scripts 'check-updates.ps1')' -Dir `$Dir -Now '$now' -NpmUrl '$site' -HubUrl '$site' -GitHubUrl '$site'", 'exit $LASTEXITCODE'
    function Wait-N8n([string]$url, [string[]]$more = @()) { Invoke-Script $wait (@('-Url', $url, '-TimeoutSec', '3') + $more) }
    $ready = '/healthz/readiness'

    Websites '2.50.17' 'v0.3.2'; Add-Json $ready @{ status = 'ok' }
    Check 'n8n is ready, and there is a newer one' (Wait-N8n $site @('-CheckUpdates', $dir)) "\n$newN8n\n$how" 2
    Check-Same 'the check comes after n8n is ready' (@($web.Asked)[0]) $ready
    Websites '2.46.6' 'v0.3.2'; Add-Json $ready @{ status = 'ok' }
    Remove-Item (Join-Path $dir $timeFile) -ErrorAction SilentlyContinue
    Check 'n8n is ready, and nothing is newer' (Wait-N8n $site @('-CheckUpdates', $dir)) ''
    Websites '2.50.17' 'v0.3.2'; Add-Json $ready @{ status = 'ok' }
    Remove-Item (Join-Path $dir $timeFile) -ErrorAction SilentlyContinue
    Check 'n8n is ready, nobody asked for the check' (Wait-N8n $site) ''
    Check-Same 'nobody asked for the check: no website is asked' ($web.Asked -join '|') $ready
    $web.Clear(); Set-Npm '2.50.17'
    Check 'n8n does not get ready: no check' (Wait-N8n $nobody @('-CheckUpdates', $dir)) '' 1
    Check-Same 'n8n does not get ready: no website is asked' ($web.Asked -join '|') ''
    # Windows PowerShell draws a progress bar over the top of the window while it reads an answer, and n8n writes to that window.
    $look = Join-Path $work 'progress.ps1'
    Set-Content -Path $look -Encoding ascii -Value 'param([string]$Wait)',
        'function Invoke-WebRequest { Write-Host "progress bar: $ProgressPreference"; [pscustomobject]@{ StatusCode = 200 } }',
        '& $Wait -Url http://localhost', 'exit $LASTEXITCODE'
    Check 'no progress bar in the window of n8n' (Invoke-Script $look @('-Wait', $wait)) 'progress bar: SilentlyContinue'
    Remove-Item $check
    Add-Json $ready @{ status = 'ok' }
    Check 'the script of the check is gone' (Wait-N8n $site @('-CheckUpdates', $dir)) "\n  The update check failed\. Error: [^\n]*check-updates\.ps1[^\n]*\n$noHarm" 2
}

# ---------------------------------------------------------------------------
# check-updates.ps1: for the installer
# ---------------------------------------------------------------------------

if (Start-Part 'installer') {
    $answer = Join-Path $work 'answer.ini'
    $list = Join-Path $work 'installs.txt'

    # Runs the check for these folders and returns the answer as a table: section -> name -> value.
    function Ask([string[]]$dirs, [string[]]$more = @(), [string]$installer = '0.3.2') {
        Remove-Item $answer -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText($list, ($dirs -join "`r`n"), (New-Object Text.UTF8Encoding $true))
        $r = Invoke-Script 'check-updates.ps1' (@('-Installs', $list, '-Installer', $installer, '-Answer', $answer) + $sites + $more)
        if ($r.Code -ne 0 -or $r.Lines.Count -gt 0) { Fail-Check 'the script is quiet and ends with 0' "code $($r.Code): $($r.Lines -join ' / ')" }
        $table = @{}
        if (-not (Test-Path $answer)) { return $table }
        $bytes = [IO.File]::ReadAllBytes($answer)
        if ($bytes[0] -ne 0xFF -or $bytes[1] -ne 0xFE) { Fail-Check 'the answer is UTF-16 with a mark' "it starts with $($bytes[0]) $($bytes[1])" }
        $section = ''
        foreach ($line in [IO.File]::ReadAllLines($answer)) {
            if ($line -match '^\[(.+)\]$') { $section = $Matches[1]; $table[$section] = @{} }
            elseif ($line -match '^(\w+)=(.*)$') { $table[$section][$Matches[1]] = $Matches[2] }
        }
        return $table
    }
    # "state have newest needs" of the first install.
    function One($table) { $i = $table['1']; "$($i.state) $($i.have) $($i.newest) $($i.needs)".Trim() -replace '\s+', ' ' }
    # The newest n8n v3 for an n8n v2 in Docker, or why it is not known.
    function Three($table) { $i = $table['1']; "$($i.newest3)|$($i.problem3)" }

    $web.Clear(); Set-DockerHubNormal; Set-Npm '2.50.17'; Set-GitHub 'v0.3.2'
    $a = Ask @((New-FolderInstall 'i-folder' '2.46.6' '24.11.0'))
    Check-Same 'own folder: update' (One $a) 'update 2.46.6 2.50.17'
    Check-Same 'own folder: its Node.js' $a['1'].node '24.11.0'
    Check-Same 'the folder is in the answer' $a['1'].folder (Join-Path $work 'i-folder')
    Check-Same 'the installer is the newest' "$($a['installer'].state) $($a['installer'].newest)" 'same 0.3.2'

    # The newest n8n for every install option, also when nothing is installed. Setup shows these numbers on its pages.
    function Newest($table) { $n = $table['n8n']; "$($n.npm)|$($n.npm_problem) $($n.docker2)|$($n.docker2_problem) $($n.docker3)|$($n.docker3_problem)" }
    Check-Same 'the newest n8n for every install option' (Newest (Ask @())) '2.50.17| 2.50.17| 3.6.8|'

    # A newer installer: Setup can download it when GitHub gives its address, its checksum and its size.
    function Own { $i = (Ask @())['installer']; "$($i.state) $($i.newest) $($i.address) $($i.sha256) $($i.size)".Trim() }
    $address = 'https://github.com/kenneth-leander/n8n-windows-community-installer/releases/download/v0.3.3/n8n-Windows-Community-Installer.exe'
    $sum = '0123456789abcdef' * 4
    $sums = @{ name = 'SHA256SUMS.txt'; browser_download_url = "$address.txt"; digest = "sha256:$('f' * 64)"; size = 86 }
    $file = @{ name = 'n8n-Windows-Community-Installer.exe'; browser_download_url = $address; digest = "sha256:$sum"; size = 3426121 }
    Set-GitHub 'v0.3.3' @($sums, $file)
    Check-Same 'a newer installer: its address, checksum and size' (Own) "newer 0.3.3 $address $sum 3426121"
    Set-GitHub 'v0.3.3' @($sums)
    Check-Same 'a newer installer: its file is missing in the release' (Own) 'newer 0.3.3'
    foreach ($change in @{ digest = $null }, @{ digest = "sha512:$sum$sum" }, @{ browser_download_url = 'https://example.com/n8n-Windows-Community-Installer.exe' }, @{ size = 0 }) {
        $other = $file.Clone(); foreach ($k in $change.Keys) { $other[$k] = $change[$k] }
        Set-GitHub 'v0.3.3' @($sums, $other)
        Check-Same "a newer installer that Setup cannot check: $($change.Keys) $($change.Values)" (Own) 'newer 0.3.3'
    }
    Set-GitHub 'v0.3.2' @($sums, $file)
    Check-Same 'the same installer: nothing to download' (Own) 'same 0.3.2'

    # Setup displays how large a download is before it starts. Only the headers are asked for.
    function Size($table) { "$($table['installer'].state) $($table['download'].size)|$($table['download'].problem)" }
    $web.Add('/desktop/Docker%20Desktop%20Installer.exe', 200, 'application/octet-stream', ('x' * 5000), 0)
    Check-Same 'the size of a download' (Size (Ask @() @('-SizeOf', "$site/desktop/Docker%20Desktop%20Installer.exe"))) 'same 5000|'
    Check-Same 'nothing is downloaded for that' (@($web.Asked | Where-Object { $_ -like '*Docker*' }) -join ' ') 'HEAD /desktop/Docker%20Desktop%20Installer.exe'
    Check-Same 'the size is not known' ((Size (Ask @() @('-SizeOf', "$site/none.exe"))) -match '^same \|127\.0\.0\.1: .*404.*\.$') $true
    Check-Same 'nobody asked for a size' (Ask @()).ContainsKey('download') $false
    Check-Same 'own folder: newest' (One (Ask @((New-FolderInstall 'i-folder' '2.50.17' '24.11.0')))) 'newest 2.50.17 2.50.17'
    Check-Same 'own folder: the newest does not depend on Node.js' (One (Ask @((New-FolderInstall 'i-folder' '2.50.17' '22.11.0')))) 'newest 2.50.17 2.50.17'
    Check-Same 'own folder: ahead' (One (Ask @((New-FolderInstall 'i-folder' '2.51.0' '24.11.0')))) 'ahead 2.51.0 2.50.17'
    Check-Same 'own folder: special' (One (Ask @((New-FolderInstall 'i-folder' '2.51.0-nightly' '24.11.0')))) 'special 2.51.0-nightly'
    Check-Same 'own folder with n8n v1: update to n8n v2' (One (Ask @((New-FolderInstall 'i-folder' '1.123.4' '24.11.0')))) 'update 1.123.4 2.50.17'
    Check-Same 'own folder with n8n v1 and Node.js 22: the update brings 24' (One (Ask @((New-FolderInstall 'i-folder' '1.123.4' '22.11.0')))) 'update 1.123.4 2.50.17 24.0.0'
    Check-Same 'own folder: other' (One (Ask @((New-FolderInstall 'i-folder' '0.236.3' '24.11.0')))) 'other 0.236.3'
    Check-Same 'own folder with Node.js 22: the update brings 24' (One (Ask @((New-FolderInstall 'i-folder' '2.35.7' '22.11.0')))) 'update 2.35.7 2.50.17 24.0.0'

    # An update that was cut off: the record says what was there.
    $dir = New-FolderInstall 'i-cut-off' '2.46.6' '24.11.0' @{ n8n_version = '2.40.0' }
    New-Item -ItemType Directory -Path (Join-Path $dir 'node_modules.old') | Out-Null
    $a = Ask @($dir)
    Check-Same 'own folder: the last update was cut off' (One $a) 'update 2.40.0 2.50.17'
    Check-Same 'own folder: and it is said' $a['1'].problem 'The last update was interrupted. The n8n version was read from n8n-installer.ini.'
    $dir = New-FolderInstall 'i-no-package' '2.46.6' '24.11.0'
    Remove-Item (Join-Path $dir 'node_modules') -Recurse
    $a = Ask @($dir)
    Check-Same 'own folder: n8n is not where it should be' (One $a) 'update 2.46.6 2.50.17'
    Check-Same 'own folder: and that is said too' ($a['1'].problem -match '^The n8n version could not be determined and was read from n8n-installer\.ini\. Error: .+') $true

    Check-Same 'user account: update' (One (Ask @((New-AccountInstall 'i-account' '2.46.6' '24.11.0')))) 'update 2.46.6 2.50.17'
    Check-Same 'user account with Node.js 22: the update brings 24' (One (Ask @((New-AccountInstall 'i-account' '2.35.7' '22.11.0')))) 'update 2.35.7 2.50.17 24.0.0'
    Check-Same 'user account with n8n v1: update to n8n v2' (One (Ask @((New-AccountInstall 'i-account' '1.123.4' '24.11.0')))) 'update 1.123.4 2.50.17'
    Check-Same 'user account with n8n v1 and Node.js 22: the update brings 24' (One (Ask @((New-AccountInstall 'i-account' '1.123.4' '22.11.0')))) 'update 1.123.4 2.50.17 24.0.0'
    # The record knows the folder of its Node.js, and the npm folder that its n8n is in. The PATH can have another Node.js, with an n8n of its
    # own. Letters that not every Windows has, and the %, stand in the record as numbers.
    $itsNode = Join-Path $work "nvm $([char]0xFC) 100%/v24.11.0"
    $asNumbers = $itsNode.Replace('%', '%u0025').Replace([string][char]0xFC, '%u00FC')
    $dir = New-AccountInstall 'i-account-nvm' '2.40.0' '22.11.0' @{ node_dir = $asNumbers; npm_root = (Join-Path $asNumbers 'node_modules') }
    $null = New-StandIn (Join-Path $itsNode 'node.exe') "v24.11.0`n"
    Set-Package (Join-Path $itsNode 'node_modules') '2.46.6'
    $a = Ask @($dir)
    Check-Same 'user account: the Node.js and the npm folder in the record' "$(One $a) $($a['1'].node) $($a['1'].problem)" 'update 2.46.6 2.50.17 24.11.0 '
    Check-Same 'user account: npm is not asked for the folder then' (Test-Path (Join-Path $bin "npm$exe.log")) $false
    Remove-Item (Join-Path $itsNode 'node_modules') -Recurse
    Check-Same 'user account: its n8n is somewhere else' (One (Ask @($dir))) 'update 2.40.0 2.50.17'
    Remove-Item $itsNode -Recurse
    $a = Ask @($dir)
    Check-Same 'user account: its Node.js is gone' "$(One $a) $($a['1'].node) $($a['1'].problem)" 'update 2.40.0 2.50.17 24.0.0 22.11.0 '
    Check-Same 'Linux: update' (One (Ask @((New-WslInstall 'i-wsl' '2.46.6' '24.11.0')))) 'update 2.46.6 2.50.17'
    Check-Same 'Linux with n8n v1: update to n8n v2' (One (Ask @((New-WslInstall 'i-wsl' '1.123.4' '24.11.0')))) 'update 1.123.4 2.50.17'
    Check-Same 'Linux with Node.js 22: the installer adds 24' (One (Ask @((New-WslInstall 'i-wsl' '2.35.7' '22.11.0')))) 'update 2.35.7 2.50.17 24.0.0'
    $dir = New-WslInstall 'i-wsl-words' '2.46.6' '24.11.0'
    $null = New-StandIn $wsl "NODEVER=v24.11.0`nN8NVER=The npm package is deprecated. See https://docs.n8n.io 2.46.7`n"
    Check-Same 'Linux: n8n says more than its version' (One (Ask @($dir))) 'update 2.46.7 2.50.17'
    $null = New-StandIn $wsl "NODEVER=v24.11.0`nN8NVER=`n"
    Check-Same 'Linux: n8n is gone' (Ask @($dir))['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: n8n could not be run in Ubuntu.'
    # The folders of its PATH go into a command for a Linux shell, which reads some letters in its own way.
    function Get-Asked { if (Test-Path "$wsl.log") { return [IO.File]::ReadAllText("$wsl.log") }; return '' }
    $dir = New-WslInstall 'i-wsl-folders' '2.46.6' '24.11.0' @{ wsl_binpath = '/opt/node/bin:/home/ken/.npm-global/bin' }
    Check-Same 'Linux: two folders in its PATH' "$(One (Ask @($dir))) $((Get-Asked).Contains('; PATH=/opt/node/bin:/home/ken/.npm-global/bin:/usr/local/bin:'))" 'update 2.46.6 2.50.17 True'
    $dir = New-WslInstall 'i-wsl-letters' '2.46.6' '24.11.0' @{ wsl_binpath = '/home/J%u00F6rg''s n8n 100%u0025/bin' }
    $asWord = '; PATH=''/home/J''$(printf ''\303\266'')''rg''$(printf ''\047'')''s n8n 100''$(printf ''\045'')''/bin'':/usr/local/bin:'
    Check-Same 'Linux: a folder with spaces and other letters' "$(One (Ask @($dir))) $((Get-Asked).Contains($asWord))" 'update 2.46.6 2.50.17 True'
    $a = Ask @((New-WslInstall 'i-wsl-no-folder' '2.46.6' '24.11.0' @{ wsl_binpath = '' }))
    Check-Same 'Linux: the record does not say where' $a['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: n8n-installer.ini does not specify the Linux distribution.'
    # wsl.exe ends a name at the first space, so a distribution with a name like that is called by its ID.
    $dir = New-WslInstall 'i-wsl-name' '2.46.6' '24.11.0' @{ wsl_distro = 'J%u00F6rg''s Linux' }
    $itsName = "J$([char]0xF6)rg's Linux"
    Check-Same 'Linux: the distribution is gone' "$((Ask @($dir))['1'].problem) $(Test-Path "$wsl.log")" `
        "The n8n version could not be determined and was read from n8n-installer.ini. Error: The Linux distribution `"$itsName`" is not installed in WSL2. False"
    if ($onWindows) {
        $lxss = 'HKCU:\Software\n8n-updates-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $id = '{4F7C2A5E-9D1B-4C38-8A60-2B7E5D9C1F43}'
        foreach ($one in @('{0B1E6A35-6D0B-4F0B-9E0A-5B7B1C2D3E4F}', 'Ubuntu'), @($id, $itsName)) {
            New-ItemProperty -LiteralPath (New-Item -Path "$lxss\$($one[0])" -Force).PSPath -Name 'DistributionName' -Value $one[1] | Out-Null
        }
        Check-Same 'Linux: a distribution with a space in its name' "$(One (Ask @($dir) @('-LxssKey', $lxss))) $((Get-Asked).StartsWith("--distribution-id $id --exec sh -c "))" 'update 2.46.6 2.50.17 True'
        Remove-Item -LiteralPath $lxss -Recurse
    }
    Check-Same 'Docker with n8n v2: update' (One (Ask @((New-DockerInstall 'i-docker' '2.46.6')))) 'update 2.46.6 2.50.17'
    Check-Same 'Docker with n8n v3: update' (One (Ask @((New-DockerInstall 'i-docker' '3.6.7')))) 'update 3.6.7 3.6.8'
    Check-Same 'Docker: newest' (One (Ask @((New-DockerInstall 'i-docker' '3.6.8')))) 'newest 3.6.8 3.6.8'
    Check-Same 'Docker: ahead' (One (Ask @((New-DockerInstall 'i-docker' '3.7.4')))) 'ahead 3.7.4 3.6.8'
    Check-Same 'Docker with n8n v1: update to n8n v2' (One (Ask @((New-DockerInstall 'i-docker' '1.123.4')))) 'update 1.123.4 2.50.17'
    Check-Same 'Docker: other' (One (Ask @((New-DockerInstall 'i-docker' '0.236.3')))) 'other 0.236.3'
    Check-Same 'Docker: special' (One (Ask @((New-DockerInstall 'i-docker' '3.8.0-nightly')))) 'special 3.8.0-nightly'
    Check-Same 'Docker Compose: the container of this folder' (One (Ask @((New-ComposeInstall "n8n's folder (2)" '2.46.6' '2.46.7')))) 'update 2.46.7 2.50.17'
    # The folder was moved. Until the next update the container has the one from before.
    $dir = New-DockerInstall 'i-compose-moved' '2.46.6' @{ compose_sha256 = 'ab' * 32 }
    $before = New-ComposeInstall 'i-compose-before' '2.46.6' '2.46.7'
    $a = Ask @("$dir|$dir-1|$before")
    Check-Same 'Docker Compose: the folder was moved' "$(One $a) $($a['1'].folder) $($a['1'].problem)" "update 2.46.7 2.50.17 $dir "

    # Restoring a backup was cut off. When its settings and data were being put back already, the next run starts with them, so the n8n of
    # that backup counts. The container can still be the one from before.
    $its = 'n8n-2.46.6-2026-12-21_06-40'
    function Set-Restoring([string]$dir, [string[]]$lines = @("change_restore=$its", "change_data=$its"), [string]$version = '2.46.6') {
        $backup = Join-Path (Join-Path $dir 'backups') $its
        New-Item -ItemType Directory -Path $backup -Force | Out-Null
        Set-Content -Path (Join-Path $backup 'backup.ini') -Value '[backup]', 'made=2026-12-21 06:40:12', "version=$version" -Encoding ascii
        Add-Content -Path (Join-Path $dir 'n8n-installer.ini') -Value (@('change=restore') + $lines) -Encoding ascii
        return $dir
    }
    $a = Ask @((Set-Restoring (New-ComposeInstall 'i-compose-restore' '3.6.8')))
    Check-Same 'Docker Compose: the data of the backup was being put back' "$(One $a) $(Three $a) $($a['1'].problem)" 'update 2.46.6 2.50.17 3.6.8| '
    Check-Same 'Docker Compose: it was not yet' (One (Ask @((Set-Restoring (New-ComposeInstall 'i-compose-restore' '3.6.8') @("change_restore=$its"))))) 'newest 3.6.8 3.6.8'
    Check-Same 'Docker Compose: an update went back' (One (Ask @((Set-Restoring (New-ComposeInstall 'i-compose-restore' '3.6.8') @("change_data=$its"))))) 'newest 3.6.8 3.6.8'
    Check-Same 'Docker Compose: the backup does not say its version' (One (Ask @((Set-Restoring (New-ComposeInstall 'i-compose-restore' '3.6.8') -version '')))) 'newest 3.6.8 3.6.8'
    $dir = Set-Restoring (New-ComposeInstall 'i-compose-restore' '3.6.8')
    Remove-Item (Join-Path $dir 'backups') -Recurse
    Check-Same 'Docker Compose: the backup is gone' (One (Ask @($dir))) 'newest 3.6.8 3.6.8'
    $dir = Set-Restoring (New-FolderInstall 'i-folder-restore' '2.46.6' '24.11.0' @{ n8n_version = '2.50.17' })
    New-Item -ItemType Directory -Path (Join-Path $dir 'node_modules.old') | Out-Null
    $a = Ask @($dir)
    Check-Same 'own folder: the data of the backup was being put back' "$(One $a) $($a['1'].problem)" 'update 2.46.6 2.50.17 '

    # An n8n v2 in Docker can go on to n8n v3, so for that one the answer has the newest n8n v3 too, or why it is not known.
    Check-Same 'Docker with n8n v2: the newest n8n v3' (Three (Ask @((New-DockerInstall 'i-docker' '2.50.17')))) '3.6.8|'
    Check-Same 'Docker Compose with n8n v2: the newest n8n v3' (Three (Ask @((New-ComposeInstall 'i-compose' '2.46.6')))) '3.6.8|'
    foreach ($have in '3.6.7', '1.123.4', '0.236.3', '2.51.0-nightly') {
        Check-Same "Docker with n8n ${have}: no upgrade" (Three (Ask @((New-DockerInstall 'i-docker' $have)))) '|'
    }
    Check-Same 'own folder: no upgrade' (Three (Ask @((New-FolderInstall 'i-folder' '2.50.17' '24.11.0')))) '|'
    Check-Same 'only what is installed: no upgrade' (Three (Ask @((New-DockerInstall 'i-docker' '2.50.17')) @('-InstalledOnly'))) '|'
    Add-Refusal "$tags/stable" 500
    $a = Ask @((New-DockerInstall 'i-docker' '2.50.17'))
    Check-Same 'Docker Hub does not say which n8n v3 is the newest' "$($a['1'].newest3) $($a['1'].problem3 -match '^127\.0\.0\.1: .*500.*\.$')" ' True'
    Check-Same 'the update does not need that' "$(One $a) $($a['1'].problem)" 'newest 2.50.17 2.50.17 '
    Add-Tag 'stable' 'bb'

    Set-Npm '2.60.0' '>=24.12.0'
    Check-Same 'own folder: a newer Node.js v24 comes with it' (One (Ask @((New-FolderInstall 'i-folder' '2.46.6' '24.11.0')))) 'update 2.46.6 2.60.0 24.12.0'
    Check-Same 'user account: a newer Node.js v24 comes with it' (One (Ask @((New-AccountInstall 'i-account' '2.46.6' '24.11.0')))) 'update 2.46.6 2.60.0 24.12.0'
    Check-Same 'Linux: a newer Node.js v24 comes with it' (One (Ask @((New-WslInstall 'i-wsl' '2.46.6' '24.11.0')))) 'update 2.46.6 2.60.0 24.12.0'
    Set-Npm '2.60.0' '>=26.0.0'
    Check-Same 'another line of Node.js: nothing for this install' (One (Ask @((New-FolderInstall 'i-folder' '2.46.6' '24.11.0')))) 'none 2.46.6'
    Check-Same 'another line of Node.js: nothing for n8n v1' (One (Ask @((New-FolderInstall 'i-folder' '1.123.4' '24.11.0')))) 'other 1.123.4'
    Set-Npm '3.0.0'
    Check-Same 'npm has an n8n v3: nothing for this install' (One (Ask @((New-FolderInstall 'i-folder' '2.46.6' '24.11.0')))) 'none 2.46.6'
    Check-Same 'npm has an n8n v3: nothing for n8n v1' (One (Ask @((New-FolderInstall 'i-folder' '1.123.4' '24.11.0')))) 'other 1.123.4'

    # Programs that do not answer: the record counts, and the reason is in the answer.
    Set-Npm '2.50.17'
    $dir = New-DockerInstall 'i-docker-gone' '2.46.6'
    $null = New-StandIn $docker '' 'Error response from daemon: No such container: n8n' 1
    $a = Ask @($dir)
    Check-Same 'Docker: the container is gone' (One $a) 'update 2.46.6 2.50.17'
    Check-Same 'Docker: and its words are there' $a['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: docker: Error response from daemon: No such container: n8n.'
    $a = Ask @((New-ComposeInstall 'i-compose-gone' '2.46.6' ''))
    Check-Same 'Docker Compose: the container is gone' "$(One $a), $($a['1'].problem)" 'update 2.46.6 2.50.17, The n8n version could not be determined and was read from n8n-installer.ini. Error: The n8n container was not found.'
    $dir = New-WslInstall 'i-wsl-silent' '2.46.6' '24.11.0'
    $null = New-StandIn $wsl '' '' 0 30
    $a = Ask @($dir) @('-ProgramSec', '2')
    Check-Same 'Linux does not answer' $a['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: wsl did not respond within 2 seconds.'
    $dir = New-AccountInstall 'i-account-broken' '2.46.6' '24.11.0'
    $null = New-StandIn (Join-Path $bin "npm$exe") '' 'npm error something' 1
    Check-Same 'user account: npm fails' (Ask @($dir))['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: npm: npm error something.'
    $a = Ask @((New-FolderInstall 'i-odd' '2.46.6' '24.11.0' @{ method = 'cloud' }))
    Check-Same 'an install option that is not known' $a['1'].problem 'The n8n version could not be determined and was read from n8n-installer.ini. Error: n8n-installer.ini contains an unknown install option: cloud.'
    $a = Ask @((Join-Path $work 'not-there'))
    Check-Same 'a folder that is gone' "$($a['1'].state) $($a['1'].problem)" 'error n8n-installer.ini was not found in this folder.'

    # Websites that do not answer.
    $dir = New-FolderInstall 'i-folder' '2.46.6' '24.11.0'
    Add-Refusal '/n8n/latest' 500
    $a = Ask @($dir, (New-DockerInstall 'i-docker' '2.46.6'))
    Check-Same 'npm fails: its installs cannot be compared' "$(One $a) $($a['1'].problem -match '^127\.0\.0\.1: .*500.*\.$')" 'error 2.46.6 True'
    Check-Same 'npm fails: the Docker one can' "$($a['2'].state) $($a['2'].newest)" 'update 2.50.17'
    Add-Refusal $gitHubPath 403
    $a = Ask @($dir)
    Check-Same 'GitHub refuses' "$($a['installer'].state) $($a['installer'].problem -match '^127\.0\.0\.1: .*403.*\.$')" 'error True'
    Add-Json $gitHubPath @{ tag_name = 'nightly' }
    Check-Same 'GitHub gives something else' (Ask @($dir))['installer'].problem '127.0.0.1: The response did not contain a version number.'
    Set-GitHub 'v99.0.0'
    $a = Ask @()
    Check-Same 'nothing is installed: a newer installer' "$($a['installer'].state) $($a['installer'].newest)" 'newer 99.0.0'
    Check-Same 'npm fails: its number is not known, the others are' ((Newest $a) -match '^\|127\.0\.0\.1: .*500.*\. 2\.50\.17\| 3\.6\.8\|$') $true
    Set-GitHub 'v0.3.2'
    Check-Same 'a test version of the same installer' (Ask @() @() '0.3.2-dev')['installer'].state 'same'

    # Only what is installed, right before an update.
    $web.Clear()
    $a = Ask @((New-FolderInstall 'i-folder' '2.46.6' '24.11.0')) @('-InstalledOnly')
    Check-Same 'only what is installed' "$(One $a) $($a['1'].node) $($a.ContainsKey('n8n'))" '2.46.6 24.11.0 False'
    Check-Same 'only what is installed: nobody is asked' ($web.Asked -join '|') ''

    # Letters of every language survive.
    $dir = New-FolderInstall ('i-' + [char]0xF8 + [char]0x4E2D) '2.46.6' '24.11.0'
    Set-Npm '2.50.17'; Set-GitHub 'v0.3.2'
    Check-Same 'a folder with other letters' (Ask @($dir))['1'].folder $dir
}

# ---------------------------------------------------------------------------

Remove-Item -Path $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($script:problems.Count -gt 0) {
    Write-Host "::error::$($script:problems.Count) of $($script:checks) check(s) failed"
    $script:problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
if ($script:checks -eq 0) { Write-Host "::error::There is no part called $Only"; exit 1 }
Write-Host "All $($script:checks) checks passed."
