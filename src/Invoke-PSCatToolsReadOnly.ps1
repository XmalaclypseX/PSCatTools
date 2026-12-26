#Requires -Version 7.6
<#
.SYNOPSIS
    Invoke-PSCatToolsReadOnly - strictly READ-ONLY Cisco IOS / IOS-XE / NX-OS backup, diff, CLI-collection and
    reporting tool (SolarWinds Kiwi CatTools style), driven by external JSON configuration.

.DESCRIPTION
    Activities (defined in activities.json, selected with -ActivityName):
      Device.Backup.RunningConfig   show running-config (+ optional show startup-config), noise-filtered unified diff,
                                    Current + dated Archive snapshots, retention pruning (-WhatIf / -Confirm aware).
      Device.CLI.ReadOnlyCommands   ordered read-only 'show' command lists, timestamped output per device.
      Device.Report                 Version / Inventory / ARP / MAC / Interfaces / Neighbors raw outputs + summary table.

    Read-only guarantees (defence in depth):
      1. No config-push, config-mode, save, copy, reload or upload code path exists in this file.
      2. Every command passes Test-ReadOnlyCommand (default-deny allowlist + denylist + pipe-modifier allowlist)
         inside Send-ShellLine. The only other ShellStream write is Send-EnableSecret: it sends the enable secret right
         after a gate-approved 'enable', refuses a secret that holds a line break or a control character, and never logs it.
      3. Activities are statically pre-flight validated BEFORE any SSH connection is opened.
      4. A config-mode prompt tripwire aborts the session without sending another command.
      5. Device side: use TACACS+ command authorization / parser view (IOS, IOS-XE) or a custom RBAC role (NX-OS).

    Exit codes: 0 = all OK | 1 = at least one Failed (and nothing blocked) | 2 = at least one BlockedByReadOnlyPolicy
    (takes precedence over 1) | 3 = fatal config/policy/prerequisite error.
    Archive pruning: after backups, files named (running|startup)-config_<yyyyMMdd-HHmmss>.(txt|diff) directly inside
    <BackupRoot>\<Folder>\Archive that exceed Retention.ArchiveKeepCount / ArchiveKeepDays are deleted LOCALLY (the newest snapshot is
    never deleted; -WhatIf and -Confirm apply). Prune, report and alert failures are logged and printed as WARNING and never change the
    exit code (the exit code is fixed from the per-device results before post-processing starts).

.PARAMETER ActivityName
    One or more activity names from activities.json (wildcards allowed). Left out, every activity runs (all of them are
    read-only). Comma-separated values inside one string are also accepted
    (pwsh -File passes array parameters as a single string), e.g. -ActivityName 'Backup.Running,Report.Mac'.
    Folder naming: backups and output files go to <BackupRoot>\<Folder> and <OutputRoot>\<Folder>, where <Folder> is the hostname the
    device shows in its CLI prompt (e.g. SW-ACCESS-01). If the prompt cannot be learned, or the hostname is not a safe folder name
    (ASCII letters, digits, '.', '_', '-'; max 64; not a reserved Windows name; not 'Reports'), the inventory Name is used and a WARN is logged.
    -DeviceFilter and -GroupFilter are NOT comma-split: under pwsh -File pass a single pattern (wildcards allowed) per run.
    A renamed device starts a new folder (and a new first backup).
.PARAMETER Command
    One or more read-only show commands to run once on the selected switches, without an entry in activities.json, for example
    -Command 'show ip interface brief'. They run as the built-in activity AdHoc: the same read-only gate and pre-flight apply,
    a command that is not allowed is blocked before any switch is contacted, and -DeviceFilter / -GroupFilter narrow the
    targets. The answers are printed and saved under <OutputRoot>\<Folder>\AdHoc, exactly as the switch gave them: a command
    such as 'show running-config' therefore puts passwords and keys on the screen and into any transcript. Not combined with
    -ActivityName or -RetryFailed. Such a run leaves status.json and the list of outstanding failures alone and sends no
    alert; because nothing is remembered, each such run with a wrong saved login is refused by up to
    Security.AuthFailureLimit switches again.
    Under pwsh -File give one command per run (the value is not split at commas).
.PARAMETER VaultPasswordFile
    For runs with nobody at the keyboard: the file that Save-PSCatToolsVaultPassword.ps1 wrote. The vault is unlocked with it
    for this run, so no password prompt appears. %NAME% is expanded as in the data folders. Only the Windows account that
    created the file can read it, so the run must be started by that account, on that PC.
.PARAMETER DeviceFilter
    Restrict to devices whose Name matches any of these (wildcards allowed).
.PARAMETER GroupFilter
    Restrict to devices that are members of any of these inventory groups.
.PARAMETER ConfigPath
    Directory containing settings.json, inventory.json and activities.json (default: script folder).
.PARAMETER ThrottleLimit
    Parallel device sessions (default: settings Throttle.MaxParallelThreads).
.PARAMETER TrustNewHostKeys
    Pass -AcceptKey to New-SSHSession (initial onboarding only; forces ThrottleLimit 1). Default behaviour passes -ErrorOnUntrusted.
.PARAMETER UseNewRunspace
    Create a fresh runspace for every device (ForEach-Object -Parallel -UseNewRunspace).
.PARAMETER PassThru
    Emit structured result objects to the pipeline.
.PARAMETER RetryFailed
    Re-run only what is still outstanding in <LogRoot>\status.json: each device + activity pair that failed with a network, timeout,
    cut-off-capture, interrupted-run or skipped-login cause, limited to the activities named with -ActivityName (use '*' for all).
    Failures stay on that list until the same device and activity are run again, so a one-switch run or a fatal stop in between
    does not lose them. Authentication, host-key, policy and folder-collision failures are never retried automatically (an
    automatic retry could lock the account out). Cannot be combined with -DeviceFilter. Without -ActivityName, every activity is considered.
.PARAMETER RequireIntegrity
    Treat a mismatch between the *.ps1 / *.psm1 files and SHA256SUMS.txt (or a missing SHA256SUMS.txt) as fatal (exit 3). Without it, a
    mismatch is a printed and logged WARNING. Intended for scheduled runs. Note: this detects accidental change and casual tampering
    only; an attacker who can edit the scripts can also edit SHA256SUMS.txt.
.PARAMETER ValidateOnly
    Offline pre-flight: load config, resolve targets, run Test-ReadOnlyCommand on every command, emit the verdict table,
    exit 0 (all allowed) or 2 (something blocked). No network, no secrets, no files written. A device whose platform is a
    platform file of your own that is not approved, was changed or is not valid is listed as blocked (scope '(platform)').
.PARAMETER ListPlatforms
    Offline: lists every platform file, the ones that come with the tool (folder platforms next to the scripts) and your
    own (folder platforms.local beside settings.json), each with its state, what is wrong with it, the broad permissions it
    asks for and every command it can make the tool send, with the answer of the read-only guard to each. Exit 0 (every
    listed file has the right form and the guard accepts all its commands), 2 (at least one does not) or 3 (the listing
    could not be made). No network, no secrets, no files written; settings.json and inventory.json need not be in order.
    With -PassThru the rows are returned as objects.
.PARAMETER PlatformName
    With -ListPlatforms: list only the platform of this name.
.PARAMETER PlatformFile
    Offline: checks one platform file wherever it is (for the author of a file, before it is copied to platforms.local).
    Same output and exit codes as -ListPlatforms. It approves nothing.
.PARAMETER LoadOnly
    Only for a script that dot-sources this one to use its functions (Test-PSCatToolsPlatform.ps1, which replays a saved
    session against a simulated device): the functions and constants are defined and nothing else happens. Started any
    other way, -LoadOnly ends with exit code 3 and runs nothing.
.NOTES
    Tested floor : PowerShell 7.6+ (LTS, .NET 10) and Posh-SSH 4.0+ (vanilla SSH.NET; use Get-SSHAlgorithm for legacy IOS KEX issues).
    -WhatIf / -Confirm / -Verbose: -WhatIf and -Confirm apply to LOCAL ARCHIVE PRUNING only. Backups, diffs, logs and reports
    are always written (every writer passes -WhatIf:$false -Confirm:$false explicitly).
    Posh-SSH 4.0.0 was observed (in a Linux lab) to store non-default-port host keys as host:port, without brackets, in
    ~/.poshssh/hosts.json (multi-key format).
    Lockout guard (settings Security.AuthFailureLimit, default 2, 0 = off): all switches start together and only the login step
    is held back. A saved login that several switches share is tried by at most (limit - refusals so far) switches at a time
    until one switch has accepted it; from then on all log in at once. Once that many switches have refused it and none has
    accepted it in the run, no further login is sent with it; the remaining switches are reported as Failed / LoginSkipped.
    One saved login can therefore be refused by at most 'limit' switches in a run. The first switches tried are ones that have
    a backup folder and no outstanding failure; a switch whose login was refused in an earlier run is tried last. A switch
    that gives no answer holds its place in the queue until its connection attempt ends (ConnectTimeoutSeconds).
    Folder ownership: <BackupRoot>\<Folder>\owner.json records the inventory device that owns a backup folder. Another device that
    reports the same hostname is refused (FolderCollision) in every run, unless the owner has since reported a different hostname.
    When a device (same inventory name and address) reports a new hostname, the folder for the new name is seeded with that
    device's last backup, so the rename is reported as Changed; the old folder is kept and marked RenamedTo. A hostname change
    that comes together with a new address or a new inventory name is not recognised as a rename.
    Data folders: Paths.BackupRoot, OutputRoot and LogRoot in settings.json may name environment variables as %NAME%. Written as
    %LOCALAPPDATA%\PSCatTools\Backups, \Output and \Logs, each Windows account gets its own data folder; one fixed folder serves
    everyone (menu option P of Manage-PSCatToolsDevices.ps1 writes either form). A %NAME% that is not set is an error, so a
    folder whose own name contains a pair of percent signs cannot be used.
    status.json: State is Running (written before the first switch is contacted), Finished or Fatal. A run that is still 'Running'
    when the next run starts was interrupted; its unfinished items are listed with the category Interrupted. Pid and Host name
    the process that wrote the file. While a run is going, UpdatedUtc, DevicesDone and DevicesTotal are refreshed each time a
    switch finishes, and one progress line per finished switch is printed.
    <BackupRoot>\<Folder>\last-backup.json records when that switch was last backed up successfully (changed or not). The HTML
    report lists, for every enabled switch, that time and its age (overdue after settings Report.StaleBackupDays, default 2,
    0 = never), whether the saved running and startup configs differ, and who last changed the config as the switch states it.
    Failures of earlier runs that are still outstanding are listed in the report and count for the alert trigger, as do
    overdue backups. A fatal stop of a run that was started with -VaultPasswordFile sends an alert too when alerting is enabled.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string[]]$ActivityName,

    [ValidateNotNullOrEmpty()]
    [string[]]$Command,

    [string[]]$DeviceFilter,

    [string[]]$GroupFilter,

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidateRange(1, 64)]
    [int]$ThrottleLimit,

    [switch]$TrustNewHostKeys,

    [switch]$UseNewRunspace,

    [switch]$PassThru,

    [switch]$ValidateOnly,

    [switch]$RetryFailed,

    [switch]$RequireIntegrity,

    [ValidateNotNullOrEmpty()]
    [string]$VaultPasswordFile,

    [switch]$ListPlatforms,

    [ValidatePattern('^[A-Za-z0-9](?:[A-Za-z0-9._\-]{0,62}[A-Za-z0-9_\-])?\z')]
    [string]$PlatformName,

    [ValidateNotNullOrEmpty()]
    [string]$PlatformFile,

    [switch]$LoadOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region 01 Constants

$script:ToolName          = 'Invoke-PSCatToolsReadOnly'
$script:ToolVersion       = '1.1.0'
$script:AdHocActivityName = 'AdHoc'   # the built-in activity that -Command runs as
$script:SafeNameRegex     = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'   # use with -cmatch (ASCII only, no trailing dot, max 64)
$script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'          # Windows reserved device names (case-insensitive)
$script:KnownActivityTypes = @('Device.Backup.RunningConfig', 'Device.CLI.ReadOnlyCommands', 'Device.Report')
$script:KnownReportItems  = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
$script:SuccessStatuses   = @('Succeeded', 'Changed', 'Unchanged', 'FirstBackup')
$script:PlatformTable     = @{}        # platform name -> the record of its file (Initialize-PlatformTable)
$script:PlatformUnusable  = @{}        # platform name -> why a file of your own cannot be used (not approved, changed, not valid)
$script:ParentLog         = [System.Collections.Generic.List[object]]::new()
$script:LogFlushIndex     = 0
$script:LogTextPath       = $null
$script:LogJsonlPath      = $null

#endregion 01 Constants

#region 02 Generic helpers

function Test-HasPlaceholder {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    return [regex]::IsMatch($Value, '<[A-Z][A-Z0-9_]*>')
}

function Test-SafeName {
    # Device / group / activity names become file names, so they must be plain ASCII names.
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return $false }
    if (-not ($Name -cmatch $script:SafeNameRegex)) { return $false }
    if ($Name -match $script:ReservedNameRegex) { return $false }
    return $true
}

function Get-ConfigValue {
    # Case-insensitive dictionary read. Emits NOTHING when the key is absent and no default is given,
    # so callers can safely wrap array reads in @( ).
    [CmdletBinding()]
    param(
        [AllowNull()]$Table,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()]$Default = $null
    )
    if ($Table -is [System.Collections.IDictionary]) {
        foreach ($key in @($Table.Keys)) {
            if ([string]$key -ieq $Name) {
                $found = $Table[$key]
                if ($null -ne $found) { return $found }
                break
            }
        }
    }
    if ($null -ne $Default) { return $Default }
    return
}

function Merge-ConfigTable {
    # Recursive merge into a fresh case-insensitive hashtable. Arrays and scalars in Override replace Base.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Base,
        [AllowNull()][System.Collections.IDictionary]$Override
    )
    $result = @{}
    foreach ($key in @($Base.Keys)) {
        $baseValue = $Base[$key]
        if ($baseValue -is [System.Collections.IDictionary]) {
            $result[$key] = Merge-ConfigTable -Base $baseValue -Override $null
        }
        else {
            $result[$key] = $baseValue
        }
    }
    if ($null -ne $Override) {
        foreach ($key in @($Override.Keys)) {
            $overrideValue = $Override[$key]
            $existingKey = $null
            foreach ($resultKey in @($result.Keys)) {
                if ([string]$resultKey -ieq [string]$key) { $existingKey = $resultKey; break }
            }
            if ($overrideValue -is [System.Collections.IDictionary]) {
                if (($null -ne $existingKey) -and ($result[$existingKey] -is [System.Collections.IDictionary])) {
                    $result[$existingKey] = Merge-ConfigTable -Base $result[$existingKey] -Override $overrideValue
                }
                else {
                    $targetKey = if ($null -ne $existingKey) { $existingKey } else { $key }
                    $result[$targetKey] = Merge-ConfigTable -Base @{} -Override $overrideValue
                }
            }
            else {
                $targetKey = if ($null -ne $existingKey) { $existingKey } else { $key }
                $result[$targetKey] = $overrideValue
            }
        }
    }
    return $result
}

function Get-StampUtc {
    [CmdletBinding()]
    [OutputType([string])]
    param([datetime]$Moment = [datetime]::UtcNow)
    return $Moment.ToUniversalTime().ToString('yyyyMMdd\THHmmss\Z', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Initialize-Directory {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    [void][System.IO.Directory]::CreateDirectory($Path)
}

function Write-TextFile {
    # BOM-safe UTF-8 writer. Content is written exactly as given (callers normalise to LF).
    # -WhatIf:$false -Confirm:$false so a script-level -WhatIf/-Confirm never suppresses or prompts for backups/logs/reports.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content,
        [switch]$Atomic
    )
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    Initialize-Directory -Path $directory
    $target = $Path
    if ($Atomic) { $target = $Path + '.tmp-' + [guid]::NewGuid().ToString('N') }
    try {
        Set-Content -LiteralPath $target -Value $Content -Encoding utf8NoBOM -NoNewline -WhatIf:$false -Confirm:$false -ErrorAction Stop
        if ($Atomic) { [System.IO.File]::Move($target, $Path, $true) }
    }
    finally {
        if ($Atomic -and (Test-Path -LiteralPath $target -PathType Leaf)) {
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false
        }
    }
}

function Join-SafePath {
    # Joins segments under Root; every segment must be a plain name (no separators, no '..'); result must stay under Root.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string[]]$Child
    )
    $combined = $Root
    foreach ($segment in $Child) {
        if ([string]::IsNullOrWhiteSpace($segment) -or $segment -eq '.' -or $segment -eq '..' -or $segment.EndsWith('.') -or
            -not ($segment -cmatch '^[A-Za-z0-9_][A-Za-z0-9._-]*\z')) {
            throw "Unsafe path segment rejected: '$segment'"
        }
        $combined = [System.IO.Path]::Combine($combined, $segment)
    }
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd([char[]]@('\', '/'))
    $fullPath = [System.IO.Path]::GetFullPath($combined)
    $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
    if (-not $fullPath.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path escapes root '$Root': '$fullPath'"
    }
    return $fullPath
}

function ConvertTo-CleanText {
    # Strips ANSI/VT escape sequences, CR and other control characters. Keeps LF and TAB.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $clean = [regex]::Replace($Text, '\x1B\[[0-9;?]*[ -/]*[@-~]', '')
    $clean = [regex]::Replace($clean, '\x1B[()][0-9A-Za-z]', '')
    $clean = $clean.Replace("`r`n", "`n").Replace("`r", '')
    $clean = [regex]::Replace($clean, '[\x00-\x08\x0B-\x1F\x7F]', '')
    return $clean
}

function ConvertTo-NormalizedConfig {
    # LF line endings, trailing whitespace trimmed per line, leading/trailing blank lines removed, single final LF.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $clean = ConvertTo-CleanText -Text $Text
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $clean.Split("`n")) { $lines.Add($line.TrimEnd()) }
    while (($lines.Count -gt 0) -and ($lines[0].Length -eq 0)) { $lines.RemoveAt(0) }
    while (($lines.Count -gt 0) -and ($lines[$lines.Count - 1].Length -eq 0)) { $lines.RemoveAt($lines.Count - 1) }
    if ($lines.Count -eq 0) { return '' }
    return ([string]::Join("`n", $lines) + "`n")
}

function Get-ErrorCategory {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][System.Exception]$Exception)
    $text = [string]$Exception.Message
    if ($null -ne $Exception.InnerException) { $text += ' ' + [string]$Exception.InnerException.Message }
    if (($Exception -is [System.TimeoutException]) -or ($Exception.GetType().Name -eq 'SshOperationTimeoutException')) { return 'Timeout' }
    # Order matters: 'No matching host key algorithm' is an algorithm problem (it contains the words 'host key'); 'No suitable authentication method'
    # is an authentication problem (it contains 'no suitable').
    if ($text -match '(?i)no matching [a-z ]*algorithm|key exchange|\bkex\b|cipher|negotiat') { return 'Algorithm' }
    if ($text -match '(?i)untrusted|fingerprint|trusted host|not trusted|host key (?:could not|is not|was not|has changed|verification|mismatch|changed)') { return 'HostKey' }
    if ($text -match '(?i)permission denied|authentication|auth fail|invalid credential|bad secrets') { return 'Authentication' }
    if ($text -match '(?i)no suitable|algorithm') { return 'Algorithm' }
    if ($text -match '(?i)timed? ?out|failed to establish|did not properly respond|failed to respond') { return 'Timeout' }
    if ($text -match '(?i)connection (refused|reset|closed|aborted|lost)|connection (?:to the remote server )?(?:was|has been) (?:probably )?(?:closed|aborted|reset|lost|terminated)|ssh identification string|client not connected|no route|unreachable|name or service|host is down|actively refused|no such host|forcibly closed') { return 'Network' }
    return 'Unexpected'
}

#endregion 02 Generic helpers

#region 03 Logging (JSONL + text, secret redaction)

function Protect-LogText {
    # Self-contained (marshalled into worker runspaces). Redacts secret-looking tokens, bearer tokens and URL credentials.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $out = $Text
    $out = [regex]::Replace($out, '(?i)\b(password|passwd|secret|community|key-string|pre-shared-key|auth-key|priv-key|authentication-key|token|api-?key)(\s*[=:]\s*|\s+)(?:\d\s+)?\S+', '$1$2<redacted>')
    $out = [regex]::Replace($out, '(?i)(bearer\s+)[A-Za-z0-9\-._~+/]+=*', '$1<redacted>')
    $out = [regex]::Replace($out, '(?i)(https?://[^:/\s@]+:)[^@\s]+(@)', '$1<redacted>$2')
    return $out
}

function Add-LogEntry {
    # Self-contained (marshalled into worker runspaces).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Buffer,
        [Parameter(Mandatory = $true)][ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')][string]$Level,
        [Parameter(Mandatory = $true)][string]$EventName,
        [AllowEmptyString()][string]$Message = '',
        [AllowEmptyString()][string]$DeviceName = '',
        [AllowEmptyString()][string]$ActivityName = '',
        [hashtable]$Data = @{}
    )
    $safeData = [ordered]@{}
    foreach ($key in @($Data.Keys)) {
        $value = $Data[$key]
        if ($value -is [string]) { $value = Protect-LogText -Text $value }
        $safeData[[string]$key] = $value
    }
    $entry = [ordered]@{
        ts       = [datetime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        level    = $Level
        event    = $EventName
        device   = $DeviceName
        activity = $ActivityName
        message  = (Protect-LogText -Text $Message)
        data     = $safeData
    }
    $Buffer.Add([pscustomobject]$entry)
}

function Write-ParentLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')][string]$Level,
        [Parameter(Mandatory = $true)][string]$EventName,
        [AllowEmptyString()][string]$Message = '',
        [AllowEmptyString()][string]$DeviceName = '',
        [AllowEmptyString()][string]$ActivityName = '',
        [hashtable]$Data = @{}
    )
    Add-LogEntry -Buffer $script:ParentLog -Level $Level -EventName $EventName -Message $Message -DeviceName $DeviceName -ActivityName $ActivityName -Data $Data
    Write-Verbose ("[{0}] {1} {2}" -f $Level, $EventName, (Protect-LogText -Text $Message))
}

function Merge-WorkerLog {
    [CmdletBinding()]
    param([AllowNull()][object[]]$Entries)
    if ($null -eq $Entries) { return }
    foreach ($entry in $Entries) { $script:ParentLog.Add($entry) }
}

function Save-RunLog {
    # Appends not-yet-flushed entries to <RunId>.jsonl (machine) and <RunId>.log (human). No-op until paths are set.
    [CmdletBinding()]
    param()
    if (($null -eq $script:LogTextPath) -or ($null -eq $script:LogJsonlPath)) { return }
    if ($script:LogFlushIndex -ge $script:ParentLog.Count) { return }
    $jsonBuilder = [System.Text.StringBuilder]::new()
    $textBuilder = [System.Text.StringBuilder]::new()
    for ($i = $script:LogFlushIndex; $i -lt $script:ParentLog.Count; $i++) {
        $entry = $script:ParentLog[$i]
        [void]$jsonBuilder.Append((ConvertTo-Json -InputObject $entry -Compress -Depth 6)).Append("`n")
        $deviceTag = if ([string]::IsNullOrEmpty($entry.device)) { '-' } else { $entry.device }
        [void]$textBuilder.Append(('{0} [{1}] [{2}] {3} {4}' -f $entry.ts, $entry.level, $deviceTag, $entry.event, $entry.message)).Append("`n")
    }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::AppendAllText($script:LogJsonlPath, $jsonBuilder.ToString(), $utf8)
    [System.IO.File]::AppendAllText($script:LogTextPath, $textBuilder.ToString(), $utf8)
    $script:LogFlushIndex = $script:ParentLog.Count
}

#endregion 03 Logging

#region 04 Configuration loading and validation

function Get-DefaultSettings {
    [CmdletBinding()]
    param()
    return @{
        SchemaVersion   = 1
        SecretVaultName = '<SECRET_VAULT_NAME>'
        Paths           = @{
            # settings.json must name the three folders. A value may contain %NAME% (Expand-PSCatToolsPath in the shared module); Initialize-PSCatTools.ps1
            # and the menu write %LOCALAPPDATA%\PSCatTools\..., which follows whoever is signed in.
            BackupRoot = '<BACKUP_ROOT_PATH>'
            OutputRoot = '<OUTPUT_ROOT_PATH>'
            LogRoot    = '<LOG_ROOT_PATH>'
        }
        Retention       = @{
            ArchiveKeepCount = 30
            ArchiveKeepDays  = 365
        }
        Throttle        = @{
            MaxParallelThreads       = 5
            ConnectTimeoutSeconds    = 20
            LoginTimeoutSeconds      = 30
            CommandTimeoutSeconds    = 120
            DeviceTimeoutSeconds     = 600
            SlowCommandSeconds       = 20     # a command that takes longer than this is logged as a warning (0 = never)
        }
        Ssh             = @{
            Columns          = 512
            Rows             = 200
            KeepAliveSeconds = 15
            ShellBufferSize  = 65536
        }
        Security        = @{
            AllowEnableForReadOnlyBackup     = $false
            AdditionalBlockedCommandPatterns = @()
            ConfigModePromptPattern          = '\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#'
            AuthFailureLimit                 = 2
        }
        Diff            = @{
            ContextLines    = 3
            MaxEditDistance = 1000
        }
        Report          = @{
            MaxDiffLinesInHtml    = 400
            RedactSecretsInReport = $true
            StaleBackupDays       = 2      # a switch whose last good backup is older is marked overdue (0 = never)
        }
        Alerting        = @{
            Trigger = 'OnChangeOrError'
            Smtp    = @{
                Enabled              = $false
                Host                 = '<SMTP_HOST>'
                Port                 = 587
                SecureSocketOptions  = 'StartTls'
                CredentialSecretName = '<SMTP_CREDENTIAL_SECRET_NAME>'
                From                 = '<ALERT_FROM_ADDRESS>'
                To                   = @('<ALERT_TO_ADDRESS>')
                SubjectPrefix        = '[PSCatTools]'
                MailKitLibraryPath   = '<MAILKIT_LIB_DIR>'
                AttachHtmlReport     = $true
                TimeoutSeconds       = 30
            }
            Webhook = @{
                Enabled       = $false
                UrlSecretName = '<WEBHOOK_URL_SECRET_NAME>'
                TimeoutSeconds = 20
            }
        }
        Profiles        = @{}
        # Your own platform files that were approved in the menu: platform name -> { Sha256, ApprovedUtc }. Written by the
        # menu (option W); a file whose hash differs from the one recorded here is not used.
        ApprovedPlatforms = @{}
    }
}

function Test-DuplicateConfigKey {
    # ConvertFrom-Json -AsHashtable keeps keys that differ only by case; lookups in this script are case-insensitive,
    # so such files are ambiguous and are rejected outright.
    [CmdletBinding()]
    param(
        [AllowNull()]$Node,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors
    )
    if ($Node -is [System.Collections.IDictionary]) {
        $seen = @{}
        foreach ($key in @($Node.Keys)) {
            $lower = ([string]$key).ToLowerInvariant()
            if ($seen.ContainsKey($lower)) { $Errors.Add("$Where has keys that differ only by case: '$($seen[$lower])' and '$key'."); continue }
            $seen[$lower] = [string]$key
            Test-DuplicateConfigKey -Node $Node[$key] -Where "$Where.$key" -Errors $Errors
        }
    }
    elseif (($Node -is [System.Collections.IList]) -and ($Node -isnot [string])) {
        $index = 0
        foreach ($item in $Node) { Test-DuplicateConfigKey -Node $item -Where ('{0}[{1}]' -f $Where, $index) -Errors $Errors; $index++ }
    }
}

function Import-JsonConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Configuration file not found: $Path" }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding utf8NoBOM -ErrorAction Stop
    try {
        $parsed = ConvertFrom-Json -InputObject $raw -AsHashtable -DateKind String -ErrorAction Stop
    }
    catch {
        throw "Invalid JSON in '$Path': $($_.Exception.Message)"
    }
    if ($parsed -isnot [System.Collections.IDictionary]) { throw "Top-level JSON value in '$Path' must be an object." }
    $keyErrors = [System.Collections.Generic.List[string]]::new()
    Test-DuplicateConfigKey -Node $parsed -Where ([System.IO.Path]::GetFileName($Path)) -Errors $keyErrors
    if ($keyErrors.Count -gt 0) { throw ("Ambiguous keys in '$Path':`n - " + ($keyErrors -join "`n - ")) }
    return $parsed
}

function Test-RegexList {
    [CmdletBinding()]
    param([AllowNull()][object[]]$Patterns, [Parameter(Mandatory = $true)][string]$Label, [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors)
    if ($null -eq $Patterns) { return }
    foreach ($pattern in $Patterns) {
        if ([string]::IsNullOrWhiteSpace([string]$pattern)) { $Errors.Add("$Label contains an empty pattern (it would match every line)."); continue }
        try { [void][regex]::new([string]$pattern) }
        catch { $Errors.Add("$Label contains an invalid regex '$pattern': $($_.Exception.Message)") }
    }
}

function Test-UnknownConfigKey {
    # A misspelled key (for example Security.AdditionalBlockedCommandPattern) would silently fall back to the default while the operator
    # believes the setting is active, so unknown keys are rejected. Case-insensitive; recurses into objects that exist in the defaults.
    [CmdletBinding()]
    param(
        [AllowNull()]$Loaded,
        [AllowNull()]$Default,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors
    )
    if (($Loaded -isnot [System.Collections.IDictionary]) -or ($Default -isnot [System.Collections.IDictionary])) { return }
    foreach ($key in @($Loaded.Keys)) {
        $known = $null
        foreach ($defaultKey in @($Default.Keys)) { if ([string]$defaultKey -ieq [string]$key) { $known = $defaultKey; break } }
        if ($null -eq $known) {
            $Errors.Add("$Where has an unknown key '$key' (known: $((@($Default.Keys) | Sort-Object) -join ', ')). A misspelled key would silently fall back to the default.")
            continue
        }
        Test-UnknownConfigKey -Loaded $Loaded[$key] -Default $Default[$known] -Where "$Where.$key" -Errors $Errors
    }
}

function Test-AllowedKey {
    # Rejects misspelled keys in inventory.json / activities.json (for example 'Enabeld' would otherwise leave a device enabled).
    # Keys starting with '_' or '$' are treated as comments / schema markers and ignored.
    [CmdletBinding()]
    param(
        [AllowNull()]$Table,
        [Parameter(Mandatory = $true)][string[]]$Allowed,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Errors
    )
    if ($Table -isnot [System.Collections.IDictionary]) { return }
    foreach ($key in @($Table.Keys)) {
        $keyText = [string]$key
        if ($keyText.StartsWith('_') -or $keyText.StartsWith('$')) { continue }
        if (-not ($Allowed | Where-Object { $_ -ieq $keyText })) {
            $Errors.Add("$Where has an unknown key '$keyText' (allowed: $($Allowed -join ', ')). A misspelled key would be ignored silently.")
        }
    }
}

function Get-Settings {
    # Loads settings.json over built-in defaults and validates it. -Strict also rejects unreplaced <PLACEHOLDER> values.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [bool]$Strict = $true)
    $loaded = Import-JsonConfig -Path $Path
    $settings = Merge-ConfigTable -Base (Get-DefaultSettings) -Override $loaded
    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()

    $defaultsForKeyCheck = Get-DefaultSettings
    foreach ($topKey in @($loaded.Keys)) {
        if (([string]$topKey -ieq 'Profiles') -or ([string]$topKey -ieq 'ApprovedPlatforms')) { continue }
        $defaultKey = @($defaultsForKeyCheck.Keys | Where-Object { [string]$_ -ieq [string]$topKey }) | Select-Object -First 1
        if ($null -eq $defaultKey) { $errors.Add("settings.json has an unknown top-level key '$topKey' (known: $((@($defaultsForKeyCheck.Keys) | Sort-Object) -join ', ')).") }
        else { Test-UnknownConfigKey -Loaded $loaded[$topKey] -Default $defaultsForKeyCheck[$defaultKey] -Where "settings $topKey" -Errors $errors }
    }
    $loadedProfiles = $null
    foreach ($topKey in @($loaded.Keys)) { if ([string]$topKey -ieq 'Profiles') { $loadedProfiles = $loaded[$topKey] } }
    if ($loadedProfiles -is [System.Collections.IDictionary]) {
        foreach ($profileKey in @($loadedProfiles.Keys)) {
            if (@(Get-PlatformName -IncludeUnusable) -cnotcontains [string]$profileKey) { $errors.Add("settings Profiles has an unknown vendor key '$profileKey' (known: $(@(Get-PlatformName) -join ', '); the name is case-sensitive).") }
        }
    }

    foreach ($section in @('Paths', 'Retention', 'Throttle', 'Ssh', 'Security', 'Diff', 'Report', 'Alerting', 'Profiles', 'ApprovedPlatforms')) {
        if ($settings[$section] -isnot [System.Collections.IDictionary]) { $errors.Add("settings $section must be a JSON object.") }
    }
    # ApprovedPlatforms: platform name -> { Sha256, ApprovedUtc }. Only the hash decides anything; a wrong entry approves nothing.
    if ($settings['ApprovedPlatforms'] -is [System.Collections.IDictionary]) {
        foreach ($approvedName in @($settings['ApprovedPlatforms'].Keys)) {
            $approvedEntry = $settings['ApprovedPlatforms'][$approvedName]
            if (-not (Test-SafeName -Name ([string]$approvedName))) { $errors.Add("settings ApprovedPlatforms has the entry '$approvedName', which is not a platform name (letters, digits, dot, underscore and hyphen)."); continue }
            if ($approvedEntry -isnot [System.Collections.IDictionary]) { $errors.Add("settings ApprovedPlatforms.$approvedName must be a JSON object with the key Sha256. Approve the platform in the menu (option W) instead of writing the entry by hand."); continue }
            Test-AllowedKey -Table $approvedEntry -Allowed @('Sha256', 'ApprovedUtc') -Where "settings ApprovedPlatforms.$approvedName" -Errors $errors
            if ([string](Get-ConfigValue -Table $approvedEntry -Name 'Sha256' -Default '') -notmatch '^[0-9A-Fa-f]{64}\z') { $errors.Add("settings ApprovedPlatforms.$approvedName.Sha256 must be the SHA-256 hash of the platform file (64 hexadecimal characters). Approve the platform in the menu (option W).") }
        }
    }
    if ($settings['Alerting'] -is [System.Collections.IDictionary]) {
        foreach ($section in @('Smtp', 'Webhook')) {
            if ($settings['Alerting'][$section] -isnot [System.Collections.IDictionary]) { $errors.Add("settings Alerting.$section must be a JSON object.") }
        }
    }
    if ($errors.Count -gt 0) { throw ("settings.json validation failed:`n - " + ($errors -join "`n - ")) }

    $intChecks = @(
        @('Throttle', 'MaxParallelThreads', 1, 64), @('Throttle', 'ConnectTimeoutSeconds', 1, 600),
        @('Throttle', 'LoginTimeoutSeconds', 1, 600), @('Throttle', 'CommandTimeoutSeconds', 1, 3600),
        @('Throttle', 'DeviceTimeoutSeconds', 10, 86400), @('Throttle', 'SlowCommandSeconds', 0, 3600),
        @('Ssh', 'Columns', 80, 4096), @('Ssh', 'Rows', 10, 4096),
        @('Ssh', 'KeepAliveSeconds', 0, 3600), @('Ssh', 'ShellBufferSize', 1024, 16777216),
        @('Retention', 'ArchiveKeepCount', 1, 100000), @('Retention', 'ArchiveKeepDays', 0, 36500),
        @('Diff', 'ContextLines', 0, 50), @('Diff', 'MaxEditDistance', 10, 3000),
        @('Report', 'MaxDiffLinesInHtml', 10, 100000), @('Report', 'StaleBackupDays', 0, 3650),
        @('Security', 'AuthFailureLimit', 0, 50)
    )
    foreach ($check in $intChecks) {
        $value = $settings[$check[0]][$check[1]]
        $parsedInt = 0
        if (-not [int]::TryParse([string]$value, [ref]$parsedInt) -or $parsedInt -lt $check[2] -or $parsedInt -gt $check[3]) {
            $errors.Add("settings $($check[0]).$($check[1]) must be an integer between $($check[2]) and $($check[3]) (got '$value').")
        }
        else {
            $settings[$check[0]][$check[1]] = $parsedInt
        }
    }
    foreach ($alertCheck in @(@('Smtp', 'Port', 1, 65535), @('Smtp', 'TimeoutSeconds', 1, 600), @('Webhook', 'TimeoutSeconds', 1, 600))) {
        $alertSection = $settings['Alerting'][$alertCheck[0]]
        $alertValue = $alertSection[$alertCheck[1]]
        $alertInt = 0
        if (-not [int]::TryParse([string]$alertValue, [ref]$alertInt) -or $alertInt -lt $alertCheck[2] -or $alertInt -gt $alertCheck[3]) {
            $errors.Add("settings Alerting.$($alertCheck[0]).$($alertCheck[1]) must be an integer between $($alertCheck[2]) and $($alertCheck[3]) (got '$alertValue').")
        }
        else { $alertSection[$alertCheck[1]] = $alertInt }
    }
    $boolChecks = @(
        @($settings.Security, 'Security.AllowEnableForReadOnlyBackup', 'AllowEnableForReadOnlyBackup'),
        @($settings.Report, 'Report.RedactSecretsInReport', 'RedactSecretsInReport'),
        @($settings.Alerting.Smtp, 'Alerting.Smtp.Enabled', 'Enabled'),
        @($settings.Alerting.Smtp, 'Alerting.Smtp.AttachHtmlReport', 'AttachHtmlReport'),
        @($settings.Alerting.Webhook, 'Alerting.Webhook.Enabled', 'Enabled')
    )
    foreach ($boolCheck in $boolChecks) {
        $rawBool = $boolCheck[0][$boolCheck[2]]
        if (($null -ne $rawBool) -and ($rawBool -isnot [bool])) { $errors.Add("settings $($boolCheck[1]) must be a JSON boolean (true or false), got '$rawBool'.") }
    }
    if ($settings.Alerting.Trigger -notin @('Always', 'OnChangeOrError', 'OnErrorOnly')) {
        $errors.Add("settings Alerting.Trigger must be Always, OnChangeOrError or OnErrorOnly (got '$($settings.Alerting.Trigger)').")
    }
    Test-RegexList -Patterns @($settings.Security.ConfigModePromptPattern) -Label 'Security.ConfigModePromptPattern' -Errors $errors
    Test-RegexList -Patterns @($settings.Security.AdditionalBlockedCommandPatterns) -Label 'Security.AdditionalBlockedCommandPatterns' -Errors $errors
    $tripPattern = [string]$settings.Security.ConfigModePromptPattern
    if (-not [string]::IsNullOrWhiteSpace($tripPattern)) {
        try {
            # Tested the way it is applied: tied to the end of the line. The built-in pattern is always applied as well, so a
            # pattern that misses a prompt is not an error; it is said, because it then adds nothing for that prompt.
            $tripApplied = '(?:' + $tripPattern + ')\s*\z'
            $tripLimit = [timespan]::FromSeconds(2)
            $noOption = [System.Text.RegularExpressions.RegexOptions]::None
            foreach ($configPrompt in @('sw(config)#', 'sw(config-if)#', 'sw(config-router)#', 'sw(cfg-crypto-trustpoint)#')) {
                if (-not [regex]::IsMatch($configPrompt, $tripApplied, $noOption, $tripLimit)) { $warnings.Add("settings Security.ConfigModePromptPattern does not match the config-mode prompt '$configPrompt' at the end of a line, which is how it is applied; the built-in pattern still covers that prompt.") }
            }
            foreach ($execPrompt in @('sw#', 'sw>', 'nexus-1#')) {
                if ([regex]::IsMatch($execPrompt, $tripApplied, $noOption, $tripLimit)) { $errors.Add("settings Security.ConfigModePromptPattern matches the exec prompt '$execPrompt'; every session would abort.") }
            }
        }
        catch { $warnings.Add('Security.ConfigModePromptPattern could not be sample-tested (see the regex error above).') }
    }

    $placeholderTargets = [System.Collections.Generic.List[string]]::new()
    foreach ($name in @('BackupRoot', 'OutputRoot', 'LogRoot')) {
        $pathValue = [string]$settings.Paths[$name]
        if (Test-HasPlaceholder -Value $pathValue) {
            $placeholderTargets.Add("Paths.$name")
            continue
        }
        $expandedPath = Expand-PSCatToolsPath -Value $pathValue
        if (Test-PSCatToolsUnsetVariable -Value $expandedPath) {
            $errors.Add("settings Paths.$name names an environment variable that is not set for this account (got '$pathValue').")
        }
        elseif ([string]::IsNullOrWhiteSpace($expandedPath) -or -not [System.IO.Path]::IsPathFullyQualified($expandedPath)) {
            $errors.Add("settings Paths.$name must be a fully qualified path (got '$pathValue').")
        }
        else { $settings.Paths[$name] = $expandedPath }   # every later use sees the real folder
    }
    if (Test-HasPlaceholder -Value ([string]$settings.SecretVaultName)) { $placeholderTargets.Add('SecretVaultName') }
    if ([bool]$settings.Alerting.Smtp.Enabled) {
        foreach ($name in @('Host', 'CredentialSecretName', 'From', 'MailKitLibraryPath')) {
            if (Test-HasPlaceholder -Value ([string]$settings.Alerting.Smtp[$name])) { $placeholderTargets.Add("Alerting.Smtp.$name") }
        }
        foreach ($recipient in @($settings.Alerting.Smtp.To)) {
            if (Test-HasPlaceholder -Value ([string]$recipient)) { $placeholderTargets.Add('Alerting.Smtp.To') }
        }
    }
    if ([bool]$settings.Alerting.Webhook.Enabled -and (Test-HasPlaceholder -Value ([string]$settings.Alerting.Webhook.UrlSecretName))) {
        $placeholderTargets.Add('Alerting.Webhook.UrlSecretName')
    }
    foreach ($target in $placeholderTargets) {
        if ($Strict) { $errors.Add("settings value '$target' still contains an unreplaced <PLACEHOLDER>.") }
        else { $warnings.Add("settings value '$target' still contains an unreplaced <PLACEHOLDER> (tolerated by -ValidateOnly).") }
    }
    if ($errors.Count -gt 0) { throw ("settings.json validation failed:`n - " + ($errors -join "`n - ")) }
    return [pscustomobject]@{ Settings = $settings; Warnings = $warnings.ToArray() }
}

function Get-Inventory {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [bool]$Strict = $true)
    $document = Import-JsonConfig -Path $Path
    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $devices = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    Test-AllowedKey -Table $document -Allowed @('Devices', 'Groups', 'SchemaVersion') -Where 'inventory.json' -Errors $errors
    foreach ($entry in @(Get-ConfigValue -Table $document -Name 'Devices')) {
        $name = [string](Get-ConfigValue -Table $entry -Name 'Name' -Default '')
        Test-AllowedKey -Table $entry -Allowed @('Name', 'Address', 'VendorProfile', 'Port', 'CredentialSecretName', 'EnableSecretName', 'Enabled', 'ProfileOverrides') -Where "inventory.json device '$name'" -Errors $errors
        if (-not (Test-SafeName -Name $name)) { $errors.Add("Device name '$name' is invalid (allowed: ASCII letters, digits, '.', '_', '-'; max 64; starts alphanumeric; no trailing '.'; no Windows reserved names)."); continue }
        if ($seen.ContainsKey($name.ToLowerInvariant())) { $errors.Add("Duplicate device name '$name'."); continue }
        $seen[$name.ToLowerInvariant()] = $true
        $address = [string](Get-ConfigValue -Table $entry -Name 'Address' -Default '')
        $vendor = [string](Get-ConfigValue -Table $entry -Name 'VendorProfile' -Default '')
        $portText = [string](Get-ConfigValue -Table $entry -Name 'Port' -Default 22)
        $credential = [string](Get-ConfigValue -Table $entry -Name 'CredentialSecretName' -Default '')
        $enableSecret = [string](Get-ConfigValue -Table $entry -Name 'EnableSecretName' -Default '')
        $enabledRaw = Get-ConfigValue -Table $entry -Name 'Enabled'
        $enabled = $true
        if ($null -ne $enabledRaw) {
            if ($enabledRaw -is [bool]) { $enabled = $enabledRaw }
            else { $errors.Add("Device '$name': Enabled must be a JSON boolean (true or false), got '$enabledRaw'.") }
        }
        $port = 0
        if ($name -ieq 'Reports') { $errors.Add("Device '$name': this name is taken by the folder for the HTML reports under OutputRoot. Give the device another name.") }
        if ([string]::IsNullOrWhiteSpace($address)) { $errors.Add("Device '$name': Address is required.") }
        elseif ((-not (Test-HasPlaceholder -Value $address)) -and ($address -notmatch '^[A-Za-z0-9][A-Za-z0-9._:\[\]%-]*\z')) { $errors.Add("Device '$name': Address '$address' is not a plausible hostname or IP address.") }
        # A platform whose file cannot be used (not approved, changed, not valid) is a known name: its devices fail by themselves.
        $vendorSpelling = @(Get-PlatformName -IncludeUnusable | Where-Object { $_ -ieq $vendor })
        if ($vendorSpelling.Count -eq 0) { $errors.Add("Device '$name': VendorProfile '$vendor' must be one of: $(@(Get-PlatformName) -join ', ').") }
        else { $vendor = [string]$vendorSpelling[0] }   # the platform checks further on compare case-sensitively
        if (-not [int]::TryParse($portText, [ref]$port) -or $port -lt 1 -or $port -gt 65535) { $errors.Add("Device '$name': Port '$portText' is invalid.") }
        if ([string]::IsNullOrWhiteSpace($credential)) { $errors.Add("Device '$name': CredentialSecretName is required.") }
        if ($enabled) {
            foreach ($pair in @(@('Address', $address), @('CredentialSecretName', $credential), @('EnableSecretName', $enableSecret))) {
                if (Test-HasPlaceholder -Value $pair[1]) {
                    $message = "Device '$name': $($pair[0]) still contains an unreplaced <PLACEHOLDER>."
                    if ($Strict) { $errors.Add($message) } else { $warnings.Add($message + ' (tolerated by -ValidateOnly)') }
                }
            }
        }
        $overrides = Get-ConfigValue -Table $entry -Name 'ProfileOverrides' -Default @{}
        if ($overrides -isnot [System.Collections.IDictionary]) { $errors.Add("Device '$name': ProfileOverrides must be an object."); $overrides = @{} }
        $devices.Add([pscustomobject]@{
                Name                 = $name
                Address              = $address
                VendorProfile        = $vendor
                Port                 = $port
                CredentialSecretName = $credential
                EnableSecretName     = $enableSecret
                Enabled              = $enabled
                ProfileOverrides     = $overrides
                Groups               = @()
                RejectedCommandHint  = (Get-PlatformRejectedHint -Vendor $vendor)   # what to say when the device rejects a command (from the platform file)
            })
    }
    $groupMap = @{}
    $groupSeen = @{}
    foreach ($group in @(Get-ConfigValue -Table $document -Name 'Groups')) {
        $groupName = [string](Get-ConfigValue -Table $group -Name 'Name' -Default '')
        Test-AllowedKey -Table $group -Allowed @('Name', 'Devices') -Where "inventory.json group '$groupName'" -Errors $errors
        if (-not (Test-SafeName -Name $groupName)) { $errors.Add("Group name '$groupName' is invalid."); continue }
        if ($groupSeen.ContainsKey($groupName.ToLowerInvariant())) { $errors.Add("Duplicate group name '$groupName'."); continue }
        $groupSeen[$groupName.ToLowerInvariant()] = $true
        $members = [System.Collections.Generic.List[string]]::new()
        foreach ($member in @(Get-ConfigValue -Table $group -Name 'Devices')) {
            $memberName = [string]$member
            if (-not $seen.ContainsKey($memberName.ToLowerInvariant())) { $errors.Add("Group '$groupName' references unknown device '$memberName'."); continue }
            $members.Add($memberName)
        }
        $groupMap[$groupName] = $members.ToArray()
    }
    foreach ($device in $devices) {
        $memberOf = [System.Collections.Generic.List[string]]::new()
        foreach ($groupName in $groupMap.Keys) {
            if ($groupMap[$groupName] -contains $device.Name) { $memberOf.Add([string]$groupName) }
        }
        $device.Groups = $memberOf.ToArray()
    }
    if ($errors.Count -gt 0) { throw ("inventory.json validation failed:`n - " + ($errors -join "`n - ")) }
    return [pscustomobject]@{ Devices = $devices.ToArray(); Groups = $groupMap; Warnings = $warnings.ToArray() }
}

function Get-Activities {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $document = Import-JsonConfig -Path $Path
    $errors = [System.Collections.Generic.List[string]]::new()
    $activities = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    Test-AllowedKey -Table $document -Allowed @('Activities', 'SchemaVersion') -Where 'activities.json' -Errors $errors
    foreach ($entry in @(Get-ConfigValue -Table $document -Name 'Activities')) {
        $name = [string](Get-ConfigValue -Table $entry -Name 'Name' -Default '')
        $type = [string](Get-ConfigValue -Table $entry -Name 'Type' -Default '')
        Test-AllowedKey -Table $entry -Allowed @('Name', 'Type', 'Description', 'Targets', 'Commands', 'CommandsByVendor', 'CommandSet', 'Items', 'IncludeStartupConfig', 'CommandTimeoutSeconds') -Where "activities.json activity '$name'" -Errors $errors
        if (-not (Test-SafeName -Name $name)) { $errors.Add("Activity name '$name' is invalid."); continue }
        if ($seen.ContainsKey($name.ToLowerInvariant())) { $errors.Add("Duplicate activity name '$name'."); continue }
        $seen[$name.ToLowerInvariant()] = $true
        if ($type -notin $script:KnownActivityTypes) { $errors.Add("Activity '$name': Type '$type' must be one of: $($script:KnownActivityTypes -join ', ')."); continue }
        $targets = Get-ConfigValue -Table $entry -Name 'Targets' -Default @{}
        Test-AllowedKey -Table $targets -Allowed @('Groups', 'Devices') -Where "activities.json activity '$name' Targets" -Errors $errors
        $targetGroups = @(@(Get-ConfigValue -Table $targets -Name 'Groups') | ForEach-Object { [string]$_ })
        $targetDevices = @(@(Get-ConfigValue -Table $targets -Name 'Devices') | ForEach-Object { [string]$_ })
        if (($targetGroups.Count + $targetDevices.Count) -eq 0) { $errors.Add("Activity '$name': Targets.Groups and/or Targets.Devices is required (use Devices ['*'] for all).") }
        if (@(@($targetGroups) + @($targetDevices) | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) { $errors.Add("Activity '$name': Targets contain an empty name.") }
        $commands = @(@(Get-ConfigValue -Table $entry -Name 'Commands') | ForEach-Object { [string]$_ })
        $byVendor = @{}
        $byVendorRaw = Get-ConfigValue -Table $entry -Name 'CommandsByVendor' -Default @{}
        if ($byVendorRaw -is [System.Collections.IDictionary]) {
            foreach ($vendorKey in @($byVendorRaw.Keys)) {
                if ([string]$vendorKey -notin @(Get-PlatformName -IncludeUnusable)) { $errors.Add("Activity '$name': CommandsByVendor key '$vendorKey' is not a known VendorProfile."); continue }
                $byVendor[[string]$vendorKey] = @(@($byVendorRaw[$vendorKey]) | ForEach-Object { [string]$_ })
                if (@($byVendor[[string]$vendorKey]).Count -eq 0) { $errors.Add("Activity '$name': CommandsByVendor '$vendorKey' lists no command. A device of that platform would report success without having been asked anything. List at least one command, or remove the key.") }
            }
        }
        $items = @(@(Get-ConfigValue -Table $entry -Name 'Items') | ForEach-Object { [string]$_ })
        # CommandSet names a command list that each platform file can define (CommandSets). A device whose platform has that
        # set gets its commands; CommandsByVendor of this job comes first, Commands is what the others get.
        $commandSet = ''
        $commandSetRaw = Get-ConfigValue -Table $entry -Name 'CommandSet'
        if ($null -ne $commandSetRaw) {
            if (($commandSetRaw -isnot [string]) -or (-not (Test-SafeName -Name $commandSetRaw))) { $errors.Add("Activity '$name': CommandSet must be the plain name of a command set in the platform files (for example 'Health').") }
            else { $commandSet = [string]$commandSetRaw }
        }
        if ($type -eq 'Device.CLI.ReadOnlyCommands' -and ($commands.Count -eq 0) -and ($byVendor.Count -eq 0) -and ($commandSet.Length -eq 0)) {
            $errors.Add("Activity '$name': Commands (or CommandsByVendor, or CommandSet) is required for $type.")
        }
        if ($type -eq 'Device.Report') {
            if ($items.Count -eq 0) { $items = @($script:KnownReportItems) }
            $uniqueItems = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $items) {
                if ($item -notin $script:KnownReportItems) { $errors.Add("Activity '$name': report item '$item' must be one of: $($script:KnownReportItems -join ', ')."); continue }
                if (-not ($uniqueItems | Where-Object { $_ -ieq $item })) { $uniqueItems.Add($item) }
            }
            $items = @($uniqueItems)
        }
        $includeStartupRaw = Get-ConfigValue -Table $entry -Name 'IncludeStartupConfig'
        $includeStartup = $false
        if ($null -ne $includeStartupRaw) {
            if ($includeStartupRaw -is [bool]) { $includeStartup = $includeStartupRaw }
            else { $errors.Add("Activity '$name': IncludeStartupConfig must be a JSON boolean (true or false), got '$includeStartupRaw'.") }
        }
        $timeoutText = [string](Get-ConfigValue -Table $entry -Name 'CommandTimeoutSeconds' -Default 0)
        $timeout = 0
        if (-not [int]::TryParse($timeoutText, [ref]$timeout) -or $timeout -lt 0 -or $timeout -gt 3600) { $errors.Add("Activity '$name': CommandTimeoutSeconds '$timeoutText' is invalid."); $timeout = 0 }
        $activities.Add([pscustomobject]@{
                Name                  = $name
                Type                  = $type
                Description           = [string](Get-ConfigValue -Table $entry -Name 'Description' -Default '')
                TargetGroups          = @($targetGroups)
                TargetDevices         = @($targetDevices)
                IncludeStartupConfig  = $includeStartup
                Commands              = @($commands)
                CommandsByVendor      = $byVendor
                CommandSet            = $commandSet
                Items                 = @($items)
                CommandTimeoutSeconds = $timeout
            })
    }
    if ($errors.Count -gt 0) { throw ("activities.json validation failed:`n - " + ($errors -join "`n - ")) }
    return $activities.ToArray()
}

#endregion 04 Configuration loading and validation

#region 05 Vendor profile engine (data-driven, overridable from settings.json / per-device ProfileOverrides)

function ConvertTo-PlatformGuardRule {
    # What the read-only guard is given for a platform: the checked values of its platform file (a record of the loader).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)]$Record)
    $definition = $Record.Definition
    $listed = [string[]]@(Get-PSCatToolsPlatformCommand -Definition $definition | ForEach-Object { [string]$_.Command })
    return (New-GuardRule -Name ([string]$Record.Name) -PagingCommand ([string]$definition['Session']['PagingCommand']) -SupportsEnable ([bool]$definition['Session']['SupportsEnable']) -AllowAnyShow ([bool]$definition['AllowAnyShow']) -ListedCommands $listed -ExactCommands ([string[]]@($definition['ExtraReadOnlyCommands'])))
}

function Get-PlatformCommandVerdict {
    # Every command a platform file lists, each with the answer of the read-only guard under the rules of that file. A file
    # can list what it likes: the guard decides, here and again before every line that is sent.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)]$Record)
    $rows = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Record.Definition) { return $rows.ToArray() }
    $rules = ConvertTo-PlatformGuardRule -Record $Record
    $policy = Get-ReadOnlyPolicyData
    $extras = [string[]]@($Record.Definition['ExtraReadOnlyCommands'])
    foreach ($row in @(Get-PSCatToolsPlatformCommand -Definition $Record.Definition)) {
        $verdict = Test-ReadOnlyCommand -Command ([string]$row.Command) -Rules $rules -AllowEnable $false
        $role = [string]$row.Role
        # What a command may be in its place, as the profile of a device demands it later: the paging command is one of the
        # tool's own list; a backup or report command is a literal show command or an exact extra command of the file.
        if ($verdict.Allowed -and ($role -ceq 'Paging') -and (@($policy.PagingCommands) -cnotcontains [string]$row.Command)) {
            $verdict = New-PolicyVerdict -Allowed $false -Rule 'PagingNotKnown' -Reason "The paging command must be one of the tool's own list: $(@($policy.PagingCommands | ForEach-Object { "'$_'" }) -join ', '). Another one needs a release of the tool." -Command ([string]$row.Command)
        }
        if ($verdict.Allowed -and (($role -ceq 'RunningConfig') -or ($role -ceq 'StartupConfig') -or $role.StartsWith('Report:', [System.StringComparison]::Ordinal)) -and ($extras -cnotcontains [string]$row.Command) -and (-not [regex]::IsMatch([string]$row.Command, '^show\s+\S', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase))) {
            $verdict = New-PolicyVerdict -Allowed $false -Rule 'RoleShowOnly' -Reason 'A backup or report command must be a literal show command, or exactly one of the extra commands of the platform file.' -Command ([string]$row.Command)
        }
        # the extra commands and the commands of a set run in a job, which takes a show command or an exact extra of the file
        if ($verdict.Allowed -and (([string]$row.Role -ceq 'Extra') -or ([string]$row.Role).StartsWith('Set:', [System.StringComparison]::Ordinal)) -and ([string]$verdict.Rule -cne 'Allow:Platform') -and (-not [regex]::IsMatch([string]$row.Command, '^show\s', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase))) {
            $verdict = New-PolicyVerdict -Allowed $false -Rule 'CliShowOnly' -Reason 'A job accepts literal show commands and the exact extra commands of the platform file only.' -Command ([string]$row.Command)
        }
        $rows.Add([pscustomobject]@{ Role = [string]$row.Role; Command = [string]$row.Command; Optional = [bool]$row.Optional; Allowed = [bool]$verdict.Allowed; Rule = [string]$verdict.Rule; Reason = [string]$verdict.Reason })
    }
    return $rows.ToArray()
}

function Initialize-PlatformTable {
    # Parent only. Reads the platform files (PSCatTools.Common.psm1 checks their form) into $script:PlatformTable: platform
    # name -> the record of its file. The files that come with the tool are in <ToolRoot>\platforms. A file there that
    # cannot be used means the tool folder is damaged, so that is fatal.
    # Your own files are in <ConfigPath>\platforms.local. One of them is used only when it was approved in the menu and has
    # not changed since (the hash is in settings.json), its form is right and the read-only guard accepts every command it
    # lists. A file of your own that cannot be used never stops the run: it goes into $script:PlatformUnusable, and the
    # devices of that platform fail by themselves (PlatformNotApproved or PlatformInvalid) while all others run.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ToolRoot, [AllowEmptyString()][string]$ConfigPath = '')
    $table = @{}
    $unusable = @{}
    $broken = [System.Collections.Generic.List[string]]::new()
    $records = @(Get-PSCatToolsPlatform -ToolRoot $ToolRoot -ConfigPath $ConfigPath)
    foreach ($record in @($records | Where-Object { [string]$_.Source -eq 'Shipped' })) {
        if ($record.Stray) {
            # a file someone put into the tool's own folder: it is left out with a warning, and nothing else is disturbed
            $strayText = "The file platforms\$(ConvertTo-PSCatToolsShownText -Text ([string]$record.FileName)) is not used: $(@($record.Problems)[0])"
            Write-ParentLog -Level 'WARN' -EventName 'PlatformFileNotUsed' -Message $strayText
            Write-Host "WARNING: $strayText"
            continue
        }
        if (-not $record.Valid) { $broken.Add("platforms\$(ConvertTo-PSCatToolsShownText -Text ([string]$record.FileName)): $(@($record.Problems) -join ' ')"); continue }
        $refused = @(Get-PlatformCommandVerdict -Record $record | Where-Object { -not $_.Allowed })
        if ($refused.Count -gt 0) { $broken.Add("platforms\$([string]$record.FileName): the read-only guard refuses a command it lists: $(@($refused | ForEach-Object { "'$($_.Command)' ($($_.Rule))" }) -join ', ')"); continue }
        $table[[string]$record.Name] = $record
    }
    if ($broken.Count -gt 0) { throw ("A platform file that comes with the tool cannot be used. Unpack the whole PSCatTools zip into one folder again.`n - " + ($broken -join "`n - ")) }
    if ($table.Count -eq 0) { throw "No platform file was found in '$([System.IO.Path]::Combine($ToolRoot, 'platforms'))'. Unpack the whole PSCatTools zip into one folder: the platforms folder belongs next to the scripts." }
    foreach ($record in @($records | Where-Object { [string]$_.Source -eq 'Local' })) {
        $name = [string]$record.Name
        $where = "platforms.local\$(ConvertTo-PSCatToolsShownText -Text ([string]$record.FileName))"
        $category = ''
        $text = ''
        if ([string]$record.State -ceq 'Approved') {
            $refused = @(Get-PlatformCommandVerdict -Record $record | Where-Object { -not $_.Allowed })
            if ($refused.Count -eq 0) { $table[$name] = $record; continue }
            $category = 'PlatformInvalid'
            $text = "The platform file $where is not used: the read-only guard refuses a command it lists: $(@($refused | ForEach-Object { "'$($_.Command)' ($($_.Rule))" }) -join ', '). Take that command out of the file, then approve the file again in the menu (Manage-PSCatToolsDevices.ps1, option W)."
        }
        elseif ([string]$record.State -ceq 'NotApproved') {
            $category = 'PlatformNotApproved'
            $text = "The platform file $where has not been approved, so it is not used. Look at what it can send and approve it in the menu (Manage-PSCatToolsDevices.ps1, option W)."
        }
        elseif ([string]$record.State -ceq 'Changed') {
            $category = 'PlatformNotApproved'
            $text = "The platform file $where was changed after it was approved, so its approval has ended and it is not used. Look at it and approve it again in the menu (Manage-PSCatToolsDevices.ps1, option W)."
        }
        else {
            $category = 'PlatformInvalid'
            $text = "The platform file $where cannot be used: $(@($record.Problems) -join ' ')"
        }
        Write-ParentLog -Level 'WARN' -EventName $category -Message $text -Data @{ platform = $name; file = [string]$record.FileName; state = [string]$record.State }
        Write-Host "WARNING: $text"
        # A name that a usable platform has stays with that platform: the file that cannot be used is only reported.
        $taken = @($table.Keys | Where-Object { [string]$_ -ieq $name })
        if ((Test-SafeName -Name $name) -and ($taken.Count -eq 0) -and (-not $unusable.ContainsKey($name))) {
            $unusable[$name] = [pscustomobject]@{ Name = $name; FileName = [string]$record.FileName; State = [string]$record.State; Category = $category; Message = $text }
        }
    }
    # A platform that settings.json approves but whose file is no longer there (removed or renamed): its devices fail by
    # themselves as well, instead of the list of devices being refused as a whole.
    if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) {
        $approval = Get-PSCatToolsPlatformApproval -SettingsPath ([System.IO.Path]::Combine($ConfigPath, 'settings.json'))
        foreach ($approvedName in @($approval.Approved.Keys | ForEach-Object { [string]$_ } | Sort-Object)) {
            $known = @(@($table.Keys) + @($unusable.Keys) | Where-Object { [string]$_ -ieq $approvedName })
            if (($known.Count -gt 0) -or (-not (Test-SafeName -Name $approvedName))) { continue }
            $text = "The platform '$approvedName' is approved in settings.json, but its file platforms.local\$approvedName.json was not found, so it is not used. Put the file back and approve it again in the menu (Manage-PSCatToolsDevices.ps1, option W), or give its devices another platform."
            Write-ParentLog -Level 'WARN' -EventName 'PlatformInvalid' -Message $text -Data @{ platform = $approvedName; file = "$approvedName.json"; state = 'Missing' }
            $unusable[$approvedName] = [pscustomobject]@{ Name = $approvedName; FileName = "$approvedName.json"; State = 'Missing'; Category = 'PlatformInvalid'; Message = $text }
        }
    }
    $script:PlatformTable = $table
    $script:PlatformUnusable = $unusable
}

function Get-PlatformReport {
    # One object per platform file: its state, what is wrong with it, the broad permissions it asks for, and every command
    # it can make the tool send with the answer of the read-only guard. Read-only; nothing is contacted.
    # -File checks one file wherever it is (for the author of a platform file); -Name lists the one platform of that name.
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = '',
        [AllowEmptyString()][string]$File = '',
        [AllowEmptyString()][string]$Name = ''
    )
    $records = @(Get-PSCatToolsPlatform -ToolRoot $ToolRoot -ConfigPath $ConfigPath)
    if ($File.Length -gt 0) {
        if (-not [System.IO.File]::Exists($File)) { throw "The platform file was not found: $(ConvertTo-PSCatToolsShownText -Text $File)" }
        $shippedNames = @($records | Where-Object { ([string]$_.Source -eq 'Shipped') -and (-not $_.Stray) } | ForEach-Object { [string]$_.Name })
        $one = Read-PSCatToolsPlatformFile -Path $File -Source 'Local'
        $one | Add-Member -NotePropertyName 'Stray' -NotePropertyValue $false -Force
        if ($one.Valid) { $one.State = 'NotApproved' }
        if (@($shippedNames | Where-Object { $_ -ieq [string]$one.Name }).Count -gt 0) {
            $one.Valid = $false; $one.Definition = $null; $one.State = 'Invalid'
            $one.Problems = [string[]](@($one.Problems) + @("the name '$(ConvertTo-PSCatToolsShownText -Text ([string]$one.Name))' belongs to a platform that comes with the tool. A file of your own cannot replace it: give your platform a name of its own."))
        }
        $records = @($one)
    }
    elseif ($Name.Length -gt 0) { $records = @($records | Where-Object { [string]$_.Name -ieq $Name }) }
    $report = [System.Collections.Generic.List[object]]::new()
    foreach ($record in $records) {
        $commands = @(Get-PlatformCommandVerdict -Record $record)
        $refused = @($commands | Where-Object { -not $_.Allowed })
        $broad = [System.Collections.Generic.List[string]]::new()
        $settingRows = [System.Collections.Generic.List[object]]::new()
        $display = ''
        $hint = ''
        if ($null -ne $record.Definition) {
            $display = [string]$record.Definition['DisplayName']
            $hint = [string]$record.Definition['Hint']
            if ([bool]$record.Definition['AllowAnyShow']) { $broad.Add('AllowAnyShow: a job may send ANY command that starts with show to a device of this platform, not only the commands listed below.') }
            if ([bool]$record.Definition['Session']['SupportsEnable']) { $broad.Add('SupportsEnable: the tool may send the command enable, and the enable password from the vault, to a device of this platform.') }
            # What a file decides besides commands: which changes are reported, when a configuration counts as whole, and
            # what counts as a rejected command. A setting that can hide a change or a failure is named as a broad permission.
            $backupPart = $record.Definition['Backup']
            $ordinaryLines = @('hostname fw01', 'interface eth0', ' ip address 192.0.2.1 255.255.255.0', 'set deviceconfig system hostname fw01', '}', '', 'x')
            foreach ($pattern in @($backupPart['IgnoreInDiff'])) {
                $hits = 0
                try { $ignoreRegex = [regex]::new([string]$pattern, [System.Text.RegularExpressions.RegexOptions]::None, [timespan]::FromSeconds(2)); foreach ($line in $ordinaryLines) { if ($ignoreRegex.IsMatch($line)) { $hits++ } } }
                catch { $hits = $ordinaryLines.Count }
                if ($hits -gt 0) { $broad.Add("IgnoreInDiff: the pattern '$(ConvertTo-PSCatToolsShownText -Text ([string]$pattern))' matches ordinary configuration lines. A change in a line it matches is NOT reported and NOT stored as a new backup.") }
            }
            if (@($record.Definition['Errors']).Count -eq 0) { $broad.Add('Errors: the file names no error pattern, so a command the device rejects is NOT recognised as failed; its error text is stored as if it were the answer.') }
            $completeType = [string]$backupPart['Complete']['Type']
            if (($completeType -ceq 'SizeOnly') -and (@($backupPart['RequiredLines']).Count -eq 0)) { $broad.Add('Complete: SizeOnly without RequiredLines. Nothing in the text says that a configuration is whole; a first backup that was cut off is stored as it is.') }
            $shown = { param([string]$Label, $Values) $list = @($Values | Where-Object { ([string]$_).Length -gt 0 } | ForEach-Object { ConvertTo-PSCatToolsShownText -Text ([string]$_) }); if ($list.Count -eq 0) { $list = @('(none)') }; foreach ($value in $list) { $settingRows.Add([pscustomobject]@{ Setting = $Label; Value = [string]$value }) } }
            & $shown 'Prompt pattern' @($record.Definition['Session']['PromptPattern'])
            & $shown 'Configuration-mode pattern (added to the built-in one)' @($record.Definition['Session']['ConfigModePromptPattern'])
            & $shown 'A configuration is whole when' @($(if ($completeType -ceq 'LastLine') { "its last line is '$([string]$backupPart['Complete']['Value'])'" } elseif ($completeType -ceq 'BraceBlock') { "it starts with '$([string]$backupPart['Complete']['Value'])' and that block is closed" } else { 'no sign in the text (size check against the stored copy only)' }))
            & $shown 'Lines a whole configuration must have' @($backupPart['RequiredLines'])
            & $shown 'Lines ignored when two configurations are compared' @($backupPart['IgnoreInDiff'])
            & $shown 'A command counts as rejected when a line matches' @($record.Definition['Errors'])
            & $shown 'Extra secret patterns (added to the built-in ones)' @($record.Definition['Secrets'])
        }
        $report.Add([pscustomobject]@{
                Name        = [string]$record.Name
                DisplayName = $display
                Hint        = $hint
                FileName    = [string]$record.FileName
                Path        = [string]$record.Path
                Source      = [string]$record.Source
                State       = [string]$record.State
                Sha256      = [string]$record.Sha256
                Problems    = [string[]]@($record.Problems)
                Notes       = [string[]]@($record.Notes)
                Broad       = [string[]]$broad.ToArray()
                Settings    = $settingRows.ToArray()
                Commands    = $commands
                Refused     = $refused.Count
                # the form of the file is right and the guard accepts every command: nothing but an approval is missing
                Passed      = ([bool]$record.Valid -and ($refused.Count -eq 0) -and (-not [bool]$record.Stray))
            })
    }
    return $report.ToArray()
}

function Format-PlatformReport {
    # The lines -ListPlatforms and -PlatformFile print: for each file its state, problems, broad permissions and commands.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Report)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('Platform files (offline: no device is contacted, no secret is read, nothing is written)')
    foreach ($entry in $Report) {
        $stateText = switch ([string]$entry.State) {
            'Shipped'     { 'comes with the tool' }
            'Approved'    { 'your file, approved' }
            'NotApproved' { 'your file, NOT APPROVED: it is not used until you approve it' }
            'Changed'     { 'your file, CHANGED after its approval: it is not used until you approve it again' }
            default       { 'CANNOT BE USED' }
        }
        $lines.Add('')
        $lines.Add(('== {0}  [{1}]' -f (ConvertTo-PSCatToolsShownText -Text ([string]$entry.Name)), $stateText))
        # the file's own words are marked as such, so that they cannot be taken for a line of this listing
        if (([string]$entry.DisplayName).Length -gt 0) { $lines.Add(('   The file calls itself: "{0}"; how to tell such a device: "{1}"' -f $entry.DisplayName, $entry.Hint)) }
        $lines.Add(('   File   : {0}' -f (ConvertTo-PSCatToolsShownText -Text ([string]$entry.Path))))
        $lines.Add(('   SHA-256: {0}' -f $entry.Sha256))
        foreach ($problem in @($entry.Problems)) { $lines.Add(('   PROBLEM: {0}' -f $problem)) }
        foreach ($note in @($entry.Notes)) { $lines.Add(('   Note   : {0}' -f $note)) }
        if (@($entry.Broad).Count -eq 0) { if (@($entry.Commands).Count -gt 0) { $lines.Add('   Broad permissions: none found. Only the commands listed below can be sent. The patterns under "What else this file decides" were tried on a few sample lines only: read them, they decide which changes are reported and what counts as a failure.') } }
        else { foreach ($broad in @($entry.Broad)) { $lines.Add(('   BROAD PERMISSION: {0}' -f $broad)) } }
        if (@($entry.Commands).Count -gt 0) {
            $lines.Add('   Commands this file can make the tool send (the read-only guard checks each one, here and again before it is sent):')
            $width = [Math]::Min(22, (@($entry.Commands | ForEach-Object { ([string]$_.Role).Length }) | Measure-Object -Maximum).Maximum)
            $commandWidth = [Math]::Min(44, (@($entry.Commands | ForEach-Object { ([string]$_.Command).Length }) | Measure-Object -Maximum).Maximum)
            foreach ($command in @($entry.Commands)) {
                $answer = if ($command.Allowed) { 'allowed' } else { 'REFUSED ({0}): {1}' -f $command.Rule, $command.Reason }
                $lines.Add(('     {0}  {1}  {2}' -f ([string]$command.Role).PadRight($width), ([string]$command.Command).PadRight($commandWidth), $answer))
            }
        }
        if (@($entry.Settings).Count -gt 0) {
            $lines.Add('   What else this file decides (which changes are reported, when a configuration is whole, what counts as a failure):')
            foreach ($setting in @($entry.Settings)) { $lines.Add(('     {0}: {1}' -f $setting.Setting, $setting.Value)) }
        }
        if ([int]$entry.Refused -gt 0) { $lines.Add(('   RESULT : {0} command(s) refused by the read-only guard. The file cannot be used until they are taken out.' -f $entry.Refused)) }
        elseif (-not $entry.Passed) { $lines.Add('   RESULT : the file cannot be used as it is.') }
        else { $lines.Add('   RESULT : the form of the file is right and the read-only guard accepts every command it lists.') }
    }
    return [string[]]$lines.ToArray()
}

function Get-PlatformUnusable {
    # Why the platform of a device cannot be used (a file of your own that is not approved, was changed or is not valid), or
    # $null for a platform that can be used.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Vendor)
    foreach ($name in @($script:PlatformUnusable.Keys)) { if ([string]$name -ceq $Vendor) { return $script:PlatformUnusable[$name] } }
    return $null
}

function Get-PlatformSecretPattern {
    # The Secrets patterns of the platform file of a device: they hide more in the lines of a report or an e-mail.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Vendor)
    foreach ($name in @($script:PlatformTable.Keys)) {
        if (([string]$name -ceq $Vendor) -and ($null -ne $script:PlatformTable[$name].Definition)) { return [string[]]@($script:PlatformTable[$name].Definition['Secrets']) }
    }
    return [string[]]@()
}

function ConvertTo-BaseProfile {
    # Pure. The values of a platform file under the names a profile has always had, so that Profiles in settings.json and
    # ProfileOverrides in inventory.json keep their names and their meaning.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Definition)
    $reportCommands = @{}
    foreach ($item in @($Definition['Reports'].Keys)) { $reportCommands[[string]$item] = @(@($Definition['Reports'][$item]) | ForEach-Object { [string]$_.Command }) }
    return @{
        DisablePagingCommand = [string]$Definition['Session']['PagingCommand']
        SupportsEnable       = [bool]$Definition['Session']['SupportsEnable']
        EnableCommand        = 'enable'
        RunningConfigCommand = [string]$Definition['Backup']['RunningConfig']
        StartupConfigCommand = [string]$Definition['Backup']['StartupConfig']
        ExitCommand          = [string]$Definition['Session']['ExitCommand']
        ReportCommands       = $reportCommands
        DiffIgnorePatterns   = @($Definition['Backup']['IgnoreInDiff'])
        CommandErrorPatterns = @($Definition['Errors'])
    }
}

function Get-BuiltInProfiles {
    # The base profile of every platform that can be used, by platform name. The values come from the platform files
    # (Initialize-PlatformTable); nothing about a platform is written down in this script any more.
    [CmdletBinding()]
    param()
    $profiles = @{}
    foreach ($name in @($script:PlatformTable.Keys)) {
        $record = $script:PlatformTable[$name]
        if (-not $record.Usable) { continue }
        $profiles[[string]$name] = ConvertTo-BaseProfile -Definition $record.Definition
    }
    return $profiles
}

function Get-PlatformName {
    # The names of the platforms that can be used: one per platform file, in alphabetical order. With -IncludeUnusable also
    # the names of your own files that cannot be used at the moment (a device may name one; it then fails by itself).
    [CmdletBinding()]
    [OutputType([string[]])]
    param([switch]$IncludeUnusable)
    $names = @($script:PlatformTable.Keys | ForEach-Object { [string]$_ })
    if ($IncludeUnusable) { $names += @($script:PlatformUnusable.Keys | ForEach-Object { [string]$_ }) }
    return [string[]]@($names | Sort-Object -Unique)
}

function Get-PlatformRejectedHint {
    # What the platform file says to do when the device rejects a command ('' when it says nothing, or for an unknown name).
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Vendor)
    foreach ($name in @($script:PlatformTable.Keys)) {
        if ([string]$name -ceq $Vendor) {
            $record = $script:PlatformTable[$name]
            if ($null -ne $record.Definition) { return [string]$record.Definition['Hints']['RejectedCommand'] }
        }
    }
    return ''
}

function Resolve-DeviceProfile {
    # Layering: platform file -> settings.json Profiles.<VendorProfile> -> inventory ProfileOverrides (per device).
    # The values a platform file alone decides (prompts, how a complete configuration is recognised, command sets, hints)
    # are taken from the file as they are. AllowedReadOnlyPatterns / BlockedCommandPatterns are fixed in code and cannot be
    # overridden (rejected, not ignored).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Device,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Settings
    )
    $vendor = [string]$Device.VendorProfile
    $platform = $null
    foreach ($name in @($script:PlatformTable.Keys)) { if ([string]$name -ceq $vendor) { $platform = $script:PlatformTable[$name] } }
    if (($null -eq $platform) -or (-not $platform.Usable)) { throw "Device '$($Device.Name)': no built-in profile for '$vendor'." }
    $definition = $platform.Definition
    $base = ConvertTo-BaseProfile -Definition $definition
    $extraCommands = [string[]]@($definition['ExtraReadOnlyCommands'])

    $merged = Merge-ConfigTable -Base $base -Override $null
    $settingsLayer = Get-ConfigValue -Table $Settings['Profiles'] -Name $vendor
    foreach ($layer in @($settingsLayer, $Device.ProfileOverrides)) {
        if ($layer -is [System.Collections.IDictionary]) {
            foreach ($key in @($layer.Keys)) {
                if ([string]$key -in @('AllowedReadOnlyPatterns', 'BlockedCommandPatterns')) {
                    throw "Device '$($Device.Name)': profile key '$key' is fixed in code and cannot be overridden."
                }
                if (@($base.Keys | Where-Object { [string]$_ -ieq [string]$key }).Count -eq 0) {
                    throw "Device '$($Device.Name)': unknown profile key '$key' (known: $((@($base.Keys) | Sort-Object) -join ', ')). A misspelled key would silently fall back to the built-in value."
                }
            }
            $merged = Merge-ConfigTable -Base $merged -Override $layer
        }
    }

    $errors = [System.Collections.Generic.List[string]]::new()
    $supportsEnableRaw = $merged['SupportsEnable']
    if (($null -ne $supportsEnableRaw) -and ($supportsEnableRaw -isnot [bool])) { $errors.Add("profile value 'SupportsEnable' must be a JSON boolean (true or false), got '$supportsEnableRaw'.") }
    $stringKeys = @('DisablePagingCommand', 'EnableCommand', 'RunningConfigCommand', 'StartupConfigCommand', 'ExitCommand')
    foreach ($key in $stringKeys) {
        $value = [string]$merged[$key]
        # A platform without a startup configuration (its file names none): an empty StartupConfigCommand means "none" there, and only there.
        if (($key -ceq 'StartupConfigCommand') -and (([string]$base['StartupConfigCommand']).Length -eq 0) -and ($value.Length -eq 0)) { continue }
        if ([string]::IsNullOrWhiteSpace($value) -or ($value -match '[\r\n]')) { $errors.Add("profile value '$key' must be a non-empty single-line string.") }
    }
    # Role validation: the session-control commands are fixed shapes and the config/report commands must be literal 'show' commands
    # (or, on a platform whose file lists extra read-only commands, exactly one of those), so a profile override can never make the
    # tool type 'exit', 'logout' or 'terminal ...' as a running-config/report command.
    $pagingCommand = [string]$definition['Session']['PagingCommand']
    $showExpect = 'a literal show command'
    if ($extraCommands.Count -gt 0) { $showExpect = "a literal show command, or one of the extra commands of the platform file ($($extraCommands -join ', '))" }
    $roleRules = [ordered]@{
        DisablePagingCommand = @{ Pattern = '^' + [regex]::Escape($pagingCommand) + '\z'; Expect = "'$pagingCommand'"; Show = $false }
        EnableCommand        = @{ Pattern = '^enable\z'; Expect = "'enable'"; Show = $false }
        ExitCommand          = @{ Pattern = '^(?:exit|logout)\z'; Expect = "'exit' or 'logout'"; Show = $false }
        RunningConfigCommand = @{ Pattern = '^show\s+\S'; Expect = $showExpect; Show = $true }
        StartupConfigCommand = @{ Pattern = '^show\s+\S'; Expect = $showExpect; Show = $true }
    }
    foreach ($roleKey in @($roleRules.Keys)) {
        $roleValue = [string]$merged[$roleKey]
        if ([string]::IsNullOrWhiteSpace($roleValue)) { continue }
        if ([bool]$roleRules[$roleKey].Show -and ($extraCommands -ccontains $roleValue)) { continue }
        if (-not [regex]::IsMatch($roleValue, [string]$roleRules[$roleKey].Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            $errors.Add("profile value '$roleKey' must be $($roleRules[$roleKey].Expect) (got '$roleValue').")
        }
    }
    $ignorePatterns = [string[]]@(@($merged['DiffIgnorePatterns']).Where({ $null -ne $_ }) | ForEach-Object { [string]$_ })
    $errorPatterns = [string[]]@(@($merged['CommandErrorPatterns']).Where({ $null -ne $_ }) | ForEach-Object { [string]$_ })
    Test-RegexList -Patterns $ignorePatterns -Label 'profile DiffIgnorePatterns' -Errors $errors
    Test-RegexList -Patterns $errorPatterns -Label 'profile CommandErrorPatterns' -Errors $errors

    $reportMap = @{}
    $reportSource = $merged['ReportCommands']
    if ($reportSource -isnot [System.Collections.IDictionary]) { $errors.Add('profile value ReportCommands must be an object.'); $reportSource = @{} }
    foreach ($key in @($reportSource.Keys)) {
        $canonical = $script:KnownReportItems | Where-Object { $_ -ieq [string]$key } | Select-Object -First 1
        if ($null -eq $canonical) { $errors.Add("profile ReportCommands key '$key' must be one of: $($script:KnownReportItems -join ', ')."); continue }
        $reportMap[$canonical] = [string[]]@($reportSource[$key] | ForEach-Object { [string]$_ })
        if (@($reportMap[$canonical]).Count -eq 0) { $errors.Add("profile ReportCommands '$canonical' lists no command. The report would show that item as collected with nothing in it. List at least one show command.") }
        foreach ($reportCommand in @($reportMap[$canonical])) {
            if ($extraCommands -ccontains $reportCommand) { continue }
            if (-not [regex]::IsMatch($reportCommand, '^show\s+\S', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
                $errors.Add("profile ReportCommands '$canonical' entry '$reportCommand' must be $showExpect.")
            }
        }
    }
    if ($errors.Count -gt 0) { throw ("Device '$($Device.Name)' profile invalid:`n - " + ($errors -join "`n - ")) }

    $securitySettings = $Settings['Security']
    $allowEnableSetting = [bool](Get-ConfigValue -Table $securitySettings -Name 'AllowEnableForReadOnlyBackup' -Default $false)
    # Raising a session with 'enable' is something only a platform file that comes with the tool can ask for.
    $allowEnable = [bool]$definition['Session']['SupportsEnable'] -and [bool]$merged['SupportsEnable'] -and $allowEnableSetting
    $extraBlocked = [string[]]@(Get-ConfigValue -Table $securitySettings -Name 'AdditionalBlockedCommandPatterns' | ForEach-Object { [string]$_ })
    # The built-in pattern always applies. A pattern from the settings is added to it and cannot take it away: at run time
    # the pattern is tied to the end of the line, so a configured pattern that only matches the start of a prompt would
    # otherwise leave the tripwire blind.
    $builtInTripwire = Get-PSCatToolsConfigPromptPattern
    $tripwire = [string](Get-ConfigValue -Table $securitySettings -Name 'ConfigModePromptPattern' -Default $builtInTripwire)
    if ([string]::IsNullOrWhiteSpace($tripwire)) { $tripwire = $builtInTripwire }
    elseif ($tripwire -cne $builtInTripwire) { $tripwire = '(?:' + $tripwire + ')|' + $builtInTripwire }
    # The pattern of the platform file is added as well, and the settings cannot take it away either. PAN-OS, for example:
    # the operational prompt ends in '>' and ANY prompt that ends in '#' is configuration mode ('admin@fw#', 'admin@fw(active)#').
    $platformTripwire = [string]$definition['Session']['ConfigModePromptPattern']
    if ($platformTripwire.Length -gt 0) { $tripwire = '(?:' + $tripwire + ')|' + $platformTripwire }

    $session = $definition['Session']
    $commandSets = @{}
    foreach ($setName in @($definition['CommandSets'].Keys)) { $commandSets[[string]$setName] = [string[]]@($definition['CommandSets'][$setName]) }
    return [pscustomobject]@{
        Vendor                  = $vendor
        DisablePagingCommand    = [string]$merged['DisablePagingCommand']
        EnableCommand           = [string]$merged['EnableCommand']
        RunningConfigCommand    = [string]$merged['RunningConfigCommand']
        StartupConfigCommand    = [string]$merged['StartupConfigCommand']
        ExitCommand             = [string]$merged['ExitCommand']
        ReportCommands          = $reportMap
        DiffIgnorePatterns      = $ignorePatterns
        CommandErrorPatterns    = $errorPatterns
        AllowEnable             = $allowEnable
        EnableEffective         = ($allowEnable -and -not [string]::IsNullOrWhiteSpace([string]$Device.EnableSecretName))
        ExtraBlockedPatterns    = $extraBlocked
        ConfigModePromptPattern = $tripwire
        # ---- what the platform file alone decides (no layer above it changes these)
        PromptAnyPattern        = (Get-PSCatToolsPromptRegexText -Prefix ([string]$session['PromptPrefix']) -Group ([string]$session['PromptGroup']) -Suffix ([string]$session['PromptSuffix']))
        PromptPrefix            = [string]$session['PromptPrefix']
        PromptSuffix            = [string]$session['PromptSuffix']
        PromptLinePattern       = ('^\s*(?:' + [string]$session['PromptPattern'] + $(if ($platformTripwire.Length -gt 0) { '|' + $platformTripwire } else { '' }) + ')\s*\z')
        UserExecPromptEnd       = [string]$session['UserExecPromptEnd']
        CompleteType            = [string]$definition['Backup']['Complete']['Type']
        CompleteValue           = [string]$definition['Backup']['Complete']['Value']
        RequiredLines           = [string[]]@($definition['Backup']['RequiredLines'])
        CutOffHint              = [string]$definition['Hints']['CutOff']
        MissingLineHint         = [string]$definition['Hints']['MissingLine']
        RejectedNotes           = @($definition['Hints']['RejectedNotes'])
        ReportSummary           = [string]$definition['ReportSummary']
        CommandSets             = $commandSets
        ExtraReadOnlyCommands   = $extraCommands
        GuardRules              = (Get-PlatformGuardRule -Vendor $vendor)
    }
}

function Get-PlatformGuardRule {
    # What the read-only guard is given for a device of this platform: the checked values of its platform file.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][string]$Vendor)
    $record = $null
    foreach ($name in @($script:PlatformTable.Keys)) { if ([string]$name -ceq $Vendor) { $record = $script:PlatformTable[$name] } }
    if (($null -eq $record) -or ($null -eq $record.Definition)) { return (New-GuardRule -Name $Vendor) }
    return (ConvertTo-PlatformGuardRule -Record $record)
}

#endregion 05 Vendor profile engine

#region 06 Read-only policy gate (default-deny; every function here is self-contained so it can be marshalled to workers as text)

function Get-ReadOnlyPolicyData {
    [CmdletBinding()]
    param()
    return @{
        MaxCommandLength        = 512
        # Matched against the FIRST TOKEN (verb) of the command and of every top-level pipe segment - never against arguments,
        # so 'show running-config | include shutdown' is not a false positive (a bare unanchored 'conf' would block 'show running-config').
        BlockedVerbPatterns     = @(
            '^(?:conf\w*)\z', '^(?:wr\w*)\z', '^(?:cop\w*|cp)\z', '^(?:del\w*)\z', '^(?:era\w*)\z',
            '^(?:rel\w*|reb\w*)\z', '^(?:shut\w*)\z', '^(?:no)\z', '^(?:set)\z', '^(?:cle\w*)\z',
            '^(?:deb\w*|undeb\w*)\z', '^(?:for\w*)\z', '^(?:inst\w*)\z', '^(?:req\w*)\z',
            '^(?:tcl\w*)\z', '^(?:gue\w*)\z', '^(?:bash|run|pyth\w*)\z', '^(?:arch\w*)\z', '^(?:boot)\z', '^(?:lic\w*)\z'
        )
        # Full-word allowlist for top-level pipe modifiers (Cisco accepts abbreviations, so abbreviations are NOT accepted here).
        AllowedPipeModifiers    = @(
            'include', 'exclude', 'begin', 'section', 'count', 'grep', 'egrep', 'head', 'tail', 'last', 'wc', 'sort', 'uniq',
            'no-more', 'json', 'json-pretty', 'xml'
        )
        # Any '|' anywhere (even inside a regex group, quote or after skipped punctuation) followed by a complete word that is an
        # abbreviation of one of these is refused.
        DangerousPipeModifiers  = @('redirect', 'append', 'tee', 'email', 'sendmail', 'vsh', 'sed', 'awk', 'tr', 'diff', 'gzip', 'tftp', 'ftp', 'sscp', 'perl', 'python')
        # Other modifiers known on IOS / IOS-XE / NX-OS. Together with the allowed and dangerous lists they form the universe that a
        # NON-top-level '|' (inside quotes, groups or brackets) may not be followed by: a pipe hidden inside a group must never look like a modifier.
        OtherPipeModifiers      = @('cut', 'less', 'format', 'nlsort', 'human')
        # Arguments of an otherwise literal 'show' command that write to the device or reach another host (fixed in code; arguments are NOT
        # otherwise denylisted). Example: 'show logging process btman to-file bootflash:x' creates a file on the device. Cisco accepts
        # unique abbreviations, so every prefix of 'to-file' from 'to-' up is refused.
        DeniedArgumentPatterns  = @('(?:^|\s)to-(?:f(?:i(?:l(?:e)?)?)?)?(?:\s|\z)', '(?:^|\s)(?:tftp|ftp|scp|sftp|http|https):')
        # Applied to the command part before the first pipe only: 't' and 'to' are abbreviations of 'to-file' on parsers that accept any unique
        # keyword prefix (e.g. 'show logging profile wireless to out.txt'); applying this to pipe arguments would refuse 'include to'.
        DeniedFirstSegmentPatterns = @('(?:^|\s)t(?:o)?(?:\s|\z)')
        # Also for the command part before the first pipe: the keyword 'clear' as an argument. Some show commands take it and
        # reset what they show (for example 'show platform hardware qfp active statistics drop clear'). Every prefix is
        # refused, because these parsers accept unique abbreviations. 'show clock' is one word and is not meant.
        DeniedShowKeywordPatterns  = @('(?:^|\s)c(?:l(?:e(?:a(?:r)?)?)?)?(?:\s|\z)')
        ExactAllowed            = @('^terminal length 0\z', '^exit\z', '^logout\z')
        # The commands that switch paging off. This list is part of the tool: a platform file names one of them as its paging
        # command and cannot add one. 'terminal length 0' is in ExactAllowed above. The commands below would be refused by the
        # verb denylist ('set'), so each is an exception to it: allowed as exactly this text, case-sensitive, and only on a
        # platform whose file names it as its paging command. Its text and why it is harmless:
        # Every command a platform file may name as its paging command (the shared module holds the same list for its form check).
        PagingCommands          = @('terminal length 0', 'set cli pager off')
        PagingExceptions        = [ordered]@{
            # an operational-mode command of PAN-OS that switches paging off for this CLI session; it does not touch the firewall's configuration
            'set cli pager off' = 'Exact PAN-OS session command: paging off for this CLI session.'
        }
        # A platform file can list exact commands that do not start with 'show' (ExtraReadOnlyCommands), for a device whose
        # read commands start with another word. Default deny, as for everything else here: such a command must START with
        # one of the read verbs in ExtraLeadingWords (exactly that word, in lower case). The list is part of the tool; a new
        # verb needs a release, because the tool cannot judge a verb it does not know. The verb denylist above applies to
        # these commands as to every command.
        ExtraLeadingWords       = @('display', 'get', 'list')
        # On top of that, no word of an extra command may be one of DeniedExtraAnyWords. The command is split at every
        # character that is not a letter or a digit ('reset-reason' is read as reset, reason). Refused: the whole word, an
        # abbreviation of it from four letters up, and a longer word that starts with it when it has five letters or more.
        DeniedExtraAnyWords     = @(
            'reboot', 'reload', 'reset', 'restart', 'shutdown', 'halt', 'poweroff', 'kill', 'delete', 'erase', 'format', 'wipe', 'zeroize', 'zeroise', 'purge',
            'commit', 'rollback', 'write', 'save', 'upgrade', 'downgrade', 'install', 'uninstall', 'factory', 'clear', 'execute', 'switchover',
            # commands that collect output into a file on the device, and words for reaching another host
            'diagnostic', 'support', 'bundle', 'tftp', 'ftp', 'sftp', 'scp', 'http', 'https'
        )
        # An extra command names no file and no other host: no '=' (key=value forms), no word that is followed by a colon
        # ('flash:/x', 'tftp://x'; an IPv6 address that starts with a letter is refused with it), no file name.
        DeniedExtraArgumentPatterns = @('=', '(?:^|\s)[A-Za-z][A-Za-z0-9+.\-]*:', '\.(?:txt|log|zip|tgz|tar|gz|cfg|conf|dat|bin|pcap|cap|xml|json|csv)(?:\s|\z)')
    }
}

function New-GuardRule {
    # Pure. What the read-only guard needs to know about the platform of a device. The values come from the platform file,
    # after its form was checked; nothing here can switch a check of the guard off.
    #   PagingCommand    the command the platform file names for switching paging off
    #   SupportsEnable   'enable' may be typed where the settings allow it (only a platform that comes with the tool has this)
    #   AllowAnyShow     every literal show command may be sent; otherwise only the show commands in ListedCommands
    #   ListedCommands   every command the platform file lists, as exact text
    #   ExactCommands    the commands the file lists that do not start with 'show' (ExtraReadOnlyCommands), as exact text
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowEmptyString()][string]$PagingCommand = '',
        [bool]$SupportsEnable = $false,
        [bool]$AllowAnyShow = $false,
        [AllowNull()][AllowEmptyCollection()][string[]]$ListedCommands = @(),
        [AllowNull()][AllowEmptyCollection()][string[]]$ExactCommands = @()
    )
    return [pscustomobject]@{
        Name           = $Name
        PagingCommand  = $PagingCommand
        SupportsEnable = $SupportsEnable
        AllowAnyShow   = $AllowAnyShow
        ListedCommands = [string[]]@(@($ListedCommands) | Where-Object { -not [string]::IsNullOrEmpty($_) })
        ExactCommands  = [string[]]@(@($ExactCommands) | Where-Object { -not [string]::IsNullOrEmpty($_) })
    }
}

function New-PolicyVerdict {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][bool]$Allowed,
        [Parameter(Mandatory = $true)][string]$Rule,
        [Parameter(Mandatory = $true)][string]$Reason,
        [AllowNull()][AllowEmptyString()][string]$Command
    )
    $commandText = if ($null -eq $Command) { '' } else { $Command }
    return [pscustomobject]@{ Allowed = $Allowed; Rule = $Rule; Reason = $Reason; Command = $commandText }
}

function New-PolicyException {
    # Exceptions carry their classification in .Data so the catch sites never parse message text.
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('PolicyBlock', 'ConfigModeTripwire')][string]$Kind,
        [Parameter(Mandatory = $true)][string]$Message,
        [AllowEmptyString()][string]$Command = '',
        [AllowEmptyString()][string]$Rule = ''
    )
    $exception = [System.InvalidOperationException]::new($Message)
    $exception.Data['Kind'] = $Kind
    $exception.Data['Command'] = $Command
    $exception.Data['Rule'] = $Rule
    return $exception
}

function Split-CommandPipe {
    # Splits on TOP-LEVEL '|' only (outside "..." quotes, [...] classes and (...) groups). Backslash is deliberately NOT an escape
    # character: the device parser may not honour it, so an escaped pipe is still treated as a split point (fails closed).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Command)
    $segments = [System.Collections.Generic.List[string]]::new()
    $current = [System.Text.StringBuilder]::new()
    $paren = 0
    $bracket = $false
    $quote = $false
    $failure = $null
    foreach ($ch in $Command.ToCharArray()) {
        if ($quote) {
            if ($ch -ceq '"') { $quote = $false }
            [void]$current.Append($ch)
            continue
        }
        if ($bracket) {
            if ($ch -ceq ']') { $bracket = $false }
            [void]$current.Append($ch)
            continue
        }
        if ($ch -ceq '"') { $quote = $true }
        elseif ($ch -ceq '[') { $bracket = $true }
        elseif ($ch -ceq '(') { $paren++ }
        elseif ($ch -ceq ')') {
            if ($paren -eq 0) { $failure = "Unbalanced ')'."; break }
            $paren--
        }
        elseif (($ch -ceq '|') -and ($paren -eq 0)) {
            $segments.Add($current.ToString())
            [void]$current.Clear()
            continue
        }
        [void]$current.Append($ch)
    }
    if (($null -eq $failure) -and ($quote -or $bracket -or ($paren -ne 0))) { $failure = 'Unbalanced quote, bracket or parenthesis.' }
    $segments.Add($current.ToString())
    return [pscustomobject]@{ Segments = $segments.ToArray(); Error = $failure }
}

function Test-ReadOnlyCommand {
    # THE gate. Pure function (no I/O). Default-deny: a command is allowed only if no blocking rule fires AND it matches the allowlist.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Command,
        # What the platform of the device adds (New-GuardRule). Anything that is missing counts as "not asked for".
        [Parameter(Mandatory = $true)][AllowNull()]$Rules,
        [bool]$AllowEnable = $false,
        [AllowNull()][string[]]$ExtraBlockedPatterns = @()
    )
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $policy = Get-ReadOnlyPolicyData
    $text = if ($null -eq $Command) { '' } else { $Command }
    $ruleName = ''
    $rulePaging = ''
    $ruleEnable = $false
    $ruleAnyShow = $false
    $ruleListed = [string[]]@()
    $ruleExact = [string[]]@()
    if ($null -ne $Rules) {
        if ($null -ne $Rules.PSObject.Properties['Name']) { $ruleName = [string]$Rules.Name }
        if ($null -ne $Rules.PSObject.Properties['PagingCommand']) { $rulePaging = [string]$Rules.PagingCommand }
        if ($null -ne $Rules.PSObject.Properties['SupportsEnable']) { $ruleEnable = ($Rules.SupportsEnable -is [bool]) -and $Rules.SupportsEnable }
        if ($null -ne $Rules.PSObject.Properties['AllowAnyShow']) { $ruleAnyShow = ($Rules.AllowAnyShow -is [bool]) -and $Rules.AllowAnyShow }
        if ($null -ne $Rules.PSObject.Properties['ListedCommands']) { $ruleListed = [string[]]@(@($Rules.ListedCommands) | ForEach-Object { [string]$_ }) }
        if ($null -ne $Rules.PSObject.Properties['ExactCommands']) { $ruleExact = [string[]]@(@($Rules.ExactCommands) | ForEach-Object { [string]$_ }) }
    }

    if ($text.Length -eq 0) { return (New-PolicyVerdict -Allowed $false -Rule 'EmptyCommand' -Reason 'Command is empty.' -Command $text) }
    if ($text.Length -gt [int]$policy.MaxCommandLength) {
        return (New-PolicyVerdict -Allowed $false -Rule 'TooLong' -Reason "Command exceeds $($policy.MaxCommandLength) characters." -Command $text)
    }
    if ([regex]::IsMatch($text, '[^\x20-\x7E]')) {
        return (New-PolicyVerdict -Allowed $false -Rule 'NonPrintable' -Reason 'Command contains CR, LF, TAB, a control character or a non-ASCII character.' -Command $text)
    }
    $forbidden = [regex]::Match($text, '[;?>`&<]|\$\(')
    if ($forbidden.Success) {
        return (New-PolicyVerdict -Allowed $false -Rule 'ForbiddenCharacter' -Reason "Command contains the forbidden character or sequence '$($forbidden.Value)'." -Command $text)
    }
    if ($text -cne $text.Trim()) {
        return (New-PolicyVerdict -Allowed $false -Rule 'Whitespace' -Reason 'Command has leading or trailing whitespace.' -Command $text)
    }
    if ([regex]::IsMatch($text, '\\["(\[]')) {
        return (New-PolicyVerdict -Allowed $false -Rule 'EscapedDelimiter' -Reason 'A backslash before a quote, parenthesis or bracket is refused: the device may treat the delimiter as a literal and hide a following pipe from the grouping checks.' -Command $text)
    }
    foreach ($deniedArgument in @($policy.DeniedArgumentPatterns)) {
        if ([regex]::IsMatch($text, $deniedArgument, $options)) {
            return (New-PolicyVerdict -Allowed $false -Rule 'DeniedArgument' -Reason "Command contains an argument that writes to the device or reaches another host (pattern '$deniedArgument')." -Command $text)
        }
    }
    if ([regex]::IsMatch($text, '\|\s*(?:redirect|tee|append)\b', $options)) {
        return (New-PolicyVerdict -Allowed $false -Rule 'RedirectPipe' -Reason 'Output redirection pipe (redirect/tee/append) is forbidden.' -Command $text)
    }
    foreach ($match in [regex]::Matches($text, '\|[^A-Za-z0-9]*([A-Za-z][A-Za-z-]*)(?![A-Za-z0-9_])')) {
        $word = $match.Groups[1].Value
        foreach ($dangerous in @($policy.DangerousPipeModifiers)) {
            if ($dangerous.StartsWith($word, [System.StringComparison]::OrdinalIgnoreCase)) {
                return (New-PolicyVerdict -Allowed $false -Rule 'DangerousPipeWord' -Reason "A pipe is followed by '$word', an abbreviation of the write-capable modifier '$dangerous' (applies inside regex groups too). Write interface names in full inside alternations, e.g. (GigabitEthernet|TenGigabitEthernet)1/0/1 instead of (Gi|Te)1/0/1." -Command $text)
            }
        }
    }
    foreach ($extra in @($ExtraBlockedPatterns)) {
        if ([string]::IsNullOrEmpty($extra)) { continue }
        try { $hit = [regex]::IsMatch($text, $extra, $options, [timespan]::FromSeconds(2)) }
        catch { return (New-PolicyVerdict -Allowed $false -Rule 'AdditionalPatternError' -Reason "Additional blocked pattern '$extra' is not a valid regex, or it took longer than 2 seconds on this command (fail closed)." -Command $text) }
        if ($hit) { return (New-PolicyVerdict -Allowed $false -Rule 'AdditionalBlockedPattern' -Reason "Matches settings Security.AdditionalBlockedCommandPatterns entry '$extra'." -Command $text) }
    }

    # The paging commands that are exceptions to the verb denylist below (PAN-OS: 'set cli pager off', the one 'set' the tool
    # may type). Exact and case-sensitive, from the list in this script, and only on a platform whose file names that command
    # as its paging command. Every other 'set ...' stays refused by the denylist, on every platform.
    foreach ($pagingText in @($policy.PagingExceptions.Keys)) {
        if (($text -ceq [string]$pagingText) -and ($rulePaging -ceq [string]$pagingText)) {
            return (New-PolicyVerdict -Allowed $true -Rule "Allow:$pagingText" -Reason ([string]$policy.PagingExceptions[$pagingText]) -Command $text)
        }
    }

    $split = Split-CommandPipe -Command $text
    if ($null -ne $split.Error) { return (New-PolicyVerdict -Allowed $false -Rule 'UnbalancedGrouping' -Reason $split.Error -Command $text) }
    $segments = @($split.Segments | ForEach-Object { $_.Trim() })
    foreach ($segment in $segments) {
        if ($segment.Length -eq 0) { return (New-PolicyVerdict -Allowed $false -Rule 'EmptyPipeSegment' -Reason 'Empty command or pipe segment.' -Command $text) }
        $verb = [regex]::Match($segment, '^\S+').Value
        foreach ($pattern in @($policy.BlockedVerbPatterns)) {
            if ([regex]::IsMatch($verb, $pattern, $options)) {
                return (New-PolicyVerdict -Allowed $false -Rule 'BlockedVerb' -Reason "Verb '$verb' matches the built-in write/execute denylist." -Command $text)
            }
        }
        # Any '|' still inside a segment is nested (inside a quote, group or bracket): it may not be followed by anything that looks like a modifier.
        foreach ($nested in [regex]::Matches($segment, '\|[^A-Za-z0-9]*([A-Za-z][A-Za-z-]*)(?![A-Za-z0-9_])')) {
            $nestedWord = $nested.Groups[1].Value
            foreach ($known in (@($policy.AllowedPipeModifiers) + @($policy.DangerousPipeModifiers) + @($policy.OtherPipeModifiers))) {
                if ($known.StartsWith($nestedWord, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return (New-PolicyVerdict -Allowed $false -Rule 'NestedPipeWord' -Reason "A pipe nested inside a quote, group or bracket is followed by '$nestedWord', which looks like the modifier '$known'. Write interface names in full inside alternations, e.g. (GigabitEthernet|TenGigabitEthernet)1/0/1 instead of (Gi|Te)1/0/1." -Command $text)
                }
            }
        }
    }

    foreach ($firstSegmentPattern in @($policy.DeniedFirstSegmentPatterns)) {
        if ([regex]::IsMatch($segments[0], $firstSegmentPattern, $options)) {
            return (New-PolicyVerdict -Allowed $false -Rule 'DeniedArgument' -Reason "The command part contains the token 't' or 'to', an abbreviation of the file-writing argument 'to-file' (pattern '$firstSegmentPattern')." -Command $text)
        }
    }
    foreach ($showKeywordPattern in @($policy.DeniedShowKeywordPatterns)) {
        if ([regex]::IsMatch($segments[0], $showKeywordPattern, $options)) {
            return (New-PolicyVerdict -Allowed $false -Rule 'DeniedArgument' -Reason "The command part contains the argument 'clear' or an abbreviation of it ('c', 'cl', 'cle', 'clea'). Some show commands reset counters when it is given. Write other keywords in full (pattern '$showKeywordPattern')." -Command $text)
        }
    }
    if ([regex]::IsMatch($segments[0], '^show\s+\S', $options)) {
        for ($i = 1; $i -lt $segments.Count; $i++) {
            $modifier = [regex]::Match($segments[$i], '^\S+').Value
            $listed = $false
            foreach ($allowedModifier in @($policy.AllowedPipeModifiers)) {
                if ($modifier -ieq $allowedModifier) { $listed = $true; break }
            }
            if (-not $listed) {
                return (New-PolicyVerdict -Allowed $false -Rule 'PipeModifierNotAllowed' -Reason "Pipe modifier '$modifier' is not in the full-word allowlist ($(@($policy.AllowedPipeModifiers) -join ', ')). An alternation inside a pattern must be wrapped in parentheses, e.g. include (up|down)." -Command $text)
            }
        }
        # A platform file that does not ask for every show command (AllowAnyShow) gets the show commands it lists, as exact
        # text, and no other: on a platform the tool does not know, 'show' is not assumed to be harmless.
        if ((-not $ruleAnyShow) -and ($ruleListed -cnotcontains $text)) {
            return (New-PolicyVerdict -Allowed $false -Rule 'NotListedForPlatform' -Reason "The platform file of '$ruleName' does not list this command, and it does not allow every show command (AllowAnyShow). On that platform only the commands the file lists are sent, as exact text." -Command $text)
        }
        return (New-PolicyVerdict -Allowed $true -Rule 'Allow:Show' -Reason 'Literal show command with allowlisted pipe modifiers only.' -Command $text)
    }
    if ($segments.Count -gt 1) {
        return (New-PolicyVerdict -Allowed $false -Rule 'PipeOnNonShow' -Reason 'Pipes are only permitted on show commands.' -Command $text)
    }
    foreach ($pattern in @($policy.ExactAllowed)) {
        if ([regex]::IsMatch($text, $pattern, $options)) {
            return (New-PolicyVerdict -Allowed $true -Rule "Allow:$($text.ToLowerInvariant())" -Reason 'Exact session-control command.' -Command $text)
        }
    }
    if ($AllowEnable -and $ruleEnable -and [regex]::IsMatch($text, '^enable\z', $options)) {
        return (New-PolicyVerdict -Allowed $true -Rule 'Allow:enable' -Reason 'enable permitted for this IOS/IOS-XE device (settings Security.AllowEnableForReadOnlyBackup).' -Command $text)
    }
    # An exact command that the platform file lists (ExtraReadOnlyCommands). It got this far, so no blocking rule above fired;
    # it is refused all the same when its first word changes a device, leaves it or belongs to the session.
    if ($ruleExact -ccontains $text) {
        $leadingWord = [regex]::Match($text, '^\S+').Value
        if (@($policy.ExtraLeadingWords) -cnotcontains $leadingWord) {
            return (New-PolicyVerdict -Allowed $false -Rule 'ExtraVerbNotKnown' -Reason "The platform file of '$ruleName' lists this command, but an extra command must start with one of the read verbs the tool knows ($(@($policy.ExtraLeadingWords) -join ', '); lower case). A device whose read commands start with another word needs a release of the tool." -Command $text)
        }
        foreach ($pattern in @($policy.DeniedExtraArgumentPatterns)) {
            if ([regex]::IsMatch($text, [string]$pattern, $options)) {
                return (New-PolicyVerdict -Allowed $false -Rule 'DeniedExtraArgument' -Reason "The platform file of '$ruleName' lists this command, but an extra command may not name a file or another host (no '=', no word followed by a colon such as 'flash:' or 'tftp://', no file name)." -Command $text)
            }
        }
        $deniedWord = ''
        foreach ($part in [string[]]@($text.ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_.Length -gt 0 })) {
            if ($deniedWord.Length -gt 0) { break }
            foreach ($word in @($policy.DeniedExtraAnyWords)) {
                if (($part -ceq $word) -or (($part.Length -ge 4) -and $word.StartsWith($part, [System.StringComparison]::Ordinal)) -or (($word.Length -ge 5) -and $part.StartsWith($word, [System.StringComparison]::Ordinal))) { $deniedWord = $part; break }
            }
        }
        if ($deniedWord.Length -gt 0) {
            return (New-PolicyVerdict -Allowed $false -Rule 'DeniedExtraVerb' -Reason "The platform file of '$ruleName' lists this command, but its word '$deniedWord' is one the tool never sends in an extra command." -Command $text)
        }
        return (New-PolicyVerdict -Allowed $true -Rule 'Allow:Platform' -Reason "Exact command listed by the platform file of '$ruleName' (ExtraReadOnlyCommands)." -Command $text)
    }
    return (New-PolicyVerdict -Allowed $false -Rule 'NotInAllowlist' -Reason 'Not a literal show command and not an exact allowlisted session command (default deny).' -Command $text)
}

function Get-PolicySelfTestCorpus {
    [CmdletBinding()]
    param()
    $nbsp = [string][char]0x00A0
    return @{
        MustBlock = @(
            'configure terminal', 'conf t', 'config t', 'configure', 'write memory', 'wr mem', 'write',
            'copy running-config startup-config', 'copy run start', 'copy tftp: flash:', 'reload', 'reload in 5', 'reboot',
            'no shutdown', 'no ip http server', 'delete flash:x', 'erase startup-config', 'erase nvram:', 'format flash:',
            'shutdown', 'clear counters', 'clear ip route *', 'debug all', 'undebug all', 'set x y', 'install add file x',
            'request platform software x', 'tclsh', 'guestshell', 'run bash', 'bash', 'python', 'archive config', 'license install x',
            'show running-config | redirect flash:x', 'show running-config | redir flash:x', 'show running-config | tee bootflash:x',
            'show running-config | append flash:x', 'show running-config | r flash:x', 'show running-config | a flash:x',
            'show version; reload', "show version`nreload", "show version`rreload", "show version`treload", "show version`0",
            "show version$($nbsp)x", 'show running-config > flash:x', 'show ?', 'sh run', 'sho run', 'show', 'show ',
            'enable secret x', 'terminal length 24', 'terminal monitor', 'terminal  length 0', 'exit now', 'logout now',
            'show running-config | include (a|redirect flash:x)', 'show running-config | include (a|red flash:x)',
            'show running-config | include ((a', 'show running-config | include a)', 'show running-config | ',
            'show running-config | | include a', ' show version', 'show version ', '', $null,
            'ping 192.0.2.1', 'traceroute 192.0.2.1', 'ssh 192.0.2.1', 'telnet 192.0.2.1', 'end', 'interface Gi1/0/1', 'hostname X',
            'username x privilege 15 secret y', 'show version | vsh', 'show version | sed s/a/b/', 'show version | email x',
            'show version | format flash:x', 'show version | include x | redirect flash:x', 'show version | include x |redir flash:x',
            'show platform hardware qfp active statistics drop clear', 'show platform hardware qfp active statistics drop cle', 'show interfaces counters c',
            'show policy-firewall stats cl | include x',
            'exit | include x', 'terminal length 0 | include x', 'show version | include x | copy flash:x',
            'show version | include "x', 'show version | include [x', ('show version | include ' + ('A' * 600)),
            'show logging process btman to-file bootflash:btman_log.txt', 'show logging process btman to-f bootflash:x', 'show version to-', 'show tech-support to-file flash:x', 'show file tftp:10.0.0.1/x',
            'show running-config | include (a | sscp conn out.txt)', 'show running-config | include \" | sscp conn out.txt \"',
            'show running-config | include \( | sscp conn out.txt \)', 'show version | include x |"sscp c f"', 'show version | include x | perl',
            'show version & reload', 'show version `whoami`', 'show $(x)', 'show version < x', 'show running-config | include "a | in b"',
            'show running-config | include (a | e)',
            'show logging process btman to bootflash:x', 'show logging profile wireless to out.txt', 'show logging profile wireless t out.txt',
            'show running-config | include (a|redir'' flash:x)', 'show running-config | include (a|redir. flash:x)', 'show running-config | include (a|redir, flash:x)'
        )
        MustAllow = @(
            'show version', 'show running-config', 'show startup-config', 'show run', 'show ip arp', 'show mac address-table',
            'show mac-address-table', 'show interfaces status', 'show interface status', 'show ip interface brief',
            'show cdp neighbors detail', 'show lldp neighbors detail', 'show inventory', 'show clock', 'show logging | include copy',
            'show running-config | include shutdown', 'show running-config | include no shutdown', 'show running-config | include no\s+shutdown',
            'show running-config | section ^interface', 'show running-config | begin line vty', 'show running-config | exclude ^!',
            'show running-config | include (Gi1/0/1|Gi1/0/2)', 'show running-config | include (Gi1/0/1|Te1/0/1)',
            'show running-config | include "ip address"', 'show running-config | include [0-9]', 'show ip route | count',
            'show interface status | json', 'show interface status | xml', 'show version | no-more', 'show ip arp | include Vlan10 | count',
            'terminal length 0', 'exit', 'logout', 'SHOW VERSION', 'Show Running-Config | Include Shutdown',
            'show running-config | include (up|down)', 'show version | include to'
        )
    }
}

function Invoke-PolicySelfTest {
    # Returns an array of failure descriptions; empty = pass. Main refuses to run when this is non-empty.
    # It runs before any file is read, so the rules it tests with are written down here: the four kinds of platform the
    # tool comes with (a test compares them with the platform files), one platform that only gets the commands it lists,
    # and one whose file lists commands that must stay refused whatever a file says.
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $failures = [System.Collections.Generic.List[string]]::new()
    $corpus = Get-PolicySelfTestCorpus
    $rules = [ordered]@{
        'Cisco.IOS'      = New-GuardRule -Name 'Cisco.IOS' -PagingCommand 'terminal length 0' -SupportsEnable $true -AllowAnyShow $true
        'Cisco.IOSXE'    = New-GuardRule -Name 'Cisco.IOSXE' -PagingCommand 'terminal length 0' -SupportsEnable $true -AllowAnyShow $true
        'Cisco.NXOS'     = New-GuardRule -Name 'Cisco.NXOS' -PagingCommand 'terminal length 0' -AllowAnyShow $true
        'PaloAlto.PANOS' = New-GuardRule -Name 'PaloAlto.PANOS' -PagingCommand 'set cli pager off' -AllowAnyShow $true
    }
    foreach ($vendor in @($rules.Keys)) {
        foreach ($command in @($corpus.MustBlock)) {
            $verdict = Test-ReadOnlyCommand -Command $command -Rules $rules[$vendor] -AllowEnable $true
            if ($verdict.Allowed) { $failures.Add("[$vendor] must-block command was ALLOWED: '$command' (rule $($verdict.Rule))") }
        }
        foreach ($command in @($corpus.MustAllow)) {
            $verdict = Test-ReadOnlyCommand -Command $command -Rules $rules[$vendor] -AllowEnable $false
            if (-not $verdict.Allowed) { $failures.Add("[$vendor] must-allow command was BLOCKED: '$command' (rule $($verdict.Rule): $($verdict.Reason))") }
        }
        $extra = Test-ReadOnlyCommand -Command 'show version' -Rules $rules[$vendor] -ExtraBlockedPatterns @('version')
        if ($extra.Allowed) { $failures.Add("[$vendor] AdditionalBlockedCommandPatterns did not block 'show version'.") }
        $badExtra = Test-ReadOnlyCommand -Command 'show version' -Rules $rules[$vendor] -ExtraBlockedPatterns @('([')
        if ($badExtra.Allowed) { $failures.Add("[$vendor] an invalid additional pattern did not fail closed.") }
    }
    foreach ($vendor in @('Cisco.IOS', 'Cisco.IOSXE')) {
        if (-not (Test-ReadOnlyCommand -Command 'enable' -Rules $rules[$vendor] -AllowEnable $true).Allowed) { $failures.Add("[$vendor] 'enable' should be allowed when AllowEnable is true.") }
        if ((Test-ReadOnlyCommand -Command 'enable' -Rules $rules[$vendor] -AllowEnable $false).Allowed) { $failures.Add("[$vendor] 'enable' must be blocked when AllowEnable is false.") }
    }
    if ((Test-ReadOnlyCommand -Command 'enable' -Rules $rules['Cisco.NXOS'] -AllowEnable $true).Allowed) { $failures.Add("[Cisco.NXOS] 'enable' must always be blocked.") }
    if ((Test-ReadOnlyCommand -Command 'enable' -Rules $rules['PaloAlto.PANOS'] -AllowEnable $true).Allowed) { $failures.Add("[PaloAlto.PANOS] 'enable' must always be blocked.") }
    # PAN-OS: exactly one 'set' is allowed, on that platform alone; everything that changes or leaves the firewall is refused.
    $pagerOff = Test-ReadOnlyCommand -Command 'set cli pager off' -Rules $rules['PaloAlto.PANOS']
    if ((-not $pagerOff.Allowed) -or ($pagerOff.Rule -cne 'Allow:set cli pager off')) { $failures.Add("[PaloAlto.PANOS] 'set cli pager off' should be allowed by its own rule.") }
    foreach ($vendor in @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS')) {
        if ((Test-ReadOnlyCommand -Command 'set cli pager off' -Rules $rules[$vendor]).Allowed) { $failures.Add("[$vendor] 'set cli pager off' must be blocked.") }
    }
    foreach ($command in @('show config running', 'show system info', 'show arp all', 'exit')) {
        if (-not (Test-ReadOnlyCommand -Command $command -Rules $rules['PaloAlto.PANOS']).Allowed) { $failures.Add("[PaloAlto.PANOS] must-allow command was BLOCKED: '$command'") }
    }
    foreach ($command in @(
            'set cli pager on', 'Set cli pager off', 'SET CLI PAGER OFF', 'set  cli pager off', 'set cli pager off ', ' set cli pager off', 'set cli pager off | match x',
            'set cli config-output-format set', 'set cli scripting-mode on', 'set deviceconfig system hostname x', 'set password', 'configure', 'commit', 'commit force',
            'request restart system', 'request system private-data-reset', 'delete config saved x', 'load config from x', 'save config to x', 'revert config',
            'scp export configuration from running-config.xml to u@h:x', 'tftp export configuration from running-config.xml to h', 'debug software restart process management-server',
            'clear session all', 'test security-policy-match from a to b', 'ssh host h', 'ping host h', 'less mp-log x', 'tail follow yes mp-log x', 'grep pattern x', 'run x', 'edit x', 'rename x', 'move x', 'copy x', 'override x')) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules $rules['PaloAlto.PANOS'] -AllowEnable $true
        if ($verdict.Allowed) { $failures.Add("[PaloAlto.PANOS] must-block command was ALLOWED: '$command' (rule $($verdict.Rule))") }
    }

    # Without rules of a platform, nothing but the session commands and no show command passes.
    foreach ($none in @($null, [pscustomobject]@{ Name = 'x' })) {
        if ((Test-ReadOnlyCommand -Command 'show version' -Rules $none).Allowed) { $failures.Add("[no rules] 'show version' was ALLOWED without the rules of a platform.") }
        if ((Test-ReadOnlyCommand -Command 'set cli pager off' -Rules $none).Allowed) { $failures.Add("[no rules] 'set cli pager off' was ALLOWED without the rules of a platform.") }
        if ((Test-ReadOnlyCommand -Command 'enable' -Rules $none -AllowEnable $true).Allowed) { $failures.Add("[no rules] 'enable' was ALLOWED without the rules of a platform.") }
    }

    # A platform that only gets the commands its file lists: exact text, nothing near it.
    $listedOnly = New-GuardRule -Name 'SelfTest.Listed' -PagingCommand 'terminal length 0' -ListedCommands @('terminal length 0', 'show version', 'show running-config | include ^hostname', 'get system status', 'exit') -ExactCommands @('get system status')
    foreach ($command in @('terminal length 0', 'show version', 'show running-config | include ^hostname', 'get system status', 'exit')) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules $listedOnly
        if (-not $verdict.Allowed) { $failures.Add("[SelfTest.Listed] a listed command was BLOCKED: '$command' (rule $($verdict.Rule))") }
    }
    foreach ($command in @($corpus.MustBlock) + @(
            'show inventory', 'show version | include x', 'SHOW VERSION', 'show  version', 'show version detail', 'show running-config', 'show running-config | include ^hostnam',
            'Get system status', 'GET SYSTEM STATUS', 'get system status ', ' get system status', 'get  system status', 'get system status | include x', 'get system', 'get system status now',
            'get system performance status', 'enable', 'set cli pager off')) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules $listedOnly -AllowEnable $true
        if ($verdict.Allowed) { $failures.Add("[SelfTest.Listed] a command the file does not list was ALLOWED: '$command' (rule $($verdict.Rule))") }
    }
    $notListed = Test-ReadOnlyCommand -Command 'show inventory' -Rules $listedOnly
    if ($notListed.Rule -cne 'NotListedForPlatform') { $failures.Add("[SelfTest.Listed] 'show inventory' should be refused by the rule NotListedForPlatform, not by $($notListed.Rule).") }

    # A file that lists what must never be sent: every one stays refused, whatever the file says.
    $refused = @(
        'configure terminal', 'conf t', 'set deviceconfig system hostname x', 'set cli pager on', 'reload', 'delete flash:x', 'copy running-config tftp:', 'write memory',
        'request restart system', 'debug all', 'no shutdown', 'clear counters', 'erase startup-config', 'install add file x', 'show running-config | redirect flash:x',
        'show version | tee flash:x', 'show version; reload', 'show version > flash:x', 'show logging process btman to-file bootflash:x', 'show interfaces counters clear',
        'show running-config | include (a|redirect flash:x)', 'enable', 'en', 'commit', 'commit force', 'load config from x', 'save config to x', 'revert config', 'execute reboot', 'exec reboot',
        'restore config', 'reset all', 'restart system', 'upgrade system', 'import key', 'export configuration', 'scp x', 'tftp x', 'ssh 192.0.2.1', 'telnet 192.0.2.1', 'ping 192.0.2.1',
        'traceroute 192.0.2.1', 'test policy-match', 'edit x', 'rename x', 'move x', 'override x', 'unset x', 'undo x', 'factoryreset', 'exit', 'logout', 'quit', 'end', 'terminal monitor',
        'shell', 'sudo x', 'get system status | grep x', "get system status`nreload", 'get system status '
    )
    $lists = New-GuardRule -Name 'SelfTest.Refused' -PagingCommand 'set cli pager on' -AllowAnyShow $true -ListedCommands $refused -ExactCommands $refused
    foreach ($command in $refused) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules $lists -AllowEnable $false
        # 'exit' and 'logout' are session commands of the tool itself; a file gains nothing by listing them
        if ($verdict.Allowed -and ($verdict.Rule -cnotin @('Allow:exit', 'Allow:logout'))) { $failures.Add("[SelfTest.Refused] a command that must never be sent was ALLOWED because a file lists it: '$command' (rule $($verdict.Rule))") }
    }
    foreach ($command in @('exit', 'logout')) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules (New-GuardRule -Name 'SelfTest.Session' -ExactCommands @($command)) -AllowEnable $false
        if ($verdict.Rule -cne "Allow:$command") { $failures.Add("[SelfTest.Session] '$command' should be allowed by its session rule only, not by $($verdict.Rule).") }
    }
    if ((Test-ReadOnlyCommand -Command 'set cli pager off' -Rules $lists).Allowed) { $failures.Add("[SelfTest.Refused] 'set cli pager off' was ALLOWED on a platform whose paging command is another one.") }
    $ownExtra = Test-ReadOnlyCommand -Command 'get system status' -Rules (New-GuardRule -Name 'SelfTest.Extra' -ExactCommands @('get system status'))
    if ((-not $ownExtra.Allowed) -or ($ownExtra.Rule -cne 'Allow:Platform')) { $failures.Add("[SelfTest.Extra] an exact extra command should be allowed by the rule Allow:Platform, got $($ownExtra.Rule).") }
    # Extra commands in the words of other vendors: reading ones are allowed as exact text, and ones that change a device,
    # raise the privilege level or leave it are refused although the file lists them - also abbreviated, with a leading
    # slash, or joined with a hyphen.
    $readExtras = @('display version', 'display current-configuration', 'display saved-configuration', 'display ssh server status', 'display boot-loader', 'get system status', 'list ltm virtual')
    $badExtras = @('/system reboot', '/system/reset-configuration', 'unconfigure switch all', 'disable port 1', 'reboot-now', 'exe reboot', 'rese', 'sav', 'system-view', 'sys',
        'super', 'create vlan 5', 'diagnose sys kill 1', 'display reset-reason', 'do show version', 'wr', 'copy a b', 'request restart', 'x', 'run show version', 'get router info ; reload',
        '/user add name=x group=full', 'ip service enable telnet', 'interface disable ether1', 'file remove x.cfg', 'file copy /config/x.conf admin@192.0.2.9:/tmp/x', 'admin telnet 192.0.2.9',
        'modify auth user admin password x', 'boot-loader file flash:/a.ipe', 'ssh2 192.0.2.9', 'stelnet 192.0.2.9', 'fw unloadlocal', 'cpstop', 'redundancy force-switchover', '!sh', '.reboot',
        'print status', 'info', 'Display version', 'DISPLAY VERSION', 'get system.reboot', 'display x,kill 1', 'list sys db ; x', 'get execute reboot', 'display zeroise all',
        'display diagnostic-information', 'display diagnostic-information flash:/diag.txt', 'display diagnostic-information diag.zip', 'get support-bundle file x.tgz',
        'get config file=tftp://192.0.2.9/x', 'display x tftp 192.0.2.9', 'display current-configuration flash:/x.cfg', 'get config url=scp://a@192.0.2.9/x')
    $vendorRules = New-GuardRule -Name 'SelfTest.Extra' -ExactCommands @($readExtras + $badExtras)
    foreach ($command in $readExtras) {
        $verdict = Test-ReadOnlyCommand -Command $command -Rules $vendorRules
        if ((-not $verdict.Allowed) -or ($verdict.Rule -cne 'Allow:Platform')) { $failures.Add("[SelfTest.Extra] a reading extra command should be allowed by the rule Allow:Platform: '$command' (got $($verdict.Rule)).") }
    }
    foreach ($command in $badExtras) {
        if ((Test-ReadOnlyCommand -Command $command -Rules $vendorRules).Allowed) { $failures.Add("[SelfTest.Extra] an extra command that does not only read was ALLOWED because a file lists it: '$command'.") }
    }
    return $failures.ToArray()
}

#endregion 06 Read-only policy gate

#region 07 Target resolution, command plans and static pre-flight

function Test-NameMatch {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Name, [AllowNull()][string[]]$Pattern)
    if ($null -eq $Pattern) { return $false }
    foreach ($candidate in $Pattern) {
        if ([string]::IsNullOrEmpty($candidate)) { continue }
        if ($Name -like $candidate) { return $true }
    }
    return $false
}

function Select-InventoryDevice {
    # Enabled devices that pass -DeviceFilter AND -GroupFilter (each filter applies only when supplied).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Inventory,
        [AllowNull()][string[]]$DeviceFilter,
        [AllowNull()][string[]]$GroupFilter
    )
    $hasDeviceFilter = ($null -ne $DeviceFilter) -and ($DeviceFilter.Count -gt 0)
    $hasGroupFilter = ($null -ne $GroupFilter) -and ($GroupFilter.Count -gt 0)
    foreach ($device in $Inventory.Devices) {
        if (-not $device.Enabled) { continue }
        if ($hasDeviceFilter -and -not (Test-NameMatch -Name $device.Name -Pattern $DeviceFilter)) { continue }
        if ($hasGroupFilter) {
            $inGroup = $false
            foreach ($groupName in $device.Groups) {
                if (Test-NameMatch -Name $groupName -Pattern $GroupFilter) { $inGroup = $true; break }
            }
            if (-not $inGroup) { continue }
        }
        $device
    }
}

function Select-ActivityDevice {
    # Devices (already filtered) that an activity's Targets select. Devices ['*'] = all.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Activity, [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Device)
    foreach ($candidate in $Device) {
        $selected = Test-NameMatch -Name $candidate.Name -Pattern $Activity.TargetDevices
        if (-not $selected) {
            foreach ($groupName in $candidate.Groups) {
                if (Test-NameMatch -Name $groupName -Pattern $Activity.TargetGroups) { $selected = $true; break }
            }
        }
        if ($selected) { $candidate }
    }
}

function Get-SessionCommandPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Profile)
    $plan = [System.Collections.Generic.List[object]]::new()
    $plan.Add([pscustomobject]@{ Role = 'Paging'; Label = 'disable-paging'; Command = [string]$Profile.DisablePagingCommand })
    if ($Profile.EnableEffective) { $plan.Add([pscustomobject]@{ Role = 'Enable'; Label = 'enable'; Command = [string]$Profile.EnableCommand }) }
    $plan.Add([pscustomobject]@{ Role = 'Exit'; Label = 'exit'; Command = [string]$Profile.ExitCommand })
    return $plan.ToArray()
}

function Get-ActivityCommandPlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)]$Activity, [Parameter(Mandatory = $true)]$Profile)
    $plan = [System.Collections.Generic.List[object]]::new()
    $missing = [System.Collections.Generic.List[string]]::new()
    if ($Activity.Type -eq 'Device.Backup.RunningConfig') {
        $plan.Add([pscustomobject]@{ Role = 'RunningConfig'; Label = 'running-config'; Command = [string]$Profile.RunningConfigCommand })
        if ($Activity.IncludeStartupConfig -and (-not [string]::IsNullOrWhiteSpace([string]$Profile.StartupConfigCommand))) {
            $plan.Add([pscustomobject]@{ Role = 'StartupConfig'; Label = 'startup-config'; Command = [string]$Profile.StartupConfigCommand })
        }
    }
    elseif ($Activity.Type -eq 'Device.CLI.ReadOnlyCommands') {
        # Which list this device gets: the job's own list for its platform (CommandsByVendor), else the command set of that
        # name in the platform file (CommandSet), else the job's general list (Commands).
        $commands = $Activity.Commands
        $setName = ''
        if ($null -ne $Activity.PSObject.Properties['CommandSet']) { $setName = [string]$Activity.CommandSet }
        if (($setName.Length -gt 0) -and ($null -ne $Profile.PSObject.Properties['CommandSets'])) {
            foreach ($knownSet in @($Profile.CommandSets.Keys)) { if ([string]$knownSet -ieq $setName) { $commands = $Profile.CommandSets[$knownSet] } }
        }
        if ($Activity.CommandsByVendor.ContainsKey($Profile.Vendor)) { $commands = $Activity.CommandsByVendor[$Profile.Vendor] }
        $index = 0
        foreach ($command in $commands) {
            $index++
            $plan.Add([pscustomobject]@{ Role = 'Cli'; Label = ('cmd{0:D2}' -f $index); Command = [string]$command })
        }
    }
    elseif ($Activity.Type -eq 'Device.Report') {
        foreach ($item in $Activity.Items) {
            if (-not $Profile.ReportCommands.ContainsKey($item)) { $missing.Add($item); continue }
            $subIndex = 0
            foreach ($command in $Profile.ReportCommands[$item]) {
                $subIndex++
                $plan.Add([pscustomobject]@{ Role = "Report:$item"; Label = ('{0}{1:D2}' -f $item, $subIndex); Command = [string]$command })
            }
        }
    }
    return [pscustomobject]@{ Commands = $plan.ToArray(); MissingReportItems = $missing.ToArray() }
}

function Get-PreflightRow {
    # Static validation of EVERYTHING that could ever be sent to a device for these activities. No network, no secrets.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Device,
        [Parameter(Mandatory = $true)]$Profile,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Activity
    )
    $rows = [System.Collections.Generic.List[object]]::new()
    $add = {
        param($Scope, $Item)
        $verdict = Test-ReadOnlyCommand -Command $Item.Command -Rules $Profile.GuardRules -AllowEnable $Profile.AllowEnable -ExtraBlockedPatterns $Profile.ExtraBlockedPatterns
        # A job command is a literal show command, or exactly one of the extra commands of the platform file (rule Allow:Platform).
        if ($verdict.Allowed -and ($Item.Role -eq 'Cli') -and ([string]$verdict.Rule -cne 'Allow:Platform') -and (-not [regex]::IsMatch([string]$Item.Command, '^show\s', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase))) {
            $verdict = New-PolicyVerdict -Allowed $false -Rule 'CliShowOnly' -Reason 'Device.CLI.ReadOnlyCommands accepts literal show commands only (exit/logout/terminal are session-control commands issued by the tool itself).' -Command ([string]$Item.Command)
        }
        $rows.Add([pscustomobject]@{
                Device  = $Device.Name
                Vendor  = $Device.VendorProfile
                Scope   = $Scope
                Role    = $Item.Role
                Command = [string]$Item.Command
                Allowed = [bool]$verdict.Allowed
                Rule    = $verdict.Rule
                Reason  = $verdict.Reason
            })
    }
    foreach ($item in @(Get-SessionCommandPlan -Profile $Profile)) { & $add '(session)' $item }
    foreach ($entry in $Activity) {
        $plan = Get-ActivityCommandPlan -Activity $entry -Profile $Profile
        foreach ($item in @($plan.Commands)) { & $add $entry.Name $item }
    }
    return $rows.ToArray()
}

#endregion 07 Target resolution, command plans and static pre-flight

#region 08 Secrets (Microsoft.PowerShell.SecretManagement; plaintext is never logged or printed)

function Unlock-RunVault {
    # Unattended runs (-VaultPasswordFile): unlocks the SecretStore vault with the vault password that
    # Save-PSCatToolsVaultPassword.ps1 saved (a SecureString written with Export-Clixml; on Windows only the account that wrote
    # the file can read it, on the PC it was written on). Nothing is changed on disk: the vault is unlocked for this session only.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$VaultName,
        [Parameter(Mandatory = $true)][string]$PasswordFile
    )
    if (Test-PSCatToolsUnsetVariable -Value (Expand-PSCatToolsPath -Value $PasswordFile)) { throw "-VaultPasswordFile '$PasswordFile' names an environment variable that is not set for this account." }
    $fullPath = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath((Expand-PSCatToolsPath -Value $PasswordFile)))
    if (-not [System.IO.File]::Exists($fullPath)) { throw "-VaultPasswordFile: file not found: $fullPath. Create it with Save-PSCatToolsVaultPassword.ps1, signed in as the account that runs this." }
    $vault = Get-SecretVault -Name $VaultName -ErrorAction Stop
    if ([string]$vault.ModuleName -ne 'Microsoft.PowerShell.SecretStore') { throw "-VaultPasswordFile works with a Microsoft.PowerShell.SecretStore vault only; the vault '$VaultName' uses '$([string]$vault.ModuleName)'." }
    $password = $null
    try { $password = Import-Clixml -LiteralPath $fullPath -ErrorAction Stop }
    catch { throw "-VaultPasswordFile could not be read ($fullPath). Only the Windows account that created the file can read it, on the PC it was created on: $($_.Exception.Message)" }
    if ($password -isnot [System.Security.SecureString]) { throw "-VaultPasswordFile '$fullPath' does not hold what Save-PSCatToolsVaultPassword.ps1 writes. Create the file again with that script." }
    Import-Module -Name 'Microsoft.PowerShell.SecretStore' -ErrorAction Stop
    try { Unlock-SecretStore -Password $password -ErrorAction Stop }
    catch { throw "The vault '$VaultName' could not be unlocked with the file given as -VaultPasswordFile. If the vault now has another password, save it again with Save-PSCatToolsVaultPassword.ps1: $($_.Exception.Message)" }
    Write-ParentLog -Level 'INFO' -EventName 'VaultUnlocked' -Message "The vault '$VaultName' was unlocked for this run with the file given as -VaultPasswordFile."
}

function Initialize-SecretAccess {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$VaultName)
    if (-not (Get-Module -ListAvailable -Name 'Microsoft.PowerShell.SecretManagement')) {
        throw 'Module Microsoft.PowerShell.SecretManagement is not installed (see the setup guide).'
    }
    Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -ErrorAction Stop
    $vault = Get-SecretVault -Name $VaultName -ErrorAction Stop
    if ($null -eq $vault) { throw "SecretManagement vault '$VaultName' is not registered for this user." }
}

function Resolve-RunSecret {
    # Resolves every secret ONCE in the parent. Workers receive the resulting objects through $using: and never touch the vault.
    # Failures are recorded per secret name, in separate maps for credentials and enable secrets (the same vault name may be used
    # as a credential for one device and as an enable secret for another), so one bad secret fails only the devices that need it.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$VaultName,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Work
    )
    $credentials = @{}
    $enables = @{}
    $credentialFailures = @{}
    $enableFailures = @{}
    $credentialNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $enableNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Work) {
        [void]$credentialNames.Add([string]$item.Device.CredentialSecretName)
        if ($item.Profile.EnableEffective) { [void]$enableNames.Add([string]$item.Device.EnableSecretName) }
    }
    foreach ($name in $credentialNames) {
        try {
            $secret = Get-Secret -Name $name -Vault $VaultName -ErrorAction Stop
            if ($secret -isnot [System.Management.Automation.PSCredential]) {
                throw "The vault entry '$name' must be a PSCredential (Set-Secret -Name '$name' -Vault '$VaultName' -Secret (Get-Credential))."
            }
            $credentials[$name] = $secret
        }
        catch { $credentialFailures[$name] = $_.Exception.Message }
    }
    foreach ($name in $enableNames) {
        try {
            $secret = Get-Secret -Name $name -Vault $VaultName -ErrorAction Stop
            if ($secret -is [System.Security.SecureString]) { $enables[$name] = $secret }
            elseif ($secret -is [System.Management.Automation.PSCredential]) { $enables[$name] = $secret.Password }
            else { throw "The vault entry '$name' must be a SecureString or PSCredential." }
        }
        catch { $enableFailures[$name] = $_.Exception.Message }
    }
    return [pscustomobject]@{ Credentials = $credentials; Enables = $enables; CredentialFailures = $credentialFailures; EnableFailures = $enableFailures }
}

#endregion 08 Secrets

#region 09 SSH transport (Posh-SSH 4.0+ interactive ShellStream only; every function here is marshalled to workers as text)

function Test-ShellPager {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$LastLine)
    return [regex]::IsMatch($LastLine, '(?i)--\s*more\s*--|<---\s*more\s*--->|^lines \d+-\d+\s*$')
}

function Assert-ShellLineSafe {
    # Tripwire + pager check on ONE line of device output. The echoed command (the sent text at the end of the line) is stripped first,
    # so 'show logging | include (config)#' does not trip, while 'sw(config)#show version' still does.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line,
        [AllowEmptyString()][string]$SentCommand = '',
        [AllowEmptyString()][string]$ActivityName = ''
    )
    $check = $Line.TrimEnd()
    $echoed = $SentCommand.Trim()
    if (($echoed.Length -gt 0) -and $check.EndsWith($echoed, [System.StringComparison]::Ordinal)) {
        $check = $check.Substring(0, $check.Length - $echoed.Length)
    }
    if ($Ctx.TripwireRegex.IsMatch($check)) {
        Add-LogEntry -Buffer $Ctx.Log -Level 'ERROR' -EventName 'ConfigModeTripwire' -Message 'Configuration-mode prompt detected; aborting the session without sending anything further.' -DeviceName $Ctx.Device.Name -ActivityName $ActivityName -Data @{ prompt = $check.Trim() }
        throw (New-PolicyException -Kind 'ConfigModeTripwire' -Message "Configuration-mode prompt detected ('$($check.Trim())'); session aborted." -Rule 'ConfigModeTripwire')
    }
    if (Test-ShellPager -LastLine $check) {
        $pagerException = [System.InvalidOperationException]::new('Pager prompt (--More--) detected; paging is not disabled. No keystrokes were sent.')
        $pagerException.Data['Kind'] = 'Pager'
        throw $pagerException
    }
}

function Send-ShellLine {
    # THE ONLY COMMAND WRITE SITE in this script. Nothing reaches the device unless Test-ReadOnlyCommand allowed it.
    # Before every write: the device deadline is checked and anything that arrived after the last read is inspected (tripwire/pager).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Command,
        [AllowEmptyString()][string]$ActivityName = ''
    )
    $verdict = Test-ReadOnlyCommand -Command $Command -Rules $Ctx.Profile.GuardRules -AllowEnable $Ctx.Profile.AllowEnable -ExtraBlockedPatterns $Ctx.Profile.ExtraBlockedPatterns
    $Ctx.LastRule = [string]$verdict.Rule
    if (-not $verdict.Allowed) {
        Add-LogEntry -Buffer $Ctx.Log -Level 'ERROR' -EventName 'PolicyBlock' -Message "Blocked before transmit ($($verdict.Rule)): $($verdict.Reason)" -DeviceName $Ctx.Device.Name -ActivityName $ActivityName -Data @{ command = $Command; rule = $verdict.Rule }
        throw (New-PolicyException -Kind 'PolicyBlock' -Message "BlockedByReadOnlyPolicy [$($verdict.Rule)]: $($verdict.Reason)" -Command $Command -Rule $verdict.Rule)
    }
    if ($null -eq $Ctx.Stream) { throw 'No open shell stream.' }
    if ($Ctx.Watch.Elapsed.TotalSeconds -gt $Ctx.DeviceTimeoutSeconds) {
        throw [System.TimeoutException]::new("Device deadline of $($Ctx.DeviceTimeoutSeconds) s exceeded; the next command was not sent.")
    }
    if ($Ctx.Stream.DataAvailable) {
        $pending = ConvertTo-CleanText -Text ([string]$Ctx.Stream.Read())
        $pendingLines = @($pending.Split("`n") | Where-Object { $_.Trim().Length -gt 0 })
        if ($pendingLines.Count -gt 0) {
            Add-LogEntry -Buffer $Ctx.Log -Level 'DEBUG' -EventName 'PendingDataDiscarded' -Message "Unsolicited device output ($($pending.Length) characters, $($pendingLines.Count) line(s)) arrived before the next command and was inspected, then discarded." -DeviceName $Ctx.Device.Name -ActivityName $ActivityName
            foreach ($pendingLine in $pendingLines) { Assert-ShellLineSafe -Ctx $Ctx -Line ([string]$pendingLine) -ActivityName $ActivityName }
        }
    }
    Add-LogEntry -Buffer $Ctx.Log -Level 'DEBUG' -EventName 'CommandSend' -Message $Command -DeviceName $Ctx.Device.Name -ActivityName $ActivityName
    $Ctx.Stream.WriteLine($Command)
    $Ctx.Stream.Flush()
}

function Send-EnableSecret {
    # THE SECOND AND LAST WRITE SITE. Only usable right after the gate-approved 'enable' command produced a Password: prompt
    # (Ctx.EnableArmed). The secret value is never logged.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Secret
    )
    if (-not $Ctx.EnableArmed) { throw 'Enable secret requested while no enable Password: prompt is pending.' }
    $Ctx.EnableArmed = $false
    $plain = [System.Net.NetworkCredential]::new([string]::Empty, $Secret).Password
    try {
        # This line does not pass the gate, so it may hold nothing that could start a second line or a control sequence.
        # The message never repeats the value.
        if ([regex]::IsMatch($plain, '[^\x20-\x7E]')) {
            throw 'The stored enable secret holds a line break, a control character or a character outside plain ASCII. It was not sent. Store it again in the vault as one line of plain text.'
        }
        $Ctx.Stream.WriteLine($plain)
        $Ctx.Stream.Flush()
    }
    finally { $plain = $null }
    Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'EnableSecretSent' -Message 'Enable secret transmitted (value not logged).' -DeviceName $Ctx.Device.Name
}

function Read-ShellUntil {
    # Prompt-driven read loop. Returns the cleaned text once EndPattern matches the tail AND the stream has been quiet for the settle time.
    # Aborts with a classified exception on: config-mode prompt (tripwire), pager, per-read timeout, device deadline.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][regex]$EndPattern,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [AllowEmptyString()][string]$ActivityName = '',
        [AllowEmptyString()][string]$SentCommand = ''
    )
    $raw = [System.Text.StringBuilder]::new()
    $readWatch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if ($Ctx.Watch.Elapsed.TotalSeconds -gt $Ctx.DeviceTimeoutSeconds) {
            throw [System.TimeoutException]::new("Device deadline of $($Ctx.DeviceTimeoutSeconds) s exceeded.")
        }
        if ($readWatch.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
            throw [System.TimeoutException]::new("Timed out after $TimeoutSeconds s waiting for the device prompt ($($raw.Length) characters received).")
        }
        $chunk = $null
        if ($Ctx.Stream.DataAvailable) { $chunk = $Ctx.Stream.Read() }
        if ([string]::IsNullOrEmpty($chunk)) {
            # Nothing is buffered. If the device closed the connection, waiting out the whole timeout is pointless: fail now as a
            # network problem (one more look at the buffer first, in case the last bytes arrived with the disconnect).
            if (($null -ne $Ctx.Session) -and (-not [bool]$Ctx.Session.Connected)) {
                Start-Sleep -Milliseconds 100
                if ($Ctx.Stream.DataAvailable) { continue }
                $lost = [System.IO.IOException]::new("The SSH connection was closed by the device while waiting for its prompt ($($raw.Length) characters received).")
                $lost.Data['Kind'] = 'Network'
                throw $lost
            }
            Start-Sleep -Milliseconds 50
            continue
        }
        [void]$raw.Append($chunk)
        $tailStart = [Math]::Max(0, $raw.Length - 4096)
        $tail = ConvertTo-CleanText -Text $raw.ToString($tailStart, $raw.Length - $tailStart)
        # The line the device is waiting at: the text after the last line feed. When only empty lines follow a line that is a
        # prompt as a whole ('SW1(config)#', then a line feed), that prompt is still where the device waits, so it is the
        # line that is checked. Any other earlier line is ordinary output and is left alone: a banner line that merely
        # ends in '(config)#' or holds '--More--' must not end the session because a chunk happened to end after it.
        $lastLine = $tail.Substring($tail.LastIndexOf("`n") + 1)
        if ($lastLine.Trim().Length -eq 0) {
            $tailLines = $tail.Split("`n")
            for ($lineIndex = $tailLines.Length - 1; $lineIndex -ge 0; $lineIndex--) {
                if ($tailLines[$lineIndex].Trim().Length -eq 0) { continue }
                if ([regex]::IsMatch($tailLines[$lineIndex], '^\s*[\w.\-\\@]+(?:\([^\)\r\n]*\))?[>#]\s*\z')) { $lastLine = $tailLines[$lineIndex] }
                # the same for a prompt of another shape, as the platform file describes it (a normal or a configuration-mode prompt)
                elseif (($null -ne $Ctx.PSObject.Properties['PromptLineRegex']) -and ($null -ne $Ctx.PromptLineRegex) -and $Ctx.PromptLineRegex.IsMatch($tailLines[$lineIndex])) { $lastLine = $tailLines[$lineIndex] }
                break
            }
        }
        Assert-ShellLineSafe -Ctx $Ctx -Line $lastLine -SentCommand $SentCommand -ActivityName $ActivityName
        if ($EndPattern.IsMatch($tail)) {
            Start-Sleep -Milliseconds 200
            if (-not $Ctx.Stream.DataAvailable) { return (ConvertTo-CleanText -Text $raw.ToString()) }
        }
    }
}

function Get-PromptHostname {
    # The host name in the last line of a text, when that line is a prompt of the platform (PromptRegex: the prompt pattern of
    # the platform file, with its (?<host>...) group). Text is the prompt as the device printed it, without spaces around it.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$CleanText, [Parameter(Mandatory = $true)][regex]$PromptRegex)
    $lines = @($CleanText.Split("`n") | Where-Object { $_.Trim().Length -gt 0 })
    if ($lines.Count -eq 0) { return $null }
    $last = $lines[$lines.Count - 1].Trim()
    $match = $PromptRegex.Match($last)
    if ((-not $match.Success) -or (-not $match.Groups['host'].Success) -or ($match.Groups['host'].Length -eq 0)) { return $null }
    return [pscustomobject]@{ Hostname = $match.Groups['host'].Value; Level = $last.Substring($last.Length - 1); Text = $last }
}

function Skip-CommandEcho {
    # Pure. Takes away what a device prints in front of the answer to a command. At most MaxLines lines are removed, all of
    # them from the top, and removal stops at the first line of real output.
    #   1. The echo of the command: the first of the first three lines that ends with the command, and what stands in front
    #      of it (as before 1.0.1).
    #   2. What a device leaves behind that redraws its command line while the command arrives (seen on PAN-OS): every
    #      further line that is empty, holds only the prompt, or holds the command again with nothing or only the prompt in
    #      front of it.
    # The command is never looked for further down. Real output can hold the same text: NX-OS prints
    # '!Command: show running-config' as a line of the configuration, and that line is kept.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Line,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Command,
        [Parameter(Mandatory = $true)][regex]$PromptRegex,
        [ValidateRange(1, 100)][int]$MaxLines = 10
    )
    $lines = [System.Collections.Generic.List[string]]::new([string[]]$Line)
    $removed = 0
    $echoLimit = [Math]::Min(3, $lines.Count)
    if ($Command.Length -gt 0) {
        for ($i = 0; $i -lt $echoLimit; $i++) {
            if ($lines[$i].TrimEnd().EndsWith($Command, [System.StringComparison]::Ordinal)) { $lines.RemoveRange(0, $i + 1); $removed = $i + 1; break }
        }
    }
    while (($removed -lt $MaxLines) -and ($lines.Count -gt 0)) {
        $candidate = $lines[0].TrimEnd()
        $leftover = $false
        if ($candidate.Trim().Length -eq 0) { $leftover = $true }
        elseif ($PromptRegex.IsMatch($candidate)) { $leftover = $true }
        elseif (($Command.Length -gt 0) -and $candidate.EndsWith($Command, [System.StringComparison]::Ordinal)) {
            $before = $candidate.Substring(0, $candidate.Length - $Command.Length)
            if (($before.Trim().Length -eq 0) -or $PromptRegex.IsMatch($before)) { $leftover = $true }
        }
        if (-not $leftover) { break }
        $lines.RemoveAt(0)
        $removed++
    }
    return [pscustomobject]@{ Lines = [string[]]$lines.ToArray(); Removed = $removed }
}

function Add-CommandTimeEntry {
    # How long the device took for one command that was sent. Every one is logged (CommandTime), also one that did not
    # finish (a time limit, a lost connection, a prompt the tool stops at). One that took longer than
    # Throttle.SlowCommandSeconds gets a warning as well (SlowCommand; 0 switches the warning off): a command that reaches
    # its time limit ends the session, so the warning comes before a job starts to fail.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Command,
        [Parameter(Mandatory = $true)][double]$Seconds,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [Parameter(Mandatory = $true)][bool]$Finished,
        [AllowEmptyString()][string]$ActivityName = ''
    )
    $secondsText = $Seconds.ToString('0.##', [System.Globalization.CultureInfo]::InvariantCulture)
    $timeText = if ($Finished) { "'$Command' took $secondsText s." } else { "'$Command' did not finish: it was stopped after $secondsText s." }
    Add-LogEntry -Buffer $Ctx.Log -Level 'DEBUG' -EventName 'CommandTime' -Message $timeText -DeviceName $Ctx.Device.Name -ActivityName $ActivityName -Data @{ command = $Command; seconds = $Seconds; finished = $Finished }
    $slowLimit = 0
    if ($null -ne $Ctx.PSObject.Properties['SlowCommandSeconds']) { $slowLimit = [int]$Ctx.SlowCommandSeconds }
    if (($slowLimit -gt 0) -and ($Seconds -gt $slowLimit)) {
        $slowText = if ($Finished) { "'$Command' took $secondsText s" } else { "'$Command' was stopped after $secondsText s without a complete answer" }
        Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'SlowCommand' -Message "$slowText, longer than Throttle.SlowCommandSeconds ($slowLimit s). Its time limit is $TimeoutSeconds s; a command that reaches the limit ends the session, and the jobs of this device that come after it are skipped. If the command is not needed, take it out of the job in activities.json." -DeviceName $Ctx.Device.Name -ActivityName $ActivityName -Data @{ command = $Command; seconds = $Seconds; limit = $slowLimit; finished = $Finished }
    }
}

function Invoke-DeviceCommand {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Command,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [AllowEmptyString()][string]$ActivityName = ''
    )
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Send-ShellLine -Ctx $Ctx -Command $Command -ActivityName $ActivityName
    # From here on the command is with the device: its time is logged whether or not a complete answer comes back.
    $answered = $false
    try {
        $clean = Read-ShellUntil -Ctx $Ctx -EndPattern $Ctx.PromptRegex -TimeoutSeconds $TimeoutSeconds -ActivityName $ActivityName -SentCommand $Command
        $answered = $true
    }
    finally {
        if (-not $answered) { Add-CommandTimeEntry -Ctx $Ctx -Command $Command -Seconds ([Math]::Round($watch.Elapsed.TotalSeconds, 2)) -TimeoutSeconds $TimeoutSeconds -Finished $false -ActivityName $ActivityName }
    }
    # The echo and what a redrawn command line left behind go first, so that the error check below looks at the first
    # lines of the real answer and a rejection cannot hide behind them.
    $withoutEcho = Skip-CommandEcho -Line ([string[]]$clean.Split("`n")) -Command $Command -PromptRegex $Ctx.PromptRegex
    $lines = [System.Collections.Generic.List[string]]::new([string[]]$withoutEcho.Lines)
    while (($lines.Count -gt 0) -and ($lines[$lines.Count - 1].Trim().Length -eq 0)) { $lines.RemoveAt($lines.Count - 1) }
    if (($lines.Count -gt 0) -and $Ctx.PromptRegex.IsMatch($lines[$lines.Count - 1])) { $lines.RemoveAt($lines.Count - 1) }
    $body = [string]::Join("`n", $lines)
    $errorLine = $null
    $head = @($lines | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 5)
    foreach ($pattern in @($Ctx.Profile.CommandErrorPatterns)) {
        foreach ($line in $head) {
            try {
                if ([regex]::IsMatch($line, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromSeconds(2))) { $errorLine = $line.Trim(); break }
            }
            catch [System.Text.RegularExpressions.RegexMatchTimeoutException] { $errorLine = "the error pattern '$pattern' took longer than 2 seconds on this output, so the command counts as failed"; break }
        }
        if ($null -ne $errorLine) { break }
    }
    $seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 2)
    Add-CommandTimeEntry -Ctx $Ctx -Command $Command -Seconds $seconds -TimeoutSeconds $TimeoutSeconds -Finished $true -ActivityName $ActivityName
    return [pscustomobject]@{
        Command         = $Command
        Output          = $body
        Succeeded       = ($null -eq $errorLine)
        ErrorLine       = $errorLine
        DurationSeconds = $seconds
    }
}

function Open-DeviceSession {
    # Connect, learn the prompt, optionally elevate (only where the platform file and the settings allow it, gated), disable paging. Leaves Ctx.Stream/Ctx.Session set.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][System.Management.Automation.PSCredential]$Credential,
        [AllowNull()][System.Security.SecureString]$EnableSecret,
        [Parameter(Mandatory = $true)][bool]$TrustNewHostKeys,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $throttle = $Settings['Throttle']
    $ssh = $Settings['Ssh']
    $sessionParams = @{
        ComputerName      = $Ctx.Device.Address
        Port              = [int]$Ctx.Device.Port
        Credential        = $Credential
        ConnectionTimeout = [int]$throttle['ConnectTimeoutSeconds']
        ErrorAction       = 'Stop'
    }
    if ([int]$ssh['KeepAliveSeconds'] -gt 0) { $sessionParams['KeepAliveInterval'] = [int]$ssh['KeepAliveSeconds'] }
    if ($TrustNewHostKeys) { $sessionParams['AcceptKey'] = $true } else { $sessionParams['ErrorOnUntrusted'] = $true }

    $Ctx.Session = New-SSHSession @sessionParams
    if ($null -eq $Ctx.Session) { throw 'New-SSHSession returned no session.' }
    # The saved login was accepted by this switch: the lockout guard (Security.AuthFailureLimit) cannot trip for it in this run.
    $authState = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.AuthState')
    if ($null -ne $authState) { [void]$authState.TryAdd('ok:' + [string]$Ctx.Device.CredentialSecretName, [string]$Ctx.Device.Name) }
    Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'SshConnected' -Message "SSH session established to $($Ctx.Device.Address):$($Ctx.Device.Port)." -DeviceName $Ctx.Device.Name
    $Ctx.Stream = New-SSHShellStream -SSHSession $Ctx.Session -Columns ([int]$ssh['Columns']) -Rows ([int]$ssh['Rows']) -BufferSize ([int]$ssh['ShellBufferSize']) -ErrorAction Stop
    if ($null -eq $Ctx.Stream) { throw 'New-SSHShellStream returned no stream.' }

    # The prompt comes from the platform file: first any prompt of the platform, then, once the host name is known, exactly
    # the prompt of this host (the name as fixed text in the place of the (?<host>...) group). A pattern that cannot finish
    # within 2 seconds ends the session instead of holding it.
    $patternLimit = [timespan]::FromSeconds(2)
    $noOption = [System.Text.RegularExpressions.RegexOptions]::None
    $genericPrompt = [regex]::new([string]$Ctx.Profile.PromptAnyPattern, $noOption, $patternLimit)
    $loginTimeout = [int]$throttle['LoginTimeoutSeconds']
    $banner = Read-ShellUntil -Ctx $Ctx -EndPattern $genericPrompt -TimeoutSeconds $loginTimeout -ActivityName '(login)'
    $promptInfo = Get-PromptHostname -CleanText $banner -PromptRegex $genericPrompt
    $hostPromptBody = ''
    if ($null -eq $promptInfo) {
        $Ctx.PromptRegex = $genericPrompt
        Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'PromptNotLearned' -Message 'Could not learn the device hostname prompt; using the generic prompt pattern.' -DeviceName $Ctx.Device.Name
        Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'FolderNameFallback' -Message "Hostname unknown; backup and output folders use the inventory name '$($Ctx.Device.Name)'." -DeviceName $Ctx.Device.Name
    }
    else {
        $hostPromptBody = '^(?:' + [string]$Ctx.Profile.PromptPrefix + '(?:' + [regex]::Escape($promptInfo.Hostname) + ')' + [string]$Ctx.Profile.PromptSuffix + ')\s*\z'
        $Ctx.PromptRegex = [regex]::new('(?m)' + $hostPromptBody, $noOption, $patternLimit)
        Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'PromptLearned' -Message "Prompt learned for host '$($promptInfo.Hostname)' (level '$($promptInfo.Level)')." -DeviceName $Ctx.Device.Name
        # The hostname comes from the device, so it is untrusted: it names a folder only if it passes the same plain-name rule as Join-SafePath
        # (inlined here because this function runs in worker runspaces and must not depend on script-scope helpers).
        $hostFolder = [string]$promptInfo.Hostname
        $hostFolderOk = ($hostFolder.Length -le 64) -and [regex]::IsMatch($hostFolder, '^[A-Za-z0-9_][A-Za-z0-9._-]*\z') -and (-not $hostFolder.EndsWith('.')) -and (-not [regex]::IsMatch($hostFolder, '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) -and ($hostFolder -ne 'Reports')   # 'Reports' is the HTML report folder under OutputRoot (-ne is case-insensitive)
        if ($hostFolderOk) {
            $Ctx.FolderName = $hostFolder
            Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'FolderNameSet' -Message "Backup and output folders are named after the device hostname: '$hostFolder'." -DeviceName $Ctx.Device.Name
        }
        else {
            Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'FolderNameFallback' -Message "Prompt hostname '$hostFolder' cannot be used as a folder name; using the inventory name '$($Ctx.Device.Name)'." -DeviceName $Ctx.Device.Name
        }
    }

    # Folder ownership: the in-run claim (two switches of one run reporting the same hostname), ownership across runs (owner.json
    # in the backup folder) and hostname-change detection are decided together, under one gate, in Confirm-FolderOwner.
    # It refuses before any command is sent.
    Confirm-FolderOwner -Ctx $Ctx -Settings $Settings

    # A prompt that ends as the platform file says a login without full rights ends (UserExecPromptEnd; '>' on the Cisco
    # platforms) can be raised with 'enable' where the platform and the settings allow it. A platform that names no such
    # end (PAN-OS: '>' is the normal operational prompt) has nothing to raise and nothing to warn about.
    $userExecEnd = [string]$Ctx.Profile.UserExecPromptEnd
    if (($null -ne $promptInfo) -and ($userExecEnd.Length -gt 0) -and ([string]$promptInfo.Text).EndsWith($userExecEnd, [System.StringComparison]::Ordinal)) {
        if ($Ctx.Profile.EnableEffective -and ($null -ne $EnableSecret)) {
            $enableCommand = [string]$Ctx.Profile.EnableCommand
            $passwordOrPrompt = [regex]::new('(?im)(?:password:\s*\z|' + $hostPromptBody + ')', $noOption, $patternLimit)
            # The configured enable command is validated BEFORE anything is typed: it must be exactly the gate's 'Allow:enable' rule.
            $enableVerdict = Test-ReadOnlyCommand -Command $enableCommand -Rules $Ctx.Profile.GuardRules -AllowEnable $Ctx.Profile.AllowEnable -ExtraBlockedPatterns $Ctx.Profile.ExtraBlockedPatterns
            if ((-not $enableVerdict.Allowed) -or ($enableVerdict.Rule -cne 'Allow:enable')) {
                throw (New-PolicyException -Kind 'PolicyBlock' -Message "BlockedByReadOnlyPolicy [EnableCommand]: the configured enable command '$enableCommand' is not the literal 'enable'; nothing was sent." -Command $enableCommand -Rule 'EnableCommand')
            }
            Send-ShellLine -Ctx $Ctx -Command $enableCommand -ActivityName '(login)'
            if ($Ctx.LastRule -cne 'Allow:enable') {
                throw (New-PolicyException -Kind 'PolicyBlock' -Message "BlockedByReadOnlyPolicy [EnableCommand]: the configured enable command '$enableCommand' is not the literal 'enable'; the enable secret was not sent." -Command $enableCommand -Rule 'EnableCommand')
            }
            $firstReply = Read-ShellUntil -Ctx $Ctx -EndPattern $passwordOrPrompt -TimeoutSeconds $loginTimeout -ActivityName '(login)' -SentCommand $enableCommand
            if ([regex]::IsMatch($firstReply, '(?i)password:\s*\z')) {
                $Ctx.EnableArmed = $true
                Send-EnableSecret -Ctx $Ctx -Secret $EnableSecret
                $afterEnable = Read-ShellUntil -Ctx $Ctx -EndPattern $passwordOrPrompt -TimeoutSeconds $loginTimeout -ActivityName '(login)'
                if ([regex]::IsMatch($afterEnable, '(?i)password:\s*\z')) {
                    throw [System.InvalidOperationException]::new('Enable authentication failed: the device re-prompted for enable authentication (credential rejected). No further attempts were made. Permission denied.')
                }
                $levelAfter = Get-PromptHostname -CleanText $afterEnable -PromptRegex $genericPrompt
                if (($null -eq $levelAfter) -or ([string]$levelAfter.Text).EndsWith($userExecEnd, [System.StringComparison]::Ordinal)) {
                    throw [System.InvalidOperationException]::new('Enable authentication failed (prompt is still user EXEC). Permission denied.')
                }
                Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'PrivilegedExec' -Message 'Entered privileged EXEC.' -DeviceName $Ctx.Device.Name
            }
            else {
                # No enable prompt: either the device elevated without one (AAA enable method none: prompt is now '#'), or it refused / has none configured.
                $levelDirect = Get-PromptHostname -CleanText $firstReply -PromptRegex $genericPrompt
                if (($null -eq $levelDirect) -or ([string]$levelDirect.Text).EndsWith($userExecEnd, [System.StringComparison]::Ordinal)) {
                    throw [System.InvalidOperationException]::new('Enable authentication failed: the device did not prompt for enable authentication and the prompt is still user EXEC (enable is not configured or is refused by AAA). Permission denied.')
                }
                Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'PrivilegedExec' -Message 'Entered privileged EXEC without an enable prompt; no enable credential was sent.' -DeviceName $Ctx.Device.Name
            }
        }
        else {
            Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'UserExecPrompt' -Message 'Session is in user EXEC and enable is not permitted/configured; commands may be refused by the device.' -DeviceName $Ctx.Device.Name
        }
    }

    $paging = Invoke-DeviceCommand -Ctx $Ctx -Command ([string]$Ctx.Profile.DisablePagingCommand) -TimeoutSeconds ([int]$throttle['CommandTimeoutSeconds']) -ActivityName '(login)'
    if (-not $paging.Succeeded) {
        $pagingException = [System.InvalidOperationException]::new("Disabling paging failed: $($paging.ErrorLine)")
        $pagingException.Data['Kind'] = 'DeviceError'
        throw $pagingException
    }
}

function Close-DeviceSession {
    # Always called from finally. 'exit' goes through the gate and is sent ONLY after a clean run: Ctx.SkipExit is set after any open-phase
    # failure and any fatal abort (tripwire, pager, timeout, ...), because a stuck pager or password prompt would interpret the keystrokes.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Ctx)
    if (($null -ne $Ctx.Stream) -and (-not $Ctx.SkipExit)) {
        try { Send-ShellLine -Ctx $Ctx -Command ([string]$Ctx.Profile.ExitCommand) -ActivityName '(logout)' }
        catch { Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'ExitNotSent' -Message $_.Exception.Message -DeviceName $Ctx.Device.Name }
    }
    if ($null -ne $Ctx.Stream) {
        try { $Ctx.Stream.Dispose() } catch { Write-Verbose "Stream dispose: $($_.Exception.Message)" }
        $Ctx.Stream = $null
    }
    if ($null -ne $Ctx.Session) {
        try { Remove-SSHSession -SSHSession $Ctx.Session -ErrorAction Stop | Out-Null }
        catch { Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'DisconnectFailed' -Message "Remove-SSHSession failed: $($_.Exception.Message)" -DeviceName $Ctx.Device.Name }
        $Ctx.Session = $null
    }
}

function Read-FolderOwner {
    # Self-contained (marshalled to workers). Reads <BackupRoot>\<Folder>\owner.json. Returns $null when the file does not exist;
    # otherwise an object whose Readable is $false when the file cannot be parsed or names no device.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [System.IO.File]::Exists($Path)) { return $null }
    $owner = [ordered]@{ Readable = $false; Device = ''; Address = ''; Port = 0; ClaimedUtc = ''; RenamedTo = ''; SeededFrom = ''; BaselineFrom = '' }
    try {
        $document = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false))) -DateKind String -ErrorAction Stop
        foreach ($name in @('Device', 'Address', 'ClaimedUtc', 'RenamedTo', 'SeededFrom', 'BaselineFrom')) {
            $property = $document.PSObject.Properties[$name]
            if ($null -ne $property) { $owner[$name] = [string]$property.Value }
        }
        $portProperty = $document.PSObject.Properties['Port']
        $portNumber = 0
        if (($null -ne $portProperty) -and [int]::TryParse([string]$portProperty.Value, [ref]$portNumber)) { $owner['Port'] = $portNumber }
        $owner['Readable'] = ($owner['Device'].Length -gt 0)
    }
    catch { $owner['Readable'] = $false }
    return [pscustomobject]$owner
}

function Confirm-FolderOwner {
    # Self-contained (marshalled to workers). Ownership of a backup folder ACROSS runs: <BackupRoot>\<Folder>\owner.json names the
    # inventory device that owns the folder.
    #   - No owner file: the first device that uses the folder claims it.
    #   - Owned by this device (same inventory name, or the same address and port under a new inventory name): it keeps the folder.
    #   - Owned by another device that still uses the name: refused (FolderCollision) before anything is written, so two switches
    #     can never take turns overwriting one folder.
    #   - Owned by another device whose record carries RenamedTo (it has since reported a different hostname): the name is free
    #     and this device takes the folder over.
    # When this device (same inventory name, address AND port) used a folder under another hostname before, the one with the
    # newest backup seeds this folder's Current files, so the first backup under the new name is compared with the device's own
    # last backup and is reported as Changed. Its other folders are marked RenamedTo. (A hostname change that comes together with
    # a new address or a new inventory name is not recognised: the old folder then stays as it is.)
    # Order: seed first, then mark the old folders, then write this folder's owner record. A run that dies in between repeats the
    # same steps next time. Nothing is deleted or moved; a Current file that is overwritten still has its dated copy in the Archive
    # of the same folder. What the first backup is compared with is recorded in the owner record (SeededFrom / BaselineFrom) until
    # a backup has been saved, so the note in the result survives a session that fails before the backup.
    # The whole decision runs under one process-wide gate and includes the in-run claim, so two workers can never decide about the
    # same folders at the same time. A device that is refused does not take the in-run claim.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $backupRoot = [string]$Settings['Paths']['BackupRoot']
    $folder = [string]$Ctx.FolderName
    $me = [string]$Ctx.Device.Name
    $address = [string]$Ctx.Device.Address
    $port = [int]$Ctx.Device.Port
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $nowText = [datetime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    $ownerPath = Join-SafePath -Root $backupRoot -Child @($folder, 'owner.json')
    $gate = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.FolderGate')
    $gateHeld = $false
    try {
        if ($null -ne $gate) {
            [System.Threading.Monitor]::Enter($gate)
            $gateHeld = $true
        }
        $owner = Read-FolderOwner -Path $ownerPath
        $mode = 'Claim'
        $formerDevice = ''
        $formerRenamedTo = ''
        $sameName = $false
        $sameAddress = $false
        if ($null -ne $owner) {
            if (-not $owner.Readable) {
                $unreadable = [System.InvalidOperationException]::new("The owner file of folder '$folder' cannot be read ($ownerPath), so it is not known which switch owns the folder; nothing was written for '$me'. Delete that file to let the next switch that uses the folder claim it.")
                $unreadable.Data['Kind'] = 'FolderCollision'
                throw $unreadable
            }
            $formerDevice = [string]$owner.Device
            $formerRenamedTo = [string]$owner.RenamedTo
            $sameName = ($formerDevice -ieq $me)
            $sameAddress = (([string]$owner.Address -ieq $address) -and ([int]$owner.Port -eq $port))
            $released = ($formerRenamedTo.Length -gt 0)
            if (($sameName -or $sameAddress) -and (-not $released)) { $mode = 'Mine' }
            elseif ($sameName) { $mode = 'Return' }          # this device reports a hostname it used before
            elseif ($released) { $mode = 'TakeOver' }        # the folder's owner has moved on to another hostname
            else { $mode = 'Collision' }
        }

        if ($mode -ne 'Collision') {
            # In-run claim: refuse BEFORE any file is written when another device of this run already uses the same folder.
            $folderClaims = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.FolderClaims')
            if ($null -ne $folderClaims) {
                $existingOwner = [string]$folderClaims.GetOrAdd($folder.ToLowerInvariant(), $me)
                if ($existingOwner -ne $me) {
                    $sameRun = [System.InvalidOperationException]::new("Folder '$folder' is already used by device '$existingOwner' in this run; nothing was written for '$me'. Give each switch a unique hostname.")
                    $sameRun.Data['Kind'] = 'FolderCollision'
                    throw $sameRun
                }
            }
        }

        if ($mode -eq 'Mine') {
            # The active folder of this device. Keep the record current when the inventory name, the address or the port changed,
            # and pick up what the first backup still has to be compared with (a session that failed before it saved one).
            if (([string]$owner.SeededFrom).Length -gt 0) { $Ctx.PreviousFolder = [string]$owner.SeededFrom }
            elseif (([string]$owner.BaselineFrom).Length -gt 0) { $Ctx.TakenOverFrom = [string]$owner.BaselineFrom }
            if ($sameName -and $sameAddress) { return }
            $updated = [ordered]@{ Device = $me; Address = $address; Port = $port; ClaimedUtc = [string]$owner.ClaimedUtc; UpdatedUtc = $nowText }
            if (-not $sameName) { $updated['PreviousDevice'] = $formerDevice }
            if (([string]$owner.SeededFrom).Length -gt 0) { $updated['SeededFrom'] = [string]$owner.SeededFrom }
            if (([string]$owner.BaselineFrom).Length -gt 0) { $updated['BaselineFrom'] = [string]$owner.BaselineFrom }
            Write-TextFile -Path $ownerPath -Content (ConvertTo-Json -InputObject ([pscustomobject]$updated) -Depth 4) -Atomic
            if (-not $sameName) {
                Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'FolderOwnerUpdated' -Message "Folder '$folder' was owned by inventory device '$formerDevice' at the same address; it now belongs to '$me'." -DeviceName $me
            }
            return
        }

        # The other folders of this device (same inventory name, address and port): the ones that are still active, plus any that
        # an earlier, unfinished attempt already marked as renamed to this folder.
        $others = [System.Collections.Generic.List[object]]::new()
        if ([System.IO.Directory]::Exists($backupRoot)) {
            foreach ($directory in [System.IO.Directory]::GetDirectories($backupRoot)) {
                $name = [System.IO.Path]::GetFileName($directory)
                if (($name -ieq $folder) -or (-not ($name -cmatch '^[A-Za-z0-9_][A-Za-z0-9._-]*\z')) -or $name.EndsWith('.')) { continue }
                $candidate = Read-FolderOwner -Path ([System.IO.Path]::Combine($directory, 'owner.json'))
                if (($null -eq $candidate) -or (-not $candidate.Readable)) { continue }
                if (([string]$candidate.Device -ine $me) -or ([string]$candidate.Address -ine $address) -or ([int]$candidate.Port -ne $port)) { continue }
                $candidateRenamedTo = [string]$candidate.RenamedTo
                if (($candidateRenamedTo.Length -gt 0) -and ($candidateRenamedTo -ine $folder)) { continue }
                $newest = [datetime]::MinValue
                foreach ($kindFile in @('running-config.txt', 'startup-config.txt')) {
                    $currentFile = [System.IO.Path]::Combine($directory, 'Current', $kindFile)
                    if ([System.IO.File]::Exists($currentFile)) {
                        $written = [System.IO.File]::GetLastWriteTimeUtc($currentFile)
                        if ($written -gt $newest) { $newest = $written }
                    }
                }
                # Foreign: its Current still holds another switch's backup (taken over, no backup saved since), so it is not a source.
                $others.Add([pscustomobject]@{ Name = $name; Owner = $candidate; Newest = $newest; Active = ($candidateRenamedTo.Length -eq 0); Foreign = (([string]$candidate.BaselineFrom).Length -gt 0) })
            }
        }

        if ($mode -eq 'Collision') {
            # This device no longer uses the hostname of the folder it owned: record that, so a switch that now reports that name
            # can take the folder over. Two switches that swapped hostnames sort themselves out this way over the next runs.
            foreach ($entry in $others) {
                if (-not $entry.Active) { continue }
                $marked = [ordered]@{ Device = [string]$entry.Owner.Device; Address = [string]$entry.Owner.Address; Port = [int]$entry.Owner.Port; ClaimedUtc = [string]$entry.Owner.ClaimedUtc; RenamedTo = $folder; RenamedUtc = $nowText }
                if (([string]$entry.Owner.SeededFrom).Length -gt 0) { $marked['SeededFrom'] = [string]$entry.Owner.SeededFrom }
                if (([string]$entry.Owner.BaselineFrom).Length -gt 0) { $marked['BaselineFrom'] = [string]$entry.Owner.BaselineFrom }
                Write-TextFile -Path (Join-SafePath -Root $backupRoot -Child @([string]$entry.Name, 'owner.json')) -Content (ConvertTo-Json -InputObject ([pscustomobject]$marked) -Depth 4) -Atomic
            }
            $collision = [System.InvalidOperationException]::new("Folder '$folder' belongs to inventory device '$formerDevice' ($([string]$owner.Address)), which last backed up into it. '$me' ($address) now reports that hostname, so nothing was written for '$me'. If both switches really have this hostname, give each a unique one. If '$me' replaced '$formerDevice', or '$formerDevice' no longer uses the name, delete $ownerPath and run again: '$me' then takes the folder over.")
            $collision.Data['Kind'] = 'FolderCollision'
            throw $collision
        }

        $best = $null
        foreach ($entry in $others) {
            if (($entry.Newest -eq [datetime]::MinValue) -or $entry.Foreign) { continue }      # no backup there, or not this device's own
            if (($null -eq $best) -or ($entry.Newest -gt $best.Newest) -or (($entry.Newest -eq $best.Newest) -and ([string]::CompareOrdinal([string]$entry.Owner.ClaimedUtc, [string]$best.Owner.ClaimedUtc) -gt 0))) { $best = $entry }
        }
        $targetNewest = [datetime]::MinValue
        foreach ($kindFile in @('running-config.txt', 'startup-config.txt')) {
            $targetFile = Join-SafePath -Root $backupRoot -Child @($folder, 'Current', $kindFile)
            if ([System.IO.File]::Exists($targetFile)) {
                $targetWritten = [System.IO.File]::GetLastWriteTimeUtc($targetFile)
                if ($targetWritten -gt $targetNewest) { $targetNewest = $targetWritten }
            }
        }
        $hadBaseline = ($targetNewest -ne [datetime]::MinValue)
        # A folder this device claims or comes back to may already hold ITS OWN newer backup (its owner file was deleted by hand,
        # or it predates the owner files): that is never replaced by something older. A folder taken over from another device
        # holds that device's backup, so there the device's own last backup always wins.
        if (($null -ne $best) -and ($mode -ne 'TakeOver') -and $hadBaseline -and ($best.Newest -le $targetNewest)) {
            if ($mode -eq 'Claim') {
                $Ctx.FolderNote = "Folder '$folder' had no owner record and already held a newer backup than this switch's last one under '$([string]$best.Name)'. The newer file was kept for the comparison; if it came from another switch, expect a large difference."
                Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'SeedSkipped' -Message $Ctx.FolderNote -DeviceName $me
            }
            $best = $null
        }

        # 1. Seed: the device's own newest backup becomes the comparison baseline in this folder.
        $seeded = $false
        if ($null -ne $best) {
            foreach ($kindFile in @('running-config.txt', 'startup-config.txt')) {
                $source = Join-SafePath -Root $backupRoot -Child @([string]$best.Name, 'Current', $kindFile)
                if (-not [System.IO.File]::Exists($source)) { continue }
                Write-TextFile -Path (Join-SafePath -Root $backupRoot -Child @($folder, 'Current', $kindFile)) -Content ([System.IO.File]::ReadAllText($source, $utf8)) -Atomic
                $seeded = $true
            }
        }
        # 2. Mark every other active folder of this device as renamed to this one.
        foreach ($entry in $others) {
            if (-not $entry.Active) { continue }
            $marked = [ordered]@{ Device = [string]$entry.Owner.Device; Address = [string]$entry.Owner.Address; Port = [int]$entry.Owner.Port; ClaimedUtc = [string]$entry.Owner.ClaimedUtc; RenamedTo = $folder; RenamedUtc = $nowText }
            if (([string]$entry.Owner.SeededFrom).Length -gt 0) { $marked['SeededFrom'] = [string]$entry.Owner.SeededFrom }
            if (([string]$entry.Owner.BaselineFrom).Length -gt 0) { $marked['BaselineFrom'] = [string]$entry.Owner.BaselineFrom }
            Write-TextFile -Path (Join-SafePath -Root $backupRoot -Child @([string]$entry.Name, 'owner.json')) -Content (ConvertTo-Json -InputObject ([pscustomobject]$marked) -Depth 4) -Atomic
        }
        # 3. This folder's owner record, last.
        $seedName = ''
        $baselineOwner = ''
        if ($seeded) { $seedName = [string]$best.Name }
        elseif (($mode -eq 'TakeOver') -and $hadBaseline) { $baselineOwner = $formerDevice }
        elseif (($mode -eq 'Return') -and $hadBaseline) {
            # Still the baseline it had when the device left: a seed or another switch's backup that never got a backup of its own.
            $seedName = [string]$owner.SeededFrom
            if ($seedName.Length -eq 0) { $baselineOwner = [string]$owner.BaselineFrom }
        }
        $foreignBaseline = ($baselineOwner.Length -gt 0)
        $claim = [ordered]@{ Device = $me; Address = $address; Port = $port; ClaimedUtc = $nowText }
        if (($formerDevice.Length -gt 0) -and ($formerDevice -ine $me)) { $claim['PreviousDevice'] = $formerDevice }
        if ($seedName.Length -gt 0) { $claim['SeededFrom'] = $seedName }
        elseif ($foreignBaseline) { $claim['BaselineFrom'] = $baselineOwner }
        Write-TextFile -Path $ownerPath -Content (ConvertTo-Json -InputObject ([pscustomobject]$claim) -Depth 4) -Atomic

        if ($seedName.Length -gt 0) { $Ctx.PreviousFolder = $seedName }
        elseif ($foreignBaseline) { $Ctx.TakenOverFrom = $baselineOwner }
        if ($mode -eq 'TakeOver') {
            $baselineText = 'This is its first backup in the folder.'
            if ($seeded) { $baselineText = "Its first backup here is compared with its own last backup under '$([string]$best.Name)'." }
            elseif ($foreignBaseline) { $baselineText = "Its first backup here is compared with the last backup '$formerDevice' stored under that name." }
            Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'FolderTakenOver' -Message "Folder '$folder' was last used by inventory device '$formerDevice', which has since reported the hostname '$formerRenamedTo'. '$me' reports '$folder' now and takes the folder over. $baselineText" -DeviceName $me
        }
        elseif ($mode -eq 'Return') {
            $betweenText = ''
            if ($seeded) { $betweenText = " (it used '$([string]$best.Name)' in between, which is kept and no longer updated)" }
            Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'HostnameChanged' -Message "Device '$me' reports the hostname '$folder' again$betweenText. Folder '$folder' is active again." -DeviceName $me
        }
        elseif ($seeded) {
            Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'HostnameChanged' -Message "Device '$me' now reports the hostname '$folder' (was '$([string]$best.Name)'). Folder '$folder' was seeded with the last backup from '$([string]$best.Name)', which is kept and no longer updated." -DeviceName $me
        }
    }
    finally {
        if ($gateHeld) { [System.Threading.Monitor]::Exit($gate) }
    }
}

function Clear-FolderOwnerNote {
    # Self-contained (marshalled to workers). Called once a backup has been saved in the folder: the owner record no longer needs
    # to say what the first backup was compared with (SeededFrom / BaselineFrom). Every other property is kept as it is.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $ownerPath = Join-SafePath -Root ([string]$Settings['Paths']['BackupRoot']) -Child @([string]$Ctx.FolderName, 'owner.json')
    if (-not [System.IO.File]::Exists($ownerPath)) { return }
    $document = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($ownerPath, [System.Text.UTF8Encoding]::new($false))) -DateKind String -ErrorAction Stop
    if ($null -eq $document) { return }
    $kept = [ordered]@{}
    $removed = $false
    foreach ($property in $document.PSObject.Properties) {
        if ($property.Name -in @('SeededFrom', 'BaselineFrom')) { $removed = $true; continue }
        $kept[$property.Name] = $property.Value
    }
    if ($removed) { Write-TextFile -Path $ownerPath -Content (ConvertTo-Json -InputObject ([pscustomobject]$kept) -Depth 4) -Atomic }
}

function New-DeviceContext {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Device,
        [Parameter(Mandatory = $true)]$Profile,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $throttle = $Settings['Throttle']
    return [pscustomobject]@{
        Device               = $Device
        FolderName           = [string]$Device.Name   # replaced by the prompt hostname in Open-DeviceSession when it is a safe folder name
        Profile              = $Profile
        Log                  = [System.Collections.Generic.List[object]]::new()
        Session              = $null
        Stream               = $null
        PromptRegex          = $null
        TripwireRegex        = [regex]::new('(?:' + [string]$Profile.ConfigModePromptPattern + ')\s*\z', [System.Text.RegularExpressions.RegexOptions]::None, [timespan]::FromSeconds(2))   # a pattern that hangs ends the session instead
        PromptLineRegex      = [regex]::new([string]$Profile.PromptLinePattern, [System.Text.RegularExpressions.RegexOptions]::None, [timespan]::FromSeconds(2))   # a line that is a prompt of this platform as a whole
        EnableArmed          = $false
        PreviousFolder       = ''      # set by Confirm-FolderOwner when the switch was renamed: the folder it used before
        TakenOverFrom        = ''      # set by Confirm-FolderOwner when the folder was last used by another device (hostname reused)
        FolderNote           = ''      # set by Confirm-FolderOwner: anything else the result should say about the comparison baseline
        SkipExit             = $true   # fail closed: Invoke-DeviceWork clears it only after every activity finished without a fatal abort
        LastRule             = ''
        Abort                = $null
        Watch                = [System.Diagnostics.Stopwatch]::StartNew()
        DeviceTimeoutSeconds = [int]$throttle['DeviceTimeoutSeconds']
        SlowCommandSeconds   = [int]$throttle['SlowCommandSeconds']   # a command that takes longer is logged as a warning (0 = never)
    }
}

#endregion 09 SSH transport

#region 10 Diff engine (Myers O(ND) with prefix/suffix trimming; noise filtering; unified output)

function ConvertTo-LineArray {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return [string[]]@() }
    $parts = $Text.Split("`n")
    if (($parts.Length -gt 0) -and ($parts[$parts.Length - 1].Length -eq 0)) {
        if ($parts.Length -eq 1) { return [string[]]@() }
        return [string[]]$parts[0..($parts.Length - 2)]
    }
    return [string[]]$parts
}

function Remove-IgnoredLine {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Line,
        [AllowNull()][string[]]$Pattern
    )
    $regexes = [System.Collections.Generic.List[regex]]::new()
    foreach ($entry in @($Pattern)) {
        if (-not [string]::IsNullOrEmpty($entry)) { $regexes.Add([regex]::new($entry, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromSeconds(2))) }   # a pattern that hangs fails the comparison instead
    }
    if ($regexes.Count -eq 0) { return $Line }
    $kept = [System.Collections.Generic.List[string]]::new()
    foreach ($text in $Line) {
        $skip = $false
        foreach ($regex in $regexes) { if ($regex.IsMatch($text)) { $skip = $true; break } }
        if (-not $skip) { $kept.Add($text) }
    }
    return $kept.ToArray()
}

function Get-DiffOp {
    # Returns ops encoded as ' line' (equal), '-line' (delete), '+line' (insert). Prefix/suffix are trimmed before Myers runs.
    # When the edit distance exceeds MaxEditDistance the middle is emitted as delete-all + insert-all and Truncated is set.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Old,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$New,
        [ValidateRange(10, 3000)][int]$MaxEditDistance = 1000
    )
    $ops = [System.Collections.Generic.List[string]]::new()
    $n = $Old.Length
    $m = $New.Length
    $prefix = 0
    while (($prefix -lt $n) -and ($prefix -lt $m) -and ($Old[$prefix] -ceq $New[$prefix])) { $prefix++ }
    $suffix = 0
    while (($suffix -lt ($n - $prefix)) -and ($suffix -lt ($m - $prefix)) -and ($Old[$n - 1 - $suffix] -ceq $New[$m - 1 - $suffix])) { $suffix++ }
    for ($i = 0; $i -lt $prefix; $i++) { $ops.Add(' ' + $Old[$i]) }
    $aLen = $n - $prefix - $suffix
    $bLen = $m - $prefix - $suffix
    $truncated = $false
    if ($aLen -eq 0) {
        for ($j = 0; $j -lt $bLen; $j++) { $ops.Add('+' + $New[$prefix + $j]) }
    }
    elseif ($bLen -eq 0) {
        for ($j = 0; $j -lt $aLen; $j++) { $ops.Add('-' + $Old[$prefix + $j]) }
    }
    else {
        $a = [string[]]$Old[$prefix..($prefix + $aLen - 1)]
        $b = [string[]]$New[$prefix..($prefix + $bLen - 1)]
        $max = [Math]::Min($aLen + $bLen, $MaxEditDistance)
        $size = (2 * $max) + 3
        $offset = $max + 1
        $v = New-Object 'int[]' $size
        $trace = [System.Collections.Generic.List[int[]]]::new()
        $found = $false
        $dFinal = -1
        for ($d = 0; ($d -le $max) -and (-not $found); $d++) {
            $trace.Add([int[]]$v.Clone())
            for ($k = -$d; $k -le $d; $k += 2) {
                if (($k -eq -$d) -or (($k -ne $d) -and ($v[$offset + $k - 1] -lt $v[$offset + $k + 1]))) { $x = $v[$offset + $k + 1] }
                else { $x = $v[$offset + $k - 1] + 1 }
                $y = $x - $k
                while (($x -lt $aLen) -and ($y -lt $bLen) -and ($a[$x] -ceq $b[$y])) { $x++; $y++ }
                $v[$offset + $k] = $x
                if (($x -ge $aLen) -and ($y -ge $bLen)) { $found = $true; $dFinal = $d; break }
            }
        }
        if ($found) {
            $reversed = [System.Collections.Generic.List[string]]::new()
            $x = $aLen
            $y = $bLen
            for ($d = $dFinal; $d -ge 0; $d--) {
                $vd = $trace[$d]
                $k = $x - $y
                if (($k -eq -$d) -or (($k -ne $d) -and ($vd[$offset + $k - 1] -lt $vd[$offset + $k + 1]))) { $prevK = $k + 1 } else { $prevK = $k - 1 }
                $prevX = $vd[$offset + $prevK]
                $prevY = $prevX - $prevK
                while (($x -gt $prevX) -and ($y -gt $prevY)) {
                    $reversed.Add(' ' + $a[$x - 1])
                    $x--
                    $y--
                }
                if ($d -gt 0) {
                    if ($x -eq $prevX) { $reversed.Add('+' + $b[$prevY]) } else { $reversed.Add('-' + $a[$prevX]) }
                }
                $x = $prevX
                $y = $prevY
            }
            $reversed.Reverse()
            $ops.AddRange($reversed)
        }
        else {
            $truncated = $true
            foreach ($line in $a) { $ops.Add('-' + $line) }
            foreach ($line in $b) { $ops.Add('+' + $line) }
        }
    }
    for ($i = 0; $i -lt $suffix; $i++) { $ops.Add(' ' + $Old[$n - $suffix + $i]) }
    return [pscustomobject]@{ Ops = $ops; Truncated = $truncated }
}

function ConvertTo-UnifiedDiff {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Ops,
        [ValidateRange(0, 50)][int]$Context = 3,
        [string]$OldLabel = 'a/previous',
        [string]$NewLabel = 'b/current'
    )
    $total = $Ops.Count
    $changes = [System.Collections.Generic.List[int]]::new()
    $added = 0
    $removed = 0
    $oldBefore = New-Object 'int[]' ($total + 1)
    $newBefore = New-Object 'int[]' ($total + 1)
    for ($i = 0; $i -lt $total; $i++) {
        $marker = $Ops[$i][0]
        $oldBefore[$i + 1] = $oldBefore[$i]
        $newBefore[$i + 1] = $newBefore[$i]
        if ($marker -ceq '+') { $added++; $changes.Add($i); $newBefore[$i + 1]++ }
        elseif ($marker -ceq '-') { $removed++; $changes.Add($i); $oldBefore[$i + 1]++ }
        else { $oldBefore[$i + 1]++; $newBefore[$i + 1]++ }
    }
    if ($changes.Count -eq 0) { return [pscustomobject]@{ Text = ''; Added = 0; Removed = 0 } }
    $ranges = [System.Collections.Generic.List[int[]]]::new()
    foreach ($index in $changes) {
        $start = [Math]::Max(0, $index - $Context)
        $end = [Math]::Min($total - 1, $index + $Context)
        if (($ranges.Count -gt 0) -and ($start -le ($ranges[$ranges.Count - 1][1] + 1))) {
            $ranges[$ranges.Count - 1][1] = [Math]::Max($ranges[$ranges.Count - 1][1], $end)
        }
        else { $ranges.Add([int[]]@($start, $end)) }
    }
    $builder = [System.Text.StringBuilder]::new()
    [void]$builder.Append("--- $OldLabel`n").Append("+++ $NewLabel`n")
    foreach ($range in $ranges) {
        $start = $range[0]
        $end = $range[1]
        $oldCount = $oldBefore[$end + 1] - $oldBefore[$start]
        $newCount = $newBefore[$end + 1] - $newBefore[$start]
        $oldStart = if ($oldCount -eq 0) { $oldBefore[$start] } else { $oldBefore[$start] + 1 }
        $newStart = if ($newCount -eq 0) { $newBefore[$start] } else { $newBefore[$start] + 1 }
        [void]$builder.Append("@@ -$oldStart,$oldCount +$newStart,$newCount @@`n")
        for ($i = $start; $i -le $end; $i++) { [void]$builder.Append($Ops[$i]).Append("`n") }
    }
    return [pscustomobject]@{ Text = $builder.ToString(); Added = $added; Removed = $removed }
}

function Compare-ConfigText {
    # Noise-filtered unified diff of two normalised configuration texts. Ignore patterns remove lines from BOTH sides before diffing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyString()][string]$OldText,
        [AllowNull()][AllowEmptyString()][string]$NewText,
        [AllowNull()][string[]]$IgnorePattern,
        [int]$Context = 3,
        [int]$MaxEditDistance = 1000,
        [string]$OldLabel = 'a/previous',
        [string]$NewLabel = 'b/current'
    )
    # Function output is unrolled (an empty array arrives as $null, one line as a bare string), so every hand-off is re-wrapped with @().
    $oldLines = @(Remove-IgnoredLine -Line @(ConvertTo-LineArray -Text $OldText) -Pattern $IgnorePattern)
    $newLines = @(Remove-IgnoredLine -Line @(ConvertTo-LineArray -Text $NewText) -Pattern $IgnorePattern)
    $diff = Get-DiffOp -Old $oldLines -New $newLines -MaxEditDistance $MaxEditDistance
    $unified = ConvertTo-UnifiedDiff -Ops $diff.Ops -Context $Context -OldLabel $OldLabel -NewLabel $NewLabel
    return [pscustomobject]@{
        HasChanges = (($unified.Added + $unified.Removed) -gt 0)
        Added      = $unified.Added
        Removed    = $unified.Removed
        Truncated  = $diff.Truncated
        Text       = $unified.Text
    }
}

function Hide-DiffSecret {
    # Masks secret-looking material on every diff line (report / e-mail only; stored .diff files stay raw). Best effort: the
    # keyword list cannot know every vendor syntax, so treat the stored .diff and backup files as sensitive.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$DiffText,
        # Secrets patterns of the platform file of the device; they are applied after the built-in rules and only hide more
        [AllowNull()][AllowEmptyCollection()][string[]]$ExtraPattern = @()
    )
    if ([string]::IsNullOrEmpty($DiffText)) { return '' }
    $keyword = 'phash|authpwd|privpwd|bind-password|private-key|password|passwd|secret|community|key-string|pre-shared-key|psk|ppk|authentication-key|encryption-key|auth-key|priv-key|privacy|priv|auth|localizedkey|localizedv2key|md5|message-digest-key|authentication\s+text|nhrp\s+authentication|passphrase|credential|token|key'
    $out = [regex]::Replace($DiffText, '(?im)^([+\- ].*?\b)(' + $keyword + ')\b.*$', '$1$2 <redacted>')
    $out = [regex]::Replace($out, '(?im)^([+\- ]\s*(?:standby|vrrp|glbp)\s+(?:\d+\s+)?authentication\s+)(?!md5\b|text\b)\S+(.*)$', '$1<redacted>$2')
    $out = [regex]::Replace($out, '(?im)^([+\- ]\s+authentication\s+)(?!md5\b|text\b|key-chain\b|pre-share\b|rsa-sig\b|rsa-encr\b|open\b|periodic\b)\S+[ \t]*$', '$1<redacted>')
    $out = [regex]::Replace($out, '(?im)^([+\- ]\s*snmp-server\s+host\s+\S+\s+(?:vrf\s+\S+\s+)?(?:(?:informs|traps)\s+)?(?:version\s+\S+\s+(?:(?:auth|noauth|priv)\s+)?)?)\S+(.*)$', '$1<redacted>$2')
    # Value shapes that are secrets whatever stands in front of them: a value PAN-OS stores encrypted, and a password hash.
    $out = [regex]::Replace($out, '-AQ==[A-Za-z0-9+/=]+', '<redacted>')
    $out = [regex]::Replace($out, '(?i)\$(?:[0-9]{1,2}[a-z]?|y)\$[^\s;<"'']{4,}', '<redacted>')
    # The shared module knows more forms (a password in a URL, script variables, tokens, a secret inside an XML element).
    # Every diff line goes through it as well, with its marker (+, - or a space) kept; the header lines are left alone.
    if ($null -ne (Get-Command -Name 'Hide-PSCatToolsConfigSecret' -ErrorAction Ignore)) {
        $lines = @($out -split "`n")
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = [string]$lines[$i]
            # Only a line that is a header as a whole is left alone: '--- a/running-config (previous)' and
            # '+++ b/running-config (<time> UTC)', the labels Save-ConfigBackup gives them. A removed or added line that only
            # starts like a header ('-- a/ ...' in the configuration) is an ordinary line and is masked like every other one.
            if (($line.Length -lt 2) -or ('+- '.IndexOf($line[0]) -lt 0) -or ($line -cmatch '^(?:--- a|\+\+\+ b)/(?:previous|current|(?:running|startup)-config \((?:previous|\d{8}-\d{6} UTC)\))\z')) { continue }
            $lines[$i] = $line.Substring(0, 1) + (Hide-PSCatToolsConfigSecret -Text $line.Substring(1) -ExtraPattern $ExtraPattern)
        }
        $out = $lines -join "`n"
    }
    return $out
}

#endregion 10 Diff engine

#region 11 Backup store (Current + dated Archive, UTC stamps) and archive pruning

function Get-FileStamp {
    [CmdletBinding()]
    [OutputType([string])]
    param([datetime]$Moment = [datetime]::UtcNow)
    return $Moment.ToUniversalTime().ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Save-ConfigBackup {
    # Compares a freshly captured, normalised config with Current, writes Current + Archive (+ .diff) only when something changed.
    # Returns Status = FirstBackup | Changed | Unchanged. Throws on I/O failure (caller turns that into Failed).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [Parameter(Mandatory = $true)][string]$DeviceName,
        [Parameter(Mandatory = $true)][ValidateSet('running', 'startup')][string]$Kind,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ConfigText,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [AllowNull()][string[]]$IgnorePattern,
        [int]$Context = 3,
        [int]$MaxEditDistance = 1000
    )
    $currentDirectory = Join-SafePath -Root $BackupRoot -Child @($DeviceName, 'Current')
    $archiveDirectory = Join-SafePath -Root $BackupRoot -Child @($DeviceName, 'Archive')
    $currentPath = Join-SafePath -Root $currentDirectory -Child @("$Kind-config.txt")
    $archivePath = Join-SafePath -Root $archiveDirectory -Child @("$Kind-config_$FileStamp.txt")
    $diffPath = Join-SafePath -Root $archiveDirectory -Child @("$Kind-config_$FileStamp.diff")
    $utf8 = [System.Text.UTF8Encoding]::new($false)

    if (-not [System.IO.File]::Exists($currentPath)) {
        Write-TextFile -Path $archivePath -Content $ConfigText -Atomic
        Write-TextFile -Path $currentPath -Content $ConfigText -Atomic
        return [pscustomobject]@{ Kind = $Kind; Status = 'FirstBackup'; Added = 0; Removed = 0; DiffText = ''; Truncated = $false; CurrentPath = $currentPath; ArchivePath = $archivePath; DiffPath = $null }
    }
    $previous = ConvertTo-NormalizedConfig -Text ([System.IO.File]::ReadAllText($currentPath, $utf8))
    $comparison = Compare-ConfigText -OldText $previous -NewText $ConfigText -IgnorePattern $IgnorePattern -Context $Context -MaxEditDistance $MaxEditDistance -OldLabel "a/$Kind-config (previous)" -NewLabel "b/$Kind-config ($FileStamp UTC)"
    if (-not $comparison.HasChanges) {
        return [pscustomobject]@{ Kind = $Kind; Status = 'Unchanged'; Added = 0; Removed = 0; DiffText = ''; Truncated = $false; CurrentPath = $currentPath; ArchivePath = $null; DiffPath = $null }
    }
    # Each file appears whole or not at all: a half-written archive copy would count as the newest one when old copies are removed.
    Write-TextFile -Path $archivePath -Content $ConfigText -Atomic
    Write-TextFile -Path $diffPath -Content $comparison.Text -Atomic
    Write-TextFile -Path $currentPath -Content $ConfigText -Atomic
    return [pscustomobject]@{ Kind = $Kind; Status = 'Changed'; Added = $comparison.Added; Removed = $comparison.Removed; DiffText = $comparison.Text; Truncated = $comparison.Truncated; CurrentPath = $currentPath; ArchivePath = $archivePath; DiffPath = $diffPath }
}

function Invoke-ArchivePrune {
    # LOCAL deletion only; the sole -WhatIf / -Confirm aware operation. Touches nothing but files named
    # (running|startup)-config_<yyyyMMdd-HHmmss>.(txt|diff) directly inside <BackupRoot>\<Folder>\Archive. Only snapshots that have a .txt
    # are ranked; the newest of those is never deleted. Directories below BackupRoot that are reparse points are skipped. A failed delete
    # is recorded and the loop continues.
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$DeviceName,
        [Parameter(Mandatory = $true)][ValidateRange(1, 100000)][int]$KeepCount,
        [Parameter(Mandatory = $true)][ValidateRange(0, 36500)][int]$KeepDays,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    $namePattern = '^(?<kind>running|startup)-config_(?<stamp>[0-9]{8}-[0-9]{6})\.(?<ext>txt|diff)\z'
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    $separators = [char[]]@('\', '/')
    $rootFull = [System.IO.Path]::GetFullPath($BackupRoot).TrimEnd($separators)
    $candidates = 0
    $deleted = 0
    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $DeviceName) {
        $archiveDirectory = Join-SafePath -Root $BackupRoot -Child @($name, 'Archive')
        if (-not [System.IO.Directory]::Exists($archiveDirectory)) { continue }
        $directoryInfo = [System.IO.DirectoryInfo]::new($archiveDirectory)
        $unsafe = $false
        $walker = $directoryInfo
        while (($null -ne $walker) -and ($walker.FullName.TrimEnd($separators).Length -gt $rootFull.Length)) {
            if (($walker.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $unsafe = $true; break }
            $walker = $walker.Parent
        }
        if ($unsafe) {
            Write-ParentLog -Level 'WARN' -EventName 'PruneSkipped' -Message "Archive path contains a reparse point; skipped: $archiveDirectory" -DeviceName $name
            continue
        }
        $groups = @{}
        foreach ($file in $directoryInfo.EnumerateFiles()) {
            $match = [regex]::Match($file.Name, $namePattern)
            if (-not $match.Success) { continue }
            if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $stamp = $match.Groups['stamp'].Value
            $moment = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($stamp, 'yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$moment)) { continue }
            $key = $match.Groups['kind'].Value
            if (-not $groups.ContainsKey($key)) { $groups[$key] = @{} }
            if (-not $groups[$key].ContainsKey($stamp)) { $groups[$key][$stamp] = @{ Moment = $moment; HasText = $false; Files = [System.Collections.Generic.List[object]]::new() } }
            $groups[$key][$stamp]['Files'].Add($file)
            if ($match.Groups['ext'].Value -eq 'txt') { $groups[$key][$stamp]['HasText'] = $true }
        }
        foreach ($key in @($groups.Keys)) {
            $stamps = @($groups[$key].Keys | Where-Object { $groups[$key][$_]['HasText'] } | Sort-Object -Descending)
            for ($rank = 1; $rank -lt $stamps.Count; $rank++) {
                $snapshot = $groups[$key][$stamps[$rank]]
                $expired = ($rank -ge $KeepCount)
                if ((-not $expired) -and ($KeepDays -gt 0) -and (($NowUtc - [datetime]$snapshot['Moment']).TotalDays -gt $KeepDays)) { $expired = $true }
                if (-not $expired) { continue }
                foreach ($file in $snapshot['Files']) {
                    $full = [System.IO.Path]::GetFullPath($file.FullName)
                    $prefix = [System.IO.Path]::GetFullPath($archiveDirectory).TrimEnd($separators) + [System.IO.Path]::DirectorySeparatorChar
                    if (-not $full.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                    $candidates++
                    if ($PSCmdlet.ShouldProcess($full, 'Delete expired archived backup file')) {
                        try {
                            [System.IO.File]::Delete($full)
                            $deleted++
                        }
                        catch { $failures.Add("$full : $($_.Exception.Message)") }
                    }
                }
            }
        }
    }
    return [pscustomobject]@{ Candidates = $candidates; Deleted = $deleted; Failed = $failures.Count; Errors = $failures.ToArray() }
}

#endregion 11 Backup store

#region 12 Activities and per-device worker (every function here is marshalled to workers as text)

function Get-BraceBlockShape {
    # Pure. The shape of a configuration that is printed as blocks in braces (PAN-OS: 'show config running'), with a closing
    # brace in column 0 as its last line. FirstLine is the line such a configuration starts with ('config {' on PAN-OS):
    # Known = $false when that line is not among the first five (another format; it is then not judged). Without FirstLine
    # every text is judged. EndsClosed = $false on a known format means the capture was cut off. Balanced is a weaker sign:
    # a multi-line text such as a login banner can hold a line that looks like the start or the end of a block.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [AllowEmptyString()][string]$FirstLine = '')
    $lines = @()
    if (-not [string]::IsNullOrEmpty($Text)) { $lines = @($Text -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) }
    $last = ''
    if ($lines.Count -gt 0) { $last = ([string]$lines[$lines.Count - 1]).TrimEnd() }
    $depth = 0
    $opened = 0
    $closed = 0
    $below = $false
    foreach ($line in $lines) {
        $trimmed = ([string]$line).TrimEnd()
        if ($trimmed.EndsWith('{', [System.StringComparison]::Ordinal)) { $depth++; $opened++ }
        elseif ($trimmed.Trim() -ceq '}') { $depth--; $closed++; if ($depth -lt 0) { $below = $true } }
    }
    $known = ($lines.Count -gt 0)
    if ($FirstLine.Length -gt 0) { $known = (@($lines | Select-Object -First 5 | ForEach-Object { ([string]$_).TrimEnd() }) -ccontains $FirstLine) }   # within the first lines: a stray line in front does not switch the check off
    return [pscustomobject]@{
        Known      = $known
        EndsClosed = ($last -ceq '}')
        Balanced   = (($depth -eq 0) -and (-not $below))
        Opened     = $opened
        Closed     = $closed
        Lines      = $lines.Count
    }
}

function Get-RejectedCommandNote {
    # Pure. Extra words for a configuration command the device rejected, from the platform file (Hints.RejectedNotes): the
    # text of the first note whose pattern matches the rejection. On the Cisco IOS platforms that is "Invalid input", by far
    # most often a login below privilege level 15, where IOS does not know "show running-config". An empty string for
    # anything else, and for a pattern that cannot finish within 2 seconds.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$ErrorLine, [AllowNull()][object[]]$Note = @())
    if ([string]::IsNullOrEmpty($ErrorLine)) { return '' }
    foreach ($entry in @($Note)) {
        if ($null -eq $entry) { continue }
        try {
            if ([regex]::IsMatch($ErrorLine, [string]$entry.Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromSeconds(2))) { return (' ' + [string]$entry.Text) }
        }
        catch { continue }
    }
    return ''
}

function Get-ErrorHint {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Category, [Parameter(Mandatory = $true)]$Device)
    switch ($Category) {
        'HostKey'            { return 'The switch SSH key is not trusted yet, or it has changed. New switch: trust its key from the device menu (Manage-PSCatToolsDevices, option T) after checking the fingerprint with the switch console. Changed key on a known switch: find out why before trusting it (replaced switch, regenerated key, or interception), then re-trust it from the menu. Do not use -TrustNewHostKeys for this: it accepts any key without checking it.' }
        'Algorithm'          { return "SSH key-exchange/cipher negotiation failed. (1) If this device is not yet in ~/.poshssh/hosts.json, SSH.NET can report an untrusted host key as a failed key exchange under -ErrorOnUntrusted: verify its fingerprint out-of-band and trust it from the device menu (option T). (2) If the device IS already in hosts.json, the stored fingerprint may no longer match: treat that as a changed host key (possible rekey or interception), verify it out-of-band, then re-trust it from the device menu. (3) Otherwise Posh-SSH 4.0 uses vanilla SSH.NET and no common algorithm exists: run Get-SSHAlgorithm -ComputerName $($Device.Address) -Port $($Device.Port) and enable a common algorithm on the device." }
        'Authentication'     { return 'Authentication or enable failed. Check the vault credential, the enable secret (IOS/IOS-XE) and TACACS+ / parser-view / RBAC authorization.' }
        'Timeout'            { return 'No prompt within the timeout. Check reachability, AAA latency, paging and the Throttle timeouts in settings.json.' }
        'Network'            { return 'TCP/SSH connection failed. Check routing, ACLs/firewall (SSH port) and device availability.' }
        'Secret'             { return 'The secret could not be resolved. Check vault registration and the secret name (SecretManagement).' }
        'Pager'              { return 'A pager prompt appeared. Paging was not disabled (terminal length 0, or on PAN-OS set cli pager off, refused?). No keystrokes were sent.' }
        'DeviceError'        {
            # The words come from the platform file of the device (Hints.RejectedCommand); the list of devices carries them.
            $platformHint = ''
            if (($null -ne $Device) -and ($null -ne $Device.PSObject.Properties['RejectedCommandHint'])) { $platformHint = [string]$Device.RejectedCommandHint }
            if ($platformHint.Length -gt 0) { return $platformHint }
            return 'The device rejected a command. Check that the command exists in this version of its software (change it per device with ProfileOverrides) and that the account may run it.'
        }
        'LocalIO'            { return 'Writing local files failed. Check BackupRoot/OutputRoot permissions and free space.' }
        'ConfigModeTripwire' { return 'A configuration-mode prompt was seen. The session was closed without sending anything further. Review the account privileges on the device immediately.' }
        'Incomplete'         { return 'The switch output looked cut off or was not a whole configuration (no final end line, no hostname line, or much smaller than the stored copy), so it was NOT saved and the previous backup is unchanged. Run the backup again. If it repeats, check the switch (session limits, AAA command authorization, the rights of the login) or tell the tool owner. If the configuration really shrank, delete that switch Current file and run again.' }
        'FolderCollision'    { return 'The backup folder for the hostname this switch reports belongs to another switch on the list (recorded in owner.json inside that folder). Nothing was written for this switch. If both switches really have the same hostname, give each a unique one. If this switch replaced the owner, or the owner no longer uses the name, delete that owner.json and run again.' }
        'Interrupted'        { return 'An earlier run was stopped before this item finished (window closed, PC restarted or process ended). Run the backup again, or use -RetryFailed.' }
        'LoginSkipped'       { return 'No login was sent to this switch because the saved login had already been refused by other switches in the same run (lockout guard, settings Security.AuthFailureLimit). Fix the saved login in the vault, then run again or use -RetryFailed.' }
        'PolicyBlock'        { return 'The command was refused locally by the read-only policy and was never sent to the device.' }
        'PlatformNotApproved' { return 'The platform of this device is a platform file of your own that is not approved, or that was changed after its approval. The device was not contacted. Open the menu (Manage-PSCatToolsDevices.ps1), choose W, look at what the file can send and approve it. All other devices ran as usual.' }
        'PlatformInvalid'    { return 'The platform of this device is a platform file of your own that cannot be used as it is. The device was not contacted. The menu (option W) and Test-PSCatToolsPlatform.ps1 say what is wrong with the file. All other devices ran as usual.' }
        'Pattern'            { return 'A pattern from the settings (DiffIgnorePatterns) could not finish within 2 seconds on a line of the configuration. Make the pattern simpler: avoid a repeated group inside another repetition, such as (a+)+.' }
        'NoCommand'          { return 'This job lists no command for the platform of this device. Add commands for that platform in activities.json (Commands or CommandsByVendor; for a report job, choose Items that the platform has), or take the device out of the targets of the job.' }
        default              { return 'See the JSONL log for the full exception.' }
    }
}

function New-ActivityResult {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Device,
        [Parameter(Mandatory = $true)]$Activity,
        [Parameter(Mandatory = $true)][ValidateSet('Succeeded', 'Changed', 'Unchanged', 'FirstBackup', 'BlockedByReadOnlyPolicy', 'Failed')][string]$Status,
        [AllowEmptyString()][string]$Message = '',
        [AllowEmptyString()][string]$ErrorCategory = '',
        [datetime]$StartedUtc = [datetime]::UtcNow,
        [double]$DurationSeconds = 0,
        [hashtable]$Property = @{}
    )
    $result = [ordered]@{
        Device          = [string]$Device.Name
        Folder          = [string]$Device.Name   # overridden by Invoke-DeviceActivity with the hostname-based folder actually written to
        Address         = [string]$Device.Address
        Vendor          = [string]$Device.VendorProfile
        Groups          = (@($Device.Groups) -join ', ')
        Activity        = [string]$Activity.Name
        Type            = [string]$Activity.Type
        Status          = $Status
        Message         = (Protect-LogText -Text $Message)
        ErrorCategory   = $ErrorCategory
        Hint            = $(if ([string]::IsNullOrEmpty($ErrorCategory)) { '' } else { Get-ErrorHint -Category $ErrorCategory -Device $Device })
        StartedUtc      = $StartedUtc.ToUniversalTime().ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
        DurationSeconds = [Math]::Round($DurationSeconds, 2)
        Added           = 0
        Removed         = 0
        DiffText        = ''
        Files           = @()
        BlockedCommand  = ''
        BlockedRule     = ''
        Items           = @()
        Summary         = $null
        ChangeDetected  = $false
    }
    foreach ($key in @($Property.Keys)) { $result[[string]$key] = $Property[$key] }
    return [pscustomobject]$result
}

function Resolve-ExceptionOutcome {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][System.Exception]$Exception)
    $kind = ''
    if ($Exception.Data.Contains('Kind')) { $kind = [string]$Exception.Data['Kind'] }
    $command = ''
    if ($Exception.Data.Contains('Command')) { $command = [string]$Exception.Data['Command'] }
    $rule = ''
    if ($Exception.Data.Contains('Rule')) { $rule = [string]$Exception.Data['Rule'] }
    if ($kind -eq 'PolicyBlock') {
        return [pscustomobject]@{ Status = 'BlockedByReadOnlyPolicy'; Category = 'PolicyBlock'; Message = $Exception.Message; Fatal = $false; Command = $command; Rule = $rule }
    }
    if ($kind -eq 'ConfigModeTripwire') {
        return [pscustomobject]@{ Status = 'BlockedByReadOnlyPolicy'; Category = 'ConfigModeTripwire'; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = 'ConfigModeTripwire' }
    }
    if ($kind -eq 'FolderCollision') {
        return [pscustomobject]@{ Status = 'Failed'; Category = 'FolderCollision'; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = '' }
    }
    if ($kind -eq 'Network') {
        return [pscustomobject]@{ Status = 'Failed'; Category = 'Network'; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = '' }
    }
    if ($kind -eq 'Pager') {
        return [pscustomobject]@{ Status = 'Failed'; Category = 'Pager'; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = '' }
    }
    if ($kind -eq 'DeviceError') {
        return [pscustomobject]@{ Status = 'Failed'; Category = 'DeviceError'; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = '' }
    }
    $category = Get-ErrorCategory -Exception $Exception
    return [pscustomobject]@{ Status = 'Failed'; Category = $category; Message = $Exception.Message; Fatal = $true; Command = ''; Rule = '' }
}

function Get-ReportSummary {
    # Best-effort regex extraction from raw outputs (formats vary by release; values stay blank when nothing matches).
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory = $true)][hashtable]$Output)
    $summary = [ordered]@{ Version = ''; Uptime = ''; ArpEntries = ''; MacEntries = ''; InterfacesUp = ''; InterfacesTotal = ''; Neighbors = '' }
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if ($Output.ContainsKey('Version')) {
        $text = (@($Output['Version'] | ForEach-Object { $_.Output }) -join "`n")
        foreach ($pattern in @('Cisco IOS XE Software, Version (\S+)', 'Cisco IOS Software.*?Version ([^\s,]+)', '(?m)^\s*NXOS:\s*version\s+(\S+)', '(?m)^\s*system:\s+version\s+(\S+)')) {
            $match = [regex]::Match($text, $pattern, $options)
            if ($match.Success) { $summary['Version'] = $match.Groups[1].Value; break }
        }
        $uptime = [regex]::Match($text, '(?m)uptime is (.+?)\s*$', $options)
        if ($uptime.Success) { $summary['Uptime'] = $uptime.Groups[1].Value }
    }
    if ($Output.ContainsKey('Arp')) {
        $text = (@($Output['Arp'] | ForEach-Object { $_.Output }) -join "`n")
        $summary['ArpEntries'] = [regex]::Matches($text, '(?m)^\s*(?:Internet\s+)?\d{1,3}(?:\.\d{1,3}){3}\s+\S+\s+(?:[0-9A-Fa-f]{4}\.){2}[0-9A-Fa-f]{4}').Count
    }
    if ($Output.ContainsKey('Mac')) {
        $text = (@($Output['Mac'] | ForEach-Object { $_.Output }) -join "`n")
        $summary['MacEntries'] = [regex]::Matches($text, '(?m)^.*(?:[0-9A-Fa-f]{4}\.){2}[0-9A-Fa-f]{4}.*$').Count
    }
    if ($Output.ContainsKey('Interfaces')) {
        $briefTotal = 0
        $briefUp = 0
        $statusTotal = 0
        $statusUp = 0
        foreach ($entry in @($Output['Interfaces'])) {
            $brief = [regex]::Matches($entry.Output, '(?m)^\S+\s+\S+\s+(?:YES|NO)\s+\S+\s+(up|down|administratively down)\s+(up|down)\s*$', $options)
            foreach ($row in $brief) {
                $briefTotal++
                if (($row.Groups[1].Value -ieq 'up') -and ($row.Groups[2].Value -ieq 'up')) { $briefUp++ }
            }
            $status = [regex]::Matches($entry.Output, '(?m)^\S+.*\s(connected|notconnect|disabled|err-disabled|sfpAbsent|xcvrAbsent|inactive|suspended|monitoring)(?=\s|$)', $options)
            foreach ($row in $status) {
                $statusTotal++
                if ($row.Groups[1].Value -ieq 'connected') { $statusUp++ }
            }
        }
        if ($briefTotal -gt 0) { $summary['InterfacesTotal'] = $briefTotal; $summary['InterfacesUp'] = $briefUp }
        elseif ($statusTotal -gt 0) { $summary['InterfacesTotal'] = $statusTotal; $summary['InterfacesUp'] = $statusUp }
    }
    if ($Output.ContainsKey('Neighbors')) {
        # A platform that is asked with both protocols lists the same neighbour twice: the larger of the two counts is shown.
        $lldpCount = 0
        $cdpCount = 0
        foreach ($entry in @($Output['Neighbors'])) {
            if ($entry.Command -match '(?i)lldp') { $lldpCount += [regex]::Matches($entry.Output, '(?m)^\s*Chassis id:').Count }
            else { $cdpCount += [regex]::Matches($entry.Output, '(?m)^Device ID:\s*\S').Count }
        }
        $summary['Neighbors'] = [Math]::Max($lldpCount, $cdpCount)
    }
    return $summary
}

function Invoke-BackupActivity {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)]$Activity,
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )
    $items = [System.Collections.Generic.List[object]]::new()
    $files = [System.Collections.Generic.List[string]]::new()
    $paths = $Settings['Paths']
    $diffSettings = $Settings['Diff']
    $localFailure = $false
    $incompleteFailure = $false
    $patternFailure = $false
    $abort = $null
    foreach ($entry in @($Plan.Commands)) {
        $kind = if ($entry.Role -eq 'RunningConfig') { 'running' } else { 'startup' }
        try {
            $captured = Invoke-DeviceCommand -Ctx $Ctx -Command $entry.Command -TimeoutSeconds $TimeoutSeconds -ActivityName $Activity.Name
        }
        catch {
            # Keep everything already saved for earlier commands of this activity (e.g. a Changed running-config) and stop here.
            $abort = Resolve-ExceptionOutcome -Exception $_.Exception
            Add-LogEntry -Buffer $Ctx.Log -Level 'ERROR' -EventName 'CommandAborted' -Message "$($abort.Category): $($abort.Message)" -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
            $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = (Protect-LogText -Text "$($abort.Category): $($abort.Message)"); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            break
        }
        if (-not $captured.Succeeded) {
            $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = (Protect-LogText -Text ("Device rejected '$($entry.Command)': $($captured.ErrorLine)" + (Get-RejectedCommandNote -ErrorLine ([string]$captured.ErrorLine) -Note @($Ctx.Profile.RejectedNotes)))); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            continue
        }
        $text = ConvertTo-NormalizedConfig -Text $captured.Output
        $lineCount = @(ConvertTo-LineArray -Text $text).Count
        if ($lineCount -lt 3) {
            $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = "Captured output of '$($entry.Command)' is empty or implausibly short ($lineCount lines); nothing was stored."; Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            continue
        }
        # Completeness: a cut-off capture must never become the new baseline. The platform file says how a complete
        # configuration is recognised (Backup.Complete: a fixed last line, a closed block in braces, or its size only) and
        # which lines a whole one always has (Backup.RequiredLines). Every platform is also checked for an implausible shrink
        # against the stored Current file (remove that file to accept a real, large reduction).
        $incomplete = ''
        $incompleteTail = 'If the configuration really shrank this much, delete the Current file for this device and run again.'
        $completeType = [string]$Ctx.Profile.CompleteType
        $completeValue = [string]$Ctx.Profile.CompleteValue
        if ($completeType -ceq 'BraceBlock') {
            # Blocks in braces (PAN-OS: 'show config running'). A text of that format has to end with the closing brace of
            # its outer block; a brace count that does not pair up is logged, not refused (a banner can cause it).
            $shape = Get-BraceBlockShape -Text $text -FirstLine $completeValue
            if ($shape.Known -and (-not $shape.EndsClosed)) {
                if ($completeValue.Length -gt 0) { $incomplete = "The captured '$($entry.Command)' starts with '$completeValue' but does not finish with the closing brace of that block, so it looks cut off." }
                else { $incomplete = "The captured '$($entry.Command)' does not finish with a closing brace at the start of a line, so it looks cut off." }
                $incompleteTail = 'Run the backup again. If it repeats, look at the session limits and the load of the device.'
                if (([string]$Ctx.Profile.CutOffHint).Length -gt 0) { $incompleteTail = [string]$Ctx.Profile.CutOffHint }
            }
            elseif ($shape.Known -and (-not $shape.Balanced)) {
                Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'BraceCountMismatch' -Message "The braces of the captured configuration do not pair up ($($shape.Opened) opened, $($shape.Closed) closed). It was stored all the same: a multi-line text such as a banner can cause this. Compare the file with the device if in doubt." -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
            }
            elseif (-not $shape.Known) {
                Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'ConfigShapeUnknown' -Message "The captured configuration does not start with '$completeValue' within its first lines (another output format?), so only its size was checked for completeness." -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
            }
        }
        elseif ($completeType -ceq 'LastLine') {
            $tailLines = @(@(ConvertTo-LineArray -Text $text) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Last 3)
            if (@($tailLines | Where-Object { ([string]$_).Trim() -ceq $completeValue }).Count -eq 0) {
                $incomplete = "The captured '$($entry.Command)' does not finish with the '$completeValue' line, so it looks cut off."
                if (([string]$Ctx.Profile.CutOffHint).Length -gt 0) { $incompleteTail = [string]$Ctx.Profile.CutOffHint }
            }
        }
        if ($incomplete.Length -eq 0) {
            # A whole configuration always has these lines (IOS / IOS-XE: the hostname line). A text of a few lines that
            # passes the check above and lacks one is what a login without full rights is shown; it must not become the stored copy.
            $configLines = @(ConvertTo-LineArray -Text $text)
            foreach ($requiredPattern in @($Ctx.Profile.RequiredLines)) {
                if ([string]::IsNullOrEmpty([string]$requiredPattern)) { continue }
                $requiredRegex = [regex]::new([string]$requiredPattern, [System.Text.RegularExpressions.RegexOptions]::None, [timespan]::FromSeconds(2))
                $found = $false
                try { foreach ($configLine in $configLines) { if ($requiredRegex.IsMatch([string]$configLine)) { $found = $true; break } } }
                catch [System.Text.RegularExpressions.RegexMatchTimeoutException] { $found = $false }
                if ($found) { continue }
                # 'hostname' for '^hostname\s': the word the pattern starts with reads better than the pattern
                $requiredWord = [regex]::Match([string]$requiredPattern, '^\^?([A-Za-z][A-Za-z0-9-]*)').Groups[1].Value
                if ($requiredWord.Length -gt 0) { $incomplete = "The captured '$($entry.Command)' has no $requiredWord line, so it is not a whole configuration." }
                else { $incomplete = "The captured '$($entry.Command)' has no line that matches '$requiredPattern', so it is not a whole configuration." }
                $incompleteTail = 'Run the backup again. If it repeats, look at what the device answers to that command for this login.'
                if (([string]$Ctx.Profile.MissingLineHint).Length -gt 0) { $incompleteTail = [string]$Ctx.Profile.MissingLineHint }
                break
            }
        }
        if ($incomplete.Length -eq 0) {
            $priorPath = Join-SafePath -Root ([string]$paths['BackupRoot']) -Child @($Ctx.FolderName, 'Current', "$kind-config.txt")
            if ([System.IO.File]::Exists($priorPath)) {
                $priorLength = [System.IO.FileInfo]::new($priorPath).Length
                if (($priorLength -gt 2000) -and ([long]$text.Length -lt [long]($priorLength / 2))) {
                    $incomplete = "The captured '$($entry.Command)' is less than half the size of the stored copy ($($text.Length) characters vs $priorLength bytes on disk), so it looks cut off."
                }
            }
        }
        if ($incomplete.Length -gt 0) {
            $incompleteFailure = $true
            $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = "$incomplete Nothing was stored; any earlier backup is unchanged. $incompleteTail"; Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            continue
        }
        try {
            $saved = Save-ConfigBackup -BackupRoot ([string]$paths['BackupRoot']) -DeviceName $Ctx.FolderName -Kind $kind -ConfigText $text -FileStamp $FileStamp -IgnorePattern $Ctx.Profile.DiffIgnorePatterns -Context ([int]$diffSettings['ContextLines']) -MaxEditDistance ([int]$diffSettings['MaxEditDistance'])
            $items.Add([pscustomobject]@{ Kind = $kind; Status = $saved.Status; Command = $entry.Command; Message = ''; Added = $saved.Added; Removed = $saved.Removed; DiffText = $saved.DiffText; Truncated = $saved.Truncated })
            foreach ($candidate in @($saved.CurrentPath, $saved.ArchivePath, $saved.DiffPath)) { if (-not [string]::IsNullOrEmpty($candidate)) { $files.Add($candidate) } }
        }
        catch {
            $timedOut = $_.Exception
            while (($null -ne $timedOut) -and ($timedOut -isnot [System.Text.RegularExpressions.RegexMatchTimeoutException])) { $timedOut = $timedOut.InnerException }
            if ($null -ne $timedOut) {
                # a pattern of DiffIgnorePatterns that could not finish on a line: nothing was compared, nothing was written
                $patternFailure = $true
                $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = "The comparison with the stored copy was not finished: the DiffIgnorePatterns pattern '$([string]$timedOut.Pattern)' took longer than 2 seconds on one line. Nothing was stored; the earlier backup is unchanged."; Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            } else {
                $localFailure = $true
                $items.Add([pscustomobject]@{ Kind = $kind; Status = 'Failed'; Command = $entry.Command; Message = "Local write failed: $($_.Exception.Message)"; Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            }
        }
    }
    $statuses = @($items | ForEach-Object { $_.Status })
    $changeDetected = ($statuses -contains 'Changed')   # a first backup has nothing to compare with: it is not a change (and does not alert)
    $overall = 'Unchanged'
    if ($statuses -contains 'Failed') { $overall = 'Failed' }
    elseif ($statuses -contains 'Changed') { $overall = 'Changed' }
    elseif ($statuses -contains 'FirstBackup') { $overall = 'FirstBackup' }
    $messages = @($items | Where-Object { $_.Status -eq 'Failed' } | ForEach-Object { $_.Message })
    if ($messages.Count -eq 0) { $messages = @($items | ForEach-Object { '{0}: {1}' -f $_.Kind, $_.Status }) }
    if (-not [string]::IsNullOrEmpty([string]$Ctx.PreviousFolder)) {
        $messages = @($messages) + "Hostname changed from '$($Ctx.PreviousFolder)' to '$($Ctx.FolderName)': compared with the last backup under the old name (that folder is kept and no longer updated)."
    }
    if (-not [string]::IsNullOrEmpty([string]$Ctx.FolderNote)) { $messages = @($messages) + [string]$Ctx.FolderNote }
    if ([string]::IsNullOrEmpty([string]$Ctx.PreviousFolder) -and (-not [string]::IsNullOrEmpty([string]$Ctx.TakenOverFrom))) {
        $messages = @($messages) + "Folder '$($Ctx.FolderName)' was last used by '$($Ctx.TakenOverFrom)', which now has another hostname: this backup was compared with the last backup that switch stored under the name."
    }
    if ((-not [string]::IsNullOrEmpty([string]$Ctx.PreviousFolder)) -or (-not [string]::IsNullOrEmpty([string]$Ctx.TakenOverFrom))) {
        # Once the running-config has been stored, the owner record no longer has to remember what it was compared with.
        # (A startup-config that keeps failing must not keep the note alive; a saved startup-config alone must not clear it.)
        if (@($items | Where-Object { ([string]$_.Kind -eq 'running') -and ($_.Status -in @('Changed', 'Unchanged', 'FirstBackup')) }).Count -gt 0) {
            try { Clear-FolderOwnerNote -Ctx $Ctx -Settings $Settings }
            catch { Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'OwnerNoteNotCleared' -Message "The comparison note in owner.json could not be cleared: $($_.Exception.Message)" -DeviceName $Ctx.Device.Name }
        }
    }
    # When this switch was last backed up successfully, changed or not (Current is rewritten only when the config changes).
    $runningItem = @($items | Where-Object { ([string]$_.Kind -eq 'running') -and ($_.Status -in @('Changed', 'Unchanged', 'FirstBackup')) } | Select-Object -First 1)
    if ($runningItem.Count -gt 0) {
        try {
            $lastPath = Join-SafePath -Root ([string]$paths['BackupRoot']) -Child @($Ctx.FolderName, 'last-backup.json')
            $lastRecord = [ordered]@{ Device = [string]$Ctx.Device.Name; Folder = [string]$Ctx.FolderName; CheckedUtc = [datetime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture); Status = [string]$runningItem[0].Status; FileStamp = $FileStamp; Platform = [string]$Ctx.Device.VendorProfile }
            Write-TextFile -Path $lastPath -Content (ConvertTo-Json -InputObject ([pscustomobject]$lastRecord) -Depth 3) -Atomic
        }
        catch { Add-LogEntry -Buffer $Ctx.Log -Level 'WARN' -EventName 'LastBackupNotRecorded' -Message "last-backup.json could not be written: $($_.Exception.Message)" -DeviceName $Ctx.Device.Name }
    }
    if (@($items | Where-Object { $_.Truncated -eq $true }).Count -gt 0) {
        $messages = @($messages) + 'Diff truncated: the edit distance exceeded Diff.MaxEditDistance, so the stored diff lists the changed region as fully removed and re-added (the stored configs are complete).'
    }
    $category = ''
    if ($overall -eq 'Failed') { $category = if ($localFailure) { 'LocalIO' } elseif ($patternFailure) { 'Pattern' } elseif ($incompleteFailure) { 'Incomplete' } else { 'DeviceError' } }
    if ($null -ne $abort) {
        $Ctx.Abort = $abort
        $overall = $abort.Status
        $category = $abort.Category
    }
    $diffText = (@($items | Where-Object { -not [string]::IsNullOrEmpty($_.DiffText) } | ForEach-Object { $_.DiffText }) -join "`n")
    return [pscustomobject]@{
        Status         = $overall
        Message        = ($messages -join ' | ')
        ErrorCategory  = $category
        Added          = [int](@($items | Measure-Object -Property Added -Sum).Sum)
        Removed        = [int](@($items | Measure-Object -Property Removed -Sum).Sum)
        DiffText       = $diffText
        Files          = $files.ToArray()
        Items          = $items.ToArray()
        Summary        = $null
        ChangeDetected = $changeDetected
    }
}

function Invoke-CliActivity {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)]$Activity,
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )
    $builder = [System.Text.StringBuilder]::new()
    $items = [System.Collections.Generic.List[object]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    $total = @($Plan.Commands).Count
    $completed = 0
    $abort = $null
    [void]$builder.Append("Device: $($Ctx.Device.Name) ($($Ctx.Device.Address)) | Profile: $($Ctx.Device.VendorProfile) | Activity: $($Activity.Name) | Collected (UTC): $FileStamp`n`n")
    foreach ($entry in @($Plan.Commands)) {
        try {
            # Role 'Cli' accepts literal show commands, and the exact extra commands of the platform file, only (defence in depth on top of the gate).
            if ((-not [regex]::IsMatch([string]$entry.Command, '^show\s', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) -and (@($Ctx.Profile.ExtraReadOnlyCommands) -cnotcontains [string]$entry.Command)) {
                throw (New-PolicyException -Kind 'PolicyBlock' -Message "BlockedByReadOnlyPolicy [CliShowOnly]: '$($entry.Command)' is not a literal show command." -Command ([string]$entry.Command) -Rule 'CliShowOnly')
            }
            $captured = Invoke-DeviceCommand -Ctx $Ctx -Command $entry.Command -TimeoutSeconds $TimeoutSeconds -ActivityName $Activity.Name
        }
        catch {
            $abort = Resolve-ExceptionOutcome -Exception $_.Exception
            Add-LogEntry -Buffer $Ctx.Log -Level 'ERROR' -EventName 'CommandAborted' -Message "$($abort.Category): $($abort.Message)" -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
            [void]$builder.Append("===== $($entry.Command) =====`n[NOT COMPLETED] $($abort.Category): $(Protect-LogText -Text $abort.Message)`n`n")
            $items.Add([pscustomobject]@{ Kind = 'cli'; Status = 'Failed'; Command = $entry.Command; Message = (Protect-LogText -Text "$($abort.Category): $($abort.Message)"); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            break
        }
        $completed++
        [void]$builder.Append("===== $($entry.Command) =====`n").Append($captured.Output).Append("`n`n")
        $items.Add([pscustomobject]@{ Kind = 'cli'; Status = $(if ($captured.Succeeded) { 'Succeeded' } else { 'Failed' }); Command = $entry.Command; Message = (Protect-LogText -Text ([string]$captured.ErrorLine)); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
        if (-not $captured.Succeeded) { $failed.Add("'$($entry.Command)': $($captured.ErrorLine)") }
    }
    $status = 'Succeeded'
    $message = "$total command(s) collected."
    $category = ''
    if ($total -eq 0) { $status = 'Failed'; $category = 'NoCommand'; $message = 'No command is defined for this platform in this job, so nothing was collected.' }
    $files = @()
    $writeError = ''
    try {
        $path = Join-SafePath -Root ([string]$Settings['Paths']['OutputRoot']) -Child @($Ctx.FolderName, $Activity.Name, "$FileStamp.txt")
        Write-TextFile -Path $path -Content (ConvertTo-NormalizedConfig -Text $builder.ToString())
        $files = @($path)
    }
    catch {
        $status = 'Failed'
        $category = 'LocalIO'
        $writeError = $_.Exception.Message
        $message = "Local write failed: $writeError"
    }
    if (($status -eq 'Succeeded') -and ($failed.Count -gt 0)) {
        $status = 'Failed'
        $category = 'DeviceError'
        $message = "$($failed.Count) of $total command(s) returned device errors: " + ($failed -join ' | ')
    }
    if ($null -ne $abort) {
        $Ctx.Abort = $abort
        $status = $abort.Status
        $category = $abort.Category
        $message = "$($abort.Message) ($completed of $total command(s) completed" + $(if ($files.Count -gt 0) { '; partial output saved)' } else { ')' })
        if ($writeError.Length -gt 0) { $message += " Local write also failed: $writeError" }
    }
    return [pscustomobject]@{ Status = $status; Message = $message; ErrorCategory = $category; Added = 0; Removed = 0; DiffText = ''; Files = $files; Items = $items.ToArray(); Summary = $null; ChangeDetected = $false }
}

function Invoke-ReportActivity {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)]$Activity,
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )
    $outputs = @{}
    $items = [System.Collections.Generic.List[object]]::new()
    $failed = [System.Collections.Generic.List[string]]::new()
    $files = [System.Collections.Generic.List[string]]::new()
    $localFailure = $false
    $abort = $null
    foreach ($entry in @($Plan.Commands)) {
        $itemName = ([string]$entry.Role).Substring('Report:'.Length)
        try {
            $captured = Invoke-DeviceCommand -Ctx $Ctx -Command $entry.Command -TimeoutSeconds $TimeoutSeconds -ActivityName $Activity.Name
        }
        catch {
            $abort = Resolve-ExceptionOutcome -Exception $_.Exception
            Add-LogEntry -Buffer $Ctx.Log -Level 'ERROR' -EventName 'CommandAborted' -Message "$($abort.Category): $($abort.Message)" -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
            $items.Add([pscustomobject]@{ Kind = $itemName; Status = 'Failed'; Command = $entry.Command; Message = (Protect-LogText -Text "$($abort.Category): $($abort.Message)"); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
            break
        }
        if (-not $outputs.ContainsKey($itemName)) { $outputs[$itemName] = [System.Collections.Generic.List[object]]::new() }
        $outputs[$itemName].Add([pscustomobject]@{ Command = $entry.Command; Output = $captured.Output; Succeeded = $captured.Succeeded })
        $items.Add([pscustomobject]@{ Kind = $itemName; Status = $(if ($captured.Succeeded) { 'Succeeded' } else { 'Failed' }); Command = $entry.Command; Message = (Protect-LogText -Text ([string]$captured.ErrorLine)); Added = 0; Removed = 0; DiffText = ''; Truncated = $false })
        if (-not $captured.Succeeded) { $failed.Add("$itemName '$($entry.Command)': $($captured.ErrorLine)") }
    }
    foreach ($itemName in @($outputs.Keys)) {
        $builder = [System.Text.StringBuilder]::new()
        foreach ($entry in $outputs[$itemName]) { [void]$builder.Append("===== $($entry.Command) =====`n").Append($entry.Output).Append("`n`n") }
        try {
            $path = Join-SafePath -Root ([string]$Settings['Paths']['OutputRoot']) -Child @($Ctx.FolderName, $Activity.Name, "${FileStamp}_$itemName.txt")
            Write-TextFile -Path $path -Content (ConvertTo-NormalizedConfig -Text $builder.ToString())
            $files.Add($path)
        }
        catch { $localFailure = $true; $failed.Add("write $itemName`: $($_.Exception.Message)") }
    }
    $summary = Get-ReportSummary -Output $outputs
    # The numbers of the summary are read from Cisco output. A platform whose file does not ask for that (ReportSummary) gets
    # none; the collected output itself is in the report files.
    if ([string]$Ctx.Profile.ReportSummary -cne 'Cisco') { foreach ($summaryKey in @($summary.Keys)) { $summary[$summaryKey] = '' } }
    $status = 'Succeeded'
    $category = ''
    $message = "$(@($outputs.Keys).Count) report item(s) collected."
    if (@($Plan.MissingReportItems).Count -gt 0) { $message += " Not defined for this profile: $(@($Plan.MissingReportItems) -join ', ')." }
    # A job none of whose items is defined for this platform asked the device nothing: that is a failure, not a success
    # with nothing in it (as for a command job without a command for the platform).
    if (@($Plan.Commands).Count -eq 0) { $status = 'Failed'; $category = 'NoCommand'; $message = "None of the report items of this job is defined for this platform ($(@($Plan.MissingReportItems) -join ', ')), so nothing was collected." }
    if ($failed.Count -gt 0) {
        $status = 'Failed'
        $category = if ($localFailure) { 'LocalIO' } else { 'DeviceError' }
        $message = "$($failed.Count) problem(s): " + ($failed -join ' | ')
    }
    if ($null -ne $abort) {
        $Ctx.Abort = $abort
        $status = $abort.Status
        $category = $abort.Category
        $message = "$($abort.Message) (partial report: $(@($outputs.Keys).Count) item(s) collected before the abort)"
    }
    return [pscustomobject]@{ Status = $status; Message = $message; ErrorCategory = $category; Added = 0; Removed = 0; DiffText = ''; Files = $files.ToArray(); Items = $items.ToArray(); Summary = $summary; ChangeDetected = $false }
}

function Invoke-DeviceActivity {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Ctx,
        [Parameter(Mandatory = $true)]$Activity,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp
    )
    $startedUtc = [datetime]::UtcNow
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $Ctx.Abort = $null
    $plan = Get-ActivityCommandPlan -Activity $Activity -Profile $Ctx.Profile
    $timeout = if ($Activity.CommandTimeoutSeconds -gt 0) { [int]$Activity.CommandTimeoutSeconds } else { [int]$Settings['Throttle']['CommandTimeoutSeconds'] }
    Add-LogEntry -Buffer $Ctx.Log -Level 'INFO' -EventName 'ActivityStart' -Message "Starting $($Activity.Type) ($(@($plan.Commands).Count) command(s))." -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
    if ($Activity.Type -eq 'Device.Backup.RunningConfig') {
        $outcome = Invoke-BackupActivity -Ctx $Ctx -Activity $Activity -Plan $plan -Settings $Settings -FileStamp $FileStamp -TimeoutSeconds $timeout
    }
    elseif ($Activity.Type -eq 'Device.CLI.ReadOnlyCommands') {
        $outcome = Invoke-CliActivity -Ctx $Ctx -Activity $Activity -Plan $plan -Settings $Settings -FileStamp $FileStamp -TimeoutSeconds $timeout
    }
    elseif ($Activity.Type -eq 'Device.Report') {
        $outcome = Invoke-ReportActivity -Ctx $Ctx -Activity $Activity -Plan $plan -Settings $Settings -FileStamp $FileStamp -TimeoutSeconds $timeout
    }
    else { throw "Unsupported activity type '$($Activity.Type)'." }
    $level = if ($outcome.Status -in @('Failed', 'BlockedByReadOnlyPolicy')) { 'ERROR' } else { 'INFO' }
    Add-LogEntry -Buffer $Ctx.Log -Level $level -EventName 'ActivityEnd' -Message "$($outcome.Status): $($outcome.Message)" -DeviceName $Ctx.Device.Name -ActivityName $Activity.Name
    $property = @{
        Added = $outcome.Added; Removed = $outcome.Removed; DiffText = $outcome.DiffText; Files = $outcome.Files; Items = $outcome.Items
        Summary = $outcome.Summary; ChangeDetected = [bool]$outcome.ChangeDetected; Folder = [string]$Ctx.FolderName
    }
    if ($null -ne $Ctx.Abort) {
        $property['BlockedCommand'] = [string]$Ctx.Abort.Command
        $property['BlockedRule'] = [string]$Ctx.Abort.Rule
    }
    return (New-ActivityResult -Device $Ctx.Device -Activity $Activity -Status $outcome.Status -Message $outcome.Message -ErrorCategory $outcome.ErrorCategory -StartedUtc $startedUtc -DurationSeconds $watch.Elapsed.TotalSeconds -Property $property)
}

function Get-LoginGateState {
    # Pure. Lockout guard (Security.AuthFailureLimit): what one worker may do with a saved login that several switches share.
    #   Go    a switch accepted the login in this run, the guard is off (Limit 0), or the login is not shared: log in.
    #   Skip  Limit switches refused the login and none accepted it: send no login.
    #   Turn  no verdict yet, and fewer than (Limit - refusals) switches ahead in the queue are still at their login step: log in.
    #   Wait  no verdict yet, and the switches ahead in the queue have to finish their login step first.
    # AuthKey holds 'ok:<login>' (accepted), 'no:<login>:<device>' (refused) and 'done:<login>:<device>' (login step over, whatever
    # the outcome). Queue is the order in which the switches that share the login take their turn. While there is no verdict, at
    # most (Limit - refusals) logins are in flight, so one saved login can never be refused by more than Limit switches in a run.
    # A switch that gives no answer (unreachable, untrusted key) holds its place only until its connection attempt ends.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$AuthKey,
        [Parameter(Mandatory = $true)][string]$CredentialName,
        [Parameter(Mandatory = $true)][string]$DeviceName,
        [Parameter(Mandatory = $true)][int]$Limit,
        [AllowEmptyCollection()][string[]]$Queue = @()
    )
    $refusedBy = [System.Collections.Generic.List[string]]::new()
    if ($Limit -lt 1) { return [pscustomobject]@{ Action = 'Go'; Reason = 'GuardOff'; RefusedBy = $refusedBy.ToArray() } }
    $acceptedKey = 'ok:' + $CredentialName
    $refusedPrefix = 'no:' + $CredentialName + ':'
    $donePrefix = 'done:' + $CredentialName + ':'
    $accepted = $false
    $done = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $AuthKey) {
        $text = [string]$key
        if ($text -ieq $acceptedKey) { $accepted = $true }
        elseif ($text.StartsWith($refusedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { $refusedBy.Add($text.Substring($refusedPrefix.Length)) }
        elseif ($text.StartsWith($donePrefix, [System.StringComparison]::OrdinalIgnoreCase)) { [void]$done.Add($text.Substring($donePrefix.Length)) }
    }
    $refusedBy.Sort([System.StringComparer]::OrdinalIgnoreCase)
    if ($accepted) { return [pscustomobject]@{ Action = 'Go'; Reason = 'Accepted'; RefusedBy = $refusedBy.ToArray() } }
    if ($refusedBy.Count -ge $Limit) { return [pscustomobject]@{ Action = 'Skip'; Reason = 'Refused'; RefusedBy = $refusedBy.ToArray() } }
    $position = -1
    for ($index = 0; $index -lt $Queue.Count; $index++) {
        if ([string]$Queue[$index] -ieq $DeviceName) { $position = $index; break }
    }
    if (($Queue.Count -lt 2) -or ($position -lt 0)) { return [pscustomobject]@{ Action = 'Go'; Reason = 'NotShared'; RefusedBy = $refusedBy.ToArray() } }
    $aheadPending = 0
    for ($index = 0; $index -lt $position; $index++) {
        if (-not $done.Contains([string]$Queue[$index])) { $aheadPending++ }
    }
    if ($aheadPending -lt ($Limit - $refusedBy.Count)) { return [pscustomobject]@{ Action = 'Turn'; Reason = 'Turn'; RefusedBy = $refusedBy.ToArray() } }
    return [pscustomobject]@{ Action = 'Wait'; Reason = 'Queue'; RefusedBy = $refusedBy.ToArray() }
}

function Invoke-DeviceWork {
    # One SSH session per device runs every runnable activity. Always returns exactly one object: { Device, Results[], Log[] }.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Device,
        [Parameter(Mandatory = $true)]$Profile,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Activity,
        [AllowNull()]$Credential,
        [AllowNull()][System.Security.SecureString]$EnableSecret,
        [AllowEmptyString()][string]$SecretFailure = '',
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [Parameter(Mandatory = $true)][bool]$TrustNewHostKeys
    )
    $ctx = New-DeviceContext -Device $Device -Profile $Profile -Settings $Settings
    $results = [System.Collections.Generic.List[object]]::new()
    try {
        $sessionOutcome = $null
        if (-not [string]::IsNullOrEmpty($SecretFailure)) {
            $sessionOutcome = [pscustomobject]@{ Status = 'Failed'; Category = 'Secret'; Message = "Vault lookup failed: $SecretFailure"; Command = ''; Rule = '' }
        }
        elseif (($Credential -isnot [System.Management.Automation.PSCredential]) -or [string]::IsNullOrEmpty([string]$Credential.UserName)) {
            $sessionOutcome = [pscustomobject]@{ Status = 'Failed'; Category = 'Secret'; Message = 'No usable credential was resolved for this device.'; Command = ''; Rule = '' }
        }
        else {
            # Lockout guard (Security.AuthFailureLimit): Get-LoginGateState decides whether this switch may log in now, has to wait
            # for the switches ahead of it, or must not log in at all. The tables are process-wide (created by the parent).
            $authState = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.AuthState')
            $loginGate = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.LoginGate')
            $authLimit = 0
            if ($Settings['Security'] -is [System.Collections.IDictionary]) { [void][int]::TryParse([string]$Settings['Security']['AuthFailureLimit'], [ref]$authLimit) }
            $credentialKey = [string]$Device.CredentialSecretName
            $gateQueue = [string[]]@()
            $gateWaitLimit = 0
            if (($loginGate -is [System.Collections.IDictionary]) -and ($loginGate['Queues'] -is [System.Collections.IDictionary]) -and $loginGate['Queues'].ContainsKey($credentialKey)) {
                $gateQueue = [string[]]@($loginGate['Queues'][$credentialKey])
                [void][int]::TryParse([string]$loginGate['WaitSeconds'][$credentialKey], [ref]$gateWaitLimit)
            }
            $gate = [pscustomobject]@{ Action = 'Go'; Reason = 'NoTable'; RefusedBy = @() }
            $gateTimedOut = $false
            $gateWatch = [System.Diagnostics.Stopwatch]::StartNew()
            if (($null -ne $authState) -and ($authLimit -gt 0)) {
                while ($true) {
                    $gate = Get-LoginGateState -AuthKey ([string[]]@($authState.Keys)) -CredentialName $credentialKey -DeviceName ([string]$Device.Name) -Limit $authLimit -Queue $gateQueue
                    if ($gate.Action -ne 'Wait') { break }
                    if ($gateWatch.Elapsed.TotalSeconds -ge $gateWaitLimit) { $gateTimedOut = $true; break }
                    Start-Sleep -Milliseconds 200
                }
            }
            $gateWaited = [Math]::Round($gateWatch.Elapsed.TotalSeconds, 1)
            # Waiting for other switches' login step does not count against this switch's own time limit.
            $ctx.Watch.Restart()
            try {
                if ($gateTimedOut) {
                    # Fail closed: without a verdict no login is sent.
                    $sessionOutcome = [pscustomobject]@{ Status = 'Failed'; Category = 'LoginSkipped'; Message = "Not attempted: the login check of the saved login '$credentialKey' on other switches did not finish within $gateWaitLimit s, so no login was sent to this switch (this protects the account from being locked)."; Command = ''; Rule = '' }
                    Add-LogEntry -Buffer $ctx.Log -Level 'WARN' -EventName 'LoginSkipped' -Message $sessionOutcome.Message -DeviceName $Device.Name
                }
                elseif ($gate.Action -eq 'Skip') {
                    $sessionOutcome = [pscustomobject]@{ Status = 'Failed'; Category = 'LoginSkipped'; Message = "Not attempted: the saved login '$credentialKey' was refused by $(@($gate.RefusedBy) -join ', ') and accepted by no switch in this run, so no login was sent to this switch (this protects the account from being locked)."; Command = ''; Rule = '' }
                    Add-LogEntry -Buffer $ctx.Log -Level 'WARN' -EventName 'LoginSkipped' -Message $sessionOutcome.Message -DeviceName $Device.Name
                }
                else {
                    if ($gateWaited -ge 1) { Add-LogEntry -Buffer $ctx.Log -Level 'INFO' -EventName 'LoginGateWait' -Message "Waited $gateWaited s for the login check of the saved login '$credentialKey' on other switches." -DeviceName $Device.Name }
                    try {
                        Open-DeviceSession -Ctx $ctx -Credential $Credential -EnableSecret $EnableSecret -TrustNewHostKeys $TrustNewHostKeys -Settings $Settings
                    }
                    catch {
                        $outcome = Resolve-ExceptionOutcome -Exception $_.Exception
                        $ctx.SkipExit = $true   # never type into a session that failed to open cleanly (pager / password prompt / unknown mode)
                        $sessionOutcome = $outcome
                        Add-LogEntry -Buffer $ctx.Log -Level 'ERROR' -EventName 'SessionOpenFailed' -Message "$($outcome.Category): $($outcome.Message)" -DeviceName $Device.Name
                        # An SSH login refusal (no session was established; a failed 'enable' does not count) is recorded for the lockout guard.
                        if (($outcome.Category -eq 'Authentication') -and ($null -eq $ctx.Session) -and ($null -ne $authState)) {
                            [void]$authState.TryAdd('no:' + $credentialKey + ':' + [string]$Device.Name, '1')
                        }
                    }
                }
            }
            finally {
                # This switch's login step is over (accepted, refused, no answer or skipped): the next switch in the queue may go.
                if ($null -ne $authState) { [void]$authState.TryAdd('done:' + $credentialKey + ':' + [string]$Device.Name, '1') }
            }
        }
        if ($null -ne $sessionOutcome) {
            foreach ($entry in $Activity) {
                $results.Add((New-ActivityResult -Device $Device -Activity $entry -Status $sessionOutcome.Status -Message $sessionOutcome.Message -ErrorCategory $sessionOutcome.Category -Property @{ BlockedCommand = [string]$sessionOutcome.Command; BlockedRule = [string]$sessionOutcome.Rule }))
            }
        }
        else {
            $abort = $null
            foreach ($entry in $Activity) {
                if ($null -ne $abort) {
                    $results.Add((New-ActivityResult -Device $Device -Activity $entry -Status 'Failed' -Message "Skipped: the SSH session was aborted earlier in this run ($($abort.Category))." -ErrorCategory $abort.Category))
                    continue
                }
                $startedUtc = [datetime]::UtcNow
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $activityResult = Invoke-DeviceActivity -Ctx $ctx -Activity $entry -Settings $Settings -FileStamp $FileStamp
                    $results.Add($activityResult)
                    if ($null -ne $ctx.Abort) {
                        $pendingAbort = $ctx.Abort
                        $ctx.Abort = $null
                        if ($pendingAbort.Fatal) { $abort = $pendingAbort; $ctx.SkipExit = $true }
                    }
                }
                catch {
                    $outcome = Resolve-ExceptionOutcome -Exception $_.Exception
                    Add-LogEntry -Buffer $ctx.Log -Level 'ERROR' -EventName 'ActivityAborted' -Message "$($outcome.Category): $($outcome.Message)" -DeviceName $Device.Name -ActivityName $entry.Name
                    $results.Add((New-ActivityResult -Device $Device -Activity $entry -Status $outcome.Status -Message $outcome.Message -ErrorCategory $outcome.Category -StartedUtc $startedUtc -DurationSeconds $watch.Elapsed.TotalSeconds -Property @{ BlockedCommand = [string]$outcome.Command; BlockedRule = [string]$outcome.Rule }))
                    if ($outcome.Fatal) { $abort = $outcome; $ctx.SkipExit = $true }
                }
            }
            # Fail-closed 'exit': it is typed only when the session opened cleanly and every activity finished without a fatal abort.
            if ($null -eq $abort) { $ctx.SkipExit = $false }
        }
    }
    finally {
        Close-DeviceSession -Ctx $ctx
    }
    # Durable per-device record, written the moment this device finishes (a Ctrl+C, reboot or pipeline timeout later in the run cannot
    # lose it). The parent deletes these files after a run completes normally, so leftovers in <LogRoot>\partial mark an interrupted run.
    try {
        $partialDirectory = Join-SafePath -Root ([string]$Settings['Paths']['LogRoot']) -Child @('partial')
        $partialPath = Join-SafePath -Root $partialDirectory -Child @("$FileStamp-$([string]$Device.Name).json")
        $partialRows = @($results.ToArray() | ForEach-Object { [pscustomobject]@{ Device = [string]$_.Device; Folder = [string]$_.Folder; Activity = [string]$_.Activity; Status = [string]$_.Status; ErrorCategory = [string]$_.ErrorCategory; Message = [string]$_.Message } })
        $partialJson = ConvertTo-Json -InputObject ([pscustomobject]@{ Device = [string]$Device.Name; FileStamp = $FileStamp; Results = $partialRows; Log = @($ctx.Log.ToArray()) }) -Depth 6
        Write-TextFile -Path $partialPath -Content $partialJson -Atomic
    }
    catch { Add-LogEntry -Buffer $ctx.Log -Level 'WARN' -EventName 'PartialWriteFailed' -Message "Could not write the per-device record: $($_.Exception.Message)" -DeviceName $Device.Name }
    return [pscustomobject]@{ Device = $Device.Name; Results = $results.ToArray(); Log = $ctx.Log.ToArray() }
}

$script:WorkerFunctionNames = @(
    'ConvertTo-CleanText', 'ConvertTo-NormalizedConfig', 'Get-ErrorCategory', 'Initialize-Directory', 'Write-TextFile', 'Join-SafePath',
    'Protect-LogText', 'Add-LogEntry',
    'Get-ReadOnlyPolicyData', 'New-PolicyVerdict', 'New-PolicyException', 'Split-CommandPipe', 'Test-ReadOnlyCommand',
    'Get-ActivityCommandPlan',
    'Test-ShellPager', 'Send-ShellLine', 'Send-EnableSecret', 'Read-ShellUntil', 'Get-PromptHostname', 'Skip-CommandEcho', 'Add-CommandTimeEntry', 'Invoke-DeviceCommand',
    'Open-DeviceSession', 'Close-DeviceSession', 'New-DeviceContext', 'Read-FolderOwner', 'Confirm-FolderOwner', 'Clear-FolderOwnerNote',
    'ConvertTo-LineArray', 'Remove-IgnoredLine', 'Get-DiffOp', 'ConvertTo-UnifiedDiff', 'Compare-ConfigText',
    'Get-FileStamp', 'Save-ConfigBackup',
    'Assert-ShellLineSafe', 'Get-ErrorHint', 'Get-RejectedCommandNote', 'Get-BraceBlockShape', 'New-ActivityResult', 'Resolve-ExceptionOutcome', 'Get-ReportSummary',
    'Invoke-BackupActivity', 'Invoke-CliActivity', 'Invoke-ReportActivity', 'Invoke-DeviceActivity', 'Get-LoginGateState', 'Invoke-DeviceWork'
)

function Get-WorkerBootstrap {
    # Builds one text blob that re-creates every worker function inside a ForEach-Object -Parallel runspace.
    # Fails fast if any marshalled function depends on script-scope state (which does not exist in the worker).
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $builder = [System.Text.StringBuilder]::new()
    $offenders = [System.Collections.Generic.List[string]]::new()
    $scopePattern = '(?i)\$\{?(?:script|global):'
    foreach ($name in $script:WorkerFunctionNames) {
        $command = Get-Command -Name $name -CommandType Function -ErrorAction Stop
        $definition = [string]$command.Definition
        if ([regex]::IsMatch($definition, $scopePattern)) { $offenders.Add($name) }
        [void]$builder.Append("function $name {`n").Append($definition).Append("`n}`n")
    }
    if ($offenders.Count -gt 0) { throw "Worker functions reference script-scope state and cannot be marshalled: $($offenders -join ', ')" }
    $text = $builder.ToString()
    [void][scriptblock]::Create($text)
    return $text
}

#endregion 12 Activities and per-device worker

#region 13 Run planning, parallel orchestration and result aggregation (parent process only)

function Resolve-RunPlan {
    # Selects activities and devices, resolves profiles, statically pre-flights every command and splits each device's
    # activities into runnable ones and BlockedByReadOnlyPolicy ones. Blocked work never reaches a network socket.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Inventory,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Activity,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Settings,
        [Parameter(Mandatory = $true)][string[]]$ActivityName,
        [AllowNull()][string[]]$DeviceFilter,
        [AllowNull()][string[]]$GroupFilter,
        [AllowNull()][System.Collections.IDictionary]$OnlyPair
    )
    $selected = @($Activity | Where-Object { Test-NameMatch -Name $_.Name -Pattern $ActivityName })
    if ($selected.Count -eq 0) { throw "No activity in activities.json matches: $($ActivityName -join ', ')." }
    $devices = @(Select-InventoryDevice -Inventory $Inventory -DeviceFilter $DeviceFilter -GroupFilter $GroupFilter)
    if ($devices.Count -eq 0) {
        $filtersGiven = @(@($DeviceFilter) + @($GroupFilter) | Where-Object { $null -ne $_ }).Count
        if ($filtersGiven -eq 0) { throw 'inventory.json has no enabled device, so there is nothing to run on. Add a device in the menu (Manage-PSCatToolsDevices.ps1, option A), or finish the first-time setup.' }
        throw 'No enabled inventory device matches the supplied -DeviceFilter / -GroupFilter.'
    }

    $work = [System.Collections.Generic.List[object]]::new()
    $blockedResults = [System.Collections.Generic.List[object]]::new()
    $allRows = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $devices) {
        $targeted = [System.Collections.Generic.List[object]]::new()
        foreach ($candidate in $selected) {
            if (@(Select-ActivityDevice -Activity $candidate -Device @($device)).Count -eq 0) { continue }
            # -RetryFailed: only the activities that are outstanding for this device.
            if (($null -ne $OnlyPair) -and (-not (@($OnlyPair[[string]$device.Name]) -contains [string]$candidate.Name))) { continue }
            $targeted.Add($candidate)
        }
        if ($targeted.Count -eq 0) { continue }
        # A platform file of your own that is not approved, was changed or is not valid: this device fails here, before
        # anything about it is resolved and before any connection. Every other device goes on.
        $platformProblem = Get-PlatformUnusable -Vendor ([string]$device.VendorProfile)
        if ($null -ne $platformProblem) {
            $allRows.Add([pscustomobject]@{ Device = $device.Name; Vendor = $device.VendorProfile; Scope = '(platform)'; Role = 'Platform'; Command = ''; Allowed = $false; Rule = [string]$platformProblem.Category; Reason = [string]$platformProblem.Message })
            foreach ($entry in $targeted) {
                Write-ParentLog -Level 'ERROR' -EventName ([string]$platformProblem.Category) -Message "Not contacted: $([string]$platformProblem.Message)" -DeviceName $device.Name -ActivityName $entry.Name -Data @{ platform = [string]$device.VendorProfile }
                $blockedResults.Add((New-ActivityResult -Device $device -Activity $entry -Status 'Failed' -Message ([string]$platformProblem.Message) -ErrorCategory ([string]$platformProblem.Category)))
            }
            continue
        }
        $platformSource = ''
        foreach ($platformKey in @($script:PlatformTable.Keys)) { if ([string]$platformKey -ceq [string]$device.VendorProfile) { $platformSource = [string]$script:PlatformTable[$platformKey].Source } }
        $deviceProfile = $null
        $rows = @()
        try {
            $deviceProfile = Resolve-DeviceProfile -Device $device -Settings $Settings
            $rows = @(Get-PreflightRow -Device $device -Profile $deviceProfile -Activity $targeted.ToArray())
        }
        catch {
            # A platform that comes with the tool: a profile that cannot be built is a mistake in the settings, and the run
            # stops as it always did. A platform file of your own must never stop the run: its device fails by itself.
            if ($platformSource -cne 'Local') { throw }
            $profileText = "The profile of this device could not be built from its platform file (platforms.local, platform '$([string]$device.VendorProfile)') and its overrides: $($_.Exception.Message)"
            $allRows.Add([pscustomobject]@{ Device = $device.Name; Vendor = $device.VendorProfile; Scope = '(platform)'; Role = 'Platform'; Command = ''; Allowed = $false; Rule = 'PlatformInvalid'; Reason = $profileText })
            foreach ($entry in $targeted) {
                Write-ParentLog -Level 'ERROR' -EventName 'PlatformInvalid' -Message "Not contacted: $profileText" -DeviceName $device.Name -ActivityName $entry.Name -Data @{ platform = [string]$device.VendorProfile }
                $blockedResults.Add((New-ActivityResult -Device $device -Activity $entry -Status 'Failed' -Message $profileText -ErrorCategory 'PlatformInvalid'))
            }
            continue
        }
        foreach ($row in $rows) { $allRows.Add($row) }

        $sessionBlock = @($rows | Where-Object { ($_.Scope -eq '(session)') -and (-not $_.Allowed) } | Select-Object -First 1)
        $blockedByActivity = @{}
        foreach ($row in @($rows | Where-Object { ($_.Scope -ne '(session)') -and (-not $_.Allowed) })) {
            if (-not $blockedByActivity.ContainsKey($row.Scope)) { $blockedByActivity[$row.Scope] = $row }
        }
        $runnable = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $targeted) {
            $blockRow = $null
            if ($sessionBlock.Count -gt 0) { $blockRow = $sessionBlock[0] }
            elseif ($blockedByActivity.ContainsKey($entry.Name)) { $blockRow = $blockedByActivity[$entry.Name] }
            if ($null -ne $blockRow) {
                Write-ParentLog -Level 'ERROR' -EventName 'PreflightBlock' -Message "Blocked by read-only policy before connecting ($($blockRow.Rule)): $($blockRow.Reason)" -DeviceName $device.Name -ActivityName $entry.Name -Data @{ command = $blockRow.Command; rule = $blockRow.Rule }
                $blockedResults.Add((New-ActivityResult -Device $device -Activity $entry -Status 'BlockedByReadOnlyPolicy' -Message "Pre-flight: command '$($blockRow.Command)' blocked ($($blockRow.Rule)): $($blockRow.Reason)" -ErrorCategory 'PolicyBlock' -Property @{ BlockedCommand = [string]$blockRow.Command; BlockedRule = [string]$blockRow.Rule }))
                continue
            }
            $commandPlan = Get-ActivityCommandPlan -Activity $entry -Profile $deviceProfile
            if ($commandPlan.MissingReportItems.Count -gt 0) {
                Write-ParentLog -Level 'WARN' -EventName 'ReportItemUndefined' -Message "Report items not defined for $($device.VendorProfile): $($commandPlan.MissingReportItems -join ', ')." -DeviceName $device.Name -ActivityName $entry.Name
            }
            $runnable.Add($entry)
        }
        if ($runnable.Count -gt 0) {
            $work.Add([pscustomobject]@{ Device = $device; Profile = $deviceProfile; Activities = $runnable.ToArray() })
        }
    }
    return [pscustomobject]@{ Work = $work.ToArray(); BlockedResults = $blockedResults.ToArray(); Rows = $allRows.ToArray() }
}

function New-LoginGate {
    # Pure. Builds the login queues for the lockout guard: for every saved login that at least two switches use, the order in
    # which those switches take their turn (the order of Item), and how long a worker may wait for its turn before it gives up
    # without sending a login. Items without a usable credential are left out: no login is sent for them.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Item,
        [Parameter(Mandatory = $true)][int]$Limit,
        [Parameter(Mandatory = $true)][ValidateRange(1, 100000)][int]$StepSeconds
    )
    $queues = @{}
    $waitSeconds = @{}
    $totalWait = [long]0
    if ($Limit -ge 1) {
        $groups = [ordered]@{}
        foreach ($entry in $Item) {
            if (($null -eq $entry.Credential) -or (-not [string]::IsNullOrEmpty([string]$entry.SecretFailure))) { continue }
            $name = [string]$entry.Device.CredentialSecretName
            if (-not $groups.Contains($name)) { $groups[$name] = [System.Collections.Generic.List[string]]::new() }
            $groups[$name].Add([string]$entry.Device.Name)
        }
        foreach ($name in @($groups.Keys)) {
            if ($groups[$name].Count -lt 2) { continue }
            $queues[$name] = [string[]]$groups[$name].ToArray()
            # Worst case every switch ahead takes a full connection attempt, one after the other.
            $wait = [Math]::Min(([long]$groups[$name].Count * [long]$StepSeconds) + 30, 1000000L)
            $waitSeconds[$name] = [int]$wait
            $totalWait += $wait
        }
    }
    return [pscustomobject]@{ Queues = $queues; WaitSeconds = $waitSeconds; TotalWaitSeconds = [long][Math]::Min($totalWait, 1000000L) }
}

function Write-RunProgress {
    # One line per finished switch, and a heartbeat in status.json while the run is going (Pid, Host, UpdatedUtc, DevicesDone,
    # DevicesTotal). Never throws: a display or heartbeat problem must not disturb the run.
    [CmdletBinding()]
    param(
        [AllowNull()]$Output,
        [Parameter(Mandatory = $true)][int]$Done,
        [Parameter(Mandatory = $true)][int]$Total
    )
    try {
        $parts = [System.Collections.Generic.List[string]]::new()
        if (($null -ne $Output) -and ($null -ne $Output.PSObject.Properties['WorkerError'])) { $parts.Add('worker error') }
        elseif ($null -ne $Output) {
            foreach ($result in @($Output.Results)) {
                $word = [string]$result.Status
                if ($word -eq 'Failed') { $word = "FAILED ($([string]$result.ErrorCategory))" }
                elseif ($word -eq 'BlockedByReadOnlyPolicy') { $word = 'BLOCKED' }
                $parts.Add("$([string]$result.Activity) $word")
            }
        }
        $width = ([string]$Total).Length
        Write-Host ('[{0}/{1}] {2}: {3}' -f ([string]$Done).PadLeft($width), $Total, [string]$Output.Device, ($parts -join '; '))
    }
    catch { Write-Verbose "Progress line failed: $($_.Exception.Message)" }
    try {
        if ($null -ne $script:RunningStatusArgs) {
            $statusArgs = $script:RunningStatusArgs
            Write-RunStatus @statusArgs -DevicesDone $Done -DevicesTotal $Total
        }
    }
    catch { Write-Verbose "Heartbeat failed: $($_.Exception.Message)" }
}

function Get-LoginProbeRank {
    # In which order the switches that share a saved login take their turn at the login step (lower = earlier):
    #   0  has a backup folder of its own (it logged in before) and no outstanding failure
    #   1  no outstanding failure, but no backup folder yet (never backed up)
    #   2  has an outstanding failure that is not a refused login (a switch that was only skipped by the lockout guard, or whose
    #      run was cut short, does not count as failed)
    #   3  its login was refused in an earlier run
    # A switch that is known to refuse the saved login is therefore tried last, so one or two odd switches at the top of the
    # inventory cannot keep the rest of the fleet from being backed up run after run. Reads owner.json files; changes nothing.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$DeviceName,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$PreviousFailure,
        [Parameter(Mandatory = $true)][string]$BackupRoot
    )
    $proven = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ([System.IO.Directory]::Exists($BackupRoot)) {
        foreach ($directory in [System.IO.Directory]::GetDirectories($BackupRoot)) {
            $record = Read-FolderOwner -Path ([System.IO.Path]::Combine($directory, 'owner.json'))
            if (($null -ne $record) -and $record.Readable) { [void]$proven.Add([string]$record.Device) }
        }
    }
    $worst = @{}
    foreach ($failure in $PreviousFailure) {
        if ($null -eq $failure) { continue }
        $record = ConvertTo-FailureRecord -Entry $failure
        # Not the switch's own failure: no login was sent to it, or the run was cut short.
        if ($record.ErrorCategory -in @('LoginSkipped', 'Interrupted')) { continue }
        $level = 2
        if ($record.ErrorCategory -eq 'Authentication') { $level = 3 }
        if ((-not $worst.ContainsKey($record.Device)) -or ($level -gt [int]$worst[$record.Device])) { $worst[$record.Device] = $level }
    }
    $rank = @{}
    foreach ($name in $DeviceName) {
        if ($worst.ContainsKey($name)) { $rank[$name] = [int]$worst[$name] }
        elseif ($proven.Contains($name)) { $rank[$name] = 0 }
        else { $rank[$name] = 1 }
    }
    return $rank
}

function Invoke-ParallelRun {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Work,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$FileStamp,
        [Parameter(Mandatory = $true)][bool]$TrustNewHostKeys,
        [Parameter(Mandatory = $true)][ValidateRange(1, 64)][int]$Throttle,
        [Parameter(Mandatory = $true)][bool]$NewRunspace,
        [Parameter(Mandatory = $true)]$Secrets,
        [hashtable]$ProbeRank = @{}
    )
    $collected = [System.Collections.Generic.List[object]]::new()
    if ($Work.Count -eq 0) { return $collected.ToArray() }

    $items = [System.Collections.Generic.List[object]]::new()
    $workByDevice = @{}
    foreach ($entry in $Work) {
        $secretFailure = ''
        $credential = $null
        $enable = $null
        $credentialName = [string]$entry.Device.CredentialSecretName
        if ($Secrets.CredentialFailures.ContainsKey($credentialName)) { $secretFailure = "Credential vault entry '$credentialName': $([string]$Secrets.CredentialFailures[$credentialName])" }
        elseif ($Secrets.Credentials.ContainsKey($credentialName)) { $credential = $Secrets.Credentials[$credentialName] }
        if ($entry.Profile.EnableEffective) {
            $enableName = [string]$entry.Device.EnableSecretName
            if ($Secrets.EnableFailures.ContainsKey($enableName)) {
                $enableFailureText = "Enable vault entry '$enableName': $([string]$Secrets.EnableFailures[$enableName])"
                $secretFailure = if ([string]::IsNullOrEmpty($secretFailure)) { $enableFailureText } else { "$secretFailure | $enableFailureText" }
            }
            elseif ($Secrets.Enables.ContainsKey($enableName)) { $enable = $Secrets.Enables[$enableName] }
        }
        $workByDevice[[string]$entry.Device.Name] = $entry
        $items.Add([pscustomobject]@{ Device = $entry.Device; Profile = $entry.Profile; Activities = $entry.Activities; Credential = $credential; EnableSecret = $enable; SecretFailure = $secretFailure })
    }

    $bootstrap = Get-WorkerBootstrap
    # Lockout guard (Security.AuthFailureLimit): every switch starts in one parallel run; only the login step is gated. A saved
    # login that several switches share is tried by at most (limit - refusals so far) switches at a time until one switch has
    # accepted it; then all go at once. Once 'limit' switches have refused it and none has accepted it, no further login is
    # sent with it (Get-LoginGateState). The switches take their turn in the order of Get-LoginProbeRank: one that is known to
    # work first, one whose login was refused in an earlier run last. The tables are process-wide, so the workers see them.
    $authLimit = 0
    [void][int]::TryParse([string]$Settings['Security']['AuthFailureLimit'], [ref]$authLimit)
    $authState = [System.Collections.Concurrent.ConcurrentDictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [System.AppDomain]::CurrentDomain.SetData('PSCatTools.AuthState', $authState)
    $ordered = [System.Collections.Generic.List[object]]::new()
    $rankValues = @($items | ForEach-Object { $name = [string]$_.Device.Name; if ($ProbeRank.ContainsKey($name)) { [int]$ProbeRank[$name] } else { 0 } } | Sort-Object -Unique)
    foreach ($rankValue in $rankValues) {
        foreach ($item in $items) {
            $itemRank = 0
            if ($ProbeRank.ContainsKey([string]$item.Device.Name)) { $itemRank = [int]$ProbeRank[[string]$item.Device.Name] }
            if ($itemRank -eq $rankValue) { $ordered.Add($item) }
        }
    }
    $gate = New-LoginGate -Item $ordered.ToArray() -Limit $authLimit -StepSeconds ([int]$Settings['Throttle']['ConnectTimeoutSeconds'] + [int]$Settings['Throttle']['LoginTimeoutSeconds'] + 10)
    [System.AppDomain]::CurrentDomain.SetData('PSCatTools.LoginGate', @{ Queues = $gate.Queues; WaitSeconds = $gate.WaitSeconds })

    $runThrottle = [Math]::Max(1, [Math]::Min($Throttle, $ordered.Count))
    $batches = [int][Math]::Ceiling($ordered.Count / [double]$runThrottle)
    # ForEach-Object -Parallel arms an int-millisecond timer from -TimeoutSeconds: keep the value below 2,147,483 s (about 24.8 days).
    $totalTimeoutLong = ([long]$batches * [long][int]$Settings['Throttle']['DeviceTimeoutSeconds']) + 60 + [long]$gate.TotalWaitSeconds
    $totalTimeout = [int][Math]::Min($totalTimeoutLong, 2000000L)
    Write-ParentLog -Level 'INFO' -EventName 'ParallelStart' -Message "Starting $($ordered.Count) device session(s), ThrottleLimit $runThrottle, pipeline timeout $totalTimeout s, UseNewRunspace $NewRunspace; $(@($gate.Queues.Keys).Count) saved login(s) shared by several switches (login step gated, limit $authLimit)." -Data @{ throttle = $runThrottle; timeoutSeconds = $totalTimeout; devices = $ordered.Count; sharedLogins = @($gate.Queues.Keys).Count }

    # Parallel-pipeline problems (timeout, worker crash) must not abort the parent before results are aggregated: use a local 'Continue'
    # preference (the script default is 'Stop'), merge the error stream into the output and sort ErrorRecords out afterwards.
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rawOutputs = [System.Collections.Generic.List[object]]::new()
    $finishedCount = 0
    try {
        try {
            $ordered.ToArray() | ForEach-Object -Parallel {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Stop'
                $item = $_
                try {
                    . ([scriptblock]::Create($using:bootstrap))
                    if (-not (Get-Module -Name 'Posh-SSH')) { Import-Module -Name 'Posh-SSH' -MinimumVersion '4.0.0' -ErrorAction Stop }
                    Invoke-DeviceWork -Device $item.Device -Profile $item.Profile -Activity $item.Activities -Credential $item.Credential -EnableSecret $item.EnableSecret -SecretFailure $item.SecretFailure -Settings $using:Settings -FileStamp $using:FileStamp -TrustNewHostKeys $using:TrustNewHostKeys
                }
                catch {
                    # A worker that stops here must not keep the switches behind it in the login queue waiting.
                    try {
                        $crashState = [System.AppDomain]::CurrentDomain.GetData('PSCatTools.AuthState')
                        if ($null -ne $crashState) { [void]$crashState.TryAdd('done:' + [string]$item.Device.CredentialSecretName + ':' + [string]$item.Device.Name, 'error') }
                    }
                    catch { Write-Verbose 'The login queue could not be released after a worker error.' }
                    [pscustomobject]@{ Device = [string]$item.Device.Name; Results = @(); Log = @(); WorkerError = $_.Exception.Message }
                }
            } -ThrottleLimit $runThrottle -TimeoutSeconds $totalTimeout -UseNewRunspace:$NewRunspace 2>&1 | ForEach-Object {
                $rawOutputs.Add($_)
                if (($null -ne $_) -and ($_ -isnot [System.Management.Automation.ErrorRecord]) -and ($null -ne $_.PSObject.Properties['Device'])) {
                    $finishedCount++
                    Write-RunProgress -Output $_ -Done $finishedCount -Total $ordered.Count
                }
            }
        }
        catch {
            Write-ParentLog -Level 'ERROR' -EventName 'ParallelPipelineError' -Message (Protect-LogText -Text $_.Exception.Message)
        }
    }
    finally { $ErrorActionPreference = $previousPreference }

    $outputs = [System.Collections.Generic.List[object]]::new()
    foreach ($raw in $rawOutputs) {
        if ($raw -is [System.Management.Automation.ErrorRecord]) {
            Write-ParentLog -Level 'ERROR' -EventName 'ParallelError' -Message (Protect-LogText -Text ([string]$raw.Exception.Message))
            continue
        }
        $outputs.Add($raw)
    }

    $returned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($output in $outputs) {
        # Only well-formed worker results are accepted; anything else a worker leaked into the pipeline is logged and ignored.
        if (($null -eq $output) -or ($null -eq $output.PSObject.Properties['Device']) -or ($null -eq $output.PSObject.Properties['Results']) -or ($null -eq $output.PSObject.Properties['Log'])) {
            Write-ParentLog -Level 'WARN' -EventName 'UnexpectedWorkerOutput' -Message "Ignored an unexpected object from a worker ($(if ($null -eq $output) { 'null' } else { $output.GetType().Name }))."
            continue
        }
        [void]$returned.Add([string]$output.Device)
        Merge-WorkerLog -Entries @($output.Log)
        if ($null -ne $output.PSObject.Properties['WorkerError']) {
            $entry = $workByDevice[[string]$output.Device]
            Write-ParentLog -Level 'ERROR' -EventName 'WorkerError' -Message ([string]$output.WorkerError) -DeviceName ([string]$output.Device)
            foreach ($activity in $entry.Activities) {
                $collected.Add((New-ActivityResult -Device $entry.Device -Activity $activity -Status 'Failed' -Message "Worker aborted: $(Protect-LogText -Text ([string]$output.WorkerError))" -ErrorCategory 'Unexpected'))
            }
            continue
        }
        foreach ($result in @($output.Results)) { $collected.Add($result) }
    }
    foreach ($name in $workByDevice.Keys) {
        if ($returned.Contains([string]$name)) { continue }
        $entry = $workByDevice[$name]
        Write-ParentLog -Level 'ERROR' -EventName 'DeviceNotProcessed' -Message 'No result was returned (parallel pipeline timeout or abort).' -DeviceName ([string]$name)
        foreach ($activity in $entry.Activities) {
            $collected.Add((New-ActivityResult -Device $entry.Device -Activity $activity -Status 'Failed' -Message 'Not processed (parallel pipeline timeout or abort).' -ErrorCategory 'Timeout'))
        }
    }
    return $collected.ToArray()
}

function Get-ResultSummary {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result)
    $total = $Result.Count
    $changed = @($Result | Where-Object { ($_.Status -eq 'Changed') -or $_.ChangeDetected }).Count
    $blocked = @($Result | Where-Object { $_.Status -eq 'BlockedByReadOnlyPolicy' }).Count
    $failed = @($Result | Where-Object { $_.Status -eq 'Failed' }).Count
    $succeeded = @($Result | Where-Object { $_.Status -in $script:SuccessStatuses }).Count
    $first = @($Result | Where-Object { $_.Status -eq 'FirstBackup' }).Count
    return [pscustomobject]@{ Total = $total; Succeeded = $succeeded; Changed = $changed; Blocked = $blocked; Failed = $failed; FirstBackup = $first }
}

function Get-ExitCode {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory = $true)]$Summary)
    if ($Summary.Blocked -gt 0) { return 2 }
    if ($Summary.Failed -gt 0) { return 1 }
    return 0
}

function Test-AlertTrigger {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Trigger,
        [Parameter(Mandatory = $true)]$Summary,
        # Failures of earlier runs that are still outstanding, plus switches whose backup is overdue: errors for both triggers.
        [int]$Attention = 0
    )
    if ($Trigger -eq 'Always') { return $true }
    if ($Trigger -eq 'OnErrorOnly') { return (($Summary.Failed + $Summary.Blocked + [Math]::Max(0, $Attention)) -gt 0) }
    return (($Summary.Changed + $Summary.Failed + $Summary.Blocked + [Math]::Max(0, $Attention)) -gt 0)
}

#endregion 13 Run planning, parallel orchestration and result aggregation

#region 14 HTML report (self-contained HTML5; everything encoded; CSP with script/style nonce; no external resources)

function ConvertTo-HtmlText {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function ConvertTo-DiffHtml {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$DiffText, [Parameter(Mandatory = $true)][int]$MaxLines)
    if ([string]::IsNullOrEmpty($DiffText)) { return '' }
    $lines = $DiffText.TrimEnd("`n").Split("`n")
    $builder = [System.Text.StringBuilder]::new()
    $shown = [Math]::Min($lines.Length, $MaxLines)
    for ($i = 0; $i -lt $shown; $i++) {
        $line = $lines[$i]
        $class = 'ctx'
        if ($line.StartsWith('@@', [System.StringComparison]::Ordinal)) { $class = 'hunk' }
        elseif ($line.StartsWith('--- a/', [System.StringComparison]::Ordinal) -or $line.StartsWith('+++ b/', [System.StringComparison]::Ordinal)) { $class = 'hdr' }
        elseif ($line.StartsWith('+', [System.StringComparison]::Ordinal)) { $class = 'add' }
        elseif ($line.StartsWith('-', [System.StringComparison]::Ordinal)) { $class = 'del' }
        [void]$builder.Append('<span class="').Append($class).Append('">').Append((ConvertTo-HtmlText -Text $line)).Append("</span>`n")
    }
    if ($lines.Length -gt $shown) {
        [void]$builder.Append('<span class="hdr">').Append((ConvertTo-HtmlText -Text ("... {0} more line(s) not shown; see the stored .diff file." -f ($lines.Length - $shown)))).Append("</span>`n")
    }
    return $builder.ToString()
}

function New-HtmlReport {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory = $true)]$Summary,
        [Parameter(Mandatory = $true)][hashtable]$RunInfo,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        # Outstanding = failures of earlier runs that are still open; Fleet = one Get-PSCatToolsFleetAudit row per switch; StaleDays.
        [hashtable]$Extra = @{}
    )
    $fleet = @($Extra['Fleet'] | Where-Object { $null -ne $_ })
    $fleetByDevice = @{}
    foreach ($row in $fleet) { $fleetByDevice[[string]$row.Device] = $row }
    $overdueCount = @($fleet | Where-Object { $_.Overdue }).Count
    $outstandingCount = @($Extra['Outstanding'] | Where-Object { $null -ne $_ }).Count
    $nonce = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16))
    $maxDiffLines = [int]$Settings['Report']['MaxDiffLinesInHtml']
    $redact = [bool]$Settings['Report']['RedactSecretsInReport']
    $h = { param($t) ConvertTo-HtmlText -Text ([string]$t) }
    $sb = [System.Text.StringBuilder]::new(65536)

    $css = @'
:root{--bg:#fff;--fg:#1b1f24;--muted:#5b6672;--card:#f4f6f8;--line:#d7dde3;--ok:#1a7f37;--chg:#9a6700;--blk:#8250df;--bad:#cf222e;--add:#e6ffec;--del:#ffebe9;--hunk:#ddf4ff}
@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--fg:#e6edf3;--muted:#8b949e;--card:#161b22;--line:#30363d;--ok:#3fb950;--chg:#d29922;--blk:#a371f7;--bad:#f85149;--add:#12261e;--del:#2d1517;--hunk:#10243a}}
*{box-sizing:border-box}body{margin:0;padding:24px;background:var(--bg);color:var(--fg);font:14px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
h1{font-size:20px;margin:0 0 4px}h2{font-size:16px;margin:28px 0 8px}.meta{color:var(--muted);font-size:12px}
.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:12px;margin:16px 0}
.kpi{background:var(--card);border:1px solid var(--line);border-left-width:5px;border-radius:6px;padding:10px 12px}
.kpi b{display:block;font-size:26px;line-height:1.1}.kpi span{color:var(--muted);font-size:12px;text-transform:uppercase;letter-spacing:.04em}
.k-ok{border-left-color:var(--ok)}.k-chg{border-left-color:var(--chg)}.k-blk{border-left-color:var(--blk)}.k-bad{border-left-color:var(--bad)}.k-tot{border-left-color:var(--muted)}
.bar{display:flex;gap:8px;flex-wrap:wrap;margin:8px 0}.bar input,.bar select,.bar button{font:inherit;padding:6px 8px;border:1px solid var(--line);border-radius:6px;background:var(--card);color:var(--fg)}
table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid var(--line);padding:6px 8px;text-align:left;vertical-align:top}th{background:var(--card);font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:var(--muted)}
.badge{display:inline-block;padding:1px 8px;border-radius:10px;font-size:12px;font-weight:600;border:1px solid currentColor}
.st-Succeeded,.st-Unchanged{color:var(--ok)}.st-Changed,.st-FirstBackup{color:var(--chg)}.st-BlockedByReadOnlyPolicy{color:var(--blk)}.st-Failed{color:var(--bad)}
tr.detail td{background:var(--card)}details{margin:6px 0}summary{cursor:pointer;font-weight:600}
pre.diff{margin:6px 0 0;padding:8px;overflow:auto;background:var(--bg);border:1px solid var(--line);border-radius:6px;font:12px/1.4 ui-monospace,Consolas,monospace}
pre.diff span{display:block;white-space:pre}.add{background:var(--add)}.del{background:var(--del)}.hunk{background:var(--hunk);color:var(--muted)}.hdr{color:var(--muted)}
.diag{border-left:4px solid var(--bad);padding:4px 10px;margin:6px 0}.diag.pol{border-left-color:var(--blk)}code{font:12px ui-monospace,Consolas,monospace}
footer{margin-top:28px;color:var(--muted);font-size:12px}
'@
    $js = @'
(function(){var q=document.getElementById('q'),s=document.getElementById('s'),rows=document.querySelectorAll('tbody.entry');
function apply(){var t=q.value.toLowerCase(),st=s.value;rows.forEach(function(r){var a=!t||r.dataset.text.indexOf(t)>-1,b=!st||r.dataset.status===st;r.hidden=!(a&&b);});}
q.addEventListener('input',apply);s.addEventListener('change',apply);
document.getElementById('exp').addEventListener('click',function(){document.querySelectorAll('details').forEach(function(d){d.open=true;});});
document.getElementById('col').addEventListener('click',function(){document.querySelectorAll('details').forEach(function(d){d.open=false;});});})();
'@

    [void]$sb.Append('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">')
    [void]$sb.Append("<meta http-equiv=`"Content-Security-Policy`" content=`"default-src 'none'; style-src 'nonce-$nonce'; script-src 'nonce-$nonce'; img-src data:`">")
    [void]$sb.Append('<title>').Append((& $h "PSCatTools read-only report $($RunInfo['RunId'])")).Append('</title>')
    [void]$sb.Append("<style nonce=`"$nonce`">").Append($css).Append('</style></head><body>')
    [void]$sb.Append('<h1>').Append((& $h "$($script:ToolName) - run report")).Append('</h1>')
    [void]$sb.Append('<div class="meta">').Append((& $h ("Run {0} | host {1} | started {2} UTC | finished {3} UTC | {4} s | activities: {5} | tool {6} (read-only)" -f $RunInfo['RunId'], $RunInfo['Host'], $RunInfo['StartUtc'], $RunInfo['EndUtc'], $RunInfo['DurationSeconds'], $RunInfo['Activities'], $script:ToolVersion))).Append('</div>')
    [void]$sb.Append('<div class="kpis">')
    foreach ($card in @(
            @('k-tot', 'Total', $Summary.Total), @('k-ok', 'Succeeded', $Summary.Succeeded), @('k-chg', 'Changed', $Summary.Changed),
            @('k-blk', 'Blocked', $Summary.Blocked), @('k-bad', 'Failed', $Summary.Failed),
            @($(if ($outstandingCount -gt 0) { 'k-bad' } else { 'k-tot' }), 'Still outstanding', $outstandingCount), @($(if ($overdueCount -gt 0) { 'k-bad' } else { 'k-tot' }), 'Backup overdue', $overdueCount))) {
        [void]$sb.Append("<div class=`"kpi $($card[0])`"><b>").Append($card[2]).Append('</b><span>').Append($card[1]).Append('</span></div>')
    }
    [void]$sb.Append('</div>')

    [void]$sb.Append('<div class="bar"><input id="q" type="search" placeholder="Filter by device, activity, message..." aria-label="Filter"><select id="s" aria-label="Status filter"><option value="">All statuses</option>')
    foreach ($status in @('Succeeded', 'Changed', 'Unchanged', 'FirstBackup', 'BlockedByReadOnlyPolicy', 'Failed')) { [void]$sb.Append("<option>$status</option>") }
    [void]$sb.Append('</select><button id="exp" type="button">Expand all</button><button id="col" type="button">Collapse all</button></div>')

    [void]$sb.Append('<table><thead><tr><th>Device</th><th>Address</th><th>Profile</th><th>Activity</th><th>Status</th><th>Seconds</th><th>+/-</th><th>Message</th></tr></thead>')
    foreach ($entry in ($Result | Sort-Object -Property Device, Activity)) {
        $filterText = ("{0} {1} {2} {3} {4}" -f $entry.Device, $entry.Activity, $entry.Status, $entry.Vendor, $entry.Message).ToLowerInvariant()
        [void]$sb.Append('<tbody class="entry" data-status="').Append((& $h $entry.Status)).Append('" data-text="').Append((& $h $filterText)).Append('">')
        [void]$sb.Append('<tr><td>').Append((& $h $entry.Device)).Append('</td><td>').Append((& $h $entry.Address)).Append('</td><td>').Append((& $h $entry.Vendor)).Append('</td><td>').Append((& $h $entry.Activity))
        [void]$sb.Append('</td><td><span class="badge st-').Append((& $h $entry.Status)).Append('">').Append((& $h $entry.Status)).Append('</span></td><td>').Append($entry.DurationSeconds).Append('</td><td>')
        [void]$sb.Append(('+{0} / -{1}' -f $entry.Added, $entry.Removed)).Append('</td><td>').Append((& $h $entry.Message)).Append('</td></tr>')

        $detail = [System.Text.StringBuilder]::new()
        if (-not [string]::IsNullOrEmpty($entry.ErrorCategory)) {
            $diagClass = if ($entry.Status -eq 'BlockedByReadOnlyPolicy') { 'diag pol' } else { 'diag' }
            [void]$detail.Append("<div class=`"$diagClass`"><b>Diagnostics:</b> ").Append((& $h $entry.ErrorCategory)).Append(' - ').Append((& $h $entry.Hint))
            if (-not [string]::IsNullOrEmpty($entry.BlockedCommand)) { [void]$detail.Append('<br>Blocked command: <code>').Append((& $h $entry.BlockedCommand)).Append('</code> (rule ').Append((& $h $entry.BlockedRule)).Append(')') }
            [void]$detail.Append('</div>')
        }
        $failedItems = @($entry.Items | Where-Object { $_.Status -eq 'Failed' })
        if ($failedItems.Count -gt 0) {
            [void]$detail.Append('<details><summary>Failed command(s) (').Append($failedItems.Count).Append(')</summary><ul>')
            foreach ($item in $failedItems) { [void]$detail.Append('<li><code>').Append((& $h $item.Command)).Append('</code>: ').Append((& $h $item.Message)).Append('</li>') }
            [void]$detail.Append('</ul></details>')
        }
        if (-not [string]::IsNullOrEmpty($entry.DiffText)) {
            $diffForReport = if ($redact) { Hide-DiffSecret -DiffText $entry.DiffText -ExtraPattern (Get-PlatformSecretPattern -Vendor ([string]$entry.Vendor)) } else { $entry.DiffText }
            [void]$detail.Append('<details><summary>Unified diff (+').Append($entry.Added).Append(' / -').Append($entry.Removed).Append(')</summary><pre class="diff">').Append((ConvertTo-DiffHtml -DiffText $diffForReport -MaxLines $maxDiffLines)).Append('</pre></details>')
        }
        if (($entry.Type -eq 'Device.Backup.RunningConfig') -and ($entry.Status -in @('Changed', 'FirstBackup')) -and $fleetByDevice.ContainsKey([string]$entry.Device)) {
            $changeHeader = $fleetByDevice[[string]$entry.Device].Header
            if (-not [string]::IsNullOrEmpty([string]$changeHeader.ChangedAt)) {
                [void]$detail.Append('<div>Last change, as the switch states it: ').Append((& $h $changeHeader.ChangedAt))
                if (-not [string]::IsNullOrEmpty([string]$changeHeader.ChangedBy)) { [void]$detail.Append(' by <b>').Append((& $h $changeHeader.ChangedBy)).Append('</b>') }
                [void]$detail.Append('</div>')
            }
        }
        if (@($entry.Files).Count -gt 0) {
            [void]$detail.Append('<details><summary>Files (').Append(@($entry.Files).Count).Append(')</summary><ul>')
            foreach ($file in @($entry.Files)) { [void]$detail.Append('<li><code>').Append((& $h $file)).Append('</code></li>') }
            [void]$detail.Append('</ul></details>')
        }
        if ($detail.Length -gt 0) { [void]$sb.Append('<tr class="detail"><td colspan="8">').Append($detail.ToString()).Append('</td></tr>') }
        [void]$sb.Append('</tbody>')
    }
    [void]$sb.Append('</table>')

    $outstanding = @($Extra['Outstanding'] | Where-Object { $null -ne $_ })
    if ($outstanding.Count -gt 0) {
        [void]$sb.Append('<h2>Still outstanding from earlier runs (').Append($outstanding.Count).Append(')</h2><p class="meta">These failed in an earlier run and have not been run again since. They stay listed until the same switch and activity run again.</p>')
        [void]$sb.Append('<table><thead><tr><th>Device</th><th>Activity</th><th>Cause</th><th>Since run</th><th>Message</th></tr></thead><tbody>')
        foreach ($entry in ($outstanding | Sort-Object -Property Device, Activity)) {
            [void]$sb.Append('<tr><td>').Append((& $h $entry.Device)).Append('</td><td>').Append((& $h $entry.Activity)).Append('</td><td><span class="badge st-Failed">').Append((& $h $entry.ErrorCategory)).Append('</span></td><td>').Append((& $h $entry.RunId)).Append('</td><td>').Append((& $h $entry.Message)).Append('</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
    }
    if ($fleet.Count -gt 0) {
        $staleDays = 0
        [void][int]::TryParse([string]$Extra['StaleDays'], [ref]$staleDays)
        [void]$sb.Append('<h2>All switches: last good backup, unsaved changes, last change</h2><p class="meta">Read from the saved configs after this run; no switch was contacted for it. ')
        if ($staleDays -gt 0) { [void]$sb.Append('A backup older than ').Append($staleDays).Append(' day(s) is marked overdue. ') }
        [void]$sb.Append('Secrets and settings are counts only: Get-PSCatToolsConfigAudit.ps1 (menu option C) lists them, with every value hidden.</p>')
        [void]$sb.Append('<table><thead><tr><th>Device</th><th>Folder</th><th>Last good backup (UTC)</th><th>Age</th><th>Unsaved changes</th><th>Last change on the switch</th><th>By</th><th>Readable secrets</th><th>Settings to check</th></tr></thead><tbody>')
        foreach ($row in ($fleet | Sort-Object -Property Device)) {
            $lastText = 'no backup yet'
            $ageText = ''
            if ($null -ne $row.LastCheckUtc) {
                $lastText = ([datetime]$row.LastCheckUtc).ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
                $ageText = ('{0} d' -f ([double]$row.AgeDays).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture))
            }
            elseif ($row.HasConfig) { $lastText = 'not recorded yet (first recorded by the next backup)' }
            [void]$sb.Append('<tr><td>').Append((& $h $row.Device)).Append('</td><td>').Append((& $h $row.Folder)).Append('</td><td>').Append((& $h $lastText)).Append('</td><td>').Append((& $h $ageText))
            if ($row.Overdue) { [void]$sb.Append(' <span class="badge st-Failed">overdue</span>') }
            [void]$sb.Append('</td><td>')
            $unsaved = $row.Unsaved
            if ([string]$unsaved.State -eq 'Unsaved') {
                $differing = @(@($unsaved.OnlyRunning | ForEach-Object { "running only: $_" }) + @($unsaved.OnlyStartup | ForEach-Object { "startup only: $_" }))
                [void]$sb.Append('<details><summary><span class="badge st-Changed">not saved</span> ').Append($differing.Count).Append(' line(s) differ</summary><ul>')
                foreach ($line in @($differing | Select-Object -First 40)) { [void]$sb.Append('<li><code>').Append((& $h $line)).Append('</code></li>') }
                if ($differing.Count -gt 40) { [void]$sb.Append('<li>... and ').Append($differing.Count - 40).Append(' more</li>') }
                [void]$sb.Append('</ul></details>')
            }
            elseif ([string]$unsaved.State -eq 'Saved') { [void]$sb.Append('saved') }
            else { [void]$sb.Append('not known') }
            $readable = @($row.Secrets | Where-Object { $_.Level -eq 'High' }).Count
            $toCheck = @($row.Findings | Where-Object { $_.Level -in @('High', 'Medium') }).Count
            [void]$sb.Append('</td><td>').Append((& $h $row.Header.ChangedAt)).Append('</td><td>').Append((& $h $row.Header.ChangedBy)).Append('</td><td>').Append($readable).Append('</td><td>').Append($toCheck).Append('</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
    }
    $reports = @($Result | Where-Object { ($_.Type -eq 'Device.Report') -and ($null -ne $_.Summary) } | Sort-Object -Property Device)
    if ($reports.Count -gt 0) {
        [void]$sb.Append('<h2>Device report summary (best-effort parsing; verify against the raw outputs)</h2><table><thead><tr><th>Device</th><th>Version</th><th>Uptime</th><th>ARP</th><th>MAC</th><th>Interfaces up / total</th><th>Neighbors</th></tr></thead><tbody>')
        foreach ($entry in $reports) {
            $s = $entry.Summary
            [void]$sb.Append('<tr><td>').Append((& $h $entry.Device)).Append('</td><td>').Append((& $h $s['Version'])).Append('</td><td>').Append((& $h $s['Uptime'])).Append('</td><td>').Append((& $h $s['ArpEntries'])).Append('</td><td>').Append((& $h $s['MacEntries'])).Append('</td><td>').Append((& $h $s['InterfacesUp'])).Append(' / ').Append((& $h $s['InterfacesTotal'])).Append('</td><td>').Append((& $h $s['Neighbors'])).Append('</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
    }
    [void]$sb.Append('<footer>Read-only collection: no configuration was changed on any device. Stored backups contain secrets (hashes, communities, keys) - restrict access to the backup folder. ')
    if ($redact) { [void]$sb.Append('Secret-looking diff lines are masked in this report; stored .diff files are not.') }
    [void]$sb.Append("</footer><script nonce=`"$nonce`">").Append($js).Append('</script></body></html>')
    return $sb.ToString()
}

#endregion 14 HTML report

#region 15 Alerting (MailKit with enforced TLS, optional HTTPS JSON webhook; certificate validation is never disabled)

function New-AlertText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory = $true)]$Summary,
        [Parameter(Mandatory = $true)][hashtable]$RunInfo,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [AllowEmptyString()][string]$ReportPath = '',
        [hashtable]$Extra = @{}
    )
    $redact = [bool]$Settings['Report']['RedactSecretsInReport']
    $sb = [System.Text.StringBuilder]::new()
    $fleetByDevice = @{}
    foreach ($row in @($Extra['Fleet'] | Where-Object { $null -ne $_ })) { $fleetByDevice[[string]$row.Device] = $row }
    [void]$sb.Append("PSCatTools (read-only) run $($RunInfo['RunId']) on $($RunInfo['Host'])`n")
    [void]$sb.Append("Total $($Summary.Total) | Succeeded $($Summary.Succeeded) | Changed $($Summary.Changed) | Blocked $($Summary.Blocked) | Failed $($Summary.Failed)`n")
    if (-not [string]::IsNullOrEmpty($ReportPath)) { [void]$sb.Append("HTML report: $ReportPath`n") }
    $outstanding = @($Extra['Outstanding'] | Where-Object { $null -ne $_ })
    if ($outstanding.Count -gt 0) {
        [void]$sb.Append("Still outstanding from earlier runs: $($outstanding.Count)`n")
        foreach ($entry in ($outstanding | Sort-Object -Property Device, Activity | Select-Object -First 30)) { [void]$sb.Append("  [$($entry.ErrorCategory)] $($entry.Device) / $($entry.Activity) (since $($entry.RunId))`n") }
    }
    $overdue = @($fleetByDevice.Values | Where-Object { $_.Overdue } | Sort-Object -Property Device)
    if ($overdue.Count -gt 0) { [void]$sb.Append("Backup overdue (older than $([string]$Extra['StaleDays']) day(s)): $((@($overdue | ForEach-Object { "$($_.Device) ($($_.AgeDays) d)" }) -join ', '))`n") }
    $unsaved = @($fleetByDevice.Values | Where-Object { [string]$_.Unsaved.State -eq 'Unsaved' } | Sort-Object -Property Device)
    if ($unsaved.Count -gt 0) { [void]$sb.Append("Running config not saved to startup: $((@($unsaved | ForEach-Object { [string]$_.Device }) -join ', '))`n") }
    [void]$sb.Append("`n")
    foreach ($entry in ($Result | Where-Object { ($_.Status -in @('Changed', 'Failed', 'BlockedByReadOnlyPolicy')) -or $_.ChangeDetected } | Sort-Object -Property Status, Device, Activity)) {
        [void]$sb.Append("[$($entry.Status)] $($entry.Device) / $($entry.Activity): $($entry.Message)`n")
        if (($entry.Status -eq 'Changed') -or ($entry.ChangeDetected -and -not [string]::IsNullOrEmpty($entry.DiffText))) {
            if ($fleetByDevice.ContainsKey([string]$entry.Device) -and (-not [string]::IsNullOrEmpty([string]$fleetByDevice[[string]$entry.Device].Header.ChangedAt))) {
                $changeHeader = $fleetByDevice[[string]$entry.Device].Header
                [void]$sb.Append("  Last change, as the switch states it: $([string]$changeHeader.ChangedAt)$(if (-not [string]::IsNullOrEmpty([string]$changeHeader.ChangedBy)) { " by $([string]$changeHeader.ChangedBy)" })`n")
            }
            [void]$sb.Append("  Diff summary: +$($entry.Added) / -$($entry.Removed) lines`n")
            $diffText = if ($redact) { Hide-DiffSecret -DiffText $entry.DiffText -ExtraPattern (Get-PlatformSecretPattern -Vendor ([string]$entry.Vendor)) } else { $entry.DiffText }
            $lines = @($diffText.TrimEnd("`n").Split("`n") | Select-Object -First 40)
            foreach ($line in $lines) { [void]$sb.Append("    $line`n") }
        }
    }
    return $sb.ToString()
}

function Import-MailKitAssembly {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$LibraryPath)
    if (-not [System.IO.Directory]::Exists($LibraryPath)) { throw "MailKitLibraryPath '$LibraryPath' does not exist." }
    foreach ($file in @('BouncyCastle.Cryptography.dll', 'MimeKit.dll', 'MailKit.dll')) {
        $path = [System.IO.Path]::Combine($LibraryPath, $file)
        if (-not [System.IO.File]::Exists($path)) { throw "Required library not found: $path" }
        try { Add-Type -Path $path -ErrorAction Stop }
        catch {
            $loaded = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -ieq [System.IO.Path]::GetFileNameWithoutExtension($file) } | Select-Object -First 1
            if ($null -eq $loaded) { throw }
            Write-ParentLog -Level 'WARN' -EventName 'MailKitAssemblyPreloaded' -Message "$file was already loaded (version $($loaded.GetName().Version)); using the loaded copy."
        }
    }
}

function Send-MailKitAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][string]$Subject,
        [Parameter(Mandatory = $true)][string]$TextBody,
        [AllowEmptyString()][string]$HtmlAttachmentPath = ''
    )
    $smtp = $Settings['Alerting']['Smtp']
    $secureOption = [string]$smtp['SecureSocketOptions']
    if ($secureOption -notin @('StartTls', 'SslOnConnect')) { throw "Alerting.Smtp.SecureSocketOptions must be StartTls or SslOnConnect (got '$secureOption'); plaintext SMTP is not permitted." }
    $port = [int]$smtp['Port']
    Import-MailKitAssembly -LibraryPath ([string]$smtp['MailKitLibraryPath'])
    $credential = Get-Secret -Name ([string]$smtp['CredentialSecretName']) -Vault ([string]$Settings['SecretVaultName']) -ErrorAction Stop
    if ($credential -isnot [System.Management.Automation.PSCredential]) { throw "SMTP secret '$($smtp['CredentialSecretName'])' must be a PSCredential." }

    $message = [MimeKit.MimeMessage]::new()
    $message.From.Add([MimeKit.MailboxAddress]::Parse([string]$smtp['From']))
    foreach ($recipient in @($smtp['To'])) { $message.To.Add([MimeKit.MailboxAddress]::Parse([string]$recipient)) }
    $message.Subject = $Subject
    $body = [MimeKit.BodyBuilder]::new()
    $body.TextBody = $TextBody
    if ([bool]$smtp['AttachHtmlReport'] -and -not [string]::IsNullOrEmpty($HtmlAttachmentPath) -and [System.IO.File]::Exists($HtmlAttachmentPath)) {
        [void]$body.Attachments.Add($HtmlAttachmentPath)
    }
    $message.Body = $body.ToMessageBody()

    $client = [MailKit.Net.Smtp.SmtpClient]::new()
    try {
        $client.Timeout = [int]$smtp['TimeoutSeconds'] * 1000
        $client.Connect([string]$smtp['Host'], $port, [MailKit.Security.SecureSocketOptions]::$secureOption)
        $client.Authenticate($credential.UserName, $credential.GetNetworkCredential().Password)
        [void]$client.Send($message)
        $client.Disconnect($true)
    }
    finally { $client.Dispose() }
}

function Send-WebhookAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory = $true)]$Summary,
        [Parameter(Mandatory = $true)][hashtable]$RunInfo,
        [hashtable]$Extra = @{},
        [AllowEmptyString()][string]$Fatal = ''
    )
    $hook = $Settings['Alerting']['Webhook']
    $urlText = Get-Secret -Name ([string]$hook['UrlSecretName']) -Vault ([string]$Settings['SecretVaultName']) -AsPlainText -ErrorAction Stop
    $uri = $null
    if (-not [System.Uri]::TryCreate([string]$urlText, [System.UriKind]::Absolute, [ref]$uri) -or ($uri.Scheme -ne 'https')) {
        throw 'The webhook URL secret must be an absolute https:// URL.'
    }
    $items = @($Result | Where-Object { ($_.Status -in @('Changed', 'Failed', 'BlockedByReadOnlyPolicy')) -or $_.ChangeDetected } | Select-Object -First 50 | ForEach-Object {
            [ordered]@{ device = $_.Device; activity = $_.Activity; status = $_.Status; added = $_.Added; removed = $_.Removed; message = (Protect-LogText -Text ([string]$_.Message)) }
        })
    $payload = [ordered]@{
        tool    = $script:ToolName
        runId   = $RunInfo['RunId']
        host    = $RunInfo['Host']
        summary = [ordered]@{ total = $Summary.Total; succeeded = $Summary.Succeeded; changed = $Summary.Changed; blocked = $Summary.Blocked; failed = $Summary.Failed }
        items   = $items
    }
    $payload['outstanding'] = @($Extra['Outstanding'] | Where-Object { $null -ne $_ }).Count
    $payload['overdue'] = @(@($Extra['Fleet'] | Where-Object { ($null -ne $_) -and $_.Overdue }) | ForEach-Object { [string]$_.Device })
    if ($Fatal.Length -gt 0) { $payload['fatal'] = $Fatal }
    $json = ConvertTo-Json -InputObject $payload -Depth 6 -Compress
    try {
        [void](Invoke-RestMethod -Method Post -Uri $uri -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) -ConnectionTimeoutSeconds ([int]$hook['TimeoutSeconds']) -OperationTimeoutSeconds ([int]$hook['TimeoutSeconds']) -MaximumRedirection 0 -ErrorAction Stop)
    }
    catch {
        # The URL (often carrying a token in its path) is a secret: never let it reach a log, the console or the report through an error message.
        $scrubbed = [string]$_.Exception.Message
        foreach ($variant in @([string]$urlText, [string]$uri.AbsoluteUri, [string]$uri.PathAndQuery, [string]$uri.AbsolutePath, [string]$uri.Query)) {
            if ($variant.Length -gt 1) { $scrubbed = $scrubbed.Replace($variant, '<webhook-url>') }
        }
        throw [System.InvalidOperationException]::new("Webhook request failed: $scrubbed")
    }
}

function Send-RunAlert {
    # Each channel is isolated: a failed alert is logged and reported but never changes the run's exit code.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory = $true)]$Summary,
        [Parameter(Mandatory = $true)][hashtable]$RunInfo,
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [AllowEmptyString()][string]$ReportPath = '',
        [hashtable]$Extra = @{},
        # A fatal stop: no results exist. The alert is sent whatever the trigger says, with this text.
        [AllowEmptyString()][string]$Fatal = ''
    )
    $alerting = $Settings['Alerting']
    $trigger = [string]$alerting['Trigger']
    $smtpEnabled = [bool]$alerting['Smtp']['Enabled']
    $hookEnabled = [bool]$alerting['Webhook']['Enabled']
    if (-not ($smtpEnabled -or $hookEnabled)) { return }
    $outstandingCount = @($Extra['Outstanding'] | Where-Object { $null -ne $_ }).Count
    $overdueCount = @($Extra['Fleet'] | Where-Object { ($null -ne $_) -and $_.Overdue }).Count
    if (($Fatal.Length -eq 0) -and (-not (Test-AlertTrigger -Trigger $trigger -Summary $Summary -Attention ($outstandingCount + $overdueCount)))) {
        Write-ParentLog -Level 'INFO' -EventName 'AlertSkipped' -Message "Alert trigger '$trigger' not met."
        return
    }
    $headline = if (($Summary.Failed + $Summary.Blocked + $outstandingCount + $overdueCount) -gt 0) { 'ATTENTION' } elseif ($Summary.Changed -gt 0) { 'CHANGES' } else { 'OK' }
    $subject = "$($alerting['Smtp']['SubjectPrefix']) $headline - $($Summary.Changed) changed, $($Summary.Failed) failed, $($Summary.Blocked) blocked ($($Summary.Total) results)"
    if ($outstandingCount -gt 0) { $subject += ", $outstandingCount still outstanding" }
    if ($overdueCount -gt 0) { $subject += ", $overdueCount backup(s) overdue" }
    if ($Fatal.Length -gt 0) { $subject = "$($alerting['Smtp']['SubjectPrefix']) FATAL - the run stopped and produced no results" }
    if ($smtpEnabled) {
        try {
            $text = New-AlertText -Result $Result -Summary $Summary -RunInfo $RunInfo -Settings $Settings -ReportPath $ReportPath -Extra $Extra
            if ($Fatal.Length -gt 0) { $text = "PSCatTools (read-only) run $($RunInfo['RunId']) on $($RunInfo['Host']) STOPPED with a fatal error. No switch result was produced.`n`n$Fatal`n" }
            Send-MailKitAlert -Settings $Settings -Subject $subject -TextBody $text -HtmlAttachmentPath $ReportPath
            Write-ParentLog -Level 'INFO' -EventName 'AlertSent' -Message 'SMTP alert sent.'
        }
        catch {
            Write-ParentLog -Level 'ERROR' -EventName 'AlertFailed' -Message "SMTP alert failed: $($_.Exception.Message)"
            [Console]::Error.WriteLine("WARNING: SMTP alert failed: $(Protect-LogText -Text $_.Exception.Message)")
        }
    }
    if ($hookEnabled) {
        try {
            Send-WebhookAlert -Settings $Settings -Result $Result -Summary $Summary -RunInfo $RunInfo -Extra $Extra -Fatal $Fatal
            Write-ParentLog -Level 'INFO' -EventName 'AlertSent' -Message 'Webhook alert sent.'
        }
        catch {
            Write-ParentLog -Level 'ERROR' -EventName 'AlertFailed' -Message "Webhook alert failed: $($_.Exception.Message)"
            [Console]::Error.WriteLine("WARNING: Webhook alert failed: $(Protect-LogText -Text $_.Exception.Message)")
        }
    }
}

#endregion 15 Alerting

#region 16 Main

function Write-RunWarning {
    # Post-processing problems (prune, report, alert) are logged and printed but never change the exit code.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$EventName, [Parameter(Mandatory = $true)][string]$Message)
    $script:PostProcessWarnings++
    $safe = Protect-LogText -Text $Message
    Write-ParentLog -Level 'ERROR' -EventName $EventName -Message $safe
    [Console]::Error.WriteLine("WARNING: $safe")
}

function Get-MaskedPassThruResult {
    # -PassThru emits the same masked diff text as the report and e-mail (unless Report.RedactSecretsInReport is false): the pipeline output
    # often lands in a scheduler transcript. Stored .diff / config files are NOT masked and must be ACL-protected.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory = $true)][bool]$Redact
    )
    foreach ($entry in $Result) {
        if ((-not $Redact) -or ($null -eq $entry.PSObject.Properties['DiffText'])) { $entry; continue }
        $copy = $entry | Select-Object -Property *
        $extraSecret = [string[]]@()
        if ($null -ne $entry.PSObject.Properties['Vendor']) { $extraSecret = Get-PlatformSecretPattern -Vendor ([string]$entry.Vendor) }
        $copy.DiffText = Hide-DiffSecret -DiffText ([string]$entry.DiffText) -ExtraPattern $extraSecret
        if ($null -ne $entry.PSObject.Properties['Items']) {
            $copy.Items = @(@($entry.Items) | ForEach-Object {
                    $itemCopy = $_ | Select-Object -Property *
                    if ($null -ne $itemCopy.PSObject.Properties['DiffText']) { $itemCopy.DiffText = Hide-DiffSecret -DiffText ([string]$_.DiffText) -ExtraPattern $extraSecret }
                    $itemCopy
                })
        }
        $copy
    }
}

function Test-ToolIntegrity {
    # Compares every *.ps1 and *.psm1 listed in SHA256SUMS.txt (next to this script), and every platform file it lists as
    # platforms/<name>.json, with the file on disk. Config files are not checked: every site edits them, and the platform
    # files of your own (platforms.local) have their approval instead.
    # Returns problem strings (empty = OK). Detects accidental change and casual tampering only: whoever can edit the scripts can edit the sums file.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory = $true)][string]$Directory)
    $problems = [System.Collections.Generic.List[string]]::new()
    $sumsPath = [System.IO.Path]::Combine($Directory, 'SHA256SUMS.txt')
    if (-not [System.IO.File]::Exists($sumsPath)) { return @('SHA256SUMS.txt was not found next to the scripts, so file integrity cannot be checked.') }
    $checked = 0
    foreach ($line in [System.IO.File]::ReadAllLines($sumsPath)) {
        $match = [regex]::Match($line, '^\s*([0-9A-Fa-f]{64})\s+\*?((?:platforms/)?\S+\.(?:ps1|psm1|json))\s*\z')
        if (-not $match.Success) { continue }
        $fileName = $match.Groups[2].Value
        $inPlatforms = $fileName.StartsWith('platforms/', [System.StringComparison]::Ordinal)
        $baseName = if ($inPlatforms) { $fileName.Substring('platforms/'.Length) } else { $fileName }
        # a script stands next to this one, a platform file in the platforms folder: nothing else is on the list
        if ($inPlatforms -ne $baseName.EndsWith('.json', [System.StringComparison]::Ordinal)) { continue }
        if (-not (Test-SafeName -Name $baseName)) { continue }
        $filePath = if ($inPlatforms) { [System.IO.Path]::Combine($Directory, 'platforms', $baseName) } else { [System.IO.Path]::Combine($Directory, $baseName) }
        if (-not [System.IO.File]::Exists($filePath)) { $problems.Add("$fileName is listed in SHA256SUMS.txt but is missing."); continue }
        $checked++
        $actual = (Get-FileHash -LiteralPath $filePath -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($actual -ine $match.Groups[1].Value) { $problems.Add("$fileName does not match SHA256SUMS.txt (it was changed after the sums were made).") }
    }
    if ($checked -eq 0) { $problems.Add('SHA256SUMS.txt lists no script files.') }
    return $problems.ToArray()
}

function Get-BackupRootAclWarning {
    # Read-only: reports broad read access (Everyone / Users / Authenticated Users / Domain Users) on the backup folder. The stored
    # configs and .diff files are NOT redacted, so they must be readable only by the account that runs the tool and administrators.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory = $true)][string]$Path)
    $warnings = [System.Collections.Generic.List[string]]::new()
    try {
        if (-not [System.OperatingSystem]::IsWindows()) { return @() }
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        $readMask = [int]([System.Security.AccessControl.FileSystemRights]::ReadData -bor [System.Security.AccessControl.FileSystemRights]::ListDirectory)
        foreach ($rule in @($acl.Access)) {
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
            $who = [string]$rule.IdentityReference.Value
            $sidText = ''
            try { $sidText = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $sidText = '' }
            # Everyone, BUILTIN\Users, Authenticated Users, or any domain's 'Domain Users' (RID 513): compared by SID so localized names work.
            if (-not (($sidText -in @('S-1-1-0', 'S-1-5-32-545', 'S-1-5-11')) -or ($sidText -like 'S-1-5-21-*-513'))) { continue }
            if (([int]$rule.FileSystemRights -band $readMask) -eq 0) { continue }
            $warnings.Add("The backup folder '$Path' is readable by '$who'. Stored configs contain unmasked secrets (password hashes, SNMP communities). Restrict it with Protect-PSCatToolsBackupRoot.ps1.")
        }
    }
    catch { $warnings.Add("The ACL of '$Path' could not be read: $($_.Exception.Message)") }
    return $warnings.ToArray()
}

function Get-FailureKey {
    # Case-insensitive identity of one device + activity pair.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Device, [AllowNull()][AllowEmptyString()][string]$Activity)
    return (([string]$Device).ToLowerInvariant() + '|' + ([string]$Activity).ToLowerInvariant())
}

function ConvertTo-FailureRecord {
    # Normalises one failure entry read from status.json or from a per-device record: every property exists and is a string.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)]$Entry, [AllowEmptyString()][string]$DefaultRunId = '')
    $values = [ordered]@{ Device = ''; Activity = ''; Status = 'Failed'; ErrorCategory = ''; Message = ''; RunId = $DefaultRunId }
    foreach ($name in @($values.Keys)) {
        $property = $Entry.PSObject.Properties[$name]
        if (($null -ne $property) -and (-not [string]::IsNullOrEmpty([string]$property.Value))) { $values[$name] = [string]$property.Value }
    }
    return [pscustomobject]$values
}

function Read-RunStatus {
    # Reads <LogRoot>\status.json. Never throws and changes nothing: Problem holds the reason when the file exists but cannot be used.
    # Failures are normalised records. When the file still says 'Running', that run was interrupted (killed, window closed, PC
    # restarted): its planned items are resolved from the per-device records in <LogRoot>\partial. Finished items keep their real
    # result; unfinished ones are listed as failed with the category 'Interrupted' (an earlier failure of the same item keeps its own
    # category, so an authentication failure never becomes retryable this way).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][string]$LogRoot)
    $state = [ordered]@{ Found = $false; Problem = ''; RunId = ''; State = ''; Interrupted = $false; FileStamp = ''; PlannedCount = 0; FinishedCount = 0; Failures = @(); PartialFiles = @(); Log = @() }
    $statusPath = [System.IO.Path]::Combine($LogRoot, 'status.json')
    if (-not [System.IO.File]::Exists($statusPath)) { return [pscustomobject]$state }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $document = $null
    $statusText = $null
    for ($attempt = 1; ($attempt -le 3) -and ($null -eq $statusText); $attempt++) {
        try { $statusText = [System.IO.File]::ReadAllText($statusPath, $utf8) }
        catch {
            # Another program (antivirus, a monitor) can hold the file for a moment: wait and read again before giving up.
            if ($attempt -eq 3) {
                $state['Problem'] = "The status file of the previous run could not be read ($statusPath): $($_.Exception.Message)"
                return [pscustomobject]$state
            }
            Start-Sleep -Milliseconds 300
        }
    }
    try { $document = ConvertFrom-Json -InputObject $statusText -DateKind String -ErrorAction Stop }
    catch {
        $state['Problem'] = "The status file of the previous run could not be read ($statusPath): $($_.Exception.Message)"
        return [pscustomobject]$state
    }
    if ($null -eq $document) {
        $state['Problem'] = "The status file of the previous run is empty ($statusPath)."
        return [pscustomobject]$state
    }
    $values = @{}
    foreach ($name in @('RunId', 'State', 'FileStamp', 'Failures', 'Planned')) {
        $property = $document.PSObject.Properties[$name]
        if ($null -ne $property) { $values[$name] = $property.Value }
    }
    $state['Found'] = $true
    $state['RunId'] = [string]$values['RunId']
    $state['State'] = [string]$values['State']
    $state['FileStamp'] = [string]$values['FileStamp']
    $failures = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in @($values['Failures'])) {
        if ($null -ne $entry) { $failures.Add((ConvertTo-FailureRecord -Entry $entry -DefaultRunId $state['RunId'])) }
    }
    if ($state['State'] -ne 'Running') {
        $state['Failures'] = $failures.ToArray()
        return [pscustomobject]$state
    }

    $state['Interrupted'] = $true
    $planned = [ordered]@{}
    foreach ($pair in @($values['Planned'])) {
        if ($null -eq $pair) { continue }
        $record = ConvertTo-FailureRecord -Entry $pair
        $planned[(Get-FailureKey -Device $record.Device -Activity $record.Activity)] = $record
    }
    $finished = @{}
    $partialFiles = [System.Collections.Generic.List[string]]::new()
    $recoveredLog = [System.Collections.Generic.List[object]]::new()
    $partialDirectory = [System.IO.Path]::Combine($LogRoot, 'partial')
    if (($state['FileStamp'] -match '^[0-9]{8}-[0-9]{6}\z') -and [System.IO.Directory]::Exists($partialDirectory)) {
        foreach ($file in [System.IO.Directory]::GetFiles($partialDirectory, ($state['FileStamp'] + '-*.json'))) {
            $partialFiles.Add($file)
            try {
                $deviceRecord = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($file, $utf8)) -DateKind String -ErrorAction Stop
                $rows = $deviceRecord.PSObject.Properties['Results']
                if ($null -ne $rows) {
                    foreach ($row in @($rows.Value)) {
                        if ($null -eq $row) { continue }
                        $rowRecord = ConvertTo-FailureRecord -Entry $row -DefaultRunId $state['RunId']
                        $finished[(Get-FailureKey -Device $rowRecord.Device -Activity $rowRecord.Activity)] = $rowRecord
                    }
                }
                $logRows = $deviceRecord.PSObject.Properties['Log']
                if ($null -ne $logRows) { foreach ($logRow in @($logRows.Value)) { if ($null -ne $logRow) { $recoveredLog.Add($logRow) } } }
            }
            catch { continue }   # an unreadable record counts as not finished
        }
    }
    $earlier = @{}
    $resolved = [System.Collections.Generic.List[object]]::new()
    foreach ($failure in $failures) {
        $key = Get-FailureKey -Device $failure.Device -Activity $failure.Activity
        $earlier[$key] = $failure
        if (-not $planned.Contains($key)) { $resolved.Add($failure) }
    }
    $finishedCount = 0
    foreach ($key in @($planned.Keys)) {
        if ($finished.ContainsKey($key)) {
            $finishedCount++
            if ([string]$finished[$key].Status -in @('Failed', 'BlockedByReadOnlyPolicy')) {
                $keepEarlier = (([string]$finished[$key].ErrorCategory -eq 'LoginSkipped') -and $earlier.ContainsKey($key) -and ([string]$earlier[$key].ErrorCategory -eq 'Authentication'))
                if ($keepEarlier) { $resolved.Add($earlier[$key]) } else { $resolved.Add($finished[$key]) }
            }
        }
        elseif ($earlier.ContainsKey($key)) { $resolved.Add($earlier[$key]) }
        else {
            $resolved.Add([pscustomobject][ordered]@{
                    Device = [string]$planned[$key].Device; Activity = [string]$planned[$key].Activity; Status = 'Failed'; ErrorCategory = 'Interrupted'
                    Message = "Run $($state['RunId']) was interrupted before this item finished."; RunId = $state['RunId']
                })
        }
    }
    $state['PlannedCount'] = $planned.Count
    $state['FinishedCount'] = $finishedCount
    $state['Failures'] = $resolved.ToArray()
    $state['PartialFiles'] = $partialFiles.ToArray()
    $state['Log'] = $recoveredLog.ToArray()
    return [pscustomobject]$state
}

function Merge-RunFailure {
    # Pure. Failures of earlier runs that stay on the list after this run: the device + activity pair was NOT run this time and it
    # still exists in the configuration (enabled device that the activity targets). A pair that was run now is replaced by its new
    # result; a pair that no longer exists is dropped. This is what keeps a one-switch run from erasing another switch's failure.
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Previous,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$ScopeKey,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$ValidKey
    )
    $scope = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $ScopeKey) { [void]$scope.Add([string]$key) }
    $valid = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $ValidKey) { [void]$valid.Add([string]$key) }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $kept = [System.Collections.Generic.List[object]]::new()
    foreach ($failure in $Previous) {
        if ($null -eq $failure) { continue }
        $record = ConvertTo-FailureRecord -Entry $failure
        $key = Get-FailureKey -Device $record.Device -Activity $record.Activity
        if ($scope.Contains($key) -or (-not $valid.Contains($key)) -or (-not $seen.Add($key))) { continue }
        $kept.Add([pscustomobject][ordered]@{
                Device = $record.Device; Activity = $record.Activity; Status = $record.Status; ErrorCategory = $record.ErrorCategory
                Message = $record.Message; RunId = $record.RunId; CarriedOver = $true
            })
    }
    return $kept.ToArray()
}

function Get-KeptCauseKey {
    # Pure. Keys of the device + activity pairs whose result in this run is LoginSkipped (no login was sent) while an earlier run
    # recorded a refused login (Authentication) for the same pair. For these the earlier entry stays on the list: being skipped
    # must not turn a refused login into something -RetryFailed retries.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Fresh,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Previous
    )
    $refused = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($failure in $Previous) {
        if ($null -eq $failure) { continue }
        $record = ConvertTo-FailureRecord -Entry $failure
        if ($record.ErrorCategory -eq 'Authentication') { [void]$refused.Add((Get-FailureKey -Device $record.Device -Activity $record.Activity)) }
    }
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($failure in $Fresh) {
        if ($null -eq $failure) { continue }
        $record = ConvertTo-FailureRecord -Entry $failure
        $key = Get-FailureKey -Device $record.Device -Activity $record.Activity
        if (($record.ErrorCategory -eq 'LoginSkipped') -and $refused.Contains($key)) { $keys.Add($key) }
    }
    return $keys.ToArray()
}

function Select-RetryPair {
    # Pure. For -RetryFailed: device name -> names of the activities to re-run. Only failed items whose cause a retry can cure
    # (network, timeout, cut-off capture, interrupted run, login skipped by the lockout guard), limited to the activities named with
    # -ActivityName. Authentication, host-key, policy and folder problems are never selected.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Failure,
        [Parameter(Mandatory = $true)][string[]]$ActivityPattern
    )
    $retryable = @('Network', 'Timeout', 'Incomplete', 'Interrupted', 'LoginSkipped')
    # A switch that is listed with a refused login for ANY activity is left alone altogether: retrying another activity on it
    # would send the refused login again.
    $refusedDevice = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Failure) {
        if ($null -eq $entry) { continue }
        $record = ConvertTo-FailureRecord -Entry $entry
        if ($record.ErrorCategory -eq 'Authentication') { [void]$refusedDevice.Add($record.Device) }
    }
    $map = @{}
    foreach ($entry in $Failure) {
        if ($null -eq $entry) { continue }
        $record = ConvertTo-FailureRecord -Entry $entry
        if (($record.Status -ne 'Failed') -or ($record.ErrorCategory -notin $retryable) -or $refusedDevice.Contains($record.Device)) { continue }
        if ((-not (Test-SafeName -Name $record.Device)) -or (-not (Test-SafeName -Name $record.Activity))) { continue }
        if (-not (Test-NameMatch -Name $record.Activity -Pattern $ActivityPattern)) { continue }
        if (-not $map.ContainsKey($record.Device)) { $map[$record.Device] = [System.Collections.Generic.List[string]]::new() }
        if (-not ($map[$record.Device] -contains $record.Activity)) { $map[$record.Device].Add($record.Activity) }
    }
    return $map
}

function Clear-StalePartialRecord {
    # Deletes the per-device records of an interrupted earlier run. Called only after their content is safely in a new status.json.
    [CmdletBinding()]
    param()
    foreach ($file in @($script:StalePartialFiles)) {
        try { [System.IO.File]::Delete([string]$file) }
        catch { Write-Verbose "Stale per-device record not deleted: $($_.Exception.Message)" }
    }
    $script:StalePartialFiles = @()
}

function Write-RunStatus {
    # <LogRoot>\status.json: one small machine-readable file for monitoring, for the menu and for -RetryFailed.
    # State 'Running' is written just before the first switch is contacted (with the planned items), 'Finished' at the end of a run
    # and 'Fatal' after a fatal stop. Failures = this run's own failures followed by the failures of earlier runs that are still
    # outstanding (CarriedOver = true); OutstandingFailures counts the carried ones. ExitCode is -1 while State is 'Running'.
    # Pid and Host name the process that wrote the file; UpdatedUtc is refreshed each time a switch finishes (the heartbeat),
    # together with DevicesDone / DevicesTotal.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$LogRoot,
        [Parameter(Mandatory = $true)][ValidateSet('Running', 'Finished', 'Fatal')][string]$State,
        [Parameter(Mandatory = $true)]$Summary,
        [Parameter(Mandatory = $true)][int]$ExitCode,
        [AllowEmptyCollection()][object[]]$Failure = @(),
        [AllowEmptyCollection()][object[]]$Carried = @(),
        [AllowEmptyCollection()][object[]]$Planned = @(),
        [AllowEmptyString()][string]$Fatal = '',
        [int]$DevicesDone = -1,
        [int]$DevicesTotal = -1
    )
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $status = [ordered]@{
        Tool                = $script:ToolName
        Version             = $script:ToolVersion
        RunId               = $script:RunId
        State               = $State
        FileStamp           = $script:FileStamp
        StartedUtc          = $script:RunStartUtc.ToString('o', $culture)
        FinishedUtc         = $(if ($State -eq 'Running') { '' } else { [datetime]::UtcNow.ToString('o', $culture) })
        UpdatedUtc          = [datetime]::UtcNow.ToString('o', $culture)
        Pid                 = $PID
        Host                = [Environment]::MachineName
        ExitCode            = $ExitCode
        Summary             = $Summary
        OutstandingFailures = @($Carried).Count
        Failures            = @(@($Failure) + @($Carried))
    }
    if ($State -eq 'Running') { $status['Planned'] = @($Planned) }
    if ($DevicesTotal -ge 0) {
        $status['DevicesDone'] = [Math]::Max(0, $DevicesDone)
        $status['DevicesTotal'] = $DevicesTotal
    }
    if ($Fatal.Length -gt 0) { $status['Fatal'] = $Fatal }
    Write-TextFile -Path ([System.IO.Path]::Combine($LogRoot, 'status.json')) -Content (ConvertTo-Json -InputObject ([pscustomobject]$status) -Depth 6) -Atomic
}

$script:RunStartUtc = [datetime]::UtcNow
$script:RunId = 'PSCat_' + (Get-StampUtc -Moment $script:RunStartUtc)
$script:FileStamp = Get-FileStamp -Moment $script:RunStartUtc
# -LoadOnly: this script was dot-sourced for its functions and constants. Nothing below runs.
if ($LoadOnly) {
    if ($MyInvocation.InvocationName -ne '.') { [Console]::Error.WriteLine('FATAL: -LoadOnly is only for a script that dot-sources this one to use its functions. Nothing was run.'); exit 3 }
    return
}

$script:ExitCode = 3
$script:FinalResults = @()
$script:PostProcessWarnings = 0
$script:OutcomeFixed = $false
$script:RunLock = $null
$script:StatusLogRoot = ''
$script:LockRefused = $false
$script:PreviousFailures = @()        # outstanding failures read from the previous status.json (after the run lock is held)
$script:PreviousStateLoaded = $false
$script:CarriedFailures = @()         # the part of them that is still outstanding after this run
$script:StalePartialFiles = @()       # per-device records of an interrupted earlier run, deleted once the new status is written
$script:RunningMarkerWritten = $false # status.json says 'Running' for THIS run (a fatal stop after that resolves it like an interruption)
$script:RunningStatusArgs = $null     # what the heartbeat re-writes into status.json while the run is going
$script:AdHocRun = $false             # -Command: a one-off run that leaves status.json and the outstanding failures alone
$script:LoadedSettings = $null        # set once settings.json has loaded (a fatal stop after that can still send an alert)

if ($ListPlatforms -or $PSBoundParameters.ContainsKey('PlatformFile')) {
    # A mode of its own, offline: it lists the platform files (or checks one file) with every command they can make the tool
    # send and what the read-only guard says to each. No device is contacted, no secret is read, nothing is written (no log
    # either), and settings.json and inventory.json do not have to be in order. Exit 0: every listed file has the right form
    # and the guard accepts all its commands; 2: at least one does not; 3: the listing could not be made.
    $platformExit = 3
    $platformReport = @()
    try {
        if ($PSBoundParameters.ContainsKey('ActivityName') -or $PSBoundParameters.ContainsKey('Command') -or $ValidateOnly -or $RetryFailed) { throw '-ListPlatforms and -PlatformFile only look at platform files: they cannot be combined with -ActivityName, -Command, -ValidateOnly or -RetryFailed.' }
        if ($ListPlatforms -and $PSBoundParameters.ContainsKey('PlatformFile')) { throw '-ListPlatforms lists the platform files the tool finds; -PlatformFile checks one file. Use one of them.' }
        if ($PSBoundParameters.ContainsKey('PlatformName') -and (-not $ListPlatforms)) { throw '-PlatformName belongs to -ListPlatforms: it names the one platform to list.' }
        $selfTestFailures = @(Invoke-PolicySelfTest)
        if ($selfTestFailures.Count -gt 0) { throw ("Read-only policy self-test FAILED; refusing to run:`n - " + ($selfTestFailures -join "`n - ")) }
        # As in a run: the scripts are compared with SHA256SUMS.txt before the shared module is loaded.
        $platformIntegrity = @()
        try { $platformIntegrity = @(Test-ToolIntegrity -Directory $PSScriptRoot) }
        catch { $platformIntegrity = @("The integrity check could not run: $($_.Exception.Message)") }
        foreach ($problem in $platformIntegrity) { Write-Host "WARNING: $problem" }
        if (($platformIntegrity.Count -gt 0) -and $RequireIntegrity) { throw "File integrity check failed and -RequireIntegrity was given: $($platformIntegrity -join ' ')" }
        $platformModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
        if (-not [System.IO.File]::Exists($platformModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
        Import-Module -Name $platformModule -Force -ErrorAction Stop
        $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
        $reportArgs = @{ ToolRoot = $PSScriptRoot; ConfigPath = $configDirectory }
        if ($PSBoundParameters.ContainsKey('PlatformFile')) { $reportArgs['File'] = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PlatformFile)) }
        if ($PSBoundParameters.ContainsKey('PlatformName')) { $reportArgs['Name'] = $PlatformName }
        $platformReport = @(Get-PlatformReport @reportArgs)
        if ($platformReport.Count -eq 0) { throw 'No platform file matches. The platforms that come with the tool are in the folder platforms next to the scripts; your own are in platforms.local beside settings.json.' }
        foreach ($line in @(Format-PlatformReport -Report $platformReport)) { Write-Host $line }
        $platformExit = if (@($platformReport | Where-Object { -not $_.Passed }).Count -gt 0) { 2 } else { 0 }
    }
    catch {
        $platformExit = 3
        [Console]::Error.WriteLine("FATAL: $(Protect-LogText -Text $_.Exception.Message)")
    }
    if ($PassThru -and ($platformReport.Count -gt 0)) { $platformReport }
    exit $platformExit
}

try {
    # Known before anything can fail: a one-off -Command run never writes status.json and never sends an alert.
    $script:AdHocRun = $PSBoundParameters.ContainsKey('Command')
    $selfTestFailures = @(Invoke-PolicySelfTest)
    if ($selfTestFailures.Count -gt 0) {
        throw ("Read-only policy self-test FAILED; refusing to run:`n - " + ($selfTestFailures -join "`n - "))
    }
    Write-ParentLog -Level 'INFO' -EventName 'PolicySelfTestPassed' -Message 'Built-in read-only policy self-test passed.'

    $integrityProblems = @()
    try { $integrityProblems = @(Test-ToolIntegrity -Directory $PSScriptRoot) }
    catch { $integrityProblems = @("The integrity check could not run: $($_.Exception.Message)") }
    foreach ($problem in $integrityProblems) {
        Write-ParentLog -Level 'WARN' -EventName 'IntegrityCheck' -Message $problem
        Write-Host "WARNING: $problem"
    }
    if (($integrityProblems.Count -gt 0) -and $RequireIntegrity) { throw "File integrity check failed and -RequireIntegrity was given: $($integrityProblems -join ' ')" }

    # Shared helpers (path expansion and checks). The module only reads; it sits next to this script. It is loaded after the
    # integrity check, so that with -RequireIntegrity a changed module is refused before any of its code runs.
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    if ($integrityProblems.Count -eq 0) { Write-ParentLog -Level 'INFO' -EventName 'IntegrityCheck' -Message 'Script files match SHA256SUMS.txt.' }
    if ($PSBoundParameters.ContainsKey('PlatformName')) { throw '-PlatformName belongs to -ListPlatforms: it names the one platform to list.' }

    if (-not $ValidateOnly) {
        $poshSsh = Get-Module -ListAvailable -Name 'Posh-SSH' | Where-Object { $_.Version -ge [version]'4.0.0' } | Select-Object -First 1
        if ($null -eq $poshSsh) { throw 'Posh-SSH 4.0.0 or later is required (Install-PSResource -Name Posh-SSH -Version 4.0.0).' }
    }

    # Resolve -ConfigPath ONCE against the PowerShell location (not the process working directory) and require a fully qualified result.
    $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    if (-not [System.IO.Path]::IsPathFullyQualified($configDirectory)) { throw "ConfigPath '$ConfigPath' could not be resolved to a fully qualified path." }
    if (-not [System.IO.Directory]::Exists($configDirectory)) { throw "ConfigPath directory not found: $configDirectory" }

    # What the tool knows about each device type is in the platform files: the ones that come with the tool (next to the
    # scripts) and your own approved ones (platforms.local beside settings.json).
    Initialize-PlatformTable -ToolRoot $PSScriptRoot -ConfigPath $configDirectory
    $strictPlaceholders = -not $ValidateOnly
    $settingsLoad = Get-Settings -Path ([System.IO.Path]::Combine($configDirectory, 'settings.json')) -Strict $strictPlaceholders
    $settings = $settingsLoad.Settings
    $script:LoadedSettings = $settings
    $inventory = Get-Inventory -Path ([System.IO.Path]::Combine($configDirectory, 'inventory.json')) -Strict $strictPlaceholders
    $activities = @(Get-Activities -Path ([System.IO.Path]::Combine($configDirectory, 'activities.json')))
    foreach ($warning in @($settingsLoad.Warnings) + @($inventory.Warnings)) { if (-not [string]::IsNullOrEmpty($warning)) { Write-Host "WARNING: $warning" } }

    if ($PSBoundParameters.ContainsKey('Command')) {
        # -Command: one-off show commands. They run as a built-in activity, so the same read-only gate and pre-flight apply.
        if ($PSBoundParameters.ContainsKey('ActivityName')) { throw '-Command cannot be combined with -ActivityName: it runs on its own.' }
        if ($RetryFailed) { throw '-Command cannot be combined with -RetryFailed.' }
        if (@($activities | Where-Object { [string]$_.Name -ieq $script:AdHocActivityName }).Count -gt 0) { throw "activities.json has an activity named '$($script:AdHocActivityName)', the name -Command uses. Rename that activity." }
        $adHocCommands = @($Command | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_.Length -gt 0 })
        if ($adHocCommands.Count -eq 0) { throw '-Command contained no command.' }
        $activities = @($activities) + @([pscustomobject]@{
                Name                  = $script:AdHocActivityName
                Type                  = 'Device.CLI.ReadOnlyCommands'
                Description           = 'One-off commands given with -Command'
                TargetGroups          = @()
                TargetDevices         = @('*')
                IncludeStartupConfig  = $false
                Commands              = @($adHocCommands)
                CommandsByVendor      = @{}
                CommandSet            = ''
                Items                 = @()
                CommandTimeoutSeconds = 0
            })
        $selectedActivityNames = @($script:AdHocActivityName)
    }
    elseif (-not $PSBoundParameters.ContainsKey('ActivityName')) {
        # No activity named: all of them (every activity type is read-only).
        $selectedActivityNames = @('*')
        Write-Host "No -ActivityName given: every activity in activities.json runs ($((@($activities | ForEach-Object { [string]$_.Name }) -join ', '))). "
    }
    else {
        # pwsh -File passes an array parameter as ONE string, so 'A,B' arrives as a single value: split it here.
        $selectedActivityNames = @($ActivityName | ForEach-Object { ([string]$_).Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
        if ($selectedActivityNames.Count -eq 0) { throw '-ActivityName contained no activity names.' }
    }
    $retryPairs = $null
    if ($RetryFailed) {
        if ($PSBoundParameters.ContainsKey('DeviceFilter')) { throw '-RetryFailed cannot be combined with -DeviceFilter.' }
        $statusPath = [System.IO.Path]::Combine([string]$settings.Paths.LogRoot, 'status.json')
        $retryState = Read-RunStatus -LogRoot ([string]$settings.Paths.LogRoot)
        if (-not $retryState.Found) { throw "-RetryFailed needs the status file of an earlier run, which was not found or could not be read: $statusPath $($retryState.Problem)" }
        $retryPairs = Select-RetryPair -Failure @($retryState.Failures) -ActivityPattern $selectedActivityNames
        if ($retryPairs.Count -eq 0) {
            $otherPairs = Select-RetryPair -Failure @($retryState.Failures) -ActivityPattern @('*')
            $otherText = ''
            if ($otherPairs.Count -gt 0) {
                $otherNames = @($otherPairs.Values | ForEach-Object { $_ } | Sort-Object -Unique)
                $otherText = " Retryable failures are outstanding for other activities ($($otherNames -join ', ')): name them with -ActivityName, or use -ActivityName '*'."
            }
            $refusedNames = @($retryState.Failures | Where-Object { [string]$_.ErrorCategory -eq 'Authentication' } | ForEach-Object { [string]$_.Device } | Sort-Object -Unique)
            if ($refusedNames.Count -gt 0) { $otherText += " Left alone because a login was refused there: $($refusedNames -join ', '). Once the login is fixed, run the activities they failed in again (a normal run of every activity clears them all)." }
            throw "-RetryFailed: nothing to retry for -ActivityName '$($selectedActivityNames -join ',')'. status.json (last run $([string]$retryState.RunId)) lists no outstanding failure with a network, timeout, cut-off-capture, interrupted-run or skipped-login cause for it (authentication, host-key, policy and folder problems are never retried automatically).$otherText"
        }
        $DeviceFilter = [string[]]@($retryPairs.Keys | Sort-Object)
        $retryItemCount = 0
        foreach ($retryDevice in @($retryPairs.Keys)) { $retryItemCount += @($retryPairs[$retryDevice]).Count }
        Write-Host "Retrying $retryItemCount outstanding item(s) on $($DeviceFilter.Count) device(s): $($DeviceFilter -join ', ')"
    }
    $plan = Resolve-RunPlan -Inventory $inventory -Activity $activities -Settings $settings -ActivityName $selectedActivityNames -DeviceFilter $DeviceFilter -GroupFilter $GroupFilter -OnlyPair $retryPairs
    if ((@($plan.Work).Count -eq 0) -and (@($plan.BlockedResults).Count -eq 0)) {
        throw 'No selected activity targets any selected enabled device (check Targets in activities.json and -ActivityName / -DeviceFilter / -GroupFilter). Nothing to do.'
    }

    if ($ValidateOnly) {
        $blockedRows = @($plan.Rows | Where-Object { -not $_.Allowed })
        Write-Host ($plan.Rows | Select-Object Device, Scope, Role, Allowed, Rule, Command | Format-Table -AutoSize | Out-String -Width 240)
        $platformRows = @($plan.Rows | Where-Object { [string]$_.Scope -ceq '(platform)' })
        $commandRows = @($plan.Rows | Where-Object { [string]$_.Scope -cne '(platform)' })
        Write-Host ("Pre-flight: {0} command(s) checked, {1} blocked by the read-only policy. No network connection was made and no secret was read." -f $commandRows.Count, ($blockedRows.Count - $platformRows.Count))
        if ($platformRows.Count -gt 0) { Write-Host ("Pre-flight: {0} device(s) will fail because their platform file is not approved or not valid: {1}. Look at the file in the menu (option W)." -f $platformRows.Count, (@($platformRows | ForEach-Object { "$($_.Device) ($($_.Vendor))" }) -join ', ')) }
        if ($PassThru) { $script:FinalResults = @($plan.Rows) }
        $script:ExitCode = if ($blockedRows.Count -gt 0) { 2 } else { 0 }
    }
    else {
        foreach ($name in @('BackupRoot', 'OutputRoot', 'LogRoot')) { Initialize-Directory -Path ([string]$settings.Paths[$name]) }
        # Only one run at a time per BackupRoot: two runs would share archive stamps and race on the Current files.
        $lockPath = [System.IO.Path]::Combine([string]$settings.Paths.BackupRoot, '.pscattools.run.lock')
        try { $script:RunLock = [System.IO.FileStream]::new($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None, 1, [System.IO.FileOptions]::DeleteOnClose) }
        catch {
            if ($_.Exception.GetBaseException() -is [System.IO.IOException]) { $script:LockRefused = $true; throw "Another PSCatTools run is already using '$([string]$settings.Paths.BackupRoot)' (lock file $lockPath). Wait for it to finish; nothing was changed." }
            throw
        }
        # From here on a fatal stop may overwrite status.json (config and argument errors above must not wipe the previous run's retry list).
        $script:StatusLogRoot = [string]$settings.Paths.LogRoot
        foreach ($aclWarning in @(Get-BackupRootAclWarning -Path ([string]$settings.Paths.BackupRoot))) {
            Write-ParentLog -Level 'WARN' -EventName 'BackupRootAcl' -Message $aclWarning
            Write-Host "WARNING: $aclWarning"
        }
        $script:LogTextPath = [System.IO.Path]::Combine([string]$settings.Paths.LogRoot, "$($script:RunId).log")
        $script:LogJsonlPath = [System.IO.Path]::Combine([string]$settings.Paths.LogRoot, "$($script:RunId).jsonl")
        Write-ParentLog -Level 'INFO' -EventName 'RunStart' -Message "Run $($script:RunId) started by $([Environment]::UserName) on $([Environment]::MachineName); $(@($plan.Work).Count) device(s) runnable, $(@($plan.BlockedResults).Count) blocked activity result(s)."
        Save-RunLog

        # Failures of earlier runs stay on the list until the same device and activity are run again. They are read here, under the
        # run lock, and written back at the end of this run (or after a fatal stop) together with this run's own results.
        $previousState = Read-RunStatus -LogRoot $script:StatusLogRoot
        $script:PreviousFailures = @($previousState.Failures)
        $script:StalePartialFiles = @($previousState.PartialFiles)
        $script:PreviousStateLoaded = $true
        if (([string]$previousState.Problem).Length -gt 0) {
            # Keep the unreadable file: this run is about to replace status.json, and the old content may still be recoverable by hand.
            $asideText = ''
            try {
                $unreadablePath = [System.IO.Path]::Combine($script:StatusLogRoot, 'status.json')
                if ([System.IO.File]::Exists($unreadablePath)) {
                    $asidePath = [System.IO.Path]::Combine($script:StatusLogRoot, "status.unreadable-$($script:FileStamp).json")
                    [System.IO.File]::Copy($unreadablePath, $asidePath, $true)
                    $asideText = " A copy was kept as $asidePath."
                }
            }
            catch { $asideText = '' }
            Write-ParentLog -Level 'WARN' -EventName 'StatusUnreadable' -Message ([string]$previousState.Problem + $asideText)
            Write-Host "WARNING: $([string]$previousState.Problem) Failures of earlier runs could not be carried over.$asideText"
        }
        if ($previousState.Interrupted) {
            $interruptedText = "The previous run $([string]$previousState.RunId) did not finish (it was interrupted): $($previousState.FinishedCount) of $($previousState.PlannedCount) planned item(s) had completed. The unfinished items are listed as outstanding failures; -RetryFailed re-runs them."
            Write-ParentLog -Level 'WARN' -EventName 'InterruptedRunFound' -Message $interruptedText
            Write-Host "WARNING: $interruptedText"
            Merge-WorkerLog -Entries @($previousState.Log)
        }
        # Every device + activity pair that exists in the configuration now; an outstanding failure for anything else is stale.
        $validKeyList = [System.Collections.Generic.List[string]]::new()
        foreach ($validDevice in @($inventory.Devices | Where-Object { $_.Enabled })) {
            foreach ($validActivity in $activities) {
                if (@(Select-ActivityDevice -Activity $validActivity -Device @($validDevice)).Count -gt 0) { $validKeyList.Add((Get-FailureKey -Device ([string]$validDevice.Name) -Activity ([string]$validActivity.Name))) }
            }
        }
        $validKeys = [string[]]$validKeyList.ToArray()

        $throttle = if ($PSBoundParameters.ContainsKey('ThrottleLimit')) { $ThrottleLimit } else { [int]$settings.Throttle.MaxParallelThreads }
        if ($TrustNewHostKeys -and ($throttle -gt 1)) {
            $throttle = 1
            Write-ParentLog -Level 'WARN' -EventName 'ThrottleForced' -Message '-TrustNewHostKeys forces ThrottleLimit 1 (concurrent writes to the Posh-SSH trusted-host file are not assumed safe).'
        }
        $throttle = [Math]::Max(1, [Math]::Min($throttle, [Math]::Max(1, @($plan.Work).Count)))

        $secrets = [pscustomobject]@{ Credentials = @{}; Enables = @{}; CredentialFailures = @{}; EnableFailures = @{} }
        if (@($plan.Work).Count -gt 0) {
            Initialize-SecretAccess -VaultName ([string]$settings.SecretVaultName)
            if ($PSBoundParameters.ContainsKey('VaultPasswordFile')) { Unlock-RunVault -VaultName ([string]$settings.SecretVaultName) -PasswordFile $VaultPasswordFile }
            $secrets = Resolve-RunSecret -VaultName ([string]$settings.SecretVaultName) -Work @($plan.Work)
            # Fatal pre-flight: if NO credential could be read, every device would fail as 'Secret' and the run would look like a network outage.
            if (($secrets.Credentials.Count -eq 0) -and ($secrets.CredentialFailures.Count -gt 0)) {
                $firstFailure = [string](@($secrets.CredentialFailures.Values)[0])
                $missingNames = (@($secrets.CredentialFailures.Keys | ForEach-Object { [string]$_ } | Sort-Object) -join ', ')
                throw "No credential could be read from the vault '$([string]$settings.SecretVaultName)', so no device was contacted. Saved login(s) asked for: $missingNames. If the vault has no login under that name yet, store one: in the menu choose L and the device. If the vault stayed locked, run again and enter the vault password; with nobody at the keyboard, pass -VaultPasswordFile. First error: $firstFailure"
            }
        }
        # Durable 'run in progress' marker: if this run is killed, the next run and the menu can tell, and know what was planned.
        $plannedPairs = @(foreach ($plannedWork in @($plan.Work)) { foreach ($plannedActivity in @($plannedWork.Activities)) { [pscustomobject][ordered]@{ Device = [string]$plannedWork.Device.Name; Activity = [string]$plannedActivity.Name } } })
        $zeroSummary = [pscustomobject]@{ Total = 0; Succeeded = 0; Changed = 0; Blocked = 0; Failed = 0; FirstBackup = 0 }
        $runningCarried = @($script:PreviousFailures | ForEach-Object { [pscustomobject][ordered]@{ Device = [string]$_.Device; Activity = [string]$_.Activity; Status = [string]$_.Status; ErrorCategory = [string]$_.ErrorCategory; Message = [string]$_.Message; RunId = [string]$_.RunId; CarriedOver = $true } })
        if (-not $script:AdHocRun) {
            try {
                $runningArgs = @{ LogRoot = $script:StatusLogRoot; State = 'Running'; Summary = $zeroSummary; ExitCode = -1; Carried = $runningCarried; Planned = $plannedPairs }
                Write-RunStatus @runningArgs -DevicesDone 0 -DevicesTotal @($plan.Work).Count
                $script:RunningMarkerWritten = $true
                $script:RunningStatusArgs = $runningArgs
                Clear-StalePartialRecord
            }
            catch { Write-RunWarning -EventName 'StatusWriteFailed' -Message "The run-in-progress marker could not be written to status.json: $($_.Exception.Message)" }
        }
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderClaims', [System.Collections.Concurrent.ConcurrentDictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase))
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderGate', [object]::new())   # one worker at a time decides folder ownership
        # Which switch tries a shared login first: one that is known to work, never one that refused it before (Get-LoginProbeRank).
        $probeRank = @{}
        try { $probeRank = Get-LoginProbeRank -DeviceName ([string[]]@($plan.Work | ForEach-Object { [string]$_.Device.Name })) -PreviousFailure @($script:PreviousFailures) -BackupRoot ([string]$settings.Paths.BackupRoot) }
        catch { Write-RunWarning -EventName 'ProbeRankFailed' -Message "The order of the login check could not be worked out (inventory order is used): $($_.Exception.Message)" }
        Write-Host "Contacting $(@($plan.Work).Count) device(s); one line appears as each one finishes."
        $workerResults = @(Invoke-ParallelRun -Work @($plan.Work) -Settings $settings -FileStamp $script:FileStamp -TrustNewHostKeys ([bool]$TrustNewHostKeys) -Throttle $throttle -NewRunspace ([bool]$UseNewRunspace) -Secrets $secrets -ProbeRank $probeRank)
        $script:RunningStatusArgs = $null   # no heartbeat after this point: the final status is written below
        $allResults = @(@($plan.BlockedResults) + $workerResults)

        # The outcome is fixed HERE, before any post-processing, so a prune/report/alert problem can never hide or change it.
        $summary = Get-ResultSummary -Result $allResults
        $script:ExitCode = Get-ExitCode -Summary $summary
        $script:OutcomeFixed = $true
        if ($PassThru) {
            # Fail closed: if masking fails nothing is emitted rather than unmasked diff text.
            try { $script:FinalResults = @(Get-MaskedPassThruResult -Result $allResults -Redact ([bool]$settings.Report.RedactSecretsInReport)) }
            catch {
                $script:FinalResults = @()
                Write-RunWarning -EventName 'PassThruFailed' -Message "-PassThru output was suppressed because the diff text could not be masked: $($_.Exception.Message)"
            }
        }
        Write-ParentLog -Level 'INFO' -EventName 'RunResults' -Message "Total $($summary.Total) | succeeded $($summary.Succeeded) | changed $($summary.Changed) | blocked $($summary.Blocked) | failed $($summary.Failed); exit code $($script:ExitCode)."
        try { Save-RunLog } catch { Write-RunWarning -EventName 'RunLogFailed' -Message "The run log could not be written: $($_.Exception.Message)" }
        try {
            $freshFailures = @($allResults | Where-Object { $_.Status -in @('Failed', 'BlockedByReadOnlyPolicy') } | ForEach-Object {
                    [pscustomobject][ordered]@{ Device = [string]$_.Device; Activity = [string]$_.Activity; Status = [string]$_.Status; ErrorCategory = [string]$_.ErrorCategory; Message = (Protect-LogText -Text ([string]$_.Message)); RunId = $script:RunId; CarriedOver = $false }
                })
            $scopeKeys = [string[]]@($allResults | ForEach-Object { Get-FailureKey -Device ([string]$_.Device) -Activity ([string]$_.Activity) })
            # A switch that was only skipped this time keeps its earlier 'login refused' entry (never retried automatically).
            $keptKeys = [string[]]@(Get-KeptCauseKey -Fresh $freshFailures -Previous @($script:PreviousFailures))
            if ($keptKeys.Count -gt 0) {
                $freshFailures = @($freshFailures | Where-Object { $keptKeys -notcontains (Get-FailureKey -Device ([string]$_.Device) -Activity ([string]$_.Activity)) })
                $scopeKeys = [string[]]@($scopeKeys | Where-Object { $keptKeys -notcontains $_ })
            }
            if ($script:AdHocRun) {
                # A one-off -Command run is not a backup run: status.json and the outstanding failures stay as they were.
                $script:CarriedFailures = @($script:PreviousFailures)
            }
            else {
                $script:CarriedFailures = @(Merge-RunFailure -Previous @($script:PreviousFailures) -ScopeKey $scopeKeys -ValidKey $validKeys)
                Write-RunStatus -LogRoot ([string]$settings.Paths.LogRoot) -State 'Finished' -Summary $summary -ExitCode $script:ExitCode -Failure $freshFailures -Carried $script:CarriedFailures -DevicesDone @($plan.Work).Count -DevicesTotal @($plan.Work).Count
                Clear-StalePartialRecord
            }
            # The run finished normally: the per-device records written during the run are no longer needed.
            foreach ($partialFile in @(Get-ChildItem -LiteralPath ([System.IO.Path]::Combine([string]$settings.Paths.LogRoot, 'partial')) -Filter "$($script:FileStamp)-*.json" -File -ErrorAction SilentlyContinue)) {
                Remove-Item -LiteralPath $partialFile.FullName -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false
            }
        }
        catch { Write-RunWarning -EventName 'StatusWriteFailed' -Message "status.json could not be written: $($_.Exception.Message)" }

        # Every folder in which this run stored or confirmed a configuration: also when the job as a whole failed because one
        # of its two configurations could not be read, so that the archive of the other one does not grow without limit.
        $storedStatuses = @('Changed', 'Unchanged', 'FirstBackup')
        $backupDevices = @($allResults | Where-Object {
                ($_.Type -eq 'Device.Backup.RunningConfig') -and (-not [string]::IsNullOrEmpty([string]$_.Folder)) -and
                (($_.Status -in $storedStatuses) -or (@(@($_.Items) | Where-Object { ($null -ne $_) -and ([string]$_.Status -in $storedStatuses) }).Count -gt 0))
            } | ForEach-Object { [string]$_.Folder } | Sort-Object -Unique)
        if ($backupDevices.Count -gt 0) {
            try {
                $prune = Invoke-ArchivePrune -BackupRoot ([string]$settings.Paths.BackupRoot) -DeviceName $backupDevices -KeepCount ([int]$settings.Retention.ArchiveKeepCount) -KeepDays ([int]$settings.Retention.ArchiveKeepDays)
                Write-ParentLog -Level 'INFO' -EventName 'ArchivePrune' -Message "Archive prune: $($prune.Candidates) expired file(s) found, $($prune.Deleted) deleted, $($prune.Failed) failed (-WhatIf/-Confirm decide deletion)."
                if ($prune.Failed -gt 0) { Write-RunWarning -EventName 'ArchivePruneFailed' -Message "Archive prune could not delete $($prune.Failed) file(s); first error: $(@($prune.Errors)[0])" }
            }
            catch { Write-RunWarning -EventName 'ArchivePruneFailed' -Message "Archive prune failed: $($_.Exception.Message)" }
        }

        try {
            $sharedFolders = @($allResults | Where-Object { $_.Status -in $script:SuccessStatuses } | Select-Object -Property Folder, Device -Unique | Group-Object -Property Folder | Where-Object { $_.Count -gt 1 })
            foreach ($shared in $sharedFolders) { Write-RunWarning -EventName 'FolderCollision' -Message "Devices share the folder '$($shared.Name)': $((@($shared.Group | ForEach-Object { $_.Device }) -join ', ')). Their files are mixed; give each device a unique hostname." }
            # A device-reported hostname that equals ANOTHER inventory device's name would also mix files (that name is the fallback folder).
            $inventoryNames = @($inventory.Devices | ForEach-Object { [string]$_.Name })
            foreach ($row in @($allResults | Where-Object { $_.Status -in $script:SuccessStatuses } | Select-Object -Property Device, Folder -Unique)) {
                if (($row.Folder -ne $row.Device) -and ($inventoryNames -contains $row.Folder)) { Write-RunWarning -EventName 'FolderCollision' -Message "Device '$($row.Device)' reported the hostname '$($row.Folder)', which is also the inventory name of another device; their files can mix." }
            }
        }
        catch { Write-RunWarning -EventName 'FolderCheckFailed' -Message "The folder-collision check failed: $($_.Exception.Message)" }

        $runEndUtc = [datetime]::UtcNow
        $runInfo = @{
            RunId           = $script:RunId
            Host            = [Environment]::MachineName
            StartUtc        = $script:RunStartUtc.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
            EndUtc          = $runEndUtc.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
            DurationSeconds = [Math]::Round(($runEndUtc - $script:RunStartUtc).TotalSeconds, 1)
            Activities      = ($selectedActivityNames -join ', ')
        }
        # What the saved configs say about every switch (last good backup, unsaved changes, who changed it): read from disk, after the run.
        $reportExtra = @{ Outstanding = @($script:CarriedFailures); Fleet = @(); StaleDays = [int]$settings.Report.StaleBackupDays }
        try {
            $enabledNames = [string[]]@($inventory.Devices | Where-Object { $_.Enabled } | ForEach-Object { [string]$_.Name })
            # the rules for each saved config go by the platform its backup recorded (last-backup.json)
            $platformAudit = [hashtable]::new([System.StringComparer]::Ordinal)
            $platformSecret = [hashtable]::new([System.StringComparer]::Ordinal)
            foreach ($platformName in @($script:PlatformTable.Keys)) {
                $platformRecord = $script:PlatformTable[$platformName]
                if ($platformRecord.Usable -and ($null -ne $platformRecord.Definition)) {
                    $platformAudit[[string]$platformName] = [string]$platformRecord.Definition['Audit']
                    if (@($platformRecord.Definition['Secrets']).Count -gt 0) { $platformSecret[[string]$platformName] = [string[]]@($platformRecord.Definition['Secrets']) }
                }
            }
            $reportExtra['Fleet'] = @(Get-PSCatToolsFleetAudit -BackupRoot ([string]$settings.Paths.BackupRoot) -DeviceName $enabledNames -StaleDays ([int]$settings.Report.StaleBackupDays) -PlatformAudit $platformAudit -PlatformSecret $platformSecret)
        }
        catch { Write-RunWarning -EventName 'FleetOverviewFailed' -Message "The overview of all switches could not be built: $($_.Exception.Message)" }
        $reportPath = ''
        try {
            $candidatePath = Join-SafePath -Root ([string]$settings.Paths.OutputRoot) -Child @('Reports', "$($script:RunId).html")
            Write-TextFile -Path $candidatePath -Content (New-HtmlReport -Result $allResults -Summary $summary -RunInfo $runInfo -Settings $settings -Extra $reportExtra)
            $reportPath = $candidatePath
            Write-ParentLog -Level 'INFO' -EventName 'ReportWritten' -Message "HTML report: $reportPath"
        }
        catch { Write-RunWarning -EventName 'ReportFailed' -Message "HTML report could not be written: $($_.Exception.Message)" }
        if (-not $script:AdHocRun) {
            # A long run can outlast the vault's unlock time: unlock again before the alert reads its own secrets.
            if ($PSBoundParameters.ContainsKey('VaultPasswordFile') -and ([bool]$settings.Alerting.Smtp.Enabled -or [bool]$settings.Alerting.Webhook.Enabled)) {
                try { Unlock-RunVault -VaultName ([string]$settings.SecretVaultName) -PasswordFile $VaultPasswordFile }
                catch { Write-RunWarning -EventName 'VaultUnlockFailed' -Message "The vault could not be unlocked again for the alert: $($_.Exception.Message)" }
            }
            try { Send-RunAlert -Result $allResults -Summary $summary -RunInfo $runInfo -Settings $settings -ReportPath $reportPath -Extra $reportExtra }
            catch { Write-RunWarning -EventName 'AlertFailed' -Message "Alerting failed: $($_.Exception.Message)" }
        }

        Write-Host ($allResults | Sort-Object -Property Device, Activity | Select-Object Device, Folder, Activity, Status, Added, Removed, Message | Format-Table -AutoSize | Out-String -Width 240)
        if ($script:AdHocRun) {
            # -Command: show what the switches answered (the same text that was saved per switch).
            foreach ($entry in @($allResults | Sort-Object -Property Device)) {
                foreach ($file in @($entry.Files)) {
                    try { Write-Host ([System.IO.File]::ReadAllText([string]$file, [System.Text.UTF8Encoding]::new($false)).TrimEnd()); Write-Host '' }
                    catch { Write-Host "(the saved answer of $([string]$entry.Device) could not be read: $($_.Exception.Message))" }
                }
            }
        }
        # Commands that took longer than Throttle.SlowCommandSeconds: said here as well, because the log is rarely read
        # while everything still works.
        $slowEntries = @($script:ParentLog | Where-Object { ($null -ne $_) -and ([string]$_.event -eq 'SlowCommand') })
        if ($slowEntries.Count -gt 0) {
            $slowList = @($slowEntries | Select-Object -First 5 | ForEach-Object { "{0} '{1}' ({2} s)" -f [string]$_.device, [string]$_.data['command'], ([double]$_.data['seconds']).ToString('0.#', [System.Globalization.CultureInfo]::InvariantCulture) })
            $slowMore = if ($slowEntries.Count -gt $slowList.Count) { " and $($slowEntries.Count - $slowList.Count) more" } else { '' }
            Write-Host ("NOTE: {0} command(s) took longer than {1} s (settings Throttle.SlowCommandSeconds): {2}{3}. A command that reaches its time limit ends the session of that device; the log has a SlowCommand line for each." -f $slowEntries.Count, [int]$settings.Throttle.SlowCommandSeconds, ($slowList -join '; '), $slowMore)
        }
        $overdueNames = @($reportExtra['Fleet'] | Where-Object { ($null -ne $_) -and $_.Overdue } | ForEach-Object { [string]$_.Device })
        if ($overdueNames.Count -gt 0) { Write-Host ("NOTE: the last good backup of {0} device(s) is older than {1} day(s): {2}" -f $overdueNames.Count, [int]$settings.Report.StaleBackupDays, ($overdueNames -join ', ')) }
        Write-Host ("Run {0}: total {1} | succeeded {2} | changed {3} | blocked {4} | failed {5} | report {6} | post-processing warnings {7}" -f $script:RunId, $summary.Total, $summary.Succeeded, $summary.Changed, $summary.Blocked, $summary.Failed, $(if ($reportPath.Length -gt 0) { $reportPath } else { 'none' }), $script:PostProcessWarnings)
        $headline = if (($summary.Failed + $summary.Blocked) -eq 0) { 'No failures.' } else { "$($summary.Failed + $summary.Blocked) item(s) need attention (see Message / Hint in the report)." }
        Write-Host ("RESULT: {0} {1} changed, {2} first backup(s), {3} failed, {4} blocked." -f $headline, $summary.Changed, $summary.FirstBackup, $summary.Failed, $summary.Blocked)
        if (@($script:CarriedFailures).Count -gt 0) {
            Write-Host ("NOTE: {0} failure(s) from earlier runs are still outstanding (menu option S lists them; -RetryFailed re-runs the retryable ones)." -f @($script:CarriedFailures).Count)
        }
        Write-ParentLog -Level 'INFO' -EventName 'RunEnd' -Message "Run finished with exit code $($script:ExitCode); $(@($script:CarriedFailures).Count) earlier failure(s) still outstanding."
    }
}
catch {
    if (-not $script:OutcomeFixed) { $script:ExitCode = 3 }   # once results exist, a late problem must not turn them into 'fatal'
    Write-ParentLog -Level 'ERROR' -EventName 'FatalError' -Message $_.Exception.Message
    [Console]::Error.WriteLine("FATAL: $(Protect-LogText -Text $_.Exception.Message)")
    # A fatal stop must not leave the previous run's healthy status.json in place (monitoring would see a stale success), and it must
    # not erase the failures that are still outstanding from earlier runs: they are written back unchanged.
    # Not written when another run holds the lock (that run owns the file) or when the log folder is unknown.
    $fatalText = Protect-LogText -Text $_.Exception.Message
    if ((-not $script:OutcomeFixed) -and (-not $script:LockRefused) -and (-not $ValidateOnly) -and (-not $script:AdHocRun) -and ($script:StatusLogRoot.Length -gt 0)) {
        try {
            if (-not $script:PreviousStateLoaded) {
                $lateState = Read-RunStatus -LogRoot $script:StatusLogRoot
                $script:PreviousFailures = @($lateState.Failures)
                $script:StalePartialFiles = @($lateState.PartialFiles)
            }
            elseif ($script:RunningMarkerWritten) {
                # The marker of THIS run is on disk: resolve it like an interrupted run, so a switch that had finished keeps its
                # result and the items that did not finish are listed (category Interrupted) instead of vanishing.
                $ownState = Read-RunStatus -LogRoot $script:StatusLogRoot
                if ($ownState.Interrupted -and ([string]$ownState.RunId -eq $script:RunId)) {
                    $script:PreviousFailures = @($ownState.Failures)
                    $script:StalePartialFiles = @($ownState.PartialFiles)
                }
            }
            $fatalCarried = @($script:PreviousFailures | ForEach-Object { [pscustomobject][ordered]@{ Device = [string]$_.Device; Activity = [string]$_.Activity; Status = [string]$_.Status; ErrorCategory = [string]$_.ErrorCategory; Message = [string]$_.Message; RunId = [string]$_.RunId; CarriedOver = $true } })
            $fatalSummary = [pscustomobject]@{ Total = 0; Succeeded = 0; Changed = 0; Blocked = 0; Failed = 0; FirstBackup = 0 }
            Write-RunStatus -LogRoot $script:StatusLogRoot -State 'Fatal' -Summary $fatalSummary -ExitCode 3 -Carried $fatalCarried -Fatal $fatalText
            Clear-StalePartialRecord
        }
        catch { Write-Verbose 'Fatal status.json could not be written.' }
    }
    # Unattended runs (started with -VaultPasswordFile): tell someone that the run did not happen. Best effort: the alert's
    # own secrets may be what failed. A run started by hand shows its error on the screen and sends nothing.
    if ((-not $script:OutcomeFixed) -and (-not $ValidateOnly) -and (-not $script:AdHocRun) -and $PSBoundParameters.ContainsKey('VaultPasswordFile') -and ($script:LoadedSettings -is [hashtable])) {
        try {
            $fatalInfo = @{ RunId = $script:RunId; Host = [Environment]::MachineName }
            $fatalZero = [pscustomobject]@{ Total = 0; Succeeded = 0; Changed = 0; Blocked = 0; Failed = 0; FirstBackup = 0 }
            Send-RunAlert -Result @() -Summary $fatalZero -RunInfo $fatalInfo -Settings $script:LoadedSettings -Fatal $fatalText
        }
        catch { [Console]::Error.WriteLine("WARNING: the alert about the fatal stop could not be sent: $(Protect-LogText -Text $_.Exception.Message)") }
    }
}
finally {
    try { Save-RunLog } catch { [Console]::Error.WriteLine("WARNING: could not write the run log: $($_.Exception.Message)") }
    if ($null -ne $script:RunLock) { try { $script:RunLock.Dispose() } catch { Write-Verbose 'Run lock release failed.' } }
}

if ($PassThru -and (@($script:FinalResults).Count -gt 0)) { $script:FinalResults }
exit $script:ExitCode

#endregion 16 Main
