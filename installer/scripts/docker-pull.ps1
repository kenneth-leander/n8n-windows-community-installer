# Downloads n8n for Docker: its image, and the image of the container that runs its Code nodes. With -Sandbox <version> it
# downloads the sandbox for the n8n Assistant instead: the two images of the sandbox, and the one of its web search. All have the
# names from compose.yml afterwards, also when one registry did not answer and the image came from the other one.
# While it works it prints how far it is, two lines a second at most:
#   212 of 457 MB                    downloaded so far. Docker Hub says how big every part is.
#   212 MB, layer 7 of 27            the same when Docker Hub did not say it: MB so far, and finished layers
#   Extracting: 285 of 457 MB        everything is downloaded, and Docker extracts it
#   Extracting: layer 17 of 27
# and a sentence about everything that did not work at once. The answer is an .ini file:
#   [pull]  state = ok or error;  runners = 1 when there is an image for Code nodes, or 0;  number = the version of n8n in
#           numbers, also when -Version is a word such as "next";  problem = why it did not work
#           With -Sandbox it has only state and problem.
param(
    [string]$Version = '', [string]$Sandbox = '', [string]$Answer = '', [switch]$NoRunner,
    # For the tests, which put stand-ins in their place.
    [string]$HubUrl = 'https://hub.docker.com', [int]$TimeoutSec = 20, [string]$DockerPath = 'docker'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'docker-tag.ps1') -HubUrl $HubUrl -TimeoutSec $TimeoutSec
. (Join-Path $PSScriptRoot 'common.ps1')

# Where the images are published: first the name in compose.yml, then the other registry. Both hold the same images.
$places = @{
    n8n                = 'docker.io/n8nio/n8n', 'ghcr.io/n8n-io/n8n'
    runners            = 'ghcr.io/n8n-io/runners', 'docker.io/n8nio/runners'
    'sandbox-api'      = 'ghcr.io/n8n-io/n8n-sandbox-service-api', 'docker.io/n8nio/n8n-sandbox-service-api'
    'sandbox-runner-1' = 'ghcr.io/n8n-io/n8n-sandbox-service-runner-dind', 'docker.io/n8nio/n8n-sandbox-service-runner-dind'
    'sandbox-searxng'  = 'ghcr.io/searxng/searxng', 'docker.io/searxng/searxng'
}
$titles = @{
    n8n = 'n8n image'; runners = 'task runner image'; 'sandbox-api' = 'sandbox API image'
    'sandbox-runner-1' = 'sandbox runner image'; 'sandbox-searxng' = 'web search image'
}

# The name of an image in one of its two places. The web search has versions of its own, and compose.yml always has the newest.
function Get-ImageName([string]$Part, [int]$Place, [string]$Tag) {
    if ($Part -eq 'sandbox-searxng') { $Tag = 'latest' }
    return "$($places[$Part][$Place]):$Tag"
}

# One sentence in Docker's words.
function Get-Sentence([string]$Said) {
    return Get-FailureReason (New-Object Exception ($Said.Trim() -replace '^Error response from daemon:\s*', ''))
}

function Invoke-Docker([string]$Arguments) { return Invoke-Program $DockerPath $Arguments }

# ---------------------------------------------------------------------------
# How far the download is
# ---------------------------------------------------------------------------

# Every layer by its name, the first 12 characters of its digest: Size, Got (bytes that are here), Unpacked (bytes), State
# (waiting, there = was here before, here = downloaded, done = unpacked) and Named (Docker has named it).
$layers = @{}
$sizesKnown = $false                 # Docker Hub has said how big every layer is
$unpacking = $false                  # everything is downloaded
$shown = ''                          # the last line about it

function Add-Layer([string]$Id, [long]$Size) {
    if (-not $layers.ContainsKey($Id)) { $layers[$Id] = [pscustomobject]@{ Size = $Size; Got = 0; Unpacked = 0; State = 'waiting'; Named = $false } }
    return $layers[$Id]
}

# Asks Docker Hub for the layers of an image for this processor.
function Read-Sizes([string]$Part, [string]$Tag, [string]$Processor) {
    $name = 0, 1 | ForEach-Object { Get-ImageName $Part $_ $Tag } | Where-Object { $_.StartsWith('docker.io/') }
    $image, $itsTag = $name.Substring(10).Split(':')
    foreach ($layer in Get-Layers $image $itsTag $Processor $HubUrl) { [void](Add-Layer $layer.digest.Substring(7, 12) $layer.size) }
}

# Takes in what Docker says about one layer.
function Update-Layer([string]$Id, [string]$Text, [long]$Current, [long]$Total) {
    # Docker Desktop also names pieces that are not layers. They only ever get "Download complete".
    if (-not $layers.ContainsKey($Id)) {
        if ($Text -notmatch '^(Pulling fs layer|Already exists)') { return }
        $script:sizesKnown = $false          # then the sizes from Docker Hub are not the ones of this image
    }
    $layer = Add-Layer $Id 0
    $layer.Named = $true
    if ($Total -gt 0 -and $layer.Size -eq 0) { $layer.Size = $Total }
    switch -regex ($Text) {
        '^Already exists' { if ($layer.State -eq 'waiting' -and $layer.Got -eq 0) { $layer.State = 'there' } }
        '^Retrying' { if ($layer.State -eq 'waiting') { $layer.Got = 0 } }
        '^Downloading' { if ($layer.State -eq 'waiting') { $layer.Got = $Current } }
        '^(Verifying Checksum|Download complete|Extracting|Pull complete)' {
            if ($layer.State -eq 'waiting') { $layer.State = 'here'; $layer.Got = $layer.Size }
        }
        '^Extracting' { if ($layer.State -eq 'here' -and $Total -gt 0) { $layer.Unpacked = $Current } }
        '^Pull complete' { if ($layer.State -eq 'here') { $layer.State = 'done'; $layer.Unpacked = $layer.Size } }
    }
}

function Show-Line([string]$Text) {
    if ($Text -eq $script:shown) { return }
    $script:shown = $Text
    [Console]::Out.WriteLine($Text)
}

function Show-Amount {
    $size = 0; $got = 0; $unpacked = 0; $waiting = 0; $finished = 0; $all = 0
    foreach ($layer in $layers.Values) {
        if (-not $sizesKnown -and -not $layer.Named) { continue }
        $all++
        if ($layer.State -eq 'waiting') { $waiting++ }
        if ($layer.State -in 'there', 'done') { $finished++ }
        if ($layer.State -eq 'there') { continue }
        $size += $layer.Size; $got += $layer.Got; $unpacked += $layer.Unpacked
    }
    if ($all -eq 0) { return }
    # Docker counts 1000 * 1000 bytes as one MB.
    $size, $got, $unpacked = @($size, $got, $unpacked) | ForEach-Object { [math]::Floor($_ / 1000000) }
    $script:unpacking = $waiting -eq 0
    if ($waiting -gt 0 -or -not "$shown".StartsWith('Extracting')) {
        if ($sizesKnown) { Show-Line "$got of $size MB" } else { Show-Line "$got MB, layer $($all - $waiting) of $all" }
    }
    if ($waiting -gt 0) { return }
    if ($sizesKnown) { Show-Line "Extracting: $unpacked of $size MB" } else { Show-Line "Extracting: layer $finished of $all" }
}

# ---------------------------------------------------------------------------
# docker compose pull
# ---------------------------------------------------------------------------

# Takes one line of Docker Compose apart: Id, Layer (it is about a layer, not an image), Text, Current, Total and Why. $null
# for any other line. With --progress json (Docker Compose 2.29 and later) every line is an object.
function Read-Event([string]$Line, [bool]$Json) {
    $found = [pscustomobject]@{ Id = ''; Layer = $false; Text = ''; Current = 0; Total = 0; Why = '' }
    if ($Json) {
        try { $said = ConvertFrom-Json $Line } catch { return $null }
        if (-not $said.id) { return $null }
        $found.Id = $said.id -replace '^Image ', ''
        $found.Layer = [bool]$said.parent_id
        $found.Text = "$($said.text)"
        if ($said.current) { $found.Current = $said.current }
        if ($said.total) { $found.Total = $said.total }
        if ($found.Text -eq 'Error') { $found.Why = "$($said.details)"; if (-not $found.Why) { $found.Why = "$($said.status)" } }
        return $found
    }
    if ($Line -notmatch '^\s*(?:Image )?(\S+) (Pulling fs layer|Pulling|Pulled|Waiting|Downloading|Verifying Checksum|Download complete|Extracting|Pull complete|Already exists|Retrying|Error)(?:\s|$)') { return $null }
    $found.Id = $Matches[1]
    $found.Text = $Matches[2]
    $found.Layer = $found.Id -match '^[0-9a-f]{12}$'
    if ($Line -match '([\d.]+)([kMGT]?B)/([\d.]+)([kMGT]?B)\s*$') {
        $unit = @{ B = 1; kB = 1000; MB = 1000000; GB = 1000000000; TB = 1000000000000 }
        $found.Current = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) * $unit[$Matches[2]]
        $found.Total = [double]::Parse($Matches[3], [Globalization.CultureInfo]::InvariantCulture) * $unit[$Matches[4]]
    }
    return $found
}

# Downloads images at the same time. $Images is a table: n8n, runners and so on -> the name of the image. Returns a table with the ones
# that did not work -> why, or '' when Docker Compose gave no reason.
function Invoke-Pull([hashtable]$Images) {
    $file = "$Answer.yml"
    $text = "services:`n" + (($Images.Keys | ForEach-Object { "  ${_}:`n    image: $($Images[$_])`n" }) -join '')
    [IO.File]::WriteAllText($file, $text)
    foreach ($json in $true, $false) {
        $failed = @{}
        foreach ($part in $Images.Keys) { $failed[$part] = '' }
        $other = @()                                          # lines that are not about an image or a layer
        $option = ''; if ($json) { $option = '--progress json ' }
        $p = Start-Reading $DockerPath "compose -f `"$file`" -p n8n-download ${option}pull --ignore-pull-failures"
        try {
            $printed = $p.StandardOutput.ReadToEndAsync()
            $next = $null                                     # when the next line about the amount may come
            $news = $false
            $reading = $p.StandardError.ReadLineAsync()
            while ($true) {
                $wait = -1
                if ($news) { $wait = [math]::Max(0, [int]($next - [DateTime]::UtcNow).TotalMilliseconds) }
                if ($wait -eq 0 -or -not $reading.Wait($wait)) {
                    Show-Amount
                    $news = $false
                    $next = [DateTime]::UtcNow.AddMilliseconds(500)
                    continue
                }
                $line = $reading.Result
                if ($null -eq $line) { break }
                $reading = $p.StandardError.ReadLineAsync()
                $said = Read-Event $line $json
                if ($null -eq $said) { if ($line.Trim()) { $other += $line.Trim() }; continue }
                if ($said.Layer) {
                    Update-Layer $said.Id $said.Text $said.Current $said.Total
                    if (-not $next) { $next = [DateTime]::UtcNow.AddMilliseconds(500) }
                    $news = $true
                    continue
                }
                foreach ($part in @($Images.Keys)) {
                    if ($said.Id -ne $part -and $said.Id -ne $Images[$part]) { continue }
                    if ($said.Text -eq 'Pulled') { $failed.Remove($part) }
                    if ($said.Text -eq 'Error') { $failed[$part] = $said.Why }
                }
            }
            if ($news) { Show-Amount }
            $p.WaitForExit()
            $code = $p.ExitCode
        }
        finally { $p.Dispose() }
        if ($code -eq 0) { return $failed }
        # An older Docker Compose does not know "json". Without that option it says the same in another form.
        if ($json -and "$other" -match 'progress') { continue }
        if ($other.Count -eq 0) { $other = @("docker compose pull failed with exit code $code.") }
        throw (Get-Sentence $other[-1])
    }
}

# Gives an image the name that compose.yml has for it.
function Set-OwnName([string]$Name, [string]$Own, [bool]$Keep) {
    if ($Name -eq $Own) { return }
    $done = Invoke-Docker "tag $Name $Own"
    if ($done.Code -ne 0) { throw (Get-Sentence $done.Err) }
    if (-not $Keep) { [void](Invoke-Docker "rmi $Name") }
}

# Downloads images with the names from compose.yml, from whichever registry gives them. $As is the tag they get when it is not
# the one they have there. Returns a table like Invoke-Pull, now always with a reason: "<registry>: <reason>" for both.
function Get-Images([string[]]$Parts, [string]$Tag, [string]$As) {
    $left = [ordered]@{}
    foreach ($part in $Parts) { $left[$part] = @() }
    foreach ($turn in 0, 1) {
        $images = @{}; $keep = @{}
        foreach ($part in $left.Keys) {
            $images[$part] = Get-ImageName $part $turn $Tag
            # A name that somebody else gave to this image stays when the download is finished.
            $keep[$part] = $turn -eq 0 -or (Invoke-Docker "image inspect $($images[$part])").Code -eq 0
        }
        $failed = Invoke-Pull $images
        foreach ($part in $images.Keys) {
            $name = $images[$part]
            $registry = $name.Split('/')[0]
            if ($failed.ContainsKey($part)) {
                $why = $failed[$part] -replace '^Error response from daemon:\s*', ''
                if ($why) { $why = Get-Sentence $why }
                $left[$part] += [pscustomobject]@{ Name = $name; Registry = $registry; Why = $why; Keep = $keep[$part] }
                if ($turn -eq 0) { [Console]::Out.WriteLine("The $($titles[$part]) could not be downloaded from $registry. $(if ($why) { "Error: $why " })Trying $($places[$part][1].Split('/')[0])...") }
                continue
            }
            $left.Remove($part)
            Set-OwnName $name (Get-ImageName $part 0 $As) $keep[$part]
        }
        if ($left.Count -eq 0) { break }
    }
    # When a layer cannot be downloaded, Docker Compose only leaves the image out. "docker pull" then says why, or it works.
    $reasons = @{}
    foreach ($part in @($left.Keys)) {
        $here = $false
        foreach ($try in $left[$part]) {
            if ($try.Why) { continue }
            $pull = Invoke-Docker "pull $($try.Name)"
            $here = $pull.Code -eq 0
            if ($here) { Set-OwnName $try.Name (Get-ImageName $part 0 $As) $try.Keep; break }
            $said = @($pull.Err.Trim() -split "`r?`n")[-1]
            $try.Why = if ($said) { Get-Sentence $said } else { "docker pull failed with exit code $($pull.Code)." }
        }
        if (-not $here) { $reasons[$part] = @($left[$part] | ForEach-Object { "$($_.Registry): $($_.Why)" }) -join ' ' }
    }
    return $reasons
}

# ---------------------------------------------------------------------------

$state = 'error'; $runners = 0; $number = ''; $problem = ''
try {
    $wanted = $Version; $of = 'n8n'
    if ($Sandbox) { $wanted = $Sandbox; $of = 'sandbox' }
    if ($wanted -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$') { throw "Invalid $of version: $wanted." }
    # n8n v1 runs its Code nodes itself.
    $parts = @('n8n', 'runners')
    if ($NoRunner -or $Version -match '^1(\.|$)') { $parts = @('n8n') }
    if ($Sandbox) { $parts = 'sandbox-api', 'sandbox-runner-1', 'sandbox-searxng' }

    $asked = Invoke-Docker 'version --format {{.Server.Arch}}'
    if ($asked.Code -ne 0) { throw (Get-Sentence $asked.Err) }
    try {
        foreach ($part in $parts) { Read-Sizes $part $wanted $asked.Out.Trim() }
        $sizesKnown = $true
    }
    catch {
        $layers.Clear()
        [Console]::Out.WriteLine('The download size could not be determined. Error: ' + $_.Exception.Message)
    }

    $failed = Get-Images $parts $wanted $wanted
    foreach ($part in $parts) { if ($part -ne 'runners' -and $failed.ContainsKey($part)) { throw $failed[$part] } }
    if (-not $Sandbox) {
        $labels = @((Invoke-Docker "image inspect $(Get-ImageName 'n8n' 0 $Version)").Out | ConvertFrom-Json)[0].Config.Labels
        $number = "$($labels.'org.opencontainers.image.version')"
    }

    if ($failed.ContainsKey('runners')) {
        if ($failed['runners'] -notmatch 'not found|manifest unknown') { throw $failed['runners'] }
        # A word such as "next" can have no image for Code nodes of that name. The one with the number is the same.
        $parts = @('n8n')
        if ($number -and $number -ne $Version) {
            $failed = Get-Images @('runners') $number $Version
            if ($failed.Count -eq 0) { $parts = @('n8n', 'runners') }
            elseif ($failed['runners'] -notmatch 'not found|manifest unknown') { throw $failed['runners'] }
        }
    }
    if ($parts -contains 'runners' -and $number -notmatch '^1\.') { $runners = 1 }
    $state = 'ok'
}
catch { $problem = Get-Sentence $_.Exception.Message }
$pairs = 'state', $state, 'runners', $runners, 'number', $number, 'problem', $problem
if ($Sandbox) { $pairs = 'state', $state, 'problem', $problem }
Write-Answer $Answer (Format-Section 'pull' $pairs)
exit 0
