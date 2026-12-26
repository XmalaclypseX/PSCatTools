#Requires -Version 7.6
<#
.SYNOPSIS
    Get-PSCatToolsConfigAudit - READ-ONLY, offline check of the configs that PSCatTools has already saved: unsaved changes,
    secrets (flagged, values hidden), weak management settings, backup age, and a text search across all saved configs.

.DESCRIPTION
    Nothing here contacts a switch, reads the vault or changes a file. It reads settings.json and inventory.json in -ConfigPath
    and, under Paths.BackupRoot, each switch folder's owner.json, last-backup.json, Current\running-config.txt and
    Current\startup-config.txt.

    Sections (choose with -Show; default All):
      Age       when each switch was last backed up successfully, and which are overdue (settings Report.StaleBackupDays).
      Unsaved   switches whose saved running-config and startup-config differ, with the differing lines.
      Secrets   every config line that holds a secret: what it is, how it is stored (plain text, type 7, a hash ...) and a
                level. The secret itself is never printed: the line is shown with the value replaced by <hidden>.
      Security  common management-plane weaknesses (Telnet, plain HTTP, SNMP v1/v2c, VTY lines without an access list ...).

    -Find searches the saved configs for a text instead and prints the matching lines, with secrets hidden.

    Levels: High = readable or easily reversed / clearly weak, Medium = dated or worth a look, Low and Info = for information.
    Best effort: the rules cover common Cisco IOS / IOS-XE / NX-OS syntax. A config without findings is not thereby secure, a
    finding can be intended, and a line these rules do not know can still hold a secret.

    The only thing this script can write is the file named with -OutFile, and only when that file does not exist yet.

.PARAMETER ConfigPath
    Folder that holds settings.json and inventory.json (default: this script's folder).
.PARAMETER Device
    Only switches whose inventory name or folder name matches one of these (wildcards allowed).
.PARAMETER Show
    Which sections to print: All, Age, Unsaved, Secrets, Security.
.PARAMETER MinimumLevel
    Leave out secrets and findings below this level (default Low, so Info is left out; use Info to see everything).
.PARAMETER Find
    Text to search for in the saved running-configs (not case-sensitive). With -Regex it is a regular expression.
.PARAMETER Regex
    Treat -Find as a regular expression.
.PARAMETER IncludeStartup
    With -Find: search the saved startup-configs too.
.PARAMETER OutFile
    Also write the result to this NEW file: the printed text (any name), or rows for a spreadsheet when the name ends in
    .csv (one row per item of the sections shown, or per search hit). An existing file is never overwritten: the script
    stops instead. The file holds no secret value, but it does say where the weak spots are.
.PARAMETER PassThru
    Emit the audit objects (one per switch folder), or the search hits, to the pipeline as well.

.EXAMPLE
    pwsh -NoProfile -File .\Get-PSCatToolsConfigAudit.ps1
.EXAMPLE
    pwsh -NoProfile -File .\Get-PSCatToolsConfigAudit.ps1 -Show Secrets -MinimumLevel High
.EXAMPLE
    pwsh -NoProfile -File .\Get-PSCatToolsConfigAudit.ps1 -Find 'ip helper-address'

.NOTES
    Tested floor : PowerShell 7.6. Parsed, linted and run on Linux against saved configs of simulated switches; not run on Windows.
    Cmdlets used : Import-Module, ConvertFrom-Json, Where-Object, ForEach-Object, Sort-Object, Select-Object, Group-Object,
                   Measure-Object, Write-Host. Everything else is .NET (System.IO) or the shared module PSCatTools.Common.psm1.
    Exit codes   : 0 = ran (whatever it found) | 3 = could not run (settings, folder or pattern problem).
    Expected     : a summary line, then one block per section. With no backups yet it says so and exits 0.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidateNotNullOrEmpty()]
    [string[]]$Device,

    [ValidateSet('All', 'Age', 'Unsaved', 'Secrets', 'Security')]
    [string[]]$Show = @('All'),

    [ValidateSet('High', 'Medium', 'Low', 'Info')]
    [string]$MinimumLevel = 'Low',

    [ValidateNotNullOrEmpty()]
    [string]$Find,

    [switch]$Regex,

    [switch]$IncludeStartup,

    [ValidateNotNullOrEmpty()]
    [string]$OutFile,

    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ExitCode = 3
$script:Lines = [System.Collections.Generic.List[string]]::new()
$script:Emit = @()
$script:CsvRows = @()
$script:CsvColumns = @('Switch', 'Type', 'Level', 'Rule', 'Lines', 'What', 'Advice')

function Write-AuditLine {
    # Prints one line and keeps it for -OutFile.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = '')
    $script:Lines.Add($Text)
    Write-Host $Text
}

function Format-AuditTable {
    # Plain fixed-width table (no truncation): Column = property names, Row = objects.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string[]]$Column,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Row
    )
    $widths = @{}
    foreach ($name in $Column) { $widths[$name] = $name.Length }
    foreach ($entry in $Row) {
        foreach ($name in $Column) {
            $length = ([string]$entry.$name).Length
            if ($length -gt $widths[$name]) { $widths[$name] = $length }
        }
    }
    $last = $Column[$Column.Count - 1]
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add((@($Column | ForEach-Object { if ($_ -eq $last) { $_ } else { $_.PadRight($widths[$_]) } }) -join '  '))
    $out.Add((@($Column | ForEach-Object { '-' * $widths[$_] }) -join '  '))
    foreach ($entry in $Row) {
        $out.Add(((@($Column | ForEach-Object { if ($_ -eq $last) { [string]$entry.$_ } else { ([string]$entry.$_).PadRight($widths[$_]) } }) -join '  ').TrimEnd()))
    }
    return $out.ToArray()
}

function ConvertTo-CsvField {
    # One CSV field: quoted, quotes doubled, and a leading = + - @ neutralised so a spreadsheet does not run it as a formula.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $value = [string]$Text
    if ($value -match '^[=+\-@\t\r]') { $value = "'" + $value }
    return '"' + $value.Replace('"', '""') + '"'
}

try {
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop

    $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    $settingsPath = [System.IO.Path]::Combine($configDirectory, 'settings.json')
    $paths = Get-PSCatToolsDataPath -SettingsPath $settingsPath
    if (-not $paths.Ok) { throw [string]$paths.Problem }
    if (([string]$paths.BackupRoot.Problem).Length -gt 0) { throw "Paths.BackupRoot in settings.json cannot be used: $([string]$paths.BackupRoot.Problem)." }
    $backupRoot = [string]$paths.BackupRoot.Resolved

    # Where the new file would go is settled before any work, so a refusal costs nothing.
    $outPath = ''
    if ($PSBoundParameters.ContainsKey('OutFile')) {
        $outPath = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile))
        if ([System.IO.File]::Exists($outPath) -or [System.IO.Directory]::Exists($outPath)) { throw "-OutFile '$outPath' already exists. This script never overwrites a file: name a new one." }
        if (-not [System.IO.Directory]::Exists([System.IO.Path]::GetDirectoryName($outPath))) { throw "-OutFile: the folder '$([System.IO.Path]::GetDirectoryName($outPath))' does not exist." }
    }

    $staleDays = 2
    $inventoryNames = [string[]]@()
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    try {
        $settingsDocument = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($settingsPath, $utf8)) -DateKind String -ErrorAction Stop
        $reportNode = $settingsDocument.PSObject.Properties['Report']
        if (($null -ne $reportNode) -and ($null -ne $reportNode.Value) -and ($null -ne $reportNode.Value.PSObject.Properties['StaleBackupDays'])) {
            $parsedDays = 0
            if ([int]::TryParse([string]$reportNode.Value.PSObject.Properties['StaleBackupDays'].Value, [ref]$parsedDays) -and ($parsedDays -ge 0) -and ($parsedDays -le 3650)) { $staleDays = $parsedDays }
        }
    }
    catch { Write-Verbose "Report.StaleBackupDays could not be read; 2 days is used: $($_.Exception.Message)" }
    $inventoryPath = [System.IO.Path]::Combine($configDirectory, 'inventory.json')
    $inventoryNote = ''
    if ([System.IO.File]::Exists($inventoryPath)) {
        try {
            $inventoryDocument = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($inventoryPath, $utf8)) -DateKind String -ErrorAction Stop
            $deviceNode = $inventoryDocument.PSObject.Properties['Devices']
            if ($null -ne $deviceNode) {
                $inventoryNames = [string[]]@(@($deviceNode.Value) | Where-Object { ($null -ne $_) -and ($null -ne $_.PSObject.Properties['Name']) -and (($null -eq $_.PSObject.Properties['Enabled']) -or ($_.PSObject.Properties['Enabled'].Value -ne $false)) } | ForEach-Object { [string]$_.PSObject.Properties['Name'].Value })
            }
        }
        catch { $inventoryNote = "inventory.json could not be read, so switches without any backup are not listed: $($_.Exception.Message)" }
    }
    else { $inventoryNote = 'inventory.json was not found, so switches without any backup are not listed.' }

    if (-not [System.IO.Directory]::Exists($backupRoot)) {
        Write-AuditLine "PSCatTools saved-config audit: the backup folder does not exist yet ($backupRoot). Run a backup first."
        $script:ExitCode = 0
    }
    elseif ($PSBoundParameters.ContainsKey('Find')) {
        $deviceFilter = [string[]]@()
        if ($PSBoundParameters.ContainsKey('Device')) { $deviceFilter = [string[]]@($Device) }
        $hits = @()
        # Secrets patterns of the platform files hide more in the lines that are shown (the built-in rules always apply).
        $platformSecret = $null
        try { $platformSecret = Get-PSCatToolsPlatformSecret -ToolRoot $PSScriptRoot -ConfigPath $configDirectory } catch { $platformSecret = $null }
        try { $hits = @(Find-PSCatToolsConfigText -BackupRoot $backupRoot -Pattern $Find -Regex:$Regex -IncludeStartup:$IncludeStartup -DeviceName $deviceFilter -PlatformSecret $platformSecret) }
        catch { throw "The search could not run (is the pattern a valid regular expression?): $($_.Exception.Message)" }
        # The text searched for is not repeated here: it would end up in -OutFile and in a transcript, and it may be sensitive.
        Write-AuditLine ("PSCatTools search in saved configs (offline; secrets hidden){0} under {1}" -f $(if ($Regex) { ', regular expression' } else { '' }), $backupRoot)
        if ($hits.Count -eq 0) { Write-AuditLine 'No saved config has a matching line.' }
        else {
            $rows = @($hits | ForEach-Object { [pscustomobject]@{ Switch = $_.Device; File = $_.File; Line = $_.Number; Section = $_.Section; Text = $_.Text } })
            foreach ($line in @(Format-AuditTable -Column @('Switch', 'File', 'Line', 'Section', 'Text') -Row $rows)) { Write-AuditLine $line }
            Write-AuditLine ''
            Write-AuditLine ("{0} matching line(s) on {1} switch(es)." -f $hits.Count, @($hits | Group-Object -Property Device).Count)
        }
        $script:Emit = $hits
        $script:CsvColumns = @('Switch', 'File', 'Line', 'Section', 'Text')
        $script:CsvRows = @($hits | ForEach-Object { [pscustomobject]@{ Switch = $_.Device; File = $_.File; Line = [string]$_.Number; Section = $_.Section; Text = $_.Text } })
        $script:ExitCode = 0
    }
    else {
        # The rules for each saved config go by the platform its backup recorded (last-backup.json, from release 1.1 on),
        # looked up in the platform files; a folder without a recorded platform is judged from its text.
        $platformAudit = $null
        $platformSecret = $null
        try {
            $platformAudit = Get-PSCatToolsPlatformAudit -ToolRoot $PSScriptRoot -ConfigPath $configDirectory
            $platformSecret = Get-PSCatToolsPlatformSecret -ToolRoot $PSScriptRoot -ConfigPath $configDirectory
        }
        catch { Write-AuditLine ("Note: the platform files could not be read ({0}), so every saved config is judged from its text." -f $_.Exception.Message) }
        $audits = @(Get-PSCatToolsFleetAudit -BackupRoot $backupRoot -StaleDays $staleDays -PlatformAudit $platformAudit -PlatformSecret $platformSecret)
        if ($PSBoundParameters.ContainsKey('Device')) {
            $audits = @($audits | Where-Object { $audit = $_; @($Device | Where-Object { ([string]$audit.Device -like $_) -or ([string]$audit.Folder -like $_) }).Count -gt 0 })
        }
        $sections = @($Show | ForEach-Object { $_ })
        if ($sections -contains 'All') { $sections = @('Age', 'Unsaved', 'Secrets', 'Security') }
        $order = [string[]]@('Info', 'Low', 'Medium', 'High')
        $minimum = [array]::IndexOf($order, $MinimumLevel)
        $withConfig = @($audits | Where-Object { $_.HasConfig })
        $backedUp = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($audit in $audits) { [void]$backedUp.Add([string]$audit.Device) }
        $neverBackedUp = @($inventoryNames | Where-Object { -not $backedUp.Contains($_) })
        if ($PSBoundParameters.ContainsKey('Device')) { $neverBackedUp = @($neverBackedUp | Where-Object { $name = $_; @($Device | Where-Object { $name -like $_ }).Count -gt 0 }) }

        $label = { param($Audit) if ([string]$Audit.Folder -ieq [string]$Audit.Device) { [string]$Audit.Device } else { "$([string]$Audit.Device) [folder $([string]$Audit.Folder)]" } }
        $allSecrets = @($withConfig | ForEach-Object { $audit = $_; @($audit.Secrets) | ForEach-Object { [pscustomobject]@{ Switch = (& $label $audit); Line = $_.Number; Level = $_.Level; Kind = $_.Kind; StoredAs = $_.Storage; Note = $_.Note; Section = $_.Section; Text = $_.Text } } })
        $allFindings = @($withConfig | ForEach-Object { $audit = $_; @($audit.Findings) | ForEach-Object { [pscustomobject]@{ Switch = (& $label $audit); Level = $_.Level; Rule = $_.Id; Lines = $_.Lines; What = $_.Title; Advice = $_.Advice } } })
        $shownSecrets = @($allSecrets | Where-Object { [array]::IndexOf($order, [string]$_.Level) -ge $minimum })
        $shownFindings = @($allFindings | Where-Object { [array]::IndexOf($order, [string]$_.Level) -ge $minimum })
        # A folder kept under a switch's old name is listed, but it is not expected to be backed up or saved any more.
        $unsavedAudits = @($withConfig | Where-Object { ([string]$_.Unsaved.State -eq 'Unsaved') -and (([string]$_.RenamedTo).Length -eq 0) })
        # A PAN-OS firewall has no startup-config: 'not known' with the advice to switch it on would be wrong for it. The
        # same holds for every platform whose configuration is not checked with the Cisco rules.
        $unknownSaved = @($withConfig | Where-Object { ([string]$_.Unsaved.State -eq 'NotKnown') -and (([string]$_.RenamedTo).Length -eq 0) -and ([string]$_.Rules -ceq 'Cisco') })
        $overdue = @($withConfig | Where-Object { $_.Overdue })

        Write-AuditLine "PSCatTools saved-config audit (offline: no switch was contacted, no secret value is shown)"
        Write-AuditLine "Backup folder: $backupRoot"
        Write-AuditLine ("Switch folders with a saved config: {0} | never backed up: {1} | backup overdue: {2} | not saved to startup: {3} | secrets: {4} High, {5} Medium, {6} other | settings to check: {7} High, {8} Medium" -f $withConfig.Count, $neverBackedUp.Count, $overdue.Count, $unsavedAudits.Count,
            @($allSecrets | Where-Object { $_.Level -eq 'High' }).Count, @($allSecrets | Where-Object { $_.Level -eq 'Medium' }).Count, @($allSecrets | Where-Object { $_.Level -notin @('High', 'Medium') }).Count,
            @($allFindings | Where-Object { $_.Level -eq 'High' }).Count, @($allFindings | Where-Object { $_.Level -eq 'Medium' }).Count)
        if ($inventoryNote.Length -gt 0) { Write-AuditLine "Note: $inventoryNote" }

        if ($sections -contains 'Age') {
            Write-AuditLine ''
            Write-AuditLine ("== Backup age (overdue after {0} day(s); settings Report.StaleBackupDays) ==" -f $staleDays)
            $ageRows = @($withConfig | Sort-Object -Property Device | ForEach-Object {
                    $lastText = 'not recorded yet'
                    $ageText = ''
                    if ($null -ne $_.LastCheckUtc) {
                        $lastText = ([datetime]$_.LastCheckUtc).ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
                        $ageText = ([double]$_.AgeDays).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture)
                    }
                    [pscustomobject]@{ Switch = [string]$_.Device; Folder = [string]$_.Folder; LastGoodBackupUtc = $lastText; AgeDays = $ageText; State = $(if (([string]$_.RenamedTo).Length -gt 0) { "old name, now $([string]$_.RenamedTo)" } elseif ($_.Overdue) { 'OVERDUE' } elseif ($null -eq $_.LastCheckUtc) { 'recorded by the next backup' } else { 'ok' }); LastChangeOnSwitch = [string]$_.Header.ChangedAt; By = [string]$_.Header.ChangedBy }
                })
            if ($ageRows.Count -eq 0) { Write-AuditLine 'No saved config was found.' }
            else { foreach ($line in @(Format-AuditTable -Column @('Switch', 'Folder', 'LastGoodBackupUtc', 'AgeDays', 'State', 'LastChangeOnSwitch', 'By') -Row $ageRows)) { Write-AuditLine $line } }
            if ($neverBackedUp.Count -gt 0) { Write-AuditLine ("Never backed up (in the inventory, no folder): {0}" -f ($neverBackedUp -join ', ')) }
        }

        if ($sections -contains 'Unsaved') {
            Write-AuditLine ''
            Write-AuditLine '== Unsaved changes (saved running-config compared with saved startup-config) =='
            if ($unsavedAudits.Count -eq 0) { Write-AuditLine 'No switch has a running-config that differs from its startup-config.' }
            foreach ($audit in @($unsavedAudits | Sort-Object -Property Device)) {
                $who = ''
                if (([string]$audit.Header.ChangedAt).Length -gt 0) { $who = " Last change, as the switch states it: $([string]$audit.Header.ChangedAt)$(if (([string]$audit.Header.ChangedBy).Length -gt 0) { " by $([string]$audit.Header.ChangedBy)" })." }
                Write-AuditLine ("{0}: NOT SAVED - {1} line(s) only in running, {2} only in startup.{3}" -f [string]$audit.Device, @($audit.Unsaved.OnlyRunning).Count, @($audit.Unsaved.OnlyStartup).Count, $who)
                foreach ($line in @($audit.Unsaved.OnlyRunning | Select-Object -First 40)) { Write-AuditLine "    running only:  $line" }
                foreach ($line in @($audit.Unsaved.OnlyStartup | Select-Object -First 40)) { Write-AuditLine "    startup only:  $line" }
                $more = (@($audit.Unsaved.OnlyRunning).Count + @($audit.Unsaved.OnlyStartup).Count) - (@($audit.Unsaved.OnlyRunning | Select-Object -First 40).Count + @($audit.Unsaved.OnlyStartup | Select-Object -First 40).Count)
                if ($more -gt 0) { Write-AuditLine "    ... and $more more line(s)" }
            }
            if ($unknownSaved.Count -gt 0) { Write-AuditLine ("Not known (no startup-config saved; set IncludeStartupConfig to true for the backup activity): {0}" -f ((@($unknownSaved | ForEach-Object { [string]$_.Device } | Sort-Object)) -join ', ')) }
        }

        if ($sections -contains 'Secrets') {
            Write-AuditLine ''
            Write-AuditLine ("== Secrets in the saved configs (values hidden; level {0} and above) ==" -f $MinimumLevel)
            if ($shownSecrets.Count -eq 0) { Write-AuditLine 'No secret at this level was found by the rules.' }
            else {
                $secretRows = @($shownSecrets | Sort-Object -Property @{ Expression = { [array]::IndexOf($order, [string]$_.Level) }; Descending = $true }, Switch, Line)
                foreach ($line in @(Format-AuditTable -Column @('Switch', 'Line', 'Level', 'Kind', 'StoredAs', 'Text') -Row $secretRows)) { Write-AuditLine $line }
                Write-AuditLine ''
                foreach ($group in @($shownSecrets | Group-Object -Property StoredAs | Sort-Object -Property Count -Descending)) { Write-AuditLine ("  {0,5}  {1}" -f $group.Count, $group.Name) }
            }
            Write-AuditLine 'The saved config files themselves hold these secrets in full: keep the backup folder restricted.'
        }

        if ($sections -contains 'Security') {
            Write-AuditLine ''
            Write-AuditLine ("== Settings to check (level {0} and above; best effort, a finding can be intended) ==" -f $MinimumLevel)
            if ($shownFindings.Count -eq 0) { Write-AuditLine 'Nothing at this level was found by the rules.' }
            else {
                $findingRows = @($shownFindings | Sort-Object -Property @{ Expression = { [array]::IndexOf($order, [string]$_.Level) }; Descending = $true }, Rule, Switch)
                foreach ($line in @(Format-AuditTable -Column @('Switch', 'Level', 'Rule', 'Lines', 'What') -Row $findingRows)) { Write-AuditLine $line }
                Write-AuditLine ''
                Write-AuditLine 'What to do, per rule:'
                foreach ($group in @($shownFindings | Group-Object -Property Rule | Sort-Object -Property Name)) { Write-AuditLine ("  {0}: {1}" -f $group.Name, [string]$group.Group[0].Advice) }
            }
        }
        $script:Emit = $audits
        # The rows of a .csv follow the sections that were asked for.
        $csvRows = [System.Collections.Generic.List[object]]::new()
        if ($sections -contains 'Age') {
            foreach ($audit in @($withConfig | Sort-Object -Property Device)) {
                $lastText = if ($null -ne $audit.LastCheckUtc) { ([datetime]$audit.LastCheckUtc).ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture) + ' UTC' } else { 'not recorded yet' }
                $csvRows.Add([pscustomobject]@{ Switch = (& $label $audit); Type = 'Backup age'; Level = $(if ($audit.Overdue) { 'High' } else { 'Info' }); Rule = $(if ($audit.Overdue) { 'OVERDUE' } else { 'ok' }); Lines = ''; What = "last good backup $lastText"; Advice = '' })
            }
            foreach ($name in $neverBackedUp) { $csvRows.Add([pscustomobject]@{ Switch = $name; Type = 'Backup age'; Level = 'High'; Rule = 'NEVER'; Lines = ''; What = 'in the inventory, no backup folder'; Advice = '' }) }
        }
        if ($sections -contains 'Unsaved') {
            foreach ($audit in @($unsavedAudits | Sort-Object -Property Device)) {
                foreach ($line in @($audit.Unsaved.OnlyRunning)) { $csvRows.Add([pscustomobject]@{ Switch = (& $label $audit); Type = 'Unsaved'; Level = 'Medium'; Rule = 'running only'; Lines = ''; What = $line; Advice = '' }) }
                foreach ($line in @($audit.Unsaved.OnlyStartup)) { $csvRows.Add([pscustomobject]@{ Switch = (& $label $audit); Type = 'Unsaved'; Level = 'Medium'; Rule = 'startup only'; Lines = ''; What = $line; Advice = '' }) }
            }
        }
        if ($sections -contains 'Secrets') { foreach ($row in $shownSecrets) { $csvRows.Add([pscustomobject]@{ Switch = $row.Switch; Type = 'Secret'; Level = $row.Level; Rule = $row.Kind; Lines = [string]$row.Line; What = "$($row.StoredAs): $($row.Text)"; Advice = $row.Note }) } }
        if ($sections -contains 'Security') { foreach ($row in $shownFindings) { $csvRows.Add([pscustomobject]@{ Switch = $row.Switch; Type = 'Setting'; Level = $row.Level; Rule = $row.Rule; Lines = $row.Lines; What = $row.What; Advice = $row.Advice }) } }
        $script:CsvRows = $csvRows.ToArray()
        $script:ExitCode = 0
    }

    if (($outPath.Length -gt 0) -and ($script:ExitCode -eq 0)) {
        $content = ($script:Lines -join [System.Environment]::NewLine) + [System.Environment]::NewLine
        if ([System.IO.Path]::GetExtension($outPath) -ieq '.csv') {
            $csvColumns = @($script:CsvColumns)
            $csvLines = [System.Collections.Generic.List[string]]::new()
            $csvLines.Add(($csvColumns -join ','))
            foreach ($row in @($script:CsvRows)) { $csvLines.Add((@($csvColumns | ForEach-Object { ConvertTo-CsvField -Text ([string]$row.$_) }) -join ',')) }
            $content = ($csvLines -join [System.Environment]::NewLine) + [System.Environment]::NewLine
        }
        # CreateNew fails if the file appeared in the meantime: nothing is ever overwritten.
        $stream = [System.IO.FileStream]::new($outPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $bytes = $utf8.GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
        }
        finally { $stream.Dispose() }
        Write-Host "Written to the new file $outPath"
    }
}
catch {
    $script:ExitCode = 3
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
}

if ($PassThru -and ($script:ExitCode -eq 0)) { $script:Emit }
exit $script:ExitCode
