# CHANGE ACTION — installs the PowerShell modules PSCatTools needs, for the current user, and only the missing ones, after you answered y to two questions; writes a log file next to this script
<#
.SYNOPSIS
    Run this first. Checks that the PowerShell modules PSCatTools needs are present and offers to install the missing ones.

.DESCRIPTION
    This is the first script to run on a new PC. It does one job: the modules.

      1. It says what it is about to do and asks whether to go on. Any answer other than y stops it.
      2. It looks for the three modules the tool needs: Posh-SSH 4.0.0, Microsoft.PowerShell.SecretManagement 1.1.2
         and Microsoft.PowerShell.SecretStore 1.0.6 (a module counts as present when that version or a later one is
         installed).
      3. All three present: it says so and ends (exit code 0).
      4. Some missing: it lists them, checks that PSGallery can supply them (a read-only lookup), and asks whether to
         install them automatically. Any answer other than y stops it; it then shows the commands to install them
         by hand.
      5. On y it installs the missing modules from PSGallery for the current user, checks each one, and ends.

    It never removes or replaces a module, never changes a setting of the tool, never touches the vault and never
    contacts a switch. The rest of the first-time setup (data folders, vault, switch login, first switch) is
    offered by the menu, Manage-PSCatToolsDevices.ps1, when you start it on a copy or an account that is not set up.

    What you see is plain text about each step. The detail (versions, paths, the raw output and any error of the
    install commands) is not shown; it is written to a log file next to this script:
    Setup-PSCatTools-<date>-<time>.log. Nothing secret is asked for or logged.

    -WhatIf: steps 1 to 4 run as usual, the install question is not asked and nothing is installed; the script says
    what it would install. The log file is still written.

    Exit code: 0 = every module is present, or -WhatIf showed what would be installed; 1 = something failed (the
    text and the log say what); 2 = you answered something other than y (also at PowerShell's own prompt under
    -Confirm), or this session cannot ask a question.

    Tested floor: PowerShell 7.6. In an older PowerShell (for example Windows PowerShell 5.1) the script says which
    PowerShell is needed and how to start it, and ends with exit code 1.
    The tool itself is for Windows; this script's check and install also run elsewhere.

.EXAMPLE
    .\Setup-PSCatTools.ps1

.EXAMPLE
    .\Setup-PSCatTools.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param()

# There is no '#Requires -Version' line in this one file on purpose: an older PowerShell would refuse the file with a
# message that does not say what to do. This check does, so everything above and in it has to stay valid for Windows PowerShell 5.1.
if ($PSVersionTable.PSVersion -lt [version]'7.6') {
    Write-Host ''
    Write-Host ('PSCatTools needs PowerShell 7.6 or later. This window runs PowerShell {0}.' -f $PSVersionTable.PSVersion) -ForegroundColor Yellow
    Write-Host 'Install PowerShell 7 (Microsoft Store, or: winget install --id Microsoft.PowerShell --source winget), open the window named "PowerShell 7" and run:'
    Write-Host '  pwsh -NoProfile -File .\Setup-PSCatTools.ps1'
    Write-Host 'Nothing was looked up, installed or written.'
    try { $null = Read-Host -Prompt 'Press Enter to close' } catch { $null = $_ }
    exit 1
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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

function Read-YesNo {
    # Asks a y/N question. 'Yes' only for y or yes; Enter or anything else is 'No'; 'CannotAsk' when this session
    # cannot prompt (for example pwsh -NonInteractive).
    param([Parameter(Mandatory = $true)][string]$Prompt)
    $answer = ''
    try {
        $answer = Read-Host -Prompt $Prompt
    } catch {
        Write-SetupLog -Text "question '$Prompt' could not be asked: $($_.Exception.Message)" -Kind 'ANSWER'
        return 'CannotAsk'
    }
    $result = 'No'
    if (([string]$answer).Trim() -in @('y', 'yes')) { $result = 'Yes' }
    Write-SetupLog -Text "question '$Prompt' -> taken as $result" -Kind 'ANSWER'   # what was typed is not logged
    return $result
}

function Get-ModuleAtOrAbove {
    # The installed copies of a module whose version is at or above -Version, newest first. Empty when it is missing.
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$Version)
    return @(Get-Module -ListAvailable -Name $Name | Where-Object { $_.Version -ge [version]$Version } | Sort-Object -Property Version -Descending)
}

function Get-ModuleState {
    # What the scan found for one module: Present ($true/$false), Found (the version that counts, or ''),
    # Older (the newest installed version when all of them are too old, or '') and Path.
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$Version)
    $good = @(Get-ModuleAtOrAbove -Name $Name -Version $Version)
    if ($good.Count -gt 0) {
        return [pscustomobject]@{ Name = $Name; Needed = $Version; Present = $true; Found = [string]$good[0].Version; Older = ''; Path = [string]$good[0].Path }
    }
    $any = @(Get-Module -ListAvailable -Name $Name | Sort-Object -Property Version -Descending)
    $older = ''
    if ($any.Count -gt 0) { $older = [string]$any[0].Version }
    return [pscustomobject]@{ Name = $Name; Needed = $Version; Present = $false; Found = ''; Older = $older; Path = '' }
}

function Format-ModuleLine {
    # Pure. The line the scan shows for one module.
    param([Parameter(Mandatory = $true)]$State)
    if ($State.Present) { return ('  [found]    {0}  (version {1})' -f $State.Name, $State.Found) }
    if (([string]$State.Older).Length -gt 0) { return ('  [too old]  {0}  (version {1} is installed; {2} or later is needed)' -f $State.Name, $State.Older, $State.Needed) }
    return ('  [missing]  {0}  (version {1} or later is needed)' -f $State.Name, $State.Needed)
}

function Get-SetupDecision {
    # Pure. What happens after a y/N question: 'Go' for Yes, 'StopCannotAsk' when the session cannot ask,
    # 'StopNo' for everything else (the safe side).
    param([AllowNull()][AllowEmptyString()][string]$Answer)
    if ($Answer -ceq 'Yes') { return 'Go' }
    if ($Answer -ceq 'CannotAsk') { return 'StopCannotAsk' }
    return 'StopNo'
}

$moduleSpecs = @(
    @{ Name = 'Posh-SSH'; Version = '4.0.0'; Why = 'connects to the switches over SSH' },
    @{ Name = 'Microsoft.PowerShell.SecretManagement'; Version = '1.1.2'; Why = 'reads the switch login from a vault' },
    @{ Name = 'Microsoft.PowerShell.SecretStore'; Version = '1.0.6'; Why = 'is that vault: it keeps the login encrypted on this PC' }
)
$nextStep = 'Next: run .\Manage-PSCatToolsDevices.ps1 (the menu). If this copy or this account is not set up yet, it offers to finish the setup: data folders, vault, switch login and your first switch.'
$exitCode = 0

try {
    # ---------- the log file, next to this script ----------
    if ([string]::IsNullOrWhiteSpace($PSScriptRoot)) { throw 'This script has to be run from its file (for example .\Setup-PSCatTools.ps1), so that it knows where to write its log.' }
    $logName = 'Setup-PSCatTools-' + [datetime]::Now.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture) + '.log'
    $candidate = [System.IO.Path]::Combine($PSScriptRoot, $logName)
    try {
        [System.IO.File]::AppendAllText($candidate, '', [System.Text.UTF8Encoding]::new($false))
    } catch {
        throw "The log file could not be created in $PSScriptRoot ($($_.Exception.Message)). Put the PSCatTools folder somewhere this account can write, then run this script again. Nothing was installed."
    }
    $script:LogPath = $candidate
    $userName = [System.Environment]::UserName
    Write-SetupLog -Text "Setup-PSCatTools.ps1 started. user=$userName machine=$([System.Environment]::MachineName) PowerShell=$($PSVersionTable.PSVersion) OS=$($PSVersionTable.OS) WhatIf=$([bool]$WhatIfPreference)"
    Write-SetupLog -Text "script folder: $PSScriptRoot"
    Write-SetupLog -Text "PSModulePath: $($env:PSModulePath)"
    $elevated = $false
    if ($IsWindows) {
        $elevated = [System.Security.Principal.WindowsPrincipal]::new([System.Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        Write-SetupLog -Text "elevated (administrator window): $elevated"
    }

    # ---------- welcome ----------
    Write-Say ''
    Write-Say '==============================================================' 'Cyan'
    Write-Say ' PSCatTools setup, part 1 of 2: the PowerShell modules' 'Cyan'
    Write-Say '==============================================================' 'Cyan'
    Write-Say ''
    Write-Say 'Welcome. PSCatTools backs up the configuration of Cisco switches and Palo Alto firewalls and never changes one.'
    Write-Say 'Before it can run, this PC needs three PowerShell modules:'
    foreach ($spec in $moduleSpecs) { Write-Say ('  - {0} {1} or later: {2}' -f $spec.Name, $spec.Version, $spec.Why) }
    Write-Say ''
    Write-Say 'This script will:'
    Write-Say '  1. look on this PC for those three modules (this only reads);'
    Write-Say '  2. tell you which ones are there and which are missing;'
    Write-Say '  3. if any are missing, ask you before it installs anything.'
    Write-Say ''
    Write-Say 'It will not contact a switch, change a setting, or remove or replace a module that is already there.'
    Write-Say ("Modules are installed for this account only ({0}), from the PowerShell Gallery (PSGallery)." -f $userName)
    if ($elevated) { Write-Say 'Note: this window runs as administrator. The modules still go to this account only, so run the tool with this same account.' 'Yellow' }
    Write-Say ('The details of every step are written to this log file: {0}' -f $script:LogPath)
    Write-Say ''
    $decision = Get-SetupDecision -Answer (Read-YesNo -Prompt 'Do you want to proceed (y/N)')
    if ($decision -ne 'Go') {
        $exitCode = 2
        Write-Say ''
        if ($decision -eq 'StopCannotAsk') {
            Write-Say 'This window cannot ask a question (for example pwsh -NonInteractive), so the setup stopped here.' 'Yellow'
            Write-Say 'Run .\Setup-PSCatTools.ps1 in a normal PowerShell 7 window.'
        } else {
            Write-Say 'You did not answer y, so the setup stopped here.' 'Yellow'
        }
        Write-Say 'Nothing was looked up and nothing was installed. The only thing written is the log file.'
    } else {
        # ---------- scan ----------
        Write-Say ''
        Write-Say 'Step 1: looking for the modules on this PC ...'
        $states = @(foreach ($spec in $moduleSpecs) {
                $state = Get-ModuleState -Name $spec.Name -Version $spec.Version
                foreach ($copy in @(Get-Module -ListAvailable -Name $spec.Name)) { Write-SetupLog -Text "installed copy: $($copy.Name) $($copy.Version) at $($copy.Path)" }
                Write-SetupLog -Text "scan result: $($state.Name) needed=$($state.Needed) present=$($state.Present) found='$($state.Found)' older='$($state.Older)' path='$($state.Path)'"
                $state
            })
        foreach ($state in $states) {
            $color = 'Yellow'
            if ($state.Present) { $color = 'Green' }
            Write-Say (Format-ModuleLine -State $state) $color
        }
        $missing = @($states | Where-Object { -not $_.Present })
        Write-Say ''
        if ($missing.Count -eq 0) {
            Write-Say 'All three modules are present. There is nothing to install, and this script changed nothing.' 'Green'
            Write-Say $nextStep
        } else {
            Write-Say ('{0} of the 3 modules still need to be installed:' -f $missing.Count) 'Yellow'
            foreach ($state in $missing) { Write-Say ('  - {0} {1}' -f $state.Name, $state.Needed) }
            if (@($missing | Where-Object { ([string]$_.Older).Length -gt 0 }).Count -gt 0) { Write-Say '  An older version that is already installed stays where it is; the needed version is added next to it.' }

            # ---------- can PSGallery supply them? (read-only lookup) ----------
            Write-Say ''
            Write-Say 'Step 2: checking that the PowerShell Gallery can supply them (this only reads, nothing is downloaded yet) ...'
            $notObtainable = [System.Collections.Generic.List[string]]::new()
            foreach ($state in $missing) {
                $problem = ''
                try {
                    $lookupWarnings = @()
                    $found = @(Find-PSResource -Name $state.Name -Version $state.Needed -Repository 'PSGallery' -ErrorAction Stop -WarningAction SilentlyContinue -WarningVariable lookupWarnings)
                    foreach ($warning in @($lookupWarnings)) { Write-SetupLog -Text "Find-PSResource $($state.Name) warning: $warning" }
                    Write-SetupLog -Text "Find-PSResource $($state.Name) $($state.Needed): $($found.Count) result(s) $((@($found | ForEach-Object { "$($_.Name) $($_.Version)" }) -join ', '))"
                    if ($found.Count -eq 0) { $problem = 'PSGallery returned nothing for that version' }
                } catch {
                    $problem = $_.Exception.Message
                    Write-SetupLog -Text "Find-PSResource $($state.Name) $($state.Needed) failed: $($_ | Out-String)" -Kind 'ERROR'
                }
                if ($problem.Length -eq 0) {
                    Write-Say ('  [available]      {0} {1}' -f $state.Name, $state.Needed) 'Green'
                } else {
                    $notObtainable.Add("$($state.Name) $($state.Needed)")
                    Write-Say ('  [not available]  {0} {1}' -f $state.Name, $state.Needed) 'Red'
                }
            }
            Write-Say ''
            if ($notObtainable.Count -gt 0) {
                $exitCode = 1
                Write-Say ('The PowerShell Gallery could not supply: {0}.' -f ($notObtainable -join ', ')) 'Red'
                Write-Say 'The usual cause is that this PC cannot reach www.powershellgallery.com (proxy or firewall).'
                Write-Say 'Nothing was installed. The reason the lookup gave is in the log file. Fix the connection, then run this script again.'
            } elseif ($WhatIfPreference) {
                Write-Say ('-WhatIf: nothing is installed. Without -WhatIf this script would ask to install: {0}.' -f ((@($missing | ForEach-Object { "$($_.Name) $($_.Needed)" })) -join ', '))
            } else {
                Write-Say 'This script can now download and install the missing modules for you.'
                Write-Say ('They go into the PowerShell module folder of the account {0}. Nothing else on this PC is changed.' -f $userName)
                $decision = Get-SetupDecision -Answer (Read-YesNo -Prompt ('Install the {0} missing module(s) automatically now (y/N)' -f $missing.Count))
                Write-Say ''
                if ($decision -ne 'Go') {
                    $exitCode = 2
                    if ($decision -eq 'StopCannotAsk') { Write-Say 'This window cannot ask a question, so nothing was installed.' 'Yellow' } else { Write-Say 'You did not answer y, so nothing was installed.' 'Yellow' }
                    Write-Say 'PSCatTools cannot run until the modules are there. To install them yourself, run these commands, then run this script again to check:'
                    foreach ($state in $missing) { Write-Say ("  Install-PSResource -Name '{0}' -Version '{1}' -Repository 'PSGallery' -Scope CurrentUser" -f $state.Name, $state.Needed) }
                } else {
                    # ---------- install: the only change this script makes ----------
                    Write-Say 'Step 3: installing. This can take a minute for each module ...'
                    $failed = 0
                    $declined = 0
                    foreach ($state in $missing) {
                        Write-Say ('  Installing {0} {1} ...' -f $state.Name, $state.Needed)
                        if (-not $PSCmdlet.ShouldProcess($state.Name, "Install-PSResource -Version $($state.Needed) -Repository PSGallery -Scope CurrentUser -TrustRepository")) {
                            $declined++
                            Write-Say '    [skipped]  you declined this one at the confirmation prompt.' 'Yellow'
                            Write-SetupLog -Text "$($state.Name): declined at the confirmation prompt"
                            continue
                        }
                        $problem = ''
                        try {
                            $savedProgress = $ProgressPreference
                            $ProgressPreference = 'SilentlyContinue'
                            # Every output stream of the install command goes to the log, line by line as it arrives, and not to
                            # the screen. So the log also has it when the command fails. -Confirm:$false: you were already asked.
                            Write-SetupLog -Text "Install-PSResource $($state.Name) $($state.Needed) output:"
                            Install-PSResource -Name $state.Name -Version $state.Needed -Repository 'PSGallery' -Scope CurrentUser -TrustRepository -Quiet -PassThru -Verbose -Confirm:$false *>&1 |
                                ForEach-Object { Write-SetupLog -Text ($_ | Out-String).TrimEnd() }
                        } catch {
                            $problem = $_.Exception.Message
                            Write-SetupLog -Text "Install-PSResource $($state.Name) $($state.Needed) failed: $($_ | Out-String)" -Kind 'ERROR'
                        } finally {
                            $ProgressPreference = $savedProgress
                        }
                        $after = Get-ModuleState -Name $state.Name -Version $state.Needed
                        Write-SetupLog -Text "after install: $($after.Name) present=$($after.Present) found='$($after.Found)' path='$($after.Path)'"
                        if ($after.Present) {
                            Write-Say ('    [installed]  {0} {1}' -f $after.Name, $after.Found) 'Green'
                            if ($after.Path -match '(?i)OneDrive') { Write-Say '    Note: this module folder is inside OneDrive. A scheduled task or an offline PC may not see it.' 'Yellow' }
                        } else {
                            $failed++
                            Write-Say ('    [failed]     {0} {1} was not installed. The reason is in the log file.' -f $state.Name, $state.Needed) 'Red'
                        }
                    }
                    Write-Say ''
                    if (($failed -eq 0) -and ($declined -eq 0)) {
                        Write-Say ('Done. All {0} missing module(s) were installed, and all three modules are now present.' -f $missing.Count) 'Green'
                        Write-Say $nextStep
                    } elseif ($failed -eq 0) {
                        $exitCode = 2
                        Write-Say ('{0} module(s) were not installed because you declined them. PSCatTools cannot run until they are there.' -f $declined) 'Yellow'
                        Write-Say 'Run this script again when you are ready. It only installs what is still missing.'
                    } else {
                        $exitCode = 1
                        Write-Say ('{0} module(s) could not be installed. PSCatTools cannot run until they are there.' -f $failed) 'Red'
                        Write-Say 'Read the log file for the reason, fix it, then run this script again. It only installs what is still missing.'
                    }
                }
            }
        }
    }
} catch {
    $exitCode = 1
    Write-SetupLog -Text ($_ | Out-String) -Kind 'ERROR'
    Write-Host ''
    Write-Host ('The setup stopped on an error: {0}' -f $_.Exception.Message) -ForegroundColor Red
    Write-SetupLog -Text "The setup stopped on an error: $($_.Exception.Message)" -Kind 'SCREEN'
}

Write-Say ''
if ($script:LogPath.Length -gt 0) { Write-Say ('Log file: {0}' -f $script:LogPath) }
Write-Say ('Finished with exit code {0}.' -f $exitCode)
Write-SetupLog -Text "Setup-PSCatTools.ps1 ended with exit code $exitCode."
exit $exitCode
