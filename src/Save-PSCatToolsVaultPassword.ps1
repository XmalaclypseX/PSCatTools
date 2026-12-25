# CHANGE ACTION — writes ONE file: the PSCatTools vault password, encrypted by Windows for the account that runs this (creates the file's folder if it is missing). Nothing else is changed; the vault keeps its password.
#Requires -Version 7.6
<#
.SYNOPSIS
    Save-PSCatToolsVaultPassword - saves the vault password to a file that only this Windows account can read on this PC,
    so a scheduled run can unlock the vault with nobody at the keyboard (Invoke-PSCatToolsReadOnly.ps1 -VaultPasswordFile).

.DESCRIPTION
    Phase 2 (CHANGE) of setting up the unattended run. Phase 1 and 3 are Get-PSCatToolsNightlyTask.ps1 (read-only).

    What it does, in order:
      1. Reads SecretVaultName from settings.json and checks that the vault is a Microsoft.PowerShell.SecretStore vault.
      2. Asks for the vault password (typed hidden; it is never shown, logged or passed on a command line).
      3. Checks the password by unlocking the vault with it, for this PowerShell session only. A wrong password stops here.
      4. Writes the password with Export-Clixml. On Windows that encrypts it with the Data Protection API for the current
         account on the current PC: another account, or the same account on another PC, cannot read the file.
      5. Reads the file back and unlocks the vault with what it read (this session only), which proves the file works.

    This is Microsoft's documented way to use the SecretStore in automation. What it means: anyone who can run code as this
    Windows account on this PC can unlock the vault. Use an account that only you (or the scheduled task) use.

    Run it signed in as the account that will run the scheduled backup: the vault, the trusted SSH host keys and this file
    all belong to one Windows account.

    -WhatIf shows what would be written and writes nothing (the password is still asked for and checked).

.PARAMETER Path
    The file to write. Default: %LOCALAPPDATA%\PSCatTools\vault-password.xml (the account's own profile).
.PARAMETER ConfigPath
    Folder that holds settings.json (default: this script's folder).
.PARAMETER Force
    Replace the file if it already exists (after a vault password change). Without it an existing file stops the script.

.EXAMPLE
    pwsh -NoProfile -File .\Save-PSCatToolsVaultPassword.ps1 -WhatIf
    Asks for the password, checks it, and says where the file would go. Nothing is written.
.EXAMPLE
    pwsh -NoProfile -File .\Save-PSCatToolsVaultPassword.ps1
    Writes the file.

.NOTES
    Tested floor : PowerShell 7.6 on Windows. NOT RUN: it was parsed and linted on Linux only, and it refuses to run
                   anywhere but Windows, because Export-Clixml does not encrypt on other systems.
    Cmdlets used : Import-Module, Get-SecretVault, Unlock-SecretStore, Read-Host, Export-Clixml, Import-Clixml, Get-Content,
                   ConvertFrom-Json, Write-Host.
    Exit codes   : 0 = written and read back (or -WhatIf plan shown) | 1 = stopped, nothing written | 3 = error.
    Expected     : 'Checked: this password unlocks the vault', then 'WRITTEN: <path>' and 'Read back: OK (the vault unlocks with the file)'.
    Undo         : delete the file. The scheduled run then stops with exit code 3 (vault locked) until a new file is saved.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [ValidateNotNullOrEmpty()]
    [string]$Path = '%LOCALAPPDATA%\PSCatTools\vault-password.xml',

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$exitCode = 3

try {
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    if (-not $IsWindows) { throw 'This script runs on Windows only: on other systems Export-Clixml does not encrypt, so the vault password would be stored readable.' }

    $expanded = Expand-PSCatToolsPath -Value $Path
    if (Test-PSCatToolsUnsetVariable -Value $expanded) { throw "-Path '$Path' names an environment variable that is not set for this account." }
    $filePath = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($expanded))
    $folder = [System.IO.Path]::GetDirectoryName($filePath)
    $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    Write-Host "Account: $account on $([System.Environment]::MachineName). Only this account, on this PC, will be able to read the file."
    Write-Host "File   : $filePath"

    if ([System.IO.Directory]::Exists($filePath)) { throw "-Path '$filePath' is a folder. Name a file." }
    if ([System.IO.File]::Exists($filePath) -and (-not $Force)) {
        Write-Host 'STOPPED: the file already exists. Nothing was written. Use -Force to replace it (after a vault password change).'
        $exitCode = 1
    }
    else {
        $configDirectory = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
        $settings = Get-Content -LiteralPath ([System.IO.Path]::Combine($configDirectory, 'settings.json')) -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $vaultName = [string]$settings.SecretVaultName
        if ([string]::IsNullOrWhiteSpace($vaultName) -or (Test-PSCatToolsPlaceholder -Value $vaultName)) { throw 'SecretVaultName in settings.json is not filled in. Finish the first-time setup first: start Manage-PSCatToolsDevices.ps1.' }
        Import-Module -Name 'Microsoft.PowerShell.SecretManagement' -ErrorAction Stop
        $vault = Get-SecretVault -Name $vaultName -ErrorAction Stop
        if ([string]$vault.ModuleName -ne 'Microsoft.PowerShell.SecretStore') { throw "The vault '$vaultName' uses '$([string]$vault.ModuleName)'. A saved password file works with a Microsoft.PowerShell.SecretStore vault only." }
        Import-Module -Name 'Microsoft.PowerShell.SecretStore' -ErrorAction Stop

        $password = Read-Host -Prompt "Password of the vault '$vaultName' (typed hidden)" -AsSecureString
        if (($null -eq $password) -or ($password.Length -eq 0)) {
            Write-Host 'STOPPED: no password was typed. Nothing was written.'
            $exitCode = 1
        }
        else {
            $unlocked = $false
            try {
                # Session only: unlocking changes nothing on disk.
                Unlock-SecretStore -Password $password -ErrorAction Stop
                $unlocked = $true
            }
            catch { Write-Host "STOPPED: that password does not unlock the vault ($($_.Exception.Message)). Nothing was written." }
            if (-not $unlocked) { $exitCode = 1 }
            else {
                Write-Host 'Checked: this password unlocks the vault.'
                if ($PSCmdlet.ShouldProcess($filePath, "Write the vault password, encrypted by Windows for the account $account")) {
                    if (-not [System.IO.Directory]::Exists($folder)) { [void][System.IO.Directory]::CreateDirectory($folder) }
                    $password | Export-Clixml -LiteralPath $filePath -NoClobber:(-not $Force) -ErrorAction Stop -WhatIf:$false -Confirm:$false
                    Write-Host "WRITTEN: $filePath"
                    $readBack = Import-Clixml -LiteralPath $filePath -ErrorAction Stop
                    $readBackWorks = $false
                    if ($readBack -is [System.Security.SecureString]) {
                        # The proof that the file holds the right thing: the vault unlocks with what was read back (session only).
                        try { Unlock-SecretStore -Password $readBack -ErrorAction Stop; $readBackWorks = $true }
                        catch { $readBackWorks = $false }
                    }
                    if ($readBackWorks) {
                        Write-Host 'Read back: OK (the vault unlocks with the file).'
                        Write-Host 'Next: run Get-PSCatToolsNightlyTask.ps1 -TestUnlock to verify, then Register-PSCatToolsNightlyTask.ps1 -WhatIf.'
                        $exitCode = 0
                    }
                    else {
                        Write-Host 'PROBLEM: the file was written but does not read back as the saved password. Delete it and run this script again.'
                        $exitCode = 1
                    }
                }
                else {
                    Write-Host 'Plan only: nothing was written.'
                    $exitCode = 0
                }
            }
        }
    }
}
catch {
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
    $exitCode = 3
}
exit $exitCode
