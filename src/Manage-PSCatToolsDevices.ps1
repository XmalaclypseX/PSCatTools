# CHANGE ACTION — edits inventory.json (add / edit / remove devices, timestamped backup before every write); "Trust host key" also stores an SSH host key in the Posh-SSH hosts.json and runs one read-only activity against the device; "Back up config files to a zip" writes a new zip file into a folder you name
#Requires -Version 7.6
<#
.SYNOPSIS
    CHANGE PHASE - interactive menu to onboard new devices or edit existing ones for Invoke-PSCatToolsReadOnly.ps1.

.DESCRIPTION
    WARNING - THIS SCRIPT CHANGES LOCAL STATE (it never sends a configuration command to a device):
      * Add / Edit / Remove rewrite inventory.json. The previous file is first copied to
        inventory.json.pre-manage-<yyyyMMdd-HHmmss>. A removed entry can only be brought back from that copy.
        If the tool rejects the new file and you answer y, inventory.json is overwritten again with that copy.
      * Trust host key + first backup stores the SSH host-key fingerprint you confirm as trusted for this Windows
        account (New-SSHTrustedHost writes %USERPROFILE%\.poshssh\hosts.json). Devices on SSH port 22 only.
        It then runs the tool once for that device WITHOUT -TrustNewHostKeys: the tool reads the device login from
        the vault and logs in only if the device presents the stored key, then writes a first backup, a report and
        a log under the data roots. Like every run of the tool it may prune expired archive snapshots and it sends
        alerts if alerting is enabled in settings.json.
      * A stored key stays stored when that run fails. This script never replaces or removes a stored key.
      * Back up config files to a zip writes ONE NEW zip file into an existing folder that you name. The zip is NOT
        encrypted and holds every switch configuration, snapshot and diff under BackupRoot (with each folder's
        owner.json and last-backup.json) plus settings.json, inventory.json, activities.json and their
        .pre-manage-<stamp> safety copies: it contains device secrets. An existing file is never overwritten.
      * Change where backups, reports and logs are saved [P] rewrites the three Paths values in settings.json and
        nothing else in that file. The previous file is first copied to settings.json.pre-manage-<yyyyMMdd-HHmmss>.
        It never creates, moves or deletes a folder: backups already taken stay where they are.
      * Vault [V], choice 2 (the vault password is forgotten or lost) starts Initialize-PSCatTools.ps1. After you
        answer d and type DELETE, that script erases EVERY login and secret this Windows account keeps in its
        SecretStore, which cannot be undone, and creates a new vault. This menu itself has no code that erases a
        vault or a login, and erasing is never passed as a parameter. Choice 1 only reads names and types.
    Nothing is written without an answer typed at the prompt. Run it with -WhatIf first.

    What it does:
      0. Before anything else, on a copy or a Windows account that is not set up (placeholders in settings.json or
         inventory.json, or no modules or no vault for this account): says so and offers to start
         Initialize-PSCatTools.ps1, the second part of the first-time setup. With -WhatIf that script only plans.
         n opens the menu without it. When the modules are missing it points to Setup-PSCatTools.ps1 and ends.
      1. Reads inventory.json and lists the devices, with whether an SSH host key is already trusted for each.
      2. Shows a menu: [A]dd, [E]dit, [T]rust host key + first backup, [R]emove, [B]ack up config files to a zip,
         [N] run a backup now (all devices or one), [O]pen the last HTML report, [S]how the last run in plain words,
         [D]octor (health check with a fix hint per line), [P] change where backups, reports and logs are saved,
         [C]heck the saved configs (unsaved changes, secrets with the values hidden, weak settings, backup age),
         [F]ind a text in the saved configs, [X] run one show command on the switches, [W] platforms (device
         types), [V] vault (check the saved logins; erase the vault and start new when its password is lost), [Q]uit.
         [N] and [X] run the tool (it reads the vault, logs in to the devices and writes backups or answers, reports and
         logs, like Trust does). [O], [S], [D], [C] and [F] only read; [C] and [F] contact no switch.
      3. Add and Edit ask for the device name and the IP address (or host name), then platform, SSH port,
         credential secret name, groups and enabled state. Enter keeps the value shown in [brackets].
      4. Every inventory write: shows what will change and asks for confirmation, checks that the file did not
         change on disk since it was read, copies it to a backup and checks the copy, writes the new file
         (temporary file, then replace), reads it back and compares it with what was intended, then runs the tool's
         offline -ValidateOnly pre-flight. If the tool rejects the new file you are offered a restore from the backup.
      5. Trust: asks the device for its host key (key exchange only, no login), shows the SHA-256 fingerprint and
         any key already stored, and asks you to type YES (y/N when that key is already trusted). It stores
         exactly that key as trusted, reads it back,
         and then runs the tool once for that device without -TrustNewHostKeys, so the login is only sent to a
         device that presents the confirmed key. A stored key that differs from the offered key is never
         replaced: the action stops.

      6. Back up config files to a zip: shows how many files would be included per device folder (the files the
         tool wrote in Current and Archive under BackupRoot, plus the three JSON files) and what is left out, asks
         for an existing destination folder and for YES, writes PSCatTools-configs-<yyyyMMdd-HHmmss>.zip there, then
         re-opens the zip and compares every entry with the SHA-256 taken from its source file as it was added.
      7. Vault [V]: shows which vault this copy uses and which saved logins the device list needs; nothing is opened
         for that. Choice 1 opens the vault (it asks for its password) and says which of those logins it holds.
         Choice 2 is for a vault password that is forgotten or lost: it starts Initialize-PSCatTools.ps1, which asks
         u or d and, for d, for DELETE to be typed before it erases the store, then for a new vault password and
         one device login. Back in the menu, the other logins the list needs are asked for.
      8. After an action it waits for Enter, clears the window and shows the menu again. The lines printed at start
         stay until the first action has ended. Not with -KeepScreen, and never when input or output is redirected.

    The file is re-serialized on every write, so its indentation changes. Keys this script does not know are kept.
    JSON comments are not supported (the script refuses to edit a file that contains them).
    EnableSecretName and ProfileOverrides are not edited here.

    -WhatIf: a full rehearsal. Every prompt, confirmation and check runs; each inventory write, each host key to be
    stored, each run of the tool against a device and each zip file is shown as "What if" and skipped. Two read-only things still
    happen: the tool's offline -ValidateOnly pre-flight at start (no network, no secrets, no files) and, in the
    Trust action, the key-exchange request to the device (no login, nothing stored).
    Exit code: 0 = menu closed normally, 1 = the script could not start, inventory.json could not be read, or no
    interactive input was available.

    Tested floor: PowerShell 7.6 on Windows with Posh-SSH 4.0.0 (the tool itself requires 7.6).
    Parsed, linted and exercised on Linux against simulated switches; not run on Windows by its author.

.PARAMETER ConfigPath
    Folder that holds settings.json, inventory.json and activities.json. Default: this script's folder.
    Invoke-PSCatToolsReadOnly.ps1 is always taken from this script's folder.

.PARAMETER OnboardActivity
    Activity that the Trust action runs for the device. Default: Backup.Running.

.PARAMETER KeepScreen
    The window is not cleared when the menu comes back after an action, and there is no "Press Enter" in between:
    everything stays on the screen, as before 1.1.1. Use it when you want to copy a whole session.

.EXAMPLE
    .\Manage-PSCatToolsDevices.ps1 -WhatIf
    .\Manage-PSCatToolsDevices.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._\-]{0,63}\z')]
    [string]$OnboardActivity = 'Backup.Running',

    # The window is not cleared when the menu comes back after an action.
    [switch]$KeepScreen
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false   # a non-zero exit code of the tool is read from $LASTEXITCODE, never thrown

$script:Cmdlet            = $PSCmdlet
$script:PlanOnly          = [bool]$WhatIfPreference -or ($PSBoundParameters.ContainsKey('WhatIf') -and [bool]$PSBoundParameters['WhatIf'])
$script:InputEnded        = $false
$script:SaveResult        = ''
$script:ValidateExit      = -1
$script:ValidateOutput    = @()
$script:BaselineExit      = -1
$script:FirstRunResult    = 'Menu'
$script:FirstRunDone      = $false
$script:ToolExit          = -1
$script:ScreenClearable   = $false   # set in Main: may the window be cleared when the menu comes back (see Test-ScreenClearable)
$script:VaultOpenResult   = ''
$script:VaultOpenNote     = ''
$script:VaultResetResult  = ''
$script:PoshSshReady      = $false
$script:PoshSshNote       = ''
$script:TrustActivity     = $OnboardActivity
$script:ConfigDir         = ''
$script:InventoryPath     = ''
$script:ActivitiesPath    = ''
$script:ToolPath          = ''
$script:HostsFile         = ''
$script:PwshPath          = 'pwsh'
$script:Platforms         = @()   # one row per platform file, from the shared module (Read-PlatformList)
$script:KnownVendors      = @()   # the names of the platforms a device can be given: those whose file can be used
$script:SafeNameRegex     = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'   # same as the tool; use with -cmatch
$script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'          # same as the tool; case-insensitive
$script:AddressRegex      = '^[A-Za-z0-9][A-Za-z0-9._:\[\]%-]*\z'                      # same as the tool
$script:PlaceholderRegex  = '<[A-Z][A-Z0-9_]*>'                                        # same as the tool; case-sensitive
$script:SecretNameRegex   = '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z'
$script:Utf8NoBom         = [System.Text.UTF8Encoding]::new($false)
$script:ZipSkipped        = [System.Collections.Generic.List[string]]::new()

#region Helpers for parsed JSON

function Get-Prop {
    # Value of a scalar or object property on a parsed JSON object; $null when the object or the property is missing.
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-List {
    # Items of an array-valued property, one output per item; nothing when the property is missing, null or empty.
    # Always call it as @(Get-List ...).
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Object) { return }
    $property = $Object.PSObject.Properties[$Name]
    if (($null -eq $property) -or ($null -eq $property.Value)) { return }
    foreach ($item in @($property.Value)) {
        if ($null -ne $item) { $item }
    }
}

function Set-Prop {
    # Sets a property on a parsed JSON object and adds it when it does not exist yet.
    param([Parameter(Mandatory = $true)]$Object, [Parameter(Mandatory = $true)][string]$Name, [AllowNull()]$Value)
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $Object.PSObject.Properties.Add([System.Management.Automation.PSNoteProperty]::new($Name, $Value))
    } else {
        $property.Value = $Value
    }
}

function Get-CanonicalJson {
    # Compact JSON text of a document; two documents with the same content give the same text.
    param([Parameter(Mandatory = $true)]$Document)
    return (ConvertTo-Json -InputObject $Document -Depth 32 -Compress)
}

#endregion Helpers for parsed JSON

#region Validation (mirrors the tool's inventory rules)

function Test-Placeholder {
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    return [regex]::IsMatch($Value, $script:PlaceholderRegex)
}

function Test-SafeName {
    # '' when the tool accepts the name (device or group), otherwise the reason.
    param([AllowNull()][AllowEmptyString()][string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return 'a name is required' }
    if (-not ($Name -cmatch $script:SafeNameRegex)) { return "use ASCII letters, digits, '.', '_' or '-'; start with a letter or digit; at most 64 characters; no trailing '.'" }
    if ($Name -match $script:ReservedNameRegex) { return 'that is a reserved Windows device name' }
    return ''
}

function Test-Address {
    # '' when the address is acceptable, otherwise the reason.
    param([AllowNull()][AllowEmptyString()][string]$Address)
    if ([string]::IsNullOrWhiteSpace($Address)) { return 'an address is required' }
    if (Test-Placeholder -Value $Address) { return 'that is still a <PLACEHOLDER>' }
    if ($Address -notmatch $script:AddressRegex) { return 'that is not a plausible host name or IP address' }
    if ($Address -match '^[0-9]+(?:\.[0-9]+)*\z') {
        $parts = $Address.Split('.')
        if ($parts.Count -ne 4) { return 'an IPv4 address needs four numbers (a.b.c.d)' }
        foreach ($part in $parts) {
            if (($part.Length -gt 3) -or ([int]$part -gt 255)) { return 'each IPv4 number must be 0-255' }
        }
    }
    return ''
}

function Test-SameSet {
    # True when both name lists hold the same names (case-insensitive, order ignored).
    param([string[]]$Left = @(), [string[]]$Right = @())
    if ($null -eq $Left) { $Left = @() }
    if ($null -eq $Right) { $Right = @() }
    if ($Left.Count -ne $Right.Count) { return $false }
    foreach ($item in $Left) {
        if (-not ($Right -contains $item)) { return $false }
    }
    return $true
}

function Get-MostCommon {
    # Most frequent non-empty value (the first one wins a tie); $Fallback when there is none.
    param([string[]]$Values = @(), [AllowEmptyString()][string]$Fallback = '')
    $counts = @{}
    foreach ($value in @($Values)) {
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        $key = $value.ToLowerInvariant()
        if ($counts.ContainsKey($key)) { $counts[$key] = $counts[$key] + 1 } else { $counts[$key] = 1 }
    }
    $best = $Fallback
    $bestCount = 0
    foreach ($value in @($Values)) {
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        $count = $counts[$value.ToLowerInvariant()]
        if ($count -gt $bestCount) { $best = $value; $bestCount = $count }
    }
    return $best
}

function Format-NameList {
    param([string[]]$Names = @())
    if (($null -eq $Names) -or ($Names.Count -eq 0)) { return '(none)' }
    return ($Names -join ', ')
}

#endregion Validation

#region Prompts

function Read-Text {
    # One trimmed line of input. Enter returns $Default (which may be ''). When input has ended, sets $script:InputEnded and returns $Default.
    param([Parameter(Mandatory = $true)][string]$Prompt, [AllowEmptyString()][string]$Default = '')
    $label = $Prompt
    if ($Default.Length -gt 0) { $label = '{0} [{1}]' -f $Prompt, $Default }
    $text = Read-Host -Prompt $label
    if ($null -eq $text) { $script:InputEnded = $true; return $Default }
    $text = ([string]$text).Trim()
    if ($text.Length -eq 0) { return $Default }
    return $text
}

function Read-YesNo {
    # Only y, yes, n, no or Enter (the default) count. Anything else is asked again, so that a slip such as 'yy' at a
    # question whose default is yes is not read as no. Five unusable answers count as no.
    param([Parameter(Mandatory = $true)][string]$Prompt, [bool]$Default = $false)
    $hint = 'y/N'
    if ($Default) { $hint = 'Y/n' }
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        $value = Read-Text -Prompt ('{0} ({1})' -f $Prompt, $hint)
        if ($value.Length -eq 0) { return $Default }
        if ($value -match '^(?:y|yes)\z') { return $true }
        if ($value -match '^(?:n|no)\z') { return $false }
        if ($script:InputEnded) { return $false }
        Write-Host ("  '{0}' is neither y nor n." -f $value) -ForegroundColor Yellow
    }
    Write-Host '  Five answers that are neither y nor n: taken as no.' -ForegroundColor Yellow
    return $false
}

function Resolve-DeviceInput {
    # Pure. What was typed where a device is asked for: the name as the list spells it, found by name first and then by
    # its number in the table. '' when the list has no such device.
    param([AllowNull()][object[]]$Views, [AllowEmptyString()][string]$Text)
    foreach ($view in @($Views)) { if (($null -ne $view) -and ([string]$view.Name -ieq $Text)) { return [string]$view.Name } }
    $number = 0
    if ([int]::TryParse($Text, [ref]$number)) {
        foreach ($view in @($Views)) { if (($null -ne $view) -and ($view.Index -eq $number)) { return [string]$view.Name } }
    }
    return ''
}

function Read-DeviceName {
    # A valid device name that no other device uses; '' when cancelled. Keeping $Default is always accepted.
    param([AllowEmptyString()][string]$Default = '', [string[]]$OtherNames = @())
    if ($null -eq $OtherNames) { $OtherNames = @() }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  Device name' -Default $Default
        if ($value.Length -eq 0) { return '' }
        if (($Default.Length -gt 0) -and ($value -ceq $Default)) { return $value }
        $problem = Test-SafeName -Name $value
        if (($problem.Length -eq 0) -and ($value -ieq 'Reports')) { $problem = "'Reports' is the name of the folder for the HTML reports, so the tool refuses it as a device name" }
        if (($problem.Length -eq 0) -and ($OtherNames -contains $value)) { $problem = 'another device already has that name (names are compared without regard to case)' }
        if ($problem.Length -eq 0) { return $value }
        Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow
        if ($script:InputEnded) { return '' }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Read-DeviceAddress {
    # A plausible IP address or host name; '' when cancelled. Keeping $Default is always accepted.
    param([AllowEmptyString()][string]$Default = '')
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  IP address or host name' -Default $Default
        if ($value.Length -eq 0) { return '' }
        if (($Default.Length -gt 0) -and ($value -ceq $Default)) { return $value }
        $problem = Test-Address -Address $value
        if ($problem.Length -eq 0) { return $value }
        Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow
        if ($script:InputEnded) { return '' }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Read-Port {
    # An SSH port 1-65535; 0 when cancelled.
    param([int]$Default = 22)
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  SSH port' -Default ([string]$Default)
        $number = 0
        if ([int]::TryParse($value, [ref]$number) -and ($number -ge 1) -and ($number -le 65535)) { return $number }
        Write-Host '  Not accepted: the port must be a number from 1 to 65535.' -ForegroundColor Yellow
        if ($script:InputEnded) { return 0 }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return 0
}

function Read-Choice {
    # Numbered list. Returns the chosen option; Enter returns $Default. With -AllowOther, text that is not a number is returned as typed.
    # Returns '' when cancelled (Enter with no default, or three invalid entries).
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [string[]]$Options = @(),
        [AllowEmptyString()][string]$Default = '',
        [switch]$AllowOther
    )
    if ($null -eq $Options) { $Options = @() }
    Write-Host ('  {0}:' -f $Title)
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ('    {0}) {1}' -f ($i + 1), $Options[$i])
    }
    $label = '  Number'
    if ($AllowOther) { $label = '  Number, or type another name' }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt $label -Default $Default
        if ($value.Length -eq 0) { return '' }
        if (($Default.Length -gt 0) -and ($value -ceq $Default)) { return $Default }
        $number = 0
        if ([int]::TryParse($value, [ref]$number)) {
            if (($number -ge 1) -and ($number -le $Options.Count)) { return $Options[$number - 1] }
            Write-Host ('  Not accepted: there is no option {0}.' -f $number) -ForegroundColor Yellow
        } else {
            foreach ($option in $Options) {
                if ($option -ieq $value) { return $option }
            }
            if ($AllowOther) { return $value }
            Write-Host '  Not accepted: enter one of the numbers.' -ForegroundColor Yellow
        }
        if ($script:InputEnded) { return '' }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Read-SecretName {
    # Name of the vault entry that holds the device login; '' when cancelled. Keeping $Default is always accepted.
    param([string[]]$Known = @(), [AllowEmptyString()][string]$Default = '')
    if ($null -eq $Known) { $Known = @() }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Choice -Title 'Credential secret name (the vault entry that holds the device login)' -Options $Known -Default $Default -AllowOther
        if ($value.Length -eq 0) { return '' }
        if (($Default.Length -gt 0) -and ($value -ceq $Default)) { return $value }
        if ($Known -contains $value) { return $value }
        if ($value -cmatch $script:SecretNameRegex) { return $value }
        Write-Host "  Not accepted: for a new name use letters, digits, '.', '_' or '-' and start with a letter or digit." -ForegroundColor Yellow
        if ($script:InputEnded) { return '' }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Read-GroupSelection {
    # Returns an object: Ok (false when cancelled) and Names (the groups the device should be a member of; may be empty).
    param([string[]]$GroupNames = @(), [string[]]$Default = @())
    if ($null -eq $GroupNames) { $GroupNames = @() }
    if ($null -eq $Default) { $Default = @() }
    Write-Host '  Groups:'
    for ($i = 0; $i -lt $GroupNames.Count; $i++) {
        Write-Host ('    {0}) {1}' -f ($i + 1), $GroupNames[$i])
    }
    Write-Host '    Enter numbers separated by commas, 0 for no group, or type a new group name.'
    $defaultText = '0'
    if ($Default.Count -gt 0) { $defaultText = ($Default -join ',') }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  Groups' -Default $defaultText
        if ($value -ceq $defaultText) { return [pscustomobject]@{ Ok = $true; Names = $Default } }
        $names = [System.Collections.Generic.List[string]]::new()
        $problem = ''
        foreach ($token in $value.Split(',')) {
            $item = $token.Trim()
            if ($item.Length -eq 0) { continue }
            $candidate = $item
            $number = 0
            if ([int]::TryParse($item, [ref]$number)) {
                if ($number -eq 0) { continue }
                if (($number -lt 1) -or ($number -gt $GroupNames.Count)) { $problem = ('there is no group number {0}' -f $number); break }
                $candidate = $GroupNames[$number - 1]
            } else {
                foreach ($existing in $GroupNames) {
                    if ($existing -ieq $item) { $candidate = $existing }
                }
                $nameProblem = Test-SafeName -Name $candidate
                if ($nameProblem.Length -gt 0) { $problem = ("group name '{0}': {1}" -f $candidate, $nameProblem); break }
            }
            if (-not ($names -contains $candidate)) { $names.Add($candidate) }
        }
        if ($problem.Length -eq 0) { return [pscustomobject]@{ Ok = $true; Names = $names.ToArray() } }
        Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow
        if ($script:InputEnded) { break }
    }
    Write-Host '  Group selection cancelled.' -ForegroundColor Yellow
    return [pscustomobject]@{ Ok = $false; Names = @() }
}

function Select-Device {
    # The device record chosen by number or name; $null when nothing was chosen.
    param([object[]]$Views = @(), [Parameter(Mandatory = $true)][string]$Purpose)
    $value = Read-Text -Prompt ('{0} - device number or name (Enter = back)' -f $Purpose)
    if ($value.Length -eq 0) { return $null }
    foreach ($view in @($Views)) {
        if ($view.Name -ieq $value) { return $view }
    }
    $number = 0
    if ([int]::TryParse($value, [ref]$number)) {
        foreach ($view in @($Views)) {
            if ($view.Index -eq $number) { return $view }
        }
    }
    Write-Host '  No such device.' -ForegroundColor Yellow
    return $null
}

#endregion Prompts

#region Inventory read and display

function Get-DeviceView {
    # One record per Devices entry, for display and editing. Always call it as @(Get-DeviceView ...).
    param([Parameter(Mandatory = $true)]$Document)
    $groups = @(Get-List -Object $Document -Name 'Groups')
    $index = 0
    foreach ($device in @(Get-List -Object $Document -Name 'Devices')) {
        $index++
        $name = [string](Get-Prop -Object $device -Name 'Name')
        $memberOf = [System.Collections.Generic.List[string]]::new()
        foreach ($group in $groups) {
            $members = @(Get-List -Object $group -Name 'Devices')
            if ($members -contains $name) { $memberOf.Add([string](Get-Prop -Object $group -Name 'Name')) }
        }
        $enabled = $true
        $enabledRaw = Get-Prop -Object $device -Name 'Enabled'
        if ($enabledRaw -is [bool]) { $enabled = $enabledRaw }
        $port = 22
        $portParsed = 0
        if ([int]::TryParse([string](Get-Prop -Object $device -Name 'Port'), [ref]$portParsed)) { $port = $portParsed }
        [pscustomobject]@{
            Index                = $index
            Name                 = $name
            Address              = [string](Get-Prop -Object $device -Name 'Address')
            VendorProfile        = [string](Get-Prop -Object $device -Name 'VendorProfile')
            Port                 = $port
            CredentialSecretName = [string](Get-Prop -Object $device -Name 'CredentialSecretName')
            EnableSecretName     = [string](Get-Prop -Object $device -Name 'EnableSecretName')
            Enabled              = $enabled
            Groups               = $memberOf.ToArray()
            Node                 = $device
        }
    }
}

function Read-InventoryState {
    # Reads and parses inventory.json. Returns Document (parsed), Hash (SHA-256 of the file as read), Views and GroupNames.
    # Throws when the file cannot be edited safely.
    if (-not [System.IO.File]::Exists($script:InventoryPath)) { throw ('inventory.json was not found in {0}.' -f $script:ConfigDir) }
    $hashBefore = (Get-FileHash -LiteralPath $script:InventoryPath -Algorithm SHA256 -ErrorAction Stop).Hash
    $raw = Get-Content -LiteralPath $script:InventoryPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
    # Decoded once more strictly: bytes that are not valid (a file saved as ANSI) would otherwise be replaced by a
    # substitute character and written back that way. A file with a UTF-16 mark is read as before.
    $textProblem = Get-PSCatToolsTextProblem -Bytes ([System.IO.File]::ReadAllBytes($script:InventoryPath))
    if ($textProblem.Length -gt 0) { throw ('inventory.json cannot be edited: {0} and try again. It was not changed.' -f $textProblem) }
    $hashAfter = (Get-FileHash -LiteralPath $script:InventoryPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($hashBefore -ne $hashAfter) { throw 'inventory.json changed while it was being read. Try again.' }
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'inventory.json is empty.' }
    $withoutStrings = [regex]::Replace($raw, '"(?:[^"\\]|\\.)*"', '""')
    if ($withoutStrings -match '//|/\*') { throw 'inventory.json contains JSON comments. This script rewrites the file and would drop them: remove the comments or edit the file by hand.' }
    $document = $null
    try {
        $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
    } catch {
        throw ('inventory.json is not valid JSON: {0}' -f $_.Exception.Message)
    }
    if ($document -isnot [System.Management.Automation.PSCustomObject]) { throw 'The top level of inventory.json must be a JSON object.' }
    if ($null -eq $document.PSObject.Properties['Devices']) { throw "inventory.json has no 'Devices' list." }
    $problems = [System.Collections.Generic.List[string]]::new()
    $seen = @{}
    foreach ($device in @(Get-List -Object $document -Name 'Devices')) {
        if ($device -isnot [System.Management.Automation.PSCustomObject]) { $problems.Add('a Devices entry is not an object'); continue }
        $name = [string](Get-Prop -Object $device -Name 'Name')
        if ((Test-SafeName -Name $name).Length -gt 0) { $problems.Add(("device name '{0}' is not valid" -f $name)); continue }
        $key = $name.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { $problems.Add(("device name '{0}' appears twice" -f $name)) } else { $seen[$key] = $true }
    }
    $groupNames = [System.Collections.Generic.List[string]]::new()
    foreach ($group in @(Get-List -Object $document -Name 'Groups')) {
        if ($group -isnot [System.Management.Automation.PSCustomObject]) { $problems.Add('a Groups entry is not an object'); continue }
        $groupName = [string](Get-Prop -Object $group -Name 'Name')
        if ((Test-SafeName -Name $groupName).Length -gt 0) { $problems.Add(("group name '{0}' is not valid" -f $groupName)); continue }
        if ($groupNames -contains $groupName) { $problems.Add(("group name '{0}' appears twice" -f $groupName)) } else { $groupNames.Add($groupName) }
    }
    if ($problems.Count -gt 0) { throw ('inventory.json must be fixed by hand before this script can edit it: ' + ($problems -join '; ') + '.') }
    return [pscustomobject]@{
        Document   = $document
        Hash       = $hashAfter
        Views      = @(Get-DeviceView -Document $document)
        GroupNames = $groupNames.ToArray()
    }
}

function Get-TrustLookupName {
    # Name under which Posh-SSH 4.0 stores the host key: the address, or [address]:port for a non-default port.
    param([Parameter(Mandatory = $true)][string]$Address, [int]$Port = 22)
    if ($Port -eq 22) { return $Address }
    return ('[{0}]:{1}' -f $Address, $Port)
}

function Get-TrustedRecord {
    # Stored trusted-host records for one lookup name. Emits nothing when hosts.json does not exist, so the store folder is never created.
    # Always call it as @(Get-TrustedRecord ...).
    param([Parameter(Mandatory = $true)][string]$LookupName)
    if (-not $script:PoshSshReady) { return }
    if (-not [System.IO.File]::Exists($script:HostsFile)) { return }
    foreach ($record in @(Get-SSHTrustedHost -HostName $LookupName -ErrorAction Stop)) {
        if ($null -eq $record) { continue }
        if ([string]$record.HostName -ieq $LookupName) { $record }
    }
}

function Get-TrustStatus {
    # 'yes' or 'no' for a stored host key; '-' for a placeholder address; 'n/a' without Posh-SSH; '?' for a port other than 22 or when
    # the store cannot be read.
    param([Parameter(Mandatory = $true)]$View)
    if (Test-Placeholder -Value $View.Address) { return '-' }
    if (-not $script:PoshSshReady) { return 'n/a' }
    if ($View.Port -ne 22) { return '?' }
    try {
        $records = @(Get-TrustedRecord -LookupName (Get-TrustLookupName -Address $View.Address -Port $View.Port))
        if ($records.Count -gt 0) { return 'yes' }
        return 'no'
    } catch {
        return '?'
    }
}

function Show-Inventory {
    param([Parameter(Mandatory = $true)]$State)
    Write-Host ''
    Write-Host ('PSCatTools devices - {0}' -f $script:InventoryPath) -ForegroundColor Cyan
    if ($script:PlanOnly) { Write-Host '-WhatIf: rehearsal. You are asked to confirm as usual, but nothing is written and the tool is not run against a device.' -ForegroundColor Yellow }
    $columnCount = 9
    $rows = [System.Collections.Generic.List[object]]::new()
    $rows.Add(@('#', 'Name', 'Address', 'Platform', 'Port', 'Credential', 'Enabled', 'Groups', 'Host key trusted'))
    foreach ($view in @($State.Views)) {
        $groupText = '-'
        if (@($view.Groups).Count -gt 0) { $groupText = (@($view.Groups) -join ', ') }
        $trustText = Get-TrustStatus -View $view
        $rows.Add(@([string]$view.Index, $view.Name, $view.Address, $view.VendorProfile, [string]$view.Port, $view.CredentialSecretName, [string]$view.Enabled, $groupText, $trustText))
    }
    $widths = [int[]]::new($columnCount)
    foreach ($row in $rows) {
        for ($c = 0; $c -lt $columnCount; $c++) {
            $length = ([string]$row[$c]).Length
            if ($length -gt $widths[$c]) { $widths[$c] = $length }
        }
    }
    foreach ($row in $rows) {
        $cells = [System.Collections.Generic.List[string]]::new()
        for ($c = 0; $c -lt $columnCount; $c++) {
            $cells.Add(([string]$row[$c]).PadRight($widths[$c]))
        }
        $line = ' ' + ($cells -join '  ')
        Write-Host $line.TrimEnd()
    }
    if (@($State.Views).Count -eq 0) { Write-Host ' (no devices yet)' }
    Write-Host ''
    Write-Host ' [A] Add a device'
    Write-Host ' [E] Edit a device'
    Write-Host ' [T] Trust host key + first backup'
    Write-Host ' [L] Store the login for a device in the vault (when it is not there yet)'
    Write-Host ' [R] Remove a device'
    Write-Host ' [B] Back up config files to a zip'
    Write-Host ' [N] Run a backup now (all devices, or one)'
    Write-Host ' [O] Open the last HTML report'
    Write-Host ' [S] Show the last run in plain words'
    Write-Host ' [D] Doctor: check that everything is ready'
    Write-Host ' [P] Change where backups, reports and logs are saved'
    Write-Host ' [C] Check the saved configs: unsaved changes, secrets, weak settings (offline)'
    Write-Host ' [F] Find a text in the saved configs (offline)'
    Write-Host ' [X] Run one show command on the devices'
    Write-Host ' [W] Platforms (device types): list them, look at a file of your own and approve it'
    Write-Host ' [V] Vault: check the saved logins, or erase it and start new when its password is lost'
    Write-Host ' [Q] Quit'
}

#endregion Inventory read and display

#region Tool runs and inventory write

function Invoke-ToolValidateOnly {
    # Runs the tool's offline pre-flight for every activity: no network, no secrets, no files (per the tool).
    # Sets $script:ValidateExit (-1 when the tool is not there, -2 when it could not be started) and $script:ValidateOutput.
    # The tool writes a FATAL message to the error stream, so it appears on the console and is not captured here.
    $script:ValidateExit = -1
    $script:ValidateOutput = @()
    if (-not [System.IO.File]::Exists($script:ToolPath)) { return }
    try {
        $output = & $script:PwshPath -NoProfile -File $script:ToolPath -ActivityName '*' -ConfigPath $script:ConfigDir -ValidateOnly
        $script:ValidateExit = $LASTEXITCODE
        $script:ValidateOutput = @($output | ForEach-Object { [string]$_ })
    } catch {
        $script:ValidateExit = -2
        $script:ValidateOutput = @([string]$_.Exception.Message)
    }
}

function Get-PreflightSummary {
    # The tool's 'Pre-flight: ...' line from the last -ValidateOnly run, or ''.
    $summary = ''
    foreach ($line in @($script:ValidateOutput)) {
        if ($line -like 'Pre-flight:*') { $summary = $line }
    }
    return $summary
}

function Get-ExitMeaning {
    param([int]$Code)
    if ($Code -eq 0) { return 'all succeeded' }
    if ($Code -eq 1) { return 'at least one item failed' }
    if ($Code -eq 2) { return 'something was blocked by the read-only policy' }
    if ($Code -eq 3) { return 'fatal: configuration, prerequisite or nothing to run' }
    return 'unexpected'
}

function Save-Inventory {
    # Backs up inventory.json, writes $State.Document, reads it back and runs the tool's pre-flight.
    # Sets $script:SaveResult: 'Written', 'WrittenRejected' (written and kept, but the tool's pre-flight did not accept it), 'Planned' (-WhatIf, or declined
    # at a -Confirm prompt), 'Restored' or 'Failed'.
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][string]$Summary)
    $script:SaveResult = 'Failed'
    $intended = Get-CanonicalJson -Document $State.Document
    $json = (ConvertTo-Json -InputObject $State.Document -Depth 32).Replace("`r`n", "`n") + "`n"
    $roundTrip = Get-CanonicalJson -Document (ConvertFrom-Json -InputObject $json -DateKind String -ErrorAction Stop)
    if ($roundTrip -cne $intended) { throw 'Internal check failed: the new inventory does not survive a JSON round trip. Nothing was written.' }
    $liveHash = (Get-FileHash -LiteralPath $script:InventoryPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($liveHash -ne $State.Hash) { throw 'inventory.json changed on disk after it was read. Nothing was written: repeat the action.' }
    if (-not $script:Cmdlet.ShouldProcess($script:InventoryPath, $Summary)) {
        $script:SaveResult = 'Planned'
        Write-Host '  Plan only: inventory.json was not changed.' -ForegroundColor Yellow
        return
    }
    $stamp = [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $backupPath = '{0}.pre-manage-{1}' -f $script:InventoryPath, $stamp
    [System.IO.File]::Copy($script:InventoryPath, $backupPath, $false)
    $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($backupHash -ne $State.Hash) { throw ('The backup copy {0} does not match the original. inventory.json was not changed.' -f $backupPath) }
    if ($null -ne [System.IO.FileInfo]::new($script:InventoryPath).LinkTarget) {
        # A link (to a copy kept elsewhere) is written through, so that it stays a link and its target gets the text.
        # Such a write cannot be made in one step: when it fails, the file may be cut off, and the message says where the copy is.
        try { [System.IO.File]::WriteAllText($script:InventoryPath, $json, $script:Utf8NoBom) }
        catch { throw ('inventory.json is a link and was written in place; that write failed ({0}). The file may be incomplete. Restore it from {1}.' -f $_.Exception.Message, $backupPath) }
    } else {
        $suffix = [guid]::NewGuid().ToString('N')
        $tempPath = '{0}.tmp-{1}' -f $script:InventoryPath, $suffix
        try {
            [System.IO.File]::WriteAllText($tempPath, $json, $script:Utf8NoBom)
            [System.IO.File]::Move($tempPath, $script:InventoryPath, $true)
        } catch {
            if ([System.IO.File]::Exists($tempPath)) { [System.IO.File]::Delete($tempPath) }
            throw
        }
    }
    $written = Get-Content -LiteralPath $script:InventoryPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
    $readBack = Get-CanonicalJson -Document (ConvertFrom-Json -InputObject $written -DateKind String -ErrorAction Stop)
    if ($readBack -cne $intended) { throw ('Read-back check FAILED: inventory.json does not hold what was intended. Restore it from {0}.' -f $backupPath) }
    $newHash = (Get-FileHash -LiteralPath $script:InventoryPath -Algorithm SHA256 -ErrorAction Stop).Hash
    $script:SaveResult = 'Written'
    Write-Host ('  Written and read back: {0}' -f $Summary) -ForegroundColor Green
    Write-Host ('  Backup of the previous file: {0}' -f $backupPath)
    Write-Host ('  SHA-256 before: {0}' -f $State.Hash)
    Write-Host ('  SHA-256 after : {0}' -f $newHash)

    Invoke-ToolValidateOnly
    $code = $script:ValidateExit
    if ($code -eq -1) {
        Write-Host '  Tool pre-flight skipped: Invoke-PSCatToolsReadOnly.ps1 is not in this script''s folder.' -ForegroundColor Yellow
        return
    }
    if ($code -eq -2) {
        Write-Host ('  The file was written, but the tool pre-flight could not be started: {0}' -f (@($script:ValidateOutput) -join ' ')) -ForegroundColor Yellow
        Write-Host '  Run the tool with -ActivityName * -ValidateOnly by hand before the next real run.' -ForegroundColor Yellow
        return
    }
    if ($code -eq 0) {
        Write-Host ('  Tool pre-flight (-ValidateOnly): exit 0. {0}' -f (Get-PreflightSummary)) -ForegroundColor Green
        $script:BaselineExit = 0
        return
    }
    if ($code -eq 2) {
        Write-Host ('  Tool pre-flight (-ValidateOnly): exit 2. A command in activities.json is blocked by the read-only policy; the inventory itself was accepted. {0}' -f (Get-PreflightSummary)) -ForegroundColor Yellow
        $script:BaselineExit = 2
        return
    }
    Write-Host ('  Tool pre-flight (-ValidateOnly): exit {0}. The tool will not run with this configuration (rejected, or no enabled device is left to run against); its FATAL message is shown above.' -f $code) -ForegroundColor Red
    if ($script:BaselineExit -eq $code) {
        $script:SaveResult = 'WrittenRejected'
        Write-Host '  The pre-flight ended the same way before this change, so the new file was kept.' -ForegroundColor Yellow
        return
    }
    if (Read-YesNo -Prompt '  Restore the previous inventory.json from the backup (Enter keeps the new file)' -Default $false) {
        [System.IO.File]::Copy($backupPath, $script:InventoryPath, $true)
        $restoredHash = (Get-FileHash -LiteralPath $script:InventoryPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($restoredHash -ne $State.Hash) { throw ('The restore did not produce the original file. Copy {0} over inventory.json by hand.' -f $backupPath) }
        $script:SaveResult = 'Restored'
        Write-Host '  Restored: inventory.json is the previous file again.' -ForegroundColor Yellow
    } else {
        $script:SaveResult = 'WrittenRejected'
        Write-Host '  Kept the new file. The tool will not run until the problem is fixed.' -ForegroundColor Yellow
    }
}

function Set-GroupMembership {
    # Makes the device a member of exactly the named groups: renames $OldName to $DeviceName in place, removes it from other groups,
    # adds it where it is missing and creates groups that do not exist yet. An empty $GroupNames removes it from every group.
    param(
        [Parameter(Mandatory = $true)]$Document,
        [Parameter(Mandatory = $true)][string]$DeviceName,
        [AllowEmptyString()][string]$OldName = '',
        [string[]]$GroupNames = @()
    )
    if ($null -eq $GroupNames) { $GroupNames = @() }
    $groups = @(Get-List -Object $Document -Name 'Groups')
    $existingNames = [System.Collections.Generic.List[string]]::new()
    foreach ($group in $groups) {
        $groupName = [string](Get-Prop -Object $group -Name 'Name')
        $existingNames.Add($groupName)
        $wanted = ($GroupNames -contains $groupName)
        $members = [System.Collections.Generic.List[string]]::new()
        $present = $false
        foreach ($member in @(Get-List -Object $group -Name 'Devices')) {
            $memberName = [string]$member
            $isDevice = ($memberName -ieq $DeviceName) -or (($OldName.Length -gt 0) -and ($memberName -ieq $OldName))
            if ($isDevice) {
                if ($wanted -and (-not $present)) { $members.Add($DeviceName); $present = $true }
                continue
            }
            $members.Add($memberName)
        }
        if ($wanted -and (-not $present)) { $members.Add($DeviceName) }
        Set-Prop -Object $group -Name 'Devices' -Value ($members.ToArray())
    }
    $newGroups = [System.Collections.Generic.List[object]]::new()
    foreach ($wantedName in $GroupNames) {
        if (-not ($existingNames -contains $wantedName)) {
            $newGroups.Add([pscustomobject][ordered]@{ Name = $wantedName; Devices = @($DeviceName) })
        }
    }
    if ($newGroups.Count -gt 0) {
        Set-Prop -Object $Document -Name 'Groups' -Value (@($groups) + $newGroups.ToArray())
    }
}

function Get-ActivityReference {
    # Names of activities whose Targets.Devices lists exactly this device name (wildcard patterns are not evaluated).
    # Always call it as @(Get-ActivityReference ...).
    param([Parameter(Mandatory = $true)][string]$DeviceName)
    if (-not [System.IO.File]::Exists($script:ActivitiesPath)) { return }
    $document = $null
    try {
        $raw = Get-Content -LiteralPath $script:ActivitiesPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
        $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
    } catch {
        return
    }
    foreach ($activity in @(Get-List -Object $document -Name 'Activities')) {
        $targets = Get-Prop -Object $activity -Name 'Targets'
        foreach ($pattern in @(Get-List -Object $targets -Name 'Devices')) {
            if ([string]$pattern -ieq $DeviceName) { [string](Get-Prop -Object $activity -Name 'Name') }
        }
    }
}

function Test-ActivityExists {
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not [System.IO.File]::Exists($script:ActivitiesPath)) { return $false }
    $document = $null
    try {
        $raw = Get-Content -LiteralPath $script:ActivitiesPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
        $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
    } catch {
        return $false
    }
    foreach ($activity in @(Get-List -Object $document -Name 'Activities')) {
        $activityName = [string](Get-Prop -Object $activity -Name 'Name')
        if ($activityName -ieq $Name) { return $true }
    }
    return $false
}

#endregion Tool runs and inventory write

#region Menu actions

function Get-KnownSecret {
    # Distinct credential secret names already used in the inventory (placeholders left out). Always call it as @(Get-KnownSecret ...).
    param([object[]]$Views = @())
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($view in @($Views)) {
        $secret = [string]$view.CredentialSecretName
        if ([string]::IsNullOrWhiteSpace($secret) -or (Test-Placeholder -Value $secret)) { continue }
        if (-not ($names -contains $secret)) { $names.Add($secret) }
    }
    foreach ($name in $names) { $name }
}

function Get-DefaultGroup {
    # The group with the most enabled members (the first one wins a tie). Always call it as @(Get-DefaultGroup ...).
    param([Parameter(Mandatory = $true)]$State)
    $bestName = ''
    $bestCount = 0
    foreach ($groupName in @($State.GroupNames)) {
        $count = 0
        foreach ($view in @($State.Views)) {
            if ($view.Enabled -and (@($view.Groups) -contains $groupName)) { $count++ }
        }
        if ($count -gt $bestCount) { $bestName = $groupName; $bestCount = $count }
    }
    if ($bestName.Length -gt 0) { $bestName }
}

function Test-KeyMatch {
    # True when a record in $Left has the same key type and fingerprint as a record in $Right.
    param([object[]]$Left = @(), [object[]]$Right = @())
    foreach ($a in @($Left)) {
        foreach ($b in @($Right)) {
            if (($null -eq $a) -or ($null -eq $b)) { continue }
            if (([string]$a.HostKeyName -ieq [string]$b.HostKeyName) -and ([string]$a.Fingerprint -ceq [string]$b.Fingerprint)) { return $true }
        }
    }
    return $false
}

function Invoke-TrustFlow {
    # Shows the host key the device offers and asks for confirmation. A new key is first stored as trusted (New-SSHTrustedHost) and
    # read back; the tool is then run once for this device WITHOUT -TrustNewHostKeys, so it logs in only if the device presents that key.
    # Call it as a plain statement (never assigned or piped) so the tool keeps the console for the vault password prompt.
    # With -KeyOnly the key is stored and nothing else happens: no login, no backup.
    param([Parameter(Mandatory = $true)]$View, [bool]$KeyOnly = $false)
    Write-Host ''
    if ($KeyOnly) { Write-Host ('TRUST HOST KEY - {0} ({1}, port {2})' -f $View.Name, $View.Address, $View.Port) -ForegroundColor Cyan }
    else { Write-Host ('TRUST HOST KEY + FIRST BACKUP - {0} ({1}, port {2})' -f $View.Name, $View.Address, $View.Port) -ForegroundColor Cyan }
    if (-not $script:PoshSshReady) {
        Write-Host ('  Posh-SSH 4.0.0 or later could not be loaded: {0}' -f $script:PoshSshNote) -ForegroundColor Yellow
        return
    }
    if (-not [System.IO.File]::Exists($script:ToolPath)) {
        Write-Host '  Invoke-PSCatToolsReadOnly.ps1 is not in this script''s folder.' -ForegroundColor Yellow
        return
    }
    if (-not $View.Enabled) {
        Write-Host '  This device is disabled and the tool skips disabled devices. Enable it first (E).' -ForegroundColor Yellow
        return
    }
    if ([string]::IsNullOrWhiteSpace($View.Address) -or (Test-Placeholder -Value $View.Address)) {
        Write-Host '  This device has no real address yet. Set the address first (E).' -ForegroundColor Yellow
        return
    }
    if ($View.Port -ne 22) {
        Write-Host '  This action supports SSH port 22 only: how Posh-SSH names a host key for another port has not been verified.' -ForegroundColor Yellow
        Write-Host '  Nothing was changed.'
        return
    }
    if ((-not $KeyOnly) -and (-not (Test-ActivityExists -Name $script:TrustActivity))) {
        Write-Host ("  Activity '{0}' was not found in activities.json (see -OnboardActivity)." -f $script:TrustActivity) -ForegroundColor Yellow
        return
    }
    $lookupName = Get-TrustLookupName -Address $View.Address -Port $View.Port
    $stored = @(Get-TrustedRecord -LookupName $lookupName)
    Write-Host '  Asking the device for its SSH host key (key exchange only: no login, nothing is stored) ...'
    $offered = @()
    try {
        $offered = @(Get-SSHHostKey -ComputerName $View.Address -Port ([int]$View.Port) -ErrorAction Stop | Where-Object { $null -ne $_ })
    } catch {
        Write-Host ('  The device did not return a host key: {0}' -f $_.Exception.Message) -ForegroundColor Red
        Write-Host '  Check that it answers on that port. An old IOS release may offer no algorithm that Posh-SSH 4.0 accepts.'
        return
    }
    if ($offered.Count -eq 0) {
        Write-Host '  The device did not return a host key.' -ForegroundColor Red
        return
    }
    foreach ($key in $offered) { Write-Host ('    offered now : {0}  SHA256:{1}' -f $key.HostKeyName, $key.Fingerprint) }
    foreach ($key in $stored) { Write-Host ('    stored      : {0}  SHA256:{1}' -f $key.HostKeyName, $key.Fingerprint) }
    if ($stored.Count -eq 0) { Write-Host '    stored      : (none)' }

    $storeKey = $true
    if ($stored.Count -gt 0) {
        if (Test-KeyMatch -Left $stored -Right $offered) {
            Write-Host '  This host key is already trusted and matches what the device offers now.' -ForegroundColor Green
            $storeKey = $false
            if ($KeyOnly) { Write-Host '  Nothing to do. No backup was run: [N] runs one.'; return }
        } else {
            Write-Host '  HOST KEY MISMATCH: the stored key is not the key the device offers now.' -ForegroundColor Red
            Write-Host '  Nothing was changed. Find out why before trusting it (replaced hardware, regenerated key, or someone in the path).'
            Write-Host '  This script never replaces a stored key: removing the old record is a separate, deliberate step.'
            return
        }
    }

    $action = ''
    if ($storeKey) {
        Write-Host '  Compare this fingerprint with one obtained over a path you trust (for example the switch console).'
        Write-Host ('  Confirming stores this key as trusted for {0} in {1} (this Windows account only).' -f $lookupName, $script:HostsFile)
        if ($KeyOnly) {
            Write-Host '  Only the key is stored: no login is tried and no backup is run.'
            $typed = Read-Text -Prompt '  Type YES to store this key as trusted'
            if ($typed -cne 'YES') {
                Write-Host '  Not confirmed. Nothing was changed.'
                return
            }
            $action = 'Store the offered SSH host key as trusted in hosts.json'
        } else {
            Write-Host ("  The tool then runs activity '{0}' without -TrustNewHostKeys: it logs in only if the device presents exactly this key." -f $script:TrustActivity)
            Write-Host '  That run reads the device login from the vault and writes backup, report and log files.'
            Write-Host ('  ' + (Get-PlatformText -Vendor ([string]$View.VendorProfile) -Field 'LoginNote'))
            $typed = Read-Text -Prompt '  Type YES to store this key as trusted and run the first backup'
            if ($typed -cne 'YES') {
                Write-Host '  Not confirmed. Nothing was changed.'
                return
            }
            $action = "Store the offered SSH host key as trusted in hosts.json, then run activity '{0}' (reads the vault, logs in to the device, writes backup, report and log files)" -f $script:TrustActivity
        }
    } else {
        $runNow = Read-YesNo -Prompt ("  Run activity '{0}' for this device now" -f $script:TrustActivity) -Default $false
        if (-not $runNow) { return }
        $action = "Run activity '{0}' (reads the vault, logs in to the device, writes backup, report and log files)" -f $script:TrustActivity
    }
    $target = '{0} ({1})' -f $View.Name, $lookupName
    if (-not $script:Cmdlet.ShouldProcess($target, $action)) {
        Write-Host '  Plan only: no key was stored and the tool was not run.' -ForegroundColor Yellow
        return
    }

    if ($storeKey) {
        $storeError = ''
        try {
            foreach ($key in $offered) {
                $null = New-SSHTrustedHost -HostName $lookupName -Fingerprint ([string]$key.Fingerprint) -HostKeyName ([string]$key.HostKeyName) -ErrorAction Stop
            }
        } catch {
            $storeError = [string]$_.Exception.Message
        }
        $check = @(Get-TrustedRecord -LookupName $lookupName)
        $storedOk = Test-KeyMatch -Left $check -Right $offered
        if (($storeError.Length -gt 0) -or (-not $storedOk)) {
            if ($storeError.Length -gt 0) { Write-Host ('  The key could not be stored: {0}' -f $storeError) -ForegroundColor Red }
            if (-not $storedOk) { Write-Host '  RESULT: FAIL - the key shown above is not in hosts.json as trusted.' -ForegroundColor Red }
            Write-Host '  The tool was not run. Records now stored for this device:'
            foreach ($key in $check) { Write-Host ('    stored now  : {0}  SHA256:{1}' -f $key.HostKeyName, $key.Fingerprint) }
            if ($check.Count -eq 0) { Write-Host '    stored now  : (none)' }
            return
        }
        Write-Host ('  Stored and read back: this key is now trusted for {0}.' -f $lookupName) -ForegroundColor Green
    }
    if ($KeyOnly) {
        Write-Host '  No backup was run. [N] runs a backup; [T] checks the key again and runs the first backup of one device.'
        return
    }

    Write-Host '  Running the tool. It asks for the vault password if the vault is locked.'
    $script:ToolExit = -1
    try {
        & $script:PwshPath -NoProfile -File $script:ToolPath -ActivityName $script:TrustActivity -DeviceFilter $View.Name -ConfigPath $script:ConfigDir
        $script:ToolExit = $LASTEXITCODE
    } catch {
        Write-Host ('  The tool could not be started: {0}' -f $_.Exception.Message) -ForegroundColor Red
        Write-Host '  The host key stays trusted. No backup was taken.'
        return
    }

    Write-Host ''
    Write-Host ('  Tool exit code: {0} ({1})' -f $script:ToolExit, (Get-ExitMeaning -Code $script:ToolExit))
    $after = @(Get-TrustedRecord -LookupName $lookupName)
    $stillTrusted = Test-KeyMatch -Left $after -Right $offered
    if (-not $stillTrusted) {
        Write-Host '  RESULT: FAIL - the key stored for this device is no longer the one shown above:' -ForegroundColor Red
        foreach ($key in $after) { Write-Host ('    stored now  : {0}  SHA256:{1}' -f $key.HostKeyName, $key.Fingerprint) }
        if ($after.Count -eq 0) { Write-Host '    stored now  : (none)' }
    } elseif ($script:ToolExit -eq 0) {
        Write-Host '  RESULT: PASS - the tool logged in to a device that presented the trusted key, and the run succeeded.' -ForegroundColor Green
    } else {
        Write-Host '  RESULT: the key is trusted, but the run did not succeed. See the tool output above and the newest log under LogRoot.' -ForegroundColor Yellow
        Write-Host '  A host-key or key-exchange failure there means the device did not present the trusted key: find out why before retrying.'
        if ($script:ToolExit -eq 3) {
            Write-Host ("  Exit 3 with 'Nothing to do' means that activity '{0}' does not target this device." -f $script:TrustActivity)
            Write-Host ("  Exit 3 with 'No credential could be read' means the vault has no login named '{0}' (or the vault stayed locked). Choose [L] and this device to store the login." -f $View.CredentialSecretName)
        }
    }
}

function Get-SettingsPathValue {
    # One value of settings.json Paths ('LogRoot', 'OutputRoot'); '' when missing, a placeholder or not a full path.
    param([Parameter(Mandatory = $true)][string]$Name)
    $settingsPath = [System.IO.Path]::Combine($script:ConfigDir, 'settings.json')
    if (-not [System.IO.File]::Exists($settingsPath)) { return '' }
    try {
        $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
        $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
    } catch { return '' }
    $value = [string](Get-Prop -Object (Get-Prop -Object $document -Name 'Paths') -Name $Name)
    if ([string]::IsNullOrWhiteSpace($value) -or (Test-Placeholder -Value $value)) { return '' }
    $value = Expand-PSCatToolsPath -Value $value   # %LOCALAPPDATA% and the like, as the tool does
    if (Test-PSCatToolsUnsetVariable -Value $value) { return '' }
    if (-not [System.IO.Path]::IsPathFullyQualified($value)) { return '' }
    return $value
}

function Read-SettingsFile {
    # settings.json as text, decoded strictly: bytes that are not valid UTF-8 throw instead of being replaced, so a file saved in
    # another encoding is never rewritten with damaged characters. HasBom records a UTF-8 byte order mark so it can be kept.
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = (($bytes.Length -ge 3) -and ($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF))
    $offset = 0
    if ($hasBom) { $offset = 3 }
    $strict = [System.Text.UTF8Encoding]::new($false, $true)
    return [pscustomobject]@{ Text = $strict.GetString($bytes, $offset, $bytes.Length - $offset); HasBom = $hasBom }
}

function ConvertTo-SettingsByte {
    # The bytes to write for settings.json text: UTF-8, with the byte order mark only when the file had one.
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text, [Parameter(Mandatory = $true)][bool]$HasBom)
    $body = $script:Utf8NoBom.GetBytes($Text)
    if (-not $HasBom) { return , $body }
    $all = [byte[]]::new($body.Length + 3)
    $all[0] = 0xEF; $all[1] = 0xBB; $all[2] = 0xBF
    [System.Array]::Copy($body, 0, $all, 3, $body.Length)
    return , $all
}

function Test-DataFolderName {
    # '' when the (already expanded, fully qualified) folder can hold the data; otherwise the reason in plain words.
    param([Parameter(Mandatory = $true)][string]$Folder)
    $root = [string][System.IO.Path]::GetPathRoot($Folder)
    $rest = $Folder.Substring($root.Length)
    if ($rest.Trim([char[]]@('\', '/')).Length -eq 0) { return 'choose a folder, not the top of a drive or share' }
    foreach ($part in ($rest -split '[\\/]')) {
        if ($part.Length -eq 0) { continue }
        if ($part.Contains(':')) { return 'a colon is only allowed after the drive letter' }
        if ($part.EndsWith(' ') -or $part.EndsWith('.')) { return ('the folder name "{0}" ends with a space or a dot' -f $part) }
        if ($part -match '^(?i:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\..*)?\z') { return ('"{0}" is a reserved Windows device name' -f $part) }
    }
    # Compared with one kind of separator on both sides, so D:/Tool/data is recognised as inside D:\Tool.
    $folderPlain = $Folder.Replace('/', '\').TrimEnd('\')
    foreach ($own in @($script:ConfigDir, $PSScriptRoot)) {
        if ([string]::IsNullOrEmpty($own)) { continue }
        $ownPlain = $own.Replace('/', '\').TrimEnd('\')
        # A tool that sits at the very top of a drive would rule out the whole drive: no check then.
        if ($ownPlain.Length -le 2) { continue }
        if (($folderPlain -ieq $ownPlain) -or $folderPlain.StartsWith($ownPlain + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            return 'that is inside the tool''s own folder; saved configurations hold passwords and must not sit with the scripts'
        }
    }
    return ''
}

function Get-DataFolderState {
    # The three Paths values of settings.json as written there and as they resolve for this Windows account. Reads only.
    # Ok is $false, with the reason in Problem, when settings.json cannot be read or does not hold the three entries.
    $settingsPath = [System.IO.Path]::Combine($script:ConfigDir, 'settings.json')
    $problem = ''
    $raw = ''
    $hasBom = $false
    $stored = [ordered]@{}
    $resolved = [ordered]@{}
    if (-not [System.IO.File]::Exists($settingsPath)) {
        $problem = 'settings.json was not found.'
    } else {
        try {
            $file = Read-SettingsFile -Path $settingsPath
            $raw = [string]$file.Text
            $hasBom = [bool]$file.HasBom
            $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
            $paths = Get-Prop -Object $document -Name 'Paths'
            foreach ($name in @('BackupRoot', 'OutputRoot', 'LogRoot')) {
                $value = Get-Prop -Object $paths -Name $name
                if ($value -isnot [string]) {
                    $problem = ('settings.json has no Paths.{0} entry. Add the three Paths entries by hand first (user guide, section 9).' -f $name)
                    break
                }
                $stored[$name] = [string]$value
                $resolved[$name] = (Expand-PSCatToolsPath -Value ([string]$value))
            }
        } catch {
            $problem = ('settings.json could not be read as UTF-8 JSON, so this menu will not rewrite it. Change the Paths entries by hand. ({0})' -f $_.Exception.Message)
        }
    }
    return [pscustomobject]@{ Ok = ($problem.Length -eq 0); Problem = $problem; SettingsPath = $settingsPath; Raw = $raw; HasBom = $hasBom; Stored = $stored; Resolved = $resolved }
}

function Read-DataFolder {
    # Asks for one folder. Returns it as it will be written to settings.json (a %NAME% in it is kept), or '' when cancelled.
    # This script does not create the folder: the tool creates it at the first backup.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  Folder (full path such as D:\CiscoBackups, Enter = cancel)'
        if ($value.Length -eq 0) { return '' }
        $value = $value.Trim([char]34).Trim()
        while (($value.Length -gt 3) -and ($value.EndsWith('\') -or $value.EndsWith('/'))) { $value = $value.Substring(0, $value.Length - 1) }
        $resolved = (Expand-PSCatToolsPath -Value $value)
        $problem = ''
        if ($value.Length -eq 0) {
            $problem = 'a folder is required'
        } elseif (Test-Placeholder -Value $value) {
            $problem = 'that is a placeholder, not a folder'
        } elseif (Test-PSCatToolsUnsetVariable -Value $resolved) {
            $problem = 'it names a %VARIABLE% that is not set for this account'
        } elseif ($resolved -match '[<>"|?*]') {
            $problem = 'it contains a character that is not allowed in a folder name'
        } elseif (-not [System.IO.Path]::IsPathFullyQualified($resolved)) {
            $problem = 'give a full path, for example D:\CiscoBackups'
        } elseif ([System.IO.File]::Exists($resolved)) {
            $problem = 'that is a file, not a folder'
        } else {
            $problem = Test-DataFolderName -Folder $resolved
        }
        if ($problem.Length -gt 0) {
            Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow
            if ($script:InputEnded) { return '' }
            continue
        }
        if (-not [System.IO.Directory]::Exists($resolved)) {
            Write-Host ('  {0} does not exist yet. The tool creates it at the first backup.' -f $resolved) -ForegroundColor Yellow
            if (-not (Read-YesNo -Prompt '  Use it anyway' -Default $false)) {
                if ($script:InputEnded) { return '' }
                continue
            }
        }
        return $value
    }
    Write-Host '  Three tries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Save-DataFolder {
    # Rewrites ONLY the three Paths values in settings.json: every other character of the file stays as it is.
    # Same safety steps as Save-Inventory: the file must not have changed since it was read, a dated copy is made and checked, the
    # new file is written (temporary file, then replace), read back and compared, then the tool's offline pre-flight runs.
    # Sets $script:SaveResult: 'Written', 'WrittenRejected', 'Planned', 'Restored' or 'Failed'.
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$NewValue,
        [Parameter(Mandatory = $true)][string]$Summary
    )
    $script:SaveResult = 'Failed'
    $settingsPath = [string]$State.SettingsPath
    $text = [string]$State.Raw
    $edits = [System.Collections.Generic.List[object]]::new()
    foreach ($name in @('BackupRoot', 'OutputRoot', 'LogRoot')) {
        $found = [regex]::Matches($text, ('("' + $name + '"\s*:\s*)"((?:[^"\\]|\\.)*)"'))
        if ($found.Count -ne 1) { throw ('settings.json holds {0} "{1}" entries where exactly one is expected. Nothing was written: change the Paths entries by hand.' -f $found.Count, $name) }
        $writtenNow = [string](ConvertFrom-Json -InputObject ('"' + $found[0].Groups[2].Value + '"') -ErrorAction Stop)
        if ($writtenNow -cne [string]$State.Stored[$name]) { throw ('The "{0}" entry found in settings.json is not the one under Paths. Nothing was written: change the Paths entries by hand.' -f $name) }
        $edits.Add([pscustomobject]@{ Index = $found[0].Index; Length = $found[0].Length; Text = ($found[0].Groups[1].Value + (ConvertTo-Json -InputObject ([string]$NewValue[$name]) -Compress)) })
    }
    $newText = $text
    foreach ($edit in @($edits | Sort-Object -Property Index -Descending)) {
        $newText = $newText.Substring(0, $edit.Index) + $edit.Text + $newText.Substring($edit.Index + $edit.Length)
    }
    # The new text must hold exactly the three new values, and nothing else may differ.
    $before = ConvertFrom-Json -InputObject $text -DateKind String -ErrorAction Stop
    $after = ConvertFrom-Json -InputObject $newText -DateKind String -ErrorAction Stop
    $afterPaths = Get-Prop -Object $after -Name 'Paths'
    foreach ($name in @('BackupRoot', 'OutputRoot', 'LogRoot')) {
        if ([string](Get-Prop -Object $afterPaths -Name $name) -cne [string]$NewValue[$name]) { throw ('Internal check failed: Paths.{0} would not hold the new value. Nothing was written.' -f $name) }
    }
    $before.Paths = $null
    $after.Paths = $null
    if ((Get-CanonicalJson -Document $before) -cne (Get-CanonicalJson -Document $after)) { throw 'Internal check failed: something other than the three Paths values would change. Nothing was written.' }

    $live = Read-SettingsFile -Path $settingsPath
    if (([string]$live.Text -cne $text) -or ([bool]$live.HasBom -ne [bool]$State.HasBom)) { throw 'settings.json changed on disk after it was read. Nothing was written: repeat the action.' }
    $newBytes = ConvertTo-SettingsByte -Text $newText -HasBom ([bool]$State.HasBom)
    if (-not $script:Cmdlet.ShouldProcess($settingsPath, $Summary)) {
        $script:SaveResult = 'Planned'
        Write-Host '  Plan only: settings.json was not changed.' -ForegroundColor Yellow
        return
    }
    $hashBefore = (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256 -ErrorAction Stop).Hash
    $stamp = [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $backupPath = '{0}.pre-manage-{1}' -f $settingsPath, $stamp
    [System.IO.File]::Copy($settingsPath, $backupPath, $false)
    $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($backupHash -ne $hashBefore) { throw ('The backup copy {0} does not match the original. settings.json was not changed.' -f $backupPath) }
    if ($null -ne [System.IO.FileInfo]::new($settingsPath).LinkTarget) {
        # A link (to a copy kept elsewhere) is written through, so that it stays a link and its target gets the text.
        # Such a write cannot be made in one step: when it fails, the file may be cut off, and the message says where the copy is.
        try { [System.IO.File]::WriteAllBytes($settingsPath, $newBytes) }
        catch { throw ('settings.json is a link and was written in place; that write failed ({0}). The file may be incomplete. Restore it from {1}.' -f $_.Exception.Message, $backupPath) }
    } else {
        $tempPath = '{0}.tmp-{1}' -f $settingsPath, [guid]::NewGuid().ToString('N')
        try {
            [System.IO.File]::WriteAllBytes($tempPath, $newBytes)
            [System.IO.File]::Move($tempPath, $settingsPath, $true)
        } catch {
            if ([System.IO.File]::Exists($tempPath)) { [System.IO.File]::Delete($tempPath) }
            throw
        }
    }
    $written = Read-SettingsFile -Path $settingsPath
    if (([string]$written.Text -cne $newText) -or ([bool]$written.HasBom -ne [bool]$State.HasBom)) { throw ('Read-back check FAILED: settings.json does not hold what was intended. Restore it from {0}.' -f $backupPath) }
    $script:SaveResult = 'Written'
    Write-Host ('  Written and read back: {0}' -f $Summary) -ForegroundColor Green
    Write-Host ('  Backup of the previous file: {0}' -f $backupPath)
    Write-Host ('  SHA-256 before: {0}' -f $hashBefore)
    Write-Host ('  SHA-256 after : {0}' -f (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256 -ErrorAction Stop).Hash)

    Invoke-ToolValidateOnly
    $code = $script:ValidateExit
    if ($code -eq -1) {
        Write-Host '  Tool pre-flight skipped: Invoke-PSCatToolsReadOnly.ps1 is not in this script''s folder.' -ForegroundColor Yellow
        return
    }
    if ($code -eq -2) {
        Write-Host ('  The file was written, but the tool pre-flight could not be started: {0}' -f (@($script:ValidateOutput) -join ' ')) -ForegroundColor Yellow
        Write-Host '  Run the tool with -ActivityName * -ValidateOnly by hand before the next real run.' -ForegroundColor Yellow
        return
    }
    if (($code -eq 0) -or ($code -eq 2)) {
        Write-Host ('  Tool pre-flight (-ValidateOnly): exit {0}. The tool accepts the new folders. {1}' -f $code, (Get-PreflightSummary)) -ForegroundColor Green
        $script:BaselineExit = $code
        return
    }
    Write-Host ('  Tool pre-flight (-ValidateOnly): exit {0}. The tool will not run with this configuration; its FATAL message is shown above.' -f $code) -ForegroundColor Red
    if ($script:BaselineExit -eq $code) {
        $script:SaveResult = 'WrittenRejected'
        Write-Host '  The pre-flight ended the same way before this change, so the new file was kept.' -ForegroundColor Yellow
        return
    }
    if (Read-YesNo -Prompt '  Restore the previous settings.json from the backup (Enter keeps the new file)' -Default $false) {
        [System.IO.File]::Copy($backupPath, $settingsPath, $true)
        $restoredHash = (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($restoredHash -ne $hashBefore) { throw ('The restore did not produce the original file. Copy {0} over settings.json by hand.' -f $backupPath) }
        $script:SaveResult = 'Restored'
        Write-Host '  Restored: settings.json is the previous file again.' -ForegroundColor Yellow
    } else {
        $script:SaveResult = 'WrittenRejected'
        Write-Host '  Kept the new file. The tool will not run until the problem is fixed.' -ForegroundColor Yellow
    }
}

function Invoke-ChangeDataFolder {
    # [P] Shows where backups, reports and logs are saved and lets the user switch between each person's own folder
    # (%LOCALAPPDATA%\PSCatTools, the default) and one folder of their choice. Nothing is created, moved or deleted.
    $state = Get-DataFolderState
    Write-Host ''
    Write-Host 'DATA FOLDER (where backups, reports and logs are saved)' -ForegroundColor Cyan
    if (-not $state.Ok) {
        Write-Host ('  {0}' -f $state.Problem) -ForegroundColor Yellow
        return
    }
    $names = @('BackupRoot', 'OutputRoot', 'LogRoot')
    $labels = @{ BackupRoot = 'Backups:'; OutputRoot = 'Reports:'; LogRoot = 'Logs:' }
    foreach ($name in $names) {
        Write-Host ('  {0,-9}{1}' -f $labels[$name], [string]$state.Resolved[$name])
        if ([string]$state.Stored[$name] -cne [string]$state.Resolved[$name]) { Write-Host ('           written in settings.json as {0}' -f [string]$state.Stored[$name]) }
    }
    $separator = [string][System.IO.Path]::DirectorySeparatorChar
    $defaultBase = '%LOCALAPPDATA%' + $separator + 'PSCatTools'
    $defaultResolved = (Expand-PSCatToolsPath -Value $defaultBase)
    Write-Host ''
    Write-Host ('  1) Each person''s own folder: {0}' -f $defaultBase)
    if (Test-PSCatToolsUnsetVariable -Value $defaultResolved) {
        Write-Host '       (not available: LOCALAPPDATA is not set for this account)'
    } else {
        Write-Host ('       For you that is {0}. Someone else who signs in gets their own.' -f $defaultResolved)
    }
    Write-Host '  2) One folder that you choose, the same for everyone who uses this copy of the tool'
    $choice = Read-Text -Prompt '  Number (Enter = change nothing)'
    if ($choice.Length -eq 0) { return }
    $base = ''
    if ($choice -eq '1') {
        if (Test-PSCatToolsUnsetVariable -Value $defaultResolved) {
            Write-Host '  Not possible: LOCALAPPDATA is not set for this account. Nothing was changed.' -ForegroundColor Yellow
            return
        }
        $base = $defaultBase
    } elseif ($choice -eq '2') {
        $base = Read-DataFolder
        if ($base.Length -eq 0) {
            Write-Host '  Nothing was changed.'
            return
        }
    } else {
        Write-Host '  Unknown choice. Nothing was changed.' -ForegroundColor Yellow
        return
    }
    $newValue = [ordered]@{ BackupRoot = [System.IO.Path]::Combine($base, 'Backups'); OutputRoot = [System.IO.Path]::Combine($base, 'Output'); LogRoot = [System.IO.Path]::Combine($base, 'Logs') }
    $sameText = $true
    $sameFolders = $true
    foreach ($name in $names) {
        if ([string]$newValue[$name] -cne [string]$state.Stored[$name]) { $sameText = $false }
        if ((Expand-PSCatToolsPath -Value ([string]$newValue[$name])) -ine [string]$state.Resolved[$name]) { $sameFolders = $false }
    }
    if ($sameText) {
        Write-Host '  Nothing to change: settings.json already says that.' -ForegroundColor Green
        return
    }
    Write-Host ''
    Write-Host '  settings.json will say:'
    foreach ($name in $names) {
        Write-Host ('    {0,-12}{1}' -f ($name + ':'), [string]$newValue[$name])
        $resolvedNew = (Expand-PSCatToolsPath -Value ([string]$newValue[$name]))
        if ($resolvedNew -cne [string]$newValue[$name]) { Write-Host ('                for you: {0}' -f $resolvedNew) }
    }
    if ($sameFolders) {
        Write-Host '  For your account these are the same folders as now. Only the way settings.json names them changes.' -ForegroundColor Green
    } else {
        Write-Host '  Nothing is moved or deleted: the backups taken so far stay where they are now.' -ForegroundColor Yellow
        Write-Host '  To keep their history, copy the Backups, Output and Logs folders from the old place into the new one BEFORE the next backup.'
        Write-Host '  Otherwise every switch starts again with a first backup in the new place.'
        Write-Host '  Backups hold switch passwords: choose a folder that only you and administrators can read, then run [D].'
    }
    if (-not (Read-YesNo -Prompt '  Change settings.json now' -Default $false)) {
        Write-Host '  Nothing was changed.'
        return
    }
    Save-DataFolder -State $state -NewValue $newValue -Summary ('data folder set to {0}' -f $base)
}

function Get-UntrustedTarget {
    # Pure. The names (with address) of the switches a backup would contact that have no trusted host key yet: switched on,
    # not a placeholder, trust status 'no'. $DeviceName empty = every switch. $Status maps a view to its trust status.
    param([AllowNull()][object[]]$View, [AllowEmptyString()][string]$DeviceName = '', [Parameter(Mandatory = $true)][scriptblock]$Status)
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($v in @($View)) {
        if ($null -eq $v) { continue }
        if (-not $v.Enabled) { continue }
        if (($DeviceName.Length -gt 0) -and ([string]$v.Name -ne $DeviceName)) { continue }
        if ((& $Status $v) -ceq 'no') { $found.Add(('{0} ({1})' -f $v.Name, $v.Address)) }
    }
    return $found.ToArray()
}

function Format-RunTime {
    # Pure. A finish time as the tool writes it (ISO 8601, UTC) becomes 'yyyy-MM-dd HH:mm:ss local time (HH:mm:ss UTC)'.
    # Text that is not such a time is returned as it is.
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '(time not recorded)' }
    $parsed = [datetime]::MinValue
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    if (-not [datetime]::TryParse($Text, $culture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) { return $Text }
    $utc = $parsed.ToUniversalTime()
    return ('{0} local time ({1} UTC)' -f $utc.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', $culture), $utc.ToString('HH:mm:ss', $culture))
}

function Invoke-RunBackupNow {
    # Runs the tool's Backup.Running activity for all devices or one. The tool reads the vault, logs in and writes backups, reports and logs.
    param([AllowNull()]$State = $null)
    Write-Host ''
    Write-Host 'RUN A BACKUP NOW' -ForegroundColor Cyan
    if (-not [System.IO.File]::Exists($script:ToolPath)) { Write-Host '  Invoke-PSCatToolsReadOnly.ps1 is not in this folder.' -ForegroundColor Yellow; return }
    $deviceName = Read-Text -Prompt '  Device number or name to back up (Enter = every enabled device)'
    if ($script:InputEnded) { return }
    $target = 'every enabled device'
    $toolArguments = @('-NoProfile', '-File', $script:ToolPath, '-ActivityName', 'Backup.Running', '-ConfigPath', $script:ConfigDir)
    if ($deviceName.Length -gt 0) {
        $problem = Test-SafeName -Name $deviceName
        if ($problem.Length -gt 0) { Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow; return }
        if ($null -ne $State) {
            $known = Resolve-DeviceInput -Views @($State.Views) -Text $deviceName
            if ($known.Length -eq 0) { Write-Host ("  No device on the list has the number or the name '{0}'." -f $deviceName) -ForegroundColor Yellow; return }
            $deviceName = $known
        }
        $target = $deviceName
        $toolArguments += @('-DeviceFilter', $deviceName)
    }
    if ($null -ne $State) {
        $untrusted = @(Get-UntrustedTarget -View @($State.Views) -DeviceName $deviceName -Status { param($v) Get-TrustStatus -View $v })
        if ($untrusted.Count -gt 0) {
            Write-Host ('  Note: no trusted host key yet for: {0}.' -f ($untrusted -join ', ')) -ForegroundColor Yellow
            Write-Host '  The tool does not log in to a switch whose key is not trusted, so this backup will fail for it (HostKey).' -ForegroundColor Yellow
            Write-Host '  To fix that first: answer n here, then press [T] and choose the switch.' -ForegroundColor Yellow
        }
    }
    $go = Read-YesNo -Prompt ('  Back up {0} now (reads the vault, logs in, writes backups)' -f $target) -Default $false
    if (-not $go) { Write-Host '  Cancelled.'; return }
    if (-not $script:Cmdlet.ShouldProcess($target, "Run activity 'Backup.Running' (reads the vault, logs in to the device(s), writes backup, report and log files)")) {
        Write-Host '  Plan only: the tool was not run.' -ForegroundColor Yellow
        return
    }
    Write-Host '  Running the tool. It asks for the vault password if the vault is locked.'
    $script:ToolExit = -1
    try {
        & $script:PwshPath @toolArguments
        $script:ToolExit = $LASTEXITCODE
    } catch {
        Write-Host ('  The tool could not be started: {0}' -f $_.Exception.Message) -ForegroundColor Red
        return
    }
    Write-Host ''
    Write-Host ('  Tool exit code: {0} ({1}). Choose [S] for the last run in plain words or [O] to open the report.' -f $script:ToolExit, (Get-ExitMeaning -Code $script:ToolExit))
}

function Get-RunLiveness {
    # For a status.json that says 'Running': is the process that wrote it still there? Reads the process list; changes nothing.
    # Returns Alive = $true / $false, or $null when it cannot be told (older status file, or the run was started on another PC).
    param([Parameter(Mandatory = $true)]$Status)
    $runPid = 0
    [void][int]::TryParse([string](Get-Prop -Object $Status -Name 'Pid'), [ref]$runPid)
    $runHost = [string](Get-Prop -Object $Status -Name 'Host')
    $done = [string](Get-Prop -Object $Status -Name 'DevicesDone')
    $total = [string](Get-Prop -Object $Status -Name 'DevicesTotal')
    $alive = $null
    if (($runPid -gt 0) -and ($runHost -ieq [System.Environment]::MachineName)) {
        $process = Get-Process -Id $runPid -ErrorAction SilentlyContinue
        # A process id can be handed out again after the run ended: only a PowerShell process counts.
        $alive = (($null -ne $process) -and ([string]$process.ProcessName -like 'pwsh*'))
    }
    $secondsAgo = -1
    $updated = [datetime]::MinValue
    if ([datetime]::TryParse([string](Get-Prop -Object $Status -Name 'UpdatedUtc'), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$updated)) {
        $secondsAgo = [int][Math]::Max(0, ([datetime]::UtcNow - $updated).TotalSeconds)
    }
    return [pscustomobject]@{ Alive = $alive; Pid = $runPid; Host = $runHost; Done = $done; Total = $total; SecondsAgo = $secondsAgo }
}

function Invoke-ConfigAudit {
    # [C] Offline check of the saved configs: backup age, unsaved changes, secrets (values hidden) and weak settings.
    # Runs Get-PSCatToolsConfigAudit.ps1, which only reads files: no switch is contacted and nothing is written.
    Write-Host ''
    Write-Host 'CHECK THE SAVED CONFIGS (offline: no switch is contacted, nothing is changed)' -ForegroundColor Cyan
    $auditScript = [System.IO.Path]::Combine($PSScriptRoot, 'Get-PSCatToolsConfigAudit.ps1')
    if (-not [System.IO.File]::Exists($auditScript)) { Write-Host '  Get-PSCatToolsConfigAudit.ps1 is not in this folder.' -ForegroundColor Yellow; return }
    $answer = (Read-Text -Prompt '  Show: A = everything, U = unsaved changes, S = secrets (values hidden), W = weak settings, G = backup age (Enter = A)').ToUpperInvariant()
    if ($script:InputEnded) { return }
    $show = switch ($answer) { '' { 'All' } 'A' { 'All' } 'U' { 'Unsaved' } 'S' { 'Secrets' } 'W' { 'Security' } 'G' { 'Age' } default { '' } }
    if ($show.Length -eq 0) { Write-Host '  Not one of A, U, S, W, G.' -ForegroundColor Yellow; return }
    & $auditScript -ConfigPath $script:ConfigDir -Show $show
    if ($LASTEXITCODE -ne 0) { Write-Host ('  The check could not run (exit code {0}); the message is above.' -f $LASTEXITCODE) -ForegroundColor Yellow }
}

function Invoke-FindInConfigs {
    # [F] Searches the saved running-configs of every switch for a text. Offline; secrets in the matching lines are hidden.
    Write-Host ''
    Write-Host 'FIND A TEXT IN THE SAVED CONFIGS (offline: no switch is contacted)' -ForegroundColor Cyan
    $auditScript = [System.IO.Path]::Combine($PSScriptRoot, 'Get-PSCatToolsConfigAudit.ps1')
    if (-not [System.IO.File]::Exists($auditScript)) { Write-Host '  Get-PSCatToolsConfigAudit.ps1 is not in this folder.' -ForegroundColor Yellow; return }
    $text = Read-Text -Prompt '  Text to look for (for example: ip helper-address)'
    if ($script:InputEnded) { return }
    if ($text.Length -eq 0) { Write-Host '  Nothing to look for.'; return }
    & $auditScript -ConfigPath $script:ConfigDir -Find $text
    if ($LASTEXITCODE -ne 0) { Write-Host ('  The search could not run (exit code {0}); the message is above.' -f $LASTEXITCODE) -ForegroundColor Yellow }
}

function Invoke-OneOffCommand {
    # [X] Runs one read-only show command on every enabled switch, or on one, through the tool (-Command): the same read-only
    # guard checks it first. The tool reads the vault, logs in and saves and prints the answers. status.json is left alone.
    param([AllowNull()]$State = $null)
    Write-Host ''
    Write-Host 'RUN ONE SHOW COMMAND ON THE DEVICES' -ForegroundColor Cyan
    if (-not [System.IO.File]::Exists($script:ToolPath)) { Write-Host '  Invoke-PSCatToolsReadOnly.ps1 is not in this folder.' -ForegroundColor Yellow; return }
    $command = (Read-Text -Prompt '  Show command (for example: show ip interface brief)').Trim()
    if ($script:InputEnded) { return }
    if ($command.Length -eq 0) { Write-Host '  No command given.'; return }
    if ($command -notmatch '^show\s+\S') { Write-Host '  Only a show command is accepted here. The tool''s read-only guard checks it again.' -ForegroundColor Yellow; return }
    $deviceName = Read-Text -Prompt '  Device number or name (Enter = every enabled device)'
    if ($script:InputEnded) { return }
    $target = 'every enabled device'
    $toolArguments = @('-NoProfile', '-File', $script:ToolPath, '-Command', $command, '-ConfigPath', $script:ConfigDir)
    if ($deviceName.Length -gt 0) {
        $problem = Test-SafeName -Name $deviceName
        if ($problem.Length -gt 0) { Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow; return }
        if ($null -ne $State) {
            $known = Resolve-DeviceInput -Views @($State.Views) -Text $deviceName
            if ($known.Length -eq 0) { Write-Host ("  No device on the list has the number or the name '{0}'." -f $deviceName) -ForegroundColor Yellow; return }
            $deviceName = $known
        }
        $target = $deviceName
        $toolArguments += @('-DeviceFilter', $deviceName)
    }
    Write-Host '  The answers are shown and saved as the switch gives them. A command such as show running-config puts passwords and keys on the screen.'
    $go = Read-YesNo -Prompt ("  Run '{0}' on {1} now (reads the vault, logs in, saves the answers)" -f $command, $target) -Default $false
    if (-not $go) { Write-Host '  Cancelled.'; return }
    if (-not $script:Cmdlet.ShouldProcess($target, "Run the read-only command '$command' (reads the vault, logs in to the device(s), writes output, report and log files)")) {
        Write-Host '  Plan only: the tool was not run.' -ForegroundColor Yellow
        return
    }
    Write-Host '  Running the tool. It asks for the vault password if the vault is locked.'
    $script:ToolExit = -1
    try {
        & $script:PwshPath @toolArguments
        $script:ToolExit = $LASTEXITCODE
    } catch {
        Write-Host ('  The tool could not be started: {0}' -f $_.Exception.Message) -ForegroundColor Red
        return
    }
    Write-Host ''
    Write-Host ('  Tool exit code: {0} ({1}). The answers are also saved per switch under the output folder, in AdHoc.' -f $script:ToolExit, (Get-ExitMeaning -Code $script:ToolExit))
}

function Invoke-OpenLastReport {
    $outputRoot = Get-SettingsPathValue -Name 'OutputRoot'
    if ($outputRoot.Length -eq 0) { Write-Host '  Paths.OutputRoot could not be read from settings.json.' -ForegroundColor Yellow; return }
    $reportFolder = [System.IO.Path]::Combine($outputRoot, 'Reports')
    if (-not [System.IO.Directory]::Exists($reportFolder)) { Write-Host ('  No report folder yet: {0}. Run a backup first.' -f $reportFolder) -ForegroundColor Yellow; return }
    $latest = Get-ChildItem -LiteralPath $reportFolder -Filter '*.html' -File -ErrorAction Stop | Sort-Object -Property LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($null -eq $latest) { Write-Host '  No report has been written yet.' -ForegroundColor Yellow; return }
    Write-Host ('  Opening {0} (written {1:yyyy-MM-dd HH:mm} UTC)' -f $latest.FullName, $latest.LastWriteTimeUtc)
    Invoke-Item -LiteralPath $latest.FullName
}

function Show-LastRun {
    # Plain-words view of <LogRoot>\status.json (written by the tool at the end of every run).
    $logRoot = Get-SettingsPathValue -Name 'LogRoot'
    if ($logRoot.Length -eq 0) { Write-Host '  Paths.LogRoot could not be read from settings.json.' -ForegroundColor Yellow; return }
    $statusPath = [System.IO.Path]::Combine($logRoot, 'status.json')
    if (-not [System.IO.File]::Exists($statusPath)) { Write-Host '  No run has finished yet (status.json not found). Choose [N] to run a backup.' -ForegroundColor Yellow; return }
    $status = Get-Content -LiteralPath $statusPath -Raw -Encoding utf8NoBOM -ErrorAction Stop | ConvertFrom-Json -DateKind String
    if ([string](Get-Prop -Object $status -Name 'State') -eq 'Running') {
        # The tool writes 'Running' just before it contacts the first switch and replaces it when the run ends.
        Write-Host ''
        Write-Host ('LAST RUN: {0} started {1} UTC and has NOT finished.' -f [string](Get-Prop -Object $status -Name 'RunId'), [string](Get-Prop -Object $status -Name 'StartedUtc')) -ForegroundColor Yellow
        Write-Host ('  {0} item(s) were planned.' -f @(Get-List -Object $status -Name 'Planned').Count)
        $live = Get-RunLiveness -Status $status
        if ($live.Alive -eq $true) {
            Write-Host ('  A backup is running right now (process {0} on this PC): {1} of {2} device(s) finished, last progress {3} s ago.' -f $live.Pid, $live.Done, $live.Total, $live.SecondsAgo) -ForegroundColor Green
            Write-Host '  Wait for it to finish, then choose [S] again.'
        } elseif ($live.Alive -eq $false) {
            Write-Host ('  That run is no longer running (process {0} has ended): it was interrupted after {1} of {2} device(s).' -f $live.Pid, $live.Done, $live.Total)
            Write-Host '  Choose [N] to run again. The tool then reports what the interrupted run did not finish.'
        } else {
            if (($live.Host.Length -gt 0) -and ($live.Host -ine [System.Environment]::MachineName)) { Write-Host ('  It was started on another PC ({0}, process {1}), so this PC cannot tell whether it is still running.' -f $live.Host, $live.Pid) }
            Write-Host '  Either a backup is running right now, or that run was interrupted (window closed, PC restarted).'
            Write-Host '  If nothing is running, choose [N] to run again. The tool then reports what the interrupted run did not finish.'
        }
        $waiting = @(Get-List -Object $status -Name 'Failures')
        if ($waiting.Count -gt 0) { Write-Host ('  {0} failure(s) from earlier runs are also still outstanding.' -f $waiting.Count) -ForegroundColor Yellow }
        return
    }
    $summary = $status.Summary
    Write-Host ''
    Write-Host ('LAST RUN: {0} (finished {1}, exit code {2}: {3})' -f $status.RunId, (Format-RunTime -Text ([string]$status.FinishedUtc)), $status.ExitCode, (Get-ExitMeaning -Code ([int]$status.ExitCode))) -ForegroundColor Cyan
    $failures = @($status.Failures)
    if (([string](Get-Prop -Object $status -Name 'State') -eq 'Fatal') -or ([int]$status.ExitCode -ge 3)) {
        # A fatal stop produced no results of its own. Failures listed with it are still outstanding from before.
        Write-Host '  The run stopped with a fatal error:' -ForegroundColor Yellow
        Write-Host ('      {0}' -f [string](Get-Prop -Object $status -Name 'Fatal'))
        if ($failures.Count -eq 0) { return }
        Write-Host ('  {0} failure(s) are still outstanding:' -f $failures.Count) -ForegroundColor Yellow
    }
    else {
        Write-Host ('  {0} item(s): {1} succeeded, {2} changed, {3} first backup(s), {4} failed, {5} blocked.' -f $summary.Total, $summary.Succeeded, $summary.Changed, $summary.FirstBackup, $summary.Failed, $summary.Blocked)
        if ($failures.Count -eq 0) { Write-Host '  Nothing needs attention.' -ForegroundColor Green; return }
        $outstanding = [int](Get-Prop -Object $status -Name 'OutstandingFailures')
        if ($outstanding -gt 0) { Write-Host ('  Includes {0} failure(s) from earlier runs that have not been run again since.' -f $outstanding) -ForegroundColor Yellow }
    }
    foreach ($failure in $failures) {
        $advice = switch ([string]$failure.ErrorCategory) {
            'Network' { 'The switch did not answer. Check that it is powered on and reachable, then run [N] for that switch.' }
            'Timeout' { 'The switch was too slow to answer. Run [N] for that switch again; if it repeats, check the switch load and AAA server.' }
            'HostKey' { 'The switch SSH key is not trusted or has changed. Use [T] only after you have checked the fingerprint on the switch.' }
            'Algorithm' { 'SSH settings do not match. Use [T] if the switch is new; otherwise ask the network engineer.' }
            'Authentication' { 'The login was refused. Check the saved credential and the switch account. Do NOT retry in a loop: the account can lock.' }
            'Secret' { 'The saved password could not be read. Unlock or repair the vault, then run again.' }
            'Incomplete' { 'The switch output looked cut off, so it was not saved and the earlier backup is untouched. Run [N] for that switch again. If it keeps happening, tell the tool owner. If the configuration really became much smaller, ask the tool owner to delete that switch Current file.' }
            'DeviceError' { 'The switch refused a command. Run [N] for that switch again; if it repeats, tell the tool owner (account rights or command authorization on the switch).' }
            'LocalIO' { 'This PC could not write the backup files (disk full or no permission). Fix that first, then run [N] again.' }
            'Pattern' { 'A pattern in settings.json (DiffIgnorePatterns) took too long on one line, so the new configuration was not compared and not stored. The earlier backup is untouched. Tell the tool owner: the pattern has to be made simpler.' }
            'FolderCollision' { 'The backup folder for the hostname this switch reports belongs to another switch on the list. If both switches really have the same hostname, rename one so that each is unique. If this switch replaced the other one, tell the tool owner (the owner.json file in that backup folder has to be removed).' }
            'Interrupted' { 'A run was stopped before this switch finished (window closed, PC restarted or a fatal error). Run [N] for that switch again.' }
            'LoginSkipped' { 'No login was sent to this switch because other switches had already refused the saved login in the same run. Have the saved login checked first, then run [N] again. Do NOT retry in a loop.' }
            'PolicyBlock' { 'A command was refused by the read-only guard. Ask the tool owner before changing activities.json.' }
            default { 'See the report or the log for details, or ask the tool owner.' }
        }
        $carriedNote = ''
        $failureRun = [string](Get-Prop -Object $failure -Name 'RunId')
        if (((Get-Prop -Object $failure -Name 'CarriedOver') -eq $true) -and ($failureRun -ne [string]$status.RunId)) { $carriedNote = ' - from earlier run {0}' -f $failureRun }
        Write-Host ('  - {0} / {1}: {2} ({3}){4}' -f $failure.Device, $failure.Activity, $failure.Status, $failure.ErrorCategory, $carriedNote) -ForegroundColor Yellow
        Write-Host ('      {0}' -f $advice)
    }
}

function Invoke-Doctor {
    # Read-only health check with a fix per line. Nothing is written and nothing connects to a device.
    Write-Host ''
    Write-Host 'DOCTOR (read-only)' -ForegroundColor Cyan
    $rows = [System.Collections.Generic.List[object]]::new()
    $rows.Add([pscustomobject]@{ Check = 'Tool present'; Ok = [System.IO.File]::Exists($script:ToolPath); Fix = 'Put Invoke-PSCatToolsReadOnly.ps1 in the same folder as this script.' })
    $rows.Add([pscustomobject]@{ Check = 'Posh-SSH 4.0+ available'; Ok = [bool]$script:PoshSshReady; Fix = 'Run Setup-PSCatTools.ps1; it installs Posh-SSH 4.0.0.' })
    Invoke-ToolValidateOnly
    $preflightOk = ($script:ValidateExit -eq 0)
    $rows.Add([pscustomobject]@{ Check = 'Configuration valid (offline pre-flight)'; Ok = $preflightOk; Fix = ('Run the tool with -ActivityName * -ValidateOnly by hand to see the message, fix it, then run Doctor again. ' + $(if (@($script:ValidateOutput | Where-Object { ([string]$_) -match 'FATAL|ERROR|validation' }).Count -gt 0) { 'Pre-flight said: ' + ((@($script:ValidateOutput | Where-Object { ([string]$_) -match 'FATAL|ERROR|validation' }) | Select-Object -First 2) -join ' ') } else { 'The reason is in the FATAL message printed above this table.' })) })
    $integrityLines = @($script:ValidateOutput | Where-Object { ([string]$_) -match 'SHA256SUMS' })
    $rows.Add([pscustomobject]@{ Check = 'Script files match SHA256SUMS.txt'; Ok = (($script:ValidateExit -ge 0) -and ($integrityLines.Count -eq 0)); Fix = 'A script was changed after SHA256SUMS.txt was made. If you changed it on purpose, regenerate the sums; if not, restore the files.' })
    $aclScript = [System.IO.Path]::Combine($PSScriptRoot, 'Get-PSCatToolsBackupRootAcl.ps1')
    if ([System.IO.File]::Exists($aclScript)) {
        $null = & $script:PwshPath -NoProfile -File $aclScript -ConfigPath $script:ConfigDir
        $aclExit = $LASTEXITCODE
        $aclFix = if ($aclExit -eq 1) { 'Run Protect-PSCatToolsBackupRoot.ps1 (dry run first).' } elseif ($aclExit -eq 2) { 'Nothing could be checked: none of the three data folders exists yet for this account. Run a backup first ([N]); if the backups run under another account, run Get-PSCatToolsBackupRootAcl.ps1 as that account.' } else { 'The permission check could not run (exit {0}). Run Get-PSCatToolsBackupRootAcl.ps1 by hand to see why.' -f $aclExit }
        $rows.Add([pscustomobject]@{ Check = 'Backup folders restricted to you, SYSTEM and Administrators'; Ok = ($aclExit -eq 0); Fix = $aclFix })
    }
    $logRoot = Get-SettingsPathValue -Name 'LogRoot'
    $statusOk = $false
    $statusFix = 'No run has finished yet: choose [N].'
    if (($logRoot.Length -gt 0) -and [System.IO.File]::Exists([System.IO.Path]::Combine($logRoot, 'status.json'))) {
        $statusFile = [System.IO.FileInfo]::new([System.IO.Path]::Combine($logRoot, 'status.json'))
        $ageDays = ([datetime]::UtcNow - $statusFile.LastWriteTimeUtc).TotalDays
        # A damaged status.json (cut off, or edited by hand) must not end the whole check: it counts as 'cannot be read'.
        $statusDoc = $null
        try { $statusDoc = Get-Content -LiteralPath ([System.IO.Path]::Combine($logRoot, 'status.json')) -Raw -Encoding utf8NoBOM -ErrorAction Stop | ConvertFrom-Json -DateKind String -ErrorAction Stop } catch { $statusDoc = $null }
        # It has to be what the tool writes: an object with a whole number as its exit code. Anything else counts as damaged.
        $exitNumber = 0
        if (($statusDoc -isnot [pscustomobject]) -or (-not [int]::TryParse([string](Get-Prop -Object $statusDoc -Name 'ExitCode'), [ref]$exitNumber))) { $statusDoc = $null }
        $lastExit = if ($null -ne $statusDoc) { $exitNumber } else { 3 }
        $lastState = ''
        if ($null -ne $statusDoc) { $lastState = [string](Get-Prop -Object $statusDoc -Name 'State') }
        $statusOk = (($ageDays -le 2) -and ($lastExit -ge 0) -and ($lastExit -le 2) -and ($lastState -ne 'Running'))
        $statusFix = ('The last run finished {0:N1} day(s) ago with exit code {1}. If backups should run nightly, check the scheduled task; exit code 3 means it stopped with a fatal error (choose [S]).' -f $ageDays, $lastExit)
        if ($null -eq $statusDoc) { $statusFix = 'status.json could not be read (it is cut off or damaged). Choose [N]: a run writes it new.' }
        if ($lastState -eq 'Running') {
            $statusFix = 'The last run has not finished: a backup is running right now, or it was interrupted. If nothing is running, choose [N] to run again (see [S]).'
            $live = Get-RunLiveness -Status $statusDoc
            if ($live.Alive -eq $true) { $statusFix = ('A backup is running right now (process {0}, {1} of {2} device(s) finished). Run Doctor again when it has finished.' -f $live.Pid, $live.Done, $live.Total) }
            elseif ($live.Alive -eq $false) { $statusFix = ('The last run was interrupted (process {0} has ended). Choose [N] to run again (see [S]).' -f $live.Pid) }
        }
    }
    $rows.Add([pscustomobject]@{ Check = 'A run finished in the last 2 days'; Ok = $statusOk; Fix = $statusFix })
    foreach ($row in $rows) {
        if ($row.Ok) { Write-Host ('  [ OK ] {0}' -f $row.Check) -ForegroundColor Green }
        else { Write-Host ('  [FAIL] {0}' -f $row.Check) -ForegroundColor Red; Write-Host ('         Fix: {0}' -f $row.Fix) }
    }
}

function Invoke-DeviceLogin {
    # Menu option L: store the login a device needs, when the vault does not have it yet.
    param([Parameter(Mandatory = $true)]$State)
    $views = @($State.Views)
    if ($views.Count -eq 0) { Write-Host '  There are no devices.'; return }
    $view = Select-Device -Views $views -Purpose 'Store login'
    if ($null -eq $view) { return }
    if ((Test-Placeholder -Value ([string]$view.CredentialSecretName)) -or [string]::IsNullOrWhiteSpace([string]$view.CredentialSecretName) -or [string]::IsNullOrWhiteSpace([string]$view.Address)) { Write-Host '  This device has no credential name or no address yet. Complete it with [E] first.' -ForegroundColor Yellow; return }
    Invoke-StoreDeviceLogin -SecretName ([string]$view.CredentialSecretName) -DeviceName ([string]$view.Name) -Address ([string]$view.Address) -NewName $false
}

function Invoke-TrustDevice {
    param([Parameter(Mandatory = $true)]$State)
    $views = @($State.Views)
    if ($views.Count -eq 0) { Write-Host '  There are no devices.'; return }
    $view = Select-Device -Views $views -Purpose 'Trust host key'
    if ($null -eq $view) { return }
    Invoke-TrustFlow -View $view
}

function Test-NewSecretName {
    # Pure. True when $Name is a login name no device on the list used before: the vault then most likely has no login under it.
    param([AllowEmptyString()][string]$Name, [AllowNull()][string[]]$Known = @())
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z') { return $false }   # a <PLACEHOLDER> or a hand-edited odd name is never offered
    foreach ($knownName in @($Known)) { if ([string]$knownName -ieq $Name) { return $false } }
    return $true
}

function Read-PlatformList {
    # Reads the platform files through the shared module and keeps the result for this session: $script:Platforms (one
    # row per file) and $script:KnownVendors (the names a device can be given). Read-only. Returns '' or what went wrong.
    param([AllowEmptyString()][string]$ToolRoot = $PSScriptRoot, [AllowEmptyString()][string]$ConfigPath = '')
    try {
        $script:Platforms = @(Get-PSCatToolsPlatformSummary -ToolRoot $ToolRoot -ConfigPath $ConfigPath)
        $script:KnownVendors = @($script:Platforms | Where-Object { $_.Usable } | ForEach-Object { [string]$_.Name })
        if ($script:KnownVendors.Count -eq 0) { return "no platform file could be read from the folder 'platforms' in $ToolRoot" }
        return ''
    } catch {
        $script:Platforms = @()
        $script:KnownVendors = @()
        return [string]$_.Exception.Message
    }
}

function Get-PlatformText {
    # One text of a platform, from its file: LoginName (the name suggested for the saved login of a device of this
    # platform), Group (the group suggested for it), LoginNote (what the account must be able to do), DisplayName or Hint.
    # For a platform that has no usable file: the login name of the Cisco platforms, no group, and a general sentence.
    param([AllowEmptyString()][string]$Vendor, [Parameter(Mandatory = $true)][ValidateSet('LoginName', 'Group', 'LoginNote', 'DisplayName', 'Hint')][string]$Field)
    foreach ($row in @($script:Platforms)) {
        if (($null -ne $row) -and $row.Usable -and ([string]$row.Name -ceq $Vendor)) { return [string]$row.$Field }
    }
    if ($Field -ceq 'LoginName') { return 'Cisco-IOS-Cred' }
    if ($Field -ceq 'LoginNote') { return 'The login must be allowed to show the whole configuration of the device.' }
    return ''
}

function Get-JsonObjectExtent {
    # Pure. Finds the root object of a JSON text and, when it has one, the value of one of its keys that is an object.
    # Returns RootEnd (the place of the closing brace of the root object, -1 when the text is not one object), HasMembers
    # (the root object has at least one key), ValueStart and ValueEnd (the braces of the object under -Key; -1 when the key
    # is not there or its value is not an object). Text inside quotes is skipped, so braces in a value are not counted.
    # A text with comments (// or /* */) is not handled: Problem says so, and the caller writes nothing.
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text, [Parameter(Mandatory = $true)][string]$Key)
    $result = [ordered]@{ RootEnd = -1; HasMembers = $false; ValueStart = -1; ValueEnd = -1; Problem = '' }
    $depth = 0
    $index = 0
    $length = $Text.Length
    $lastKey = ''
    $awaitValueOf = ''
    $valueDepth = -1
    while ($index -lt $length) {
        $character = $Text[$index]
        if ($character -eq '"') {
            $start = $index
            $index++
            while (($index -lt $length) -and ($Text[$index] -ne '"')) { if ($Text[$index] -eq '\') { $index++ }; $index++ }
            if ($index -ge $length) { $result['Problem'] = 'a text in quotes is not closed'; return [pscustomobject]$result }
            if ($depth -eq 1) {
                $result['HasMembers'] = $true
                try { $lastKey = [string](ConvertFrom-Json -InputObject $Text.Substring($start, $index - $start + 1) -ErrorAction Stop) } catch { $lastKey = '' }
            }
            $index++
            continue
        }
        if ($character -eq '/') { $result['Problem'] = 'the file holds a comment or a / outside quotes'; return [pscustomobject]$result }
        if ($character -eq ':') { if ($depth -eq 1) { $awaitValueOf = $lastKey }; $index++; continue }
        if (($character -eq '{') -or ($character -eq '[')) {
            if (($character -eq '{') -and ($depth -eq 1) -and ($awaitValueOf -ceq $Key) -and ($result['ValueStart'] -lt 0)) { $result['ValueStart'] = $index; $valueDepth = $depth }
            $awaitValueOf = ''
            $depth++
            $index++
            continue
        }
        if (($character -eq '}') -or ($character -eq ']')) {
            $depth--
            if ($depth -lt 0) { $result['Problem'] = 'a bracket is closed that was never opened'; return [pscustomobject]$result }
            if (($character -eq '}') -and ($depth -eq $valueDepth) -and ($result['ValueStart'] -ge 0) -and ($result['ValueEnd'] -lt 0)) { $result['ValueEnd'] = $index }
            if (($depth -eq 0) -and ($character -eq '}')) {
                $result['RootEnd'] = $index
                if ($Text.Substring($index + 1).Trim().Length -gt 0) { $result['Problem'] = 'there is text after the end of the JSON object'; $result['RootEnd'] = -1 }
                return [pscustomobject]$result
            }
            $index++
            continue
        }
        if (-not [char]::IsWhiteSpace($character)) { if (($depth -eq 1) -and ($character -ne ',')) { $awaitValueOf = '' } }
        $index++
    }
    $result['Problem'] = 'the JSON object is not closed'
    return [pscustomobject]$result
}

function Get-ApprovalText {
    # Pure. The text of settings.json with one platform approved: ApprovedPlatforms.<Name> = { Sha256, ApprovedUtc }. Every
    # other character of the file stays as it is. An entry that is already there for the name is replaced; the other
    # entries of ApprovedPlatforms are kept. Throws, with nothing changed, when the file cannot be edited safely; the
    # message then holds the lines to add by hand.
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Sha256,
        [Parameter(Mandatory = $true)][string]$ApprovedUtc
    )
    if ($Name -cnotmatch $script:SafeNameRegex) { throw "'$Name' is not a platform name." }
    if ($Sha256 -notmatch '^[0-9A-Fa-f]{64}\z') { throw 'The hash of the platform file is not a SHA-256 hash.' }
    $byHand = ('"ApprovedPlatforms": {{ "{0}": {{ "Sha256": "{1}", "ApprovedUtc": "{2}" }} }}' -f $Name, $Sha256.ToUpperInvariant(), $ApprovedUtc)
    $before = ConvertFrom-Json -InputObject $Text -AsHashtable -DateKind String -ErrorAction Stop
    if ($before -isnot [System.Collections.IDictionary]) { throw 'settings.json does not hold a JSON object. Nothing was written.' }
    $sectionKey = ''
    foreach ($key in @($before.Keys)) { if ([string]$key -ieq 'ApprovedPlatforms') { $sectionKey = [string]$key } }
    $entries = [ordered]@{}
    if ($sectionKey.Length -gt 0) {
        if ($before[$sectionKey] -isnot [System.Collections.IDictionary]) { throw "settings.json has an ApprovedPlatforms entry that is not a JSON object. Nothing was written: correct it by hand to $byHand" }
        foreach ($key in @($before[$sectionKey].Keys)) { if ([string]$key -ine $Name) { $entries[[string]$key] = $before[$sectionKey][$key] } }
    }
    $entries[$Name] = [ordered]@{ Sha256 = $Sha256.ToUpperInvariant(); ApprovedUtc = $ApprovedUtc }
    $lines = [System.Collections.Generic.List[string]]::new()
    $names = @($entries.Keys)
    for ($i = 0; $i -lt $names.Count; $i++) {
        $comma = if ($i -lt ($names.Count - 1)) { ',' } else { '' }
        $lines.Add(('    {0}: {1}{2}' -f (ConvertTo-Json -InputObject ([string]$names[$i]) -Compress), (ConvertTo-Json -InputObject $entries[$names[$i]] -Compress -Depth 4), $comma))
    }
    $newline = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $objectText = '{' + $newline + ($lines -join $newline) + $newline + '  }'
    $extent = Get-JsonObjectExtent -Text $Text -Key $(if ($sectionKey.Length -gt 0) { $sectionKey } else { 'ApprovedPlatforms' })
    if (([string]$extent.Problem).Length -gt 0) { throw "settings.json cannot be edited by this menu ($([string]$extent.Problem)). Nothing was written. Add this by hand as a key of the outermost object: $byHand" }
    $newText = ''
    if ($sectionKey.Length -gt 0) {
        if (($extent.ValueStart -lt 0) -or ($extent.ValueEnd -lt $extent.ValueStart)) { throw "The ApprovedPlatforms entry of settings.json was not found in its text. Nothing was written. Change it by hand to hold: $byHand" }
        $newText = $Text.Substring(0, $extent.ValueStart) + $objectText + $Text.Substring($extent.ValueEnd + 1)
    } else {
        if ($extent.RootEnd -lt 0) { throw "The end of settings.json was not found. Nothing was written. Add this by hand as a key of the outermost object: $byHand" }
        $head = $Text.Substring(0, $extent.RootEnd).TrimEnd()
        $separator = if ($extent.HasMembers) { ',' } else { '' }
        $newText = $head + $separator + $newline + '  "ApprovedPlatforms": ' + $objectText + $newline + $Text.Substring($extent.RootEnd)
    }
    # The new text must hold exactly the intended approvals, and nothing else may differ.
    $after = ConvertFrom-Json -InputObject $newText -AsHashtable -DateKind String -ErrorAction Stop
    $afterKey = ''
    foreach ($key in @($after.Keys)) { if ([string]$key -ieq 'ApprovedPlatforms') { if ($afterKey.Length -gt 0) { throw 'Internal check failed: ApprovedPlatforms would be there twice. Nothing was written.' }; $afterKey = [string]$key } }
    if ($afterKey.Length -eq 0) { throw 'Internal check failed: ApprovedPlatforms would not be in the file. Nothing was written.' }
    if ((ConvertTo-Json -InputObject $after[$afterKey] -Depth 6 -Compress) -cne (ConvertTo-Json -InputObject $entries -Depth 6 -Compress)) { throw 'Internal check failed: ApprovedPlatforms would not hold the intended entries. Nothing was written.' }
    $restBefore = [ordered]@{}
    foreach ($key in @($before.Keys | Sort-Object)) { if ([string]$key -ine 'ApprovedPlatforms') { $restBefore[[string]$key] = $before[$key] } }
    $restAfter = [ordered]@{}
    foreach ($key in @($after.Keys | Sort-Object)) { if ([string]$key -ine 'ApprovedPlatforms') { $restAfter[[string]$key] = $after[$key] } }
    if ((ConvertTo-Json -InputObject $restBefore -Depth 32 -Compress) -cne (ConvertTo-Json -InputObject $restAfter -Depth 32 -Compress)) { throw 'Internal check failed: something other than ApprovedPlatforms would change. Nothing was written.' }
    return $newText
}

function Save-PlatformApproval {
    # CHANGE ACTION: writes ApprovedPlatforms.<Name> (the SHA-256 hash of the platform file) into settings.json and nothing else.
    # Same safety steps as Save-DataFolder: the file must not have changed since it was read, a dated copy is made and
    # checked, the new file is written (temporary file, then replace) and read back. -WhatIf and a declined -Confirm
    # write nothing. Sets $script:SaveResult: 'Written', 'Planned' or 'Failed'.
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$Sha256)
    $script:SaveResult = 'Failed'
    $settingsPath = [System.IO.Path]::Combine($script:ConfigDir, 'settings.json')
    if (-not [System.IO.File]::Exists($settingsPath)) { throw 'settings.json was not found. Nothing was written.' }
    $file = Read-SettingsFile -Path $settingsPath
    $text = [string]$file.Text
    $approvedUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $newText = Get-ApprovalText -Text $text -Name $Name -Sha256 $Sha256 -ApprovedUtc $approvedUtc
    $summary = "approve the platform file of '$Name' (ApprovedPlatforms.$Name.Sha256 = $($Sha256.ToUpperInvariant()))"
    if (-not $script:Cmdlet.ShouldProcess($settingsPath, $summary)) {
        $script:SaveResult = 'Planned'
        Write-Host '  Plan only: settings.json was not changed, so the platform is not approved.' -ForegroundColor Yellow
        return
    }
    $live = Read-SettingsFile -Path $settingsPath
    if (([string]$live.Text -cne $text) -or ([bool]$live.HasBom -ne [bool]$file.HasBom)) { throw 'settings.json changed on disk after it was read. Nothing was written: repeat the action.' }
    $hashBefore = (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256 -ErrorAction Stop).Hash
    $stamp = [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $backupPath = '{0}.pre-manage-{1}' -f $settingsPath, $stamp
    [System.IO.File]::Copy($settingsPath, $backupPath, $false)
    if ((Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash -ne $hashBefore) { throw ('The backup copy {0} does not match the original. settings.json was not changed.' -f $backupPath) }
    $newBytes = ConvertTo-SettingsByte -Text $newText -HasBom ([bool]$file.HasBom)
    if ($null -ne [System.IO.FileInfo]::new($settingsPath).LinkTarget) {
        try { [System.IO.File]::WriteAllBytes($settingsPath, $newBytes) }
        catch { throw ('settings.json is a link and was written in place; that write failed ({0}). The file may be incomplete. Restore it from {1}.' -f $_.Exception.Message, $backupPath) }
    } else {
        $tempPath = '{0}.tmp-{1}' -f $settingsPath, [guid]::NewGuid().ToString('N')
        try {
            [System.IO.File]::WriteAllBytes($tempPath, $newBytes)
            [System.IO.File]::Move($tempPath, $settingsPath, $true)
        } catch {
            if ([System.IO.File]::Exists($tempPath)) { [System.IO.File]::Delete($tempPath) }
            throw
        }
    }
    $written = Read-SettingsFile -Path $settingsPath
    if (([string]$written.Text -cne $newText) -or ([bool]$written.HasBom -ne [bool]$file.HasBom)) { throw ('Read-back check FAILED: settings.json does not hold what was intended. Restore it from {0}.' -f $backupPath) }
    $script:SaveResult = 'Written'
    Write-Host ('  Written and read back: {0}' -f $summary) -ForegroundColor Green
    Write-Host ('  Backup of the previous file: {0}' -f $backupPath)
}

function Invoke-ToolPlatformList {
    # Runs the tool's offline platform listing for one platform (-ListPlatforms -PlatformName): what the file can make the
    # tool send, and what the read-only guard says to each command. No network, no secrets, no files (per the tool).
    # Returns Exit (-1: the tool is not there, -2: it could not be started) and Output (its lines).
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not [System.IO.File]::Exists($script:ToolPath)) { return [pscustomobject]@{ Exit = -1; Output = @() } }
    try {
        $output = & $script:PwshPath -NoProfile -File $script:ToolPath -ConfigPath $script:ConfigDir -ListPlatforms -PlatformName $Name
        return [pscustomobject]@{ Exit = [int]$LASTEXITCODE; Output = @($output | ForEach-Object { [string]$_ }) }
    } catch {
        return [pscustomobject]@{ Exit = -2; Output = @([string]$_.Exception.Message) }
    }
}

function Invoke-PlatformMenu {
    # [W]: lists every platform file and its state. For a file of your own it shows every command the file can make the
    # tool send and any broad permission it asks for, and approves it when you type its name. The approval is the SHA-256
    # hash of the file in settings.json: when the file changes, the approval ends.
    Write-Host ''
    Write-Host 'PLATFORMS (device types). One JSON file each; a file holds data only, nothing in it is ever run.' -ForegroundColor Cyan
    # the folder of the tool: where its scripts and its platforms folder are
    $toolRoot = $PSScriptRoot
    if (-not [string]::IsNullOrWhiteSpace([string]$script:ToolPath)) { $toolRoot = [System.IO.Path]::GetDirectoryName([string]$script:ToolPath) }
    $problem = Read-PlatformList -ToolRoot $toolRoot -ConfigPath $script:ConfigDir
    if ($problem.Length -gt 0) { Write-Host ('  The platform files could not be read: {0}' -f $problem) -ForegroundColor Yellow }
    $rows = @($script:Platforms)
    if ($rows.Count -eq 0) { return }
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $stateText = switch ([string]$rows[$i].State) {
            'Shipped'     { 'comes with the tool' }
            'Approved'    { 'your file, approved' }
            'NotApproved' { 'your file, NOT APPROVED (its devices fail with PlatformNotApproved)' }
            'Changed'     { 'your file, CHANGED after its approval (its devices fail with PlatformNotApproved)' }
            default       { 'cannot be used: ' + (@($rows[$i].Problems) | Select-Object -First 1) }
        }
        Write-Host ('  {0,2}  {1,-20} {2}' -f ($i + 1), (ConvertTo-PSCatToolsShownText -Text ([string]$rows[$i].Name)), $stateText)
    }
    Write-Host ('  Your own platform files belong in: {0}' -f [System.IO.Path]::Combine($script:ConfigDir, 'platforms.local'))
    $names = [string[]]@($rows | ForEach-Object { [string]$_.Name })
    $chosen = Read-Choice -Title 'Show a platform (Enter = back)' -Options $names -Default ''
    if ($chosen.Length -eq 0) { return }
    $row = @($rows | Where-Object { [string]$_.Name -ceq $chosen })[0]
    $listing = Invoke-ToolPlatformList -Name ([string]$row.Name)
    Write-Host ''
    foreach ($line in @($listing.Output)) { Write-Host ('  ' + $line) }
    if ($listing.Exit -eq -1) { Write-Host '  Invoke-PSCatToolsReadOnly.ps1 is not in this script''s folder, so the commands could not be checked. Nothing can be approved.' -ForegroundColor Yellow; return }
    if ($listing.Exit -eq -2) { Write-Host '  The tool could not be started, so the commands could not be checked. Nothing can be approved.' -ForegroundColor Yellow; return }
    if ([string]$row.Source -ceq 'Shipped') { Write-Host '  This platform comes with the tool: there is nothing to approve.'; return }
    if ($listing.Exit -ne 0) { Write-Host '  This file cannot be approved as it is: correct what is listed above (PROBLEM and REFUSED), then come back.' -ForegroundColor Yellow; return }
    if ([string]$row.State -ceq 'Approved') { Write-Host '  This file is approved. When the file changes, the approval ends by itself. To withdraw it now, remove its entry under ApprovedPlatforms in settings.json: its devices then fail with PlatformNotApproved and are not contacted.'; return }
    Write-Host ''
    Write-Host '  Approving means: from the next run on, the tool sends the commands listed above to every device of this platform.' -ForegroundColor Yellow
    Write-Host '  Read the list. The read-only guard has accepted each command, but only you know whether it is harmless on this device type.'
    Write-Host '  Read "What else this file decides" too: those patterns decide which changes are reported and what counts as a failure.'
    $broadLines = @(@($listing.Output) | Where-Object { $_ -match '^\s*BROAD PERMISSION: ' })
    if ($broadLines.Count -gt 0) {
        Write-Host ('  This file asks for {0} broad permission(s):' -f $broadLines.Count) -ForegroundColor Yellow
        foreach ($broadLine in $broadLines) { Write-Host ('   ' + $broadLine.Trim()) -ForegroundColor Yellow }
    }
    $typed = Read-Text -Prompt ("  Type the name of the platform ({0}) to approve this file, or Enter to leave it unapproved" -f $row.Name)
    if ($typed -cne [string]$row.Name) { Write-Host '  Not approved. Nothing was changed.'; return }
    # The file that is approved is the file that was shown: it must not have changed in between.
    $again = @(Get-PSCatToolsPlatformSummary -ToolRoot $toolRoot -ConfigPath $script:ConfigDir | Where-Object { [string]$_.Name -ceq [string]$row.Name })
    $shownHash = @(@($listing.Output) | ForEach-Object { if ($_ -match 'SHA-256:\s*([0-9A-Fa-f]{64})') { $Matches[1].ToUpperInvariant() } })
    if (($again.Count -ne 1) -or ([string]$again[0].Sha256 -ine [string]$row.Sha256) -or ($shownHash.Count -ne 1) -or ($shownHash[0] -ine [string]$row.Sha256)) {
        Write-Host '  The file changed while it was shown. Nothing was approved: choose W again and read the new list.' -ForegroundColor Yellow
        return
    }
    Save-PlatformApproval -Name ([string]$row.Name) -Sha256 ([string]$row.Sha256)
    if ($script:SaveResult -cne 'Written') { return }
    $null = Read-PlatformList -ToolRoot $toolRoot -ConfigPath $script:ConfigDir
    $now = @($script:Platforms | Where-Object { [string]$_.Name -ceq [string]$row.Name })
    if (($now.Count -eq 1) -and ([string]$now[0].State -ceq 'Approved')) { Write-Host ("  '{0}' is approved. A device can be given this platform with [A] or [E]." -f $row.Name) -ForegroundColor Green }
    else { Write-Host '  settings.json was written, but the file does not show as approved. Choose W again to see why.' -ForegroundColor Yellow }
    Invoke-ToolValidateOnly
    if ($script:ValidateExit -ge 0) { Write-Host ('  Tool pre-flight (-ValidateOnly): exit {0}. {1}' -f $script:ValidateExit, (Get-PreflightSummary)) }
}

function Get-DefaultSecretName {
    # The name suggested for the saved login of the first device of a kind: the one its platform file names.
    param([AllowEmptyString()][string]$Vendor)
    return (Get-PlatformText -Vendor $Vendor -Field 'LoginName')
}

function Get-PreferredGroup {
    # The group a new device is offered first: the one its platform file suggests ('Firewalls' for a PAN-OS firewall) when
    # the list has that group, else $Fallback.
    param([AllowEmptyString()][string]$Vendor, [AllowNull()][string[]]$GroupNames = @(), [AllowNull()][string[]]$Fallback = @())
    $suggested = Get-PlatformText -Vendor $Vendor -Field 'Group'
    if ($suggested.Length -gt 0) {
        foreach ($groupName in @($GroupNames)) { if ([string]$groupName -ieq $suggested) { return @([string]$groupName) } }
    }
    return @($Fallback)
}

function Invoke-StoreDeviceLogin {
    # Asks for the user name and password of a device login and stores them in the vault under $SecretName, when the vault has
    # no login under that name yet. An existing login is never replaced here. The vault asks for its password first.
    # Call it as a plain statement. Sets $script:LoginResult to Stored, Exists, Skipped or Failed.
    param([Parameter(Mandatory = $true)][string]$SecretName, [Parameter(Mandatory = $true)][string]$DeviceName, [Parameter(Mandatory = $true)][string]$Address, [bool]$NewName = $true)
    $script:LoginResult = 'Skipped'
    Write-Host ''
    if ($SecretName -cnotmatch $script:SecretNameRegex) {
        Write-Host ("  '{0}' cannot be used as the name of a saved login (letters, digits, '.', '_' and '-' only). Give the device a credential name with [E] first." -f $SecretName) -ForegroundColor Yellow
        return
    }
    if ($NewName) { Write-Host ("  '{0}' is a new name for a saved login. The tool can only log in to {1} when the vault holds a user name and password under that name." -f $SecretName, $DeviceName) -ForegroundColor Yellow }
    else { Write-Host ("  {0} uses the saved login '{1}'. If the vault has no login under that name yet, you can store it now; a login that is already there is left as it is." -f $DeviceName, $SecretName) }
    # No yes/no question in between: the next thing asked is the user name. Enter at the user name stores nothing.
    if ($script:PlanOnly -or (-not $script:Cmdlet.ShouldProcess("vault secret '$SecretName'", 'Ask for the device login and store it in the vault'))) {
        Write-Host '  Plan only: the vault was not opened and nothing was stored.' -ForegroundColor Yellow
        return
    }
    $script:LoginResult = 'Failed'
    try {
        $settingsText = [System.IO.File]::ReadAllText((Join-Path $script:ConfigDir 'settings.json'))
        $vaultName = [string](Get-Prop -Object (ConvertFrom-Json -InputObject $settingsText) -Name 'SecretVaultName')
        if ([string]::IsNullOrWhiteSpace($vaultName) -or (Test-Placeholder -Value $vaultName)) { throw 'settings.json names no vault yet (SecretVaultName). Finish the setup first: start this menu again and answer y.' }
        if (-not (Get-Module -Name 'Microsoft.PowerShell.SecretManagement')) { Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -MinimumVersion '1.1.2' -ErrorAction Stop }
        Write-Host ("  Opening the vault '{0}'. It asks for the vault password if it is locked." -f $vaultName)
        $existing = @()
        for ($vaultTry = 1; $vaultTry -le 3; $vaultTry++) {
            try {
                $existing = @(Get-SecretInfo -Name $SecretName -Vault $vaultName -ErrorAction Stop | Where-Object { [string]$_.Name -ieq $SecretName })
                break
            } catch {
                # A mistyped vault password: ask again, three times in all. Anything else goes to the message below.
                if (($vaultTry -ge 3) -or ($_.Exception.Message -notmatch '(?i)valid password')) { throw }
                Write-Host ('  The vault password was not accepted (try {0} of 3). It is the password of the VAULT, not of a switch. Try again.' -f $vaultTry) -ForegroundColor Yellow
            }
        }
        if ($existing.Count -gt 0) {
            $script:LoginResult = 'Exists'
            Write-Host ("  The vault already holds a login named '{0}'. It was left as it is." -f $SecretName) -ForegroundColor Green
            Write-Host '  This menu never replaces a stored login. To replace one on purpose (wrong password, changed account), see "For administrators" in docs/user-guide.md.'
            return
        }
        Write-Host ("  Now type the login the tool uses on {0} ({1}). It is stored in the vault '{2}' as '{3}'." -f $DeviceName, $Address, $vaultName, $SecretName) -ForegroundColor Cyan
        Write-Host '  On IOS and IOS-XE the account needs privilege level 15; on Nexus and PAN-OS a role that may read the whole configuration.'
        $userName = Read-Text -Prompt ("  User name for '{0}' (Enter = store nothing now)" -f $SecretName)
        if ($script:InputEnded -or ($userName.Length -eq 0)) {
            $script:LoginResult = 'Skipped'
            Write-Host ("  Nothing was stored. Until a login named '{0}' is in the vault, every run for {1} stops with 'No credential could be read'. To store it later: choose [L] and the device." -f $SecretName, $DeviceName) -ForegroundColor Yellow
            return
        }
        $password = Read-Host -Prompt ("  Password for {0} (not shown)" -f $userName) -AsSecureString
        if (($null -eq $password) -or ($password.Length -eq 0)) {
            $script:LoginResult = 'Skipped'
            Write-Host '  The password was empty. Nothing was stored. Choose [L] to try again.' -ForegroundColor Yellow
            return
        }
        $credential = [System.Management.Automation.PSCredential]::new($userName, $password)
        # -NoClobber: if a login with this name appeared in the meantime, the vault refuses instead of replacing it.
        Set-Secret -Name $SecretName -Secret $credential -Vault $vaultName -NoClobber -ErrorAction Stop
        $check = @(Get-SecretInfo -Name $SecretName -Vault $vaultName -ErrorAction Stop | Where-Object { [string]$_.Name -ieq $SecretName })
        if ($check.Count -eq 0) { throw 'the login was written but could not be found again in the vault.' }
        $script:LoginResult = 'Stored'
        Write-Host ("  Stored and found again: login '{0}' (user {1}) in vault '{2}'." -f $SecretName, $credential.UserName, $vaultName) -ForegroundColor Green
    } catch {
        Write-Host ("  The login was NOT stored: {0}" -f $_.Exception.Message) -ForegroundColor Red
        Write-Host ("  Until a login named '{0}' is in the vault, runs for {1} stop with 'No credential could be read'. Try again with [L]." -f $SecretName, $DeviceName) -ForegroundColor Yellow
    }
}

function Invoke-AddDevice {
    param([Parameter(Mandatory = $true)]$State)
    $views = @($State.Views)
    Write-Host ''
    Write-Host 'ADD A DEVICE (Enter on an empty name or address cancels)' -ForegroundColor Cyan
    $otherNames = @($views | ForEach-Object { $_.Name })
    $name = Read-DeviceName -OtherNames $otherNames
    if ($name.Length -eq 0) { Write-Host '  Cancelled.'; return }
    $address = Read-DeviceAddress
    if ($address.Length -eq 0) { Write-Host '  Cancelled.'; return }
    foreach ($other in $views) {
        if ($other.Address -ieq $address) { Write-Host ('  Note: {0} already uses the address {1}.' -f $other.Name, $address) -ForegroundColor Yellow }
    }
    $enabledViews = @($views | Where-Object { $_.Enabled })
    if (@($script:KnownVendors).Count -eq 0) { Write-Host '  No platform file could be read from the folder ''platforms'' next to this script, so no device can be added. Unpack the whole PSCatTools zip into one folder.' -ForegroundColor Yellow; return }
    # No default on purpose: a wrong platform silently produces wrong diffs. Check 'show version' on the switch first.
    Write-Host ('  Check "show version" on the switch: {0}' -f (@($script:Platforms | Where-Object { $_.Usable } | ForEach-Object { '{0} = {1}' -f $_.Hint, $_.Name }) -join ' | ')) -ForegroundColor Cyan
    $vendor = Read-Choice -Title 'Platform (no default: choose a number)' -Options $script:KnownVendors -Default ''
    if ($vendor.Length -eq 0) { Write-Host '  Cancelled (no platform chosen).'; return }
    $port = Read-Port -Default 22
    if ($port -eq 0) { Write-Host '  Cancelled.'; return }
    $knownSecrets = @(Get-KnownSecret -Views $views)
    # The login offered first is the one the devices of the same kind use: firewalls and Cisco switches have different
    # logins. Two platforms are of the same kind when their files suggest the same login name.
    $kindLogin = Get-DefaultSecretName -Vendor $vendor
    $sameKind = @($enabledViews | Where-Object { (Get-DefaultSecretName -Vendor ([string]$_.VendorProfile)) -ieq $kindLogin })
    if ($sameKind.Count -eq 0) { $sameKind = @($views | Where-Object { (Get-DefaultSecretName -Vendor ([string]$_.VendorProfile)) -ieq $kindLogin }) }   # switched-off ones count too
    $secretDefault = Get-MostCommon -Values @($sameKind | ForEach-Object { $_.CredentialSecretName } | Where-Object { -not (Test-Placeholder -Value $_) }) -Fallback (Get-DefaultSecretName -Vendor $vendor)
    # The suggested new name is shown as a numbered choice too, so the list and the default in brackets agree.
    $secretOptions = @($knownSecrets)
    if (Test-NewSecretName -Name $secretDefault -Known $knownSecrets) {
        Write-Host ("  No device of this kind is on the list yet, so a login of its own is suggested: '{0}'. You are asked for its user name and password after the device is written." -f $secretDefault) -ForegroundColor Cyan
        $secretOptions = @($knownSecrets) + @($secretDefault)
    }
    $secret = Read-SecretName -Known $secretOptions -Default $secretDefault
    if ($secret.Length -eq 0) { Write-Host '  Cancelled.'; return }
    $selection = Read-GroupSelection -GroupNames @($State.GroupNames) -Default @(Get-PreferredGroup -Vendor $vendor -GroupNames @($State.GroupNames) -Fallback @(Get-DefaultGroup -State $State))
    if (-not $selection.Ok) { Write-Host '  Cancelled.'; return }
    $groupNames = @($selection.Names)
    $enabled = Read-YesNo -Prompt '  Enabled' -Default $true
    $newGroupNames = @($groupNames | Where-Object { -not (@($State.GroupNames) -contains $_) })

    Write-Host ''
    Write-Host '  New device:'
    Write-Host ('    Name        {0}' -f $name)
    Write-Host ('    Address     {0}' -f $address)
    Write-Host ('    Platform    {0}' -f $vendor)
    Write-Host ('    Port        {0}' -f $port)
    Write-Host ('    Credential  {0}' -f $secret)
    Write-Host ('    Enabled     {0}' -f $enabled)
    Write-Host ('    Groups      {0}' -f (Format-NameList -Names $groupNames))
    if ($newGroupNames.Count -gt 0) { Write-Host ('    New group(s) will be created: {0}' -f ($newGroupNames -join ', ')) -ForegroundColor Yellow }
    $confirmed = Read-YesNo -Prompt '  Write this to inventory.json' -Default $false
    if (-not $confirmed) { Write-Host '  Not confirmed. Nothing was changed.'; return }

    $device = [pscustomobject][ordered]@{
        Name                 = $name
        Address              = $address
        VendorProfile        = $vendor
        Port                 = $port
        CredentialSecretName = $secret
        EnableSecretName     = ''
        Enabled              = $enabled
        ProfileOverrides     = [pscustomobject]@{}
    }
    $document = $State.Document
    Set-Prop -Object $document -Name 'Devices' -Value (@(Get-List -Object $document -Name 'Devices') + @($device))
    Set-GroupMembership -Document $document -DeviceName $name -GroupNames $groupNames
    Save-Inventory -State $State -Summary ('Add device {0} ({1})' -f $name, $address)

    # A credential name no device used before: the vault has to get a login under it, before the key is trusted and a backup is tried.
    if (($script:SaveResult -in @('Written', 'WrittenRejected')) -and (Test-NewSecretName -Name $secret -Known $knownSecrets)) {
        Invoke-StoreDeviceLogin -SecretName $secret -DeviceName $name -Address $address
    }

    if (($script:SaveResult -eq 'Written') -and $enabled) {
        # The key question is asked only when there is a key to trust. A key this Windows account already trusts is
        # reported, not asked about.
        $fresh = Read-InventoryState
        foreach ($view in @($fresh.Views)) {
            if ($view.Name -ine $name) { continue }
            $trustStatus = Get-TrustStatus -View $view
            if ($trustStatus -ceq 'yes') {
                Write-Host '  Its SSH host key is already trusted for this Windows account. [T] compares it with what the device offers now.' -ForegroundColor Green
            } elseif ($trustStatus -ceq 'no') {
                $trustNow = Read-YesNo -Prompt '  Trust its SSH host key now (no backup is run)' -Default $false
                if ($trustNow) { Invoke-TrustFlow -View $view -KeyOnly $true }
            } else {
                Write-Host '  Whether its SSH host key is trusted could not be looked up from here (a port other than 22, Posh-SSH is not loaded, or the list of trusted keys could not be read). [T] says why.' -ForegroundColor Yellow
            }
        }
    }
}

function Invoke-EditDevice {
    param([Parameter(Mandatory = $true)]$State)
    $views = @($State.Views)
    if ($views.Count -eq 0) { Write-Host '  There are no devices to edit.'; return }
    $view = Select-Device -Views $views -Purpose 'Edit'
    if ($null -eq $view) { return }
    Write-Host ''
    Write-Host ('EDIT {0} (Enter keeps the value shown in [brackets])' -f $view.Name) -ForegroundColor Cyan
    $otherNames = @($views | Where-Object { $_.Index -ne $view.Index } | ForEach-Object { $_.Name })
    $name = Read-DeviceName -Default $view.Name -OtherNames $otherNames
    if ($name.Length -eq 0) { Write-Host '  Cancelled.'; return }
    $address = Read-DeviceAddress -Default $view.Address
    if ($address.Length -eq 0) { Write-Host '  Cancelled.'; return }
    foreach ($other in $views) {
        if (($other.Index -ne $view.Index) -and ($other.Address -ieq $address) -and (-not (Test-Placeholder -Value $address))) {
            Write-Host ('  Note: {0} already uses the address {1}.' -f $other.Name, $address) -ForegroundColor Yellow
        }
    }
    $vendor = Read-Choice -Title 'Platform' -Options $script:KnownVendors -Default $view.VendorProfile
    if ($vendor.Length -eq 0) { Write-Host '  Cancelled.'; return }
    $port = Read-Port -Default $view.Port
    if ($port -eq 0) { Write-Host '  Cancelled.'; return }
    $secret = Read-SecretName -Known @(Get-KnownSecret -Views $views) -Default $view.CredentialSecretName
    if ($secret.Length -eq 0) { Write-Host '  Cancelled.'; return }
    $selection = Read-GroupSelection -GroupNames @($State.GroupNames) -Default @($view.Groups)
    if (-not $selection.Ok) { Write-Host '  Cancelled.'; return }
    $oldGroups = @($view.Groups)
    $newGroups = @($selection.Names)
    $enabled = Read-YesNo -Prompt '  Enabled' -Default $view.Enabled

    if ($enabled) {
        $placeholders = @(@($address, $secret, $view.EnableSecretName) | Where-Object { Test-Placeholder -Value $_ })
        if ($placeholders.Count -gt 0) {
            Write-Host '  Not accepted: an enabled device cannot keep a <PLACEHOLDER> value (the tool rejects it). Set real values or leave it disabled.' -ForegroundColor Yellow
            return
        }
    }

    $changes = [System.Collections.Generic.List[object]]::new()
    if ($name -cne $view.Name) { $changes.Add(@('Name', $view.Name, $name)) }
    if ($address -cne $view.Address) { $changes.Add(@('Address', $view.Address, $address)) }
    if ($vendor -cne $view.VendorProfile) { $changes.Add(@('Platform', $view.VendorProfile, $vendor)) }
    if ($port -ne $view.Port) { $changes.Add(@('Port', [string]$view.Port, [string]$port)) }
    if ($secret -cne $view.CredentialSecretName) { $changes.Add(@('Credential', $view.CredentialSecretName, $secret)) }
    if ($enabled -ne $view.Enabled) { $changes.Add(@('Enabled', [string]$view.Enabled, [string]$enabled)) }
    $groupsChanged = -not (Test-SameSet -Left $oldGroups -Right $newGroups)
    if (($changes.Count -eq 0) -and (-not $groupsChanged)) { Write-Host '  No changes.'; return }

    Write-Host ''
    Write-Host ('  Changes to {0}:' -f $view.Name)
    foreach ($change in $changes) {
        Write-Host ('    {0,-11} {1}  ->  {2}' -f $change[0], $change[1], $change[2])
    }
    if ($groupsChanged) {
        Write-Host ('    {0,-11} {1}  ->  {2}' -f 'Groups', (Format-NameList -Names $oldGroups), (Format-NameList -Names $newGroups))
        $createdGroups = @($newGroups | Where-Object { -not (@($State.GroupNames) -contains $_) })
        if ($createdGroups.Count -gt 0) { Write-Host ('    New group(s) will be created: {0}' -f ($createdGroups -join ', ')) -ForegroundColor Yellow }
        Write-Host '  Note: activities that target a group will include or skip this device according to its new groups.'
    }
    if ($name -cne $view.Name) {
        $references = @(Get-ActivityReference -DeviceName $view.Name)
        if ($references.Count -gt 0) {
            Write-Host ('  Note: activities.json names this device in Targets.Devices of: {0}. Update those by hand; this script does not edit activities.json.' -f ($references -join ', ')) -ForegroundColor Yellow
        }
        Write-Host '  Note: backup and output folders are named after the hostname in the device prompt, not after this name.'
    }
    if (($address -cne $view.Address) -or ($port -ne $view.Port)) {
        Write-Host '  Note: a trusted host key belongs to an address and port. Use T afterwards for the new one.'
    }
    $confirmed = Read-YesNo -Prompt '  Write these changes to inventory.json' -Default $false
    if (-not $confirmed) { Write-Host '  Not confirmed. Nothing was changed.'; return }

    $node = $view.Node
    if ($name -cne $view.Name) { Set-Prop -Object $node -Name 'Name' -Value $name }
    if ($address -cne $view.Address) { Set-Prop -Object $node -Name 'Address' -Value $address }
    if ($vendor -cne $view.VendorProfile) { Set-Prop -Object $node -Name 'VendorProfile' -Value $vendor }
    if ($port -ne $view.Port) { Set-Prop -Object $node -Name 'Port' -Value $port }
    if ($secret -cne $view.CredentialSecretName) { Set-Prop -Object $node -Name 'CredentialSecretName' -Value $secret }
    if ($enabled -ne $view.Enabled) { Set-Prop -Object $node -Name 'Enabled' -Value $enabled }
    if (($name -cne $view.Name) -or $groupsChanged) {
        Set-GroupMembership -Document $State.Document -DeviceName $name -OldName $view.Name -GroupNames $newGroups
    }
    Save-Inventory -State $State -Summary ('Edit device {0}' -f $view.Name)
    # Offered when this edit gave the device a credential name that is new to the list. [L] stores a login at any other time.
    if (($script:SaveResult -in @('Written', 'WrittenRejected')) -and ($secret -cne [string]$view.CredentialSecretName) -and (Test-NewSecretName -Name $secret -Known @(Get-KnownSecret -Views @($views | Where-Object { $_.Name -ine $view.Name })))) {
        Invoke-StoreDeviceLogin -SecretName $secret -DeviceName $name -Address $address
    }
}

function Invoke-RemoveDevice {
    param([Parameter(Mandatory = $true)]$State)
    $views = @($State.Views)
    if ($views.Count -eq 0) { Write-Host '  There are no devices to remove.'; return }
    $view = Select-Device -Views $views -Purpose 'Remove'
    if ($null -eq $view) { return }
    Write-Host ''
    Write-Host ('REMOVE {0}' -f $view.Name) -ForegroundColor Cyan
    Write-Host ('    Address     {0}' -f $view.Address)
    Write-Host ('    Platform    {0}' -f $view.VendorProfile)
    Write-Host ('    Credential  {0}' -f $view.CredentialSecretName)
    Write-Host ('    Enabled     {0}' -f $view.Enabled)
    Write-Host ('    Groups      {0}' -f (Format-NameList -Names @($view.Groups)))
    Write-Host '  WARNING: this deletes the entry from inventory.json and from its groups.' -ForegroundColor Yellow
    Write-Host '  A backup copy of inventory.json is made first. Left alone: backup and output folders, the trusted host key, the vault.'
    Write-Host '  Activities that target "*" or one of its groups simply stop including it.'
    $references = @(Get-ActivityReference -DeviceName $view.Name)
    if ($references.Count -gt 0) {
        Write-Host ('  Note: activities.json names this device in Targets.Devices of: {0}. Update those by hand.' -f ($references -join ', ')) -ForegroundColor Yellow
    }
    $typed = Read-Text -Prompt ('  Type the device name to confirm removing {0}' -f $view.Name)
    if ($typed -cne $view.Name) { Write-Host '  Not confirmed. Nothing was changed.'; return }
    $document = $State.Document
    $targetName = $view.Name
    $remaining = @(Get-List -Object $document -Name 'Devices' | Where-Object { [string](Get-Prop -Object $_ -Name 'Name') -ine $targetName })
    Set-Prop -Object $document -Name 'Devices' -Value $remaining
    Set-GroupMembership -Document $document -DeviceName $targetName -GroupNames @()
    Save-Inventory -State $State -Summary ('Remove device {0} ({1})' -f $view.Name, $view.Address)
}

function Get-BackupRoot {
    # Paths.BackupRoot from settings.json; '' when it is missing, a placeholder or not a full path.
    $settingsPath = [System.IO.Path]::Combine($script:ConfigDir, 'settings.json')
    if (-not [System.IO.File]::Exists($settingsPath)) { return '' }
    $document = $null
    try {
        $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding utf8NoBOM -ErrorAction Stop
        $document = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
    } catch {
        return ''
    }
    $root = [string](Get-Prop -Object (Get-Prop -Object $document -Name 'Paths') -Name 'BackupRoot')
    if ([string]::IsNullOrWhiteSpace($root) -or (Test-Placeholder -Value $root)) { return '' }
    $root = Expand-PSCatToolsPath -Value $root   # %LOCALAPPDATA% and the like, as the tool does
    if (Test-PSCatToolsUnsetVariable -Value $root) { return '' }
    if (-not [System.IO.Path]::IsPathFullyQualified($root)) { return '' }
    return $root
}

function Get-ZipPlan {
    # One record per file the zip backup would hold: Path (source), Entry (name inside the zip), Length, Group (for the summary).
    # Tool files: settings.json, inventory.json, activities.json, their .pre-manage-<stamp> safety copies and your own
    # platform files (platforms.local). Switch files: for every
    # device folder under BackupRoot, owner.json, last-backup.json and the files the tool wrote directly in Current and Archive. Links and junctions are not followed. Everything left out is named in $script:ZipSkipped.
    # Always call it as @(Get-ZipPlan ...).
    param([AllowEmptyString()][string]$BackupRoot = '')
    $script:ZipSkipped.Clear()
    foreach ($fileName in @('settings.json', 'inventory.json', 'activities.json')) {
        $path = [System.IO.Path]::Combine($script:ConfigDir, $fileName)
        if ([System.IO.File]::Exists($path)) {
            $info = [System.IO.FileInfo]::new($path)
            [pscustomobject]@{ Path = $info.FullName; Entry = ('Config/{0}' -f $fileName); Length = [long]$info.Length; Group = 'Tool configuration' }
        } else {
            $script:ZipSkipped.Add(('{0} (not found)' -f $fileName))
        }
    }
    $reparse = [System.IO.FileAttributes]::ReparsePoint
    # The safety copies this menu made before it changed a file (inventory.json.pre-manage-<stamp> and the like).
    foreach ($copy in @([System.IO.DirectoryInfo]::new($script:ConfigDir).GetFiles() | Where-Object { $_.Name -cmatch '^(?:settings|inventory|activities)\.json\.pre-manage-[0-9]{8}-[0-9]{6}\z' } | Sort-Object -Property Name)) {
        if (($copy.Attributes -band $reparse) -eq $reparse) { $script:ZipSkipped.Add(('{0} (link)' -f $copy.Name)); continue }
        [pscustomobject]@{ Path = $copy.FullName; Entry = ('Config/{0}' -f $copy.Name); Length = [long]$copy.Length; Group = 'Tool configuration' }
    }
    # Your own platform files (platforms.local beside settings.json): without them a restored list of devices would name
    # platforms the tool does not know. Their approvals are in settings.json, which is in the zip as well.
    $localPlatforms = [System.IO.Path]::Combine($script:ConfigDir, 'platforms.local')
    if ([System.IO.Directory]::Exists($localPlatforms)) {
        $localInfo = [System.IO.DirectoryInfo]::new($localPlatforms)
        if (($localInfo.Attributes -band $reparse) -eq $reparse) { $script:ZipSkipped.Add('platforms.local (link or junction)') }
        else {
            foreach ($file in @($localInfo.GetFiles() | Sort-Object -Property Name)) {
                if (($file.Attributes -band $reparse) -eq $reparse) { $script:ZipSkipped.Add(('platforms.local\{0} (link)' -f $file.Name)); continue }
                if ($file.Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.json\z') { $script:ZipSkipped.Add(('platforms.local\{0} (not a platform file)' -f $file.Name)); continue }
                [pscustomobject]@{ Path = $file.FullName; Entry = ('Config/platforms.local/{0}' -f $file.Name); Length = [long]$file.Length; Group = 'Tool configuration' }
            }
        }
    }
    if (($BackupRoot.Length -eq 0) -or (-not [System.IO.Directory]::Exists($BackupRoot))) { return }
    $rootInfo = [System.IO.DirectoryInfo]::new($BackupRoot)
    foreach ($deviceDir in @($rootInfo.GetDirectories() | Sort-Object -Property Name)) {
        if (($deviceDir.Attributes -band $reparse) -eq $reparse) {
            $script:ZipSkipped.Add(('{0} (link or junction)' -f $deviceDir.Name))
            continue
        }
        # Which switch owns the folder, and when it was last backed up: without these a restored folder would be treated as new.
        foreach ($recordName in @('owner.json', 'last-backup.json')) {
            $recordPath = [System.IO.Path]::Combine($deviceDir.FullName, $recordName)
            if (-not [System.IO.File]::Exists($recordPath)) { continue }
            $recordInfo = [System.IO.FileInfo]::new($recordPath)
            if (($recordInfo.Attributes -band $reparse) -eq $reparse) { $script:ZipSkipped.Add(('{0}\{1} (link)' -f $deviceDir.Name, $recordName)); continue }
            [pscustomobject]@{ Path = $recordInfo.FullName; Entry = ('Backups/{0}/{1}' -f $deviceDir.Name, $recordName); Length = [long]$recordInfo.Length; Group = $deviceDir.Name }
        }
        foreach ($subName in @('Current', 'Archive')) {
            $subPath = [System.IO.Path]::Combine($deviceDir.FullName, $subName)
            if (-not [System.IO.Directory]::Exists($subPath)) { continue }
            $subInfo = [System.IO.DirectoryInfo]::new($subPath)
            if (($subInfo.Attributes -band $reparse) -eq $reparse) {
                $script:ZipSkipped.Add(('{0}\{1} (link or junction)' -f $deviceDir.Name, $subName))
                continue
            }
            $pattern = '^(?:running|startup)-config\.txt\z'
            if ($subName -eq 'Archive') { $pattern = '^(?:running|startup)-config_[0-9]{8}-[0-9]{6}\.(?:txt|diff)\z' }
            foreach ($file in @($subInfo.GetFiles() | Sort-Object -Property Name)) {
                if (($file.Attributes -band $reparse) -eq $reparse) {
                    $script:ZipSkipped.Add(('{0}\{1}\{2} (link)' -f $deviceDir.Name, $subName, $file.Name))
                    continue
                }
                if ($file.Name -cnotmatch $pattern) {
                    $script:ZipSkipped.Add(('{0}\{1}\{2} (not a file the tool wrote)' -f $deviceDir.Name, $subName, $file.Name))
                    continue
                }
                [pscustomobject]@{ Path = $file.FullName; Entry = ('Backups/{0}/{1}/{2}' -f $deviceDir.Name, $subName, $file.Name); Length = [long]$file.Length; Group = $deviceDir.Name }
            }
        }
    }
}

function Read-DestinationFolder {
    # An existing folder given as a full path; '' when cancelled. This script does not create folders.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $value = Read-Text -Prompt '  Folder to write the zip into (full path, Enter = cancel)'
        if ($value.Length -eq 0) { return '' }
        $value = $value.Trim([char]34).Trim()
        $problem = ''
        if ($value.Length -eq 0) {
            $problem = 'a folder is required'
        } elseif (-not [System.IO.Path]::IsPathFullyQualified($value)) {
            $problem = 'give a full path, for example D:\Exports'
        } elseif (-not [System.IO.Directory]::Exists($value)) {
            $problem = 'that folder does not exist (this script does not create folders)'
        }
        if ($problem.Length -eq 0) { return [System.IO.Path]::GetFullPath($value) }
        Write-Host ('  Not accepted: {0}.' -f $problem) -ForegroundColor Yellow
        if ($script:InputEnded) { return '' }
    }
    Write-Host '  Three invalid entries - cancelled.' -ForegroundColor Yellow
    return ''
}

function Get-StreamHash {
    # Upper-case hex SHA-256 of everything that can be read from the stream.
    param([Parameter(Mandatory = $true)][System.IO.Stream]$Stream)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return [System.BitConverter]::ToString($sha.ComputeHash($Stream)).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}

function Invoke-ZipBackup {
    # Writes one new, unencrypted zip with the tool's three JSON files and every switch config, snapshot and diff under BackupRoot into a
    # folder the user names, then re-opens the zip and compares every entry with its source file by SHA-256. Never overwrites a file.
    Write-Host ''
    Write-Host 'BACK UP CONFIG FILES TO A ZIP' -ForegroundColor Cyan
    $typeNames = @('System.IO.Compression.ZipFile', 'System.IO.Compression.ZipFileExtensions', 'System.IO.Compression.ZipArchiveMode', 'System.IO.Compression.CompressionLevel', 'System.Security.Cryptography.SHA256')
    $missingTypes = @($typeNames | Where-Object { $null -eq ($_ -as [type]) })
    if ($missingTypes.Count -gt 0) {
        try { Add-Type -AssemblyName 'System.IO.Compression', 'System.IO.Compression.ZipFile' -ErrorAction Stop } catch { $null = $_ }
        $missingTypes = @($typeNames | Where-Object { $null -eq ($_ -as [type]) })
    }
    if ($missingTypes.Count -gt 0) {
        Write-Host ('  This PowerShell session cannot load the zip support it needs ({0}). Nothing was written.' -f ($missingTypes -join ', ')) -ForegroundColor Red
        return
    }
    $backupRoot = Get-BackupRoot
    if ($backupRoot.Length -eq 0) {
        Write-Host '  Note: Paths.BackupRoot could not be read from settings.json, so no switch configs are included.' -ForegroundColor Yellow
    } elseif (-not [System.IO.Directory]::Exists($backupRoot)) {
        Write-Host ('  Note: the backup folder {0} does not exist, so no switch configs are included.' -f $backupRoot) -ForegroundColor Yellow
    }
    $items = @(Get-ZipPlan -BackupRoot $backupRoot)
    if ($items.Count -eq 0) {
        Write-Host '  There is nothing to back up.'
        return
    }
    $totalBytes = [long]0
    $groupCounts = [ordered]@{}
    foreach ($item in $items) {
        $totalBytes = $totalBytes + [long]$item.Length
        $groupName = [string]$item.Group
        if ($groupCounts.Contains($groupName)) { $groupCounts[$groupName] = [int]$groupCounts[$groupName] + 1 } else { $groupCounts[$groupName] = 1 }
    }
    Write-Host '  The zip would hold:'
    foreach ($groupName in @($groupCounts.Keys)) {
        Write-Host ('    {0}: {1} file(s)' -f $groupName, $groupCounts[$groupName])
    }
    Write-Host ('    Total: {0} file(s), {1:N0} bytes before compression' -f $items.Count, $totalBytes)
    if (($backupRoot.Length -gt 0) -and [System.IO.Directory]::Exists($backupRoot)) { Write-Host ('  Switch configs are read from {0} (Current and Archive of each device folder).' -f $backupRoot) }
    $skipped = @($script:ZipSkipped)
    if ($skipped.Count -gt 0) {
        Write-Host ('  Left out of the zip ({0}):' -f $skipped.Count) -ForegroundColor Yellow
        $shown = 0
        foreach ($skippedName in $skipped) {
            if ($shown -ge 10) { break }
            Write-Host ('    {0}' -f $skippedName)
            $shown++
        }
        if ($skipped.Count -gt 10) { Write-Host ('    ... and {0} more' -f ($skipped.Count - 10)) }
    }

    $destination = Read-DestinationFolder
    if ($destination.Length -eq 0) {
        Write-Host '  Cancelled. Nothing was written.'
        return
    }
    $stamp = [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $zipPath = [System.IO.Path]::Combine($destination, ('PSCatTools-configs-{0}.zip' -f $stamp))
    if ([System.IO.File]::Exists($zipPath) -or [System.IO.Directory]::Exists($zipPath)) {
        Write-Host ('  {0} already exists. Nothing was written.' -f $zipPath) -ForegroundColor Yellow
        return
    }
    Write-Host ('  Zip file to create: {0}' -f $zipPath)
    Write-Host '  WARNING: the zip is NOT encrypted. It holds device configurations with their secrets (enable secrets, SNMP communities, key hashes).' -ForegroundColor Yellow
    Write-Host '  Anyone who can read that folder can read them.' -ForegroundColor Yellow
    $typed = Read-Text -Prompt '  Type YES to create the zip'
    if ($typed -cne 'YES') {
        Write-Host '  Not confirmed. Nothing was written.'
        return
    }
    $action = 'Create an unencrypted zip of {0} file(s), {1:N0} bytes before compression' -f $items.Count, $totalBytes
    if (-not $script:Cmdlet.ShouldProcess($zipPath, $action)) {
        Write-Host '  Plan only: no zip was written.' -ForegroundColor Yellow
        return
    }

    $expected = @{}
    $archive = $null
    $created = $false
    $written = $false
    try {
        $archive = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
        $created = $true
        foreach ($item in $items) {
            $expected[[string]$item.Entry] = (Get-FileHash -LiteralPath $item.Path -Algorithm SHA256 -ErrorAction Stop).Hash
            $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, [string]$item.Path, [string]$item.Entry, [System.IO.Compression.CompressionLevel]::Optimal)
        }
        $archive.Dispose()      # the zip's directory is written here; a failure is handled by the cleanup below
        $archive = $null
        $written = $true
    } finally {
        if ($null -ne $archive) {
            try { $archive.Dispose() } catch { $null = $_ }
            $archive = $null
        }
        if (-not $written) {
            if ($created -and [System.IO.File]::Exists($zipPath)) {
                try {
                    [System.IO.File]::Delete($zipPath)
                    Write-Host '  The zip could not be completed. The partial file was removed.' -ForegroundColor Red
                } catch {
                    Write-Host ('  The zip could not be completed and the partial file could not be removed: {0}' -f $zipPath) -ForegroundColor Red
                }
            } elseif ((-not $created) -and [System.IO.File]::Exists($zipPath)) {
                Write-Host ('  The zip could not be created, but a file now exists at {0}. Check it by hand.' -f $zipPath) -ForegroundColor Red
            }
        }
    }

    $verified = 0
    $entryCount = 0
    $problems = [System.Collections.Generic.List[string]]::new()
    $reader = $null
    try {
        $reader = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
        foreach ($entry in @($reader.Entries)) {
            $entryCount++
            $entryName = [string]$entry.FullName
            if (-not $expected.ContainsKey($entryName)) { $problems.Add(('unexpected entry {0}' -f $entryName)); continue }
            $entryHash = ''
            $stream = $entry.Open()
            try {
                $entryHash = Get-StreamHash -Stream $stream
            } finally {
                $stream.Dispose()
            }
            if ($entryHash -ieq [string]$expected[$entryName]) { $verified++ } else { $problems.Add(('content differs from the source file: {0}' -f $entryName)) }
        }
    } catch {
        $problems.Add(('the verification could not be completed: {0}' -f $_.Exception.Message))
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
    }
    if ($entryCount -ne $items.Count) { $problems.Add(('the zip holds {0} entries, {1} were expected' -f $entryCount, $items.Count)) }
    if (($problems.Count -eq 0) -and ($verified -ne $items.Count)) { $problems.Add(('only {0} of {1} entries were verified' -f $verified, $items.Count)) }

    if ($problems.Count -eq 0) {
        Write-Host ('  RESULT: PASS - all {0} entries read back from the zip match their source files (SHA-256).' -f $verified) -ForegroundColor Green
    } else {
        Write-Host '  RESULT: FAIL - the zip is not verified:' -ForegroundColor Red
        foreach ($problem in $problems) { Write-Host ('    {0}' -f $problem) }
        Write-Host '  The zip was left in place. Do not rely on it.'
    }
    Write-Host ('  Zip file : {0}' -f $zipPath)
    try {
        $zipLength = ([System.IO.FileInfo]::new($zipPath)).Length
        $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256 -ErrorAction Stop).Hash
        Write-Host ('  Size     : {0:N0} bytes' -f $zipLength)
        Write-Host ('  SHA-256  : {0}' -f $zipHash)
    } catch {
        Write-Host ('  The size and hash of the zip could not be read: {0}' -f $_.Exception.Message) -ForegroundColor Yellow
    }
    Write-Host '  The zip is not encrypted: protect or move it accordingly.' -ForegroundColor Yellow
}

function Get-FirstRunReason {
    # Pure. Why this copy of the tool is not set up yet, as short texts; nothing when it is. Looks only at the parsed
    # settings.json and inventory.json, and only at what the second part of the setup can fill in: a vault name or a
    # folder that is still a <PLACEHOLDER>, an empty list of switches, or a list in which no switch has an address while
    # at least one entry still has a <PLACEHOLDER> for it. A list without such an entry is left to [A] and [E] of the menu.
    param([AllowNull()]$Settings, [AllowNull()]$Inventory)
    $reasons = [System.Collections.Generic.List[string]]::new()
    if (Test-Placeholder -Value ([string](Get-Prop -Object $Settings -Name 'SecretVaultName'))) { $reasons.Add('no vault for the device login is named in settings.json') }
    $paths = Get-Prop -Object $Settings -Name 'Paths'
    $unset = @('BackupRoot', 'OutputRoot', 'LogRoot' | Where-Object { Test-Placeholder -Value ([string](Get-Prop -Object $paths -Name $_)) })
    if ($unset.Count -gt 0) { $reasons.Add('the folders for backups, reports and logs are not set in settings.json') }
    $hasList = ($null -ne $Inventory) -and ($null -ne $Inventory.PSObject.Properties['Devices'])
    $addresses = @(@(Get-List -Object $Inventory -Name 'Devices') | ForEach-Object { [string](Get-Prop -Object $_ -Name 'Address') })
    $filled = @($addresses | Where-Object { ($_.Trim().Length -gt 0) -and (-not (Test-Placeholder -Value $_)) })
    $fillable = @($addresses | Where-Object { Test-Placeholder -Value $_ })
    # An empty list counts only on a copy whose settings are not filled in either: a set-up copy from which every switch
    # was removed is left to [A], and is not offered the setup (and its vault question) at every start.
    if ($hasList -and ($addresses.Count -eq 0)) { if ($reasons.Count -gt 0) { $reasons.Add('inventory.json has no device yet') } }
    elseif (($filled.Count -eq 0) -and ($fillable.Count -gt 0)) { $reasons.Add('no device in inventory.json has an address yet') }
    return $reasons.ToArray()
}

function Get-AccountSetupReason {
    # Why THIS Windows account is not set up, when the two settings files are already filled in (a second person on
    # this PC, or your own files copied to a new PC): the modules, or the vault that settings.json names. Only reads;
    # the vault is not unlocked. Nothing when the account is ready, or when that cannot be found out.
    param([AllowNull()][AllowEmptyString()][string]$VaultName)
    $missing = @(Get-MissingSetupModule)
    if ($missing.Count -gt 0) { return ('the PowerShell modules the tool needs are not installed for this account: {0}' -f ($missing -join ', ')) }
    if ([string]::IsNullOrWhiteSpace($VaultName) -or (Test-Placeholder -Value $VaultName)) { return }
    try {
        # SilentlyContinue: for a name that is not registered the command writes an error and returns nothing
        if (@(Get-SecretVault -Name $VaultName -ErrorAction SilentlyContinue).Count -eq 0) { return ("this Windows account has no vault named '{0}' yet, so it has no device login stored" -f $VaultName) }
    } catch {
        return
    }
}

function Get-MissingSetupModule {
    # The modules the tool needs that are not installed at the needed version or later, as 'Name Version' texts.
    $needed = @(
        @{ Name = 'Posh-SSH'; Version = '4.0.0' },
        @{ Name = 'Microsoft.PowerShell.SecretManagement'; Version = '1.1.2' },
        @{ Name = 'Microsoft.PowerShell.SecretStore'; Version = '1.0.6' }
    )
    foreach ($one in $needed) {
        if (@(Get-Module -ListAvailable -Name $one.Name | Where-Object { $_.Version -ge [version]$one.Version }).Count -eq 0) { '{0} {1}' -f $one.Name, $one.Version }
    }
}

function Invoke-FirstRunSetup {
    # First start: says what is not set up yet and offers to run Initialize-PSCatTools.ps1 (the second part of the setup).
    # -VaultName: the vault name settings.json already holds, if any; it is handed on so that the login goes into that vault.
    # Sets $script:FirstRunResult to 'Menu' (go on to the menu) or 'Exit' (the modules are missing: Setup-PSCatTools.ps1 has to
    # run first). It returns nothing and must be called as a statement of its own: the script it starts writes straight to
    # the console, and capturing this function's output would swallow that text and its questions.
    # This function changes nothing itself; the script it starts asks which switch before it changes anything.
    param([Parameter(Mandatory = $true)][string[]]$Reason, [AllowEmptyString()][string]$VaultName = '')
    $script:FirstRunResult = 'Menu'
    Write-Host ''
    Write-Host '==============================================================' -ForegroundColor Cyan
    Write-Host ' PSCatTools: this copy is not set up yet' -ForegroundColor Cyan
    Write-Host '==============================================================' -ForegroundColor Cyan
    foreach ($one in $Reason) { Write-Host ('  - {0}' -f $one) }
    Write-Host ''
    $missingModules = @(Get-MissingSetupModule)
    if ($missingModules.Count -gt 0) {
        Write-Host ('The PowerShell modules the tool needs are not all installed: {0}.' -f ($missingModules -join ', ')) -ForegroundColor Yellow
        Write-Host 'Run .\Setup-PSCatTools.ps1 first. It checks the modules and offers to install them. Then start this menu again.'
        $script:FirstRunResult = 'Exit'; return
    }
    $initializePath = [System.IO.Path]::Combine($PSScriptRoot, 'Initialize-PSCatTools.ps1')
    if (-not [System.IO.File]::Exists($initializePath)) {
        Write-Host 'Initialize-PSCatTools.ps1 is not in this folder, so the setup cannot be finished from here. Unpack the whole PSCatTools zip into one folder.' -ForegroundColor Yellow
        return
    }
    Write-Host 'The second part of the setup can run now. It will:'
    Write-Host '  1. check this PC, then ask about your first device (on an empty list: its platform, name and address);'
    Write-Host '  2. create the folders for backups, reports and logs;'
    Write-Host '  3. create a password-protected vault on this PC for the device login (you choose its password);'
    Write-Host '     if this account already has a vault, it asks first whether to use it or to erase it and start new;'
    Write-Host '  4. ask you for the device login and put it into that vault;'
    Write-Host '     on a Cisco switch that account must have privilege level 15 (admin rights); on a firewall it must be allowed to show the configuration;'
    Write-Host '  5. write your device and the folder names into the two settings files, after saving a copy of each.'
    Write-Host 'It contacts no device. Nothing is changed before you have answered the questions of step 1.'
    if ($script:PlanOnly) { Write-Host '-WhatIf: it will only show what it would do.' -ForegroundColor Yellow }
    $go = $false
    try { $go = Read-YesNo -Prompt 'Finish the setup now? (n opens the menu without it)' -Default $false } catch { $go = $false }
    if (-not $go) {
        Write-Host 'The setup was not started. The menu opens as it is; start this menu again to be asked once more.' -ForegroundColor Yellow
        return
    }
    $arguments = @('-NoProfile', '-File', $initializePath, '-ConfigPath', $script:ConfigDir)
    if (($VaultName.Length -gt 0) -and (-not (Test-Placeholder -Value $VaultName))) { $arguments += @('-VaultName', $VaultName) }
    if ($script:PlanOnly) { $arguments += '-WhatIf' }
    $code = -2
    try {
        & $script:PwshPath @arguments
        $code = $LASTEXITCODE
    } catch {
        Write-Host ('The setup could not be started: {0}' -f $_.Exception.Message) -ForegroundColor Red
    }
    Write-Host ''
    if ($code -eq 0) {
        Write-Host 'Back in the menu. The setup reported no failure.' -ForegroundColor Green
        $script:FirstRunDone = $true
    } elseif ($code -eq 2) {
        Write-Host 'Back in the menu. The setup stopped at a question and changed nothing; start this menu again to be asked once more.' -ForegroundColor Yellow
    } elseif ($code -eq -2) {
        Write-Host 'Back in the menu. The setup was not run.' -ForegroundColor Yellow
    } else {
        Write-Host ('Back in the menu. The setup did not finish (exit code {0}); what it said above and its log file give the reason.' -f $code) -ForegroundColor Yellow
    }
    return
}

function Test-ScreenClearable {
    # Pure. True when the window may be cleared before the menu is shown again: not switched off with -KeepScreen, and
    # both the keyboard and the screen are a real console. With redirected input or output (a test, a pipe, a file)
    # nothing is ever cleared.
    param([bool]$KeepScreen, [bool]$InputRedirected, [bool]$OutputRedirected)
    return ((-not $KeepScreen) -and (-not $InputRedirected) -and (-not $OutputRedirected))
}

function Get-MenuReturnMode {
    # Pure. What happens before the menu is shown again: 'Wait' after an action (wait for Enter, then clear the window),
    # 'Clear' after an empty choice once an action has run (nothing was printed, so nothing is waited for), and 'None'
    # after an empty choice before the first action, so that the lines printed at start stay on the screen.
    param([AllowEmptyString()][string]$Choice, [bool]$ActionDone)
    if ($Choice.Length -gt 0) { return 'Wait' }
    if ($ActionDone) { return 'Clear' }
    return 'None'
}

function Complete-MenuAction {
    # Called when an action of the menu has ended. Waits for Enter, so that what the action printed can be read, then
    # clears the window; the menu is drawn after that. -Wait $false clears without waiting (nothing was printed).
    # Does nothing when -Clearable is false: the menu then follows the output, as it did before 1.1.1.
    # A window that cannot be cleared is left as it is; that is never an error.
    param([bool]$Clearable, [bool]$Wait = $true)
    if (-not $Clearable) { return }
    if ($Wait) {
        Write-Host ''
        $null = Read-Text -Prompt 'Press Enter to go back to the menu'
        if ($script:InputEnded) { return }
    }
    try { Clear-Host } catch { $null = $_ }
}

function Get-VaultNeed {
    # Pure. The saved logins the device list needs, one record per name, in the order of the list. SecretName is the
    # name as the list spells it first; Kind is 'login', or 'enable secret' for a name that is used as an enable secret
    # only; Devices are the devices that use it; AskDevice and AskAddress are the device that is named when the login
    # is asked for: the first one that has an address and LOGS IN with that name (never one that uses the name as its
    # enable secret only). Left out: an empty name, a <PLACEHOLDER>, and a name that cannot be the name of a saved
    # login. Always call it as @(Get-VaultNeed ...).
    param([AllowNull()][object[]]$Views = @())
    $order = [System.Collections.Generic.List[string]]::new()
    $byKey = @{}
    foreach ($view in @($Views)) {
        if ($null -eq $view) { continue }
        $deviceName = [string](Get-Prop -Object $view -Name 'Name')
        $address = [string](Get-Prop -Object $view -Name 'Address')
        $hasAddress = (-not [string]::IsNullOrWhiteSpace($address)) -and (-not (Test-Placeholder -Value $address))
        foreach ($use in @(@('login', 'CredentialSecretName'), @('enable secret', 'EnableSecretName'))) {
            $secret = [string](Get-Prop -Object $view -Name ([string]$use[1]))
            if ([string]::IsNullOrWhiteSpace($secret) -or (Test-Placeholder -Value $secret)) { continue }
            if ($secret -cnotmatch $script:SecretNameRegex) { continue }
            $key = $secret.ToLowerInvariant()
            if (-not $byKey.ContainsKey($key)) {
                $byKey[$key] = [pscustomobject]@{
                    SecretName = $secret
                    Kind       = [string]$use[0]
                    Devices    = [System.Collections.Generic.List[string]]::new()
                    AskDevice  = ''
                    AskAddress = ''
                }
                $order.Add($key)
            }
            $record = $byKey[$key]
            if ([string]$use[0] -ceq 'login') { $record.Kind = 'login' }
            if (-not $record.Devices.Contains($deviceName)) { $record.Devices.Add($deviceName) }
            if (($record.AskDevice.Length -eq 0) -and $hasAddress -and ([string]$use[0] -ceq 'login')) { $record.AskDevice = $deviceName; $record.AskAddress = $address }
        }
    }
    foreach ($key in $order) { $byKey[$key] }
}

function Format-VaultNeed {
    # Pure. One short text for a list of needed logins, for example "Cisco-IOS-Cred (3 devices), PanOS-Cred (1 device)".
    param([AllowNull()][object[]]$Need = @())
    $parts = @(foreach ($one in @($Need)) {
            $count = @($one.Devices).Count
            $word = 'devices'
            if ($count -eq 1) { $word = 'device' }
            '{0} ({1} {2})' -f $one.SecretName, $count, $word
        })
    if ($parts.Count -eq 0) { return 'none' }
    return ($parts -join ', ')
}

function Select-VaultSetupDevice {
    # Pure. The device whose login the setup script asks for when it is started from the vault menu: the first enabled
    # device that has an address and a login name, else the first such device that is switched off. $null when the
    # list has none; the setup script then asks which entry is meant, or for a first device.
    param([AllowNull()][object[]]$Views = @())
    $usable = @(foreach ($view in @($Views)) {
            if ($null -eq $view) { continue }
            $name = [string](Get-Prop -Object $view -Name 'Name')
            $address = [string](Get-Prop -Object $view -Name 'Address')
            $secret = [string](Get-Prop -Object $view -Name 'CredentialSecretName')
            if ($name -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9._\-]{0,63}\z') { continue }   # what the setup script takes as -DeviceName
            if ([string]::IsNullOrWhiteSpace($address) -or (Test-Placeholder -Value $address)) { continue }
            if ([string]::IsNullOrWhiteSpace($secret) -or (Test-Placeholder -Value $secret)) { continue }
            if ($secret -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._\-]{0,63}\z') { continue }   # what the setup script takes as the name of a login
            $view
        })
    $enabled = @($usable | Where-Object { [bool](Get-Prop -Object $_ -Name 'Enabled') })
    if ($enabled.Count -gt 0) { return $enabled[0] }
    if ($usable.Count -gt 0) { return $usable[0] }
    return $null
}

function Get-VaultOverview {
    # Reads only, and never opens the vault: the vault name settings.json holds, whether that name is registered for
    # this Windows account and with which module, the other names that share its store, and the vaults of another
    # kind the account has. Problem is '' or the reason why nothing can be said.
    $overview = [pscustomobject]@{ VaultName = ''; Registered = $false; ModuleName = ''; SameStore = [string[]]@(); OtherKind = [string[]]@(); Problem = '' }
    try {
        $settingsText = [System.IO.File]::ReadAllText((Join-Path $script:ConfigDir 'settings.json'))
        $vaultName = [string](Get-Prop -Object (ConvertFrom-Json -InputObject $settingsText -DateKind String) -Name 'SecretVaultName')
        if ([string]::IsNullOrWhiteSpace($vaultName) -or (Test-Placeholder -Value $vaultName)) {
            $overview.Problem = 'settings.json names no vault yet (SecretVaultName). Finish the setup first: start this menu again and answer y.'
            return $overview
        }
        $overview.VaultName = $vaultName
        if (-not (Get-Module -Name 'Microsoft.PowerShell.SecretManagement')) { Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -MinimumVersion '1.1.2' -ErrorAction Stop }
        $sameStore = [System.Collections.Generic.List[string]]::new()
        $otherKind = [System.Collections.Generic.List[string]]::new()
        foreach ($vault in @(Get-SecretVault -ErrorAction Stop)) {
            if ($null -eq $vault) { continue }
            $name = [string]$vault.Name
            $module = [string]$vault.ModuleName
            if ($name -ieq $vaultName) { $overview.Registered = $true; $overview.ModuleName = $module; continue }
            if ($module -ceq 'Microsoft.PowerShell.SecretStore') { $sameStore.Add($name) } else { $otherKind.Add($name) }
        }
        $overview.SameStore = $sameStore.ToArray()
        $overview.OtherKind = $otherKind.ToArray()
    } catch {
        $overview.Problem = ('The vault could not be looked up: {0}' -f $_.Exception.Message)
    }
    return $overview
}

function Get-VaultEntry {
    # Opens the vault and returns what it holds, as records with Name and Type. Reads only. The vault asks for its
    # password when it is locked; a password it does not accept is asked again, three times in all.
    # Sets $script:VaultOpenResult to Opened, WrongPassword or Failed, and $script:VaultOpenNote to the reason for Failed.
    # Always call it as @(Get-VaultEntry ...).
    param([Parameter(Mandatory = $true)][string]$VaultName)
    $script:VaultOpenResult = 'Failed'
    $script:VaultOpenNote = ''
    try {
        if (-not (Get-Module -Name 'Microsoft.PowerShell.SecretManagement')) { Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -MinimumVersion '1.1.2' -ErrorAction Stop }
    } catch {
        $script:VaultOpenNote = [string]$_.Exception.Message
        return
    }
    for ($vaultTry = 1; $vaultTry -le 3; $vaultTry++) {
        try {
            $found = @(Get-SecretInfo -Vault $VaultName -ErrorAction Stop)
            $script:VaultOpenResult = 'Opened'
            foreach ($one in $found) {
                if ($null -ne $one) { [pscustomobject]@{ Name = [string]$one.Name; Type = [string]$one.Type } }
            }
            return
        } catch {
            $message = [string]$_.Exception.Message
            if ($message -notmatch '(?i)valid password') { $script:VaultOpenNote = $message; return }
            if ($vaultTry -ge 3) { $script:VaultOpenResult = 'WrongPassword'; return }
            Write-Host ('  The vault password was not accepted (try {0} of 3). It is the password of the VAULT, not of a device. Try again.' -f $vaultTry) -ForegroundColor Yellow
        }
    }
}

function Invoke-VaultCheck {
    # Vault menu, choice 1. Reads only: opens the vault and says, for each saved login the device list needs, whether
    # the vault holds it. Shows names and types, never a user name or a password.
    param([Parameter(Mandatory = $true)]$Overview, [AllowNull()][object[]]$Need = @())
    Write-Host ''
    if (-not $Overview.Registered) {
        Write-Host ("  The vault '{0}' is not registered for this Windows account, so there is nothing to open. Choice 2 creates it." -f $Overview.VaultName) -ForegroundColor Yellow
        return
    }
    Write-Host ("  Opening the vault '{0}'. It asks for the vault password if it is locked. Nothing is changed." -f $Overview.VaultName)
    $entries = @(Get-VaultEntry -VaultName ([string]$Overview.VaultName))
    if ($script:VaultOpenResult -ceq 'WrongPassword') {
        Write-Host '  The vault did not open: the password was not accepted three times.' -ForegroundColor Red
        Write-Host '  A lost vault password cannot be recovered. If it is lost, choose [V] again and then 2: that erases the vault and starts a new one.' -ForegroundColor Yellow
        return
    }
    if ($script:VaultOpenResult -cne 'Opened') {
        Write-Host ('  The vault could not be read: {0}' -f $script:VaultOpenNote) -ForegroundColor Red
        return
    }
    Write-Host ('  The vault opened. Entries in it: {0}.' -f $entries.Count) -ForegroundColor Green
    $missing = 0
    $usedNames = [System.Collections.Generic.List[string]]::new()
    foreach ($one in @($Need)) {
        $usedNames.Add(([string]$one.SecretName).ToLowerInvariant())
        $entry = @($entries | Where-Object { [string]$_.Name -ieq [string]$one.SecretName })
        $users = '{0} device(s)' -f @($one.Devices).Count
        if ($entry.Count -eq 0) {
            $missing++
            if ([string]$one.Kind -ceq 'login') {
                $fix = 'store it with [L]'
                if (([string]$one.AskDevice).Length -gt 0) { $fix = 'store it with [L] and {0}' -f $one.AskDevice }
                Write-Host ('    {0}: MISSING, needed by {1}; {2}' -f $one.SecretName, $users, $fix) -ForegroundColor Yellow
            } else {
                Write-Host ('    {0}: MISSING, an enable secret needed by {1}; this menu does not store enable secrets' -f $one.SecretName, $users) -ForegroundColor Yellow
            }
        } elseif (([string]$one.Kind -ceq 'login') -and ([string]$entry[0].Type -cne 'PSCredential')) {
            $missing++
            Write-Host ('    {0}: in the vault as {1}, but the tool needs a user name and password there (PSCredential); needed by {2}' -f $one.SecretName, $entry[0].Type, $users) -ForegroundColor Yellow
        } else {
            Write-Host ('    {0}: in the vault ({1}), needed by {2}' -f $one.SecretName, $entry[0].Type, $users) -ForegroundColor Green
        }
    }
    $unused = @($entries | Where-Object { -not $usedNames.Contains(([string]$_.Name).ToLowerInvariant()) } | ForEach-Object { [string]$_.Name })
    if ($unused.Count -gt 0) { Write-Host ('  Also in the vault, not used by the device list: {0}' -f ($unused -join ', ')) }
    if (@($Need).Count -eq 0) { Write-Host '  The device list names no saved login yet.' }
    elseif ($missing -eq 0) { Write-Host '  Every saved login the device list needs is there.' -ForegroundColor Green }
    else { Write-Host ('  {0} of {1} saved login(s) the device list needs cannot be used as they are.' -f $missing, @($Need).Count) -ForegroundColor Yellow }
}

function Invoke-VaultRefill {
    # After the setup script has run from the vault menu: asks for every login the device list needs that the vault
    # does not hold. Opens the vault once for that; it asks for the vault password, after an erase the NEW one.
    # An enable secret is only named: this menu does not store those. Call it as a plain statement.
    param([Parameter(Mandatory = $true)][string]$VaultName, [AllowNull()][object[]]$Need = @())
    if (@($Need).Count -eq 0) { return }
    Write-Host ''
    Write-Host ("  Looking for the logins the device list needs. Opening the vault '{0}': it asks for the vault password (after an erase, the new one)." -f $VaultName)
    $entries = @(Get-VaultEntry -VaultName $VaultName)
    if ($script:VaultOpenResult -cne 'Opened') {
        $why = 'the vault password was not accepted three times'
        if ($script:VaultOpenResult -cne 'WrongPassword') { $why = $script:VaultOpenNote }
        Write-Host ('  The vault could not be opened ({0}), so the logins were not asked for.' -f $why) -ForegroundColor Yellow
        Write-Host '  Choose [V] and 1 to see which logins are missing, and [L] to store one.' -ForegroundColor Yellow
        return
    }
    $missing = [System.Collections.Generic.List[object]]::new()
    $wrongType = 0
    foreach ($one in @($Need)) {
        $wanted = [string]$one.SecretName
        $entry = @($entries | Where-Object { [string]$_.Name -ieq $wanted })
        if ($entry.Count -eq 0) { $missing.Add($one); continue }
        if (([string]$one.Kind -ceq 'login') -and ([string]$entry[0].Type -cne 'PSCredential')) {
            $wrongType++
            Write-Host ("  '{0}' is in the vault as {1}, but the tool needs a user name and password there. This menu never replaces a stored entry: see ""For administrators"" in docs/user-guide.md." -f $one.SecretName, $entry[0].Type) -ForegroundColor Yellow
        }
    }
    if ($missing.Count -eq 0) {
        if ($wrongType -eq 0) { Write-Host '  The vault holds every login the device list needs.' -ForegroundColor Green }
        return
    }
    Write-Host ('  Still missing in the vault: {0}. You are asked for each one now; Enter at a user name skips it.' -f (Format-VaultNeed -Need $missing)) -ForegroundColor Yellow
    foreach ($one in $missing) {
        if ([string]$one.Kind -cne 'login') {
            Write-Host ("  '{0}' is an enable secret. This menu does not store enable secrets: enter it by hand, as before." -f $one.SecretName) -ForegroundColor Yellow
            continue
        }
        if (([string]$one.AskDevice).Length -eq 0) {
            Write-Host ("  '{0}' is used only by devices without an address. Store it with [L] once such a device has one." -f $one.SecretName) -ForegroundColor Yellow
            continue
        }
        Invoke-StoreDeviceLogin -SecretName ([string]$one.SecretName) -DeviceName ([string]$one.AskDevice) -Address ([string]$one.AskAddress) -NewName $false
        if ($script:InputEnded) { return }
    }
}

function Invoke-VaultReset {
    # Vault menu, choice 2: the vault password is forgotten or lost, or this Windows account has no vault yet.
    # This function erases nothing itself and has no code that could. It starts Initialize-PSCatTools.ps1, the second
    # part of the setup. That script lists the vault(s) of the account and asks u or d; for d it asks for DELETE to be
    # typed, and only then erases the store, creates a new vault with a new password and stores one device login.
    # Erasing is never passed as a parameter. Back here, the other logins the device list needs are asked for.
    # Sets $script:VaultResetResult to NotStarted, Stopped, Done or Failed.
    # Call it as a plain statement: the script it starts writes straight to the console.
    param([Parameter(Mandatory = $true)]$Overview, [AllowNull()][object[]]$Views = @())
    $script:VaultResetResult = 'NotStarted'
    $vaultName = [string]$Overview.VaultName
    Write-Host ''
    if ($Overview.Registered) { Write-Host '  ERASE THE VAULT AND START NEW' -ForegroundColor Cyan }
    else { Write-Host '  CREATE THE VAULT' -ForegroundColor Cyan }
    if ($Overview.Registered -and ([string]$Overview.ModuleName -cne 'Microsoft.PowerShell.SecretStore')) {
        Write-Host ("  '{0}' is a vault of another kind (module {1}). This menu resets a SecretStore vault only; use that module's own tools." -f $vaultName, $Overview.ModuleName) -ForegroundColor Yellow
        return
    }
    $toolFolder = [System.IO.Path]::GetDirectoryName($script:ToolPath)
    $initializePath = [System.IO.Path]::Combine($toolFolder, 'Initialize-PSCatTools.ps1')
    if (-not [System.IO.File]::Exists($initializePath)) {
        Write-Host '  Initialize-PSCatTools.ps1 is not in the folder of this script, so this cannot be done from here. Unpack the whole PSCatTools zip into one folder.' -ForegroundColor Yellow
        return
    }
    $trim = [char[]]@('\', '/')
    $configIsHere = [string]::Equals([System.IO.Path]::GetFullPath($script:ConfigDir).TrimEnd($trim), [System.IO.Path]::GetFullPath($toolFolder).TrimEnd($trim), [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $configIsHere) {
        Write-Host '  The settings files of this menu are not in the folder of the scripts (-ConfigPath). The setup script works only on settings files next to it.' -ForegroundColor Yellow
        Write-Host '  Start the menu from the folder that holds settings.json, without -ConfigPath, and choose [V] again.' -ForegroundColor Yellow
        return
    }
    $missingModules = @(Get-MissingSetupModule)
    if ($missingModules.Count -gt 0) {
        Write-Host ('  The PowerShell modules the tool needs are not all installed: {0}. Run .\Setup-PSCatTools.ps1 first.' -f ($missingModules -join ', ')) -ForegroundColor Yellow
        return
    }
    if ($vaultName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_\-]{0,63}\z') {
        Write-Host ("  The vault name in settings.json ('{0}') is not one the setup script takes (letters, digits, underscore and hyphen). Nothing was started." -f $vaultName) -ForegroundColor Yellow
        return
    }
    $need = @(Get-VaultNeed -Views $Views)
    $device = Select-VaultSetupDevice -Views $Views
    $firstLogin = ''
    if ($null -ne $device) { $firstLogin = [string](Get-Prop -Object $device -Name 'CredentialSecretName') }
    $later = @($need | Where-Object { [string]$_.SecretName -ine $firstLogin })
    if ($Overview.Registered) {
        Write-Host '  A vault whose password is lost cannot be opened or repaired. The only way on is to erase it and to enter the logins again.'
        Write-Host '  What happens when you go on:'
        Write-Host '    1. The second part of the setup starts (Initialize-PSCatTools.ps1). It lists the vault of this Windows account and asks: u or d.'
        Write-Host '       Answer d, then type DELETE. Until then nothing is erased; Enter at either question stops it with nothing changed.'
        Write-Host '    2. It erases EVERY login and secret this Windows account keeps in that store, also those of other scripts' -ForegroundColor Red
        Write-Host '       and of other copies of this tool. This cannot be undone.' -ForegroundColor Red
        Write-Host '    3. You choose a new vault password. Record it in a password manager.'
        $next = 4
    } else {
        Write-Host ("  This Windows account has no vault named '{0}', so no device login can be read." -f $vaultName)
        Write-Host '  What happens when you go on:'
        Write-Host '    1. The second part of the setup starts (Initialize-PSCatTools.ps1) and registers that name for this account.'
        if (@($Overview.SameStore).Count -gt 0) {
            Write-Host ('       The account has a vault under another name ({0}), so the setup asks: u or d.' -f (@($Overview.SameStore) -join ', '))
            Write-Host '       u uses that store and its password; the logins in it are kept.'
            Write-Host '       d, and then DELETE, erases EVERY login and secret this Windows account keeps in that store, also those of' -ForegroundColor Red
            Write-Host '       other scripts and of other copies of this tool, and removes those vault names. This cannot be undone.' -ForegroundColor Red
            Write-Host '    2. With u you enter the vault password that store has; with d you choose a new one. Record it in a password manager.'
        } else {
            Write-Host '    2. You choose the vault password, or enter the one the store of this account already has. Record it in a password manager.'
        }
        $next = 3
    }
    if ($null -ne $device) { Write-Host ("    {0}. It asks for the login '{1}' (used by {2}), unless the vault already holds it." -f $next, $firstLogin, (Get-Prop -Object $device -Name 'Name')) }
    else { Write-Host ('    {0}. It asks which device is meant (or for a first device) and for its login.' -f $next) }
    if ($later.Count -gt 0) { Write-Host ('    {0}. Back in this menu you are asked for the other login(s) the list needs: {1}.' -f ($next + 1), (Format-VaultNeed -Need $later)) }
    else { Write-Host ('    {0}. Back in this menu the vault is checked for the logins the list needs.' -f ($next + 1)) }
    if ($Overview.Registered) {
        Write-Host ('  Lost with the vault: {0}, and whatever else the store holds.' -f (Format-VaultNeed -Need $need)) -ForegroundColor Red
        if (@($Overview.SameStore).Count -gt 0) { Write-Host ('  The other vault names of that store are removed as well: {0}.' -f (@($Overview.SameStore) -join ', ')) -ForegroundColor Red }
    }
    if ($Overview.Registered -or (@($Overview.SameStore).Count -gt 0)) {
        Write-Host '  After an erase, a vault password saved for a nightly task stops working and has to be saved again (Save-PSCatToolsVaultPassword.ps1 -Force).' -ForegroundColor Yellow
    }
    Write-Host '  Not touched: the backups and reports, and the trusted SSH host keys. No device is contacted.'
    Write-Host '  settings.json and inventory.json are changed only where a value is missing or still a <PLACEHOLDER> (an entry with such an address is switched off);'
    Write-Host '  on an empty list the first device you name is added. A copy of each file is saved first.'
    if ($script:PlanOnly) { Write-Host '  -WhatIf: the setup script will only show what it would do.' -ForegroundColor Yellow }
    $go = $false
    try { $go = Read-YesNo -Prompt '  Start the setup script now' -Default $false } catch { $go = $false }
    if (-not $go) {
        Write-Host '  Nothing was started and nothing was erased.'
        return
    }
    $arguments = @('-NoProfile', '-File', $initializePath, '-ConfigPath', $script:ConfigDir, '-VaultName', $vaultName)
    if ($null -ne $device) { $arguments += @('-DeviceName', [string](Get-Prop -Object $device -Name 'Name')) }
    if ($script:PlanOnly) { $arguments += '-WhatIf' }
    $code = -2
    try {
        & $script:PwshPath @arguments
        $code = $LASTEXITCODE
    } catch {
        Write-Host ('  The setup script could not be started: {0}' -f $_.Exception.Message) -ForegroundColor Red
    }
    Write-Host ''
    if ($code -eq 0) {
        $script:VaultResetResult = 'Done'
        Write-Host '  Back in the menu. The setup script reported no failure.' -ForegroundColor Green
    } elseif ($code -eq 2) {
        $script:VaultResetResult = 'Stopped'
        Write-Host '  Back in the menu. The setup script stopped at a question and changed nothing: nothing was erased.' -ForegroundColor Yellow
        return
    } elseif ($code -eq -2) {
        Write-Host '  Back in the menu. The setup script was not run.' -ForegroundColor Yellow
        return
    } else {
        $script:VaultResetResult = 'Failed'
        Write-Host ('  Back in the menu. The setup script did not finish (exit code {0}); what it printed above and its log file say what was done.' -f $code) -ForegroundColor Yellow
        Write-Host '  Choose [V] and 1 to see what the vault holds now.' -ForegroundColor Yellow
        return
    }
    if ($script:PlanOnly) { return }
    Invoke-VaultRefill -VaultName $vaultName -Need $need
    if ($Overview.Registered -or (@($Overview.SameStore).Count -gt 0)) {
        Write-Host ''
        Write-Host '  If a nightly task runs this copy and the vault was erased, save the new vault password for it:' -ForegroundColor Yellow
        Write-Host '    pwsh -NoProfile -File .\Save-PSCatToolsVaultPassword.ps1 -Force   (see section 9.7 of docs/user-guide.md)' -ForegroundColor Yellow
    }
}

function Invoke-VaultMenu {
    # Menu option V. Shows which vault this copy uses and which saved logins the device list needs; nothing is opened
    # for that. Then offers: 1 = check that the vault opens and holds those logins (reads only), 2 = erase the vault
    # and start new, for a vault password that is forgotten or lost (or create the vault when the account has none).
    # Call it as a plain statement.
    param([Parameter(Mandatory = $true)]$State)
    Write-Host ''
    Write-Host 'VAULT (the password-protected store on this PC that keeps the device logins)' -ForegroundColor Cyan
    $overview = Get-VaultOverview
    if (([string]$overview.Problem).Length -gt 0) {
        Write-Host ('  {0}' -f $overview.Problem) -ForegroundColor Yellow
        return
    }
    $views = @($State.Views)
    $need = @(Get-VaultNeed -Views $views)
    Write-Host ('  It belongs to the Windows account {0} on this PC, not to this copy of the tool.' -f [System.Environment]::UserName)
    if ($overview.Registered) { Write-Host ("  Vault this copy uses: '{0}' (settings.json), registered for this account, module {1}" -f $overview.VaultName, $overview.ModuleName) }
    else { Write-Host ("  Vault this copy uses: '{0}' (settings.json), NOT registered for this account: no device login can be read" -f $overview.VaultName) -ForegroundColor Yellow }
    if (@($overview.SameStore).Count -gt 0) { Write-Host ('  Other names for the same store and password: {0}' -f (@($overview.SameStore) -join ', ')) }
    if (@($overview.OtherKind).Count -gt 0) { Write-Host ('  Vaults of another kind, never touched here: {0}' -f @($overview.OtherKind).Count) }
    Write-Host '  Saved logins the device list needs:'
    if ($need.Count -eq 0) { Write-Host '    (none: no device on the list names a saved login yet)' }
    foreach ($one in $need) {
        $kind = ''
        if ([string]$one.Kind -cne 'login') { $kind = ' (enable secret)' }
        Write-Host ('    {0}{1}: {2}' -f $one.SecretName, $kind, (@($one.Devices) -join ', '))
    }
    Write-Host ''
    Write-Host '    1) Check that the vault opens and holds these logins (asks for the vault password; shows names only)'
    if ($overview.Registered) { Write-Host '    2) The vault password is forgotten or lost: erase the vault and start new' }
    else { Write-Host '    2) Create the vault for this account' }
    $answer = Read-Text -Prompt '  Number (Enter = back)'
    if ($script:InputEnded -or ($answer.Length -eq 0)) { return }
    if ($answer -ceq '1') { Invoke-VaultCheck -Overview $overview -Need $need }
    elseif ($answer -ceq '2') { Invoke-VaultReset -Overview $overview -Views $views }
    else { Write-Host ("  '{0}' is neither 1 nor 2. Nothing was done." -f $answer) -ForegroundColor Yellow }
}

#endregion Menu actions

#region Main

if ([string]::IsNullOrEmpty($PSScriptRoot)) {
    Write-Host 'Run this script from its file, for example: .\Manage-PSCatToolsDevices.ps1 -WhatIf' -ForegroundColor Red
    exit 1
}
$script:ConfigDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
if ($script:ConfigDir.Length -gt 3) { $script:ConfigDir = $script:ConfigDir.TrimEnd([char[]]@('\', '/')) }
if (-not [System.IO.Directory]::Exists($script:ConfigDir)) {
    Write-Host ('ConfigPath folder not found: {0}' -f $script:ConfigDir) -ForegroundColor Red
    exit 1
}
$script:InventoryPath  = [System.IO.Path]::Combine($script:ConfigDir, 'inventory.json')
$script:ActivitiesPath = [System.IO.Path]::Combine($script:ConfigDir, 'activities.json')
$script:ToolPath       = [System.IO.Path]::Combine($PSScriptRoot, 'Invoke-PSCatToolsReadOnly.ps1')
$script:HostsFile      = [System.IO.Path]::Combine($HOME, '.poshssh', 'hosts.json')
$currentProcessPath    = [string](Get-Process -Id $PID).Path
if (-not [string]::IsNullOrEmpty($currentProcessPath)) { $script:PwshPath = $currentProcessPath }

# First start: offer the second part of the setup when the two settings files still hold placeholders it can fill, or
# when they are filled but this Windows account has no modules or no vault yet. A file that cannot be read is not
# treated as "first start" (the checks further down report it). The offer is made only for settings files that sit
# next to the scripts, because that is the only layout the second part works on.
$firstRunReasons = @()
$firstVaultName = ''
$configIsHere = [string]::Equals([System.IO.Path]::GetFullPath($script:ConfigDir).TrimEnd([char[]]@('\', '/')), [System.IO.Path]::GetFullPath($PSScriptRoot).TrimEnd([char[]]@('\', '/')), [System.StringComparison]::OrdinalIgnoreCase)
if ($configIsHere) {
    try {
        $firstSettings = ConvertFrom-Json -InputObject (Get-Content -LiteralPath ([System.IO.Path]::Combine($script:ConfigDir, 'settings.json')) -Raw -ErrorAction Stop) -DateKind String -ErrorAction Stop
        $firstInventory = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $script:InventoryPath -Raw -ErrorAction Stop) -DateKind String -ErrorAction Stop
        $firstVaultName = [string](Get-Prop -Object $firstSettings -Name 'SecretVaultName')
        $firstRunReasons = @(Get-FirstRunReason -Settings $firstSettings -Inventory $firstInventory)
        if ($firstRunReasons.Count -eq 0) { $firstRunReasons = @(Get-AccountSetupReason -VaultName $firstVaultName) }
    } catch {
        $firstRunReasons = @()
    }
}
if ($firstRunReasons.Count -gt 0) {
    Invoke-FirstRunSetup -Reason $firstRunReasons -VaultName $firstVaultName
    if ($script:FirstRunResult -eq 'Exit') { exit 1 }
}

try {
    # Shared helpers (path expansion and checks). The module only reads; it sits next to this script.
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    $platformProblem = Read-PlatformList -ToolRoot $PSScriptRoot -ConfigPath $script:ConfigDir
    $waiting = @($script:Platforms | Where-Object { ([string]$_.State -ceq 'NotApproved') -or ([string]$_.State -ceq 'Changed') })
    if ($waiting.Count -gt 0) { Write-Host ('Note: {0} platform file(s) of your own are not approved ({1}). Devices of these platforms fail until you approve the file with [W].' -f $waiting.Count, (@($waiting | ForEach-Object { [string]$_.Name }) -join ', ')) -ForegroundColor Yellow }
    if ($platformProblem.Length -gt 0) { Write-Host ('Note: the platform files could not be used ({0}). Adding a device and changing a platform are off.' -f $platformProblem) -ForegroundColor Yellow }
    if (-not (Get-Module -Name 'Posh-SSH')) { Import-Module -Name 'Posh-SSH' -MinimumVersion '4.0.0' -ErrorAction Stop }
    $loadedModule = Get-Module -Name 'Posh-SSH' | Select-Object -First 1
    if (($null -ne $loadedModule) -and ($loadedModule.Version -ge [version]'4.0.0')) {
        $script:PoshSshReady = $true
    } else {
        $script:PoshSshNote = 'the Posh-SSH module loaded in this session is older than 4.0.0'
    }
} catch {
    $script:PoshSshNote = $_.Exception.Message
}
if (-not $script:PoshSshReady) {
    Write-Host ('Note: Posh-SSH 4.0.0 or later is not available ({0}). The host-key column and the Trust action are off.' -f $script:PoshSshNote) -ForegroundColor Yellow
}

Write-Host 'Checking the current configuration with the tool''s offline pre-flight (-ValidateOnly) ...'
Invoke-ToolValidateOnly
$script:BaselineExit = $script:ValidateExit
$listIsEmpty = $false
try { $listIsEmpty = (@((Read-InventoryState).Views).Count -eq 0) } catch { $listIsEmpty = $false }
if ($listIsEmpty -and ($script:BaselineExit -eq 3)) {
    Write-Host 'Note: the list has no device yet. If the pre-flight says above that no enabled device matches, that is the reason: add your first device with [A].' -ForegroundColor Yellow
}
if ($script:BaselineExit -eq -1) {
    Write-Host 'Note: Invoke-PSCatToolsReadOnly.ps1 is not in this script''s folder. Pre-flight checks and the Trust action are off.' -ForegroundColor Yellow
} elseif ($script:BaselineExit -eq -2) {
    Write-Host ('Note: the tool pre-flight could not be started: {0}' -f (@($script:ValidateOutput) -join ' ')) -ForegroundColor Yellow
} elseif ($script:BaselineExit -eq 0) {
    Write-Host ('Tool pre-flight before any change (-ValidateOnly): exit 0. {0}' -f (Get-PreflightSummary))
} else {
    Write-Host ('Tool pre-flight before any change (-ValidateOnly): exit {0} ({1}).' -f $script:BaselineExit, (Get-ExitMeaning -Code $script:BaselineExit)) -ForegroundColor Yellow
}

# Right after a finished first-time setup: the question [A] asks for a device added later, for the one device the setup
# dealt with. A list that came with more devices (files copied to a new PC or a new account) gets one line, not a question each.
if ($script:FirstRunDone -and $script:PoshSshReady) {
    try {
        $firstViews = @(@((Read-InventoryState).Views) | Where-Object { $_.Enabled })
        if ($firstViews.Count -eq 1) {
            $firstView = $firstViews[0]
            $firstTrust = Get-TrustStatus -View $firstView
            if ($firstTrust -ceq 'yes') {
                Write-Host ''
                Write-Host ('The SSH host key of {0} ({1}) is already trusted for this Windows account, from an earlier setup. [T] shows it and compares it with what the device offers now.' -f $firstView.Name, $firstView.Address)
            } elseif ($firstTrust -ceq 'no') {
                Write-Host ''
                if (Read-YesNo -Prompt ('Trust the SSH host key of {0} ({1}) now (no backup is run)' -f $firstView.Name, $firstView.Address) -Default $false) {
                    Invoke-TrustFlow -View $firstView -KeyOnly $true
                }
            }
        } elseif ($firstViews.Count -gt 1) {
            $firstUntrusted = @($firstViews | Where-Object { (Get-TrustStatus -View $_) -ceq 'no' })
            if ($firstUntrusted.Count -gt 0) {
                Write-Host ''
                Write-Host ('{0} of {1} devices have no trusted SSH host key for this Windows account yet. Trust each one with [T]; [N] names them before it runs.' -f $firstUntrusted.Count, $firstViews.Count) -ForegroundColor Yellow
            }
        }
    } catch {
        Write-Host ('Note: the host key of the first device could not be offered for trusting: {0}. Use [T].' -f $_.Exception.Message) -ForegroundColor Yellow
    }
}

# The window is cleared only for a person at a console: never with -KeepScreen, and never when input or output is redirected.
try {
    $script:ScreenClearable = Test-ScreenClearable -KeepScreen ([bool]$KeepScreen) -InputRedirected ([Console]::IsInputRedirected) -OutputRedirected ([Console]::IsOutputRedirected)
} catch {
    $script:ScreenClearable = $false
}

$exitCode = 0
$done = $false
$actionDone = $false   # becomes $true when the first action of this session has ended
while (-not $done) {
    $state = $null
    try {
        $state = Read-InventoryState
    } catch {
        Write-Host ('ERROR: {0}' -f $_.Exception.Message) -ForegroundColor Red
        $exitCode = 1
        break
    }
    Show-Inventory -State $state
    $choice = ''
    try {
        $choice = (Read-Text -Prompt 'Choice').ToUpperInvariant()
    } catch {
        Write-Host ('ERROR: no input is available ({0}). This script needs an interactive console.' -f $_.Exception.Message) -ForegroundColor Red
        $exitCode = 1
        break
    }
    if ($script:InputEnded -or ($choice -eq 'Q')) {
        $done = $true
        continue
    }
    try {
        if ($choice -eq 'A') {
            Invoke-AddDevice -State $state
        } elseif ($choice -eq 'E') {
            Invoke-EditDevice -State $state
        } elseif ($choice -eq 'T') {
            Invoke-TrustDevice -State $state
        } elseif ($choice -eq 'L') {
            Invoke-DeviceLogin -State $state
        } elseif ($choice -eq 'R') {
            Invoke-RemoveDevice -State $state
        } elseif ($choice -eq 'B') {
            Invoke-ZipBackup
        } elseif ($choice -eq 'N') {
            Invoke-RunBackupNow -State $state
        } elseif ($choice -eq 'O') {
            Invoke-OpenLastReport
        } elseif ($choice -eq 'S') {
            Show-LastRun
        } elseif ($choice -eq 'D') {
            Invoke-Doctor
        } elseif ($choice -eq 'P') {
            Invoke-ChangeDataFolder
        } elseif ($choice -eq 'C') {
            Invoke-ConfigAudit
        } elseif ($choice -eq 'F') {
            Invoke-FindInConfigs
        } elseif ($choice -eq 'X') {
            Invoke-OneOffCommand -State $state
        } elseif ($choice -eq 'W') {
            Invoke-PlatformMenu
        } elseif ($choice -eq 'V') {
            Invoke-VaultMenu -State $state
        } elseif ($choice.Length -gt 0) {
            Write-Host '  Unknown choice.' -ForegroundColor Yellow
        }
    } catch {
        Write-Host ('ERROR: {0}' -f $_.Exception.Message) -ForegroundColor Red
        Write-Host '  The action was stopped. inventory.json is read again from disk before the next action.'
    }
    if ($script:InputEnded) { $done = $true; continue }
    # Back to the menu: after an action, wait for Enter and clear the window; after an empty choice, just clear it,
    # but not before the first action has run (the lines printed at start stay until then).
    $returnMode = Get-MenuReturnMode -Choice $choice -ActionDone $actionDone
    if ($returnMode -cne 'None') { Complete-MenuAction -Clearable $script:ScreenClearable -Wait ($returnMode -ceq 'Wait') }
    if ($choice.Length -gt 0) { $actionDone = $true }
    if ($script:InputEnded) { $done = $true }
}
exit $exitCode

#endregion Main
