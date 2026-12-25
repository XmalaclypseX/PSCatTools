#Requires -Version 7.6
<#
.SYNOPSIS
    READ-ONLY. Shows who can access the PSCatTools Backups, Output and Logs folders and reports PASS or FAIL.
.DESCRIPTION
    Phase 1 (discovery) and phase 3 (verify) of the backup-folder protection change. Nothing is modified.
    PASS for a folder = inheritance is switched off AND the only principals with an Allow rule are the account running this script,
    SYSTEM and local Administrators. Stored configs and .diff files contain unmasked secrets, so that is the intended state.
    The check looks at the three folders themselves. A file or sub-folder below them that had its inheritance switched off,
    or carries entries of its own, is not examined.
.PARAMETER ConfigPath
    Folder that contains settings.json (default: the folder of this script).
.NOTES
    Floor: PowerShell 7.6. Exit code 0 = every existing folder PASS, 1 = at least one FAIL, 2 = nothing checked (none of the
    three folders exists for the account that ran it), 3 = error.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    # Shared helpers (path expansion and checks). The module only reads; it sits next to this script.
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    $settingsPath = Join-Path -Path $ConfigPath -ChildPath 'settings.json'
    $settings = Get-Content -LiteralPath $settingsPath -Raw -ErrorAction Stop | ConvertFrom-Json
    $folders = @(
        # %NAME% in a path is replaced by that environment variable, as the tool does (for example %LOCALAPPDATA%\PSCatTools\Backups).
        [pscustomobject]@{ Name = 'BackupRoot'; Path = (Expand-PSCatToolsPath -Value ([string]$settings.Paths.BackupRoot)) }
        [pscustomobject]@{ Name = 'OutputRoot'; Path = (Expand-PSCatToolsPath -Value ([string]$settings.Paths.OutputRoot)) }
        [pscustomobject]@{ Name = 'LogRoot'; Path = (Expand-PSCatToolsPath -Value ([string]$settings.Paths.LogRoot)) }
    )
    $expected = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$expected.Add([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    [void]$expected.Add('S-1-5-18')       # NT AUTHORITY\SYSTEM
    [void]$expected.Add('S-1-5-32-544')   # BUILTIN\Administrators

    $anyFail = $false
    $checkedCount = 0
    Write-Host ("Checking as {0}. A path written with %NAME% in settings.json follows the signed-in account." -f [System.Environment]::UserName)
    foreach ($folder in $folders) {
        Write-Host ''
        Write-Host ("== {0}: {1}" -f $folder.Name, $folder.Path)
        if (-not (Test-Path -LiteralPath $folder.Path -PathType Container)) {
            Write-Host '   Folder does not exist yet (nothing to check).'
            continue
        }
        $checkedCount++
        $acl = Get-Acl -LiteralPath $folder.Path -ErrorAction Stop
        Write-Host ("   Owner: {0} | Inheritance disabled: {1}" -f $acl.Owner, $acl.AreAccessRulesProtected)
        $unexpected = [System.Collections.Generic.List[string]]::new()
        $rows = foreach ($rule in @($acl.Access)) {
            $sid = ''
            try { $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $sid = '(unresolved)' }
            $isExpected = $expected.Contains($sid)
            if (($rule.AccessControlType -eq 'Allow') -and (-not $isExpected)) { $unexpected.Add([string]$rule.IdentityReference.Value) }
            [pscustomobject]@{ Principal = [string]$rule.IdentityReference.Value; Type = [string]$rule.AccessControlType; Rights = [string]$rule.FileSystemRights; Inherited = [bool]$rule.IsInherited; Expected = $isExpected }
        }
        Write-Host (($rows | Format-Table -AutoSize | Out-String -Width 200).TrimEnd())
        $pass = ($acl.AreAccessRulesProtected -and ($unexpected.Count -eq 0))
        if (-not $pass) { $anyFail = $true }
        Write-Host ("   {0}: {1}" -f $(if ($pass) { 'PASS' } else { 'FAIL' }), $(if ($pass) { 'only the running account, SYSTEM and Administrators have access.' } else { "inheritance disabled = $($acl.AreAccessRulesProtected); other principals with Allow rules: $((@($unexpected | Sort-Object -Unique)) -join ', ')" }))
    }
    Write-Host ''
    $resultText = 'PASS'
    if ($anyFail) { $resultText = 'FAIL (run Protect-PSCatToolsBackupRoot.ps1, review its -WhatIf output first)' }
    elseif ($checkedCount -eq 0) { $resultText = "NOTHING CHECKED: none of the three folders exists for the account $([System.Environment]::UserName). If the backups run under another account, run this check as that account." }
    Write-Host ("RESULT: {0}" -f $resultText)
    if ($checkedCount -gt 0) { Write-Host 'Checked: the folders themselves. Files and sub-folders below them were not examined one by one; they follow the folder unless someone gave them permissions of their own.' }
    exit $(if ($anyFail) { 1 } elseif ($checkedCount -eq 0) { 2 } else { 0 })
}
catch {
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
    exit 3
}
