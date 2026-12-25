#Requires -Version 7.6
<#
.SYNOPSIS
    CHANGE ACTION - restricts the PSCatTools Backups, Output and Logs folders to the running account, SYSTEM and local Administrators.
.DESCRIPTION
    Phase 2 of the backup-folder protection change. Run Get-PSCatToolsBackupRootAcl.ps1 first (before-state) and again afterwards (verify).
    DEFAULT IS A DRY RUN: without -Apply the script only shows what it would do (-WhatIf is forced on).
    With -Apply it saves each folder's current ACL as SDDL text next to settings.json, asks you to type PROTECT, then replaces the ACL:
    inheritance off, FullControl (inherited by files and sub-folders) for the running account, SYSTEM and Administrators, nothing else.
    Undo: Set-Acl from the saved SDDL (see the saved file; command is printed).
    It refuses a folder that is the root of a drive or of a share, the user profile or a folder that holds it, the folders
    AppData\Local, AppData\Roaming and ProgramData themselves, and anything in the Windows or Program Files folders.
    Only the three folders themselves get the new permissions. What lies below them takes these over by inheritance; a file
    or sub-folder that had its inheritance switched off, or carries entries of its own, keeps those.
.PARAMETER ConfigPath
    Folder that contains settings.json (default: the folder of this script).
.PARAMETER Apply
    Really change the ACLs (otherwise dry run).
.NOTES
    Floor: PowerShell 7.6. WARNING: removing other principals can lock out a service account or colleague that currently reads these folders.
#>
# CHANGE ACTION - modifies the access control list of the folders named in settings.json Paths (BackupRoot, OutputRoot, LogRoot)
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ProtectRefusal {
    # Pure, and it works on the text of the paths only, so it can be tested on any system. Why the permissions of -Path must
    # not be replaced; an empty string when they may. -NotThisNorAbove: folders the path may neither be nor contain (the user
    # profile and its data folders). -NotThisNorBelow: folders the path may neither be nor lie in (Windows, Program Files).
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path,
        [AllowNull()][string[]]$NotThisNorAbove = @(),
        [AllowNull()][string[]]$NotThisNorBelow = @()
    )
    $target = $Path.Replace('/', '\').TrimEnd('\')
    if ($target.Length -eq 0) { return 'it is empty or the top of a drive' }
    # Other spellings of the same folders are not compared at all: they are refused as spellings.
    if ($target -match '^\\(?:\\[?.]|\?\?)\\') { return 'it is written in the device form (\\?\, \\.\ or \??\); write it as a normal path' }
    if ($target -match '^\\\\[^\\]+\\(?:[A-Za-z]|ADMIN)\$(?:\\|\z)') { return 'it goes through an administrative share (such as C$ or ADMIN$); write it as a local path' }
    # A name of at most 8 characters that ends in ~ and digits (with an extension of at most 3) has the form of a short name.
    # A long name that only holds such a part ('Backup~2024') is left alone.
    if ($target -match '(?:^|\\)(?=[^\\.]{1,8}(?:\.[^\\.]{0,3})?(?:\\|\z))[^\\.~]*~\d+(?:\.[^\\.]{0,3})?(?:\\|\z)') { return 'it holds a name in the short (8.3) form such as PROGRA~1; write the full names' }
    if ($target -match '(?:^|\\)\.{1,2}(?:\\|\z)|[. ](?:\\|\z)') { return 'it holds a . or .. part, or a name that ends in a dot or a space; write the plain path' }
    if ($target -match '^[A-Za-z]:\z') { return 'it is the top folder of a drive' }
    if ($target -match '^\\\\[^\\]+(?:\\[^\\]+)?\z') { return 'it is the top folder of a network share' }
    foreach ($entry in @($NotThisNorAbove)) {
        $folder = ([string]$entry).Replace('/', '\').TrimEnd('\')
        if ($folder.Length -eq 0) { continue }
        if ([string]::Equals($target, $folder, [System.StringComparison]::OrdinalIgnoreCase)) { return "it is the folder $folder" }
        if ($folder.StartsWith($target + '\', [System.StringComparison]::OrdinalIgnoreCase)) { return "the folder $folder lies in it" }
    }
    foreach ($entry in @($NotThisNorBelow)) {
        $folder = ([string]$entry).Replace('/', '\').TrimEnd('\')
        if ($folder.Length -eq 0) { continue }
        if ([string]::Equals($target, $folder, [System.StringComparison]::OrdinalIgnoreCase) -or $target.StartsWith($folder + '\', [System.StringComparison]::OrdinalIgnoreCase)) { return "it is, or lies in, the system folder $folder" }
    }
    return ''
}

function Get-LinkInPath {
    # The first folder, from -Path upwards, that is a symbolic link or a junction; an empty string when none is.
    # Such a folder is not followed: where it leads could be any folder, and Get-ProtectRefusal saw only its name.
    # It reads the file system and changes nothing. A folder that does not exist is no link.
    param([Parameter(Mandatory = $true)][string]$Path)
    $info = [System.IO.DirectoryInfo]::new($Path)
    while ($null -ne $info) {
        if ($null -ne $info.LinkTarget) { return $info.FullName }
        $info = $info.Parent
    }
    return ''
}

try {
    # Shared helpers (path expansion and checks). The module only reads; it sits next to this script.
    $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
    if (-not [System.IO.File]::Exists($commonModule)) { throw "PSCatTools.Common.psm1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    Import-Module -Name $commonModule -Force -ErrorAction Stop
    if (-not $Apply) { $WhatIfPreference = $true; Write-Host 'DRY RUN: nothing will be changed. Re-run with -Apply to change the ACLs.' }
    # A relative -ConfigPath is resolved against the PowerShell location, once, so that the saved permissions land beside settings.json.
    $ConfigPath = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath))
    $settingsPath = Join-Path -Path $ConfigPath -ChildPath 'settings.json'
    $settings = Get-Content -LiteralPath $settingsPath -Raw -ErrorAction Stop | ConvertFrom-Json
    # %NAME% in a path is replaced by that environment variable, as the tool does (for example %LOCALAPPDATA%\PSCatTools\Backups).
    $targets = @([string]$settings.Paths.BackupRoot, [string]$settings.Paths.OutputRoot, [string]$settings.Paths.LogRoot | ForEach-Object { Expand-PSCatToolsPath -Value $_ })
    for ($checkIndex = 0; $checkIndex -lt $targets.Count; $checkIndex++) {
        $target = [string]$targets[$checkIndex]
        if ([string]::IsNullOrWhiteSpace($target) -or ($target -match '<[A-Z][A-Z0-9_]*>')) { throw "settings.json Paths contains an empty or placeholder value: '$target'." }
        if (Test-PSCatToolsUnsetVariable -Value $target) { throw "settings.json Paths names an environment variable that is not set for this account: '$target'." }
        if (-not [System.IO.Path]::IsPathFullyQualified($target)) { throw "Path '$target' is not fully qualified." }
        # A mistyped path in settings.json must not cost every other account its access to a whole drive or profile.
        # The path is checked twice: as it is written (odd spellings are refused as such), and in its full form. The full
        # form is then the one that is shown, saved with the old permissions and changed, so all three mean the same folder.
        $notAbove = @($env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:ProgramData, $env:PUBLIC)
        $notBelow = @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)})
        $refusal = Get-ProtectRefusal -Path $target -NotThisNorAbove $notAbove -NotThisNorBelow $notBelow
        $fullTarget = $target
        if ($refusal.Length -eq 0) {
            $fullTarget = [System.IO.Path]::GetFullPath($target)
            $refusal = Get-ProtectRefusal -Path $fullTarget -NotThisNorAbove $notAbove -NotThisNorBelow $notBelow
        }
        if ($refusal.Length -gt 0) { throw "The permissions of '$target' are not replaced: $refusal. Give the tool a data folder of its own in settings.json Paths. Nothing was changed." }
        # Found here, before the question and before the first change, for all three folders.
        $linkAt = Get-LinkInPath -Path $fullTarget
        if ($linkAt.Length -gt 0) { throw "The permissions of '$target' are not replaced: '$linkAt' is a link or a junction to another folder. Name the folder it leads to in settings.json Paths. Nothing was changed." }
        $targets[$checkIndex] = $fullTarget
    }
    $stamp = [datetime]::UtcNow.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $sids = @($currentSid, [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'), [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))

    if ($Apply) {
        Write-Host ''
        Write-Host 'WARNING: this removes access for every other account (including inherited groups such as Users and Domain Users).'
        $answer = Read-Host 'Type PROTECT to continue'
        if ($answer -cne 'PROTECT') { throw 'Cancelled: PROTECT was not typed. Nothing was changed.' }
    }

    $targetNames = @('BackupRoot', 'OutputRoot', 'LogRoot')
    for ($index = 0; $index -lt $targets.Count; $index++) {
        $target = $targets[$index]
        if (-not (Test-Path -LiteralPath $target -PathType Container)) { Write-Host "Skipped (does not exist for the account $([System.Environment]::UserName)): $target"; continue }
        $before = Get-Acl -LiteralPath $target -ErrorAction Stop
        $sddlPath = Join-Path -Path $ConfigPath -ChildPath ("acl-before-{0}-{1}.sddl.txt" -f $stamp, $targetNames[$index])
        $newAcl = [System.Security.AccessControl.DirectorySecurity]::new()
        $newAcl.SetAccessRuleProtection($true, $false)   # disable inheritance, do not keep inherited rules
        $flags = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
        foreach ($sid in $sids) {
            $newAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, [System.Security.AccessControl.FileSystemRights]::FullControl, $flags, [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow))
        }
        if (-not $Apply) {
            Write-Host "DRY RUN: would replace the ACL of '$target' (inheritance off; FullControl only for the running account, SYSTEM and Administrators) and save the old ACL to $sddlPath"
            continue
        }
        if ($PSCmdlet.ShouldProcess($target, "Replace ACL with FullControl for $($sids.Count) principals (running account, SYSTEM, Administrators); old ACL saved to $sddlPath")) {
            [System.IO.File]::WriteAllText($sddlPath, $before.Sddl, [System.Text.UTF8Encoding]::new($false))
            Set-Acl -LiteralPath $target -AclObject $newAcl -ErrorAction Stop
            Write-Host "Protected: $target"
            # An apostrophe in a path (a profile such as O'Brien) is doubled, so that the printed command can be pasted as it is.
            $quotedTarget = "'" + $target.Replace("'", "''") + "'"
            $quotedSddl = "'" + $sddlPath.Replace("'", "''") + "'"
            Write-Host "   Undo: Set-Acl -LiteralPath $quotedTarget -AclObject (& { `$a = Get-Acl -LiteralPath $quotedTarget; `$a.SetSecurityDescriptorSddlForm((Get-Content -LiteralPath $quotedSddl -Raw)); `$a })"
        }
    }
    Write-Host ''
    Write-Host 'Only the folders themselves were changed. A file or sub-folder below them that had its inheritance switched off, or has entries of its own, keeps those.'
    Write-Host 'Next: run Get-PSCatToolsBackupRootAcl.ps1 and confirm RESULT: PASS.'
}
catch {
    [Console]::Error.WriteLine("ERROR: $($_.Exception.Message)")
    exit 3
}
