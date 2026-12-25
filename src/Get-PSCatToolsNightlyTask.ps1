#Requires -Version 7.6
<#
.SYNOPSIS
    Get-PSCatToolsNightlyTask - READ-ONLY. Shows the scheduled task for the unattended PSCatTools run, the saved vault
    password file and the last run, with OK / CHECK per line.

.DESCRIPTION
    Phase 1 (discovery, the before-snapshot) and phase 3 (verify) of setting up the unattended run. The change scripts are
    Save-PSCatToolsVaultPassword.ps1 and Register-PSCatToolsNightlyTask.ps1. Nothing is created, changed or deleted here.

    It shows:
      Task      whether the task exists, who it runs as and how (logon type), when it starts, what it runs, its last
                result and next run.
      Password  whether the saved vault password file exists and can be read by the account running this script.
      Vault     which vault settings.json names and which module serves it.
      Last run  State, finish time and exit code from status.json.

    -TestUnlock also unlocks the vault with the saved file. That affects this PowerShell session only (nothing on disk), and
    it proves the file holds the right password.

    Pass criteria for the verify phase: every line reads OK, 'Runs as' is the account you are signed in as, 'Arguments' names
    this folder's Invoke-PSCatToolsReadOnly.ps1, and after the first scheduled night 'Last result' is 0 or 1.

.PARAMETER TaskName
    Name of the task (default: PSCatTools nightly backup), in the root folder of Task Scheduler.
.PARAMETER ConfigPath
    Folder that holds the tool and settings.json (default: this script's folder).
.PARAMETER VaultPasswordFile
    The file written by Save-PSCatToolsVaultPassword.ps1 (default: %LOCALAPPDATA%\PSCatTools\vault-password.xml).
.PARAMETER TestUnlock
    Unlock the vault with the saved file, for this session only, to prove the file works.

.NOTES
    Tested floor : PowerShell 7.6 on Windows with the ScheduledTasks module. NOT RUN: parsed and linted on Linux only.
    Cmdlets used : Import-Module, Get-ScheduledTask, Get-ScheduledTaskInfo, Import-Clixml, Get-SecretVault, Unlock-SecretStore
                   (only with -TestUnlock), Get-Content, ConvertFrom-Json, Write-Host.
    Exit codes   : 0 = every check OK | 1 = at least one CHECK | 3 = error.
    Expected     : before the change: 'CHECK  Task: not registered' and 'CHECK  Password file: not found'. After it: all OK.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9 ._-]{0,100}$')]
    [string]$TaskName = 'PSCatTools nightly backup',

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [ValidateNotNullOrEmpty()]
    [string]$VaultPasswordFile = '%LOCALAPPDATA%\PSCatTools\vault-password.xml',

    [switch]$TestUnlock
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Problems = 0

function Write-Check {
    # One result line. Ok = $true prints OK, $false prints CHECK and counts as a problem, $null prints an information line.
    [CmdletBinding()]
    param(
        [AllowNull()]$Ok,
        [Parameter(Mandatory = $true)][string]$Text
    )
    if ($null -eq $Ok) { Write-Host "  --     $Text"; return }
    if ($Ok) { Write-Host "  OK     $Text" }
    else { $script:Problems++; Write-Host "  CHECK  $Text" }
}

$exitCode = 3
try {
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    if (-not $IsWindows) { throw 'This script runs on Windows only (it uses the ScheduledTasks module).' }
    Import-Module -Name 'ScheduledTasks' -ErrorAction Stop

    $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    $toolPath = [System.IO.Path]::Combine($configDirectory, 'Invoke-PSCatToolsReadOnly.ps1')
    Write-Host "PSCatTools unattended run (read-only check) as $account on $([System.Environment]::MachineName)"

    Write-Host ''
    Write-Host "Task \$TaskName"
    $task = @(Get-ScheduledTask -TaskName $TaskName -TaskPath '\' -ErrorAction SilentlyContinue) | Select-Object -First 1
    if ($null -eq $task) { Write-Check -Ok $false -Text 'Task: not registered. Run Register-PSCatToolsNightlyTask.ps1 (with -WhatIf first).' }
    else {
        Write-Check -Ok ([string]$task.State -ne 'Disabled') -Text "State: $([string]$task.State)"
        $runsAs = [string]$task.Principal.UserId
        $sameAccount = ($runsAs -ieq $account) -or ($runsAs -ieq ($account.Split('\')[-1]))
        Write-Check -Ok $sameAccount -Text "Runs as: $runsAs, logon type $([string]$task.Principal.LogonType), run level $([string]$task.Principal.RunLevel)$(if (-not $sameAccount) { " - not the account running this check ($account); the vault and the password file belong to one account" })"
        if ([string]$task.Principal.LogonType -eq 'S4U') { Write-Check -Ok $false -Text 'Logon type S4U has no access to the network or to encrypted files (Microsoft): the run cannot work. Register the task again with -LogonType Password or Interactive.' }
        foreach ($action in @($task.Actions)) {
            $arguments = [string]$action.Arguments
            # A full path can be looked at: when the file is gone (PowerShell was updated or removed), the task cannot start.
            $program = [string]$action.Execute
            $programOk = $null
            if ([System.IO.Path]::IsPathFullyQualified($program)) { $programOk = [System.IO.File]::Exists($program) }
            Write-Check -Ok $programOk -Text "Program: $program$(if ($programOk -eq $false) { ' - this file is not there. PowerShell was updated or removed: register the task again with Register-PSCatToolsNightlyTask.ps1 -Force.' })"
            Write-Check -Ok ($arguments.IndexOf($toolPath, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -Text "Arguments: $arguments"
            Write-Check -Ok ($arguments -match '(?i)\s-NonInteractive(\s|$)') -Text 'Runs with -NonInteractive (a prompt would otherwise hang the task)'
            Write-Check -Ok ($arguments -match '(?i)\s-VaultPasswordFile\s') -Text 'Passes -VaultPasswordFile (unlocks the vault with nobody at the keyboard)'
        }
        foreach ($trigger in @($task.Triggers)) { Write-Check -Ok ([bool]$trigger.Enabled) -Text "Trigger: starts $([string]$trigger.StartBoundary), enabled $([string]$trigger.Enabled)" }
        Write-Check -Ok $null -Text "Settings: time limit $([string]$task.Settings.ExecutionTimeLimit), second copy $([string]$task.Settings.MultipleInstances), start late if missed $([string]$task.Settings.StartWhenAvailable)"
        $info = Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath '\' -ErrorAction Stop
        $lastResult = [long]$info.LastTaskResult
        $neverRan = ($lastResult -eq 267011)   # 0x41303: the task has not run yet
        $meaning = switch ($lastResult) { 0 { 'all succeeded' } 1 { 'at least one item failed: see the report' } 2 { 'something was blocked by the read-only guard' } 3 { 'fatal: the run did not happen (vault, configuration or integrity)' } 267011 { 'has not run yet' } 267009 { 'is running now' } default { 'not a PSCatTools exit code: see Task Scheduler history' } }
        Write-Check -Ok ($neverRan -or ($lastResult -in @(0, 1, 267009))) -Text "Last result: $lastResult ($meaning); last run $([string]$info.LastRunTime); next run $([string]$info.NextRunTime); missed runs $([string]$info.NumberOfMissedRuns)"
    }

    Write-Host ''
    Write-Host 'Saved vault password'
    $passwordFile = Expand-PSCatToolsPath -Value $VaultPasswordFile
    $saved = $null
    if (Test-PSCatToolsUnsetVariable -Value $passwordFile) { Write-Check -Ok $false -Text "Password file: '$VaultPasswordFile' names an environment variable that is not set for this account." }
    else {
        $passwordFile = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($passwordFile))
        if (-not [System.IO.File]::Exists($passwordFile)) { Write-Check -Ok $false -Text "Password file: not found ($passwordFile). Run Save-PSCatToolsVaultPassword.ps1 as the account that runs the task." }
        else {
            try { $saved = Import-Clixml -LiteralPath $passwordFile -ErrorAction Stop }
            catch { $saved = $null; Write-Check -Ok $false -Text "Password file: $passwordFile cannot be read by this account ($($_.Exception.Message)). It was written by another account or on another PC." }
            if ($saved -is [System.Security.SecureString]) { Write-Check -Ok $true -Text "Password file: $passwordFile, readable by this account, written $([System.IO.File]::GetLastWriteTime($passwordFile).ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture))" }
            elseif ($null -ne $saved) { $saved = $null; Write-Check -Ok $false -Text "Password file: $passwordFile does not hold a saved vault password." }
        }
    }

    Write-Host ''
    Write-Host 'Vault'
    $settingsPath = [System.IO.Path]::Combine($configDirectory, 'settings.json')
    $settings = Get-Content -LiteralPath $settingsPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $vaultName = [string]$settings.SecretVaultName
    Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -ErrorAction Stop
    $vault = @(Get-SecretVault -Name $vaultName -ErrorAction SilentlyContinue) | Select-Object -First 1
    if ($null -eq $vault) { Write-Check -Ok $false -Text "Vault '$vaultName' is not registered for this account. Run Initialize-PSCatTools.ps1 as this account." }
    else {
        $isStore = ([string]$vault.ModuleName -eq 'Microsoft.PowerShell.SecretStore')
        Write-Check -Ok $isStore -Text "Vault '$vaultName' is served by $([string]$vault.ModuleName)$(if (-not $isStore) { ' - a saved password file works with Microsoft.PowerShell.SecretStore only' })"
        if ($TestUnlock -and $isStore -and ($saved -is [System.Security.SecureString])) {
            Import-Module -Name 'Microsoft.PowerShell.SecretStore' -ErrorAction Stop
            try {
                # Session only: unlocking changes nothing on disk.
                Unlock-SecretStore -Password $saved -ErrorAction Stop
                Write-Check -Ok $true -Text 'The saved password unlocks the vault (this session only).'
            }
            catch { Write-Check -Ok $false -Text "The saved password does NOT unlock the vault ($($_.Exception.Message)). If the vault password was changed, run Save-PSCatToolsVaultPassword.ps1 -Force." }
        }
        elseif ($TestUnlock) { Write-Check -Ok $null -Text '-TestUnlock was skipped: there is no readable password file, or the vault is not a SecretStore vault.' }
    }

    Write-Host ''
    Write-Host 'Last run'
    $paths = Get-PSCatToolsDataPath -SettingsPath $settingsPath
    if ((-not $paths.Ok) -or (([string]$paths.LogRoot.Problem).Length -gt 0)) { Write-Check -Ok $null -Text 'Paths.LogRoot in settings.json cannot be used, so the last run cannot be shown.' }
    else {
        $statusPath = [System.IO.Path]::Combine([string]$paths.LogRoot.Resolved, 'status.json')
        if (-not [System.IO.File]::Exists($statusPath)) { Write-Check -Ok $null -Text "No run has finished yet for this account ($statusPath not found)." }
        else {
            $status = Get-Content -LiteralPath $statusPath -Raw -ErrorAction Stop | ConvertFrom-Json -DateKind String -ErrorAction Stop
            $state = [string]$status.State
            Write-Check -Ok ($state -eq 'Finished') -Text "status.json: run $([string]$status.RunId), state $state, finished $([string]$status.FinishedUtc) UTC, exit code $([string]$status.ExitCode), $(@($status.Failures).Count) failure(s) listed"
        }
    }

    Write-Host ''
    Write-Host "RESULT: $(if ($script:Problems -eq 0) { 'every check is OK' } else { "$($script:Problems) line(s) say CHECK" })"
    $exitCode = if ($script:Problems -eq 0) { 0 } else { 1 }
}
catch {
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
    $exitCode = 3
}
exit $exitCode
