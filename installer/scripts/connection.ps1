# Has Windows a connection to the internet? Asks for one address, the same one that Linux was asked for.
# Prints  yes  when the server answers, whatever it says, and  no|<message>  when it cannot be reached.
param([Parameter(Mandatory = $true)][string]$Url, [int]$TimeoutSec = 15)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try {
    $null = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec
    'yes'
}
catch {
    if ($_.Exception.Response) { 'yes' } else { 'no|' + ($_.Exception.Message -replace '\s+', ' ') }
}
exit 0
