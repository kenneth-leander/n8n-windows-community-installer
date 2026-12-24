# Does Windows Firewall let other devices connect to n8n? This reads its rules and the connected networks. It changes nothing, and it does not need
# administrator rights. The answer is an .ini file:
#   [firewall]
#   state        allowed   a rule allows the port in all networks that count, or Windows lets everything in that no rule blocks
#                closed    no rule allows it
#                blocked   a rule blocks it. For Windows, that counts more than a rule that allows it
#                off       Windows Firewall is turned off in these networks, or another product has taken its place
#   rule         the name of the rule that allows it or blocks it
#   open         1: only the rules that block it are in the way. Without them, the port would be allowed
#   ids          the numbers of the rules that block it because somebody has canceled the prompt of Windows for this program, with a ; between them
#   other        the name of a rule that blocks it and does not come from that prompt
#   ours         the names of the rules of this installer, for every port, with a ; between them. "n8n (port 5678)|public" is for public networks too, and
#                "|off" at the end says that somebody has turned it off, or a part of it. One that is for another port than its name says is not listed
#   all_blocked  1: Windows Firewall blocks all incoming connections, whatever the rules say
#   policy       1: Group Policy decides, so a new rule can be without effect
#   networks     what Windows takes the connected networks for: private, public, domain
#   product      the product that has taken the place of Windows Firewall
#   problem      what could not be read, and why. When there is no state, nothing is known
param(
    [int]$Port = 0,
    [string]$Program = '',                      # the program that listens on the port. Empty: only rules that are for all programs count
    [string]$Answer = '',
    [string]$StandIns = ''                      # for the tests: a file with functions that take the place of the commands of Windows
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
if ($StandIns) { . $StandIns }

# What a command of Windows finds. To find nothing is an error for some of them, and it is none here.
function Find([scriptblock]$Command) {
    try { & $Command } catch { if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw } }
}

# Is the port one of these? They are written as in "80,5000-5010" or "*". A rule for all protocols has none.
function Test-Ports([string]$Ports) {
    if (-not $Ports) { return $true }
    foreach ($part in $Ports -split ',') {
        if ($part.Trim() -eq '*') { return $true }
        if ($part -match '^\s*(\d+)\s*(?:-\s*(\d+)\s*)?$' -and $Port -ge [int]$Matches[1] -and $Port -le [int]$(if ($Matches[2]) { $Matches[2] } else { $Matches[1] })) { return $true }
    }
    return $false
}

# Is this rule about connections from the local network to the port? One that is only for a service, an app from the Store, some users, some addresses, or some
# network adapters does not open n8n to all devices, and does not close it to all.
function Test-Rule($Rule) {
    if (-not $Rule.Enabled -or $Rule.Direction -ne 1 -or $Rule.Protocol -notin 6, 256 -or -not (Test-Ports $Rule.LocalPorts)) { return $false }
    if ($Rule.ApplicationName -and [Environment]::ExpandEnvironmentVariables($Rule.ApplicationName) -ne $Program) { return $false }
    foreach ($limit in 'serviceName', 'LocalAppPackageId', 'LocalUserOwner', 'LocalUserAuthorizedList', 'RemoteUserAuthorizedList', 'RemoteMachineAuthorizedList', 'SecureFlags', 'Interfaces') {
        if ($Rule.$limit) { return $false }
    }
    if ($Rule.InterfaceTypes -and $Rule.InterfaceTypes -ne 'All') { return $false }
    foreach ($all in 'LocalAddresses', 'RemotePorts') { if ($Rule.$all -and $Rule.$all -ne '*') { return $false } }
    return [bool](-not $Rule.RemoteAddresses -or ($Rule.RemoteAddresses -split ',' | Where-Object { $_.Trim() -in '*', 'LocalSubnet' }))
}

$found = @{ state = '' }
$problems = @()
$ours = [ordered]@{}
try {
    # Only networks with a gateway count. One without belongs to a program for virtual machines, and Windows takes it for a public one: because of it, n8n would be
    # opened in public networks. When no network has a gateway, all of them count.
    $all = @(Find { Get-NetConnectionProfile -ErrorAction Stop })
    $ways = @(foreach ($anywhere in '0.0.0.0/0', '::/0') { Find { Get-NetRoute -DestinationPrefix $anywhere -ErrorAction Stop } | ForEach-Object { $_.InterfaceIndex } })
    $networks = @($all | Where-Object { $ways -contains $_.InterfaceIndex })
    if (-not $networks) { $networks = $all }
    $kinds = @($networks | ForEach-Object { "$($_.NetworkCategory)" })
    $profiles = @()
    $names = @()
    foreach ($kind in @('Private', 2, 'private'), @('Public', 4, 'public'), @('DomainAuthenticated', 1, 'domain')) {
        if ($kinds -contains $kind[0]) { $profiles += $kind[1]; $names += $kind[2] }
    }
    $found.networks = $names -join ';'
    if (-not $profiles) { $profiles = @(2) }                              # not connected now

    # 2 is the part of a firewall that decides about connections. A program for VPN can take over another part.
    try {
        $products = New-Object -ComObject HNetCfg.FwProducts
        foreach ($product in $products) { if (@($product.RuleCategories) -contains 2) { $found.product = $product.DisplayName } }
    }
    catch { $problems += $_.Exception.Message }

    $service = Find { Get-Service -Name mpssvc -ErrorAction Stop }
    if (-not $service -or "$($service.Status)" -ne 'Running') {
        $found.state = 'off'
        $problems += 'The Windows service "Windows Defender Firewall" is not running.'         # so nobody knows which rules there are
    }
    else {
        $policy = New-Object -ComObject HNetCfg.FwPolicy2
        $on = @($profiles | Where-Object { $policy.FirewallEnabled($_) })
        $allows = @{}
        $blocks = @()
        foreach ($rule in $policy.Rules) {
            if ($rule.Name -match '^n8n \(port (\d+)\)$' -and $rule.Description -like '*Added by n8n Windows Community Installer.*' -and
                $rule.Direction -eq 1 -and $rule.Protocol -eq 6 -and $rule.LocalPorts -eq $Matches[1]) {
                if (-not $ours.Contains($rule.Name)) { $ours[$rule.Name] = @{ public = $false; off = $false } }
                if ($rule.Profiles -band 4) { $ours[$rule.Name].public = $true }
                if (-not $rule.Enabled) { $ours[$rule.Name].off = $true }
            }
            if (-not (Test-Rule $rule)) { continue }
            $here = @($on | Where-Object { $rule.Profiles -band $_ })
            if ($rule.Action -eq 0 -and $here) { $blocks += $rule }
            if ($rule.Action -eq 1) { foreach ($one in $here) { if (-not $allows[$one]) { $allows[$one] = $rule.Name } } }
        }
        if (@($on | Where-Object { $policy.BlockAllInboundTraffic($_) })) { $found.all_blocked = 1 }
        if ($policy.LocalPolicyModifyState -eq 1) { $found.policy = 1 }
        $open = @($on | Where-Object { $allows[$_] -or $policy.DefaultInboundAction($_) -eq 1 })
        if (-not $on) { $found.state = 'off' }
        elseif ($blocks) { $found.state = 'blocked'; $found.rule = $blocks[0].Name }
        elseif ($open.Count -eq $on.Count) { $found.state = 'allowed'; $found.rule = @($on | ForEach-Object { $allows[$_] } | Where-Object { $_ })[0] }
        else { $found.state = 'closed' }

        # The rules of the prompt are only known by their real names, such as "TCP Query User{1B5D...}C:\n8n\node\node.exe". The one for UDP can stay: n8n does not use that.
        if ($found.state -eq 'blocked') {
            if ($open.Count -eq $on.Count) { $found.open = 1 }
            $ids = @()
            $prompted = @()
            try {
                foreach ($rule in Find { Get-NetFirewallRule -Name '*Query User*' -ErrorAction Stop }) {
                    if ("$($rule.Action)" -eq 'Block' -and "$($rule.Enabled)" -eq 'True' -and
                        $rule.Name -match '^TCP Query User(\{[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\})(.+)$' -and $Matches[2] -eq $Program) { $ids += $Matches[1]; $prompted += $rule.DisplayName }
                }
            }
            catch { $problems += $_.Exception.Message }
            $found.ids = $ids -join ';'
            $found.other = @($blocks | Where-Object { -not $_.ApplicationName -or $prompted -notcontains $_.Name } | ForEach-Object { $_.Name })[0]
        }
    }
    if ($found.product) { $found.state = 'off' }
    if ($found.state -eq 'off') { $found.rule = $found.open = $found.ids = $found.other = $found.all_blocked = $found.policy = '' }
}
catch { $problems += $_.Exception.Message; $found = @{ state = '' }; $ours = @{} }
$found.ours = @($ours.Keys | ForEach-Object { $_ + $(if ($ours[$_].public) { '|public' }) + $(if ($ours[$_].off) { '|off' }) }) -join ';'
$found.problem = @($problems | Select-Object -Unique) -join ' '
Write-Answer $Answer (Format-Section 'firewall' @('state', 'rule', 'open', 'ids', 'other', 'ours', 'all_blocked', 'policy', 'networks', 'product', 'problem' | ForEach-Object { $_; $found[$_] }))
