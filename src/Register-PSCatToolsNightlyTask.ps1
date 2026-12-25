# CHANGE ACTION — registers ONE Windows scheduled task that runs the read-only PSCatTools backup every day at the time you give (with -Force it replaces a task of the same name). Nothing else is changed.
#Requires -Version 7.6
<#
.SYNOPSIS
    Register-PSCatToolsNightlyTask - creates the daily scheduled task for the unattended PSCatTools run.

.DESCRIPTION
    Phase 2 (CHANGE) of setting up the unattended run. Run Get-PSCatToolsNightlyTask.ps1 before (discovery) and after (verify).

    The task runs, as the account that runs this script:
        pwsh.exe -NoLogo -NoProfile -NonInteractive -File Invoke-PSCatToolsReadOnly.ps1 -ConfigPath <folder>
                 -VaultPasswordFile <file> -RequireIntegrity [-ActivityName <names>]
    It always runs as the account that registers it, because the vault, the trusted SSH host keys and the saved vault
    password file belong to one Windows account. Sign in as the account that should run the backups, then run this.

    -LogonType has no default, because the two choices behave differently:
      Interactive  The task runs only while this account is signed in (a locked screen is fine). No Windows password is
                   asked for or stored. Use it on a PC where the account stays signed in.
      Password     The task also runs when nobody is signed in. Windows asks for this account's Windows password once, in
                   its own credential prompt, and Task Scheduler stores it. This script hands the password to
                   Register-ScheduledTask, which takes it as plain text in memory; it is not written to disk by this script.
    The 'do not store the password' type (S4U) is not offered: Microsoft documents that it has no access to the network or
    to encrypted files, and this task needs both.

    Before it registers anything the script checks, read-only: Windows, the tool and the saved vault password file exist,
    the password file is readable by this account, and no task of that name exists (unless -Force).
    Register-ScheduledTask has no -WhatIf of its own; this script's -WhatIf prints the full plan and registers nothing.

.PARAMETER At
    Time of day the task starts, for example 02:30. Mandatory: there is no default time.
.PARAMETER LogonType
    Interactive or Password (see above). Mandatory.
.PARAMETER TaskName
    Name of the task (default: PSCatTools nightly backup). It is created in the root folder of Task Scheduler.
.PARAMETER ActivityName
    Activities to run, for example -ActivityName 'Backup.Running,Report.Mac' (several names in one string, separated by
    commas, as pwsh -File passes them). Left out, the task runs every activity in activities.json.
.PARAMETER ConfigPath
    Folder that holds the tool and its JSON files (default: this script's folder).
.PARAMETER VaultPasswordFile
    The file written by Save-PSCatToolsVaultPassword.ps1 (default: %LOCALAPPDATA%\PSCatTools\vault-password.xml).
.PARAMETER ExecutionTimeLimitHours
    Task Scheduler stops the run after this many hours (default 6).
.PARAMETER WakeToRun
    Let Task Scheduler wake the PC from sleep to run the task. Without it, a PC that is asleep at that time runs the task
    late, when it next wakes up. The task always runs on battery power as well as on mains.
.PARAMETER Force
    Replace an existing task of the same name. Without it an existing task stops the script.

.EXAMPLE
    pwsh -NoProfile -File .\Register-PSCatToolsNightlyTask.ps1 -At 02:30 -LogonType Password -WhatIf
    Prints what would be registered. Remove -WhatIf to register it.

.NOTES
    Tested floor : PowerShell 7.6 on Windows with the ScheduledTasks module. NOT RUN: parsed and linted on Linux only.
    Cmdlets used : Import-Module, Import-Clixml, Get-Process, Get-Credential, Get-ScheduledTask, New-ScheduledTaskAction,
                   New-ScheduledTaskTrigger, New-ScheduledTaskSettingsSet, New-ScheduledTaskPrincipal, Register-ScheduledTask,
                   New-TimeSpan, Write-Host.
    Exit codes   : 0 = registered (or -WhatIf plan shown) | 1 = stopped, nothing registered | 3 = error.
    Expected     : the plan (account, time, command line), then 'REGISTERED: \<name>' and the next step.
    Undo         : Unregister-ScheduledTask -TaskName '<name>' (a change action of its own; not done by this script).
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory = $true)]
    [datetime]$At,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Interactive', 'Password')]
    [string]$LogonType,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9 ._-]{0,100}$')]
    [string]$TaskName = 'PSCatTools nightly backup',

    [ValidateNotNullOrEmpty()]
    [string[]]$ActivityName,

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidateNotNullOrEmpty()]
    [string]$VaultPasswordFile = '%LOCALAPPDATA%\PSCatTools\vault-password.xml',

    [ValidateRange(1, 72)]
    [int]$ExecutionTimeLimitHours = 6,

    [switch]$WakeToRun,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$exitCode = 3

try {
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    if (-not $IsWindows) { throw 'This script runs on Windows only (it uses the ScheduledTasks module).' }
    Import-Module -Name 'ScheduledTasks' -ErrorAction Stop

    $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    $toolPath = [System.IO.Path]::Combine($configDirectory, 'Invoke-PSCatToolsReadOnly.ps1')
    if (-not [System.IO.File]::Exists($toolPath)) { throw "Invoke-PSCatToolsReadOnly.ps1 was not found in $configDirectory." }
    $passwordFile = Expand-PSCatToolsPath -Value $VaultPasswordFile
    if (Test-PSCatToolsUnsetVariable -Value $passwordFile) { throw "-VaultPasswordFile '$VaultPasswordFile' names an environment variable that is not set for this account." }
    $passwordFile = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($passwordFile))
    if (-not [System.IO.File]::Exists($passwordFile)) { throw "The saved vault password file was not found: $passwordFile. Run Save-PSCatToolsVaultPassword.ps1 first, as this account." }
    $saved = $null
    try { $saved = Import-Clixml -LiteralPath $passwordFile -ErrorAction Stop }
    catch { throw "The saved vault password file cannot be read by this account ($passwordFile): $($_.Exception.Message). It must be written by the account that runs the task: run Save-PSCatToolsVaultPassword.ps1 as this account." }
    if ($saved -isnot [System.Security.SecureString]) { throw "The file $passwordFile does not hold a saved vault password. Run Save-PSCatToolsVaultPassword.ps1 again." }
    # A folder path may end in a backslash; directly before the closing quote that would swallow the quote on the command line.
    $configDirectory = [System.IO.Path]::TrimEndingDirectorySeparator($configDirectory)
    foreach ($value in @($toolPath, $configDirectory, $passwordFile)) {
        if ($value.Contains('"')) { throw "A path with a double quote cannot be put on the task's command line: $value" }
    }
    $quote = {
        # One command-line argument in double quotes. A backslash at the very end (the top of a drive, C:\) is doubled, so
        # that it is not read as escaping the closing quote.
        param([string]$Value)
        if ($Value.EndsWith('\')) { return '"' + $Value + '\"' }
        return '"' + $Value + '"'
    }
    $activityNames = [string[]]@()
    if ($PSBoundParameters.ContainsKey('ActivityName')) {
        # pwsh -File passes 'A,B' as one string: split it here, then check every name.
        $activityNames = [string[]]@($ActivityName | ForEach-Object { ([string]$_).Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
        if ($activityNames.Count -eq 0) { throw '-ActivityName contained no activity name.' }
        foreach ($name in $activityNames) {
            if ($name -notmatch '^[A-Za-z0-9*?][A-Za-z0-9._*?-]{0,63}$') { throw "-ActivityName '$name' is not a name that can be put on the task's command line (letters, digits, . _ - and the wildcards * ?)." }
        }
    }

    $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $pwshPath = [string](Get-Process -Id $PID).Path
    if ([string]::IsNullOrEmpty($pwshPath) -or (-not [System.IO.File]::Exists($pwshPath))) { throw 'The path of the running pwsh.exe could not be worked out.' }
    $argumentText = '-NoLogo -NoProfile -NonInteractive -File {0} -ConfigPath {1} -VaultPasswordFile {2} -RequireIntegrity' -f (& $quote $toolPath), (& $quote $configDirectory), (& $quote $passwordFile)
    if ($activityNames.Count -gt 0) { $argumentText += ' -ActivityName {0}' -f (& $quote ($activityNames -join ',')) }

    $existing = @(Get-ScheduledTask -TaskName $TaskName -TaskPath '\' -ErrorAction SilentlyContinue)
    Write-Host 'PLAN'
    Write-Host "  Task      : \$TaskName (root folder of Task Scheduler)$(if ($existing.Count -gt 0) { ' - a task of this name EXISTS' })"
    Write-Host "  Runs as   : $account, logon type $LogonType$(if ($LogonType -eq 'Interactive') { ' (only while this account is signed in)' } else { ' (also when nobody is signed in; Windows stores the account password)' })"
    Write-Host "  Starts    : every day at $($At.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)) local time; stopped after $ExecutionTimeLimitHours h; no second copy while one is running; started late if the PC was off; runs on battery too; $(if ($WakeToRun) { 'wakes the PC from sleep' } else { 'does not wake a sleeping PC' })"
    Write-Host "  Program   : $pwshPath"
    # A PowerShell from the Microsoft Store lives in a folder that carries its version number. After an update that folder
    # is gone, and a task that names it no longer starts.
    if ($pwshPath -match '(?i)\\WindowsApps\\') {
        Write-Host '  WARNING   : this PowerShell was installed from the Microsoft Store. Its program path holds the version number and changes' -ForegroundColor Yellow
        Write-Host '              with every update; the task then no longer starts. For a nightly task, install PowerShell with the MSI package,' -ForegroundColor Yellow
        Write-Host '              or register the task again (-Force) after each update. Get-PSCatToolsNightlyTask.ps1 says when the program is missing.' -ForegroundColor Yellow
    }
    Write-Host "  Arguments : $argumentText"
    Write-Host "  Start in  : $configDirectory"

    if (($existing.Count -gt 0) -and (-not $Force)) {
        Write-Host 'STOPPED: a task of this name already exists. Nothing was registered. Look at it with Get-PSCatToolsNightlyTask.ps1; use -Force to replace it.'
        $exitCode = 1
    }
    elseif (-not $PSCmdlet.ShouldProcess("\$TaskName", "Register the daily scheduled task (runs the read-only PSCatTools backup as $account)")) {
        Write-Host 'Plan only: nothing was registered.'
        $exitCode = 0
    }
    else {
        $action = New-ScheduledTaskAction -Execute $pwshPath -Argument $argumentText -WorkingDirectory $configDirectory
        $trigger = New-ScheduledTaskTrigger -Daily -At $At
        # Without the two battery switches a task does not start on battery power and is stopped when the PC goes on battery.
        $settingsSet = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -WakeToRun:$WakeToRun -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours $ExecutionTimeLimitHours)
        $description = 'PSCatTools: read-only backup of switch configurations (Invoke-PSCatToolsReadOnly.ps1). Registered by Register-PSCatToolsNightlyTask.ps1.'
        if ($LogonType -eq 'Interactive') {
            $principal = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Limited
            [void](Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Action $action -Trigger $trigger -Settings $settingsSet -Principal $principal -Description $description -Force:$Force -ErrorAction Stop)
        }
        else {
            $credential = Get-Credential -UserName $account -Message "Windows password of $account. Task Scheduler stores it so the task can run when nobody is signed in."
            if (($null -eq $credential) -or ($credential.Password.Length -eq 0)) { throw 'No Windows password was given. Nothing was registered.' }
            if ([string]$credential.UserName -ine $account) { throw "The task must run as $account (the account that owns the vault and the saved password file), not as $([string]$credential.UserName). Nothing was registered." }
            [void](Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Action $action -Trigger $trigger -Settings $settingsSet -User $account -Password ($credential.GetNetworkCredential().Password) -RunLevel Limited -Description $description -Force:$Force -ErrorAction Stop)
        }
        Write-Host "REGISTERED: \$TaskName"
        Write-Host 'Next: run Get-PSCatToolsNightlyTask.ps1 to verify. After the first night, its last result should be 0 (or 1 if a switch failed).'
        $exitCode = 0
    }
}
catch {
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
    $exitCode = 3
}
exit $exitCode
