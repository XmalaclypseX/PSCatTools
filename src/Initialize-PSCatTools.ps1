# CHANGE ACTION — first-time setup, part 2: creates data folders, registers a SecretStore vault, stores one device credential, edits settings.json and inventory.json (with backups); writes a log file next to this script. Installs nothing. IRREVERSIBLE only if you choose it and type DELETE: erases every secret in this Windows account's SecretStore (Reset-SecretStore) and removes its vault names (Unregister-SecretVault).
#Requires -Version 7.6
<#
.SYNOPSIS
    CHANGE PHASE - first-time setup, part 2: data folders, vault, first device and its login. The menu starts it for you.

.DESCRIPTION
    Setup-PSCatTools.ps1 takes care of the PowerShell modules. This script does the rest of the first-time setup on
    a Windows PC. It installs nothing and never connects to a network device. You do not have to start it yourself:
    Manage-PSCatToolsDevices.ps1 (the menu) offers to run it the first time it is started. It can also be run directly.

    The screen shows plain text about each step and what was changed. Every detail row (what was checked, what was
    skipped, the planned values) goes to a log file next to this script: Initialize-PSCatTools-<date>-<time>.log.
    No password, login name or other secret is written to the log.

    Steps (each one checks first and is skipped when the PC is already in the desired state, so a re-run is safe;
    after a rename, name the entry by its new name in -DeviceName):
      1. Checks and questions. Nothing is changed in this step, and it runs in this order:
         a) Windows, PowerShell 7.6+, the five tool files (settings.json, inventory.json, activities.json,
            Invoke-PSCatToolsReadOnly.ps1, Manage-PSCatToolsDevices.ps1) and who you are (with a warning when elevated).
            settings.json and inventory.json are read. The setup stops here with exit code 1 when one of them is not
            valid JSON; when inventory.json has no entry, an entry without a Name, or two entries with the same Name;
            when -DeviceName is not one of the entries; or when the entry named by -DeviceName has no Address value
            or an empty one (this setup fills in only a value that still holds a <PLACEHOLDER>).
         b) The three modules (Posh-SSH 4.0.0, Microsoft.PowerShell.SecretManagement 1.1.2,
            Microsoft.PowerShell.SecretStore 1.0.6, or later). If one is missing the script stops with exit code 1
            and tells you to run Setup-PSCatTools.ps1 first. This script changed nothing.
         c) An existing vault: when this Windows account already has one or more SecretStore vaults, they are listed
            and you choose. All SecretStore vault names of an account share ONE store and ONE password.
              u = use it. Step 4 asks for the existing vault password.
              d = delete and start new. You then have to type DELETE (capitals). Only after that, in step 3, the
                  store is reset: EVERY secret this account keeps in the SecretStore is erased, also those that
                  other scripts or other copies of this tool stored, and a new password is created. This cannot be
                  undone. The settings of the store (authentication, password timeout, prompting) go back to
                  their defaults as well, so other scripts that rely on these secrets or settings stop working.
                  Then every SecretStore vault name of the account is removed, and only -VaultName is
                  registered again. Vaults of other kinds are never touched: a name whose removal would also
                  remove one of them stays, with a note. If the setup fails or is interrupted after this point,
                  the old secrets still count as erased.
            Enter, five unusable answers, anything other than DELETE, or a session that cannot ask, stops the setup
            with exit code 2; this script has changed nothing. -ExistingVault Use answers u without the question
            (leave it out to be asked). There is no parameter that answers d. Under -WhatIf the vault list is not read and nothing is asked.
         d) Your first device. inventory.json comes without any switch. Then the script asks for the platform
            (-Platform), the name (-NewDeviceName) and the address (-DeviceAddress) of your first device, each only if
            it was not given as a parameter, and step 5 adds the switch to the list and to the first group of the
            file. Enter or five unusable answers stop the setup with exit code 2; nothing has been changed.
            When inventory.json already has entries, the rest of this paragraph applies instead.
            Which switch: asked only for what was not given as a parameter. Without -DeviceName the entries of
            inventory.json are listed and you choose one by number or name; if that entry is one of the samples and
            has no address yet, you are then asked for the name of your switch (see -NewDeviceName), and the entry and the
            groups that list it get that name in step 5. Without -DeviceAddress you are asked for
            the address, unless the chosen entry already has one: this setup never changes an address that is already
            there, so nothing is asked, and for such an entry the changes start right after the entry is chosen. An
            address that is already there and that the tool itself would refuse stops the setup with exit code 1.
            A typed address is checked more strictly than the parameter, because the changes start right after it:
            an answer made of digits and dots, or one that starts with three numbers and dots, must be a complete
            IPv4 address (four numbers from 0 to 255, no leading zeros); a part between two dots must not be empty or
            start or end with a hyphen; and the words y, yes, n, no, q, quit, exit, stop and cancel are refused. A
            switch whose real name is refused by these extra rules can be given with -DeviceAddress.
            Enter at any of these questions, five answers in a row that cannot be used, or a session that cannot ask, stops
            the setup with exit code 2. This script has changed nothing. A chosen entry without an Address value, or
            with an empty one, stops the setup with exit code 1, as in a). A chosen entry that is switched off
            (Enabled=false) gets a WARN row: this setup does not switch an entry on.
         e) The edits of settings.json and inventory.json are planned and verified in memory.
      2. Data folders: <DataRoot>, <DataRoot>\Backups, <DataRoot>\Output, <DataRoot>\Logs. This is the first change.
      3. SecretStore vault: registers vault -VaultName (module Microsoft.PowerShell.SecretStore). It does not
         pass -DefaultVault, so it never changes an existing default vault. (After the answer d in step 1c the
         removed vault names are gone, and with them the mark of a default vault if one of them had it.) The SecretStore keeps its defaults
         (Password authentication, Prompt interaction, 900 s timeout); this script only reads and reports them.
      4. Device credential: prompts for the device account (Get-Credential) and stores it as secret
         -CredentialSecretName in the vault. The first vault access also prompts you to CREATE the SecretStore password
         (twice). Nothing secret is ever a parameter, printed, logged or written to a file.
      5. settings.json and inventory.json: fills the placeholders (vault name, the three data roots, the device
         address, the device credential secret name) and a credential secret name that is empty. Any other value is
         never overwritten (a WARN
         is shown instead), with THREE documented exceptions. When the list of switches is empty, the first device is
         added to it and to the first group (step 1d). The entry gets a new Name, in its own line and in every
         group that lists it, when -NewDeviceName was given or the name was asked for (step 1d). And any OTHER device that is Enabled but still has a placeholder
         Address is set to Enabled=false, because the tool's validation rejects an enabled device with an unreplaced
         placeholder. Both files are parsed, changed in memory and verified FIRST (before any password or
         credential prompt); the files are written last. The files are re-serialized (indentation changes); a
         before/after value comparison must show exactly the intended changes or nothing is written. A
         .pre-setup-<timestamp> backup is made before each write. JSON comments are not supported (the file is left alone).

    -WhatIf: shows every change that would be made; makes none; never loads, unlocks or inspects the vault or the vault
    registry (no password prompts). Config edits are fully planned and verified in memory, so -WhatIf shows the exact values.
    The questions about the switch are still asked wherever step 1d would ask them, because the plan cannot be shown
    without the answers; answering them changes nothing.
    Exit code: 0 = no step failed, 1 = at least one step failed, 2 = stopped at one of the questions of step 1
    (nothing entered, no usable answer in five tries, or the session could not ask); this script changed nothing.

    Tested floor: PowerShell 7.6 on Windows. Run with -WhatIf first.

.PARAMETER DeviceAddress
    IPv4 address or host name of the first device (written to the device entry in inventory.json). IPv6 literals are not accepted.
    Optional: left out, the script asks for it, unless the chosen entry already has an address.
    An address that is already in the entry is never changed, with or without this parameter (when this parameter
    differs from it, a WARN row says so).

.PARAMETER DeviceName
    Name of a device entry that already exists in inventory.json. Its placeholder values, if any, are filled in.
    Optional: left out, the script lists the entries and asks which one is your first device.

.PARAMETER NewDeviceName
    The name the entry gets: the name of your switch. Letters, digits, dot, underscore and hyphen; it starts with a
    letter or digit, does not end with a dot, has at most 64 characters, is not a reserved Windows device name and is
    not the name of another entry. The groups that list the entry are updated with it. Optional: left out, a guided
    run (one without -DeviceName) asks for it when the chosen entry is one of the samples (its name starts with
    SAMPLE-) and has no address yet; every other run leaves the name as it is.

.PARAMETER Platform
    The platform of the first device (a switch or a firewall): the name of one of the platform files in the folder
    'platforms' next to this script. The tool comes with Cisco.IOS (IOS 15.x), Cisco.IOSXE (IOS-XE 16.x or 17.x),
    Cisco.NXOS (Nexus) and PaloAlto.PANOS (Palo Alto firewall).
    Used only when inventory.json has no switch yet and the script creates the first one. Optional: left out, the
    script asks for it. With -Platform, -NewDeviceName and -DeviceAddress nothing about the switch is asked.

.PARAMETER ExistingVault
    Use: when this Windows account already has a SecretStore vault, use it without asking (step 1c). The only value.
    Erasing the store is never done without the typed confirmation.

.PARAMETER VaultName
    SecretManagement vault name. Default: PSCatTools. Must not contain wildcard characters.

.PARAMETER CredentialSecretName
    Secret name for the device account: letters, digits, dot, underscore and hyphen. Without it the setup uses the name
    the chosen entry already has; for a device without one, the name its platform file suggests (PanOS-Cred for a
    firewall, Cisco-IOS-Cred for a Cisco switch).

.PARAMETER ConfigPath
    Folder that holds settings.json, inventory.json, activities.json, Invoke-PSCatToolsReadOnly.ps1 and Manage-PSCatToolsDevices.ps1.
    Default: this script's folder.

.PARAMETER DataRoot
    Parent folder for Backups, Output and Logs. Default: %LOCALAPPDATA%\PSCatTools. Without this parameter settings.json is
    given the text %LOCALAPPDATA%\PSCatTools\... (the tool replaces it at every start, so the folders follow whoever is
    signed in). With it, the path is written exactly as given. Paths already filled in are never changed.

.PARAMETER ReplaceCredential
    Prompt for the device credential again even if the secret already exists (overwrites it).

.EXAMPLE
    .\Initialize-PSCatTools.ps1 -WhatIf
    .\Initialize-PSCatTools.ps1
    Guided: on an empty list the script asks for the platform, the name and the address of your first device.

.EXAMPLE
    .\Initialize-PSCatTools.ps1 -Platform Cisco.IOS -NewDeviceName <NAME> -DeviceAddress <ADDRESS> -WhatIf
    .\Initialize-PSCatTools.ps1 -Platform Cisco.IOS -NewDeviceName <NAME> -DeviceAddress <ADDRESS>
    The same without the questions about the switch. Add -NewDeviceName <NAME> to give the entry the name of the device.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    # Optional: when it is left out, the script asks for it.
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.\-]{0,252}\z')]
    [string]$DeviceAddress,

    # Optional: the name the entry gets (the name of your switch). Left out, a guided run asks for it.
    [ValidatePattern('^[A-Za-z0-9](?:[A-Za-z0-9._\-]{0,62}[A-Za-z0-9_\-])?\z')]
    [string]$NewDeviceName,

    # The platform of the first device, used when inventory.json has no switch yet. Left out, a guided run asks for it.
    # It has to be the name of a platform file in the folder 'platforms'; that is checked before anything is changed.
    [ValidatePattern('^[A-Za-z0-9](?:[A-Za-z0-9._\-]{0,62}[A-Za-z0-9_\-])?\z')]
    [string]$Platform,

    # Use = an existing SecretStore vault of this account is used without the question. Erasing is never a parameter.
    [ValidateSet('Use')]
    [string]$ExistingVault,

    # Optional: when it is left out, the script lists the entries of inventory.json and asks which one it is.
    [ValidatePattern('^[A-Za-z0-9_][A-Za-z0-9._\-]{0,63}\z')]
    [string]$DeviceName,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_\-]{0,63}\z')]
    [string]$VaultName = 'PSCatTools',

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._\-]{0,63}\z')]
    [string]$CredentialSecretName = 'Cisco-IOS-Cred',

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidateNotNullOrEmpty()]
    [string]$DataRoot,

    [switch]$ReplaceCredential
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Rows = [System.Collections.Generic.List[object]]::new()
$script:PlanOnly = $false   # becomes $true when a step was only planned (-WhatIf or declined) and later steps cannot inspect it

$script:LogPath = ''

function Write-SetupLog {
    # One line into the log file (BOM-less UTF-8), with the time in front. Never shown on the screen.
    param([AllowEmptyString()][string]$Text = '', [string]$Kind = 'DETAIL')
    if ($script:LogPath.Length -eq 0) { return }
    $stamp = [datetime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
    $lines = foreach ($line in ($Text -split "`r?`n")) { '{0}  {1,-7} {2}' -f $stamp, $Kind, $line }
    [System.IO.File]::AppendAllText($script:LogPath, (($lines -join [System.Environment]::NewLine) + [System.Environment]::NewLine), [System.Text.UTF8Encoding]::new($false))
}

function Write-Say {
    # Text for the person at the screen. It is also copied into the log, so the log tells the whole story.
    param([AllowEmptyString()][string]$Text = '', [string]$Color = '')
    if ($Color.Length -gt 0) { Write-Host $Text -ForegroundColor $Color } else { Write-Host $Text }
    Write-SetupLog -Text $Text -Kind 'SCREEN'
}

function Test-StepShown {
    # Pure. Is a result row shown on the screen? Every row goes to the log. The screen gets what was changed or would
    # be changed, every warning and failure, what one of the four steps left as it was, the reason for a stop, which
    # switch was chosen and with which address, that other vaults share the store, the reminder to record the vault
    # password, and, under -WhatIf, the planned values.
    param(
        [Parameter(Mandatory = $true)][string]$Step,
        [Parameter(Mandatory = $true)][string]$Item,
        [Parameter(Mandatory = $true)][string]$Result,
        [bool]$PlanMode = $false
    )
    if ($Result -cin @('DONE', 'WOULD', 'WARN', 'FAIL')) { return $true }
    if ($Step -ceq 'Question') { return $true }
    if (($Result -ceq 'SKIP') -and ($Step -cin @('Folders', 'Vault', 'Credential'))) { return $true }
    if ($Item -cin @('SecretStore password', 'First device', 'Other SecretStore vaults', 'Existing vault')) { return $true }
    if ($PlanMode -and ($Step -ceq 'Config') -and ($Result -ceq 'INFO')) { return $true }
    return $false
}

function Add-Step {
    param(
        [Parameter(Mandatory = $true)][string]$Step,
        [Parameter(Mandatory = $true)][string]$Item,
        [Parameter(Mandatory = $true)][ValidateSet('DONE', 'SKIP', 'WOULD', 'WARN', 'FAIL', 'INFO')][string]$Result,
        [string]$Detail = ''
    )
    $script:Rows.Add([pscustomobject]@{ Step = $Step; Item = $Item; Result = $Result; Detail = $Detail })
    Write-SetupLog -Text ('{0} | {1} | {2}' -f $Step, $Item, $Detail) -Kind $Result
    if (Test-StepShown -Step $Step -Item $Item -Result $Result -PlanMode ([bool]$WhatIfPreference)) {
        $color = 'Gray'
        if ($Result -ceq 'DONE') { $color = 'Green' } elseif ($Result -ceq 'WARN') { $color = 'Yellow' } elseif ($Result -ceq 'FAIL') { $color = 'Red' }
        $label = @{ DONE = 'done'; WOULD = 'would'; WARN = 'note'; FAIL = 'FAILED'; INFO = 'info'; SKIP = 'nothing to do' }[$Result]
        Write-Host ('  [{0}] {1}: {2}' -f $label, $Item, $Detail) -ForegroundColor $color
    }
}

function Get-Prop {
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Test-IsPlaceholder {
    param($Value)
    return (($Value -is [string]) -and [regex]::IsMatch($Value, '^<[A-Za-z0-9_]+>\z'))
}

function Get-JsonFlat {
    # Flattens a parsed JSON value into 'path=Type:value' lines, so two parsed documents can be compared exactly.
    param($Node, [Parameter(Mandatory = $true)][string]$Path)
    $rows = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Node) {
        $rows.Add("$Path=<null>")
    } elseif ($Node -is [System.Management.Automation.PSCustomObject]) {
        $properties = @($Node.PSObject.Properties)
        if ($properties.Count -eq 0) { $rows.Add("$Path={}") }
        foreach ($property in $properties) {
            foreach ($row in @(Get-JsonFlat -Node $property.Value -Path "$Path.$($property.Name)")) { $rows.Add([string]$row) }
        }
    } elseif (($Node -is [System.Collections.IList]) -and ($Node -isnot [string])) {
        $items = @($Node)
        if ($items.Count -eq 0) { $rows.Add("$Path=[]") }
        for ($i = 0; $i -lt $items.Count; $i++) {
            foreach ($row in @(Get-JsonFlat -Node $items[$i] -Path "$Path[$i]")) { $rows.Add([string]$row) }
        }
    } else {
        $rows.Add("$Path=$($Node.GetType().Name):$Node")
    }
    return $rows.ToArray()
}

function New-JsonEditPlan {
    # Serializes $Object and proves that ONLY the intended values differ from $OriginalText. Writes nothing.
    # A change is either Path/Old/New (one value replaced) or Text/Removed/Added (something added: the exact lines of the
    # flattened document that go and that come).
    # Returns a plan object, or $null (with a WARN row) when the file cannot be safely re-serialized.
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$OriginalText,
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][object[]]$Change,
        [Parameter(Mandatory = $true)][string]$Label
    )
    if ([regex]::IsMatch($OriginalText, '(?m)^(?:[^"\r\n]|"(?:[^"\\\r\n]|\\.)*")*(?://|/\*)')) {
        Add-Step -Step 'Config' -Item $Label -Result 'WARN' -Detail 'the file appears to contain JSON comments, which re-serializing would drop; NOT changed. Edit the file by hand, or remove the comments and run the setup again.'
        return $null
    }
    $newText = (ConvertTo-Json -InputObject $Object -Depth 20) + "`n"
    $reparsed = ConvertFrom-Json -InputObject $newText -DateKind String
    $before = @(Get-JsonFlat -Node (ConvertFrom-Json -InputObject $OriginalText -DateKind String) -Path '$')
    $after = @(Get-JsonFlat -Node $reparsed -Path '$')
    $expectedRemoved = [System.Collections.Generic.HashSet[string]]::new()
    $expectedAdded = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($c in $Change) {
        if ($null -ne $c.PSObject.Properties['Added']) {
            # a change that adds something: it names the exact lines that go and the exact lines that come
            foreach ($line in @($c.Removed)) { [void]$expectedRemoved.Add([string]$line) }
            foreach ($line in @($c.Added)) { [void]$expectedAdded.Add([string]$line) }
        } else {
            [void]$expectedRemoved.Add("$($c.Path)=$($c.Old.GetType().Name):$($c.Old)")
            [void]$expectedAdded.Add("$($c.Path)=$($c.New.GetType().Name):$($c.New)")
        }
    }
    $beforeSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$before)
    $afterSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$after)
    $removed = @($before | Where-Object { -not $afterSet.Contains($_) })
    $added = @($after | Where-Object { -not $beforeSet.Contains($_) })
    $removedOk = ($removed.Count -eq $expectedRemoved.Count) -and (@($removed | Where-Object { -not $expectedRemoved.Contains($_) }).Count -eq 0)
    $addedOk = ($added.Count -eq $expectedAdded.Count) -and (@($added | Where-Object { -not $expectedAdded.Contains($_) }).Count -eq 0)
    if ((-not $removedOk) -or (-not $addedOk)) {
        throw "$Label : the re-serialized JSON differs from the original in more than the intended values (unexpected removed: $(($removed | Where-Object { -not $expectedRemoved.Contains($_) }) -join ' ; ') | unexpected added: $(($added | Where-Object { -not $expectedAdded.Contains($_) }) -join ' ; ')). Nothing was written."
    }
    foreach ($c in $Change) {
        if ($null -ne $c.PSObject.Properties['Added']) { Add-Step -Step 'Config' -Item $Label -Result 'INFO' -Detail "planned: $($c.Text)" }
        else { Add-Step -Step 'Config' -Item $Label -Result 'INFO' -Detail "planned: $($c.Path): '$($c.Old)' -> '$($c.New)'" }
    }
    return [pscustomobject]@{ Path = $Path; OriginalText = $OriginalText; NewText = $newText; Change = $Change; Label = $Label }
}

function Write-JsonEditPlan {
    # Backs up the file, then writes the validated text (BOM-less UTF-8). Honors -WhatIf / -Confirm.
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)]$Plan)
    if ($PSCmdlet.ShouldProcess($Plan.Path, "Back up to .pre-setup-<timestamp>, then write $($Plan.Change.Count) change(s) ($($Plan.Label))")) {
        if ((Get-Content -LiteralPath $Plan.Path -Raw) -cne $Plan.OriginalText) { throw "$($Plan.Label) changed on disk after it was planned; this file was not written (an earlier file may already have been written, see the table). Re-run the setup." }
        $backup = "$($Plan.Path).pre-setup-" + [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
        [System.IO.File]::Copy($Plan.Path, $backup, $false)
        if ($null -ne [System.IO.FileInfo]::new($Plan.Path).LinkTarget) {
            # A link (to a copy kept elsewhere) is written through, so that it stays a link and its target gets the text.
            # Such a write cannot be made in one step: when it fails, the file may be cut off, and the message says where the copy is.
            try { [System.IO.File]::WriteAllText($Plan.Path, $Plan.NewText, [System.Text.UTF8Encoding]::new($false)) }
            catch { throw "$($Plan.Label) is a link and was written in place; that write failed ($($_.Exception.Message)). The file may be incomplete. Restore it from $backup." }
        } else {
            # Written to a file beside it and moved over the original: the file is the old one or the new one, never half of it.
            $temp = "$($Plan.Path).tmp-" + [guid]::NewGuid().ToString('N')
            try {
                [System.IO.File]::WriteAllText($temp, $Plan.NewText, [System.Text.UTF8Encoding]::new($false))
                [System.IO.File]::Move($temp, $Plan.Path, $true)
            } catch {
                if ([System.IO.File]::Exists($temp)) { [System.IO.File]::Delete($temp) }
                throw
            }
        }
        Add-Step -Step 'Config' -Item $Plan.Label -Result 'DONE' -Detail "$($Plan.Change.Count) change(s) written; original saved as $backup"
    } else {
        Add-Step -Step 'Config' -Item $Plan.Label -Result 'WOULD' -Detail "$($Plan.Change.Count) change(s) would be written after a .pre-setup backup"
    }
}

function Get-ModuleAtOrAbove {
    # The installed copies of a module whose version is at or above -Version, newest first. Empty when that prerequisite
    # is missing. Setup-PSCatTools.ps1 uses the same test, so the two scripts cannot disagree.
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$Version)
    return @(Get-Module -ListAvailable -Name $Name | Where-Object { $_.Version -ge [version]$Version } | Sort-Object -Property Version -Descending)
}

function Read-SetupLine {
    # One line of typed input, trimmed. Asked is $false when this session cannot prompt (for example pwsh -NonInteractive).
    param([Parameter(Mandatory = $true)][string]$Prompt)
    $text = ''
    try {
        $text = Read-Host -Prompt $Prompt
    } catch {
        return [pscustomobject]@{ Asked = $false; Text = '' }
    }
    return [pscustomobject]@{ Asked = $true; Text = ([string]$text).Trim() }
}

function Assert-SetupReply {
    # Ends the setup, by throwing, when a question about the switch could not be asked or was answered with Enter.
    # $script:StoppedAtQuestion is set first, so that the end of the script reports exit code 2 and not a failed step.
    param(
        [Parameter(Mandatory = $true)][AllowNull()]$Reply,
        [Parameter(Mandatory = $true)][string]$Missing
    )
    if (($null -ne $Reply) -and ($Reply.Asked -eq $true) -and (([string]$Reply.Text).Length -gt 0)) { return }
    $script:StoppedAtQuestion = $true
    if (($null -eq $Reply) -or ($Reply.Asked -ne $true)) {
        throw "$Missing was not given, and this session cannot ask a question (for example pwsh -NonInteractive). Run this script in an interactive pwsh window, or give the answers as parameters: -Platform, -NewDeviceName and -DeviceAddress for a first device on an empty list; -DeviceName and -DeviceAddress for an entry that is already in inventory.json; -ExistingVault Use for an existing vault. This script changed nothing."
    }
    throw "$Missing was not entered, so the setup stopped here. This script changed nothing."
}

function Get-PlatformText {
    # Pure. One text of a platform from the list the shared module reads from the platform files (Get-PSCatToolsPlatformSummary):
    # LoginName (the name suggested for the saved login), Group (the group suggested for a new device), LoginNote (what
    # the account must be able to do), DisplayName or Hint. An empty text for a platform that is not on the list.
    param(
        [AllowEmptyString()][string]$Platform,
        [AllowNull()][object[]]$Rows = @(),
        [Parameter(Mandatory = $true)][ValidateSet('LoginName', 'Group', 'LoginNote', 'DisplayName', 'Hint')][string]$Field
    )
    foreach ($row in @($Rows)) {
        if (($null -ne $row) -and ([string]$row.Name -ceq $Platform)) { return [string]$row.$Field }
    }
    return ''
}

function Resolve-EntryChoice {
    # Pure. The entry name that an answer stands for: one of the names (any letter case), or a number in the list
    # (1 is the first entry). A name wins over a number, so an entry that is called '2' can still be chosen by name.
    # Returns an empty string when the answer is neither.
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Name,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Answer
    )
    $text = $Answer.Trim()
    if ($text.Length -eq 0) { return '' }
    foreach ($one in $Name) {
        if ([string]::Equals($one, $text, [System.StringComparison]::OrdinalIgnoreCase)) { return $one }
    }
    $number = 0
    $isNumber = [int]::TryParse($text, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)
    if ($isNumber -and ($number -ge 1) -and ($number -le $Name.Count)) { return $Name[$number - 1] }
    return ''
}

function Test-DeviceAddressText {
    # Pure. The same rule as the -DeviceAddress parameter: an IPv4 address or a host name.
    param([AllowNull()][AllowEmptyString()][string]$Value)
    return [regex]::IsMatch([string]$Value, '^[A-Za-z0-9][A-Za-z0-9.\-]{0,252}\z')
}

function Test-DeviceNameText {
    # Pure. The same rule as the -DeviceName parameter.
    param([AllowNull()][AllowEmptyString()][string]$Value)
    return [regex]::IsMatch([string]$Value, '^[A-Za-z0-9_][A-Za-z0-9._\-]{0,63}\z')
}

function Test-ToolAddressText {
    # Pure. The rule the tool itself applies to an Address in inventory.json (the same pattern as in
    # Invoke-PSCatToolsReadOnly.ps1 and in the device menu). It is wider than the rule for a new address above.
    param([AllowNull()][AllowEmptyString()][string]$Value)
    return [regex]::IsMatch([string]$Value, '^[A-Za-z0-9][A-Za-z0-9._:\[\]%-]*\z')
}

function Get-TypedAddressProblem {
    # Pure. Why an address that was TYPED at the question is refused, as text; an empty string when it is taken.
    # Stricter than the -DeviceAddress parameter on purpose, because nothing else is asked before the changes start:
    #   - the parameter's own rule;
    #   - a word that reads like an answer to another question is refused (also with a dot behind it);
    #   - digits and dots only, or three numbers and dots at the start, must be a complete IPv4 address
    #     (so 2, 10.1.1, 10.1.1.256 and 10.1.1.1O are refused);
    #   - a part between two dots must not be empty, or start or end with a hyphen (one dot at the very end is allowed).
    # A switch whose real name these extra rules refuse can still be given with -DeviceAddress.
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $value = [string]$Text
    if (-not (Test-DeviceAddressText -Value $value)) { return 'it is not an IPv4 address or a host name (letters, digits, dots and hyphens)' }
    $way = 'if that really is the name of the device, start this script with -DeviceAddress'
    if ($value.TrimEnd('.') -in @('y', 'yes', 'n', 'no', 'q', 'quit', 'exit', 'stop', 'cancel')) { return "it reads like an answer to another question, not like an address (to stop, press Enter; $way)" }
    if ([regex]::IsMatch($value, '^[0-9.]+\z') -or [regex]::IsMatch($value, '^[0-9]+\.[0-9]+\.[0-9]+\.')) {
        $part = '(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])'
        if (-not [regex]::IsMatch($value, ('^(?:{0}\.){{3}}{0}\z' -f $part))) { return "an IPv4 address is four numbers from 0 to 255 with dots between them, without leading zeros ($way)" }
    }
    $labels = $value.Split('.')
    for ($i = 0; $i -lt $labels.Count; $i++) {
        $label = $labels[$i]
        if (($label.Length -eq 0) -and ($labels.Count -gt 1) -and ($i -eq ($labels.Count - 1))) { continue }   # one dot at the very end
        if (($label.Length -eq 0) -or $label.StartsWith('-') -or $label.EndsWith('-')) { return "a part between the dots is empty, or starts or ends with a hyphen ($way)" }
    }
    return ''
}

function Get-NewNameProblem {
    # Pure. Why a new name for the entry is refused, as text; an empty string when it is taken. The rules are those of the
    # tool and the device menu for a device name, plus: not the name of another entry (upper and lower case count as the
    # same), and, for a typed answer, not a word that reads like an answer to another question.
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$OtherName,
        [bool]$Typed = $false
    )
    $value = [string]$Text
    if ($value.Length -eq 0) { return 'a name is required' }
    if (-not ($value -cmatch '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z')) { return 'use letters, digits, dot, underscore or hyphen; start with a letter or digit; at most 64 characters; no dot at the end' }
    if ($value -match '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)') { return 'that is a reserved Windows device name' }
    if ($value -ieq 'Reports') { return 'that is the name of the folder for the HTML reports' }
    if ($Typed -and ($value -in @('y', 'yes', 'n', 'no', 'q', 'quit', 'exit', 'stop', 'cancel'))) { return 'it reads like an answer to another question, not like a name (to stop, press Enter; if that really is the name, start this script with -NewDeviceName)' }
    foreach ($other in $OtherName) {
        if ([string]::Equals($other, $value, [System.StringComparison]::OrdinalIgnoreCase)) { return ("another entry of inventory.json is already called '{0}'" -f $other) }
    }
    return ''
}

function Resolve-VaultChoice {
    # Pure. What a typed answer to "use the existing vault, or delete and start new" stands for: 'Use', 'Reset', or ''
    # when it is neither. Only whole words count, so that nothing is erased because of a slip of the finger.
    param([AllowNull()][AllowEmptyString()][string]$Answer)
    $text = ([string]$Answer).Trim()
    if ($text -in @('u', 'use')) { return 'Use' }
    if ($text -in @('d', 'delete')) { return 'Reset' }
    return ''
}

function Get-VaultRemovalPlan {
    # Pure. Unregister-SecretVault reads a vault name as a wildcard pattern, also when the vault is passed as an object:
    # a vault named 'Lab*' would take 'LabOther' with it. So every character that has a meaning in a pattern
    # (* ? [ ] and the backtick) is replaced by '?', which stands for exactly one character, and the pattern is then
    # compared with EVERY registered vault. A name is safe to remove only when its pattern meets nothing but vaults that
    # may go: SecretStore vaults whose names are in -Only (the names that were shown before DELETE was typed).
    # $Vault: objects with Name and ModuleName, as Get-SecretVault lists them. Without -Only every SecretStore vault may go.
    # Returns one entry per SecretStore vault: Name, Pattern, Listed ($false = registered after the question, never removed),
    # Safe, Blockers (the names that stand in the way).
    param([AllowNull()][object[]]$Vault, [AllowNull()][string[]]$Only = $null)
    $all = @($Vault | Where-Object { $null -ne $_ })
    $mayGo = {
        param($Entry)
        if ([string]$Entry.ModuleName -ne 'Microsoft.PowerShell.SecretStore') { return $false }
        if ($null -eq $Only) { return $true }
        return (@($Only | Where-Object { [string]::Equals([string]$_, [string]$Entry.Name, [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0)
    }
    $plan = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $all) {
        if ([string]$entry.ModuleName -ne 'Microsoft.PowerShell.SecretStore') { continue }
        $name = [string]$entry.Name
        $listed = [bool](& $mayGo $entry)
        $pattern = [regex]::Replace($name, '[*?\[\]`]', '?')
        $blockers = @($all | Where-Object { ([string]$_.Name -like $pattern) -and (-not (& $mayGo $_)) } | ForEach-Object { [string]$_.Name })
        $plan.Add([pscustomobject]@{ Name = $name; Pattern = $pattern; Listed = $listed; Safe = ($listed -and ($blockers.Count -eq 0)); Blockers = $blockers })
    }
    return $plan.ToArray()
}

function Test-ResetConfirmation {
    # Pure. $true only for the word DELETE in capitals, compared character by character, with nothing before or after
    # it. (The reader of the answer has already removed spaces at both ends.)
    param([AllowNull()][AllowEmptyString()][string]$Text)
    return [string]::Equals([string]$Text, 'DELETE', [System.StringComparison]::Ordinal)
}

function Get-InventoryEntryView {
    # Pure. One row for each device entry of a parsed inventory.json, in file order. An entry that is null is left out,
    # so a file without a Devices list gives no rows.
    #   AddressState  'Placeholder' the Address still holds a <PLACEHOLDER>: this setup can fill it
    #                 'Set'         it holds something else: this setup never changes it
    #                 'Empty'       it is empty (or only spaces): not a placeholder, so this setup cannot fill it
    #                 'Missing'     the entry has no Address value at all
    #   Enabled       $false only when the entry says Enabled=false (the device menu reads it the same way)
    param([AllowNull()]$Inventory)
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in @(Get-Prop -Object $Inventory -Name 'Devices')) {
        if ($null -eq $entry) { continue }
        $addressState = 'Missing'
        $addressText = ''
        $addressProperty = $entry.PSObject.Properties['Address']
        if ($null -ne $addressProperty) {
            $addressText = [string]$addressProperty.Value
            if (Test-IsPlaceholder -Value $addressProperty.Value) {
                $addressState = 'Placeholder'
            } elseif ($addressText.Trim().Length -eq 0) {
                $addressState = 'Empty'
            } else {
                $addressState = 'Set'
            }
        }
        $enabled = $true
        $enabledRaw = Get-Prop -Object $entry -Name 'Enabled'
        if ($enabledRaw -is [bool]) { $enabled = $enabledRaw }
        $rows.Add([pscustomobject]@{
                Name         = [string](Get-Prop -Object $entry -Name 'Name')
                Platform     = [string](Get-Prop -Object $entry -Name 'VendorProfile')
                Address      = $addressText
                AddressState = $addressState
                Enabled      = $enabled
            })
    }
    return $rows.ToArray()
}

function Get-EntryListProblem {
    # Pure. Why the entries of inventory.json cannot be used for a setup, as text; an empty string when they can.
    # No entry at all is fine: then the setup creates the first device.
    # Names that differ only in upper and lower case count as the same name, as they do in the tool's own check.
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$View)
    if ($View.Count -eq 0) { return '' }   # no switch yet: the setup creates the first one
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $View.Count; $i++) {
        $name = [string]$View[$i].Name
        if ($name.Trim().Length -eq 0) { return ('Device entry number {0} of inventory.json has no Name. Give every entry a Name, or put the sample inventory.json back.' -f ($i + 1)) }
        if (-not $seen.Add($name)) { return ("inventory.json has more than one device entry named '{0}' (upper and lower case count as the same). Give every entry its own Name." -f $name) }
    }
    return ''
}

function Get-EntryAddressDecision {
    # Pure. What step 1 does about the address of the entry that is being set up:
    #   'Stop'      the entry has no Address value, or an empty one. This setup fills in only a value that still holds a
    #               <PLACEHOLDER>, so an address for this entry would not be written, whether typed or given.
    #   'UseGiven'  -DeviceAddress was given
    #   'Keep'      the entry already holds an address: it is never changed, so nothing is asked
    #   'Ask'       the entry still holds a <PLACEHOLDER>
    # An unknown state stops as well (the safe side).
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AddressState,
        [AllowNull()][AllowEmptyString()][string]$GivenAddress
    )
    if ($AddressState -cnotin @('Placeholder', 'Set')) { return 'Stop' }
    if (([string]$GivenAddress).Length -gt 0) { return 'UseGiven' }
    if ($AddressState -ceq 'Set') { return 'Keep' }
    return 'Ask'
}

function Get-EntryAddressStopText {
    # Pure. The message for an entry whose Address this setup cannot fill.
    param([Parameter(Mandatory = $true)][string]$Name)
    return ('The entry ''{0}'' in inventory.json has no Address value that this setup can fill: it fills in only a value that still holds a <PLACEHOLDER>. Give that entry the line "Address": "<DEVICE_ADDRESS>", or its real address, then run this script again. This script changed nothing.' -f $Name)
}

function Format-EntryNote {
    # Pure. The last column of the entry list: the address the entry holds, or why it has none, and whether it is switched off.
    param([Parameter(Mandatory = $true)]$View)
    $note = [string]$View.Address
    if ($View.AddressState -ceq 'Placeholder') {
        $note = '(no address yet)'
    } elseif ($View.AddressState -cne 'Set') {
        $note = '(no Address value: this setup cannot fill it)'
    }
    if ($View.Enabled -ne $true) { $note += '  (off)' }
    return $note
}

function Assert-SetupAnswerFound {
    # Ends the setup, by throwing, when a question about the switch got no usable answer in the allowed number of tries.
    # $script:StoppedAtQuestion is set first, so that the end of the script reports exit code 2 and not a failed step.
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Answer,
        [Parameter(Mandatory = $true)][string]$What,
        [Parameter(Mandatory = $true)][int]$Tries
    )
    if ($Answer.Length -gt 0) { return }
    $script:StoppedAtQuestion = $true
    throw ('{0}: no usable answer in {1} tries, so the setup stopped here. This script changed nothing.' -f $What, $Tries)
}

$exitCode = 0
$resetStarted = $false    # becomes $true just before the store is erased: from then on the old secrets count as gone
$storeWasReset = $false   # becomes $true when the reset came back without an error
$loginStored = $false     # becomes $true when the device login is in the vault (stored now, or found there)
$script:StoppedAtQuestion = $false  # becomes $true when the setup stops at one of the questions of step 1 (exit code 2, nothing changed)
$script:FatalStop = $false          # becomes $true when the setup stops on an error before it reached its end
try {
    # ---------- the log file, next to this script ----------
    if ([string]::IsNullOrWhiteSpace($PSScriptRoot)) { throw 'This script has to be run from its file, so that it knows where to write its log.' }
    $logCandidate = [System.IO.Path]::Combine($PSScriptRoot, ('Initialize-PSCatTools-' + [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture) + '.log'))
    try {
        [System.IO.File]::AppendAllText($logCandidate, '', [System.Text.UTF8Encoding]::new($false))
    } catch {
        throw "The log file could not be created in $PSScriptRoot ($($_.Exception.Message)). Put the PSCatTools folder somewhere this account can write, then start again. This script changed nothing."
    }
    $script:LogPath = $logCandidate
    Write-SetupLog -Text "Initialize-PSCatTools.ps1 started. user=$([System.Environment]::UserName) machine=$([System.Environment]::MachineName) PowerShell=$($PSVersionTable.PSVersion) WhatIf=$([bool]$WhatIfPreference)"
    Write-Say ''
    Write-Say '==============================================================' 'Cyan'
    Write-Say ' PSCatTools setup, part 2 of 2: folders, vault, first device' 'Cyan'
    Write-Say '==============================================================' 'Cyan'
    Write-Say ''
    Write-Say 'This part sets up, for this Windows account only:'
    Write-Say '  1. the folders for backups, reports and logs;'
    Write-Say '  2. a password-protected vault on this PC that keeps the device login;'
    Write-Say '  3. the login the tool uses on the device (you type it; it goes into the vault);'
    Write-Say '     on a Cisco switch that account must have privilege level 15 (admin rights); on a firewall it must be allowed to show the configuration;'
    Write-Say '  4. your first device in inventory.json, and the folder and vault names in settings.json.'
    Write-Say 'It contacts no device and installs nothing. First it checks this PC and asks about your first device; nothing is changed before that.'
    if ($WhatIfPreference) { Write-Say '-WhatIf: this run only shows what would be done. It changes nothing.' 'Yellow' }
    Write-Say ('The details of every step are written to this log file: {0}' -f $script:LogPath)
    Write-Say ''
    Write-Say 'Checking this PC and the tool files ...'
    # Shared helpers (path expansion and checks). The module only reads; it sits next to this script.
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    # The platforms a device can have: one file each, in the folder 'platforms' next to this script, and your own approved
    # files in the folder 'platforms.local' beside settings.json.
    $platformConfig = ''
    if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) { try { $platformConfig = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)) } catch { $platformConfig = '' } }
    $script:PlatformRows = @(Get-PSCatToolsPlatformSummary -ToolRoot $PSScriptRoot -ConfigPath $platformConfig | Where-Object { $_.Usable })
    if ($script:PlatformRows.Count -eq 0) { throw "No platform file could be read from the folder 'platforms' next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder. This script changed nothing." }
    $platformGiven = ''   # -Platform in the spelling of its platform file
    if ($Platform.Length -gt 0) {
        $platformGiven = Resolve-EntryChoice -Name ([string[]]@($script:PlatformRows | ForEach-Object { [string]$_.Name })) -Answer $Platform
        if (($platformGiven.Length -eq 0) -or ($Platform -match '^[0-9]+\z')) { throw "-Platform '$Platform' is not a platform this tool has a file for. The platforms are: $(@($script:PlatformRows | ForEach-Object { [string]$_.Name }) -join ', '). This script changed nothing." }
    }
    # ---------- 1. Checks and questions (nothing is changed before step 2) ----------
    if (-not $IsWindows) { throw 'This setup script supports Windows only.' }
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) { throw 'ConfigPath is empty (the script was not run from a file). Pass -ConfigPath.' }
    $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    if (-not [System.IO.Directory]::Exists($configDirectory)) { throw "ConfigPath directory not found: $configDirectory" }
    if (-not $PSBoundParameters.ContainsKey('DataRoot')) { $DataRoot = [System.IO.Path]::Combine($env:LOCALAPPDATA, 'PSCatTools') }
    $DataRoot = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataRoot))
    # What settings.json will say. Without -DataRoot the folders follow whoever is signed in: the tool replaces %LOCALAPPDATA%
    # at every start, so the same settings.json works for another Windows account. With -DataRoot the path is written as given.
    $pathSetting = @{ BackupRoot = [System.IO.Path]::Combine($DataRoot, 'Backups'); OutputRoot = [System.IO.Path]::Combine($DataRoot, 'Output'); LogRoot = [System.IO.Path]::Combine($DataRoot, 'Logs') }
    if (-not $PSBoundParameters.ContainsKey('DataRoot')) {
        $pathSetting = @{ BackupRoot = '%LOCALAPPDATA%\PSCatTools\Backups'; OutputRoot = '%LOCALAPPDATA%\PSCatTools\Output'; LogRoot = '%LOCALAPPDATA%\PSCatTools\Logs' }
    }

    $missing = @()
    foreach ($name in @('settings.json', 'inventory.json', 'activities.json', 'Invoke-PSCatToolsReadOnly.ps1', 'Manage-PSCatToolsDevices.ps1')) {
        if (-not (Test-Path -LiteralPath ([System.IO.Path]::Combine($configDirectory, $name)) -PathType Leaf)) { $missing += $name }
    }
    if ($missing.Count -gt 0) { throw "Missing in ${configDirectory}: $($missing -join ', ')" }
    Add-Step -Step 'Prerequisites' -Item 'Files' -Result 'INFO' -Detail "tool folder: $configDirectory"
    Add-Step -Step 'Prerequisites' -Item 'Identity' -Result 'INFO' -Detail "user=$([System.Environment]::UserName) machine=$([System.Environment]::MachineName) DataRoot=$DataRoot (the SecretStore and hosts.json belong to THIS account)"
    $isAdmin = [System.Security.Principal.WindowsPrincipal]::new([System.Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) { Add-Step -Step 'Prerequisites' -Item 'Elevation' -Result 'WARN' -Detail 'running elevated: modules, the vault and the host-key file are per-user, so use the same account (and the same elevation) that will run the tool' }

    # ---------- 1a. settings.json and the entries of inventory.json (read only) ----------
    # Both files are read here, once, so that a file that is not valid JSON is reported before anything is asked.
    $settingsPath = [System.IO.Path]::Combine($configDirectory, 'settings.json')
    $settingsText = Get-Content -LiteralPath $settingsPath -Raw
    if ([string]::IsNullOrWhiteSpace($settingsText)) { throw 'settings.json is empty. Put the sample settings.json back. This script changed nothing.' }
    $settings = $null
    try { $settings = ConvertFrom-Json -InputObject $settingsText -DateKind String } catch { throw "settings.json cannot be read as JSON ($($_.Exception.Message)). Correct it, or put the sample settings.json back. This script changed nothing." }
    $inventoryPath = [System.IO.Path]::Combine($configDirectory, 'inventory.json')
    $inventoryText = Get-Content -LiteralPath $inventoryPath -Raw
    if ([string]::IsNullOrWhiteSpace($inventoryText)) { throw 'inventory.json is empty. Put the sample inventory.json back. This script changed nothing.' }
    $inventory = $null
    try { $inventory = ConvertFrom-Json -InputObject $inventoryText -DateKind String } catch { throw "inventory.json cannot be read as JSON ($($_.Exception.Message)). Correct it, or put the sample inventory.json back. This script changed nothing." }
    # Both files are written at the very end, after the vault. A file that cannot be written is found now, not then.
    # Opening a file for writing changes neither its content nor its date.
    foreach ($probePath in @($settingsPath, $inventoryPath)) {
        $probeName = [System.IO.Path]::GetFileName($probePath)
        # A file saved as ANSI would be written back with damaged characters: found now, before anything is changed.
        $textProblem = Get-PSCatToolsTextProblem -Bytes ([System.IO.File]::ReadAllBytes($probePath))
        if ($textProblem.Length -gt 0) { throw "$probeName cannot be rewritten: $textProblem, then run the setup again. This script changed nothing." }
        try {
            $probe = [System.IO.File]::Open($probePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::Read)
            $probe.Dispose()
        } catch {
            $probeText = "$probeName cannot be opened for writing ($($_.Exception.Message)). Remove its write protection, or close the program that has it open, then run the setup again."
            # A plan run writes nothing, so it only says so and goes on.
            if ($WhatIfPreference) { Add-Step -Step 'Prerequisites' -Item $probeName -Result 'WARN' -Detail $probeText }
            else { throw "$probeText This script changed nothing." }
        }
    }
    $entryViews = @(Get-InventoryEntryView -Inventory $inventory)
    if (@($entryViews | Where-Object { [string]$_.Name -ieq 'Reports' }).Count -gt 0) {
        throw "An entry of inventory.json is named 'Reports'. That is the name of the folder for the HTML reports, so the tool refuses the list. Give that entry another name in inventory.json (and in the groups that list it), then run the setup again. This script changed nothing."
    }
    $entryProblem = Get-EntryListProblem -View $entryViews
    if ($entryProblem.Length -gt 0) { throw "$entryProblem This script changed nothing." }
    $createNew = ($entryViews.Count -eq 0)   # no switch yet: this run creates the first one (step 1d asks, step 5 writes)
    if ($createNew) {
        $devicesProperty = $null
        if ($null -ne $inventory) { $devicesProperty = $inventory.PSObject.Properties['Devices'] }
        $devicesValue = $null
        if ($null -ne $devicesProperty) { $devicesValue = $devicesProperty.Value }
        if (($null -eq $devicesProperty) -or ($devicesValue -isnot [System.Collections.IList]) -or ($devicesValue -is [string]) -or (@($devicesValue).Count -ne 0)) {
            throw 'inventory.json has no usable "Devices" list (it has to be a list, and for a first setup an empty one: "Devices": []). Put the original inventory.json back. This script changed nothing.'
        }
        if ([regex]::IsMatch($inventoryText, '(?m)^(?:[^"\r\n]|"(?:[^"\\\r\n]|\\.)*")*(?://|/\*)')) {
            throw 'inventory.json appears to contain comments (// or /* */). The setup cannot add your first device to such a file without losing them. Remove the comments, or put the original inventory.json back. This script changed nothing.'
        }
        if ($DeviceName.Length -gt 0) { throw "inventory.json has no device yet, so there is no entry named '$DeviceName'. Leave -DeviceName out; give the name of your first device with -NewDeviceName, or let the script ask. This script changed nothing." }
    }
    $entryNames = [string[]]@($entryViews | ForEach-Object { $_.Name })
    if ($DeviceName.Length -gt 0) {
        if ($entryNames -notcontains $DeviceName) { throw "inventory.json has no device named '$DeviceName'. Names in inventory.json: $($entryNames -join ', '). This script changed nothing." }
        $givenView = @($entryViews | Where-Object { $_.Name -eq $DeviceName })[0]
        if ((Get-EntryAddressDecision -AddressState $givenView.AddressState -GivenAddress $DeviceAddress) -eq 'Stop') { throw (Get-EntryAddressStopText -Name $givenView.Name) }
    }

    # ---------- 1b. The modules: only checked here. Setup-PSCatTools.ps1 installs them. ----------
    $moduleSpecs = @(
        @{ Name = 'Posh-SSH'; Version = '4.0.0' },
        @{ Name = 'Microsoft.PowerShell.SecretManagement'; Version = '1.1.2' },
        @{ Name = 'Microsoft.PowerShell.SecretStore'; Version = '1.0.6' }
    )
    Add-Step -Step 'Prerequisites' -Item 'PowerShell' -Result 'INFO' -Detail "present: $($PSVersionTable.PSVersion) (7.6 or later is needed)"
    $missingModules = [System.Collections.Generic.List[string]]::new()
    foreach ($spec in $moduleSpecs) {
        $have = @(Get-ModuleAtOrAbove -Name $spec.Name -Version $spec.Version)
        if ($have.Count -gt 0) {
            Add-Step -Step 'Prerequisites' -Item $spec.Name -Result 'INFO' -Detail "present: $($have[0].Version) ($($spec.Version) or later is needed)"
        } else {
            $missingModules.Add("$($spec.Name) $($spec.Version)")
            Add-Step -Step 'Prerequisites' -Item $spec.Name -Result 'FAIL' -Detail "MISSING: version $($spec.Version) or later is needed"
        }
    }
    if ($missingModules.Count -gt 0) { throw "Missing module(s): $($missingModules -join ', '). Run .\Setup-PSCatTools.ps1 first; it installs them. This script changed nothing." }

    # ---------- 1c. An existing vault: use it, or erase the store and start new (asked here, before the questions about the
    # ---------- switch, so that the address stays the last question; done in step 3) ----------
    $maxTries = 5
    # Reading the list of registered vaults changes nothing and unlocks nothing. Under -WhatIf it is not read at all.
    $vaultChoice = 'None'     # 'None' = this account has no SecretStore vault yet (or plan mode) | 'Use' | 'Reset'
    $confirmedVaultNames = [string[]]@()   # the vault names shown before DELETE is typed: only these are removed
    $savedPasswordFile = ''                # a vault password saved for unattended runs, when one is found
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $savedPasswordCandidate = [System.IO.Path]::Combine($env:LOCALAPPDATA, 'PSCatTools', 'vault-password.xml')
        if ([System.IO.File]::Exists($savedPasswordCandidate)) { $savedPasswordFile = $savedPasswordCandidate }
    }
    if (-not $WhatIfPreference) {
        Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -MinimumVersion '1.1.2' -ErrorAction Stop
        $sameName = @(Get-SecretVault -Name $VaultName -ErrorAction SilentlyContinue)
        if (($sameName.Count -gt 0) -and ([string]$sameName[0].ModuleName -ne 'Microsoft.PowerShell.SecretStore')) {
            throw "A vault named '$VaultName' is registered with a different module ($($sameName[0].ModuleName)). Pick another -VaultName. This script changed nothing."
        }
        $storeVaults = @(Get-SecretVault -ErrorAction SilentlyContinue | Where-Object { [string]$_.ModuleName -eq 'Microsoft.PowerShell.SecretStore' })
        if ($storeVaults.Count -gt 0) {
            $storeVaultNames = (@($storeVaults | ForEach-Object { [string]$_.Name }) -join ', ')
            $confirmedVaultNames = [string[]]@($storeVaults | ForEach-Object { [string]$_.Name })
            if ($ExistingVault -eq 'Use') {
                $vaultChoice = 'Use'
            } else {
                Write-Host ''
                Write-Host ('This Windows account already has {0} vault(s) from an earlier setup: {1}' -f $storeVaults.Count, $storeVaultNames) -ForegroundColor Yellow
                Write-Host '  All of them share one store and one vault password.'
                Write-Host '    u = use it. You will be asked for the EXISTING vault password (if none was ever set, you create one); a login that is already stored is kept.'
                Write-Host '    d = delete and start new. EVERY login and secret this account keeps in the store is erased,' -ForegroundColor Red
                Write-Host '        also those of other scripts or other copies of this tool. It cannot be undone. You then choose a new password.' -ForegroundColor Red
                Write-Host ("        The vault name(s) listed above are removed as well. Only '{0}' is registered again." -f $VaultName) -ForegroundColor Red
                $otherKinds = @(Get-SecretVault -ErrorAction SilentlyContinue | Where-Object { [string]$_.ModuleName -ne 'Microsoft.PowerShell.SecretStore' } | ForEach-Object { [string]$_.Name })
                if ($otherKinds.Count -gt 0) { Write-Host ('  Not touched in either case: {0} vault(s) of another kind ({1}).' -f $otherKinds.Count, ($otherKinds -join ', ')) }
                Write-Host '  Press Enter to stop here. Nothing has been changed so far.'
                for ($try = 1; ($try -le $maxTries) -and ($vaultChoice -ceq 'None'); $try++) {
                    $reply = Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'
                    Assert-SetupReply -Reply $reply -Missing 'The choice for the existing vault (-ExistingVault Use)'
                    $resolved = Resolve-VaultChoice -Answer $reply.Text
                    if ($resolved.Length -gt 0) { $vaultChoice = $resolved } else { Write-Host ("  '{0}' is neither u nor d." -f $reply.Text) }
                }
                if ($vaultChoice -ceq 'None') { Assert-SetupAnswerFound -Answer '' -What 'The choice for the existing vault (-ExistingVault Use)' -Tries $maxTries }
                if ($vaultChoice -ceq 'Reset') {
                    Write-Host ''
                    Write-Host ('  You chose to erase every secret in the store of the account {0} and to remove its vault name(s): {1}.' -f [System.Environment]::UserName, $storeVaultNames) -ForegroundColor Red
                    Write-Host '  This cannot be undone. The settings of the store (authentication, password timeout, prompting) go back to their defaults.' -ForegroundColor Red
                    Write-Host '  Other scripts that rely on these secrets or settings will stop working until they are set up again.' -ForegroundColor Red
                    Write-Host '  If one of these vault names is the default vault of this account, that mark goes with it.' -ForegroundColor Red
                    Write-Host '  The logins of ALL your devices are erased: this setup stores one again, the others you enter in the menu with [L].' -ForegroundColor Red
                    if ($savedPasswordFile.Length -gt 0) { Write-Host ('  A vault password saved for unattended runs was found ({0}). It will not open the new vault: a nightly backup fails until you save the new password with Save-PSCatToolsVaultPassword.ps1 -Force.' -f $savedPasswordFile) -ForegroundColor Red }
                    else { Write-Host '  A vault password saved for unattended runs (Save-PSCatToolsVaultPassword.ps1) stops working as well and has to be saved again.' -ForegroundColor Red }
                    Write-Host '  The erasing happens after the questions about the switch, as the first change but one of this setup.'
                    $reply = Read-SetupLine -Prompt 'Type DELETE in capitals to confirm (anything else stops the setup)'
                    if (($reply.Asked -ne $true) -or (-not (Test-ResetConfirmation -Text $reply.Text))) {
                        $script:StoppedAtQuestion = $true
                        throw 'DELETE was not typed, so nothing was erased and the setup stopped here. This script changed nothing.'
                    }
                }
            }
            $choiceText = 'use the existing store and its password'
            if ($vaultChoice -ceq 'Reset') { $choiceText = 'ERASE the store, remove its vault name(s) and start new (confirmed by typing DELETE)' }
            Add-Step -Step 'Prerequisites' -Item 'Existing vault' -Result 'INFO' -Detail "this account has the SecretStore vault(s) $storeVaultNames; chosen: $choiceText"
        }
    }

    # ---------- 1d. Which switch: asked only for what was not given as a parameter; nothing is changed ----------
    # $targetName and $targetAddress are what the rest of the setup uses. They are plain variables: an address that is
    # already in the entry is only compared, never written, so it is not held to the rule for a new address.
    $newPlatform = ''
    $loginPlatform = ''   # the platform of the device whose login is asked for (wording, and the default name of a firewall login)
    if ($createNew) {
        # inventory.json has no switch yet: ask for what was not given, in the order platform, name, address.
        # the platforms come from the platform files, in the order of their names
        $platforms = [string[]]@($script:PlatformRows | ForEach-Object { [string]$_.Name })
        $newPlatform = $platformGiven
        if ($newPlatform.Length -eq 0) {
            Write-Host ''
            Write-Host 'Your first device. Which platform is it? (On a switch, "show version" tells you.)' -ForegroundColor Yellow
            for ($p = 0; $p -lt $script:PlatformRows.Count; $p++) {
                Write-Host ('  {0,2}  {1,-16} {2}' -f ($p + 1), $script:PlatformRows[$p].Name, $script:PlatformRows[$p].Hint)
            }
            Write-Host '  A wrong platform makes the tool send the wrong show commands. Press Enter to stop here.'
            for ($try = 1; ($try -le $maxTries) -and ($newPlatform.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt 'Platform (number or name)'
                Assert-SetupReply -Reply $reply -Missing 'The platform of your first device (-Platform)'
                $newPlatform = Resolve-EntryChoice -Name $platforms -Answer $reply.Text
                if ($newPlatform.Length -eq 0) { Write-Host ("  '{0}' is not a number from the list and not one of the platform names." -f $reply.Text) }
            }
            Assert-SetupAnswerFound -Answer $newPlatform -What 'The platform of your first device (-Platform)' -Tries $maxTries
        }
        # A platform file can suggest a login name of its own (the firewall's does): unless -CredentialSecretName was given,
        # the login is stored under that name, so that devices of another kind added later can keep theirs under their own.
        $platformLogin = Get-PlatformText -Platform $newPlatform -Rows $script:PlatformRows -Field 'LoginName'
        if (($platformLogin.Length -gt 0) -and ($platformLogin -cne $CredentialSecretName) -and (-not $PSBoundParameters.ContainsKey('CredentialSecretName'))) {
            $CredentialSecretName = $platformLogin
            Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "platform ${newPlatform}: its login is stored in the vault as '$CredentialSecretName' (a device of another kind that you add later gets a login of its own)"
        }
        $loginPlatform = $newPlatform
        $nameAfter = $NewDeviceName
        if ($nameAfter.Length -gt 0) {
            $nameProblem = Get-NewNameProblem -Text $nameAfter -OtherName @()
            if ($nameProblem.Length -gt 0) { throw "-NewDeviceName '$nameAfter' cannot be used: $nameProblem. This script changed nothing." }
        } else {
            Write-Host ''
            Write-Host '  The name of the device, for example its host name: letters, digits, dot, underscore and hyphen. Press Enter to stop here.'
            for ($try = 1; ($try -le $maxTries) -and ($nameAfter.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt 'Name of the device'
                Assert-SetupReply -Reply $reply -Missing 'The name of your first device (-NewDeviceName)'
                $nameProblem = Get-NewNameProblem -Text $reply.Text -OtherName @() -Typed $true
                if ($nameProblem.Length -eq 0) { $nameAfter = $reply.Text } else { Write-Host ("  '{0}' was not taken: {1}." -f $reply.Text, $nameProblem) }
            }
            Assert-SetupAnswerFound -Answer $nameAfter -What 'The name of your first device (-NewDeviceName)' -Tries $maxTries
        }
        $targetAddress = $DeviceAddress
        if ($targetAddress.Length -eq 0) {
            Write-Host ''
            Write-Host '  The changes start after this answer; nothing else is asked first. Press Enter to stop here.'
            if ($vaultChoice -ceq 'Reset') { Write-Host '  That includes erasing the store, as you confirmed. You are then asked for a new vault password and the device login.' -ForegroundColor Red }
            for ($try = 1; ($try -le $maxTries) -and ($targetAddress.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt ("IP address or host name of the device for '{0}'" -f $nameAfter)
                Assert-SetupReply -Reply $reply -Missing 'The address of your first device (-DeviceAddress)'
                $addressProblem = Get-TypedAddressProblem -Text $reply.Text
                if ($addressProblem.Length -eq 0) { $targetAddress = $reply.Text } else { Write-Host ("  '{0}' was not taken: {1}." -f $reply.Text, $addressProblem) }
            }
            Assert-SetupAnswerFound -Answer $targetAddress -What 'The address of your first device (-DeviceAddress)' -Tries $maxTries
        }
        $targetName = $nameAfter
        $entryAddressAfter = $targetAddress
        Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "your first device: '$nameAfter', platform $newPlatform, address $targetAddress"
    } else {
        if ($Platform.Length -gt 0) { Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'WARN' -Detail '-Platform is used only when inventory.json has no device yet; it was ignored. Change the platform of an entry with E in the menu.' }
        $targetName = $DeviceName
        if ($targetName.Length -eq 0) {
            Write-Host ''
            Write-Host 'Which entry is your first device? These are the entries of inventory.json:' -ForegroundColor Yellow
            for ($i = 0; $i -lt $entryViews.Count; $i++) {
                Write-Host ('  {0,2}  {1,-26} {2,-12} {3}' -f ($i + 1), $entryViews[$i].Name, $entryViews[$i].Platform, (Format-EntryNote -View $entryViews[$i]))
            }
            Write-Host ('  Choose the entry whose platform matches the device: {0}.' -f (@($script:PlatformRows | ForEach-Object { '{0} = {1}' -f $_.Name, $_.Hint }) -join ', '))
            Write-Host '  Next you are asked for what is still missing: the name of your device (for a sample entry) and its address. Press Enter to stop here.'
            if (@($entryViews | Where-Object { $_.AddressState -ceq 'Set' }).Count -gt 0) {
                Write-Host '  An entry that already has an address is not asked for one: for such an entry the changes start right after this answer.'
            }
            $chosenName = ''
            for ($try = 1; ($try -le $maxTries) -and ($chosenName.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt 'Number or name of the entry'
                Assert-SetupReply -Reply $reply -Missing 'The entry for your first device (-DeviceName)'
                $chosenName = Resolve-EntryChoice -Name $entryNames -Answer $reply.Text
                if ($chosenName.Length -eq 0) { Write-Host ("  '{0}' is not a number from the list and not one of its names." -f $reply.Text) }
            }
            Assert-SetupAnswerFound -Answer $chosenName -What 'The entry for your first device (-DeviceName)' -Tries $maxTries
            if (-not (Test-DeviceNameText -Value $chosenName)) { throw "The entry name '$chosenName' in inventory.json is not a name this tool accepts (letters, digits, dot, underscore and hyphen; at most 64 characters). Correct it in inventory.json first. This script changed nothing." }
            $targetName = $chosenName
            Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "you chose the entry '$targetName'"
        }
        $targetView = @($entryViews | Where-Object { $_.Name -eq $targetName })[0]
        $targetName = $targetView.Name   # the spelling that inventory.json uses
        # The login belongs to the entry. Unless -CredentialSecretName was given, it is stored under the name the entry
        # already uses; an entry without a name of its own gets the name its platform file suggests (a firewall entry
        # 'PanOS-Cred', never the name of the Cisco login).
        $targetNode = @(@(Get-Prop -Object $inventory -Name 'Devices') | Where-Object { [string](Get-Prop -Object $_ -Name 'Name') -ceq $targetName })[0]
        $loginPlatform = [string](Get-Prop -Object $targetNode -Name 'VendorProfile')
        $entrySecretValue = Get-Prop -Object $targetNode -Name 'CredentialSecretName'
        if ($null -eq $entrySecretValue) {
            throw "The entry '$targetName' in inventory.json has no CredentialSecretName value (the line is missing or holds null), so the tool would refuse it. Give that line an empty text as its value (add the line if it is missing), then run the setup again. This script changed nothing."
        }
        $entrySecret = [string]$entrySecretValue
        if (-not $PSBoundParameters.ContainsKey('CredentialSecretName')) {
            if ([string]::IsNullOrWhiteSpace($entrySecret) -or (Test-IsPlaceholder -Value $entrySecret)) {
                # no name of its own yet: the plan below writes the name into the entry
                $platformLogin = Get-PlatformText -Platform $loginPlatform -Rows $script:PlatformRows -Field 'LoginName'
                if (($platformLogin.Length -gt 0) -and ($platformLogin -cne $CredentialSecretName)) {
                    $CredentialSecretName = $platformLogin
                    Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "platform ${loginPlatform}: its login is stored in the vault as '$CredentialSecretName'"
                }
            } elseif ($entrySecret -cmatch '^[A-Za-z0-9][A-Za-z0-9._\-]{0,63}\z') {
                if ($entrySecret -cne $CredentialSecretName) {
                    $CredentialSecretName = $entrySecret
                    Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "the entry uses the saved login '$CredentialSecretName': the login you enter is stored in the vault under that name"
                }
            } else {
                throw "The entry '$targetName' in inventory.json names the saved login '$entrySecret'. This setup stores a login only under a name made of letters, digits, dot, underscore and hyphen (64 characters at most, starting with a letter or a digit). Change that name in inventory.json, then run the setup again. This script changed nothing."
            }
        }
        # The name the entry gets. -NewDeviceName, or, in a guided run, an answer; asked only for one of the sample entries
        # (SAMPLE-...) that has no address yet. An entry you named yourself keeps its name. $nameAfter is what the entry is called once step 5 has written the file.
        $otherNames = [string[]]@($entryViews | Where-Object { $_.Name -cne $targetName } | ForEach-Object { $_.Name })
        $nameAfter = $targetName
        if ($NewDeviceName.Length -gt 0) {
            $nameProblem = Get-NewNameProblem -Text $NewDeviceName -OtherName $otherNames
            if ($nameProblem.Length -gt 0) { throw "-NewDeviceName '$NewDeviceName' cannot be used: $nameProblem. This script changed nothing." }
            $nameAfter = $NewDeviceName
        } elseif (($DeviceName.Length -eq 0) -and ($targetView.AddressState -ceq 'Placeholder') -and ($targetName -like 'SAMPLE-*')) {
            Write-Host ''
            Write-Host ("  '{0}' is a sample name. Give the entry the name of your device: letters, digits, dot, underscore and hyphen. Press Enter to stop here." -f $targetName)
            $chosenNewName = ''
            for ($try = 1; ($try -le $maxTries) -and ($chosenNewName.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt 'Name of the device'
                Assert-SetupReply -Reply $reply -Missing 'The name of your first device (-NewDeviceName)'
                $nameProblem = Get-NewNameProblem -Text $reply.Text -OtherName $otherNames -Typed $true
                if ($nameProblem.Length -eq 0) { $chosenNewName = $reply.Text } else { Write-Host ("  '{0}' was not taken: {1}." -f $reply.Text, $nameProblem) }
            }
            Assert-SetupAnswerFound -Answer $chosenNewName -What 'The name of your first device (-NewDeviceName)' -Tries $maxTries
            $nameAfter = $chosenNewName
        }
        if ($nameAfter -cne $targetName) { Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "the entry '$targetName' will be called '$nameAfter'" }
        $targetAddress = $DeviceAddress
        $addressDecision = Get-EntryAddressDecision -AddressState $targetView.AddressState -GivenAddress $DeviceAddress
        if ($addressDecision -eq 'Stop') { throw (Get-EntryAddressStopText -Name $targetView.Name) }
        if ($addressDecision -eq 'Keep') {
            if (-not (Test-ToolAddressText -Value $targetView.Address)) { throw "The entry '$targetName' in inventory.json holds the address '$($targetView.Address)', which the tool does not accept as a host name or an IP address. This setup never changes an address that is already there: correct it in inventory.json, or put <DEVICE_ADDRESS> there so that this setup can fill it in, then run this script again. This script changed nothing." }
            $targetAddress = $targetView.Address
            Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "the entry '$targetName' already has the address $targetAddress; this setup never changes it, so nothing is asked"
        } elseif ($addressDecision -eq 'Ask') {
            Write-Host ''
            Write-Host '  The changes start after this answer; nothing else is asked first. Press Enter to stop here.'
            if ($vaultChoice -ceq 'Reset') { Write-Host '  That includes erasing the store, as you confirmed. You are then asked for a new vault password and the device login.' -ForegroundColor Red }
            $chosenAddress = ''
            for ($try = 1; ($try -le $maxTries) -and ($chosenAddress.Length -eq 0); $try++) {
                $reply = Read-SetupLine -Prompt ("IP address or host name of the device for '{0}'" -f $nameAfter)
                Assert-SetupReply -Reply $reply -Missing 'The address of your first device (-DeviceAddress)'
                $addressProblem = Get-TypedAddressProblem -Text $reply.Text
                if ($addressProblem.Length -eq 0) { $chosenAddress = $reply.Text } else { Write-Host ("  '{0}' was not taken: {1}." -f $reply.Text, $addressProblem) }
            }
            Assert-SetupAnswerFound -Answer $chosenAddress -What 'The address of your first device (-DeviceAddress)' -Tries $maxTries
            $targetAddress = $chosenAddress
            Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'INFO' -Detail "address for '$nameAfter': $targetAddress"
        }
        # The address the entry holds after this setup; the login question in step 4 shows it. An address that is already
        # in the entry stays, also when -DeviceAddress says something else (step 1e shows a WARN row for that).
        $entryAddressAfter = $targetAddress
        if ($targetView.AddressState -ceq 'Set') { $entryAddressAfter = $targetView.Address }
        if ($targetView.Enabled -ne $true) {
            Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'WARN' -Detail "the entry '$nameAfter' is switched off (Enabled=false) and this setup does not switch an entry on: the tool leaves it out until you switch it on with E in Manage-PSCatToolsDevices.ps1"
        }
    }

    # ---------- 1e. Config plan (in memory only; validated BEFORE anything is changed and before any password or credential is entered) ----------
    $configPlans = [System.Collections.Generic.List[object]]::new()

    $settingsChanges = [System.Collections.Generic.List[object]]::new()
    $pathsObject = Get-Prop -Object $settings -Name 'Paths'
    $desiredSettings = @(
        @{ Owner = $settings; Name = 'SecretVaultName'; Path = '$.SecretVaultName'; New = $VaultName },
        @{ Owner = $pathsObject; Name = 'BackupRoot'; Path = '$.Paths.BackupRoot'; New = $pathSetting['BackupRoot'] },
        @{ Owner = $pathsObject; Name = 'OutputRoot'; Path = '$.Paths.OutputRoot'; New = $pathSetting['OutputRoot'] },
        @{ Owner = $pathsObject; Name = 'LogRoot'; Path = '$.Paths.LogRoot'; New = $pathSetting['LogRoot'] }
    )
    foreach ($d in $desiredSettings) {
        $current = Get-Prop -Object $d.Owner -Name $d.Name
        if ($null -eq $current) { Add-Step -Step 'Config' -Item "settings.json $($d.Path)" -Result 'WARN' -Detail 'property not found; not changed'; continue }
        if (Test-IsPlaceholder -Value $current) {
            $d.Owner.($d.Name) = [string]$d.New
            $settingsChanges.Add([pscustomobject]@{ Path = $d.Path; Old = [string]$current; New = [string]$d.New })
        } elseif (([string]$current -eq [string]$d.New) -or ((Expand-PSCatToolsPath -Value ([string]$current)) -eq (Expand-PSCatToolsPath -Value ([string]$d.New)))) {
            Add-Step -Step 'Config' -Item "settings.json $($d.Path)" -Result 'SKIP' -Detail 'already set'
        } else {
            Add-Step -Step 'Config' -Item "settings.json $($d.Path)" -Result 'WARN' -Detail "holds '$current', not the value this setup would use ('$($d.New)'); left as is"
        }
    }
    $settingsReflectsDisk = $true
    if ($settingsChanges.Count -gt 0) {
        $plan = New-JsonEditPlan -Path $settingsPath -OriginalText $settingsText -Object $settings -Change $settingsChanges.ToArray() -Label 'settings.json'
        if ($null -ne $plan) { $configPlans.Add($plan) } else { $settingsReflectsDisk = $false }
    }

    $inventoryChanges = [System.Collections.Generic.List[object]]::new()
    if ($createNew) {
        # The new switch is built from parsed JSON, so that its values have the types the file will have when it is read
        # back; the plan check below then compares it line by line and proves that nothing else in the file moved.
        $newDevice = ConvertFrom-Json -InputObject '{"Name":"","Address":"","VendorProfile":"","Port":22,"CredentialSecretName":"","EnableSecretName":"","Enabled":true,"ProfileOverrides":{}}' -DateKind String
        $newDevice.Name = [string]$nameAfter
        $newDevice.Address = [string]$targetAddress
        $newDevice.VendorProfile = [string]$newPlatform
        $newDevice.CredentialSecretName = [string]$CredentialSecretName
        $inventory.PSObject.Properties['Devices'].Value = @($newDevice)
        $inventoryChanges.Add([pscustomobject]@{
                Text    = "add the device '$nameAfter' (platform $newPlatform, address $targetAddress, port 22, login '$CredentialSecretName')"
                Removed = @('$.Devices=[]')
                Added   = @(Get-JsonFlat -Node $newDevice -Path '$.Devices[0]')
            })
        # the first group of the file that has a list of members gets the switch (one job, CLI.Health, goes by group)
        $groupNodes = @(Get-Prop -Object $inventory -Name 'Groups')
        $joined = ''
        # A device whose platform file suggests a group (a firewall: 'Firewalls') goes into that group when the file has
        # one; every other device, and a file without that group, into the first group.
        $groupOrder = [System.Collections.Generic.List[int]]::new()
        $platformGroup = Get-PlatformText -Platform $newPlatform -Rows $script:PlatformRows -Field 'Group'
        if ($platformGroup.Length -gt 0) {
            for ($g = 0; $g -lt $groupNodes.Count; $g++) { if (($null -ne $groupNodes[$g]) -and ([string](Get-Prop -Object $groupNodes[$g] -Name 'Name') -ieq $platformGroup)) { $groupOrder.Add($g) } }
        }
        for ($g = 0; $g -lt $groupNodes.Count; $g++) { if (-not $groupOrder.Contains($g)) { $groupOrder.Add($g) } }
        foreach ($g in $groupOrder) {
            if ($joined.Length -gt 0) { break }
            if ($null -eq $groupNodes[$g]) { continue }
            $memberProperty = $groupNodes[$g].PSObject.Properties['Devices']
            if (($null -eq $memberProperty) -or ($memberProperty.Value -isnot [System.Collections.IList]) -or ($memberProperty.Value -is [string])) { continue }
            $before = @($memberProperty.Value)
            $joined = [string](Get-Prop -Object $groupNodes[$g] -Name 'Name')
            if (@($before | Where-Object { [string]$_ -eq [string]$nameAfter }).Count -gt 0) { continue }   # already listed there
            $memberProperty.Value = @($before) + @([string]$nameAfter)
            $removedLines = @()
            if ($before.Count -eq 0) { $removedLines = @("`$.Groups[$g].Devices=[]") }
            $inventoryChanges.Add([pscustomobject]@{
                    Text    = "put '$nameAfter' into the group '$joined'"
                    Removed = $removedLines
                    Added   = @("`$.Groups[$g].Devices[$($before.Count)]=String:$nameAfter")
                })
        }
        if ($joined.Length -eq 0) { Add-Step -Step 'Config' -Item 'inventory.json groups' -Result 'WARN' -Detail "no group with a list of members was found, so '$nameAfter' is in no group; jobs that go by group will leave it out. Add it to a group with E in the menu." }
    } else {
        $devices = @(Get-Prop -Object $inventory -Name 'Devices')
        $targetIndex = -1
        for ($i = 0; $i -lt $devices.Count; $i++) { if ([string](Get-Prop -Object $devices[$i] -Name 'Name') -eq $targetName) { $targetIndex = $i } }
        if ($targetIndex -lt 0) { throw "inventory.json has no device named '$targetName'. Names in inventory.json: $((@($devices | ForEach-Object { [string](Get-Prop -Object $_ -Name 'Name') }) -join ', '))." }
        if (@($devices | Where-Object { [string](Get-Prop -Object $_ -Name 'Name') -eq $targetName }).Count -gt 1) { throw "inventory.json has more than one device named '$targetName'." }
        for ($i = 0; $i -lt $devices.Count; $i++) {
            $device = $devices[$i]
            $label = "inventory.json device '$(Get-Prop -Object $device -Name 'Name')'"
            $address = Get-Prop -Object $device -Name 'Address'
            if ($i -eq $targetIndex) {
                $wanted = @(
                    @{ Name = 'Address'; New = $targetAddress },
                    @{ Name = 'CredentialSecretName'; New = $CredentialSecretName }
                )
                foreach ($w in $wanted) {
                    $current = Get-Prop -Object $device -Name $w.Name
                    if ($null -eq $current) { Add-Step -Step 'Config' -Item "$label $($w.Name)" -Result 'WARN' -Detail 'property not found; not changed'; continue }
                    # filled: a placeholder, and a login name that is there but empty (the tool refuses an entry without one)
                    if ((Test-IsPlaceholder -Value $current) -or (($w.Name -ceq 'CredentialSecretName') -and ($current -is [string]) -and [string]::IsNullOrWhiteSpace($current))) {
                        $device.($w.Name) = [string]$w.New
                        $inventoryChanges.Add([pscustomobject]@{ Path = "`$.Devices[$i].$($w.Name)"; Old = [string]$current; New = [string]$w.New })
                    } elseif ([string]$current -eq [string]$w.New) { Add-Step -Step 'Config' -Item "$label $($w.Name)" -Result 'SKIP' -Detail 'already set' } else { Add-Step -Step 'Config' -Item "$label $($w.Name)" -Result 'WARN' -Detail "holds '$current', not '$($w.New)'; left as is" }
                }
                if ($nameAfter -cne $targetName) {
                    # The entry gets its new name, and so does every group that lists it. Each changed value is one planned
                    # change, so the before/after comparison proves that nothing else in the file moved.
                    $device.Name = [string]$nameAfter
                    $inventoryChanges.Add([pscustomobject]@{ Path = "`$.Devices[$i].Name"; Old = [string]$targetName; New = [string]$nameAfter })
                    $groupNodes = @(Get-Prop -Object $inventory -Name 'Groups')
                    for ($g = 0; $g -lt $groupNodes.Count; $g++) {
                        if ($null -eq $groupNodes[$g]) { continue }
                        $memberProperty = $groupNodes[$g].PSObject.Properties['Devices']
                        if ($null -eq $memberProperty) { continue }
                        $members = $memberProperty.Value   # the array itself, not a copy: its items are replaced in place
                        if (($members -is [System.Collections.IList]) -and ($members -isnot [string])) {
                            for ($k = 0; $k -lt $members.Count; $k++) {
                                if (($members[$k] -is [string]) -and ($members[$k] -eq $targetName) -and ($members[$k] -cne $nameAfter)) {
                                    $inventoryChanges.Add([pscustomobject]@{ Path = "`$.Groups[$g].Devices[$k]"; Old = [string]$members[$k]; New = [string]$nameAfter })
                                    $members[$k] = [string]$nameAfter
                                }
                            }
                        } elseif (($members -is [string]) -and ($members -eq $targetName) -and ($members -cne $nameAfter)) {
                            # a group whose member list was written as one text instead of a list
                            $inventoryChanges.Add([pscustomobject]@{ Path = "`$.Groups[$g].Devices"; Old = [string]$members; New = [string]$nameAfter })
                            $memberProperty.Value = [string]$nameAfter
                        }
                    }
                }
                $overrides = Get-Prop -Object $device -Name 'ProfileOverrides'
                if (($null -ne $overrides) -and (@($overrides.PSObject.Properties).Count -gt 0)) {
                    Add-Step -Step 'Config' -Item "$label ProfileOverrides" -Result 'WARN' -Detail "has overrides ($((@($overrides.PSObject.Properties) | ForEach-Object { $_.Name }) -join ', ')): confirm they suit this device (for example a hyphenated 'show mac-address-table' is wrong for newer IOS); the tool's profile default is used when there is none"
                }
            } elseif (Test-IsPlaceholder -Value $address) {
                $enabled = Get-Prop -Object $device -Name 'Enabled'
                if ($null -eq $enabled) {
                    # The tool reads a missing Enabled line as 'switched on' and then refuses the whole list because of the placeholder.
                    throw "The entry '$(Get-Prop -Object $device -Name 'Name')' in inventory.json still has a placeholder address and no Enabled line. The tool would count it as switched on and refuse the whole list. Add the line ""Enabled"": false to that entry (or give it an address), then run the setup again. This script changed nothing."
                }
                if ($enabled -eq $true) {
                    $device.Enabled = $false
                    $inventoryChanges.Add([pscustomobject]@{ Path = "`$.Devices[$i].Enabled"; Old = $true; New = $false })
                } else { Add-Step -Step 'Config' -Item $label -Result 'SKIP' -Detail 'placeholder address and not enabled' }
            }
        }
    }
    $inventoryReflectsDisk = $true
    if ($inventoryChanges.Count -gt 0) {
        $plan = New-JsonEditPlan -Path $inventoryPath -OriginalText $inventoryText -Object $inventory -Change $inventoryChanges.ToArray() -Label 'inventory.json'
        if ($null -ne $plan) { $configPlans.Add($plan) } else {
            $inventoryReflectsDisk = $false
            # Nothing of this plan gets written. Each value is named, so that the entry can be made to agree by hand
            # (the login is stored under the name shown here). No value of the plan is a secret. Only changes of one
            # value arrive here: the flow that adds the first device stops earlier at a file with comments.
            foreach ($missed in @($inventoryChanges | Where-Object { $null -ne $_.PSObject.Properties['Path'] })) {
                $shown = "'$($missed.New)'"
                if ($missed.New -is [bool]) { $shown = ([string]$missed.New).ToLowerInvariant() }   # as JSON writes it: true / false, no quotes
                Add-Step -Step 'Config' -Item 'inventory.json' -Result 'WARN' -Detail "not written; enter it by hand: $($missed.Path) = $shown"
            }
        }
    }
    $remainingChecks = @()
    if ($settingsReflectsDisk) { $remainingChecks += @{ File = 'settings.json'; Node = $settings } }
    if ($inventoryReflectsDisk) { $remainingChecks += @{ File = 'inventory.json'; Node = $inventory } }
    foreach ($check in $remainingChecks) {
        $left = @(Get-JsonFlat -Node $check.Node -Path '$' | Where-Object { $_ -match '=String:<[A-Za-z0-9_]+>$' } | ForEach-Object { ($_ -split '=', 2)[0] })
        if ($left.Count -gt 0) { Add-Step -Step 'Config' -Item "$($check.File) remaining placeholders" -Result 'INFO' -Detail "$($left.Count) left after this setup (not used while alerting is disabled and the extra devices are Enabled=false; fill them in before turning those on): $($left -join ', ')" }
    }

    # ---------- 2. Data folders: the first change ----------
    Write-Say ''
    Write-Say 'Step 1 of 4: the folders for backups, reports and logs ...'
    $folders = @($DataRoot, [System.IO.Path]::Combine($DataRoot, 'Backups'), [System.IO.Path]::Combine($DataRoot, 'Output'), [System.IO.Path]::Combine($DataRoot, 'Logs'))
    # settings.json may already point somewhere else (a folder chosen in the menu, option P). Then nothing is created here:
    # the tool creates its folders at the first run.
    $configuredElsewhere = @(foreach ($pathName in @('BackupRoot', 'OutputRoot', 'LogRoot')) {
            $configuredValue = [string](Get-Prop -Object $pathsObject -Name $pathName)
            if ([string]::IsNullOrWhiteSpace($configuredValue) -or (Test-IsPlaceholder -Value $configuredValue)) { continue }
            $configuredValue = Expand-PSCatToolsPath -Value $configuredValue
            if ($folders -notcontains $configuredValue) { $configuredValue }
        })
    if ($configuredElsewhere.Count -gt 0) {
        Add-Step -Step 'Folders' -Item ($configuredElsewhere -join '; ') -Result 'SKIP' -Detail 'settings.json points at another data folder; nothing is created here (the tool creates its folders at the first run)'
        $folders = @()
    }
    foreach ($folder in $folders) {
        if (Test-Path -LiteralPath $folder -PathType Container) {
            Add-Step -Step 'Folders' -Item $folder -Result 'SKIP' -Detail 'already exists'
        } elseif (Test-Path -LiteralPath $folder) {
            throw "Exists but is not a folder: $folder"
        } elseif ($PSCmdlet.ShouldProcess($folder, 'Create folder')) {
            New-Item -ItemType Directory -Path $folder -ErrorAction Stop | Out-Null
            Add-Step -Step 'Folders' -Item $folder -Result 'DONE' -Detail 'created (inherits the parent permissions; the prereqs script checks them)'
        } else {
            Add-Step -Step 'Folders' -Item $folder -Result 'WOULD' -Detail 'create folder'
        }
    }

    # ---------- 3. SecretStore vault ----------
    $vaultWasThere = $false   # becomes $true when this Windows account already has the vault from an earlier setup
    Write-Say ''
    Write-Say 'Step 2 of 4: the vault that keeps the device login ...'
    if ($script:PlanOnly -or $WhatIfPreference) {
        Add-Step -Step 'Vault' -Item $VaultName -Result 'WOULD' -Detail 'register if not already registered (plan mode does not inspect the vault registry or the modules)'
    } else {
        Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -MinimumVersion '1.1.2' -ErrorAction Stop
        Import-Module -Name 'Microsoft.PowerShell.SecretStore' -MinimumVersion '1.0.6' -ErrorAction Stop
        if ($vaultChoice -ceq 'Reset') {
            # IRREVERSIBLE. Reached only after the answer d AND the typed word DELETE in step 1c.
            if (-not $PSCmdlet.ShouldProcess("the SecretStore of the Windows account $([System.Environment]::UserName)", 'Reset-SecretStore -Force: erase EVERY stored secret and create a new password')) {
                throw 'You declined the reset at the confirmation prompt, so nothing was erased. settings.json and inventory.json were not changed. Start the setup again to choose.'
            }
            Write-Say '  Erasing the store. From here on the old secrets count as erased, also if the next step is cancelled or fails.' 'Yellow'
            Write-Say '  You are now asked to create the NEW vault password (twice). Record it in a password manager.' 'Yellow'
            $resetStarted = $true
            try {
                Reset-SecretStore -Force -Confirm:$false
                $storeWasReset = $true
            } catch {
                throw "The reset of the store did not finish. The old secrets may already be erased, and a new password may or may not have been set. settings.json and inventory.json were not changed. Start the setup again: answer u if you did set a new password, otherwise d. (The vault module said: $($_.Exception.Message))"
            } finally {
                # also reached when the window is closed with Ctrl+C at the password prompt: the log then has this line
                if (-not $storeWasReset) { Write-SetupLog -Text 'The reset of the SecretStore was started and did not come back as finished. Treat the old secrets as erased.' -Kind 'FAIL' }
            }
            Add-Step -Step 'Vault' -Item 'SecretStore' -Result 'DONE' -Detail 'reset: every secret this account kept in the store was erased, and a new vault password was set'
            # Every vault name that pointed to the erased store is removed, so that the vault registered below is the only
            # one. Removing a name erases nothing more. A vault of another kind is never removed: see Get-VaultRemovalPlan.
            # Only the names that were shown before DELETE was typed are removed. A SecretStore vault that was registered since
            # then (from another window) is left alone and reported.
            foreach ($removal in @(Get-VaultRemovalPlan -Vault @(Get-SecretVault -ErrorAction SilentlyContinue) -Only $confirmedVaultNames)) {
                if (@(Get-SecretVault -ErrorAction SilentlyContinue | Where-Object { [string]$_.Name -eq $removal.Name }).Count -eq 0) {
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'DONE' -Detail 'vault name removed (together with a name before it)'
                    continue
                }
                if (-not $removal.Listed) {
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'WARN' -Detail 'the vault name was registered after the question was asked, so it was not removed. It points to the new store.'
                    continue
                }
                if (-not $removal.Safe) {
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'WARN' -Detail "the vault name was NOT removed: removing it would also remove $($removal.Blockers -join ', '), which this setup may not touch. It now points to the new, empty store."
                    continue
                }
                if (-not $PSCmdlet.ShouldProcess("vault name '$($removal.Name)'", 'Unregister-SecretVault (the name is removed; its secrets were erased by the reset)')) {
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'WARN' -Detail 'the vault name was left registered, as you answered at the confirmation prompt'
                    continue
                }
                try {
                    Unregister-SecretVault -Name $removal.Pattern -Confirm:$false -ErrorAction Stop
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'DONE' -Detail 'vault name removed (it pointed to the store that was erased)'
                } catch {
                    Add-Step -Step 'Vault' -Item $removal.Name -Result 'WARN' -Detail "the vault name could not be removed: $($_.Exception.Message)"
                }
            }
            $leftNames = @(Get-SecretVault -ErrorAction SilentlyContinue | Where-Object { [string]$_.ModuleName -eq 'Microsoft.PowerShell.SecretStore' } | ForEach-Object { [string]$_.Name })
            if ($savedPasswordFile.Length -gt 0) { Add-Step -Step 'Vault' -Item 'Saved vault password' -Result 'WARN' -Detail "$savedPasswordFile holds the OLD vault password. Save the new one with Save-PSCatToolsVaultPassword.ps1 -Force, or the nightly backup fails." }
            if ($leftNames.Count -eq 0) { Add-Step -Step 'Vault' -Item 'Vault names' -Result 'DONE' -Detail 'checked: no SecretStore vault name of the earlier setup is left' }
            else { Add-Step -Step 'Vault' -Item 'Vault names' -Result 'WARN' -Detail "still registered after the clean-up: $($leftNames -join ', '). Each points to the new store and shares its secrets and its password." }
        }
        $registeredVault = @(Get-SecretVault -Name $VaultName -ErrorAction SilentlyContinue)
        if ($registeredVault.Count -gt 0) {
            if ([string]$registeredVault[0].ModuleName -ne 'Microsoft.PowerShell.SecretStore') {
                throw "A vault named '$VaultName' is registered with a different module ($($registeredVault[0].ModuleName)). Pick another -VaultName."
            }
            $vaultWasThere = $true
            Add-Step -Step 'Vault' -Item $VaultName -Result 'SKIP' -Detail "already registered (module=$($registeredVault[0].ModuleName))"
        } elseif ($PSCmdlet.ShouldProcess($VaultName, 'Register-SecretVault -ModuleName Microsoft.PowerShell.SecretStore (no -DefaultVault)')) {
            Register-SecretVault -Name $VaultName -ModuleName 'Microsoft.PowerShell.SecretStore'
            $registeredVault = @(Get-SecretVault -Name $VaultName -ErrorAction Stop)
            if ($registeredVault.Count -eq 0) { throw "Register-SecretVault finished but vault '$VaultName' is not listed." }
            Add-Step -Step 'Vault' -Item $VaultName -Result 'DONE' -Detail 'registered for this user (SecretStore keeps its default protection: password, prompt)'
        } else {
            $script:PlanOnly = $true
            Add-Step -Step 'Vault' -Item $VaultName -Result 'WOULD' -Detail 'register vault (module Microsoft.PowerShell.SecretStore)'
        }
        $otherStores = @(Get-SecretVault -ErrorAction SilentlyContinue | Where-Object { ([string]$_.ModuleName -eq 'Microsoft.PowerShell.SecretStore') -and ([string]$_.Name -ne $VaultName) })
        if ($otherStores.Count -gt 0) {
            Add-Step -Step 'Vault' -Item 'Other SecretStore vaults' -Result 'INFO' -Detail "$($otherStores.Count) other vault name(s) use the same per-user SecretStore ($(@($otherStores | ForEach-Object { [string]$_.Name }) -join ', ')); secrets are shared across those names"
        }
    }

    # ---------- 4. Device credential ----------
    Write-Say ''
    Write-Say 'Step 3 of 4: the login for the devices ...'
    # The password belongs to the SecretStore of this Windows account, not to one vault name, and it is created at the
    # first access, not when a vault is registered. So the text says what to do in either case.
    if ($script:PlanOnly -or $WhatIfPreference) {
        Write-Say '  (Not done in this run: the vault is not opened, so no password and no login are asked for.)'
    } elseif ($storeWasReset) {
        Write-Say '  The store is new and empty. You are asked for the user name and password of the device login; the vault may ask for its new password once more.'
    } elseif ($vaultWasThere) {
        Write-Say ("  This Windows account already has the vault '{0}' from an earlier setup." -f $VaultName) 'Yellow'
        Write-Say '  If a vault password was chosen then, enter that one. If you are asked to create a password instead, none was chosen yet.'
    } else {
        Write-Say '  If you are asked to create a vault password (twice), choose one now. If you are asked to enter one, this Windows account already has a vault password: use that.'
        Write-Say '  Then you are asked for the user name and password of the device login.'
    }
    if ($script:PlanOnly -or $WhatIfPreference) {
        Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'WOULD' -Detail "check vault '$VaultName' (this asks for the SecretStore password) and prompt for the device account only if the secret is absent (plan mode does not access the vault)"
    } elseif ($PSCmdlet.ShouldProcess("vault '$VaultName'", "Check for secret '$CredentialSecretName' and, if absent (or -ReplaceCredential), prompt for the device account and store it. The first vault access prompts you to create the SecretStore password.")) {
        if (-not $storeWasReset) { Write-Host "You may now be asked to create (or enter) the SecretStore password for vault '$VaultName'." }
        try {
            $secretInfo = @(Get-SecretInfo -Name $CredentialSecretName -Vault $VaultName)
        } catch {
            # Whatever went wrong here, the vault was not read. Say what that means; the vault module's own words follow.
            $vaultSaid = $_.Exception.Message
            if ($storeWasReset) {
                throw "The store was erased and has a NEW password, but the vault '$VaultName' could not be opened afterwards, so no device login is stored yet. settings.json and inventory.json were not changed. Start the setup again, answer u at the question about the existing vault, and enter the NEW password. (The vault module said: $vaultSaid)"
            }
            $lead = "The vault '$VaultName' could not be opened."
            if ($vaultSaid -match 'valid password is required') { $lead = "The vault password was not accepted, so the vault '$VaultName' stayed locked." }
            throw "$lead settings.json and inventory.json were not changed; folders created in step 1, and a vault registered in step 2, stay. Start the setup again and enter the vault password that was chosen earlier for this Windows account. If that password is lost, start the setup again (without -ExistingVault) and answer d at the question about the existing vault: after you type DELETE, that erases every secret stored for this account, also those of other tools, and lets you choose a new password. (The vault module said: $vaultSaid)"
        }
        if (($secretInfo.Count -gt 0) -and (-not $ReplaceCredential)) {
            $loginStored = $true
            Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'SKIP' -Detail "already stored (type=$($secretInfo[0].Type)); use -ReplaceCredential to enter it again"
            if ([string]$secretInfo[0].Type -ne 'PSCredential') { Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'WARN' -Detail "the stored secret is type $($secretInfo[0].Type); the tool expects a PSCredential" }
        } else {
            # What the account must be able to do is a sentence of the platform file (Defaults.LoginNote).
            $loginNote = Get-PlatformText -Platform $loginPlatform -Rows $script:PlatformRows -Field 'LoginNote'
            if ($loginNote.Length -eq 0) { $loginNote = 'The account must be allowed to show the whole configuration of the device.' }
            Write-Say ('  ' + $loginNote) 'Yellow'
            Write-Say "  It is stored as '$CredentialSecretName'."
            $ownLogin = Get-PlatformText -Platform $loginPlatform -Rows $script:PlatformRows -Field 'LoginName'
            # vault names do not tell upper from lower case
            $sharedWith = @($script:PlatformRows | Where-Object { ([string]$_.Name -cne $loginPlatform) -and ([string]$_.LoginName -ieq $CredentialSecretName) -and ([string]$_.LoginName -ine $ownLogin) } | ForEach-Object { [string]$_.Name })
            if ($sharedWith.Count -gt 0) {
                Write-Say ("  Note: the menu suggests that same name for devices of another kind ({0}). If those use another account, give this device a login name of its own later with [E]." -f ($sharedWith -join ', ')) 'Yellow'
            } elseif (@($script:PlatformRows | Where-Object { [string]$_.LoginName -ine $CredentialSecretName }).Count -gt 0) {
                Write-Say '  A device of another kind that you add later gets a login of its own; the menu asks for it then.'
            }
            $credential = Get-Credential -Message "Account for device '$nameAfter' ($entryAddressAfter). It is stored in vault '$VaultName' as secret '$CredentialSecretName'."
            if ($null -eq $credential) { throw 'No credential was entered.' }
            try {
                if ($ReplaceCredential) { Set-Secret -Name $CredentialSecretName -Secret $credential -Vault $VaultName } else { Set-Secret -Name $CredentialSecretName -Secret $credential -Vault $VaultName -NoClobber }
            } finally {
                $credential = $null
            }
            $secretInfo = @(Get-SecretInfo -Name $CredentialSecretName -Vault $VaultName)
            if ($secretInfo.Count -ne 1) { throw "Set-Secret finished but '$CredentialSecretName' is not listed exactly once in vault '$VaultName'." }
            $loginStored = $true
            Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'DONE' -Detail "stored (type=$($secretInfo[0].Type))"
            Add-Step -Step 'Credential' -Item 'SecretStore password' -Result 'INFO' -Detail 'record the SecretStore password you chose in your password manager: Reset-SecretStore is the only recovery and it erases every secret in the store'
        }
        $store = Get-SecretStoreConfiguration
        Add-Step -Step 'Credential' -Item 'SecretStore configuration' -Result 'INFO' -Detail "Authentication=$($store.Authentication) Interaction=$($store.Interaction) PasswordTimeout=$($store.PasswordTimeout)s"
        if ([string]$store.Authentication -ne 'Password') { Add-Step -Step 'Credential' -Item 'SecretStore configuration' -Result 'WARN' -Detail 'Authentication is not Password: secrets are readable without a password. Left unchanged.' }
        if ([string]$store.Interaction -ne 'Prompt') { Add-Step -Step 'Credential' -Item 'SecretStore configuration' -Result 'WARN' -Detail 'Interaction is not Prompt: an interactive run will not be asked for the password. Left unchanged.' }
    } else {
        $script:PlanOnly = $true
        Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'WOULD' -Detail "declined: the vault was not accessed"
    }

    if ($resetStarted -and (-not $loginStored)) {
        Add-Step -Step 'Credential' -Item $CredentialSecretName -Result 'FAIL' -Detail 'the store was erased, but no device login was stored after it (a later step was declined or left out). Start the setup again, answer u, and enter the NEW vault password.'
    }

    # ---------- 5. Write settings.json and inventory.json (validated in step 1e) ----------
    Write-Say ''
    Write-Say 'Step 4 of 4: writing settings.json and inventory.json (a copy of each is saved first) ...'
    if ($configPlans.Count -eq 0) { Write-Say '  [nothing to do] the values are already in both files (or a note above says why a file is left as it is).' }
    foreach ($plan in $configPlans) { Write-JsonEditPlan -Plan $plan -WhatIf:$WhatIfPreference }
} catch {
    if ($script:StoppedAtQuestion) {
        $exitCode = 2
        Add-Step -Step 'Question' -Item 'Setup stopped' -Result 'INFO' -Detail $_.Exception.Message
    } else {
        $exitCode = 1
        $script:FatalStop = $true
        Add-Step -Step 'FATAL' -Item 'Setup stopped' -Result 'FAIL' -Detail $_.Exception.Message
    }
}

Write-SetupLog -Text ($script:Rows | Format-Table -Property Result, Step, Item -AutoSize | Out-String -Width 200)
$failed = @($script:Rows | Where-Object { $_.Result -eq 'FAIL' }).Count
$warned = @($script:Rows | Where-Object { $_.Result -eq 'WARN' }).Count
if ($failed -gt 0) { $exitCode = 1 }
Write-Say ''
if ($script:StoppedAtQuestion -and ($exitCode -eq 2)) {
    Write-Say 'The setup stopped at a question. Nothing was changed.' 'Yellow'
    Write-Say 'To go on, start it again when you are ready and answer the questions. (If it said that it cannot ask, use a normal PowerShell 7 window.)'
} elseif ($script:FatalStop) {
    Write-Say 'The setup stopped before it was finished. The FAILED line(s) above say why.' 'Red'
} elseif ($failed -gt 0) {
    Write-Say ('The setup ran to its end, but {0} step(s) FAILED (see above). Fix them and start it again; it only does what is still missing.' -f $failed) 'Red'
} elseif ($WhatIfPreference) {
    Write-Say 'That is what the setup would do. Nothing was changed. Start it again without -WhatIf to do it.'
} else {
    Write-Say ('The setup is finished ({0} note(s) above).' -f $warned) 'Green'
    Write-Say 'Next, in the menu (Manage-PSCatToolsDevices.ps1): if the SSH key of your device is not trusted yet, the menu asks whether to trust it.'
    Write-Say 'T trusts a key and takes the first backup of one device; N backs up every device. A, E and R add, change and remove devices.'
}
if ($resetStarted -and (($exitCode -ne 0) -or (-not $loginStored))) {
    Write-Say 'About the vault: the reset of the store was started in this run, so treat every secret that was in it as ERASED.' 'Red'
    if ($storeWasReset) { Write-Say 'The store has the NEW password you chose. No device login is stored in it yet. Start the setup again, answer u, and enter the NEW password.' 'Red' }
    else { Write-Say 'It is not certain that a new password was set. Start the setup again: answer u if you did set one, otherwise d.' 'Red' }
}
if ($script:LogPath.Length -gt 0) { Write-Say ('Log file: {0}' -f $script:LogPath) }
Write-Say ('Finished with exit code {0}.' -f $exitCode)
exit $exitCode
