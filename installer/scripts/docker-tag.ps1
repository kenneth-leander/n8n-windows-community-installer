# Asks Docker Hub which n8n is the newest. Prints one line for each main version:
#   v2=<x.y.z>                  the newest n8n v2
#   v3=<x.y.z>                  the newest stable n8n v3
#   error=<website>: <reason>   instead of it, when Docker Hub did not say
# -Major 2 or -Major 3 asks for one of them only. -ForSandbox asks for the sandbox for the n8n Assistant instead:
#   sandbox=<x.y.z>             its newest stable version
# Docker Hub has tags that move with the releases: "2" is the newest n8n v2, and "stable" is the newest stable n8n, now an
# n8n v3. The highest number is not always a stable one. A tag does not say which number it is, so this looks for the
# number that has the same digest.
# check-updates.ps1 loads this file for its functions ( . docker-tag.ps1 ). Then nothing is asked or printed here.
# -HubUrl is for the tests, which point it at a stand-in.
param([int]$Major = 0, [switch]$ForSandbox, [string]$HubUrl = 'https://hub.docker.com', [int]$TimeoutSec = 20)
$ErrorActionPreference = 'Stop'

# Why something failed, in Windows' own words: one line that ends with a full stop.
function Get-FailureReason([Exception]$Failure) {
    while ($Failure.InnerException) { $Failure = $Failure.InnerException }
    $text = ($Failure.Message -replace '\s+', ' ').Trim()
    $text = $text -replace "\s*:\s*'[^']*'\.?$", ''       # ": 'hub.docker.com'", which is named in front already
    if ($text -notmatch '[.!?\u3002]$') { $text += '.' }
    return $text
}

# Asks a website and returns its answer. A question that fails ends with the website's name and the reason.
# With -MayBeMissing, "there is no such page" gives $null.
function Read-Web([string]$Url, [switch]$MayBeMissing) {
    $ProgressPreference = 'SilentlyContinue'      # no progress bar in the Start n8n window
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try { return Invoke-RestMethod -Uri $Url -TimeoutSec $TimeoutSec -UseBasicParsing }
    catch {
        if ($MayBeMissing -and $_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { return $null }
        throw (([Uri]$Url).Host + ': ' + (Get-FailureReason $_.Exception))
    }
}

# The newest release of one main version, for example 2.50.17 for 2. With Major 0 it is the stable one, whatever its number is.
function Get-DockerTag([int]$Major, [string]$HubUrl, [string]$Image = 'n8n') {
    $tags = "$HubUrl/v2/repositories/n8nio/$Image/tags"
    $noNumber = ([Uri]$HubUrl).Host + ': The response did not contain a version number.'
    if ($Major -eq 2) { $names = '2', 'stable' } elseif ($Major) { $names = 'stable', "$Major" } else { $names = @('stable') }
    $number = '^\d+\.\d+\.\d+$'
    $found = @()                                            # the numbers read so far
    $next = "$tags`?page_size=100"
    if ($Major) { $number = "^$Major\.\d+\.\d+$"; $next += "&name=$Major." }
    foreach ($name in $names) {
        $tag = Read-Web "$tags/$name" -MayBeMissing
        if ($null -eq $tag) { continue }
        if (-not $tag.digest) { throw $noNumber }
        while ($true) {
            $same = @($found | Where-Object { $_.digest -eq $tag.digest })
            if ($same.Count -gt 0) { return $same[0].name }
            if (-not $next) { break }
            $page = Read-Web $next
            if ($null -eq $page.results) { throw $noNumber }
            $found += @($page.results | Where-Object { $_.name -match $number })
            $next = $page.next
        }
    }
    # An older main version has no betas any more, so there the highest number will do. For n8n v3 that would be a guess.
    if ($Major -eq 2 -and $found.Count -gt 0) {
        return ($found | Sort-Object { [version]$_.name } -Descending | Select-Object -First 1).name
    }
    throw $noNumber
}

# The layers of an image for one kind of processor, each with its digest and its size in bytes.
function Get-Layers([string]$Image, [string]$Tag, [string]$Processor, [string]$HubUrl) {
    $images = Read-Web "$HubUrl/v2/repositories/$Image/tags/$Tag/images"
    $one = @($images | Where-Object { $_.os -eq 'linux' -and $_.architecture -eq $Processor })[0]
    $found = @($one.layers | Where-Object { $_.digest -match '^sha256:[0-9a-f]{64}$' })
    if ($found.Count -eq 0) { throw (([Uri]$HubUrl).Host + ': The response did not contain the layer sizes.') }
    return $found
}

if ($MyInvocation.InvocationName -eq '.') { return }

# The installer reads UTF-8. Where that cannot be set, only letters outside A to Z come out wrong.
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
if ($ForSandbox) {
    try { 'sandbox=' + (Get-DockerTag 0 $HubUrl 'n8n-sandbox-service-api') }
    catch { 'error=' + $_.Exception.Message }
    exit 0
}
if ($Major) { $wanted = @($Major) } else { $wanted = 2, 3 }
foreach ($m in $wanted) {
    try { "v$m=" + (Get-DockerTag $m $HubUrl) }
    catch { 'error=' + $_.Exception.Message }
}
exit 0
