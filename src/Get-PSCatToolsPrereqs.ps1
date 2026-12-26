#Requires -Version 7.6
<#
.SYNOPSIS
    PHASE 1 - DISCOVERY. Strictly read-only before-snapshot for Invoke-PSCatToolsReadOnly.ps1.

.DESCRIPTION
    Reads local state only. It creates, modifies, deletes, starts, stops, registers and sends nothing that you would see as a change.
    Incidental effects of the cmdlets themselves: Get-Module -ListAvailable may refresh PowerShell's module-analysis cache;
    the first Get-SecretVault auto-imports Microsoft.PowerShell.SecretManagement into this session; SID translation of ACL entries
    may perform a read-only lookup against a domain controller.
    Cmdlets used: Get-Module, Get-SecretVault, Get-SecretInfo (metadata only, never values),
    Get-Content, ConvertFrom-Json, Test-Path, Get-Item, Get-ChildItem, Get-Acl, Get-ScheduledTask,
    Sort-Object, Format-Table. (Paths are built with [System.IO.Path]::Combine, which does not touch the disk.)

    Tested floor: PowerShell 7.6+ and Posh-SSH 4.0+. Parsed and linted on Linux; not run on Windows by its author.

    SecretStore note: Get-SecretInfo can prompt for the SecretStore password if the vault is configured with
    -Authentication Password, and an uninitialised SecretStore prompts to be configured. This script therefore does not
    query a SecretStore vault whose per-user local store folder does not exist yet (it reports WARN instead). A prompt, if
    one appears, is local and read-only: answer it, or press Ctrl+C and unlock the vault first in the same session.
    A locked vault is reported as FAIL with the reason; this script never unlocks anything.

    Each section runs inside its own try/catch: an unexpected error becomes a FAIL row and the remaining sections still run.

    PASS / FAIL CRITERIA (stated before you run it)
      PASS  PowerShell >= 7.6; Posh-SSH >= 4.0.0 installed (release, not prerelease); SecretManagement and SecretStore
            installed; the vault named in settings.json is registered; every secret name referenced by inventory.json
            (and by enabled SMTP/webhook alerting) exists in that vault; the three JSON files parse and are not empty;
            device and activity names match the safe-name pattern (ASCII, no trailing dot, no Windows reserved names);
            JSON booleans are real booleans; BackupRoot/OutputRoot/LogRoot, where they exist, are folders and grant Allow
            ACEs to no broad principal (Everyone, Authenticated Users, BUILTIN\Users, Domain Users - matched by SID).
      WARN  Placeholders still present, several Posh-SSH versions side by side, a Posh-SSH prerelease, a broad ACL on a
            root, an uninitialised SecretStore (not queried), SecretManagement/SecretStore older than 1.1.2 / 1.0.6.
      FAIL  Anything that would make the first real run fail or leak backups: a blank vault name, a blank secret name for
            an enabled alert channel, a root path that is a file, a non-boolean Enabled flag, a locked vault, an
            unexpected error inside a section.
      INFO  Facts for your before-snapshot (no verdict).
    Keep the full table as the before-snapshot. It is the input for the setup step.
#>
[CmdletBinding()]
param(
    # Folder that holds settings.json, inventory.json and activities.json (default: the folder of this script).
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Shared helpers (path expansion and checks). The module only reads; it sits next to this script.
$commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
Import-Module -Name $commonModule -Force -ErrorAction Stop

$ConfigDir = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))

$script:Rows = [System.Collections.Generic.List[object]]::new()

function Add-Check {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Area,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Item,
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'WARN', 'INFO')][string]$Result,
        [AllowEmptyString()][string]$Detail = ''
    )
    $script:Rows.Add([pscustomobject]@{ Area = $Area; Item = $Item; Result = $Result; Detail = $Detail })
}

# Returns nothing for a null object or a missing property; otherwise the property value.
function Get-Prop {
    param($Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return }
    return $p.Value
}

# Always returns a real array (possibly empty), never @($null). Callers must NOT wrap the call in @().
function Get-PropList {
    param($Object, [Parameter(Mandatory)][string]$Name)
    $v = Get-Prop -Object $Object -Name $Name
    if ($null -eq $v) { return , @() }
    return , @($v)
}

function Test-IsPlaceholder {
    param([AllowEmptyString()][string]$Value)
    return ($Value -match '<[A-Za-z0-9_]+>')
}

# Same rule as Test-SafeName in Invoke-PSCatToolsReadOnly.ps1 (case-sensitive ASCII, <= 64 chars, no trailing '.', no reserved device names).
function Test-SafeNameLocal {
    param([AllowEmptyString()][string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return $false }
    if (-not ($Name -cmatch '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z')) { return $false }
    if ($Name -match '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)') { return $false }
    return $true
}

# Parses a JSON file. Throws on empty content; returns $null for a missing file or a JSON null.
function Read-JsonConfig {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'the file is empty' }
    return ($raw | ConvertFrom-Json)
}

# $true when the ACE identity is Everyone, Authenticated Users, BUILTIN\Users or <domain>\Domain Users. SID first, name as fallback.
function Test-BroadPrincipal {
    param($Identity)
    $sidText = $null
    try { $sidText = $Identity.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $sidText = $null }
    if ($null -ne $sidText) {
        if ($sidText -in @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545')) { return $true }
        if ($sidText -match '^S-1-5-21-[0-9]+-[0-9]+-[0-9]+-513\z') { return $true }
        return $false
    }
    return ([string]$Identity.Value -match '(^|\\)(Everyone|Users|Authenticated Users|Domain Users)\z')
}

# Section wrapper: an unexpected error becomes one FAIL row and the script continues with the next section.
function Invoke-Section {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Body)
    try { & $Body }
    catch { Add-Check $Name 'unexpected error' 'FAIL' ("section aborted: $($_.Exception.Message) (at line $($_.InvocationInfo.ScriptLineNumber))") }
}

# Shared state between sections (script scope, so the scriptblocks below can set it).
$script:Settings = $null
$script:Inventory = $null
$script:Activities = $null
$script:SecretRefs = [System.Collections.Generic.List[object]]::new()
$script:VaultOk = $false
$script:VaultName = ''
$script:SmtpEnabled = $false
$script:WebhookEnabled = $false
$script:Smtp = $null
$script:Webhook = $null

# ---------------------------------------------------------------- 1. Runtime
Invoke-Section 'Runtime' {
    $psv = $PSVersionTable.PSVersion
    if (($psv.Major -gt 7) -or (($psv.Major -eq 7) -and ($psv.Minor -ge 6))) { Add-Check 'Runtime' 'PowerShell >= 7.6' 'PASS' ("version=$psv edition=$($PSVersionTable.PSEdition) os=$($PSVersionTable.OS)") }
    else { Add-Check 'Runtime' 'PowerShell >= 7.6' 'FAIL' ("version=$psv") }
    Add-Check 'Runtime' 'Identity' 'INFO' ("user=$([System.Environment]::UserName) HOME=$HOME (hosts.json and SecretStore are per-user: the scheduled-task account must be the one that onboards host keys and owns the vault)")
}

# ---------------------------------------------------------------- 2. Modules
Invoke-Section 'Modules' {
    $moduleReq = @(
        [pscustomobject]@{ Name = 'Posh-SSH'; Min = [version]'4.0.0'; FailIfLow = $true },
        [pscustomobject]@{ Name = 'Microsoft.PowerShell.SecretManagement'; Min = [version]'1.1.2'; FailIfLow = $false },
        [pscustomobject]@{ Name = 'Microsoft.PowerShell.SecretStore'; Min = [version]'1.0.6'; FailIfLow = $false }
    )
    foreach ($req in $moduleReq) {
        $found = @(Get-Module -ListAvailable -Name $req.Name | Sort-Object -Property Version -Descending)
        if ($found.Count -eq 0) {
            Add-Check 'Modules' $req.Name 'FAIL' 'not found by Get-Module -ListAvailable'
            continue
        }
        $top = $found[0]
        if ($top.Version -ge $req.Min) { $res = 'PASS' }
        elseif ($req.FailIfLow) { $res = 'FAIL' }
        else { $res = 'WARN' }
        $prerelease = ''
        $privateData = Get-Prop $top 'PrivateData'
        if (($privateData -is [System.Collections.IDictionary]) -and $privateData.Contains('PSData') -and ($privateData['PSData'] -is [System.Collections.IDictionary]) -and $privateData['PSData'].Contains('Prerelease')) {
            $prerelease = [string]$privateData['PSData']['Prerelease']
        }
        $all = ($found | ForEach-Object { '{0} @ {1}' -f $_.Version, $_.ModuleBase }) -join ' | '
        $detail = "highest=$($top.Version) required>=$($req.Min); installed: $all"
        if ($prerelease.Length -gt 0) {
            $detail += " | PRERELEASE tag '$prerelease' on the highest version"
            if ($res -eq 'PASS') { $res = 'WARN' }
        }
        Add-Check 'Modules' $req.Name $res $detail

        if ($req.Name -eq 'Posh-SSH') {
            if ($found.Count -gt 1) {
                Add-Check 'Modules' 'Posh-SSH versions' 'WARN' 'more than one version installed; the script imports with -MinimumVersion 4.0.0 but verify which one loads first'
            }
            try {
                $bc = @(Get-ChildItem -LiteralPath $top.ModuleBase -Recurse -Filter 'BouncyCastle*.dll' -File)
                if ($bc.Count -eq 0) {
                    Add-Check 'Modules' 'Posh-SSH BouncyCastle' 'INFO' 'no BouncyCastle*.dll found under the module folder'
                }
                else {
                    $bcText = ($bc | ForEach-Object { '{0} v{1}' -f $_.FullName, $_.VersionInfo.FileVersion }) -join ' | '
                    Add-Check 'Modules' 'Posh-SSH BouncyCastle' 'INFO' $bcText
                }
            }
            catch {
                Add-Check 'Modules' 'Posh-SSH BouncyCastle' 'WARN' "could not enumerate: $($_.Exception.Message)"
            }
        }
    }
}

# ---------------------------------------------------------------- 3. Config files
Invoke-Section 'Config' {
    foreach ($n in 'settings', 'inventory', 'activities') {
        $p = [System.IO.Path]::Combine($ConfigDir, "$n.json")
        try {
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Add-Check 'Config' "$n.json" 'FAIL' "missing: $p"; continue }
            $obj = Read-JsonConfig -Path $p
            if ($null -eq $obj) { Add-Check 'Config' "$n.json" 'FAIL' "contains a JSON null instead of an object: $p"; continue }
            Add-Check 'Config' "$n.json" 'PASS' "parsed: $p"
            if ($n -eq 'settings') { $script:Settings = $obj }
            elseif ($n -eq 'inventory') { $script:Inventory = $obj }
            else { $script:Activities = $obj }
        }
        catch {
            Add-Check 'Config' "$n.json" 'FAIL' "parse error in ${p}: $($_.Exception.Message)"
        }
    }
}

# ---------------------------------------------------------------- 3a. Platform files
# One row per platform file: the ones that come with the tool (<tool folder>\platforms) and your own (<settings
# folder>\platforms.local). A file of your own has to be approved in the menu (option W) before a device can use it.
$script:Platforms = @()
Invoke-Section 'Platforms' {
    $script:Platforms = @(Get-PSCatToolsPlatformSummary -ToolRoot $PSScriptRoot -ConfigPath $ConfigDir)
    if (@($script:Platforms | Where-Object { $_.Usable }).Count -eq 0) { Add-Check 'Platforms' 'platforms' 'FAIL' "no usable platform file in $([System.IO.Path]::Combine($PSScriptRoot, 'platforms')); unpack the whole PSCatTools zip into one folder" }
    foreach ($platform in $script:Platforms) {
        $shownFile = ConvertTo-PSCatToolsShownText -Text ([string]$platform.FileName)
        $where = if ($platform.Source -eq 'Shipped') { "platforms\$shownFile" } else { "platforms.local\$shownFile" }
        switch ([string]$platform.State) {
            'Shipped'     { Add-Check 'Platforms' (ConvertTo-PSCatToolsShownText -Text ([string]$platform.Name)) 'PASS' "comes with the tool ($where): $($platform.DisplayName)" }
            'Approved'    { Add-Check 'Platforms' (ConvertTo-PSCatToolsShownText -Text ([string]$platform.Name)) 'PASS' "your file ($where), approved: $($platform.DisplayName)" }
            'NotApproved' { Add-Check 'Platforms' (ConvertTo-PSCatToolsShownText -Text ([string]$platform.Name)) 'WARN' "your file ($where) is not approved yet; a device of this platform fails with PlatformNotApproved until you approve the file in the menu (option W)" }
            'Changed'     { Add-Check 'Platforms' (ConvertTo-PSCatToolsShownText -Text ([string]$platform.Name)) 'WARN' "your file ($where) was changed after it was approved, so the approval has ended; a device of this platform fails with PlatformNotApproved until you approve the file again in the menu (option W)" }
            default       {
                $verdict = if (($platform.Source -eq 'Shipped') -and (-not $platform.Stray)) { 'FAIL' } else { 'WARN' }
                Add-Check 'Platforms' (ConvertTo-PSCatToolsShownText -Text ([string]$platform.Name)) $verdict "$where cannot be used: $(@($platform.Problems) -join ' ')"
            }
        }
    }
}

# ---------------------------------------------------------------- 4. Inventory
Invoke-Section 'Inventory' {
    # every platform file gives a name, usable or not: a device on a file that cannot be used fails by itself at run time
    $knownVendors = @($script:Platforms | ForEach-Object { [string]$_.Name } | Sort-Object -Unique)
    $usableVendors = @($script:Platforms | Where-Object { $_.Usable } | ForEach-Object { [string]$_.Name })
    $devices = Get-PropList $script:Inventory 'Devices'
    if ($devices.Count -eq 0) { Add-Check 'Inventory' 'Devices' 'FAIL' 'no devices found in inventory.json' }
    $seen = @{}
    foreach ($d in $devices) {
        $dn = [string](Get-Prop $d 'Name')
        $addr = [string](Get-Prop $d 'Address')
        $vendor = [string](Get-Prop $d 'VendorProfile')
        $port = [string](Get-Prop $d 'Port')
        $enabledRaw = Get-Prop $d 'Enabled'
        $cred = [string](Get-Prop $d 'CredentialSecretName')
        $enab = [string](Get-Prop $d 'EnableSecretName')
        $problems = [System.Collections.Generic.List[string]]::new()
        $warns = [System.Collections.Generic.List[string]]::new()
        if (-not (Test-SafeNameLocal $dn)) { $problems.Add('Name violates the safe-name rule') }
        elseif ($seen.ContainsKey($dn.ToLowerInvariant())) { $problems.Add('duplicate Name') }
        else { $seen[$dn.ToLowerInvariant()] = $true }
        if ($knownVendors -notcontains $vendor) { $problems.Add("VendorProfile '$vendor' is not one of $($knownVendors -join ', ')") }
        elseif ($usableVendors -notcontains $vendor) { $warns.Add("the platform file of '$vendor' cannot be used yet (see the Platforms rows)") }
        if ([string]::IsNullOrWhiteSpace($cred)) { $problems.Add('CredentialSecretName missing') }
        if (($null -ne $enabledRaw) -and ($enabledRaw -isnot [bool])) { $problems.Add("Enabled must be a JSON boolean (got '$enabledRaw')") }
        if ([string]::IsNullOrWhiteSpace($addr) -or (Test-IsPlaceholder $addr)) { $warns.Add('Address empty or placeholder') }
        if (-not [string]::IsNullOrWhiteSpace($cred)) { $script:SecretRefs.Add([pscustomobject]@{ Name = $cred; UsedBy = "$dn (credential)" }) }
        if (-not [string]::IsNullOrWhiteSpace($enab)) { $script:SecretRefs.Add([pscustomobject]@{ Name = $enab; UsedBy = "$dn (enable)" }) }
        if ($problems.Count -gt 0) { $res = 'FAIL' } elseif ($warns.Count -gt 0) { $res = 'WARN' } else { $res = 'PASS' }
        $detail = "address=$addr vendor=$vendor port=$port enabled=$enabledRaw credential=$cred enable=$enab"
        if ($problems.Count -gt 0) { $detail += ' | PROBLEMS: ' + ($problems -join '; ') }
        if ($warns.Count -gt 0) { $detail += ' | NOTES: ' + ($warns -join '; ') }
        Add-Check 'Inventory' $dn $res $detail
    }
}

# ---------------------------------------------------------------- 5. Activities
Invoke-Section 'Activities' {
    $knownTypes = @('Device.Backup.RunningConfig', 'Device.CLI.ReadOnlyCommands', 'Device.Report')
    $acts = Get-PropList $script:Activities 'Activities'
    if ($acts.Count -eq 0) { Add-Check 'Activities' 'Activities' 'FAIL' 'no activities found in activities.json' }
    $seenAct = @{}
    foreach ($a in $acts) {
        $an = [string](Get-Prop $a 'Name')
        $at = [string](Get-Prop $a 'Type')
        $startupRaw = Get-Prop $a 'IncludeStartupConfig'
        $problems = [System.Collections.Generic.List[string]]::new()
        if (-not (Test-SafeNameLocal $an)) { $problems.Add('Name violates the safe-name rule') }
        elseif ($seenAct.ContainsKey($an.ToLowerInvariant())) { $problems.Add('duplicate Name') }
        else { $seenAct[$an.ToLowerInvariant()] = $true }
        if ($knownTypes -notcontains $at) { $problems.Add("Type '$at' is not one of $($knownTypes -join ', ')") }
        if (($null -ne $startupRaw) -and ($startupRaw -isnot [bool])) { $problems.Add("IncludeStartupConfig must be a JSON boolean (got '$startupRaw')") }
        if ($problems.Count -gt 0) { Add-Check 'Activities' $an 'FAIL' ("type=$at | PROBLEMS: " + ($problems -join '; ')) }
        else { Add-Check 'Activities' $an 'PASS' "type=$at" }
    }
    Add-Check 'Activities' 'Next step' 'INFO' 'gate pre-flight is a separate read-only check: Invoke-PSCatToolsReadOnly.ps1 -ActivityName <NAME> -ConfigPath <DIR> -ValidateOnly'
}

# ---------------------------------------------------------------- 6. Alerting references, vault and secrets (metadata only)
Invoke-Section 'Secrets' {
    if ($null -eq $script:Settings) {
        Add-Check 'Secrets' 'settings.json' 'FAIL' 'settings.json was not loaded (see the Config section); the alerting, vault and secret checks were skipped.'
        return
    }
    $alerting = Get-Prop $script:Settings 'Alerting'
    $script:Smtp = Get-Prop $alerting 'Smtp'
    $script:Webhook = Get-Prop $alerting 'Webhook'
    foreach ($channel in @(
            @{ Name = 'Smtp'; Obj = $script:Smtp; Secret = 'CredentialSecretName'; Label = 'Alerting.Smtp (credential)' },
            @{ Name = 'Webhook'; Obj = $script:Webhook; Secret = 'UrlSecretName'; Label = 'Alerting.Webhook (URL)' })) {
        $enabledRaw = Get-Prop $channel.Obj 'Enabled'
        $enabled = $false
        if ($null -ne $enabledRaw) {
            if ($enabledRaw -is [bool]) { $enabled = $enabledRaw }
            else { Add-Check 'Alerting' "$($channel.Name).Enabled" 'FAIL' "must be a JSON boolean (got '$enabledRaw')" }
        }
        if ($channel.Name -eq 'Smtp') { $script:SmtpEnabled = $enabled } else { $script:WebhookEnabled = $enabled }
        if ($enabled) {
            $secretName = [string](Get-Prop $channel.Obj $channel.Secret)
            if ([string]::IsNullOrWhiteSpace($secretName)) { Add-Check 'Alerting' "$($channel.Name) secret" 'FAIL' "$($channel.Name) alerting is enabled but $($channel.Secret) is blank" }
            else { $script:SecretRefs.Add([pscustomobject]@{ Name = $secretName; UsedBy = $channel.Label }) }
        }
    }

    try {
        $allVaults = @(Get-SecretVault)
        if ($allVaults.Count -eq 0) { Add-Check 'Secrets' 'Registered vaults' 'INFO' 'none registered' }
        else {
            $vt = ($allVaults | ForEach-Object {
                    $isDefault = Get-Prop $_ 'IsDefault'
                    if ($null -eq $isDefault) { $isDefault = Get-Prop $_ 'IsDefaultVault' }
                    '{0} (module={1}, default={2})' -f (Get-Prop $_ 'Name'), (Get-Prop $_ 'ModuleName'), $isDefault
                }) -join ' | '
            Add-Check 'Secrets' 'Registered vaults' 'INFO' $vt
        }
    }
    catch {
        Add-Check 'Secrets' 'Registered vaults' 'WARN' "Get-SecretVault failed: $($_.Exception.Message)"
    }

    $script:VaultName = [string](Get-Prop $script:Settings 'SecretVaultName')
    $vaultName = $script:VaultName
    $vaultModule = ''
    if ([string]::IsNullOrWhiteSpace($vaultName)) {
        Add-Check 'Secrets' 'SecretVaultName' 'FAIL' 'blank in settings.json'
    }
    elseif (Test-IsPlaceholder $vaultName) {
        Add-Check 'Secrets' 'SecretVaultName' 'WARN' 'still a placeholder in settings.json'
    }
    elseif ($vaultName -match '[\*\?\[\]]') {
        Add-Check 'Secrets' 'SecretVaultName' 'FAIL' "contains wildcard characters ('$vaultName'); Get-SecretVault -Name treats the value as a wildcard"
    }
    else {
        try {
            $v = @(Get-SecretVault -Name $vaultName)
            if ($v.Count -ge 1) {
                $script:VaultOk = $true
                $vaultModule = [string](Get-Prop $v[0] 'ModuleName')
                Add-Check 'Secrets' "Vault '$vaultName'" 'PASS' "registered (module=$vaultModule)"
            }
            else { Add-Check 'Secrets' "Vault '$vaultName'" 'FAIL' 'not registered' }
        }
        catch {
            Add-Check 'Secrets' "Vault '$vaultName'" 'FAIL' "lookup failed: $($_.Exception.Message)"
        }
    }

    # An uninitialised SecretStore would prompt to be configured: do not query it. The folder location is an assumption.
    $storeUsable = $script:VaultOk
    if ($script:VaultOk -and ($vaultModule -match 'SecretStore')) {
        $localStore = if ($IsWindows) {
            [System.IO.Path]::Combine([string]$env:LOCALAPPDATA, 'Microsoft', 'PowerShell', 'secretmanagement', 'localstore')
        }
        else {
            [System.IO.Path]::Combine($HOME, '.secretmanagement', 'localstore')
        }
        if (-not (Test-Path -LiteralPath $localStore -PathType Container)) {
            $storeUsable = $false
            Add-Check 'Secrets' 'SecretStore initialised' 'WARN' "per-user store folder not found ($localStore): the vault looks uninitialised for this account, so secrets were not queried (a query would prompt). Initialise it in the CHANGE phase, then re-run this discovery."
        }
        else {
            Add-Check 'Secrets' 'SecretStore initialised' 'INFO' "per-user store folder exists: $localStore"
        }
    }

    $uniq = @{}
    foreach ($r in $script:SecretRefs) {
        if (-not $uniq.ContainsKey($r.Name)) { $uniq[$r.Name] = [System.Collections.Generic.List[string]]::new() }
        $uniq[$r.Name].Add($r.UsedBy)
    }
    foreach ($sn in ($uniq.Keys | Sort-Object)) {
        $usedBy = $uniq[$sn] -join ', '
        if (Test-IsPlaceholder $sn) { Add-Check 'Secrets' $sn 'WARN' "placeholder name (used by: $usedBy)"; continue }
        if ($sn -match '[\*\?\[\]]') { Add-Check 'Secrets' $sn 'FAIL' "name contains wildcard characters; Get-SecretInfo treats -Name as a wildcard (used by: $usedBy)"; continue }
        if (-not $script:VaultOk) { Add-Check 'Secrets' $sn 'WARN' "not checked because the vault is not confirmed (used by: $usedBy)"; continue }
        if (-not $storeUsable) { Add-Check 'Secrets' $sn 'WARN' "not checked because the SecretStore is uninitialised (used by: $usedBy)"; continue }
        try {
            $info = @(Get-SecretInfo -Name $sn -Vault $vaultName)
            if ($info.Count -eq 1) { Add-Check 'Secrets' $sn 'PASS' ("present, type=$(Get-Prop $info[0] 'Type') (used by: $usedBy)") }
            elseif ($info.Count -eq 0) { Add-Check 'Secrets' $sn 'FAIL' "not found in vault '$vaultName' (used by: $usedBy)" }
            else { Add-Check 'Secrets' $sn 'WARN' "$($info.Count) matches (used by: $usedBy)" }
        }
        catch {
            $message = $_.Exception.Message
            if ($message -match '(?i)password|locked|unlock|authenticat') {
                Add-Check 'Secrets' $sn 'FAIL' "the vault appears LOCKED or needs a password in this session: $message (used by: $usedBy)"
            }
            else { Add-Check 'Secrets' $sn 'FAIL' "Get-SecretInfo failed: $message (used by: $usedBy)" }
        }
    }
}

# ---------------------------------------------------------------- 7. MailKit (alerting)
Invoke-Section 'MailKit' {
    $mkDir = [string](Get-Prop $script:Smtp 'MailKitLibraryPath')
    if ([string]::IsNullOrWhiteSpace($mkDir) -or (Test-IsPlaceholder $mkDir)) {
        if ($script:SmtpEnabled) { Add-Check 'MailKit' 'MailKitLibraryPath' 'FAIL' 'SMTP alerting is enabled but the library path is empty or a placeholder' }
        else { Add-Check 'MailKit' 'MailKitLibraryPath' 'INFO' 'not set; SMTP alerting is disabled' }
    }
    else {
        foreach ($dll in 'BouncyCastle.Cryptography.dll', 'MimeKit.dll', 'MailKit.dll') {
            $dp = [System.IO.Path]::Combine($mkDir, $dll)
            if (Test-Path -LiteralPath $dp -PathType Leaf) {
                Add-Check 'MailKit' $dll 'PASS' ("present, file version " + (Get-Item -LiteralPath $dp).VersionInfo.FileVersion)
            }
            elseif ($script:SmtpEnabled) { Add-Check 'MailKit' $dll 'FAIL' "missing in $mkDir" }
            else { Add-Check 'MailKit' $dll 'INFO' "missing in $mkDir (SMTP alerting disabled)" }
        }
    }
}

# ---------------------------------------------------------------- 8. Posh-SSH known hosts (per-user)
Invoke-Section 'KnownHosts' {
    # Location not confirmed against the Posh-SSH 4.0 documentation.
    $hostsPath = [System.IO.Path]::Combine($HOME, '.poshssh', 'hosts.json')
    if (Test-Path -LiteralPath $hostsPath -PathType Leaf) {
        $hi = Get-Item -LiteralPath $hostsPath
        Add-Check 'KnownHosts' $hostsPath 'INFO' "present, $($hi.Length) bytes, last write $($hi.LastWriteTime.ToString('s')). Posh-SSH 4.0 uses a multi-key hosts.json that 3.x cannot read: keep a copy if this account also used Posh-SSH 3.x."
    }
    else {
        Add-Check 'KnownHosts' $hostsPath 'INFO' 'not present for this user (expected before the first host key is trusted from the Manage-PSCatToolsDevices menu, option T)'
    }
}

# ---------------------------------------------------------------- 9. Output roots and ACLs
Invoke-Section 'Paths' {
    $paths = Get-Prop $script:Settings 'Paths'
    foreach ($k in 'BackupRoot', 'OutputRoot', 'LogRoot') {
        $rp = [string](Get-Prop $paths $k)
        if ([string]::IsNullOrWhiteSpace($rp) -or (Test-IsPlaceholder $rp)) { Add-Check 'Paths' $k 'WARN' 'empty or still a placeholder in settings.json'; continue }
        # %NAME% in a path is replaced by that environment variable, as the tool does (for example %LOCALAPPDATA%\PSCatTools\Backups).
        $rp = Expand-PSCatToolsPath -Value $rp
        if (Test-PSCatToolsUnsetVariable -Value $rp) { Add-Check 'Paths' $k 'FAIL' "names an environment variable that is not set for this account: $rp"; continue }
        if (-not [System.IO.Path]::IsPathFullyQualified($rp)) { Add-Check 'Paths' $k 'FAIL' "not a fully qualified path: $rp"; continue }
        if (Test-Path -LiteralPath $rp -PathType Leaf) { Add-Check 'Paths' $k 'FAIL' "exists but is a FILE, not a folder: $rp"; continue }
        if (-not (Test-Path -LiteralPath $rp -PathType Container)) { Add-Check 'Paths' $k 'INFO' "does not exist yet: $rp (the script creates it at run time; pre-create it with the intended ACL in the CHANGE phase)"; continue }
        if (-not $IsWindows) { Add-Check 'Paths' $k 'INFO' "exists: $rp (ACL check skipped: Get-Acl is Windows-only per Learn)"; continue }
        try {
            $acl = Get-Acl -LiteralPath $rp
            $aces = @($acl.Access)
            $broad = @($aces | Where-Object { ($_.AccessControlType -eq 'Allow') -and (Test-BroadPrincipal $_.IdentityReference) })
            $aceText = ($aces | ForEach-Object { '{0}:{1}:{2}{3}' -f $_.IdentityReference.Value, $_.FileSystemRights, $_.AccessControlType, $(if ($_.IsInherited) { '(inh)' } else { '' }) }) -join '; '
            if ($broad.Count -gt 0) { $res = 'WARN' } else { $res = 'PASS' }
            $note = ''
            if ($broad.Count -gt 0) { $note = ' | BROAD ALLOW: ' + (($broad | ForEach-Object { $_.IdentityReference.Value }) -join ', ') + ' (backups contain secrets)' }
            Add-Check 'Paths' $k $res "exists: $rp | owner=$($acl.Owner) | ACEs: $aceText$note"
        }
        catch {
            Add-Check 'Paths' $k 'WARN' "exists: $rp | Get-Acl failed: $($_.Exception.Message)"
        }
    }
}

# ---------------------------------------------------------------- 10. Existing scheduled tasks (Windows)
Invoke-Section 'Scheduling' {
    if ($IsWindows) {
        try {
            $hits = 0
            foreach ($t in @(Get-ScheduledTask)) {
                $tn = [string](Get-Prop $t 'TaskName')
                $taskActions = Get-PropList $t 'Actions'
                $actText = ($taskActions | ForEach-Object { '{0} {1}' -f (Get-Prop $_ 'Execute'), (Get-Prop $_ 'Arguments') }) -join ' '
                if (($tn -match 'PSCat') -or ($actText -match 'PSCat')) {
                    $hits++
                    Add-Check 'Scheduling' "$(Get-Prop $t 'TaskPath')$tn" 'INFO' ("state=$(Get-Prop $t 'State') action=$actText")
                }
            }
            if ($hits -eq 0) { Add-Check 'Scheduling' 'PSCat tasks' 'INFO' 'no scheduled task named like *PSCat* or whose action mentions PSCat' }
        }
        catch {
            Add-Check 'Scheduling' 'Get-ScheduledTask' 'WARN' "could not enumerate: $($_.Exception.Message)"
        }
    }
    else {
        Add-Check 'Scheduling' 'Get-ScheduledTask' 'INFO' 'skipped (Windows-only check)'
    }
}

# ---------------------------------------------------------------- Output
$script:Rows | Format-Table -AutoSize -Wrap -Property Area, Item, Result, Detail
$cPass = @($script:Rows | Where-Object { $_.Result -eq 'PASS' }).Count
$cWarn = @($script:Rows | Where-Object { $_.Result -eq 'WARN' }).Count
$cFail = @($script:Rows | Where-Object { $_.Result -eq 'FAIL' }).Count
$cInfo = @($script:Rows | Where-Object { $_.Result -eq 'INFO' }).Count
Write-Output "DISCOVERY SUMMARY: PASS=$cPass WARN=$cWarn FAIL=$cFail INFO=$cInfo (read-only; nothing was changed)"
