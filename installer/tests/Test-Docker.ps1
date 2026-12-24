# Tries the Docker side of the installer against a real Docker: the two files compose.yml and .env, and the scripts that
# the installer and Start n8n use with Docker. Everything it makes in Docker is called n8n-test-... and is removed again.
#
# On Windows, run it with Windows PowerShell 5.1, which is what the installer uses on a user's computer:
#   powershell -NoProfile -ExecutionPolicy Bypass -File installer\tests\Test-Docker.ps1
# It also runs with PowerShell 7 on Linux. Without Docker it says so and tests nothing.
# -Only runs one part, for example -Only files. The parts that start n8n itself use the versions in -N8n (about 1 GB each,
# which Docker downloads when they are not there yet).
[CmdletBinding()]
param([string]$Only = '', [string[]]$N8n = @('3.6.8', '2.50.17'))

$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
$installer = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $installer 'scripts'
$templates = Join-Path $installer 'templates'
$id = [guid]::NewGuid().ToString('N').Substring(0, 8)
$prefix = "n8n-test-$id"
$work = Join-Path ([IO.Path]::GetTempPath()) $prefix
$script:problems = @()
$script:checks = 0

# ---------------------------------------------------------------------------
# Running programs and looking at what they said
# ---------------------------------------------------------------------------

# Runs a program. What it wrote to its error output is kept apart.
function Invoke-Program([string]$program, [string[]]$arguments, [string]$in = '') {
    $errorFile = Join-Path $work 'error-output.txt'
    $ErrorActionPreference = 'Continue'
    if ($in) { Push-Location $in }
    try { $lines = @(& $program @arguments 2> $errorFile | ForEach-Object { "$_" }) } finally { if ($in) { Pop-Location } }
    $code = $LASTEXITCODE
    $said = @(Get-Content -Path $errorFile -ErrorAction SilentlyContinue)
    return [pscustomobject]@{ Lines = $lines; Text = ($lines -join "`n"); Errors = ($said -join "`n"); Code = $code }
}
function Invoke-Docker { Invoke-Program 'docker' $args }

# Runs one command line through cmd, as the installer does when a program reads from a file or writes to one: PowerShell
# would change binary data on its way.
function Invoke-Line([string]$line, [string]$in = $work) {
    if ($onWindows) { return Invoke-Program $env:ComSpec @('/S', '/C', "`"$line`"") $in }
    return Invoke-Program 'sh' @('-c', $line) $in
}

function Fail-Check([string]$name, [string]$why) {
    Write-Host "  FAIL  $name`n        $why"
    $script:problems += $name
}
# For what a test needs and could not make.
function Fail-Setup([string]$name, [string]$why) {
    $script:checks++
    Fail-Check $name $why
}
function Check-Same([string]$name, $got, $expected) {
    $script:checks++
    if ("$got" -ceq "$expected") { Write-Host "  ok    $name" }
    else { Fail-Check $name "expected [$expected], got [$got]" }
}
function Check-Like([string]$name, [string]$got, [string]$expected) {
    $script:checks++
    if ($got -cmatch $expected) { Write-Host "  ok    $name" }
    else { Fail-Check $name "expected /$expected/, got [$got]" }
}
function Start-Part([string]$name) {
    if ($Only -and $Only -ne $name) { return $false }
    Write-Host "=== $name"
    return $true
}

New-Item -ItemType Directory -Path $work -Force | Out-Null
try { $compose = Invoke-Docker compose version --short; $engine = Invoke-Docker version --format '{{.Server.Version}}' } catch { $engine = $null }
if (-not $engine -or $engine.Code -ne 0 -or $compose.Code -ne 0) {
    Write-Host 'Docker with Docker Compose was not found or does not answer, so nothing was tested.'
    Remove-Item -Path $work -Recurse -Force
    exit 0
}
Write-Host "Docker $($engine.Text), Docker Compose $($compose.Text)"

# ---------------------------------------------------------------------------
# The files of a Docker install
# ---------------------------------------------------------------------------

# Fills in the @@MARKERS@@ of a template, as the installer does.
function Get-Filled([string]$template, [hashtable]$values) {
    $text = [IO.File]::ReadAllText((Join-Path $templates $template))
    foreach ($key in $values.Keys) { $text = $text.Replace("@@$key@@", [string]$values[$key]) }
    return $text
}

# A folder with compose.yml and .env as a new install with n8n v3 on the usual port has them.
function New-InstallFolder([string]$name, [hashtable]$change = @{}) {
    $values = @{
        PROJECT = "$prefix-$name"; DOCKER_NAME = "$prefix-$name-n8n"; DOCKER_VOLUME = "$prefix-$name-data"; N8N_TAG = $N8n[0]
        HOST_IP = '127.0.0.1'; PORT = 5678; TZ = 'Europe/Berlin'; UNVERIFIED = 'false'; CHECK_UPDATES = 1; CODE_LIMIT = ' (n8n 3 default: 60)'
        RUNNERS_TOKEN = 'ab' * 32; UPDATE_URL = 'https://github.com/kenneth-leander/n8n-windows-community-installer#update-n8n'
    }
    foreach ($key in $change.Keys) { $values[$key] = $change[$key] }
    $dir = Join-Path $work $name
    New-Item -ItemType Directory -Path (Join-Path $dir 'local-files') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir 'compose.yml'), (Get-Filled 'compose.yml' $values))
    [IO.File]::WriteAllText((Join-Path $dir '.env'), (Get-Filled 'compose.env' $values))
    return $dir
}

# What Docker Compose makes of the files in a folder. With $with, environment variables that Windows has.
function Get-Config([string]$dir, [hashtable]$with = @{}) {
    foreach ($key in $with.Keys) { [Environment]::SetEnvironmentVariable($key, $with[$key], 'Process') }
    try { $r = Invoke-Program 'docker' @('compose', 'config', '--format', 'json') $dir }
    finally { foreach ($key in $with.Keys) { [Environment]::SetEnvironmentVariable($key, $null, 'Process') } }
    if ($r.Code -ne 0) { throw "docker compose config: $($r.Errors)" }
    return ConvertFrom-Json $r.Text
}

# The names that Setup and the start and stop scripts take away before every "docker compose" (settings.iss).
function Get-ComposeNames {
    $text = [IO.File]::ReadAllText((Join-Path (Join-Path $installer 'code') 'settings.iss'))
    if ($text -notmatch "(?s)ComposeNames\s*=\s*((?:'[^']*'|\s|\+|#\S+)+);") { return @() }
    return @([regex]::Matches($Matches[1], "'([^']*)'") | ForEach-Object { $_.Groups[1].Value } | ForEach-Object { $_ -split ' ' } | Where-Object { $_ })
}

if (Start-Part 'files') {
    $dir = New-InstallFolder 'files'
    $config = Get-Config $dir
    $n8nPart = $config.services.n8n
    $runners = $config.services.runners
    Check-Same 'the image of n8n' $n8nPart.image "docker.io/n8nio/n8n:$($N8n[0])"
    Check-Same 'the image for Code nodes' $runners.image "ghcr.io/n8n-io/runners:$($N8n[0])"
    Check-Same 'the container has the chosen name' $n8nPart.container_name "$prefix-files-n8n"
    Check-Same 'only the container of n8n has a fixed name' $runners.container_name ''
    Check-Same 'both start with Docker' "$($n8nPart.restart) $($runners.restart)" 'unless-stopped unless-stopped'
    Check-Same 'both get 40 seconds to stop' "$($n8nPart.stop_grace_period) $($runners.stop_grace_period)" '40s 40s'
    Check-Same 'n8n does not wait for the other container, or Code nodes would be cut off when it stops' $n8nPart.depends_on ''
    Check-Same 'the port, for this computer only' "$($n8nPart.ports[0].host_ip) $($n8nPart.ports[0].published) $($n8nPart.ports[0].target)" '127.0.0.1 5678 5678'
    Check-Same 'the volume is the one that is there' "$($config.volumes.n8n_data.name) $($config.volumes.n8n_data.external)" "$prefix-files-data True"
    Check-Same 'the data and the files folder are in n8n' (($n8nPart.volumes | ForEach-Object { "$($_.type) $($_.target)" }) -join ', ') 'volume /home/node/.n8n, bind /home/node/.n8n-files'
    Check-Same 'the files folder is the one next to compose.yml' $n8nPart.volumes[1].source (Join-Path $dir 'local-files')
    Check-Same 'Code nodes run in the other container' $n8nPart.environment.N8N_RUNNERS_MODE 'external'
    Check-Same 'both know the same secret' "$($n8nPart.environment.N8N_RUNNERS_AUTH_TOKEN) $($runners.environment.N8N_RUNNERS_AUTH_TOKEN)" "$('ab' * 32) $('ab' * 32)"
    Check-Same 'the time zone reaches both' "$($n8nPart.environment.GENERIC_TIMEZONE) $($n8nPart.environment.TZ) $($runners.environment.GENERIC_TIMEZONE) $($runners.environment.TZ)" 'Europe/Berlin Europe/Berlin Europe/Berlin Europe/Berlin'
    Check-Same 'the message of n8n about a new version leads to the README' $n8nPart.environment.N8N_VERSION_NOTIFICATIONS_INFO_URL 'https://github.com/kenneth-leander/n8n-windows-community-installer#update-n8n'

    # Every setting that a person adds to .env has to reach n8n, and the ones for Code nodes the other container too.
    $dir = New-InstallFolder 'files-own'
    $file = Join-Path $dir '.env'
    $text = [IO.File]::ReadAllText($file)
    foreach ($name in 'N8N_RUNNERS_TASK_TIMEOUT', 'N8N_RUNNERS_STDLIB_ALLOW', 'EXECUTIONS_DATA_MAX_AGE', 'N8N_WEBHOOK_URL') { $text = $text.Replace("`#$name=", "$name=") }
    [IO.File]::WriteAllText($file, $text + "MY_OWN='a b `$c #d'`r`n")
    $config = Get-Config $dir
    $n8nPart = $config.services.n8n.environment
    $runners = $config.services.runners.environment
    Check-Same 'the lines with a # work without it' "$($n8nPart.N8N_RUNNERS_TASK_TIMEOUT) $($n8nPart.N8N_RUNNERS_STDLIB_ALLOW) $($n8nPart.EXECUTIONS_DATA_MAX_AGE) $($n8nPart.N8N_WEBHOOK_URL)" '300 json,re 336 https://n8n.example.com/'
    Check-Same 'the ones for Code nodes reach the other container' "$($runners.N8N_RUNNERS_TASK_TIMEOUT) $($runners.N8N_RUNNERS_STDLIB_ALLOW) [$($runners.EXECUTIONS_DATA_MAX_AGE)]" '300 json,re []'
    Check-Same 'a setting of one''s own, quoted as the first lines of the file say ("config" writes a $ as $$)' $n8nPart.MY_OWN 'a b $$c #d'

    # n8n's own names for the ports in its container. Without them they are 5678, and 5679 for the container of Code nodes.
    Check-Same 'the other container finds n8n' $config.services.runners.environment.N8N_RUNNERS_TASK_BROKER_URI 'http://n8n:5679'
    [IO.File]::WriteAllText($file, $text + "N8N_PORT=5690`nN8N_RUNNERS_BROKER_PORT=5691`n")
    $config = Get-Config $dir
    Check-Same 'with ports of its own in the container, n8n is still reached' "$($config.services.n8n.ports[0].published) $($config.services.n8n.ports[0].target) $($config.services.runners.environment.N8N_RUNNERS_TASK_BROKER_URI)" '5678 5690 http://n8n:5691'

    # Docker Compose prefers a variable of Windows over the line in .env, so Setup and the scripts take these names away first.
    $names = Get-ComposeNames
    $compose = [IO.File]::ReadAllText((Join-Path $templates 'compose.yml'))
    $used = @([regex]::Matches($compose, '\$\{(\w+)') | ForEach-Object { $_.Groups[1].Value }) + @([regex]::Matches($compose, '(?m)^      (\w+):\r?$') | ForEach-Object { $_.Groups[1].Value })
    $used += 'COMPOSE_FILE', 'COMPOSE_PROJECT_NAME', 'COMPOSE_PROFILES', 'COMPOSE_PATH_SEPARATOR', 'COMPOSE_ENV_FILES', 'COMPOSE_DISABLE_ENV_FILE'
    Check-Same 'the list in settings.iss has every name that Windows could change' (($names | Sort-Object -Unique) -join ' ') (($used | Sort-Object -Unique) -join ' ')
    $changed = Get-Config $dir @{ HOST_PORT = '1234'; TZ = 'Asia/Tokyo' }
    Check-Same 'Windows does win when they are not taken away' "$($changed.services.n8n.ports[0].published) $($changed.services.runners.environment.TZ)" '1234 Asia/Tokyo'
}

# ---------------------------------------------------------------------------
# The settings file of the container for Code nodes
# ---------------------------------------------------------------------------

if (Start-Part 'runners-config') {
    $script = Join-Path $scripts 'runners-config.js'
    $names = 'NODE_FUNCTION_ALLOW_BUILTIN', 'NODE_FUNCTION_ALLOW_EXTERNAL', 'N8N_RUNNERS_STDLIB_ALLOW', 'N8N_RUNNERS_EXTERNAL_ALLOW'
    # What the runners of a file get: the settings that pass from the container, and the fixed ones.
    function Get-Names($runners, [string]$part) {
        ($runners | ForEach-Object { $list = $_.$part; if ($list -is [array]) { $list } else { $list.PSObject.Properties.Name } } | Where-Object { $names -contains $_ }) -join ' '
    }
    foreach ($v in $N8n) {
        $image = "ghcr.io/n8n-io/runners:$v"
        $r = Invoke-Line "docker run --rm -i --network none --entrypoint node $image - < `"$script`""
        Check-Same "${v}: the script ends well" "$($r.Code) $($r.Errors)" '0 '
        $new = ConvertFrom-Json $r.Text
        $old = ConvertFrom-Json (Invoke-Docker run --rm --network none --entrypoint cat $image /etc/n8n-task-runners.json).Text
        Check-Same "${v}: n8n fixes the four names, so they cannot come from .env" (Get-Names $old.'task-runners' 'env-overrides') ($names -join ' ')
        Check-Same "${v}: now none of them is fixed" (Get-Names $new.'task-runners' 'env-overrides') ''
        Check-Same "${v}: now all of them come from .env" (Get-Names $new.'task-runners' 'allowed-env') ($names -join ' ')
        # Everything else is as n8n made it.
        foreach ($runner in $new.'task-runners') { $runner.'allowed-env' = @($runner.'allowed-env' | Where-Object { $names -notcontains $_ }) }
        foreach ($runner in $old.'task-runners') { foreach ($name in $names) { $runner.'env-overrides'.PSObject.Properties.Remove($name) } }
        Check-Same "${v}: nothing else is different" (ConvertTo-Json $new -Depth 9) (ConvertTo-Json $old -Depth 9)
    }
    # A later n8n may arrange the file in another way. It is then used as it is.
    $changed = Join-Path $work 'changed.json'
    $all = $names -join ', '
    foreach ($case in @(
            @('one name is left', '{ "task-runners": [ { "allowed-env": [], "env-overrides": { "NODE_FUNCTION_ALLOW_BUILTIN": "crypto" } } ] }', $all.Replace('NODE_FUNCTION_ALLOW_BUILTIN, ', '')),
            @('no fixed settings', '{ "task-runners": [ { "allowed-env": [] } ] }', $all),
            @('another name for the list', '{ "runners": [] }', $all))) {
        [IO.File]::WriteAllText($changed, $case[1])
        $r = Invoke-Line "docker run --rm -i --network none --entrypoint node -v `"${changed}:/etc/n8n-task-runners.json:ro`" $image - < `"$script`""
        Check-Same "$($case[0]): the file stays as it is" "$($r.Code) $($r.Text)" "3 $($case[1])"
        Check-Same "$($case[0]): the script says which names it did not find" $r.Errors "Settings not found in n8n-task-runners.json: $($case[2]). The file is used without changes."
    }
}

# ---------------------------------------------------------------------------
# The download of both images
# ---------------------------------------------------------------------------

# The program that runs the scripts: the one this script runs in.
$shell = (Get-Process -Id $PID).Path

# Runs a script in a PowerShell of its own, as the installer does. A name without a folder is one of the scripts here.
function Invoke-Script([string]$script, [string[]]$arguments) {
    $flags = @('-NoProfile', '-NonInteractive'); if ($onWindows) { $flags += @('-ExecutionPolicy', 'Bypass') }
    if (-not [IO.Path]::IsPathRooted($script)) { $script = Join-Path $scripts $script }
    return Invoke-Program $shell ($flags + @('-File', $script) + $arguments)
}

# What a script wrote into its answer, as a table "section.key" -> value.
function Read-Answer([string]$file) {
    $table = @{}
    $section = ''
    if (Test-Path -LiteralPath $file) {
        foreach ($line in [IO.File]::ReadAllLines($file)) {
            if ($line -match '^\[(.+)\]$') { $section = $Matches[1] }
            elseif ($line -match '^(\w+)=(.*)$') { $table["$section.$($Matches[1])"] = $Matches[2] }
        }
    }
    return $table
}

# A stand-in for docker. Every rule has Asked (a regular expression for what it is asked), Says (the lines for the error
# output, "@700" waits 700 ms), Prints (the lines for the normal output) and Code. A rule with Once counts one time only.
# Calls lists what it was asked, for "docker compose pull" with the images from the file.
function New-DockerStandIn([string]$name, [object[]]$rules) {
    $dir = Join-Path $work $name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir 'rules.json'), (ConvertTo-Json @($rules) -Depth 5))
    [IO.File]::WriteAllText((Join-Path $dir 'stand-in.ps1'), @'
$line = $args -join ' '
if ($line -match '-f (.+?) -p ') {
    $images = [regex]::Matches([IO.File]::ReadAllText($Matches[1].Trim('"')), 'image: (\S+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object
    $line = ($line -replace '-f .+? -p \S+ ', '') + ' ' + ($images -join ' ')
}
[IO.File]::AppendAllText("$PSScriptRoot/calls.txt", "$line`n")
$rules = @([IO.File]::ReadAllText("$PSScriptRoot/rules.json") | ConvertFrom-Json | ForEach-Object { $_ })
for ($i = 0; $i -lt $rules.Count; $i++) {
    if ($line -cnotmatch $rules[$i].Asked -or (Test-Path "$PSScriptRoot/used-$i")) { continue }
    if ($rules[$i].Once) { [IO.File]::WriteAllText("$PSScriptRoot/used-$i", '') }
    foreach ($text in $rules[$i].Says) { if ($text -match '^@(\d+)$') { Start-Sleep -Milliseconds $Matches[1] } else { [Console]::Error.WriteLine($text) } }
    foreach ($text in $rules[$i].Prints) { [Console]::Out.WriteLine($text) }
    exit $rules[$i].Code
}
[Console]::Error.WriteLine("The stand-in has no answer for: $line")
exit 99
'@)
    if ($onWindows) {
        $path = Join-Path $dir 'docker.cmd'
        [IO.File]::WriteAllText($path, "@`"$shell`" -NoProfile -ExecutionPolicy Bypass -File `"%~dp0stand-in.ps1`" %*`r`n")
    }
    else {
        $path = Join-Path $dir 'docker'
        [IO.File]::WriteAllText($path, "#!/bin/sh`nexec '$shell' -NoProfile -File '$dir/stand-in.ps1' `"`$@`"`n")
        [void](Invoke-Program 'chmod' @('+x', $path))
    }
    return [pscustomobject]@{ Path = $path; Dir = $dir }
}
function Get-Calls($standIn) {
    $file = Join-Path $standIn.Dir 'calls.txt'
    if (-not (Test-Path $file)) { return @() }
    return @([IO.File]::ReadAllLines($file))
}

# A stand-in for Docker Hub.
Add-Type -Path (Join-Path $PSScriptRoot 'WebStandIn.cs')
$web = New-Object WebStandIn
$site = "http://127.0.0.1:$($web.Port)"

if (Start-Part 'pull') {
    $free = New-Object System.Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
    $free.Start(); $nobody = "http://127.0.0.1:$($free.LocalEndpoint.Port)"; $free.Stop()

    # Two small images of 250 and 207 MB. The empty layer e0... is in both, as it is in the real ones.
    $layers = @{
        n8n = @(@('a1a1a1a1a1a1', 100000000), @('b2b2b2b2b2b2', 150000000), @('e0e0e0e0e0e0', 32))
        runners = @(@('c3c3c3c3c3c3', 50000000), @('d4d4d4d4d4d4', 157000000), @('e0e0e0e0e0e0', 32))
        'sandbox-api' = @(, @('a5a5a5a5a5a5', 26000000))
        'sandbox-runner-1' = @(@('a5a5a5a5a5a5', 26000000), @('b6b6b6b6b6b6', 134000000))
        'sandbox-searxng' = @(, @('c7c7c7c7c7c7', 104000000))
    }
    # Docker Hub: the layers of an image. It lists every processor type, and steps without a layer.
    function Add-Sizes([string]$part, [string]$tag, [string]$image = "n8nio/$part") {
        $own = @($layers[$part] | ForEach-Object { @{ digest = "sha256:$($_[0])$('0' * 52)"; size = $_[1]; instruction = 'COPY' } })
        $body = @(
            @{ architecture = 'arm64'; os = 'linux'; layers = @(@{ digest = "sha256:$('9' * 64)"; size = 999000000; instruction = 'COPY' }) },
            @{ architecture = 'amd64'; os = 'linux'; layers = @(@{ size = 0; instruction = 'ENV' }) + $own })
        $web.Add("/v2/repositories/$image/tags/$tag/images", 200, 'application/json', (ConvertTo-Json $body -Depth 6 -Compress), 0)
    }
    # One line as Docker Compose writes it: 5 is what 5.8.1 writes with --progress json, 2.40 the same option in 2.40.3, and
    # plain is 2.24.6, which does not know that option.
    function Get-Line([string]$compose, [string]$image, [string]$part, [string]$id, [string]$text, [long]$current = 0, [long]$total = 0, [string]$why = '') {
        $amounts = ''
        if ($current -or $total) { $amounts = ",`"current`":$current,`"total`":$total,`"percent`":1" }
        if ($current -and -not $total) { $amounts = ",`"current`":$current" }
        if ($compose -eq 'plain') {
            if ($current) { return " $id $text [=====>    ]  $($current / 1000000)MB/$($total / 1000000)MB" }
            if ($id) { return " $id $text " } else { return " $part $text " }
        }
        if ($compose -eq '2.40') {
            if ($why) { $why = ",`"status`":`"$why`"" }
            if ($id) { return "{`"id`":`"$id`",`"parent_id`":`"$part`",`"text`":`"$text`"$amounts}" }
            return "{`"id`":`"$part`",`"text`":`"$text`"$why}"
        }
        if ($why) { $why = ",`"details`":`"$why`"" }
        $status = 'Working'; if ($text -match 'complete|exists|Pulled') { $status = 'Done' }; if ($text -eq 'Error') { $status = 'Error' }
        if ($id) { return "{`"id`":`"$id`",`"parent_id`":`"Image $image`",`"status`":`"$status`",`"text`":`"$text`",`"details`":`"0B`"$amounts}" }
        return "{`"id`":`"Image $image`",`"status`":`"$status`",`"text`":`"$text`"$why}"
    }
    # A download that works: the layers are named, half of each comes, the rest, then they are unpacked.
    function Get-Download([string]$compose, [hashtable]$images, [string[]]$there = @()) {
        $parts = 'n8n', 'runners', 'sandbox-api', 'sandbox-runner-1', 'sandbox-searxng'
        $all = foreach ($part in $parts) { if ($images[$part]) { foreach ($l in $layers[$part]) { , @($images[$part], $part, $l[0], $l[1]) } } }
        foreach ($part in $parts) { if ($images[$part]) { Get-Line $compose $images[$part] $part '' 'Pulling' } }
        foreach ($l in $all) { Get-Line $compose $l[0] $l[1] $l[2] 'Pulling fs layer' }
        foreach ($l in $all) { if ($there -contains $l[2]) { Get-Line $compose $l[0] $l[1] $l[2] 'Already exists' } }
        '@700'
        $new = @($all | Where-Object { $there -notcontains $_[2] })
        foreach ($l in $new) { if ($l[3] -gt 32) { Get-Line $compose $l[0] $l[1] $l[2] 'Downloading' ($l[3] / 2) $l[3] } }
        '@700'
        foreach ($l in $new) { Get-Line $compose $l[0] $l[1] $l[2] 'Download complete' }
        foreach ($l in $new) { if ($l[3] -gt 32) { Get-Line $compose $l[0] $l[1] $l[2] 'Extracting' ($l[3] / 2) $l[3] } }
        '@700'
        foreach ($l in $new) { Get-Line $compose $l[0] $l[1] $l[2] 'Pull complete' }
        foreach ($part in $parts) { if ($images[$part]) { Get-Line $compose $images[$part] $part '' 'Pulled' } }
    }
    # The amounts that have to be shown, in this order. Others may stand between them, because it depends on the moment what
    # has arrived, but no amount may be lower than the one before it.
    function Check-Amounts([string]$name, [string]$got, [string]$expected) {
        $lines = @($got -split '; ')
        $wanted = @($expected -split '; ')
        $found = 0
        $rising = $true
        $last = @{}
        foreach ($line in $lines) {
            if ($found -lt $wanted.Count -and $line -ceq $wanted[$found]) { $found++ }
            $kind = $line -replace '\d+', '#'
            $numbers = @([regex]::Matches($line, '\d+') | ForEach-Object { [int]$_.Value })
            if ($last[$kind]) { for ($i = 0; $i -lt $numbers.Count; $i++) { if ($numbers[$i] -lt $last[$kind][$i]) { $rising = $false } } }
            $last[$kind] = $numbers
        }
        $script:checks++
        if ($found -eq $wanted.Count -and $rising -and $lines[0] -ceq $wanted[0] -and $lines[-1] -ceq $wanted[-1]) { Write-Host "  ok    $name" }
        else { Fail-Check $name "expected [$expected], got [$got]" }
    }
    $hub = 'docker.io/n8nio'
    $git = 'ghcr.io/n8n-io'
    $version = @{ Asked = '^version '; Prints = @('amd64'); Code = 0 }
    function Get-Label([string]$number) { return @{ Asked = '^image inspect .*n8n:'; Prints = @(ConvertTo-Json @(@{ Config = @{ Labels = @{ 'org.opencontainers.image.version' = $number } } }) -Depth 5 -Compress); Code = 0 } }
    $noImage = @{ Asked = '^image inspect '; Says = @('Error response from daemon: No such image'); Code = 1 }
    $renames = @{ Asked = '^(tag|rmi) '; Code = 0 }
    function Invoke-Pull($standIn, [string]$tag, [string]$from = $site, [string[]]$more = @(), [string]$of = '-Version') {
        $answer = Join-Path $standIn.Dir 'answer.ini'
        $r = Invoke-Script 'docker-pull.ps1' (@($of, $tag, '-Answer', $answer, '-HubUrl', $from, '-TimeoutSec', '3', '-DockerPath', $standIn.Path) + $more)
        if ($r.Errors) { Fail-Setup "docker-pull.ps1 $tag wrote to its error output" $r.Errors }
        return [pscustomobject]@{ Lines = $r.Lines; Amounts = (@($r.Lines | Where-Object { $_ -match '\d+ MB|layer \d+' }) -join '; '); Answer = (Read-Answer $answer); Calls = (Get-Calls $standIn) }
    }
    $both = @{ n8n = "$hub/n8n:3.6.8"; runners = "$git/runners:3.6.8" }
    $pullBoth = "$hub/n8n:3.6.8 $git/runners:3.6.8"

    Add-Sizes 'n8n' '3.6.8'; Add-Sizes 'runners' '3.6.8'
    foreach ($compose in '5', '2.40') {
        $docker = New-DockerStandIn "pull-$compose" @($version, @{ Asked = '^compose --progress json pull --ignore-pull-failures '; Says = @(Get-Download $compose $both); Code = 0 }, (Get-Label '3.6.8'))
        $r = Invoke-Pull $docker '3.6.8'
        Check-Amounts "Compose ${compose}: every amount is right, from the first one on" $r.Amounts '0 of 457 MB; 228 of 457 MB; 457 of 457 MB; Extracting: 228 of 457 MB; Extracting: 457 of 457 MB'
        Check-Same "Compose ${compose}: the answer" "$($r.Answer['pull.state']) $($r.Answer['pull.runners']) $($r.Answer['pull.number']) $($r.Answer['pull.problem'])" 'ok 1 3.6.8 '
        Check-Same "Compose ${compose}: both images are downloaded at once" ($r.Calls -like 'compose*' -join '; ') "compose --progress json pull --ignore-pull-failures $pullBoth"
    }

    $docker = New-DockerStandIn 'pull-there' @($version, @{ Asked = '^compose '; Says = @(Get-Download '5' $both @('a1a1a1a1a1a1', 'e0e0e0e0e0e0')); Code = 0 }, (Get-Label '3.6.8'))
    Check-Amounts 'layers that are already there do not count' (Invoke-Pull $docker '3.6.8').Amounts '0 of 357 MB; 178 of 357 MB; 357 of 357 MB; Extracting: 178 of 357 MB; Extracting: 357 of 357 MB'

    # Docker Desktop's newer image store names two more pieces that are not layers, and gives seconds instead of MB while it unpacks.
    $play = foreach ($line in @(Get-Download '5' $both)) {
        if ($line -match 'Extracting') { $line -replace '"current":\d+,"total":\d+,"percent":1', '"current":2' }
        else { $line }
        if ($line -match 'c3c3c3c3c3c3.*Download complete') { $line -replace 'c3c3c3c3c3c3', '5864e364268f' }
    }
    $docker = New-DockerStandIn 'pull-store' @($version, @{ Asked = '^compose '; Says = @($play); Code = 0 }, (Get-Label '3.6.8'))
    Check-Amounts 'the newer image store: unpacking counts the finished layers' (Invoke-Pull $docker '3.6.8').Amounts '0 of 457 MB; 228 of 457 MB; 457 of 457 MB; Extracting: 0 of 457 MB; Extracting: 457 of 457 MB'
    $docker = New-DockerStandIn 'pull-store-silent' @($version, @{ Asked = '^compose '; Says = @($play); Code = 0 }, (Get-Label '3.6.8'))
    $r = Invoke-Pull $docker '3.6.8' $nobody
    Check-Amounts 'Docker Hub does not say how big it is: MB so far, and layers' $r.Amounts '0 MB, layer 0 of 5; 228 MB, layer 0 of 5; 457 MB, layer 5 of 5; Extracting: layer 0 of 5; Extracting: layer 5 of 5'
    Check-Like '... and the log says why' ($r.Lines -join '; ') '(^|; )The download size could not be determined\. Error: 127\.0\.0\.1: .+\.; '

    $unknown = @{ Asked = '^compose --progress json '; Says = @('unsupported --progress value "json"'); Code = 1 }
    $docker = New-DockerStandIn 'pull-plain' @($version, $unknown, @{ Asked = '^compose pull --ignore-pull-failures '; Says = @(Get-Download 'plain' $both); Code = 0 }, (Get-Label '3.6.8'))
    $r = Invoke-Pull $docker '3.6.8'
    Check-Amounts 'an older Docker Compose: the same amounts' $r.Amounts '0 of 457 MB; 228 of 457 MB; 457 of 457 MB; Extracting: 228 of 457 MB; Extracting: 457 of 457 MB'
    Check-Same '... and the answer' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']) $($r.Answer['pull.problem'])" 'ok 1 '

    # One registry does not answer: the image comes from the other one and gets the name from compose.yml.
    $silent = 'Get \"https://ghcr.io/v2/\": dial tcp: lookup ghcr.io: no such host'
    foreach ($compose in '5', '2.40') {
        $first = @(Get-Download $compose @{ n8n = "$hub/n8n:3.6.8" }) + (Get-Line $compose "$git/runners:3.6.8" 'runners' '' 'Error' 0 0 $silent)
        $docker = New-DockerStandIn "pull-other-$compose" @($version, @{ Asked = "^compose .*$git/runners"; Says = $first; Code = 0 },
            @{ Asked = '^compose '; Says = @(Get-Download $compose @{ runners = "$hub/runners:3.6.8" }); Code = 0 }, (Get-Label '3.6.8'), $noImage, $renames)
        $r = Invoke-Pull $docker '3.6.8'
        Check-Same "ghcr.io does not answer (Compose $compose): what is asked for" (($r.Calls | Where-Object { $_ -match '^(compose|tag|rmi)' }) -replace '--progress json pull --ignore-pull-failures ', '' -join '; ') "compose $pullBoth; compose $hub/runners:3.6.8; tag $hub/runners:3.6.8 $git/runners:3.6.8; rmi $hub/runners:3.6.8"
        Check-Same '... the answer' "$($r.Answer['pull.state']) $($r.Answer['pull.runners'])" 'ok 1'
        Check-Like '... the log says why' ($r.Lines -join '; ') 'The task runner image could not be downloaded from ghcr\.io\. Error: Get "https://ghcr\.io/v2/": dial tcp: lookup ghcr\.io: no such host\. Trying docker\.io\.\.\.'
        Check-Like '... the amounts go on where they were' $r.Amounts '250 of 457 MB; .*457 of 457 MB; .*Extracting: 457 of 457 MB$'
    }
    $docker = New-DockerStandIn 'pull-own-name' @($version, @{ Asked = "^compose .*$git/runners"; Says = $first; Code = 0 },
        @{ Asked = '^compose '; Says = @(Get-Download '2.40' @{ runners = "$hub/runners:3.6.8" }); Code = 0 }, (Get-Label '3.6.8'), @{ Asked = '^image inspect '; Prints = @('[{}]'); Code = 0 }, $renames)
    Check-Same 'a name that was there before stays' ((Invoke-Pull $docker '3.6.8').Calls -like 'rmi*' -join '; ') ''

    # The download of a layer fails: Docker Compose then says nothing at all, so plain "docker pull" is asked for the reason.
    $says = @((Get-Line '5' "$hub/n8n:3.6.8" 'n8n' '' 'Pulling'), (Get-Line '5' "$hub/n8n:3.6.8" 'n8n' 'a1a1a1a1a1a1' 'Pulling fs layer'), (Get-Line '5' "$hub/n8n:3.6.8" 'n8n' 'a1a1a1a1a1a1' 'Retrying in 1 second'))
    $broken = @{ Asked = '^pull '; Says = @('Error response from daemon: download failed after attempts=6: connection reset by peer'); Code = 1 }
    $docker = New-DockerStandIn 'pull-silent' @($version, @{ Asked = '^compose '; Says = $says; Code = 0 }, $broken, $noImage)
    $r = Invoke-Pull $docker '3.6.8'
    Check-Same 'nothing works: the reason in the words of Docker' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" 'error: docker.io: download failed after attempts=6: connection reset by peer. ghcr.io: download failed after attempts=6: connection reset by peer.'
    $docker = New-DockerStandIn 'pull-no-reason' @($version, @{ Asked = '^compose '; Says = $says; Code = 0 }, @{ Asked = '^pull '; Code = 1 }, $noImage)
    $r = Invoke-Pull $docker '3.6.8'
    Check-Same '... and Docker gives no reason' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" 'error: docker.io: docker pull failed with exit code 1. ghcr.io: docker pull failed with exit code 1.'
    # Or it works now, or it had worked and Docker Compose has other words for that than those that are known.
    $docker = New-DockerStandIn 'pull-in-the-end' @($version, @{ Asked = '^compose '; Says = $says; Code = 0 }, @{ Asked = "^pull ($hub/n8n|$git/runners)"; Prints = @('Status: Image is up to date'); Code = 0 },
        (Get-Label '3.6.8'), $noImage, $renames)
    $r = Invoke-Pull $docker '3.6.8'
    Check-Same 'plain "docker pull" gets the images: that counts' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']) $($r.Answer['pull.number']) $($r.Answer['pull.problem'])" 'ok 1 3.6.8 '
    Check-Same '... and nothing is asked for twice' ($r.Calls -match '^(pull|tag|rmi)' -join '; ') "pull $hub/n8n:3.6.8; pull $git/runners:3.6.8"
    $docker = New-DockerStandIn 'pull-in-the-end-other' @($version, @{ Asked = '^compose '; Says = $says; Code = 0 }, @{ Asked = "^pull ($hub/runners|$git/n8n)"; Prints = @('Status: Image is up to date'); Code = 0 }, $broken,
        @{ Asked = "^image inspect $git/"; Says = $noImage.Says; Code = 1 }, (Get-Label '3.6.8'), $noImage, $renames)
    $r = Invoke-Pull $docker '3.6.8'
    Check-Same '... from the other registry it gets the name that compose.yml asks for' ($r.Calls -match '^(tag|rmi)' -join '; ') "tag $git/n8n:3.6.8 $hub/n8n:3.6.8; rmi $git/n8n:3.6.8; tag $hub/runners:3.6.8 $git/runners:3.6.8; rmi $hub/runners:3.6.8"

    $docker = New-DockerStandIn 'pull-stopped' @(@{ Asked = '.'; Says = @('Cannot connect to the Docker daemon at npipe:////./pipe/docker_engine. Is the docker daemon running?'); Code = 1 })
    $r = Invoke-Pull $docker '3.6.8'
    Check-Same 'Docker has stopped: said once' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" 'error: Cannot connect to the Docker daemon at npipe:////./pipe/docker_engine. Is the docker daemon running?'
    $r = Invoke-Pull ([pscustomobject]@{ Path = (Join-Path $work 'no-such-docker.exe'); Dir = $docker.Dir }) '3.6.8'
    Check-Like 'Docker cannot be started' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" '^error: .+\.$'

    # A typed version that has no image for Code nodes under the same name.
    $missing = 'manifest unknown'
    Add-Sizes 'n8n' 'next'; Add-Sizes 'runners' '3.7.4'
    $first = @(Get-Download '5' @{ n8n = "$hub/n8n:next" }) + (Get-Line '5' "$git/runners:next" 'runners' '' 'Error' 0 0 $missing)
    $none = @{ Asked = "^compose .*runners:next"; Says = @(Get-Line '5' "$hub/runners:next" 'runners' '' 'Error' 0 0 'manifest for n8nio/runners:next not found: manifest unknown: manifest unknown'); Code = 0 }
    $docker = New-DockerStandIn 'pull-word' @($version, @{ Asked = "^compose .*n8n:next"; Says = $first; Code = 0 }, $none,
        @{ Asked = "^compose .*$git/runners:3.7.4"; Says = @(Get-Download '5' @{ runners = "$git/runners:3.7.4" }); Code = 0 }, (Get-Label '3.7.4'), $noImage, $renames)
    $r = Invoke-Pull $docker 'next'
    Check-Same 'a word as version: the image for Code nodes is the one with the number' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']) $($r.Answer['pull.number'])" 'ok 1 3.7.4'
    Check-Same '... and gets the name that compose.yml asks for' ($r.Calls -like 'tag*' -join '; ') "tag $git/runners:3.7.4 $git/runners:next"
    $docker = New-DockerStandIn 'pull-none' @($version, @{ Asked = "^compose .*n8n:next"; Says = $first; Code = 0 }, $none,
        @{ Asked = "^compose .*runners:3.7.4"; Says = @(Get-Line '5' "$git/runners:3.7.4" 'runners' '' 'Error' 0 0 $missing); Code = 0 }, (Get-Label '3.7.4'), $noImage, $renames)
    $r = Invoke-Pull $docker 'next'
    Check-Same 'a version without an image for Code nodes at all' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']) $($r.Answer['pull.number']) $($r.Answer['pull.problem'])" 'ok 0 3.7.4 '

    # n8n v1 runs its Code nodes itself.
    $docker = New-DockerStandIn 'pull-1' @($version, @{ Asked = '^compose '; Says = @(Get-Download '5' @{ n8n = "$hub/n8n:1.123.4" }); Code = 0 }, (Get-Label '1.123.4'))
    $r = Invoke-Pull $docker '1.123.4'
    Check-Same 'n8n 1 gets no container for Code nodes' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']); $($r.Calls -like 'compose*' -join '; ')" "ok 0; compose --progress json pull --ignore-pull-failures $hub/n8n:1.123.4"
    $docker = New-DockerStandIn 'pull-norunner' @($version, @{ Asked = '^compose '; Says = @(Get-Download '5' @{ n8n = "$hub/n8n:3.6.8" }); Code = 0 }, (Get-Label '3.6.8'))
    $r = Invoke-Pull $docker '3.6.8' $site @('-NoRunner')
    Check-Same '-NoRunner downloads n8n only' "$($r.Answer['pull.state']) $($r.Answer['pull.runners']); $($r.Calls -like 'compose*' -join '; ')" "ok 0; compose --progress json pull --ignore-pull-failures $hub/n8n:3.6.8"
    Check-Amounts '... and counts n8n only' $r.Amounts '0 of 250 MB; 125 of 250 MB; 250 of 250 MB; Extracting: 125 of 250 MB; Extracting: 250 of 250 MB'

    # The sandbox for the n8n Assistant: three images at once. The one for its web search is always the newest.
    Add-Sizes 'sandbox-api' '1.19.0' 'n8nio/n8n-sandbox-service-api'
    Add-Sizes 'sandbox-runner-1' '1.19.0' 'n8nio/n8n-sandbox-service-runner-dind'
    Add-Sizes 'sandbox-searxng' 'latest' 'searxng/searxng'
    $its = { param($n8n, $search) @{ 'sandbox-api' = "$n8n/n8n-sandbox-service-api:1.19.0"; 'sandbox-runner-1' = "$n8n/n8n-sandbox-service-runner-dind:1.19.0"; 'sandbox-searxng' = "$search/searxng/searxng:latest" } }
    $itsNames = { param($images) ($images.Values | Sort-Object) -join ' ' }
    $first = & $its $git 'ghcr.io'
    $second = & $its $hub 'docker.io'
    $docker = New-DockerStandIn 'pull-sandbox' @($version, @{ Asked = '^compose '; Says = @(Get-Download '5' $first); Code = 0 })
    $r = Invoke-Pull $docker '1.19.0' $site @() '-Sandbox'
    Check-Amounts 'the sandbox for the n8n Assistant: every amount is right' $r.Amounts '0 of 264 MB; 132 of 264 MB; 264 of 264 MB; Extracting: 132 of 264 MB; Extracting: 264 of 264 MB'
    Check-Same '... the answer' "$($r.Answer['pull.state']) $($r.Answer['pull.problem'])" 'ok '
    Check-Same '... its three images are downloaded at once, and nothing of n8n' ($r.Calls -like 'compose*' -join '; ') "compose --progress json pull --ignore-pull-failures $(& $itsNames $first)"
    $silentAll = @($first.Keys | ForEach-Object { Get-Line '5' $first[$_] $_ '' 'Error' 0 0 $silent })
    $docker = New-DockerStandIn 'pull-sandbox-other' @($version, @{ Asked = '^compose .*ghcr\.io'; Says = $silentAll; Code = 0 }, @{ Asked = '^compose '; Says = @(Get-Download '5' $second); Code = 0 }, $noImage, $renames)
    $r = Invoke-Pull $docker '1.19.0' $site @() '-Sandbox'
    Check-Same '... ghcr.io does not answer: from Docker Hub, with the names from compose.yml' (($r.Calls -like 'tag*' | Sort-Object) -join '; ') "tag $hub/n8n-sandbox-service-api:1.19.0 $git/n8n-sandbox-service-api:1.19.0; tag $hub/n8n-sandbox-service-runner-dind:1.19.0 $git/n8n-sandbox-service-runner-dind:1.19.0; tag docker.io/searxng/searxng:latest ghcr.io/searxng/searxng:latest"
    Check-Same '... that is as good' "$($r.Answer['pull.state']) $($r.Answer['pull.problem'])" 'ok '
    $silentThere = @($second.Keys | ForEach-Object { Get-Line '5' $second[$_] $_ '' 'Error' 0 0 'toomanyrequests: You have reached your pull rate limit' })
    $docker = New-DockerStandIn 'pull-sandbox-none' @($version, @{ Asked = '^compose .*ghcr\.io'; Says = $silentAll; Code = 0 }, @{ Asked = '^compose '; Says = $silentThere; Code = 0 }, $noImage)
    $r = Invoke-Pull $docker '1.19.0' $site @() '-Sandbox'
    Check-Same '... nothing works: said once, in the words of Docker' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" 'error: ghcr.io: Get "https://ghcr.io/v2/": dial tcp: lookup ghcr.io: no such host. docker.io: toomanyrequests: You have reached your pull rate limit.'
    $r = Invoke-Pull $docker 'a b' $site @() '-Sandbox'
    Check-Same '... this is no version' "$($r.Answer['pull.state']): $($r.Answer['pull.problem'])" 'error: Invalid sandbox version: a b.'
}

# ---------------------------------------------------------------------------
# Does n8n start, and why not (wait-n8n.ps1)
# ---------------------------------------------------------------------------

# The scripts as an install has them in its support folder, with a stand-in for the check for newer versions.
function New-SupportFolder([string]$dir) {
    $support = Join-Path $dir 'support'
    New-Item -ItemType Directory -Path $support -Force | Out-Null
    foreach ($file in 'wait-n8n.ps1', 'wait-sandbox.ps1', 'docker-tag.ps1', 'common.ps1') { Copy-Item (Join-Path $scripts $file) $support }
    Set-Content -Path (Join-Path $support 'check-updates.ps1') -Encoding ascii -Value 'param([string]$Dir)', 'Write-Host "  Check for updates: [$env:N8N_CHECK_UPDATES]"', 'exit 2'
    return $support
}
# Runs wait-n8n.ps1. With -Answer, State has the answer in one line, without the seconds.
function Invoke-Wait([string]$support, [string[]]$arguments, [switch]$Answer) {
    $file = Join-Path $support 'answer.ini'
    if (Test-Path $file) { Remove-Item $file }
    if ($Answer) { $arguments += @('-Answer', $file) }
    if ($arguments -notcontains '-TimeoutSec') { $arguments += @('-TimeoutSec', '60') }
    $r = Invoke-Script (Join-Path $support 'wait-n8n.ps1') $arguments
    if ($r.Errors) { Fail-Setup "wait-n8n.ps1 $arguments wrote to its error output" $r.Errors }
    $a = Read-Answer $file
    return [pscustomobject]@{ Code = $r.Code; Text = $r.Text; Answer = $a; State = "$($r.Code) $($a['start.state']) [$($a['start.reason'])] [$($a['start.last'])]" }
}
$badKey = 'Mismatching encryption keys. The encryption key in the settings file /home/node/.n8n/config does not match the N8N_ENCRYPTION_KEY env var. Please make sure both keys match.'
$badFile = "Failed to load config: failed to parse config file at /etc/n8n-task-runners.json: invalid character ',' looking for beginning of value"
$esc = [string][char]27

if (Start-Part 'reason') {
    $support = New-SupportFolder (Join-Path $work 'reason')
    $log = Join-Path $support 'log.txt'
    $free = New-Object System.Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
    $free.Start(); $nobody = "http://127.0.0.1:$($free.LocalEndpoint.Port)"; $free.Stop()
    # A program that has ended. n8n without Docker is such a program.
    $ended = Start-Process -FilePath $shell -ArgumentList '-NoProfile', '-Command', 'exit' -PassThru
    $ended.WaitForExit()
    function Get-Reason([string[]]$lines) {
        [IO.File]::WriteAllText($log, ($lines -join "`n"))
        (Invoke-Wait $support @('-Url', $nobody, '-ProcessId', $ended.Id, '-Log', $log) -Answer).State
    }
    # What n8n version 3.6.8 wrote on 22 December 2026, without most of the lines that begin with a space.
    $missing = 'Missing auth token. When `N8N_RUNNERS_MODE` is `external`, it is required to set `N8N_RUNNERS_AUTH_TOKEN`. Its value should be a shared secret between the main instance and the launcher.'
    Check-Same 'another key than the one of the data' (Get-Reason 'Error: Failed to load command "start"', "UserError: $badKey", '    at InstanceSettings.loadOrCreate (/usr/local/lib/node_modules/n8n/instance-settings.ts:359:11) {', "  level: 'info',", '}') "3 failed [$badKey] []"
    Check-Same 'the secret for Code nodes is missing' (Get-Reason 'Last session crashed', 'Initializing n8n process', 'n8n ready on ::, port 5678', "Error: $missing", '    at MissingAuthTokenError (/usr/local/lib/node_modules/n8n/missing-auth-token.error.ts:3:1)', 'Exiting due to an error.', 'Error: Exiting due to an error.', '    at Start.exitWithCrash (/usr/local/lib/node_modules/n8n/base-command.ts:252:43)', '', $missing, "Error: $missing", '    at new Start', '') "3 failed [$missing] []"
    Check-Same 'the database is damaged' (Get-Reason 'Initial database connection attempt 5 failed: SQLITE_CORRUPT: database disk image is malformed. Retrying in 16000ms', 'There was an error initializing DB', 'Error: There was an error initializing DB', '', 'SQLITE_CORRUPT: database disk image is malformed', 'Error: SQLITE_CORRUPT: database disk image is malformed', "--> in Database#run('PRAGMA journal_mode = WAL', [Function (anonymous)])", '    at Database.<anonymous>', '') '3 failed [SQLITE_CORRUPT: database disk image is malformed] []'
    Check-Same 'no line with Error: the last one that does not begin with a space' (Get-Reason 'Initializing n8n process', "n8n's port 5678 is already in use. Do you have another instance of n8n running already?", '    a line that belongs to it', '') "3 failed [n8n's port 5678 is already in use. Do you have another instance of n8n running already?] []"
    Check-Same 'the container for Code nodes writes the time, the kind and colours in front' (Get-Reason "2026/12/22 08:34:56 ${esc}[34mINFO  Starting launcher's health check server at port 5680${esc}[0m", "2026/12/22 08:34:57 ${esc}[31mERROR $badFile${esc}[0m") "3 failed [$badFile] []"
    Check-Same 'it says nothing at all' (Get-Reason '') '3 failed [] []'
    Remove-Item $log
    Check-Same 'there is no log' (Invoke-Wait $support @('-Url', $nobody, '-ProcessId', $ended.Id, '-Log', $log) -Answer).State '3 failed [] []'

    # n8n still writes into its log, and has it open.
    $open = [IO.File]::Open($log, 'Create', 'Write', 'ReadWrite')
    $line = [Text.Encoding]::UTF8.GetBytes("Starting migration AddProjects`n    1 of 2`n"); $open.Write($line, 0, $line.Length); $open.Flush()
    Check-Same 'it runs but does not answer: the last line of its log' (Invoke-Wait $support @('-Url', $nobody, '-ProcessId', $PID, '-Log', $log, '-TimeoutSec', '3') -Answer).State '1 late [] [Starting migration AddProjects]'
    $open.Close()

    $words = ". '$(Join-Path $support 'common.ps1')'; @((Format-Seconds 0), (Format-Seconds 1), (Format-Seconds 1.6), (Format-Seconds 14)) -join ', '"
    Check-Same 'how long it has been waiting' "$(& $shell -NoProfile -Command $words 2>&1)" '0 seconds, 1 second, 2 seconds, 14 seconds'
}

if (Start-Part 'wait') {
    # Small programs in the place of n8n and of the program for Code nodes, in the containers that compose.yml makes.
    $serve = "require('http').createServer((q, r) => { r.statusCode = q.url === '/healthz/readiness' ? 200 : 404; r.end() }).listen(5678, '0.0.0.0');"
    $stay = 'setInterval(() => {}, 1000);'
    $fail = "console.log('Initializing n8n process'); console.error('UserError: $badKey'); console.error('    at one'); process.exit(1);"
    $failRunner = "console.error('2026/12/22 08:34:57 \x1b[31mERROR ' + `"$badFile`" + '\x1b[0m'); process.exit(1);"
    # Ends four times before it does what comes after this. The file stays in the container when Docker starts it again.
    $four = "const fs = require('fs'); let n = 0; try { n = +fs.readFileSync('/tmp/n') } catch {} fs.writeFileSync('/tmp/n', '' + (n + 1)); if (n < 4) { console.error('Error: old trouble'); process.exit(1) } "
    $free = New-Object System.Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
    $free.Start(); $port = $free.LocalEndpoint.Port; $free.Stop()
    $made = @()
    function New-Containers([string]$name, [string]$n8nCode, [string]$runnerCode, [string]$more = '', [string[]]$settings = @()) {
        $dir = New-InstallFolder $name @{ PORT = $port; CHECK_UPDATES = 0 }
        foreach ($setting in $settings) { [IO.File]::AppendAllText((Join-Path $dir '.env'), "$setting`n") }
        $part = { param($code) "    image: docker.io/n8nio/n8n:$($N8n[0])`n    entrypoint: [node, -e]`n    command: [$(ConvertTo-Json $code.Replace('$', '$$'))]`n    stop_grace_period: 1s`n" }
        [IO.File]::WriteAllText((Join-Path $dir 'n8n-task-runners.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $dir 'compose.override.yml'), "services:`n  n8n:`n$(& $part $n8nCode)$more  runners:`n$(& $part $runnerCode)")
        [void](Invoke-Docker volume create "$prefix-$name-data")
        $r = Invoke-Program 'docker' @('compose', 'up', '-d', '--quiet-pull') $dir
        if ($r.Code -ne 0) { Fail-Setup "$name does not come up" $r.Errors }
        return [pscustomobject]@{ Dir = $dir; Support = (New-SupportFolder $dir); Name = "$prefix-$name" }
    }
    function Remove-Containers($made) {
        [void](Invoke-Program 'docker' @('compose', 'down', '-t', '0') $made.Dir)
        [void](Invoke-Docker volume rm "$($made.Name)-data")
    }

    $c = New-Containers 'good' $serve $stay
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer
    Check-Same 'both run: ready' $r.State '0 ready [] []'
    Check-Like 'both run: how long it took' $r.Answer['start.seconds'] '^\d+$'
    # The address is the one that the container has, not one that somebody has written into .env since.
    $file = Join-Path $c.Dir '.env'
    [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).Replace("HOST_PORT=$port", 'HOST_PORT=1'))
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-CheckUpdates', $c.Dir)
    Check-Like 'in the window: where it opens' $r.Text "(?m)^  Address: http://localhost:$port\r?\n  The web browser opens when n8n is ready\.\r?$"
    Check-Same 'in the window: the check for updates gets the setting of the container' "$($r.Code) $(@($r.Text -split "`n")[-1])" '2   Check for updates: [0]'
    [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).Replace('HOST_PORT=1', "HOST_PORT=$port"))
    foreach ($service in 'n8n', 'n8n', 'n8n', 'runners') {
        [void](Invoke-Program 'docker' @('compose', 'run', '-T', '--entrypoint', 'node', $service, '-e', 'process.exit(1)') $c.Dir)
    }
    Check-Same 'what "docker compose run" has left behind does not count' (Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State '0 ready [] []'
    # ("docker compose down" does not take those away.)
    [void](Invoke-Program 'docker' (@('rm', '-f') + (Invoke-Docker ps -a -q --filter "label=com.docker.compose.project.working_dir=$($c.Dir)").Lines))
    Remove-Containers $c

    $c = New-Containers 'key' $fail $stay
    Check-Same 'n8n ends each time: it cannot start, and why' (Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State "3 failed [$badKey] []"
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-CheckUpdates', $c.Dir)
    Check-Like 'in the window: why it cannot start' "$($r.Code) $($r.Text)" "(?s)^3 .*  n8n could not be started\. Error: $([regex]::Escape($badKey))\r?\n  If a setting was changed recently, .*  Container log: docker logs $prefix-key-n8n$"
    Remove-Containers $c

    $c = New-Containers 'code-nodes' $serve $failRunner
    Check-Same 'only the container for Code nodes ends each time' (Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State "4 runners [$badFile] []"
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-CheckUpdates', $c.Dir)
    Check-Like 'in the window: why Code nodes do not work' "$($r.Code) $($r.Text)" "(?s)^4 .*  n8n is running, but the task runner container could not be started\. Code nodes are not available\. Error: $([regex]::Escape($badFile))\r?\n.*docker logs $prefix-code-nodes-runners-1\r?\n.*Check for updates"
    Remove-Containers $c

    # Both had trouble before, and Docker keeps the count of that.
    $c = New-Containers 'before' ($four + $serve) ($four + $stay)
    $counts = ''
    for ($i = 0; $i -lt 30 -and $counts -ne '4 4'; $i++) {
        Start-Sleep -Seconds 1
        $counts = (Invoke-Docker inspect --format '{{.RestartCount}}' "$prefix-before-n8n" "$prefix-before-runners-1").Lines -join ' '
    }
    Check-Same 'trouble from before does not count when it runs now' "$counts $((Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State)" '4 4 0 ready [] []'
    Remove-Containers $c

    $c = New-Containers 'silent' ("console.log('Starting migration AddProjects'); console.log('    1 of 2'); " + $stay) $stay
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-TimeoutSec', '5') -Answer
    Check-Same 'n8n runs but does not answer' $r.State '1 late [] [Starting migration AddProjects]'
    Check-Same 'nothing is printed for Setup' $r.Text ''
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-TimeoutSec', '5')
    Check-Like 'in the window: it did not answer in time' "$($r.Code) $($r.Text)" "(?s)^1 .*  n8n did not respond within 5 seconds\.\r?\n  Container log: docker logs $prefix-silent-n8n$"
    Remove-Containers $c

    # Without "restart" a container that has ended stays that way, so there is nothing to wait for.
    $c = New-Containers 'once' $fail $stay "    restart: 'no'`n"
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer
    Check-Same 'n8n has ended for good' $r.State "3 failed [$badKey] []"
    Remove-Containers $c

    # An install without the container for Code nodes: n8n runs them itself.
    $c = New-Containers 'alone' $serve $stay
    $file = Join-Path $c.Dir 'compose.override.yml'
    [void](Invoke-Docker rm -f "$prefix-alone-runners-1")
    Check-Same 'without a container for Code nodes' (Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State '0 ready [] []'
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir, '-DockerPath', (Join-Path $work 'no-such-docker.exe')) -Answer
    Check-Like 'Docker cannot be asked' $r.State '^3 failed \[.+\] \[\]$'
    Remove-Containers $c
    Check-Same 'there is no container' (Invoke-Wait $c.Support @('-Compose', $c.Dir) -Answer).State '3 failed [The n8n container was not found.] []'

    # Settings of n8n itself that change where it answers.
    $c = New-Containers 'own-port' $serve.Replace('5678', '8080').Replace('healthz', 'alive') $stay '' @('N8N_PORT=8080', 'N8N_ENDPOINT_HEALTH=alive')
    $r = Invoke-Wait $c.Support @('-Compose', $c.Dir)
    Check-Like 'n8n has a port and a health page of its own' "$($r.Code) $($r.Text)" "^0   Address: http://localhost:$port\r?\n  The web browser opens when n8n is ready\.\s*`$"
    Remove-Containers $c
    # (n8n only answers with https when it has all three settings. A proxy in front of it needs only the first.)
    $key = [Security.Cryptography.RSA]::Create(2048)
    $request = New-Object Security.Cryptography.X509Certificates.CertificateRequest 'CN=n8n.example.com', $key, 'SHA256', ([Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $itself = $request.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1), [DateTimeOffset]::Now.AddDays(1))
    $secure = $serve.Replace("require('http').createServer(", "require('https').createServer({ pfx: Buffer.from('$([Convert]::ToBase64String($itself.Export('Pfx')))', 'base64') }, ")
    foreach ($code in $secure, $serve) {
        $settings = @('N8N_PROTOCOL=https') + $(if ($code -eq $secure) { 'N8N_SSL_KEY=/files/key.pem', 'N8N_SSL_CERT=/files/cert.pem' })
        $c = New-Containers 'https' $code $stay '' $settings
        $r = Invoke-Wait $c.Support @('-Compose', $c.Dir)
        Check-Like "n8n with N8N_PROTOCOL=https $(if ($code -eq $secure) { 'and a certificate' } else { 'behind a proxy' })" "$($r.Code) $($r.Text)" "^0   Address: $(if ($code -eq $secure) { 'https' } else { 'http' })://localhost:$port\r?\n  The web browser opens when n8n is ready\.\s*`$"
        Remove-Containers $c
    }

    # An n8n from before version 0.3.2 is one container without Docker Compose. One that somebody made may have no port for Windows.
    $plain = "$prefix-plain"
    $old = "require('http').createServer((q, r) => { r.statusCode = q.url === '/healthz' ? 200 : 404; r.end() }).listen(5678, '0.0.0.0');"
    foreach ($case in @('usual', $serve, 'ready'), @('it fails', $fail, 'failed'), @('no port', $serve, 'ready'), @('any free port', $serve, 'ready'),
        @('no port, n8n without a readiness page', $old, 'ready'), @('no port, it does not answer', "console.log('Starting'); $stay", 'late')) {
        $ports = if ($case[0] -match '^no port') { @() } elseif ($case[0] -match 'any') { '-p', '5678' } else { '-p', "127.0.0.1:${port}:5678" }
        $r = Invoke-Program 'docker' (@('run', '-d', '--name', $plain, '--restart', 'unless-stopped') + $ports + @('--entrypoint', 'node', "docker.io/n8nio/n8n:$($N8n[0])", '-e', $case[1]))
        if ($r.Code -ne 0) { Fail-Setup "$plain does not come up" $r.Errors }
        $wanted = switch ($case[2]) { 'ready' { '0 ready [] []' } 'failed' { "3 failed [$badKey] []" } 'late' { '1 late [] [Starting]' } }
        Check-Same "a container without Docker Compose: $($case[0])" (Invoke-Wait $c.Support @('-ContainerName', $plain, '-TimeoutSec', '20') -Answer).State $wanted
        [void](Invoke-Docker rm -f $plain)
    }
    Check-Like 'there is no container of that name' (Invoke-Wait $c.Support @('-ContainerName', $plain) -Answer).State "^3 failed \[.*$plain.*\] \[\]$"
}

# ---------------------------------------------------------------------------
# The sandbox for the n8n Assistant: its parts in compose.yml, its lines in .env, and wait-sandbox.ps1
# ---------------------------------------------------------------------------

if (Start-Part 'sandbox') {
    # What Setup adds to .env, with another secret in each place.
    function Add-SandboxLines([string]$dir) {
        $script:secrets = 0
        $lines = [regex]::Replace((Get-Filled 'sandbox.env' @{ VERSION = '1.19.0' }), '@@SECRET@@', { $script:secrets++; "$script:secrets" * 64 })
        $file = Join-Path $dir '.env'
        [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file) + "`n" + $lines)
    }
    $its = 'sandbox-api', 'sandbox-certs', 'sandbox-runner-1', 'sandbox-searxng'
    $dir = New-InstallFolder 'sandbox'
    $without = Get-Config $dir
    Check-Same 'without its lines in .env nothing of it runs' (($without.services.PSObject.Properties.Name | Sort-Object) -join ' ') 'n8n runners'
    Add-SandboxLines $dir
    $config = Get-Config $dir
    $parts = $config.services
    Check-Same 'with them it does' (($parts.PSObject.Properties.Name | Sort-Object) -join ' ') "n8n runners $($its -join ' ')"
    Check-Same 'the images' (($its | ForEach-Object { $parts.$_.image }) -join ' ') ('ghcr.io/n8n-io/n8n-sandbox-service-api:1.19.0 ghcr.io/n8n-io/n8n-sandbox-service-api:1.19.0 ' +
        'ghcr.io/n8n-io/n8n-sandbox-service-runner-dind:1.19.0 ghcr.io/searxng/searxng:latest')
    Check-Same 'the image that it downloads itself has the same version' $parts.'sandbox-runner-1'.environment.SANDBOX_RUNNER_DOCKER_SANDBOX_IMAGE 'ghcr.io/n8n-io/n8n-sandbox-service-sandbox:1.19.0'
    Check-Same 'nothing of it can be reached from this computer or from the network' (($its | ForEach-Object { $parts.$_.ports; $parts.$_.network_mode }) -join '') ''
    $api = $parts.'sandbox-api'.environment
    $runner = $parts.'sandbox-runner-1'.environment
    $of = $parts.n8n.environment
    Check-Same 'n8n and the sandbox know the same key' "$($of.N8N_SANDBOX_SERVICE_API_KEY) $($api.SANDBOX_API_KEYS)" "$('1' * 64) $('1' * 64)"
    Check-Same 'its two parts know the same secrets' "$($runner.SANDBOX_RUNNER_REGISTRATION_TOKEN) $($runner.SANDBOX_RUNNER_API_KEYS)" "$($api.SANDBOX_API_RUNNER_REGISTRATION_TOKEN) $($api.SANDBOX_API_RUNNER_API_KEY)"
    Check-Same 'the secret of the web search' $parts.'sandbox-searxng'.environment.SEARXNG_SECRET ('4' * 64)
    Check-Same 'n8n uses both' "$($of.N8N_INSTANCE_AI_SANDBOX_ENABLED) $($of.N8N_INSTANCE_AI_SANDBOX_PROVIDER) $($of.N8N_SANDBOX_SERVICE_URL) $($of.N8N_INSTANCE_AI_SEARXNG_URL)" 'true n8n-sandbox http://sandbox-api:8080 http://sandbox-searxng:8080'
    Check-Same 'n8n does not wait for it' $parts.n8n.depends_on ''
    # The runner looks for the other part again and again, so it can start before that answers, and nobody waits for it.
    Check-Same 'Docker Compose waits only for the certificates' (($its | ForEach-Object { "$_ $($parts.$_.depends_on.PSObject.Properties | ForEach-Object { "$($_.Name) $($_.Value.condition)" })".Trim() }) -join '; ') `
        'sandbox-api sandbox-certs service_completed_successfully; sandbox-certs; sandbox-runner-1 sandbox-api service_started; sandbox-searxng'
    Check-Same 'nothing else of n8n is different' (ConvertTo-Json $parts.n8n.volumes -Depth 5) (ConvertTo-Json $without.services.n8n.volumes -Depth 5)

    # Small programs in the place of its parts.
    $stay = 'setInterval(() => {}, 1000);'
    $answers = { param([string]$healthy) "const start = Date.now(); require('http').createServer((q, r) => { if (q.url !== '/admin/runners' || q.headers['x-api-key'] !== process.env.SANDBOX_API_KEYS) { r.statusCode = 401; return r.end('no') } " +
        "r.end(JSON.stringify({ runners: [{ id: 'runner-1', healthy: $healthy }] })) }).listen(8080, '0.0.0.0');" }
    $searches = "require('http').createServer((q, r) => r.end(q.url === '/healthz' ? 'OK' : 'no')).listen(8080, '0.0.0.0');"
    # What its runner writes when it could not download its image: every 300 ms, with n as the count.
    $pullFails = { param([string]$n) "let i = 0; setInterval(() => { i++; console.log(JSON.stringify({ time: new Date(), level: 'WARN', msg: 'sandbox image pull failed, retrying', attempt: $n, retry_in: 5e9, " +
        "error: 'docker pull ghcr.io/n8n-io/n8n-sandbox-service-sandbox:1.19.0: Error response from daemon: failed to do request: Head `"https://ghcr.io/v2/`": dial tcp: lookup ghcr.io: no such host: exit status 1' })) }, 300);" }
    $said = 'failed to do request: Head "https://ghcr.io/v2/": dial tcp: lookup ghcr.io: no such host'
    # Writes six files of one MB, one every two seconds, where the Docker inside the runner keeps what it downloads.
    $downloads = "const fs = require('fs'), dir = '/var/lib/docker/containerd/daemon/io.containerd.content.v1.content'; fs.mkdirSync(dir, { recursive: true }); let n = 0; " +
        "setInterval(() => { if (n < 6) fs.writeFileSync(dir + '/' + n++, Buffer.alloc(1000000, 1)) }, 2000);"
    $web.Add('/v2/repositories/n8nio/n8n-sandbox-service-sandbox/tags/1.19.0/images', 200, 'application/json', (ConvertTo-Json -Depth 6 -Compress @(
                @{ architecture = 'arm64'; os = 'linux'; layers = @(@{ digest = "sha256:$('9' * 64)"; size = 999000000 }) },
                @{ architecture = 'amd64'; os = 'linux'; layers = @(@{ size = 0; instruction = 'ENV' }, @{ digest = "sha256:$('1' * 64)"; size = 4000000 }, @{ digest = "sha256:$('2' * 64)"; size = 2000000 }) })), 0)
    function New-Sandbox([string]$name, [string]$api, [string]$runner, [string]$search = $searches) {
        $dir = New-InstallFolder $name @{ PORT = 0; CHECK_UPDATES = 0 }
        Add-SandboxLines $dir
        $part = { param($service, $code) "  ${service}:`n    image: docker.io/n8nio/n8n:$($N8n[0])`n    user: '0:0'`n    entrypoint: [node, -e]`n    command: [$(ConvertTo-Json $code.Replace('$', '$$'))]`n    stop_grace_period: 1s`n" }
        foreach ($file in 'n8n-task-runners.json', 'searxng-settings.yml') { [IO.File]::WriteAllText((Join-Path $dir $file), '{}') }
        [IO.File]::WriteAllText((Join-Path $dir 'compose.override.yml'), "services:`n$(& $part 'n8n' $stay)$(& $part 'runners' $stay)$(& $part 'sandbox-certs' 'process.exit(0)')" +
            "$(& $part 'sandbox-api' $api)    healthcheck:`n      test: [CMD, 'true']`n      interval: 1s`n$(& $part 'sandbox-runner-1' $runner)    privileged: false`n$(& $part 'sandbox-searxng' $search)")
        [void](Invoke-Docker volume create "$prefix-$name-data")
        $r = Invoke-Program 'docker' @('compose', 'up', '-d', '--quiet-pull') $dir
        if ($r.Code -ne 0) { Fail-Setup "$name does not come up" $r.Errors }
        return [pscustomobject]@{ Dir = $dir; Support = (New-SupportFolder $dir); Name = "$prefix-$name" }
    }
    function Remove-Sandbox($made) {
        [void](Invoke-Program 'docker' @('compose', 'down', '-t', '0', '-v') $made.Dir)
        [void](Invoke-Docker volume rm "$($made.Name)-data")
    }
    # Runs wait-sandbox.ps1. With -Answer, State has the answer in one line.
    function Invoke-WaitSandbox($made, [string[]]$more = @(), [switch]$Answer) {
        $file = Join-Path $made.Support 'sandbox.ini'
        $arguments = @('-Compose', $made.Dir, '-HubUrl', $site) + $more
        if ($Answer) { $arguments += @('-Answer', $file) }
        $r = Invoke-Script (Join-Path $made.Support 'wait-sandbox.ps1') $arguments
        if ($r.Errors) { Fail-Setup "wait-sandbox.ps1 $arguments wrote to its error output" $r.Errors }
        $a = Read-Answer $file
        return [pscustomobject]@{ Code = $r.Code; Text = $r.Text; Lines = $r.Lines; State = "$($r.Code) $($a['sandbox.state']) [$($a['sandbox.reason'])]" }
    }

    $c = New-Sandbox 'sandbox-good' (& $answers 'true') $stay
    Check-Same 'it runs' (Invoke-WaitSandbox $c -Answer).State '0 ready []'
    $r = Invoke-WaitSandbox $c
    Check-Same 'in the window: then there is nothing to say' "$($r.Code) [$($r.Text)]" '0 []'
    Check-Same 'nothing is asked on the internet for that' ($web.Asked -like '*sandbox-service-sandbox*' -join '; ') ''
    Remove-Sandbox $c

    foreach ($window in $false, $true) {
        $c = New-Sandbox 'sandbox-first' (& $answers 'Date.now() - start > 16000') $downloads
        $r = Invoke-WaitSandbox $c -Answer:(-not $window)
        $amounts = @([regex]::Matches($r.Text, '(\d+) of 6 MB') | ForEach-Object { [int]$_.Groups[1].Value })
        $rising = "$amounts" -eq "$($amounts | Sort-Object)" -and $amounts.Count -ge 2 -and $amounts[-1] -eq 6
        Check-Same "the first time it downloads its own image$(if ($window) { ', in the window' }): how far that is" "$($r.Code) $rising" '0 True'
        if (-not $rising) { Write-Host "        $($r.Text)" }
        if ($window) { Check-Like '... and what it is' $r.Text 'Downloading the n8n Assistant sandbox: \d of 6 MB' }
        else { Check-Same '... every line can be shown by Setup' (@($r.Lines | Where-Object { $_ -notmatch '^\d+ of 6 MB$' }) -join '; ') '' }
        Remove-Sandbox $c
    }

    $c = New-Sandbox 'sandbox-offline' (& $answers 'false') (& $pullFails 'i')
    Check-Same 'its image cannot be downloaded: why' (Invoke-WaitSandbox $c -Answer).State "3 failed [$said]"
    $r = Invoke-WaitSandbox $c
    Check-Like 'in the window: why, and where to look' "$($r.Code) $($r.Text)" ("(?s)^3 .*  The n8n Assistant sandbox is not running\. n8n is not affected\. Error: $([regex]::Escape($said))\r?\n" +
        "  Container log: docker logs $prefix-sandbox-offline-sandbox-runner-1-1`$")
    Remove-Sandbox $c

    # The runner tries it again by itself, so one or two times are no reason to give up.
    $c = New-Sandbox 'sandbox-short' (& $answers 'Date.now() - start > 9000') (& $pullFails '1 + i % 2')
    Check-Same 'a download that works at the third try' (Invoke-WaitSandbox $c -Answer).State '0 ready []'
    Remove-Sandbox $c
    # It could not download it all night, and now it has it.
    $c = New-Sandbox 'sandbox-before' (& $answers 'Date.now() - start > 9000') "$((& $pullFails '57').Replace('setInterval', 'setTimeout')) $stay"
    Start-Sleep -Seconds 1
    Check-Same 'trouble from before does not count' (Invoke-WaitSandbox $c -Answer).State '0 ready []'
    Remove-Sandbox $c

    $ends = "setTimeout(() => { console.log(JSON.stringify({ level: 'INFO', msg: 'server listening' })); console.log(JSON.stringify({ level: 'ERROR', msg: 'failed to load api config', error: 'SANDBOX_API_KEYS must be set' })); process.exit(1) }, 2500);"
    $c = New-Sandbox 'sandbox-ends' "$(& $answers 'false') $ends" $stay
    Check-Same 'a part of it ends each time: why' (Invoke-WaitSandbox $c -Answer).State '3 failed [failed to load api config: SANDBOX_API_KEYS must be set]'
    Remove-Sandbox $c
    $c = New-Sandbox 'sandbox-search' (& $answers 'true') $stay "console.error('Traceback (most recent call last):'); console.error('  File `"x.py`", line 1'); console.error('RuntimeError: Address family not supported by protocol (os error 97)'); process.exit(1)"
    Check-Same 'its web search ends each time: why' (Invoke-WaitSandbox $c -Answer).State '3 failed [RuntimeError: Address family not supported by protocol (os error 97)]'
    Remove-Sandbox $c

    $c = New-Sandbox 'sandbox-silent' (& $answers 'false') $stay
    $r = Invoke-WaitSandbox $c @('-TimeoutSec', '5') -Answer
    Check-Same 'nothing happens' $r.State '1 late [The sandbox has not responded for 5 seconds.]'
    Check-Same '... nothing is printed for Setup' $r.Text ''
    $r = Invoke-WaitSandbox $c @('-TimeoutSec', '5')
    Check-Like '... in the window' "$($r.Code) $($r.Text)" "(?s)^1 .*  The n8n Assistant sandbox is not running\. n8n is not affected\. The sandbox has not responded for 5 seconds\.\r?\n  Container log: docker logs $prefix-sandbox-silent-sandbox-runner-1-1`$"
    Remove-Sandbox $c
    Check-Same 'there is no sandbox' (Invoke-WaitSandbox $c -Answer).State '3 failed [The container of the n8n Assistant sandbox was not found.]'
    $c = New-Sandbox 'sandbox-no-search' (& $answers 'true') $stay $stay
    Check-Same 'only its web search does not answer' (Invoke-WaitSandbox $c @('-TimeoutSec', '5') -Answer).State '1 late [The web search service has not responded for 5 seconds.]'
    Check-Like 'Docker cannot be asked' (Invoke-WaitSandbox $c @('-DockerPath', (Join-Path $work 'no-such-docker.exe')) -Answer).State '^3 failed \[.+\]$'
    Remove-Sandbox $c
}

# ---------------------------------------------------------------------------
# Names that are free, and the version of data that is there (docker-names.ps1, data-version.js)
# ---------------------------------------------------------------------------

# Runs a shell command on the files of a volume, which are under /data.
function Edit-Volume([string]$volume, [string]$command) {
    $r = Invoke-Docker run --rm --network none --user 0 -v "${volume}:/data" --entrypoint sh "docker.io/n8nio/n8n:$($N8n[0])" -c $command
    if ($r.Code -ne 0) { Fail-Setup "the volume $volume" $r.Errors }
}

if (Start-Part 'names') {
    $image = "docker.io/n8nio/n8n:$($N8n[0])"
    $tags = "docker.n8n.io/n8nio/n8n:$prefix", "n8nio/n8n:$prefix", "ghcr.io/n8n-io/n8n:$prefix", "$prefix/n8n:1"
    $elsewhere = Join-Path $work 'elsewhere'
    # What docker-names.ps1 says, on one line for each thing.
    function Get-Names([string]$container, [string]$volume, [string]$dir = $elsewhere, [string[]]$more = @()) {
        $file = Join-Path $work 'names.ini'
        if (Test-Path $file) { Remove-Item $file }
        $r = Invoke-Script 'docker-names.ps1' (@('-Container', $container, '-Volume', $volume, '-Dir', $dir, '-Answer', $file) + $more)
        $a = Read-Answer $file
        return [pscustomobject]@{
            State = "$($r.Code) $($a['names.state'])$(if ($r.Errors) { ' ' + $r.Errors })"; Problem = $a['names.problem']
            Container = "$($a['container.state']) [$($a['container.image'])] $($a['container.next'])".Trim()
            Volume = "$($a['volume.state']) [$($a['volume.by'])] $($a['volume.next'])$($a['names.problem'])".Trim(); Size = $a['volume.size']
            Project = $a['project.name']
        }
    }
    function New-Container([string]$name, [string]$from = $image, [string[]]$options = @()) {
        $r = Invoke-Program 'docker' (@('create', '--name', $name) + $options + $from)
        if ($r.Code -ne 0) { Fail-Setup "the container $name" $r.Errors }
        $script:made += $name
    }
    $script:made = @()                                                       # the containers of this part

    $r = Get-Names "$prefix-new" "$prefix-new-data"
    Check-Same 'nothing of that name: it was asked' $r.State '0 ok'
    Check-Same 'nothing of that name: container, volume and project' "$($r.Container), $($r.Volume), $($r.Project)" "free [], none [], $prefix-new"

    # A real Compose project in a folder. (Its containers are made and never started.)
    $dir = New-InstallFolder 'own names' @{ PROJECT = "$prefix-own"; DOCKER_NAME = "$prefix-own"; DOCKER_VOLUME = "$prefix-own-data" }
    [IO.File]::WriteAllText((Join-Path $dir 'compose.override.yml'), "services:`n  runners:`n    image: $image`n")
    [IO.File]::WriteAllText((Join-Path $dir 'n8n-task-runners.json'), '{}')
    [void](Invoke-Docker volume create "$prefix-own-data")
    $r = Invoke-Program 'docker' @('compose', 'create') $dir
    if ($r.Code -ne 0) { Fail-Setup 'the Compose project' $r.Errors }
    $r = Get-Names "$prefix-own" "$prefix-own-data" $dir
    Check-Same 'the container and the project of this folder' "$($r.Container), $($r.Project)" "ours [$image], $prefix-own"
    $r = Get-Names "$prefix-own" "$prefix-own-data" "$elsewhere|$elsewhere-2|$dir"
    Check-Same 'the folder was moved: Docker has the one from before' "$($r.Container), $($r.Project)" "ours [$image], $prefix-own"
    if ($onWindows) { Check-Like 'the folder in other letters' (Get-Names "$prefix-own" "$prefix-own-data" $dir.ToUpper()).Container '^ours ' }
    $r = Get-Names "$prefix-own" "$prefix-own-data"
    Check-Same 'the same for another folder: not ours, and the project gets another name' "$($r.Container), $($r.Project)" "n8n [$image] $prefix-own-2, $prefix-own-2"
    New-Container "$prefix-x" $image @('--label', "com.docker.compose.project=$prefix-own-2", '--label', 'com.docker.compose.project.working_dir=/somewhere')
    Check-Same 'the second project name is taken as well' (Get-Names "$prefix-own" "$prefix-own-data").Project "$prefix-own-3"
    Check-Same 'a kept project name counts' (Get-Names "$prefix-new" "$prefix-own-data" $dir @('-Project', "$prefix-own")).Project "$prefix-own"
    Check-Same 'a kept project name that another folder has now' (Get-Names "$prefix-new" "$prefix-own-data" $elsewhere @('-Project', "$prefix-own")).Project "$prefix-own-3"

    # Containers that this installer did not make.
    foreach ($tag in $tags) { [void](Invoke-Docker tag $image $tag) }
    $i = 0
    foreach ($tag in $tags[0..2]) {
        $i++
        New-Container "$prefix-n$i" $tag
        Check-Same "an n8n from $(($tag -split ':')[0])" (Get-Names "$prefix-n$i" "$prefix-new-data").Container "n8n [$tag] $prefix-n$i-2"
    }
    New-Container "$prefix-other" $tags[3]
    New-Container "$prefix-other-2" $tags[3]
    Check-Same 'another program, and the next name is taken too' (Get-Names "$prefix-other" "$prefix-new-data").Container "other [$($tags[3])] $prefix-other-3"
    Check-Same 'a name that goes on with others is not the same name' (Get-Names "$prefix-othe" "$prefix-new-data").Container 'free []'
    Check-Same 'capital letters and dots' (Get-Names "Meine.Box_1-$id" "$prefix-new-data").Project "meine-box_1-$id"

    # Volumes.
    [void](Invoke-Docker volume create "$prefix-v")
    Check-Same 'an empty volume, and the next free name' (Get-Names "$prefix-new" "$prefix-v").Volume "empty [] $prefix-v_2"
    Edit-Volume "$prefix-v" 'echo data > /data/file'
    Check-Same 'a volume with data that no container uses' (Get-Names "$prefix-new" "$prefix-v").Volume "data [] $prefix-v_2"
    Check-Same 'how much is in it: 5 bytes' (Get-Names "$prefix-new" "$prefix-v").Size '5'
    Edit-Volume "$prefix-v" 'head -c 7654321 /dev/zero > /data/more'
    $size = [long](Get-Names "$prefix-new" "$prefix-v").Size
    Check-Same 'how much is in it: about 7654326 bytes' ($size -gt 7600000 -and $size -lt 7700000) $true
    New-Container "$prefix-user" $image @('-v', "$prefix-v:/home/node/.n8n")
    [void](Invoke-Docker volume create "$prefix-v_2")
    Check-Same 'a container that does not run uses it, and the next name is taken too' (Get-Names "$prefix-new" "$prefix-v").Volume "used [$prefix-user] $prefix-v_3"
    New-Container "$prefix-user2" $image @('-v', "$prefix-v:/data")
    Check-Same 'two containers use it' (Get-Names "$prefix-new" "$prefix-v").Volume "used [$prefix-user, $prefix-user2] $prefix-v_3"
    Check-Same 'the container of this folder does not count' (Get-Names "$prefix-own" "$prefix-own-data" $dir).Volume "empty [] $prefix-own-data_2"
    New-Container "$prefix-bind" $image @('-v', "${work}:/data")
    Check-Same 'a folder of this computer is no volume' (Get-Names "$prefix-new" "$prefix-new-data").Volume 'none []'

    # Another n8n of this installer has its names also when somebody has deleted its container.
    $installs = @('-Installs', "$prefix-gone=$prefix-gone-data;$prefix-other-3=$prefix-v_3;$prefix-half=")
    $r = Get-Names "$prefix-gone" "$prefix-gone-data" $elsewhere $installs
    Check-Same 'the names of another install, whose container is gone' "$($r.Container), $($r.Volume)" "other [] $prefix-gone-2, used [$prefix-gone] $prefix-gone-data_2"
    $r = Get-Names "$prefix-other" "$prefix-v" $elsewhere $installs
    Check-Same 'the next free names are not those of another install' "$($r.Container), $($r.Volume)" "other [$($tags[3])] $prefix-other-4, used [$prefix-user, $prefix-user2] $prefix-v_4"

    $r = Get-Names 'n8n' 'n8n_data' $elsewhere @('-DockerPath', (Join-Path $work 'no-such-docker.exe'))
    Check-Like 'Docker cannot be asked' "$($r.State) $($r.Problem)" '^0 error \S.+'

    [void](Invoke-Program 'docker' @('compose', 'down', '-t', '0') $dir)
    [void](Invoke-Program 'docker' (@('rm', '-f') + $script:made))
    [void](Invoke-Program 'docker' (@('rmi') + $tags))
    [void](Invoke-Docker volume rm "$prefix-own-data" "$prefix-v" "$prefix-v_2")
}

if (Start-Part 'where') {
    $image = "docker.io/n8nio/n8n:$($N8n[0])"
    $home1 = '/home/node/.n8n'
    $script:made = @()                                                       # the containers of this part
    function New-Container([string]$name, [string[]]$options = @(), [string[]]$command = @()) {
        $r = Invoke-Program 'docker' (@('create', '--name', $name) + $options + $image + $command)
        if ($r.Code -ne 0) { Fail-Setup "the container $name" $r.Errors }
        $script:made += $name
        return $r.Text
    }
    # What docker-data.ps1 says. Mounts has a line for each folder that comes from outside the container.
    function Get-Data([string[]]$arguments) {
        $file = Join-Path $work 'data.ini'
        if (Test-Path $file) { Remove-Item $file }
        $r = Invoke-Script 'docker-data.ps1' ($arguments + @('-Answer', $file))
        $a = Read-Answer $file
        $mounts = @(for ($i = 1; $a["mount$i.type"]; $i++) {
            "$($a["mount$i.type"]) $($a["mount$i.source"]) on $($a["mount$i.target"]), there $($a["mount$i.there"]), container [$($a["mount$i.container"])]"
        })
        return [pscustomobject]@{
            State = "$($r.Code) $($a['data.state'])$(if ($r.Errors) { ' ' + $r.Errors })"; Problem = $a['data.problem']; Mounts = $mounts
            Home = $a['data.home']; Start = $a['data.start']; Image = $a['data.image']; Container = $a['data.container']; Env = $a
        }
    }
    # What is mounted inside the data folder, with the word that says when Docker cannot put files into it.
    function Get-Fixed([string[]]$arguments) {
        $a = (Get-Data $arguments).Env
        $all = @(for ($i = 1; $a["mount$i.type"]; $i++) { if ($a["mount$i.target"] -like "$home1/*") { "$($a["mount$i.target"].Substring($home1.Length + 1)) [$($a["mount$i.fixed"])]" } })
        return ($all | Sort-Object) -join ' '
    }

    # An install with Docker Compose, before it has a container.
    $dir = New-InstallFolder 'where' @{ PROJECT = "$prefix-w" }
    [IO.File]::WriteAllText((Join-Path $dir 'n8n-task-runners.json'), '{}')
    $volume = "$prefix-where-data"
    $files = "bind $(Join-Path $dir 'local-files') on /home/node/.n8n-files, there 1"
    $r = Get-Data @('-Dir', $dir)
    Check-Same 'no container and no volume yet: it was asked' "$($r.State) $($r.Problem)" '0 ok '
    Check-Same 'no container and no volume yet: folders' ($r.Mounts -join "`n") "volume $volume on $home1, there 0, container []`n$files, container []"
    Check-Same 'no container and no volume yet: home folder, start folder, image' "$($r.Home) $($r.Start) $($r.Image) [$($r.Container)]" "/home/node /home/node $image []"

    # With its containers. (They are made and never started.) What "docker compose run" leaves behind is not one of them.
    [IO.File]::WriteAllText((Join-Path $dir 'compose.override.yml'), "services:`n  runners:`n    image: $image`n")
    [void](Invoke-Docker volume create $volume)
    $r = Invoke-Program 'docker' @('compose', 'run', '--no-deps', '--entrypoint', 'true', 'n8n') $dir
    if ($r.Code -ne 0) { Fail-Setup 'docker compose run' $r.Errors }
    Check-Same 'what "docker compose run" left behind does not count' (Get-Data @('-Dir', $dir)).Mounts[0] "volume $volume on $home1, there 1, container []"
    $r = Invoke-Program 'docker' @('compose', 'create') $dir
    if ($r.Code -ne 0) { Fail-Setup 'the Compose project' $r.Errors }
    $own = (Invoke-Docker inspect --format '{{.Id}}' "$prefix-where-n8n").Text
    $id1 = (Invoke-Docker inspect --format '{{.Image}}' "$prefix-where-n8n").Text
    $r = Get-Data @('-Dir', $dir)
    Check-Same 'with its container: folders' ($r.Mounts -join "`n") "volume $volume on $home1, there 1, container [$own]`n$files, container [$own]"
    Check-Same 'with its container: home folder, start folder, image' "$($r.Home) $($r.Start) $($r.Image) $($r.Container)" "/home/node /home/node $id1 $own"

    # Settings that a person changes in .env. Two names can differ in their capital letters only.
    $env1 = [IO.File]::ReadAllText((Join-Path $dir '.env'))
    [IO.File]::WriteAllText((Join-Path $dir '.env'), $env1 + "DB_TYPE='postgresdb'`nhttp_proxy=http://a`nHTTP_PROXY=http://b`nN8N_ENCRYPTION_KEY=secret`n" +
        "N8N_STORAGE_PATH='/data/a  `$b `"c`"'`nDB_SQLITE_DATABASE=`n")
    $r = Get-Data @('-Dir', $dir)
    Check-Same 'settings from .env' "$($r.State) [$($r.Env['env.DB_TYPE'])] [$($r.Env['env.N8N_STORAGE_PATH'])] [$($r.Env['env.DB_SQLITE_DATABASE'])]" '0 ok [postgresdb] [/data/a  $b "c"] []'
    Check-Same 'only the settings that say where the data is' ($r.Env.Keys -cmatch '^env\.(N8N_ENC|N8N_RUN|http|HTTP)' -join ' ') ''
    [IO.File]::WriteAllText((Join-Path $dir '.env'), ($env1 -replace '(?m)^DATA_VOLUME=.*$', "DATA_VOLUME=$prefix-other"))
    Check-Same 'another volume since the container was made: it is not the one with the data' (Get-Data @('-Dir', $dir)).Mounts[0] "volume $prefix-other on $home1, there 0, container []"
    [IO.File]::WriteAllText((Join-Path $dir '.env'), $env1)

    # Changes in compose.override.yml.
    $override = Join-Path $dir 'compose.override.yml'
    $before = [IO.File]::ReadAllText($override)
    $folder = Join-Path $work 'my $ data'
    New-Item -ItemType Directory -Path $folder | Out-Null
    [IO.File]::WriteAllText($override, $before + "  n8n:`n    user: root`n    volumes:`n      - '$($folder.Replace('$', '$$')):$home1'`n      - /anon`n")
    $r = Get-Data @('-Dir', $dir)
    Check-Same 'a folder of this computer in the place of the volume' (($r.Mounts | Sort-Object) -join "`n") (
        "bind $folder on $home1, there 1, container []`n$files, container [$own]`nvolume  on /anon, there 0, container []")
    Check-Same 'another user has another home folder' $r.Home '/root'
    $one = Join-Path $folder 'one.json'
    [IO.File]::WriteAllText($one, '{}')
    $plain = $folder.Replace('$', '$$')
    [IO.File]::WriteAllText($override, $before + "  n8n:`n    volumes:`n      - '${plain}:$home1/custom:ro'`n      - '${plain}:$home1/more'`n      - '${plain}/one.json:$home1/one.json'`n" +
        "      - '${plain}/one.json:$home1/two.json:ro'`n")
    $fixed = 'custom [readonly] more [] one.json [file] two.json [readonly]'
    Check-Same 'folders and files inside the data: into which of them Docker cannot put anything' (Get-Fixed @('-Dir', $dir)) $fixed
    [IO.File]::WriteAllText($override, $before + "  n8n:`n    user: '1234'`n    working_dir: /srv`n")
    $r = Get-Data @('-Dir', $dir)
    Check-Same 'a user whose home folder nobody knows' "$($r.State) [$($r.Home)] $($r.Env['data.user']) $($r.Start)" '0 ok [] 1234 /srv'
    [IO.File]::WriteAllText($override, "services:`n  n8n:`n    volumes: 5`n")
    $r = Get-Data @('-Dir', $dir)
    Check-Like 'files that Docker Compose cannot read: its own words' "$($r.State) $($r.Problem)" '^0 error .*volumes'
    [IO.File]::WriteAllText($override, $before)

    # An uninstall that keeps the data leaves .env and compose.override.yml. Setup hands over the compose.yml that comes next.
    [void](Invoke-Program 'docker' @('compose', 'down', '-t', '0') $dir)
    $next = Join-Path $work 'next.yml'
    Move-Item (Join-Path $dir 'compose.yml') $next
    [IO.File]::WriteAllText($override, $before + "  n8n:`n    environment:`n      DB_TYPE: postgresdb`n")
    $r = Get-Data @('-Dir', $dir, '-File', $next)
    Check-Same 'settings that were kept, with a new compose.yml' "$($r.State) $($r.Env['env.DB_TYPE'])`n$($r.Mounts -join "`n")" (
        "0 ok postgresdb`nvolume $volume on $home1, there 1, container []`n$files, container []")

    # A backup that is going to be restored: compose.yml, .env and compose.override.yml are in its folder, and what belongs to this n8n is
    # not. A path in there counts from the folder of the install.
    $backup = Join-Path $work 'backup'
    New-Item -ItemType Directory -Path $backup | Out-Null
    Move-Item $next (Join-Path $backup 'compose.yml')
    $thatEnv = Join-Path $work 'that.env'
    [IO.File]::WriteAllText($thatEnv, $env1 + "MY_DATA=./their data`n")
    [IO.File]::WriteAllText((Join-Path $backup 'compose.override.yml'), "services:`n  n8n:`n    volumes:`n      - '`${MY_DATA}:$home1'`n")
    $ofBackup = @('-Dir', $dir, '-File', (Join-Path $backup 'compose.yml'), '-EnvFile', $thatEnv)
    $r = Get-Data ($ofBackup + @('-Additions', $backup))
    Check-Same 'the files of a backup' "$($r.State) $(($r.Mounts | Sort-Object) -join "`n")" "0 ok $files, container []`nbind $(Join-Path $dir 'their data') on $home1, there 0, container []"
    $r = Get-Data ($ofBackup + @('-Additions', $dir))
    Check-Same 'the files of a backup, with the additions that are in the folder' "$($r.State) $($r.Env['env.DB_TYPE'])`n$($r.Mounts -join "`n")" (
        "0 ok postgresdb`nvolume $volume on $home1, there 1, container []`n$files, container []")

    # Containers that Docker Compose did not make.
    $c = New-Container "$prefix-w1" @('-v', "${volume}:$home1", '-e', 'DB_SQLITE_DATABASE=my.db', '-e', 'http_proxy=a', '-e', 'HTTP_PROXY=b')
    $r = Get-Data @('-Container', "$prefix-w1")
    Check-Same 'a container' "$($r.State) $($r.Home) $($r.Start) $($r.Image) $($r.Env['env.DB_SQLITE_DATABASE'])`n$($r.Mounts -join "`n")" (
        "0 ok /home/node /home/node $id1 my.db`nvolume $volume on $home1, there 1, container [$c]")
    $c = New-Container "$prefix-w2" @('-v', "${folder}:/root/.n8n", '-u', '0:0')
    $r = Get-Data @('-Container', "$prefix-w2")
    Check-Same 'a container of root with a folder of this computer' "$($r.Home)`n$($r.Mounts -join "`n")" "/root`nbind $folder on /root/.n8n, there 1, container [$c]"
    $inside = New-Container "$prefix-w3" @('-e', 'HOME=/srv/me')
    $r = Get-Data @('-Container', "$prefix-w3")
    Check-Same 'a container that keeps its data inside, with another home folder' "$($r.State) $($r.Home) [$($r.Mounts -join "`n")] $($r.Container)" "0 ok /srv/me [] $inside"
    # Docker Desktop keeps the folder of Windows in labels. What Docker itself says is a folder inside its own Linux.
    $w4 = New-Container "$prefix-w4" @('-v', "${folder}:$home1", '-v', "${volume}:/old", '--label', 'desktop.docker.io/binds/0/Source=D:\n8n = data',
        '--label', "desktop.docker.io/binds/0/Target=$home1", '--label', 'desktop.docker.io/binds/0/SourceKind=hostFile', '--label', 'a=b')
    $r = Get-Data @('-Container', "$prefix-w4")
    Check-Same 'a container with a folder of Windows: the folder has its name there' (($r.Mounts | Sort-Object) -join "`n") (
        "bind D:\n8n = data on $home1, there 1, container [$w4]`nvolume $volume on /old, there 1, container [$w4]")
    [void](New-Container "$prefix-w5" @('-v', "${volume}:$home1", '-v', "${folder}:$home1/custom:ro", '-v', "${folder}:$home1/more", '-v', "${one}:$home1/one.json",
        '-v', "${one}:$home1/two.json:ro"))
    Check-Same 'the same in a container that Docker Compose did not make' (Get-Fixed @('-Container', "$prefix-w5")) $fixed
    $r = Get-Data @('-Container', "$prefix-w9")
    Check-Like 'a container that is not there' "$($r.State) $($r.Problem)" '^0 error No such container'
    $r = Get-Data @('-Container', "$prefix-w9", '-Volume', $volume)
    Check-Same 'a container that is not there any more, but its volume is' "$($r.State) $($r.Mounts -join "`n")" "0 ok volume $volume on $home1, there 1, container []"
    $r = Get-Data @('-Container', "$prefix-w2", '-Volume', $volume)
    Check-Same 'a container comes before the volume that was noted for it' ($r.Mounts -join "`n") "bind $folder on /root/.n8n, there 1, container [$c]"

    # Only a volume, and a Docker that does not answer.
    $r = Get-Data @('-Volume', $volume)
    Check-Same 'a volume' "$($r.State) $($r.Home)`n$($r.Mounts -join "`n")" "0 ok /home/node`nvolume $volume on $home1, there 1, container []"
    Check-Same 'a volume that is not there' ((Get-Data @('-Volume', "$prefix-no")).Mounts -join "`n") "volume $prefix-no on $home1, there 0, container []"
    $r = Get-Data @('-Volume', $volume, '-DockerPath', (Join-Path $work 'no-such-docker.exe'))
    Check-Like 'Docker cannot be asked' "$($r.State) $($r.Problem)" '^0 error \S.+'

    [void](Invoke-Program 'docker' (@('rm', '-f') + $script:made))
    $left = Invoke-Docker ps -a -q --filter "label=com.docker.compose.project=$prefix-w"
    if ($left.Lines) { [void](Invoke-Program 'docker' (@('rm', '-f') + $left.Lines)) }
    [void](Invoke-Docker volume rm $volume)
}

if (Start-Part 'data') {
    # Asked in the way the installer does it: the script comes through cmd, and the volume cannot be changed.
    function Get-DataVersion([string]$volume, [string]$n8n = $N8n[0], [string]$file = 'database.sqlite') {
        $r = Invoke-Line "docker run --rm -i --network none -v `"${volume}:/home/node/.n8n:ro`" --entrypoint node docker.io/n8nio/n8n:$n8n - `"/home/node/.n8n/$file`" < `"$(Join-Path $scripts 'data-version.js')`""
        return "$($r.Code) $($r.Text)$(($r.Errors -split "`n")[0])"
    }
    # Runs a line of JavaScript on the database of a volume, with the module that n8n itself uses.
    function Edit-Database([string]$volume, [string]$sql) {
        $file = Join-Path $work 'edit.js'
        [IO.File]::WriteAllText($file, @"
const { createRequire } = require('module');
const db = createRequire(createRequire('/usr/local/lib/node_modules/n8n/package.json').resolve('@n8n/db'))('sqlite3');
const data = new db.Database('/data/database.sqlite');
data.exec("$sql", (e) => { if (e) { console.error(e.message); process.exit(1); } data.close(); });
"@)
        $r = Invoke-Line "docker run --rm -i --network none --user 0 -v ${volume}:/data --entrypoint node docker.io/n8nio/n8n:$($N8n[0]) - < `"$file`""
        if ($r.Code -ne 0) { Fail-Setup "the database of $volume" $r.Errors }
    }
    # Starts n8n on a volume and waits until it is ready. ($open: the setting that Docker without IPv6 needs.)
    $open = @('-e', 'N8N_LISTEN_ADDRESS=0.0.0.0')
    function Start-N8n([string]$volume, [string]$n8n) {
        [void](Invoke-Docker rm -f "$volume-n8n")
        $r = Invoke-Program 'docker' (@('run', '-d', '--name', "$volume-n8n", '-v', "${volume}:/home/node/.n8n") + $open + "docker.io/n8nio/n8n:$n8n")
        if ($r.Code -ne 0) { Fail-Setup "n8n on $volume" $r.Errors }
    }
    function Wait-N8n([string]$volume) {
        for ($i = 0; $i -lt 120; $i++) {
            $r = Invoke-Program 'docker' @('exec', "$volume-n8n", 'wget', '-qO-', 'http://127.0.0.1:5678/healthz/readiness')
            if ($r.Code -eq 0) { return }
            Start-Sleep -Seconds 1
        }
        Fail-Setup "n8n on $volume" 'did not get ready within two minutes'
    }
    $sorted = @($N8n | Sort-Object { [version]$_ })
    $a = "$prefix-a"; $b = "$prefix-b"; $c = "$prefix-c"
    foreach ($volume in $a, $b, $c) { [void](Invoke-Docker volume create $volume) }
    Check-Same 'an empty volume' (Get-DataVersion $a) '0 none'

    Start-N8n $a $sorted[0]
    Start-N8n $b $sorted[-1]
    Wait-N8n $a
    Wait-N8n $b
    [void](Invoke-Docker stop -t 40 "$a-n8n")
    [void](Invoke-Docker kill "$b-n8n")
    Check-Same "n8n $($sorted[0]) ran on it" (Get-DataVersion $a) "0 $($sorted[0])"
    foreach ($n8n in $N8n) { Check-Same "n8n $($sorted[-1]) was cut off, read with $n8n" (Get-DataVersion $b $n8n) "0 $($sorted[-1])" }
    # The newest rows are in the file -wal until n8n puts them into the database. Without the file -shm next to it, SQLite
    # wants to make that one, and it cannot where nothing may be written.
    Edit-Volume $b 'rm /data/database.sqlite-shm'
    Check-Same 'the same without the file -shm' (Get-DataVersion $b) "0 $($sorted[-1])"
    Start-N8n $a $sorted[-1]
    Wait-N8n $a
    [void](Invoke-Docker stop -t 40 "$a-n8n")
    Check-Same "then n8n $($sorted[-1]) ran on it" (Get-DataVersion $a) "0 $($sorted[-1])"

    # Data from before 30 March 2026 does not have the table. n8n v2 has a step in the list of its steps that n8n v1 lacks.
    Edit-Database $a 'DROP TABLE instance_version_history'
    Check-Same 'older data of n8n 2' (Get-DataVersion $a) '0 2'
    Edit-Database $a "DELETE FROM migrations WHERE name = 'ActivateExecuteWorkflowTriggerWorkflows1763048000000'"
    Check-Same 'data of n8n 1' (Get-DataVersion $a) '0 1'
    # A setting of n8n can give the database another name and another folder.
    Edit-Volume $a 'mkdir /data/db && mv /data/database.sqlite /data/db/flows.sqlite'
    Check-Same 'a database with another name' (Get-DataVersion $a -file 'db/flows.sqlite') '0 1'
    Check-Same 'and nothing at the usual place' (Get-DataVersion $a) '0 none'
    Edit-Database $c 'CREATE TABLE other (id int)'
    Check-Same 'a database that is not from n8n' (Get-DataVersion $c) '0 none'
    Edit-Volume $c 'head -c 9000 /dev/urandom > /data/database.sqlite'
    Check-Like 'a damaged database: says why' (Get-DataVersion $c) '^1 .*not a database'

    [void](Invoke-Docker rm -f "$a-n8n" "$b-n8n")
    [void](Invoke-Docker volume rm $a $b $c)
}

# ---------------------------------------------------------------------------
# A container that Docker Compose did not make: its settings go into the files of Docker Compose
# ---------------------------------------------------------------------------

if (Start-Part 'made') {
    $image = "docker.io/n8nio/n8n:$($N8n[0])"
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
    [void](Invoke-Docker tag $image "docker.n8n.io/n8nio/n8n:$prefix")
    $left = (Invoke-Docker ps -a -q --no-trunc).Lines.Count

    # Containers that are made and never started.
    function New-Container([string]$name, [string[]]$options, [string[]]$command = @()) {
        $r = Invoke-Program 'docker' (@('create', '--pull', 'never', '--name', "$prefix-$name") + $options + "docker.n8n.io/n8nio/n8n:$prefix" + $command)
        if ($r.Code -ne 0) { Fail-Setup "the container $name" $r.Errors }
        $script:made += "$prefix-$name"
    }
    $script:made = @()
    $insideN8n = @'
# Code nodes run in the n8n container, because the settings allow modules that the task
# runner container does not include. Python requires the task runner container. To use it,
# delete the next line, run the installer and select "Repair n8n".

'@.Replace("`r`n", "`n")
    # A small file inside a container that does not run.
    function Add-File([string]$name, [string]$path) {
        $parts = $path.TrimStart('/') -split '/'
        $dir = Join-Path $work 'add'
        if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
        New-Item -ItemType Directory -Path (Join-Path $dir (($parts | Select-Object -SkipLast 1) -join '/')) -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir ($parts -join '/')), 'x')
        $r = Invoke-Program 'docker' @('cp', "$dir/.", "${name}:/")
        if ($r.Code -ne 0) { Fail-Setup "the file $path" $r.Errors }
    }
    # What docker-settings.ps1 says about a container. With a folder, it also writes the files there.
    function Get-Made([string]$name, [string]$dir = '', [string[]]$more = @()) {
        $file = Join-Path $work 'made.ini'
        if (Test-Path $file) { Remove-Item $file }
        if ($dir) { $more += '-EnvFile', (Join-Path $dir '.env'), '-OverrideFile', (Join-Path $dir 'compose.override.yml') }
        $r = Invoke-Script 'docker-settings.ps1' (@('-Container', $name, '-Answer', $file) + $more)
        $a = Read-Answer $file
        $a['said'] = "$($r.Code) $($a['container.state'])$(if ($r.Errors) { ' ' + $r.Errors })"
        $a['other'] = (@($a.Keys | Where-Object { $_ -match '^other\.' } | Sort-Object { [int]($_ -replace '\D') } | ForEach-Object { $a[$_] }) -join ', ')
        return $a
    }
    # The container that Docker Compose makes from the files in a folder.
    function New-Composed([string]$dir) {
        [IO.File]::WriteAllText((Join-Path $dir 'n8n-task-runners.json'), '{}')
        $r = Invoke-Program 'docker' @('compose', 'create', '--pull', 'never', 'n8n') $dir
        if ($r.Code -ne 0) { Fail-Setup "docker compose create in $(Split-Path -Leaf $dir)" $r.Errors }
    }
    # How a container was made, one line for each thing. What Docker leaves empty is left out.
    function Get-Shape([string]$name) {
        $c = @(ConvertFrom-Json (Invoke-Docker container inspect $name).Text)[0]
        foreach ($part in 'Config', 'HostConfig') {
            foreach ($p in $c.$part.PSObject.Properties) {
                if ($p.Name -in 'Env', 'Labels', 'Image', 'Binds', 'Mounts', 'NetworkMode', 'PortBindings', 'AttachStdin', 'AttachStdout', 'AttachStderr', 'Tty', 'OpenStdin', 'StdinOnce', 'AutoRemove', 'ConsoleSize') { continue }
                # (Docker Compose gives both lists in any order.)
                $text = ConvertTo-Json $(if ($p.Name -eq 'ExtraHosts') { @($p.Value | Sort-Object) } elseif ($p.Name -eq 'Ulimits') { @($p.Value | Sort-Object Name) } else { $p.Value }) -Depth 9 -Compress
                $text = $text -creplace '"Options":\{\}', '"Options":null'
                if ($text -notin 'null', '""', '[]', '{}', '0', 'false', "`"$($c.Id.Substring(0, 12))`"") { "$part.$($p.Name) = $text" }
            }
        }
        foreach ($e in $c.Config.Env) { if ($e.Contains('=')) { "Env $e" } }
        foreach ($p in $c.Config.Labels.PSObject.Properties) { "Label $($p.Name)=$($p.Value)" }
        foreach ($p in $c.HostConfig.PortBindings.PSObject.Properties) { foreach ($b in $p.Value) { "Port $($b.HostIp):$($b.HostPort):$($p.Name)" } }
        foreach ($m in $c.Mounts) { "Mount $($m.Type) $(if ($m.Type -eq 'volume') { $m.Name } else { $m.Source }) $($m.Destination) $($m.RW)" }
        foreach ($p in $c.NetworkSettings.Networks.PSObject.Properties) {
            # (Docker Compose 2.24 names a network by its number until the container starts.)
            $network = if ($p.Name -match '^[0-9a-f]{64}$') { (Invoke-Docker network inspect $p.Name --format '{{.Name}}').Text } else { $p.Name }
            if ($network -ne 'bridge') { "Network $network $($p.Value.IPAMConfig.IPv4Address)" }
        }
    }
    # What the first container has and the second one lacks.
    function Get-Lost([string]$first, [string]$second, [string]$except = '^$') {
        $there = @(Get-Shape $second)
        return (@(Get-Shape $first | Where-Object { $there -cnotcontains $_ -and $_ -cnotmatch $except }) -join "`n")
    }

    # As version 0.3.1 of the installer made it.
    [void](Invoke-Docker volume create "$prefix-old-data")
    New-Container 'old' @('--restart', 'unless-stopped', '-p', '127.0.0.1:5691:5678', '-e', 'GENERIC_TIMEZONE=Asia/Tokyo', '-e', 'TZ=Asia/Tokyo',
        '-e', 'WEBHOOK_URL=http://localhost:5691/', '-v', "$prefix-old-data:/home/node/.n8n")
    $a = Get-Made "$prefix-old"
    Check-Same 'a container of 0.3.1: Docker was asked' "$($a['said'])$($a['container.problem'])" '0 ok'
    Check-Same 'its address, time zone and version' "$($a['container.ip']) $($a['container.port']) $($a['container.timezone']) $($a['container.version'])" "127.0.0.1 5691 Asia/Tokyo $($N8n[0])"
    Check-Same 'it is not running, stays after a stop, was not made by Docker Compose, and has nothing that would get lost' "$($a['container.running']) $($a['container.temporary']) [$($a['container.folder'])] [$($a['other'])]" '0 0 [] []'
    Check-Same 'when Docker starts it again' $a['container.restart'] 'unless-stopped'
    $dir = New-InstallFolder 'made-old' @{ DOCKER_VOLUME = "$prefix-old-data"; PORT = 5691 }
    $before = [IO.File]::ReadAllText((Join-Path $dir '.env'))
    $a = Get-Made "$prefix-old" $dir
    Check-Same 'its settings are in .env, and nothing else is changed there' ([IO.File]::ReadAllText((Join-Path $dir '.env'))) (
        $before.Replace('Europe/Berlin', 'Asia/Tokyo') + "`n# Settings from the previous installation:`nWEBHOOK_URL=http://localhost:5691/`n")
    Check-Same 'it needs no file of its own next to compose.yml' (Test-Path (Join-Path $dir 'compose.override.yml')) $false
    Check-Same 'the log can name them without their values' "$($a['files.names']) / $($a['files.own']) / $($a['files.runner'])" 'GENERIC_TIMEZONE TZ WEBHOOK_URL /  / 1'
    New-Composed $dir
    Check-Same 'Docker Compose makes the same container' (Get-Lost "$prefix-old" "$prefix-made-old-n8n") ''

    # As in the guide of n8n: docker run -it --rm.
    New-Container 'guide' @('-it', '--rm', '-p', '5678:5678', '-e', 'GENERIC_TIMEZONE=Europe/Berlin', '-e', 'TZ=Europe/Berlin',
        '-e', 'N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS=true', '-v', "$prefix-old-data:/home/node/.n8n")
    $dir = New-InstallFolder 'made-guide' @{ DOCKER_VOLUME = "$prefix-old-data"; HOST_IP = '' }
    $a = Get-Made "$prefix-guide" $dir
    Check-Same 'a container of the guide: it goes when it stops, and all devices reach it' "$($a['said']) $($a['container.temporary']) [$($a['container.ip'])] $($a['container.port']) [$($a['other'])]" '0 ok 1 [] 5678 []'
    New-Composed $dir
    Check-Same 'Docker Compose makes the same container, which does not start with Docker either' (Get-Lost "$prefix-guide" "$prefix-made-guide-n8n") ''
    Check-Same 'the container for Code nodes does the same' "$((Get-Config $dir).services.runners.restart) $($a['files.runner'])" 'no 1'
    # n8n v1 runs Code nodes itself, and its compose.yml has no container for them.
    $dir = New-InstallFolder 'made-guide-1' @{ DOCKER_VOLUME = "$prefix-old-data"; HOST_IP = '' }
    $a = Get-Made "$prefix-guide" $dir @('-NoRunner')
    Check-Same 'without a container for Code nodes, nothing is written for it' "$($a['said']) $($a['files.runner'])`n$([IO.File]::ReadAllText((Join-Path $dir 'compose.override.yml')))" (
        "0 ok 0`nservices:`r`n  n8n:`r`n    restart: 'no'`r`n")
    # An update that was cut off had told Docker not to start the old one any more. The new one gets the rule from before that.
    $dir = New-InstallFolder 'made-guide-2' @{ DOCKER_VOLUME = "$prefix-old-data"; HOST_IP = '' }
    $a = Get-Made "$prefix-guide" $dir @('-NoRunner', '-RestartRule', 'always')
    Check-Same 'a container that was set aside: the new one starts as the old one did before' "$($a['said']) $($a['container.restart'])`n$([IO.File]::ReadAllText((Join-Path $dir 'compose.override.yml')))" (
        "0 ok no`nservices:`r`n  n8n:`r`n    restart: always`r`n")
    Remove-Item (Join-Path $dir 'compose.override.yml')
    $a = Get-Made "$prefix-guide" $dir @('-RestartRule', 'unless-stopped')
    Check-Same 'and when that is what compose.yml says anyway, there is nothing to write' "$($a['said']) [$($a['files.own'])] $(Test-Path (Join-Path $dir 'compose.override.yml'))" '0 ok [] False'

    # Settings with letters that mean something to Docker Compose, in every place. The container is made by Docker Compose from a
    # file, because PowerShell 5.1 cannot give a program every text on its command line.
    $odd = @(33..126 | ForEach-Object { $c = [string][char]$_; $c, "a$c", "${c}a", "a $c b", "$c$c" }) + @(' ', '  a', 'a  ', "a`nb", "`na", "a`n", "a`r`nb", "a`tb", "`t",
        '$HOME', '${HOME}', '${X:-y}', '$$', '\$', '\n', 'C:\Users\Ken\', '\\server\share\', "it's", "'a'", "'a", '"a"', "it's `"both`"", "it's a `$ and a \", "a'`n`$b\",
        '#a', 'a #b', 'a#b', '=', 'a=b', '==', 'export A=1', 'A: b', '{"a":["b",1]}', 'true', 'null', '0123', '`a`', '%PATH%', '!x!', '^a', "a'#b", "'#", '"#', "a' #b",
        'https://user:p%40ss@example.com/?a=1&b=2#c', "-----BEGIN KEY-----`nabc+/=`n-----END KEY-----`n", ('x' * 5000),
        ([string][char]0xE9 + [char]0x65E5 + [char]0x672C + [char]::ConvertFromUtf32(0x1F600)), ([string][char]0xE9 + "'" + [char]0x65E5 + '$'), [string][char]0xA0, ([string][char]0x2028 + "'"))
    $i = 0
    $list = @($odd | ForEach-Object { $i++; "V$i=" + $_.Replace('$', '$$') }) + 'EMPTY='
    [IO.File]::WriteAllText((Join-Path $work 'odd.json'), (ConvertTo-Json @{ services = @{ n8n = @{ image = $image; container_name = "$prefix-odd"; environment = $list } } } -Depth 5))
    $r = Invoke-Docker compose -p "$prefix-odd" -f (Join-Path $work 'odd.json') create
    if ($r.Code -ne 0) { Fail-Setup 'the container with awkward settings' $r.Errors }
    $script:made += "$prefix-odd"
    $dir = New-InstallFolder 'made-odd'
    [void](Invoke-Docker volume create "$prefix-made-odd-data")
    $a = Get-Made "$prefix-odd" $dir
    Check-Same "a container with $($list.Count) awkward settings" "$($a['said'])$($a['container.problem'])" '0 ok'
    Check-Same 'it was made by Docker Compose in another folder' $a['container.folder'] $work
    New-Composed $dir
    Check-Same 'each of them is the same after .env' (Get-Lost "$prefix-odd" "$prefix-made-odd-n8n" '^Label com\.docker\.compose|^Network ') ''

    # Without a time zone, n8n goes by the clock of New York, and the programs in the container by UTC.
    New-Container 'plain' @('-p', '5678:5678', '-v', "$prefix-old-data:/home/node/.n8n")
    $dir = New-InstallFolder 'made-plain'
    $a = Get-Made "$prefix-plain" $dir
    Check-Same 'no time zone: schedules stay at their hour' "$($a['container.timezone']) $(([IO.File]::ReadAllLines((Join-Path $dir '.env')) -match '^(GENERIC_TIMEZONE|TZ)=') -join ' ')" 'America/New_York GENERIC_TIMEZONE=America/New_York'

    # Names that .env has for the installer, one that Docker Compose cannot read there, one without a value (Docker leaves it
    # away), and other ports in the container.
    New-Container 'names' @('-p', '127.0.0.1:5692:5680', '-e', 'N8N_PORT=5680', '-e', 'HOST_PORT=a$b', '-e', 'CONTAINER_NAME=mine', '-e', 'A(1)=x y', '-e', 'N8N_VERSION=9', '-e', 'NOT_THERE',
        '-e', 'N8N_RUNNERS_BROKER_PORT=5681', '-e', 'N8N_RUNNERS_AUTH_TOKEN=my own', '-e', 'EXECUTIONS_DATA_MAX_AGE=24', '-e', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true',
        '-e', 'n8n_port=1', '-e', 'tz=2', '-e', 'generic_timezone=3')
    $dir = New-InstallFolder 'made-names' @{ PORT = 5692; DOCKER_VOLUME = "$prefix-old-data" }
    $a = Get-Made "$prefix-names" $dir
    Check-Same 'n8n on another port in the container' "$($a['container.ip']) $($a['container.port']) $($a['container.unverified'])" '127.0.0.1 5692 true'
    Check-Same 'the log can name them, but for N8N_VERSION, which .env has already' $a['files.names'] (
        'EXECUTIONS_DATA_MAX_AGE N8N_PORT N8N_RUNNERS_AUTH_TOKEN N8N_RUNNERS_BROKER_PORT N8N_UNVERIFIED_PACKAGES_ENABLED generic_timezone n8n_port tz A(1) CONTAINER_NAME HOST_PORT')
    New-Composed $dir
    Check-Same 'they are the same, also those with a name that .env has for the installer' (Get-Lost "$prefix-names" "$prefix-made-names-n8n" '^Env N8N_VERSION=') ''
    Check-Same 'names in small letters are other names' ((Get-Shape "$prefix-made-names-n8n" | Where-Object { $_ -match '^Env (GENERIC_TIMEZONE|TZ)=' } | Sort-Object { $_ -replace '.*=' }) -join ', ') 'Env tz=2, Env generic_timezone=3, Env GENERIC_TIMEZONE=America/New_York'
    Check-Same 'the image is the one of the installer' (Invoke-Docker container inspect "$prefix-made-names-n8n" --format '{{.Config.Image}}').Text $image

    # The container for Code nodes does not have the modules that these settings allow.
    foreach ($setting in 'NODE_FUNCTION_ALLOW_BUILTIN=fs,path', 'NODE_FUNCTION_ALLOW_EXTERNAL=axios', 'N8N_RUNNERS_INSECURE_MODE=true', 'N8N_RUNNERS_MAX_OLD_SPACE_SIZE=4096', 'N8N_RUNNERS_MODE=internal') {
        $name = "modules-$(($setting -split '=')[0].ToLowerInvariant())"
        New-Container $name @('-e', $setting)
        $dir = New-InstallFolder $name
        $a = Get-Made "$prefix-$name" $dir
        Check-Same "with $setting, Code nodes go on running inside n8n" "$($a['container.codenodes']) $($a['files.runner'])" 'inside 0'
        $text = [IO.File]::ReadAllText((Join-Path $dir '.env'))
        $why = if ($setting -like 'N8N_RUNNERS_MODE*') { "`n# Settings from the previous installation:`n" } else { "$setting`n`n$insideN8n" }
        Check-Same "with $setting, .env says so" $text.EndsWith("${why}N8N_RUNNERS_MODE=internal`n") $true
    }
    foreach ($setting in 'N8N_RUNNERS_INSECURE_MODE=false', 'N8N_RUNNERS_MODE=external', 'NODE_FUNCTION_ALLOW_BUILTIN=') {
        $name = "usual-$(($setting -split '=')[0].ToLowerInvariant())"
        New-Container $name @('-e', $setting)
        $dir = New-InstallFolder $name
        $a = Get-Made "$prefix-$name" $dir
        Check-Same "with $setting they do not" "$($a['container.codenodes']) $($a['files.runner'])" 'runner 1'
    }

    # Everything that somebody can add with "docker run" and that Docker Compose has too.
    $files = Join-Path $work "files & 'more' `$x"
    New-Item -ItemType Directory -Path $files -Force | Out-Null
    foreach ($v in 'data', 'backup') { [void](Invoke-Docker volume create "$prefix-full-$v") }
    [void](Invoke-Docker network create --subnet 10.213.77.0/24 "$prefix-net")
    [void](Invoke-Docker network create "$prefix-net-2")
    New-Container 'full' @('--user', 'root', '--hostname', 'my-n8n', '--domainname', 'example.lan', '--workdir', '/data', '--label', 'my.label=a$b', '--label', 'empty=',
        '--add-host', 'host.docker.internal:host-gateway', '--add-host', 'db:10.0.0.5', '--cap-add', 'SYS_ADMIN', '--cap-drop', 'MKNOD', '--dns', '1.1.1.1', '--dns-search', 'lan',
        '--dns-option', 'ndots:2', '--group-add', '999', '--security-opt', 'no-new-privileges', '--init', '--shm-size', '256m', '--memory', '1g', '--memory-reservation', '512m',
        '--cpus', '1.5', '--cpu-shares', '512', '--cpuset-cpus', '0', '--pids-limit', '300', '--oom-score-adj', '100', '--sysctl', 'net.core.somaxconn=1024', '--tmpfs', '/scratch:size=64m',
        '--tmpfs', '/run', '--log-opt', 'max-size=10m', '--log-opt', 'max-file=3', '--ulimit', 'nofile=1024:2048', '--ulimit', 'nproc=500', '--device', '/dev/null:/dev/mine:rw', '--read-only',
        '--device-cgroup-rule', 'c 42:* rmw', '--annotation', 'my.note=x', '--health-cmd', 'wget -qO- http://localhost:5678/healthz || exit 1', '--health-interval', '30s',
        '--health-timeout', '5s', '--health-retries', '3', '--health-start-period', '20s', '--stop-timeout', '90', '--stop-signal', 'SIGINT', '--restart', 'on-failure:5',
        '-p', '192.168.1.5:5678:5678', '-p', '127.0.0.1:5678:5678', '-p', '9000:9000', '-p', '127.0.0.1:9001:9001/udp', '-p', '127.0.0.1::9002',
        '-v', "$prefix-full-data:/home/node/.n8n", '-v', "${files}:/files:ro", '-v', "$prefix-full-backup:/backup", '--mount', 'type=tmpfs,dst=/t,tmpfs-size=1000000,tmpfs-mode=1770',
        '--network', "$prefix-net", '--network-alias', 'flows', '--ip', '10.213.77.10', '-e', 'A=b') @('start', '--open=no')
    [void](Invoke-Docker network connect "$prefix-net-2" "$prefix-full")
    $dir = New-InstallFolder 'made-full' @{ DOCKER_VOLUME = "$prefix-full-data" }
    $a = Get-Made "$prefix-full" $dir @('-Files')
    Check-Same 'a container with nearly every option of "docker run": nothing would get lost' "$($a['said'])$($a['container.problem']) [$($a['other'])]" '0 ok []'
    Check-Same 'of two addresses, the one that this computer reaches' "$($a['container.ip']) $($a['container.port'])" '127.0.0.1 5678'
    Check-Like 'the log can name what is in the file of its own' " $($a['files.own']) " ' user .* cpus .* labels ports networks volumes restart $'
    Check-Same 'when Docker starts it again, and how often' $a['container.restart'] 'on-failure:5'
    # (Docker Compose 2.24.6 leaves out one of the networks, now and then, when two of them have the same place in the order.)
    $n = (Get-Config $dir).services.n8n.networks
    Check-Same 'each network has a place of its own in the order' "$($n.default.priority) $($n."$prefix-net".priority) $($n."$prefix-net-2".priority)" '3 2 1'
    New-Composed $dir
    # (Docker Compose 2.24 reads annotations and does not use them.)
    $except = if ((Invoke-Docker compose version --short).Text -like '2.24.*') { '^HostConfig.Annotations' } else { '^$' }
    Check-Same 'Docker Compose makes the same container' (Get-Lost "$prefix-full" "$prefix-made-full-n8n" $except) ''
    Check-Same 'and it has nothing that was not there before, but for what compose.yml adds' (Get-Lost "$prefix-made-full-n8n" "$prefix-full" (
        '^Env (COMPOSE_PROJECT_NAME|CONTAINER_NAME|DATA_VOLUME|HOST_IP|HOST_PORT|N8N_VERSION|N8N_RUNNERS_\w+|N8N_VERSION_NOTIFICATIONS_INFO_URL|N8N_CHECK_UPDATES|N8N_UNVERIFIED_PACKAGES_ENABLED|GENERIC_TIMEZONE)=' +
        '|^Label com\.docker\.|^Network \S+_default |^Mount bind \S+local-files /home/node/\.n8n-files True$')) ''
    New-Container 'full-2' @('--privileged', '--pid', 'host', '--ipc', 'host', '--uts', 'host', '--userns', 'host', '--cgroup-parent', '/x', '--memory', '1g', '--memory-swap', '-1',
        '--memory-swappiness', '10', '--oom-kill-disable', '--cpu-period', '50000', '--cpu-quota', '25000', '--no-healthcheck', '--entrypoint', 'sh', '--log-driver', 'none', '--restart', 'always',
        '-v', "$prefix-full-data:/home/node/.n8n") @('-c', 'exec n8n "$@"')
    $dir = New-InstallFolder 'made-full-2' @{ DOCKER_VOLUME = "$prefix-full-data" }
    $a = Get-Made "$prefix-full-2" $dir
    Check-Same 'a container with the other options: nothing would get lost, and it has no address' "$($a['said'])$($a['container.problem']) [$($a['other'])] $($a['container.port'])" '0 ok [] '
    New-Composed $dir
    Check-Same 'Docker Compose makes the same container' (Get-Lost "$prefix-full-2" "$prefix-made-full-2-n8n") ''

    # What Docker Compose cannot make again is named: another container's network, or this computer's, and links to containers.
    New-Container 'host' @('--network', 'host', '--gpus', 'all', '--expose', '99', '-v', "$prefix-full-data:/home/node/.n8n")
    $dir = New-InstallFolder 'made-host' @{ DOCKER_VOLUME = "$prefix-full-data"; HOST_IP = '' }
    $a = Get-Made "$prefix-host" $dir
    Check-Same 'the network of this computer: all devices reach n8n at its own port' "$($a['said']) [$($a['container.ip'])] $($a['container.port']) [$($a['other'])]" '0 ok [] 5678 [--network host]'
    New-Composed $dir
    Check-Same 'the rest is the same' (Get-Lost "$prefix-host" "$prefix-made-host-n8n" '^Network host ') ''
    New-Container 'links' @('--link', "$prefix-old:db", '-P', '--expose', '99', '--cpuset-mems', '0')
    $a = Get-Made "$prefix-links"
    Check-Same 'links and other rare options are named, and a port that Docker chooses at each start is none' "$($a['said']) [$($a['container.port'])] [$($a['other'])]" "0 ok [] [CpusetMems 0, --link $prefix-old]"
    New-Container 'inside' @('--network', "container:$prefix-old")
    Check-Same 'the network of another container' (Get-Made "$prefix-inside")['other'] "--network container:$((Invoke-Docker container inspect "$prefix-old" --format '{{.Id}}').Text.Substring(0, 12))"

    # Files that are only inside the container. What n8n itself and other programs make again does not count, and neither do the
    # places of mounted folders.
    New-Container 'files' @('-v', "$prefix-full-data:/home/node/.n8n", '-v', "${files}:/mine/files")
    foreach ($path in '/home/node/.cache/n8n/a', '/tmp/a', '/home/node/.npm/a', '/home/node/.ash_history', '/home/node/.n8n-files/a') { Add-File "$prefix-files" $path }
    $a = Get-Made "$prefix-files" '' @('-Files')
    Check-Same 'nothing of its own inside the container, but files for workflows' "$($a['other'])|$($a['container.innerfiles'])" '|1'
    Check-Same 'they are only looked for when they are asked for' (Get-Made "$prefix-files")['container.innerfiles'] '0'
    Check-Same 'a container without files for workflows' (Get-Made "$prefix-guide" '' @('-Files'))['container.innerfiles'] '0'
    New-Container 'files-2' @('-v', "$prefix-full-data:/home/node/.n8n", '-v', "${files}:/home/node/.n8n-files/mine")
    Check-Same 'nor does the place of a mounted folder count as one' (Get-Made "$prefix-files-2" '' @('-Files'))['container.innerfiles'] '0'
    foreach ($path in '/home/node/export.csv', '/data/a/b', '/data/a/c', '/data/d') { Add-File "$prefix-files" $path }
    Check-Same 'files of its own inside the container' (Get-Made "$prefix-files" '' @('-Files'))['other'] 'files in the container (/data, /home/node/export.csv)'
    foreach ($path in '/usr/local/bin/ffmpeg', '/etc/passwd', '/mine/note', '/home/node/.ssh/key') { Add-File "$prefix-files" $path }
    Check-Same 'with many, three of them are named' (Get-Made "$prefix-files" '' @('-Files'))['other'] 'files in the container (/data, /etc/passwd, /home/node/.ssh and 3 more)'
    # Data that is only inside the container gets a volume, so it is none of them.
    New-Container 'no-volume' @('-e', 'N8N_USER_FOLDER=/data', '-e', 'DB_SQLITE_DATABASE=/db/n8n.sqlite')
    foreach ($path in '/data/.n8n/config', '/data/.n8n/nodes/a', '/db/n8n.sqlite', '/db/n8n.sqlite-wal', '/db/other') { Add-File "$prefix-no-volume" $path }
    $dir = New-InstallFolder 'made-no-volume'
    $a = Get-Made "$prefix-no-volume" $dir @('-Files', '-Data', '/data/.n8n', '-Copied', '-DatabaseFile', '/db/n8n.sqlite')
    Check-Same 'data that is copied into a volume is none of them' $a['other'] 'files in the container (/db/other)'
    $service = (Get-Config $dir).services.n8n
    Check-Same 'the database is a file in the data folder' $service.environment.DB_SQLITE_DATABASE 'n8n.sqlite'
    Check-Same 'the new volume is where n8n looks for the data' "$(($service.volumes | Where-Object { $_.target -eq '/data/.n8n' }).source) $($service.environment.N8N_USER_FOLDER)" 'n8n_data /data'

    # The rarest: an image of its own, a profile for seccomp, a folder from another image, and no hidden places of Linux.
    [IO.File]::WriteAllText((Join-Path $work 'seccomp.json'), '{"defaultAction":"SCMP_ACT_ALLOW"}')
    [void](Invoke-Docker tag $image "$prefix-own:1")
    $r = Invoke-Docker create --name "$prefix-rare" --security-opt "seccomp=$(Join-Path $work 'seccomp.json')" --security-opt systempaths=unconfined --mount "type=image,source=$prefix-own:1,target=/i" "$prefix-own:1"
    if ($r.Code -ne 0) { Fail-Setup 'the container with rare options' $r.Errors }
    $script:made += "$prefix-rare"
    $dir = New-InstallFolder 'made-rare'
    [void](Invoke-Docker volume create "$prefix-made-rare-data")
    $a = Get-Made "$prefix-rare" $dir @('-Files')
    Check-Same 'an image of its own and other rare things are named' $a['other'] "custom image $prefix-own:1, --security-opt seccomp, --mount type=image,target=/i"
    Check-Same 'which n8n such an image has is not known' $a['container.version'] ''
    New-Composed $dir
    Check-Same 'the rest is the same' (Get-Lost "$prefix-rare" "$prefix-made-rare-n8n" '^HostConfig.(SecurityOpt|RestartPolicy) |^Mount image ') ''

    # n8n's images before 1.50 do not have their version in a label. It is in their settings, where a container can have another one.
    if ((Invoke-Docker commit --change 'ENV N8N_VERSION=1.20.0' --change 'LABEL org.opencontainers.image.version=' "$prefix-old" "$prefix/n8nio/n8n:older").Code -ne 0) { Fail-Setup 'an older image' '' }
    foreach ($more in @(), @('-e', 'N8N_VERSION=9')) {
        $name = "$prefix-older$($more.Count)"
        if ((Invoke-Docker create --name $name @more "$prefix/n8nio/n8n:older").Code -ne 0) { Fail-Setup "the container $name" '' }
        $script:made += $name
        Check-Same "the version of an older image$(if ($more) { ', whatever the container says' })" (Get-Made $name)['container.version'] '1.20.0'
    }

    # Docker cannot say it.
    Check-Like 'a container that is not there' ((Get-Made "$prefix-nothing") | ForEach-Object { "$($_['said']): $($_['container.problem'])" }) '^0 error: .*No such container: \S+-nothing\.$'
    # By its ID: Docker's containerd image store keeps an image that a container uses when only its name is deleted.
    $image = (Invoke-Docker commit "$prefix-old" "$prefix/n8nio/n8n:latest").Text
    if ((Invoke-Docker create --name "$prefix-gone" "$prefix/n8nio/n8n:latest").Code -ne 0) { Fail-Setup 'the container without an image' '' }
    $script:made += "$prefix-gone"
    if ((Invoke-Docker rmi -f $image).Code -ne 0) { Fail-Setup 'deleting an image' '' }
    Check-Same 'the image of the container is gone' ((Get-Made "$prefix-gone") | ForEach-Object { "$($_['said']): $($_['container.problem'])" }) (
        "0 error: The image of this container no longer exists in Docker. Run `"docker pull $prefix/n8nio/n8n:$($N8n[0])`" to download it.")
    $standIn = New-DockerStandIn 'made-down' @(@{ Asked = '.'; Says = @('Cannot connect to the Docker daemon at npipe:////./pipe/docker_engine. Is the docker daemon running?'); Code = 1 })
    Check-Like 'Docker has stopped' (Get-Made 'x' '' @('-DockerPath', $standIn.Path))['container.problem'] '^Cannot connect to the Docker daemon'

    # Data in a folder of this computer, and data in another place in the container.
    $here = Join-Path $work 'my data'
    New-Item -ItemType Directory -Path $here -Force | Out-Null
    New-Container 'folder' @('-p', '127.0.0.1:5678:5678', '-v', "${here}:/home/node/.n8n", '-v', "${files}:/home/node/.n8n-files")
    $dir = New-InstallFolder 'made-folder'
    $a = Get-Made "$prefix-folder" $dir @('-Data', '/home/node/.n8n')
    New-Composed $dir
    Check-Same 'data in a folder, and a files folder of its own' "$($a['said'])$($a['container.problem']) $(Get-Lost "$prefix-folder" "$prefix-made-folder-n8n" '^HostConfig.RestartPolicy')" '0 ok '
    Check-Same 'nothing else is mounted' (((Get-Config $dir).services.n8n.volumes | ForEach-Object { "$($_.type) $($_.target)" } | Sort-Object) -join ', ') 'bind /home/node/.n8n, bind /home/node/.n8n-files'
    New-Container 'place' @('-p', '127.0.0.1:5678:5678', '-e', 'N8N_USER_FOLDER=/data', '-v', "$prefix-full-data:/data", '-v', "$prefix-full-backup:/backup:ro", '--restart', 'unless-stopped')
    $dir = New-InstallFolder 'made-place' @{ DOCKER_VOLUME = "$prefix-full-data" }
    $a = Get-Made "$prefix-place" $dir @('-Data', '/data')
    New-Composed $dir
    Check-Same 'data in another place in the container' "$($a['said'])$($a['container.problem']) $(Get-Lost "$prefix-place" "$prefix-made-place-n8n")" '0 ok '
    Check-Same 'the folder "n8n files" is there, and no empty second volume' (((Get-Config $dir).services.n8n.volumes | ForEach-Object { "$($_.type) $($_.target)" } | Sort-Object) -join ', ') 'bind /home/node/.n8n-files, volume /backup, volume /data'
    $config = Get-Config $dir
    Check-Same '.env still says which volume has the data' "$($config.volumes.(($config.services.n8n.volumes | Where-Object { $_.target -eq '/data' }).source).name) $(([IO.File]::ReadAllText((Join-Path $dir 'compose.override.yml'))) -match 'source: n8n_data')" "$prefix-full-data True"

    # A volume that has the name which compose.yml uses for the one with the data.
    $r = Invoke-Docker volume create n8n_data --label "made-by=$prefix"
    New-Container 'second' @('-v', "$prefix-full-data:/home/node/.n8n", '-v', 'n8n_data:/old', '-v', "$prefix-full-backup:/home/node/.n8n/backup", '--restart', 'unless-stopped')
    $dir = New-InstallFolder 'made-second' @{ DOCKER_VOLUME = "$prefix-full-data" }
    $a = Get-Made "$prefix-second" $dir @('-Data', '/home/node/.n8n')
    New-Composed $dir
    Check-Same 'another volume with the name n8n_data' "$($a['said'])$($a['container.problem']) $(Get-Lost "$prefix-second" "$prefix-made-second-n8n")" '0 ok '

    # Folders of Windows, as Docker Desktop, PowerShell, Git Bash and Linux inside Windows write them. A stand-in for docker says
    # how the container was made: typed, or for a container of a compose.yml in Mounts; Docker Desktop's own name for the folder; and
    # its label with what was typed.
    $places = @(
        @('C:\files', 'C:\files', '', 'C:\files'), @('c:/files/x', '/run/desktop/mnt/host/c/files/x', 'c:\files\x', 'c:\files\x'),
        @('d:/my files', '/run/desktop/mnt/host/d/my files', '', 'd:/my files'), @('/d/my files', '/run/desktop/mnt/host/d/my files', '', 'D:\my files'),
        @('//c/Users/Ken', '/run/desktop/mnt/host/c/Users/Ken', '', 'C:\Users\Ken'), @('/mnt/c/files', '/run/desktop/mnt/host/c/files', '', 'C:\files'),
        @('', '/host_mnt/c/it''s $x', '', 'C:\it''s $x'), @('', '/run/desktop/mnt/host/e', '', 'E:\'), @('\\server\share\n8n', '/x/y', '', '\\server\share\n8n'),
        @('/var/run/docker.sock', '/run/host-services/docker.proxy.sock', '', '/var/run/docker.sock'), @('//var/run/docker.sock', '/run/docker.sock', '', '/var/run/docker.sock'),
        @('/home/ken/files', '/run/desktop/mnt/host/wsl/docker-desktop-bind-mounts/Ubuntu/1f', '/home/ken/files', ''))
    function New-WindowsStandIn([string]$name, $places) {
        $binds = @(); $mounts = @(); $labels = @{ 'org.opencontainers.image.version' = '2.46.6' }; $real = @(); $inLabels = @()
        for ($i = 0; $i -lt $places.Count; $i++) {
            $typed, $source, $label, $wanted = $places[$i]
            if ($typed) { $binds += "${typed}:/p$i$(if ($i % 2) { ':ro' })" }
            if ($label) { $inLabels += "label desktop.docker.io/binds/$i/Source=$label", "label desktop.docker.io/binds/$i/SourceKind=hostFile", "label desktop.docker.io/binds/$i/Target=/p$i" }
            $real += "real $(ConvertTo-Json -Compress @{ Type = 'bind'; Source = $source; Destination = "/p$i" })"
            $mounts += @{ Type = 'bind'; Source = $source; Destination = "/p$i"; Mode = ''; RW = -not ($i % 2); Propagation = 'rprivate' }
            if ($label) { $labels["desktop.docker.io/binds/$i/Source"] = $label; $labels["desktop.docker.io/binds/$i/Target"] = "/p$i"; $labels["desktop.docker.io/binds/$i/SourceKind"] = 'hostFile' }
        }
        $usual = @{ NetworkMode = 'bridge'; AutoRemove = $false; RestartPolicy = @{ Name = 'no'; MaximumRetryCount = 0 } }
        $host_ = $usual + @{ Binds = $binds; PortBindings = @{ '5678/tcp' = @(@{ HostIp = ''; HostPort = '5678' }) } }
        $say = { param($id, $labels, $hostConfig, $mounts) ConvertTo-Json -Compress -Depth 7 @{ Id = $id; Image = 'sha256:1'; State = @{ Running = $true }; Mounts = @($mounts); HostConfig = $hostConfig
            Config = @{ Env = @('A=b'); Labels = $labels; Image = 'n8nio/n8n' }; NetworkSettings = @{ Networks = @{ bridge = @{} } } } }
        return New-DockerStandIn $name @(
            @{ Asked = '^container inspect .*desktop\.docker\.io.* made$'; Code = 0; Prints = $inLabels + $real + @($binds | ForEach-Object { "bind $_" }) },
            @{ Asked = '^container inspect .* made$'; Code = 0; Prints = (& $say 'a1' $labels $host_ $mounts) }, @{ Asked = '^create '; Code = 0; Prints = @('b2') },
            @{ Asked = '^container inspect .* b2$'; Code = 0; Prints = (& $say 'b2' @{} $usual @()) }, @{ Asked = '^ps '; Code = 0; Prints = @('b2') }, @{ Asked = '^(rm -v b2|image inspect .*|diff made)$'; Code = 0 })
    }
    $standIn = New-WindowsStandIn 'made-windows' $places
    $dir = New-InstallFolder 'made-windows-files'
    $os = $env:OS
    try {
        $env:OS = 'Windows_NT'
        $a = Get-Made 'made' $dir @('-DockerPath', $standIn.Path)
        Check-Same 'folders of Windows: only the one inside Linux is lost, and it is named' "$($a['said'])$($a['container.problem']) [$($a['other'])]" '0 ok [folder /home/ken/files]'
        $b = Get-Made 'made' '' @('-DockerPath', $standIn.Path, '-Data', '/p11')
        Check-Same 'when it has the data, the container cannot be taken over' "$($b['said'])" '0 error'
        Check-Same 'and the reason says so' $b['container.problem'] 'The data folder /home/ken/files is in the Linux file system and cannot be used by Setup.'
    }
    finally { $env:OS = $os }
    $volumes = (Get-Config $dir).services.n8n.volumes
    for ($i = 0; $i -lt $places.Count - 1; $i++) {
        $typed, $real, $label, $wanted = $places[$i]
        $v = $volumes | Where-Object { $_.target -eq "/p$i" }
        Check-Same "the folder $(if ($typed) { $typed } else { $real })" "$($v.source.Replace('$$', '$'))$(if ($v.read_only) { ' ro' })" "$wanted$(if ($i % 2) { ' ro' })"
    }

    foreach ($name in $script:made) { [void](Invoke-Docker rm -f $name) }
    foreach ($name in 'made-old', 'made-guide', 'made-odd', 'made-names', 'made-full', 'made-full-2', 'made-host', 'made-folder', 'made-place', 'made-second', 'made-rare') { [void](Invoke-Program 'docker' @('compose', 'down') (Join-Path $work $name)) }
    Check-Same 'nothing is left behind in Docker' (Invoke-Docker ps -a -q --no-trunc).Lines.Count $left
    [void](Invoke-Docker compose -p "$prefix-odd" down)
    [void](Invoke-Docker rmi "$prefix-own:1" "$prefix/n8nio/n8n:older")
    [void](Invoke-Docker volume rm "$prefix-old-data" "$prefix-made-odd-data" "$prefix-made-rare-data" "$prefix-full-data" "$prefix-full-backup")
    if ((Invoke-Docker volume inspect n8n_data --format '{{json .Labels}}').Text -match $prefix) { [void](Invoke-Docker volume rm n8n_data) }
    [void](Invoke-Docker network rm "$prefix-net" "$prefix-net-2")
    [void](Invoke-Docker rmi "docker.n8n.io/n8nio/n8n:$prefix")
}

# ---------------------------------------------------------------------------
# read-settings.ps1: the settings of an n8n without Docker, for "Move to Docker"
# ---------------------------------------------------------------------------

if (Start-Part 'move') {
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }

    # Writes variables as "set" prints them in Windows, or as "env -0" does in Linux.
    function Write-Variables([string]$file, [string[]]$settings, [bool]$linux) {
        if ($linux) { [IO.File]::WriteAllText($file, (($settings | ForEach-Object { "$_`0" }) -join '')) }
        else { [IO.File]::WriteAllText($file, (($settings | ForEach-Object { "$_`r`n" }) -join ''), (New-Object Text.UnicodeEncoding $false, $false)) }
    }
    # Asks read-settings.ps1 about an n8n: $without are the variables that were there without its settings file, and $file the ones that
    # it sets. With a folder, the script also writes the files there. $dotenv is the file .env that the old n8n reads.
    function Get-Moved([string[]]$file, [string[]]$without = @(), [string]$dir = '', [string]$dotenv = '', [switch]$Linux, [string[]]$more = @()) {
        $answer = Join-Path $work 'moved.ini'
        if (Test-Path $answer) { Remove-Item $answer }
        $here = if ($Linux) { 'HOME=/home/ken', 'PATH=/usr/bin', 'PWD=/mnt/c/Users/Ken', 'SHLVL=0', 'WSL_DISTRO_NAME=Ubuntu' }
                else { 'ALLUSERSPROFILE=C:\ProgramData', 'Path=C:\Windows;C:\Windows\System32', 'ProgramFiles(x86)=C:\Program Files (x86)', 'USERPROFILE=C:\Users\Ken' }
        $here += $without
        $names = @($file | ForEach-Object { ($_ -split '=')[0] })
        $there = @($here | Where-Object { $names -notcontains ($_ -split '=')[0] }) + $file
        Write-Variables (Join-Path $work 'before.txt') $here $Linux
        Write-Variables (Join-Path $work 'after.txt') $there $Linux
        $more += '-Before', (Join-Path $work 'before.txt'), '-After', (Join-Path $work 'after.txt'), '-Answer', $answer, '-TimeZone', 'Europe/Berlin'
        if ($Linux) { $more += '-Linux', '-DataFolder', '/home/ken/.n8n' } else { $more += '-DataFolder', 'C:\Users\Ken\.n8n' }
        if ($dotenv) { [IO.File]::WriteAllText((Join-Path $work 'old.env'), $dotenv); $more += '-DotEnv', (Join-Path $work 'old.env') }
        if ($dir) { $more += '-EnvFile', (Join-Path $dir '.env'), '-OverrideFile', (Join-Path $dir 'compose.override.yml') }
        $r = Invoke-Script 'read-settings.ps1' $more
        $a = Read-Answer $answer
        $a['said'] = "$($r.Code) $($a['settings.state'])$($a['settings.problem'])$(if ($r.Errors) { ' ' + $r.Errors })"
        return $a
    }
    function Get-Env([string]$dir) { return (Get-Config $dir).services.n8n.environment }
    function Get-Text([string]$dir) { return [IO.File]::ReadAllText((Join-Path $dir '.env')) }

    # The settings file as Setup writes it for an install in a folder of its own.
    $usual = 'N8N_HOME=C:\n8n', 'N8N_USER_FOLDER=C:\n8n', 'N8N_PORT=5678', 'N8N_LISTEN_ADDRESS=127.0.0.1', 'N8N_HOST=localhost', 'N8N_PROTOCOL=http',
        'N8N_SECURE_COOKIE=true', 'N8N_RUNNERS_BROKER_PORT=5679', 'N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS=false', 'Path=C:\n8n\node;C:\Windows'
    $new = $usual + 'N8N_UNVERIFIED_PACKAGES_ENABLED=false', 'GENERIC_TIMEZONE=Europe/Paris', 'N8N_CHECK_UPDATES=0'
    $dir = New-InstallFolder 'move-new'
    $before = Get-Text $dir
    $a = Get-Moved $new @() $dir
    Check-Same 'the settings file as Setup writes it: port, address and time zone' "$($a['said']) $($a['settings.port']) $($a['settings.ip']) $($a['settings.timezone'])" '0 ok 5678 127.0.0.1 Europe/Paris'
    Check-Same 'its settings are in .env, the time zone of Windows is there for Code nodes, and nothing else is changed' (Get-Text $dir) (
        $before.Replace('GENERIC_TIMEZONE=Europe/Berlin', 'GENERIC_TIMEZONE=Europe/Paris').Replace('N8N_CHECK_UPDATES=1', 'N8N_CHECK_UPDATES=0') +
        "`n# Settings from the previous installation:`nN8N_SECURE_COOKIE=true`n")
    Check-Same 'the log can name them without their values' "$($a['files.names']) / $($a['files.runner']) / [$($a['settings.later'])]" 'GENERIC_TIMEZONE N8N_CHECK_UPDATES N8N_SECURE_COOKIE N8N_UNVERIFIED_PACKAGES_ENABLED TZ / 1 / []'
    Check-Same 'it needs no file next to compose.yml' (Test-Path (Join-Path $dir 'compose.override.yml')) $false
    Check-Same 'Code nodes, unverified community nodes and the cookie' "$($a['settings.codenodes']) $($a['settings.unverified']) $($a['settings.cookie'])" 'runner false true'

    # Up to version 0.3.1 the settings file had no time zone, and n8n takes the one of New York then.
    $dir = New-InstallFolder 'move-old'
    $before = Get-Text $dir
    $a = Get-Moved $usual @() $dir
    Check-Same 'without a time zone it is the one that n8n took by itself' "$($a['said']) $($a['settings.timezone'])" '0 ok America/New_York'
    Check-Same 'and .env says so above that line' (Get-Text $dir) (
        $before.Replace('GENERIC_TIMEZONE=Europe/Berlin', "# This installation used the n8n default time zone until now. Change it if required.`nGENERIC_TIMEZONE=America/New_York") +
        "`n# Settings from the previous installation:`nN8N_SECURE_COOKIE=true`n")

    # Which address on this computer it had.
    foreach ($case in @(@('0.0.0.0', ''), @('::', ''), @('localhost', '127.0.0.1'), @('::1', '127.0.0.1'), @('192.168.1.20', '192.168.1.20'), @('fe80::1', '[fe80::1]'))) {
        $a = Get-Moved ($usual -replace '^N8N_LISTEN_ADDRESS=.*', "N8N_LISTEN_ADDRESS=$($case[0])")
        Check-Same "the address $($case[0])" "$($a['said']) [$($a['settings.ip'])]" "0 ok [$($case[1])]"
    }
    $a = Get-Moved @('N8N_HOME=C:\n8n')
    Check-Same 'without an address and a port, n8n takes all devices and 5678' "$($a['said']) [$($a['settings.ip'])] $($a['settings.port']) [$($a['settings.address'])]" '0 ok [] 5678 []'
    $a = Get-Moved ($usual + 'N8N_PORT=" 5680 "' | Where-Object { $_ -ne 'N8N_PORT=5678' })
    Check-Same 'a port with quotes and blanks around it, and the web address that n8n made of it' "$($a['said']) $($a['settings.port']) $($a['settings.address'])" '0 ok 5680 http://localhost:5680/'
    $a = Get-Moved ('N8N_PORT=5680', 'N8N_HOST=office-pc', 'N8N_PROTOCOL=https', 'N8N_PATH=/flows/')
    Check-Same 'with another name, protocol and path' $a['settings.address'] 'https://office-pc:5680/flows/'
    foreach ($name in 'N8N_WEBHOOK_URL', 'WEBHOOK_URL') {
        $a = Get-Moved ('N8N_PORT=5680', "$name=http://localhost:5680/")
        Check-Same "an address that somebody wrote in $name is the one" "[$($a['settings.address'])] $($a['files.names'])" '[] '
    }

    # Settings that somebody wrote, with what Windows and Docker Compose take for something else.
    $dir = New-InstallFolder 'move-own'
    $own = 'N8N_EDITOR_BASE_URL=https://n8n.example.com', 'N8N_ENCRYPTION_KEY=a b#c$d^e!f%g&h', 'EXECUTIONS_DATA_MAX_AGE=168', 'MY_KEY=it''s "both"', 'My name=J\u{f8}rgen',
        'N8N_SMTP_PASS=C:x', 'QUEUE_HEALTH_CHECK_ACTIVE=true', 'EMPTY_LOOKING= ', 'N8N_PATH=/n8n/', 'N8N_TEMPLATES_HOST=https://localhosts.example.com/'
    $own = $own | ForEach-Object { $_.Replace('\u{f8}', [string][char]0xf8) }
    $a = Get-Moved ($new + $own) @() $dir
    $there = Get-Env $dir
    foreach ($setting in $own) {
        $name, $value = $setting -split '=', 2
        Check-Same "the setting $name" $there.$name.Replace('$$', '$') $value
    }
    Check-Same 'a name that .env cannot have is in the other file' "$($a['said']) $($a['files.own'])" '0 ok environment'
    Check-Same 'none of them waits' "[$($a['settings.later'])]" '[]'

    # What Windows itself has.
    $windows = 'N8N_LOG_LEVEL=debug', 'https_proxy=http://proxy.example.com:3128', 'n8n_metrics=true', 'NODE_OPTIONS=--max-old-space-size=4096', 'NO_PROXY=localhost,127.0.0.1',
        'OneDrive=C:\Users\Ken\OneDrive', 'MY_OWN=not for n8n', 'N8N_PORT=1234', 'EXECUTIONS_TIMEOUT=60', 'NODE_TLS_REJECT_UNAUTHORIZED=0', 'NODE_HOME=C:\node', 'N8N_DEFAULT_LOCALE=de'
    $dir = New-InstallFolder 'move-windows'
    $a = Get-Moved ($new + 'EXECUTIONS_TIMEOUT=90') $windows $dir
    Check-Same 'settings of n8n that Windows has count, others do not' "$($a['said']) $($a['files.names']) [$($a['settings.later'])]" (
        '0 ok EXECUTIONS_TIMEOUT GENERIC_TIMEZONE HTTPS_PROXY N8N_CHECK_UPDATES N8N_DEFAULT_LOCALE N8N_LOG_LEVEL N8N_METRICS N8N_SECURE_COOKIE ' +
        'N8N_UNVERIFIED_PACKAGES_ENABLED NODE_OPTIONS NODE_TLS_REJECT_UNAUTHORIZED NO_PROXY TZ []')
    $there = Get-Env $dir
    Check-Same 'the settings file wins, and names get the letters that n8n gives them' "$($there.EXECUTIONS_TIMEOUT) $($there.HTTPS_PROXY) $($there.NO_PROXY) $($there.N8N_METRICS)" '90 http://proxy.example.com:3128 localhost,127.0.0.1 true'

    # Folders and addresses of this computer.
    $dir = New-InstallFolder 'move-places'
    $places = 'N8N_CUSTOM_EXTENSIONS=C:\n8n nodes;D:\more', 'NODE_EXTRA_CA_CERTS=d:/certs/ca.pem', 'N8N_LOG_FILE_LOCATION=\\server\logs\n8n.log', 'QUEUE_BULL_REDIS_HOST=localhost',
        'HTTP_PROXY=http://ken:secret@127.0.0.1:3128', 'N8N_SMTP_HOST=::1', 'N8N_OTEL_URL=http://[::1]:4318/', 'NODE_OPTIONS=--require C:\hooks\start.js', 'N8N_WEBHOOK_URL=http://localhost:5678/x'
    $a = Get-Moved ($new + $places) @() $dir
    $there = Get-Env $dir
    $later = 'HTTP_PROXY NODE_EXTRA_CA_CERTS NODE_OPTIONS N8N_CUSTOM_EXTENSIONS N8N_LOG_FILE_LOCATION N8N_OTEL_URL N8N_SMTP_HOST QUEUE_BULL_REDIS_HOST'
    Check-Same 'they are named' "$($a['said']) $((@($a['settings.later'] -split ' ') | Sort-Object) -join ' ')" "0 ok $((@($later -split ' ') | Sort-Object) -join ' ')"
    Check-Same 'n8n does not get them' (@($later -split ' ' | Where-Object { $null -ne $there.$_ }) -join ' ') ''
    Check-Same 'an address for the browser stays' $there.N8N_WEBHOOK_URL 'http://localhost:5678/x'
    Check-Like 'they are in .env with a # in front' (Get-Text $dir) ('(?s)\n# Disabled because the values refer to folders or addresses of this computer[^\n]*\n(# [^\n]*\n)*(#\w+=[^\n]*\n){8}')
    Check-Like 'as Docker Compose reads them when the # is taken away' (Get-Text $dir) "\n#N8N_CUSTOM_EXTENSIONS='C:\\n8n nodes;D:\\more'\n"
    # A place in the data folder has another name in Docker, and the data goes there.
    $dir = New-InstallFolder 'move-inside'
    $a = Get-Moved ($new + 'N8N_BINARY_DATA_STORAGE_PATH=c:\users\ken\.n8n\files\bin', 'DB_SQLITE_DATABASE=db\flows.sqlite', 'N8N_CUSTOM_EXTENSIONS=C:\Users\Ken\.n8n\a;C:\Users\Ken\.n8n\b',
        'N8N_STORAGE_PATH=C:\Users\Ken\.n8n-other') @() $dir
    $there = Get-Env $dir
    Check-Same 'folders in the data folder' "$($there.N8N_BINARY_DATA_STORAGE_PATH) $($there.DB_SQLITE_DATABASE) $($there.N8N_CUSTOM_EXTENSIONS) [$($a['settings.later'])]" (
        '/home/node/.n8n/files/bin db/flows.sqlite /home/node/.n8n/a;/home/node/.n8n/b [N8N_STORAGE_PATH]')

    # n8n on Windows reads a file .env in the folder that it starts in too. What the settings file has wins.
    $dir = New-InstallFolder 'move-dotenv'
    $text = "# mine`nexport N8N_METRICS=true # yes`nN8N_LOG_LEVEL: 'debug'`nGENERIC_TIMEZONE=Asia/Tokyo`nMY_TEXT=`"a\nb`"`nN8N_LOG_LEVEL=info`nN8N_PORT=9999`nCOMPOSE_PROJECT_NAME=other`nHOST_PORT=1`nN8N_VERSION=1.0.0`nN8N_RUNNERS_AUTH_TOKEN=old`n"
    $a = Get-Moved ($usual + 'N8N_CHECK_UPDATES=1') @() $dir $text
    $there = Get-Env $dir
    Check-Same 'the file .env of the old n8n' "$($a['said']) $($a['settings.port']) $($a['settings.timezone']) $($a['files.names'])" (
        '0 ok 5678 Asia/Tokyo GENERIC_TIMEZONE MY_TEXT N8N_CHECK_UPDATES N8N_LOG_LEVEL N8N_METRICS N8N_SECURE_COOKIE TZ')
    Check-Same 'is read as n8n reads it' "$($there.N8N_METRICS) $($there.N8N_LOG_LEVEL) $($there.MY_TEXT)" "true info a`nb"
    Check-Same 'the names of Docker Compose in it are not for this one' "$((Get-Config $dir).name)" "$prefix-move-dotenv"

    # Inside Linux. The start script has 0.0.0.0, but only this computer reaches that n8n.
    $linux = 'PATH=/home/ken/.nvm/bin:/usr/bin', 'PWD=/home/ken', 'OLDPWD=/mnt/c/Users/Ken', 'SHLVL=1', '_=/usr/bin/env', 'N8N_USER_FOLDER=/home/ken', 'N8N_PORT=5700', 'N8N_RUNNERS_BROKER_PORT=5701',
        'N8N_PROTOCOL=http', 'N8N_HOST=localhost', 'N8N_LISTEN_ADDRESS=0.0.0.0', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true',
        'N8N_VERSION_NOTIFICATIONS_INFO_URL=https://github.com/kenneth-leander/n8n-windows-community-installer#update-n8n'
    $dir = New-InstallFolder 'move-linux'
    $a = Get-Moved ($linux + "MY_LINES=a`nb=c", 'EXECUTIONS_DATA_PRUNE=true', 'N8N_SECURE_COOKIE=false', 'N8N_CUSTOM_EXTENSIONS=/home/ken/nodes', 'N8N_ENDPOINT_REST=rest/home',
        'NODE_EXTRA_CA_CERTS=/etc/ssl/ca.pem', 'N8N_LOG_FILE_LOCATION=/mnt/c/logs/n8n.log', 'N8N_PATH=/n8n/', 'N8N_STORAGE_PATH=/home/ken/.n8n/storage') @('N8N_LOG_LEVEL=debug', 'LANG=C.UTF-8', 'NAME=pc') $dir '' -Linux
    Check-Same 'inside Linux: port, address and cookie' "$($a['said']) $($a['settings.port']) $($a['settings.ip']) $($a['settings.address']) $($a['settings.cookie'])" '0 ok 5700 127.0.0.1 http://localhost:5700/n8n/ false'
    Check-Same 'what its start script sets is taken' $a['files.names'] 'EXECUTIONS_DATA_PRUNE MY_LINES N8N_ENDPOINT_REST N8N_LOG_LEVEL N8N_PATH N8N_SECURE_COOKIE N8N_STORAGE_PATH N8N_UNVERIFIED_PACKAGES_ENABLED TZ'
    Check-Same 'and folders of Linux wait' $a['settings.later'] 'N8N_CUSTOM_EXTENSIONS N8N_LOG_FILE_LOCATION NODE_EXTRA_CA_CERTS'
    $there = Get-Env $dir
    Check-Same 'a value of two lines, and a place in the data folder' "$($there.MY_LINES) $($there.N8N_STORAGE_PATH)" "a`nb=c /home/node/.n8n/storage"
    $dir = New-InstallFolder 'move-letters'
    $a = Get-Moved ($linux + 'my_key=x', 'MY_KEY=y') @() $dir -Linux
    Check-Like 'two names that differ in capital letters' "$($a['said'])`n$((Invoke-Program 'docker' @('compose', 'config') $dir).Text)" '(?s)^0 ok\n.*MY_KEY: "?y"?\n.*my_key: x\n'
    $a = Get-Moved ($linux + 'N8N_VERSION_NOTIFICATIONS_INFO_URL=https://example.com/' | Where-Object { $_ -notmatch 'INFO_URL=.*github' }) @() '' "N8N_METRICS=true`n" -Linux
    Check-Same 'without a folder nothing is written, but the answer is the same' "$($a['said']) $($a['settings.port']) [$($a['files.names'])]" '0 ok 5700 []'

    # Another sandbox for the Assistant of n8n than the one that Setup can add.
    foreach ($case in @(@('N8N_INSTANCE_AI_SANDBOX_PROVIDER=daytona', 'daytona'), @('N8N_SANDBOX_SERVICE_URL="http://localhost:8080"', 'http://localhost:8080'),
            @('N8N_INSTANCE_AI_SANDBOX_PROVIDER=n8n-sandbox', ''), @('N8N_LOG_LEVEL=info', ''))) {
        $a = Get-Moved ($new + $case[0])
        Check-Same "its sandbox with $($case[0])" "$($a['said']) [$($a['settings.sandbox'])]" "0 ok [$($case[1])]"
    }

    # Modules that the container for Code nodes does not have.
    $dir = New-InstallFolder 'move-code'
    $a = Get-Moved ($new + 'NODE_FUNCTION_ALLOW_EXTERNAL=axios') @() $dir
    Check-Same 'Code nodes that need other modules go on running inside n8n' "$($a['said']) $($a['settings.codenodes']) $($a['files.runner']) $((Get-Env $dir).NODE_FUNCTION_ALLOW_EXTERNAL)" '0 ok inside 0 axios'
    Check-Like 'and .env says why' (Get-Text $dir) '(?s)# Code nodes run in the n8n container.*\nN8N_RUNNERS_MODE=internal\n'

    # When the settings file could not be run, there is nothing in the answer of Windows.
    [IO.File]::WriteAllText((Join-Path $work 'after.txt'), '')
    $r = Invoke-Script 'read-settings.ps1' @('-Before', (Join-Path $work 'none.txt'), '-After', (Join-Path $work 'after.txt'), '-Answer', (Join-Path $work 'moved.ini'), '-TimeZone', 'Europe/Berlin')
    $a = Read-Answer (Join-Path $work 'moved.ini')
    Check-Like 'a file that is not there is a reason' "$($r.Code) $($a['settings.state']) $($a['settings.problem'])" '^0 error .*none\.txt'
}

# ---------------------------------------------------------------------------
# moved-workflows.js, first part: which workflows name something of the old computer. It runs inside the new container
# ---------------------------------------------------------------------------

if (Start-Part 'find') {
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
    $dir = Join-Path $work 'find'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $image = "docker.io/n8nio/n8n:$($N8n[1])"
    # A workflow with one node for every pair of a type and its parameters.
    function New-Workflow([string]$name, [object[]]$nodes) {
        $script:made++
        $list = for ($i = 0; $i -lt $nodes.Count; $i += 2) {
            [ordered]@{ id = "n$i"; name = "Step $($i / 2 + 1)"; type = "n8n-nodes-base.$($nodes[$i])"; typeVersion = 1; position = @(0, $i); parameters = $nodes[$i + 1] }
        }
        return [ordered]@{ id = "wf$($script:made)"; name = $name; active = $false; connections = @{}; settings = @{}; nodes = @($list) }
    }
    # Runs commands in a new container of n8n. They all run at the same time, because n8n needs some seconds for each.
    function Start-Find([string]$name, [string]$command) {
        $r = Invoke-Docker run -d --name "$prefix-find-$name" --network none -v "${dir}:/in:ro" --entrypoint sh $image -c $command
        if ($r.Code -ne 0) { Fail-Setup "the container $name" $r.Errors }
    }
    # What they printed.
    function Read-Find([string]$name) {
        [void](Invoke-Docker wait "$prefix-find-$name")
        $r = Invoke-Docker logs "$prefix-find-$name"
        [void](Invoke-Docker rm "$prefix-find-$name")
        return $r
    }
    # What it says about a workflow: the kinds and what it uses.
    function Get-Found($r, [string]$name) { return (@($r.Lines | Where-Object { $_ -like "look`t$name`t*" }) -join "`n") -replace "^look`t[^`t]*`t" }
    # The addresses that can be changed in it: each with the new one, and A when n8n opens it.
    function Get-Changes($r, [string]$name) {
        return @($r.Lines | Where-Object { $_ -like "change`t*`t$name`t*" } | ForEach-Object { ($_ -split "`t")[3..5] -join ' ' }) -join ', '
    }

    $script:made = 0
    $all = @(
        New-Workflow 'Ask my local AI' @('httpRequest', @{ url = 'http://localhost:11434/api/chat' })
        New-Workflow 'Save invoices' @('readWriteFile', @{ fileName = 'C:\Users\Anna\Documents\Invoices\{{ $json.name }}.pdf' })
        New-Workflow 'Forward slashes' @('readWriteFile', @{ fileSelector = 'D:/scans/*.pdf' })
        New-Workflow 'Own webhook' @('httpRequest', @{ url = 'http://localhost:5678/webhook/x' })
        New-Workflow 'Own webhook, other port' @('httpRequest', @{ url = '=http://127.0.0.1:5680/webhook/x' })
        New-Workflow 'Network share' @('readWriteFile', @{ fileSelector = '\\NAS\share\in\*.csv' })
        New-Workflow 'Nothing special' @('httpRequest', @{ url = 'https://example.com/a?b=c:d'; note = 'ratio 3:1, see https://x.y/z or localhost.example.com or mylocalhost' }, 'stickyNote', @{ content = 'see C:\notes and http://localhost:1' })
        New-Workflow 'Code with a path' @('code', @{ jsCode = 'const p = ''C:\\temp\\a.txt''; return [{json:{p}}]' })
        New-Workflow 'Runs a command' @('executeCommand', @{ command = 'net use Z: \\NAS\x /user:ken secret' })
        New-Workflow 'Linux path' @('readWriteFile', @{ fileSelector = '/mnt/c/Users/Anna/a.txt' }, 'readWriteFile', @{ fileName = '/home/anna/out.txt' }, 'readWriteFile', @{ fileName = '/home/node/.n8n-files/x' })
        New-Workflow 'Database text' @('code', @{ jsCode = "connect('postgres://u:secret@localhost:5432/db'); fetch(``http://[::1]:8080/x``)" })
        New-Workflow 'Settings of a node' @('httpRequest', @{ url = 'https://example.com'; options = @{ proxy = 'http://ken:secret@127.0.0.1:3128' } })
        New-Workflow 'A text' @('set', @{ assignments = @{ assignments = @(@{ id = 'a'; name = 'a'; value = 'http://localhost:3002/x'; type = 'string' }) } })
        New-Workflow 'Opened and a text' @('set', @{ value = 'http://localhost:3003' }, 'httpRequest', @{ url = @{ __rl = $true; mode = 'url'; value = 'http://localhost:3003/a' } })
        New-Workflow 'Opened by a browser' @('respondToWebhook', @{ redirectURL = 'http://localhost:3004/done' }, 'slack', @{ blocks = @{ url = 'http://localhost:3004' } },
            'httpRequest', @{ url = @{ __rl = $true; value = 'https://example.com'; cachedResultUrl = 'http://localhost:3004' } })
        New-Workflow 'Own address in code' @('code', @{ jsCode = "const http = require('http'); http.get('http://localhost:5678/x')" })
        New-Workflow 'Own address in Python' @('code', @{ language = 'pythonNative'; pythonCode = 'get("http://localhost:5678/x")' })
        New-Workflow 'Own address by n8n' @('code', @{ jsCode = "return this.helpers.httpRequest('http://localhost:5678/x') // and http://localhost:5680/x" })
        New-Workflow 'Watches a folder' @('localFileTrigger', @{ triggerOn = 'folder'; path = 'C:\in'; events = @('add') })
        New-Workflow "J$([char]0xf8)rgens`tfile" @('readWriteFile', @{ fileName = "C:\$([char]0x30c7)\$([char]0xf8).txt" }, 'httpRequest', @{ url = 'http://localhost:11434/a' }, 'httpRequest', @{ url = 'http://localhost:11434/b' })
    )
    [IO.File]::WriteAllText((Join-Path $dir 'workflows.json'), (ConvertTo-Json $all -Depth 9))
    [IO.File]::WriteAllText((Join-Path $dir 'credentials.json'), '[{"id":"c1","name":"one","type":"httpBasicAuth","data":{"user":"u","password":"p"}},{"id":"c2","name":"two","type":"httpBasicAuth","data":{"user":"u","password":"p"}}]')
    # An n8n that had port 5680, in workflows that also use another program, at port 5678. The addresses of the first workflow are changed
    # at once, those of the second one after the other.
    $two = @('httpRequest', @{ url = 'http://localhost:5680/own' }, 'httpRequest', @{ url = 'http://localhost:5678/other' })
    [IO.File]::WriteAllText((Join-Path $dir 'two.json'), (ConvertTo-Json @((New-Workflow 'At once' $two), (New-Workflow 'In two steps' $two)) -Depth 9))
    [IO.File]::WriteAllText((Join-Path $dir 'two.js'), @'
const text = require('node:fs').readFileSync(0, 'utf8');
const [, , step] = process.argv;
if (step === 'now') console.log(JSON.parse(text).map((w) => [w.name, ...w.nodes.map((node) => node.parameters.url)].join(' ')).sort().join('\n'));
else {
  const isFirst = (row) => row[2] === 'At once' || row[3].endsWith(':5680');
  const rows = text.split('\n').map((line) => line.split('\t')).filter((row) => row[0] === 'change' && isFirst(row) === (step === 'first'));
  console.log(`'use strict';\nconst chosen = ${JSON.stringify(rows.map(([, id, , from, to]) => [id, from, to]))};`);
}
'@)
    if (Test-Path (Join-Path $scripts 'moved-workflows.js')) { Copy-Item (Join-Path $scripts 'moved-workflows.js') $dir }
    if (-not $onWindows) { [void](Invoke-Program 'chmod' @('-R', 'a+rX', $dir)) }
    Start-Find 'two' ('n8n import:workflow --input=/in/two.json >/dev/null; node /in/moved-workflows.js 5680 >/tmp/found; ' +
        'change() { { node /in/two.js $1 </tmp/found; cat /in/moved-workflows.js; } | node - 5680; }; change first; change second; ' +
        'n8n export:workflow --all --output=/tmp/now.json >/dev/null; node /in/two.js now </tmp/now.json')
    Start-Find 'all' ('n8n import:workflow --input=/in/workflows.json >/dev/null && n8n import:credentials --input=/in/credentials.json >/dev/null; cat /in/moved-workflows.js | node - 5678; ' +
        'echo code=$?; ls /tmp; echo second; node /in/moved-workflows.js 5680 wsl')
    Start-Find 'empty' 'node /in/moved-workflows.js 5678; echo code=$?'
    Start-Find 'broken' 'mkdir -p ~/.n8n; echo no database, but some text that is long enough for one >~/.n8n/database.sqlite; node /in/moved-workflows.js 5678; echo code=$?'
    $r = Read-Find 'all'
    $second = [array]::IndexOf($r.Lines, 'second')
    $r2 = [pscustomobject]@{ Lines = @($r.Lines | Select-Object -Skip ($second + 1)) }
    $r = [pscustomobject]@{ Lines = @($r.Lines | Select-Object -First $second) }
    Check-Like 'it says how many workflows and saved passwords there are, and leaves nothing behind' ($r.Lines -join "`n") '(?s)^workflows=20\ncredentials=2\nchange\t.*\ncode=0(\n(node-compile-cache|v8-compile-cache.*))*$'
    Check-Same 'a program on this computer' "$(Get-Changes $r 'Ask my local AI')$(Get-Found $r 'Ask my local AI')" 'http://localhost:11434 http://host.docker.internal:11434 A'
    Check-Same 'a file' (Get-Found $r 'Save invoices') "file`tC:\Users\Anna\Documents\Invoices\{{ `$json.name }}.pdf"
    Check-Same 'a file with other slashes' (Get-Found $r 'Forward slashes') "file`tD:/scans/*.pdf"
    Check-Same 'a folder of another computer' (Get-Found $r 'Network share') "file`t\\NAS\share\in\*.csv"
    Check-Same 'a file in the code of a Code node' (Get-Found $r 'Code with a path') "file`tC:\temp\a.txt"
    Check-Same 'a command is not written down, because there can be passwords in it' (Get-Found $r 'Runs a command') "command`tcommand (Step 1)"
    Check-Same 'names and passwords in an address are left out' (Get-Changes $r 'Database text') (
        'postgres://localhost:5432 postgres://host.docker.internal:5432 A, http://[::1]:8080 http://host.docker.internal:8080 A')
    Check-Same 'an address in the options of a node' (Get-Changes $r 'Settings of a node') 'http://127.0.0.1:3128 http://host.docker.internal:3128 A'
    Check-Same 'a text that n8n does not open itself' (Get-Changes $r 'A text') 'http://localhost:3002 http://host.docker.internal:3002 B'
    Check-Same 'the same address in both' (Get-Changes $r 'Opened and a text') 'http://localhost:3003 http://host.docker.internal:3003 A'
    Check-Same 'an address that a web browser opens stays' "$(Get-Changes $r 'Opened by a browser')$(Get-Found $r 'Opened by a browser')" ''
    Check-Same 'a folder that a workflow watches' (Get-Found $r 'Watches a folder') "folder`tC:\in"
    $name = "J$([char]0xf8)rgens file"
    Check-Same 'letters of other languages, and each thing once' "$(Get-Found $r $name) / $(Get-Changes $r $name)" (
        "file`tC:\$([char]0x30c7)\$([char]0xf8).txt / http://localhost:11434 http://host.docker.internal:11434 A")
    Check-Same 'n8n has the same address in its container, and other addresses, notes and folders of Linux do not count' "$(Get-Changes $r 'Own webhook')$(Get-Changes $r 'Nothing special')$(Get-Found $r 'Linux path')" ''
    Check-Same 'code that loads a module runs in the other container' "$(Get-Changes $r 'Own address in code') / $(Get-Changes $r 'Own address in Python')" (
        'http://localhost:5678 http://n8n:5678 A / http://localhost:5678 http://n8n:5678 A')
    Check-Same 'port 5680 is another program then' "$(Get-Changes $r 'Own webhook, other port') / $(Get-Changes $r 'Own address by n8n')" (
        'http://127.0.0.1:5680 http://host.docker.internal:5680 A / http://localhost:5680 http://host.docker.internal:5680 A')
    Check-Same 'when n8n had port 5680, that is its own address, and it has another one now' "$(Get-Changes $r2 'Own webhook, other port') / $(Get-Changes $r2 'Own webhook')" (
        'http://127.0.0.1:5680 http://n8n:5678 A / http://localhost:5678 http://host.docker.internal:5678 A')
    Check-Same 'in code too' (Get-Changes $r2 'Own address by n8n') (
        'http://localhost:5678 http://host.docker.internal:5678 A, http://localhost:5680 http://n8n:5678 A')
    Check-Same 'another program that had port 5678 is not taken for n8n, also when its address is changed later' (
        (Read-Find 'two').Text -replace '(?m)^(at=\d+|done|left|offline)\t[^\t\n]*', '$1') (@(
        "at=1`tAt once", "done`tAt once", "done`tIn two steps", "at=1`tIn two steps", "done`tIn two steps"
        'At once http://n8n:5678/own http://host.docker.internal:5678/other'
        'In two steps http://n8n:5678/own http://host.docker.internal:5678/other') -join "`n")
    Check-Same 'after WSL2, folders of Linux count' (Get-Found $r2 'Linux path') "file`t/mnt/c/Users/Anna/a.txt, /home/anna/out.txt"
    Check-Same 'an n8n without anything in it' (Read-Find 'empty').Text "workflows=0`ncredentials=0`ncode=0"
    Check-Like 'when n8n cannot export them, its words are the reason' (Read-Find 'broken').Text '^problem=[^\n]*(NOTADB|not a database)[^\n]*\ncode=1$'
}

# ---------------------------------------------------------------------------
# moved-workflows.js, second part: it changes the addresses in an n8n that runs
# ---------------------------------------------------------------------------

if (Start-Part 'addresses') {
    $dir = Join-Path $work 'addresses'
    New-Item -ItemType Directory -Path (Join-Path $dir 'bin') -Force | Out-Null
    function Add-File([string]$name, [string]$text) { [IO.File]::WriteAllText((Join-Path $dir $name), $text.Replace("`r", '')) }
    # Makes workflows by the web interface of n8n, as a person does it in the editor, and says later what has become of them.
    Add-File 'n8n.js' @'
const { randomUUID: uuid } = require('node:crypto');
const fs = require('node:fs');
let cookie = '';
async function ask(method, path, body) {
  const headers = { 'content-type': 'application/json', 'browser-id': 'test', ...(cookie && { cookie }) };
  const r = await fetch(`http://127.0.0.1:5678${path}`, { method, headers, body: body && JSON.stringify(body) });
  cookie = r.headers.getSetCookie().find((c) => c.startsWith('n8n-auth='))?.split(';')[0] ?? cookie;
  const text = await r.text();
  if (!r.ok) throw new Error(`${method} ${path}: ${r.status} ${text.slice(0, 300)}`);
  return path.startsWith('/webhook') ? text : JSON.parse(text).data;
}
const user = { email: 'tester@example.com', password: 'Test-1234-abcd' };
const node = (name, type, typeVersion, parameters, more) => ({ id: uuid(), name, type: `n8n-nodes-base.${type}`, typeVersion, position: [0, 0], parameters, ...more });
const hook = (path) => node('Webhook', 'webhook', 2, { path, httpMethod: 'GET', responseMode: 'lastNode', options: {} }, { webhookId: uuid() });
const start = () => node('Start', 'executeWorkflowTrigger', 1.1, { inputSource: 'passthrough' });
const text = (value, name = 'Text') => node(name, 'set', 3.4, { assignments: { assignments: [{ id: uuid(), name: 'a', value, type: 'string' }] }, options: {} });
const call = (id) => node('Call', 'executeWorkflow', 1.2, { workflowId: { __rl: true, value: id, mode: 'id' }, options: {} });
const chain = (nodes) => Object.fromEntries(nodes.slice(1).map((n, i) => [nodes[i].name, { main: [[{ node: n.name, type: 'main', index: 0 }]] }]));
const create = (name, nodes, more) => ask('POST', '/rest/workflows', { name, nodes, connections: chain(nodes), settings: { executionOrder: 'v1' }, active: false, ...more });
const publish = async (w) => { await ask('POST', `/rest/workflows/${w.id}/activate`, { versionId: w.versionId }); return w; };
const edit = async ({ id, versionId }, nodes) => await ask('PATCH', `/rest/workflows/${id}`, { versionId, nodes, connections: chain(nodes) });
const get = (id) => ask('GET', `/rest/workflows/${id}`);
const make = {
  async one() {
    const tag = await ask('POST', '/rest/tags', { name: 'home' });
    await publish(await create('Same', [hook('same'), text('http://localhost:3000/same')], { tags: [tag.id], settings: { executionOrder: 'v1', timezone: 'Europe/London' } }));
    const w = await publish(await create('Differs', [hook('differs'), text('http://localhost:3000/old')]));
    await edit(await get(w.id), [w.nodes[0], text('http://localhost:4000/new')]);
    await create('Not published', [hook('not'), text('http://localhost:3000/not'), text('http://localhost:9999/', 'Not chosen')]);
    const key = await ask('POST', '/rest/credentials', { name: 'Key', type: 'httpHeaderAuth', data: { name: 'x-key', value: '1' } });
    const request = { url: 'http://localhost:3000/key', authentication: 'genericCredentialType', genericAuthType: 'httpHeaderAuth', options: {} };
    await publish(await create('Key gone', [hook('key'), node('Request', 'httpRequest', 4.2, request, { credentials: { httpHeaderAuth: { id: key.id, name: 'Key' } } })]));
    await ask('DELETE', `/rest/credentials/${key.id}`);
  },
  async two() {
    const a = await publish(await create('Calls B', [start(), text('http://localhost:3000/a')]));
    const b = await publish(await create('Calls A', [start(), call(a.id), text('http://localhost:3000/b')]));
    await publish(await edit(await get(a.id), [...a.nodes, call(b.id)]));
    const sub = await publish(await create('Sub', [start(), text('http://localhost:3000/sub')]));
    await publish(await create('Uses Sub', [hook('main'), call(sub.id), text('http://localhost:3000/main')]));
    await ask('POST', `/rest/workflows/${sub.id}/deactivate`, {});
  },
  async three() {
    const ids = [];
    for (const name of ['1 refused', '2 offline', '3 cut off']) ids.push((await publish(await create(name, [hook(name[0]), text(`http://localhost:3000/${name[0]}`)]))).id);
    // n8n publishes a workflow once to check it. Then it refuses the first one once and the second one twice.
    fs.writeFileSync('/tmp/refuse', `--id=${ids[0]} 2\n--id=${ids[1]} 2\n--id=${ids[1]} 3\n`);
    // It cuts the first run off at the third one, and the second run at the first one.
    fs.writeFileSync('/tmp/cut', `--id=${ids[2]} 2\n--id=${ids[0]} 5\n`);
  },
};
const does = {
  async make(what) {
    await ask('POST', '/rest/owner/setup', { ...user, firstName: 'Test', lastName: 'User' });
    await make[what]();
  },
  // All addresses that were found, except one.
  async choose() {
    const rows = fs.readFileSync(0, 'utf8').split('\n').filter((line) => line.startsWith('change\t')).map((line) => line.split('\t'));
    console.log(`'use strict';\nconst chosen = ${JSON.stringify(rows.filter((row) => !row[3].endsWith(':9999')).map(([, id, , from, to]) => [id, from, to]))};`);
  },
  async state() {
    await ask('POST', '/rest/login', { emailOrLdapLoginId: user.email, password: user.password });
    for (const { id } of (await ask('GET', '/rest/workflows')).sort((a, b) => a.name.localeCompare(b.name))) {
      const w = await get(id);
      const path = w.nodes.find((n) => n.type.endsWith('.webhook'))?.parameters.path;
      const said = w.activeVersionId && /^(?:same|differs|\d)$/.test(path ?? '') ? JSON.parse(await ask('GET', `/webhook/${path}`)).a : '';
      const state = !w.activeVersionId ? 'not published' : w.activeVersionId === w.versionId ? 'published' : 'older version published';
      console.log([w.name, state, ...JSON.stringify(w.nodes).match(/http:\/\/[^"]+/g), said && `answers ${said}`, w.settings.timezone, ...(w.tags ?? []).map((t) => t.name)].filter(Boolean).join(' | '));
    }
  },
};
does[process.argv[2]](process.argv[3]).catch((error) => { console.log(`FAILED ${error.message}`); process.exit(1); });
'@
    # In front of n8n's own command, for the third container: it refuses to publish a workflow, or cuts the script off, when the test wants that.
    Add-File 'bin/n8n' @'
#!/bin/sh
echo "$*" >>/tmp/commands
if [ "$1" = publish:workflow ]; then
  echo "$2" >>/tmp/count
  this="$2 $(grep -cxF -- "$2" /tmp/count)"
  if grep -qxF -- "$this" /tmp/cut; then kill -9 $PPID; exit 1; fi
  if grep -qxF -- "$this" /tmp/refuse; then echo 'Cannot publish workflow: refused in this test'; exit 1; fi
fi
exec /usr/local/bin/n8n "$@"
'@
    Add-File 'run.sh' @'
start() {
  /usr/local/bin/n8n start >>/tmp/n8n.log 2>&1 &
  until node -e "fetch('http://127.0.0.1:5678/healthz/readiness').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"; do sleep 1; done
}
change() {
  { node /in/n8n.js choose </tmp/found; cat /in/moved-workflows.js; } | node - 5678
  echo code=$?
  if [ -e $file ]; then stat -c 'cut off, with a file %a' $file; fi
}
# As Setup does it: n8n starts again.
state() { kill $!; wait $!; start; echo state; node /in/n8n.js state; }
file=/home/node/.n8n/n8n-setup-addresses.json
start
node /in/n8n.js make $1
[ $1 = three ] && PATH=/in/bin:$PATH
node - 5678 </in/moved-workflows.js >/tmp/found
change
node - finish </in/moved-workflows.js
echo code=$?
if [ $1 = three ]; then
  state
  echo again
  change
  echo again
  change
  grep credentials /tmp/commands | sort -u
fi
ls $file 2>/dev/null
state
'@
    if (Test-Path (Join-Path $scripts 'moved-workflows.js')) { Copy-Item (Join-Path $scripts 'moved-workflows.js') $dir }
    if (-not $onWindows) { [void](Invoke-Program 'chmod' @('-R', 'a+rwX,a+x', $dir)) }
    $versions = @{ one = $N8n[0]; two = $N8n[-1]; three = $N8n[0] }
    foreach ($name in $versions.Keys) {
        $r = Invoke-Docker run -d --name "$prefix-addresses-$name" --network none -e N8N_LISTEN_ADDRESS=0.0.0.0 -e N8N_DIAGNOSTICS_ENABLED=false -v "${dir}:/in:ro" `
            --entrypoint sh "docker.io/n8nio/n8n:$($versions[$name])" /in/run.sh $name
        if ($r.Code -ne 0) { Fail-Setup "the container $name" $r.Errors }
    }
    function Read-Changed([string]$name) {
        [void](Invoke-Docker wait "$prefix-addresses-$name")
        $r = Invoke-Docker logs "$prefix-addresses-$name"
        [void](Invoke-Docker rm "$prefix-addresses-$name")
        $lines = @($r.Lines | ForEach-Object { $_ -replace '^(done|left|offline)\t[^\t]*\t', '$1 ' -replace '\t', ' | ' -replace '^(at=\d+ \| \d+ \| ).*', '$1' })
        $state = [array]::LastIndexOf($lines, 'state')
        return [pscustomobject]@{ Said = (@($lines | Select-Object -First $state | Where-Object { $_ -notlike 'at=*' }) -join "`n"); At = @($lines -like 'at=*').Count
            State = (@($lines | Select-Object -Skip ($state + 1)) -join "`n") }
    }

    $r = Read-Changed 'one'
    Check-Same 'it says what has become of each workflow' "$($r.At)`n$($r.Said)" (
        "4`ndone Not published`ndone Differs`nleft Key gone | The credential `"Key`" no longer exists.`ndone Same`ncode=0`ncode=0")
    Check-Same 'the draft and the published version have their new addresses, the rest is as before' $r.State (@(
        'Differs | older version published | http://host.docker.internal:4000/new | answers http://host.docker.internal:3000/old'
        'Key gone | published | http://localhost:3000/key'
        'Not published | not published | http://host.docker.internal:3000/not | http://localhost:9999/'
        'Same | published | http://host.docker.internal:3000/same | answers http://host.docker.internal:3000/same | Europe/London | home') -join "`n")
    $r = Read-Changed 'two'
    Check-Like 'a workflow that n8n would not publish again stays as it is, with the words of n8n' $r.Said (
        '^done Sub\ndone Calls A\ndone Calls B\nleft Uses Sub \| Cannot publish workflow: Node "Call" references workflow \w+ \("Sub"\) which is not published\.[^\n]*\ncode=0\ncode=0$')
    Check-Same 'two workflows that call each other are published again' $r.State (@(
        'Calls A | published | http://host.docker.internal:3000/b'
        'Calls B | published | http://host.docker.internal:3000/a'
        'Sub | not published | http://host.docker.internal:3000/sub'
        'Uses Sub | published | http://localhost:3000/main') -join "`n")
    $r = Read-Changed 'three'
    Check-Same 'when n8n refuses it after all, and when the script is cut off' $r.Said (@(
        'left 1 refused | Cannot publish workflow: refused in this test'
        'offline 2 offline | Cannot publish workflow: refused in this test'
        'code=137'
        'cut off, with a file 600'
        'done 3 cut off'
        'code=0'
        'state'
        '1 refused | published | http://localhost:3000/1 | answers http://localhost:3000/1'
        '2 offline | not published | http://localhost:3000/2'
        '3 cut off | published | http://host.docker.internal:3000/3 | answers http://host.docker.internal:3000/3'
        'again'
        'done 2 offline'
        'code=137'
        'cut off, with a file 600'
        'again'
        'done 1 refused'
        'done 2 offline'
        'done 1 refused'
        'done 3 cut off'
        'code=0'
        'export:credentials --all') -join "`n")
    Check-Same 'the next run completes the one that was cut off, and changes the others' $r.State (@(
        '1 refused | published | http://host.docker.internal:3000/1 | answers http://host.docker.internal:3000/1'
        '2 offline | not published | http://host.docker.internal:3000/2'
        '3 cut off | published | http://host.docker.internal:3000/3 | answers http://host.docker.internal:3000/3') -join "`n")
}

# ---------------------------------------------------------------------------

Remove-Item -Path $work -Recurse -Force
Write-Host ''
if ($script:problems.Count) {
    Write-Host "$($script:problems.Count) of $($script:checks) checks failed:"
    $script:problems | ForEach-Object { Write-Host "  $_" }
    exit 1
}
Write-Host "All $($script:checks) checks passed."
exit 0
