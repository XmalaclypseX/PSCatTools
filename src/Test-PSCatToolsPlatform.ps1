#Requires -Version 7.6
<#
.SYNOPSIS
    Checks a platform file and, with a saved session, replays that session through the tool without contacting a device.
.DESCRIPTION
    For the author of a platform file (see docs/platform-guide.md). Two steps:

    1. CHECK. The tool itself (Invoke-PSCatToolsReadOnly.ps1 -PlatformFile) reads the file and prints what is wrong with
       its form, the broad permissions it asks for and every command it can make the tool send, each with the answer of
       the read-only guard. This script only shows that output.

    2. REPLAY, with -SessionFile. The tool's own session code runs against a simulated device whose answers come from the
       session file: login prompt, paging command, the backup, every report item, every command set and every extra
       command of the platform file. It shows what the tool would have sent, in order, and how each job would have ended
       (stored, cut off, rejected, configuration-mode alarm, time-out), so that prompt patterns, the rule for a complete
       configuration and the error patterns can be tried before a real device is touched.

    Nothing here contacts a device, reads the vault or changes a file of the tool: the three Posh-SSH commands the tool
    uses are replaced by stand-ins in this script, and the replay refuses to start if they are not the stand-ins. The
    replay writes into a new folder under the temporary folder of this account and removes that folder at the end
    (-KeepOutput keeps it and says where it is). It approves nothing: approving is done in the menu (option W).

    The session file is JSON:
        {
          "Prompt":   "fw01>",                       the prompt of the device, exactly as it shows it
          "Banner":   "text shown after login",      optional
          "Rejected": "% Invalid input",             optional: what the device prints for a command it does not know
          "Answers":  {
            "show running-config": [ "line 1", "line 2", "end" ],
            "show version":        "one text with line breaks"
          }
        }
    A command is found without regard to letter case or to how many blanks stand between its words. A command the file
    has no answer for gets the Rejected text (or nothing) and is listed at the end.
.PARAMETER Path
    The platform file to check.
.PARAMETER SessionFile
    A saved session (JSON, see above) to replay with that platform file.
.PARAMETER ConfigPath
    The folder that holds settings.json (default: the folder of this script). Only read: the check uses it to tell whether
    the name of the file is already taken.
.PARAMETER KeepOutput
    Keep the folder with what the replay stored (backups, reports, log) and print where it is.
.EXAMPLE
    pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\Example.OS.json
.EXAMPLE
    pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\Example.OS.json -SessionFile .\example-session.json
.NOTES
    Tested floor : PowerShell 7.6.
    Exit codes   : 0 the file passed the check (and, with -SessionFile, every job of the replay succeeded)
                   1 the replay ran and at least one job did not succeed
                   2 the file did not pass the check (the replay is not started)
                   3 the check or the replay could not be run
    Cmdlets used : Import-Module is not used here (the tool script imports its shared module when it is dot-sourced);
                   ConvertFrom-Json, ConvertTo-Json, Get-Command, Get-ChildItem, Where-Object, ForEach-Object, Sort-Object,
                   Write-Host, Add-Member. Everything else is .NET (System.IO) or a function of the tool.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$Path,

    [ValidateNotNullOrEmpty()]
    [string]$SessionFile,

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = $PSScriptRoot,

    [switch]$KeepOutput
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Resolve-FullPath {
    # A path as given, resolved against the PowerShell location (not the process working directory).
    param([Parameter(Mandatory = $true)][string]$Value)
    return [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Value))
}

function ConvertTo-AnswerLine {
    # One answer of the session file as lines: a list of lines, or one text with line breaks.
    param($Value)
    if ($null -eq $Value) { return , [string[]]@() }
    if (($Value -is [System.Collections.IList]) -and ($Value -isnot [string])) { return , [string[]]@($Value | ForEach-Object { [string]$_ }) }
    return , [string[]]@(([string]$Value) -split "`r?`n")
}

function Get-CommandKey {
    # How a command is looked up in the session file: lower case, one blank between its words.
    param([AllowEmptyString()][string]$Text)
    return ((($Text.Trim().ToLowerInvariant()) -split '\s+') -join ' ')
}

function New-ReplayStream {
    # The simulated device: the members the tool uses of a shell stream (DataAvailable, Read, WriteLine, Flush, Dispose).
    # It prints the banner and the prompt, and after every line it is sent: that line, the answer of the session file and
    # the prompt again. It keeps what was sent (Sent) and which commands had no answer (Missing).
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Session)
    $answers = @{}
    $answersRaw = $Session['Answers']
    if ($answersRaw -is [System.Collections.IDictionary]) { foreach ($key in @($answersRaw.Keys)) { $answers[(Get-CommandKey -Text ([string]$key))] = (ConvertTo-AnswerLine -Value $answersRaw[$key]) } }
    $stream = [pscustomobject]@{
        Prompt   = [string]$Session['Prompt']
        Rejected = (ConvertTo-AnswerLine -Value $Session['Rejected'])
        Answers  = $answers
        Queue    = [System.Collections.Generic.Queue[string]]::new()
        Sent     = [System.Collections.Generic.List[string]]::new()
        Missing  = [System.Collections.Generic.List[string]]::new()
        Closed   = $false
    }
    $stream | Add-Member -MemberType ScriptProperty -Name DataAvailable -Value { $this.Queue.Count -gt 0 }
    $stream | Add-Member -MemberType ScriptMethod -Name Read -Value { $this.Queue.Dequeue() }
    $stream | Add-Member -MemberType ScriptMethod -Name Flush -Value { }
    $stream | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Closed = $true }
    $stream | Add-Member -MemberType ScriptMethod -Name WriteLine -Value {
        param([string]$Text)
        $this.Sent.Add($Text)
        $key = ((($Text.Trim().ToLowerInvariant()) -split '\s+') -join ' ')
        if ($key -in @('exit', 'logout', 'quit')) { $this.Closed = $true; return }
        $out = [string[]]@()
        if ($this.Answers.ContainsKey($key)) { $out = [string[]]@($this.Answers[$key]) }
        else { $this.Missing.Add($Text); $out = [string[]]@($this.Rejected) }
        $body = ''
        if ($out.Count -gt 0) { $body = ($out -join "`r`n") + "`r`n" }
        $this.Queue.Enqueue($Text + "`r`n")
        $this.Queue.Enqueue($body + $this.Prompt)
    }
    $banner = [string]$Session['Banner']
    if ($banner.Length -gt 0) { $stream.Queue.Enqueue("`r`n" + $banner.Replace("`r`n", "`n").Replace("`n", "`r`n") + "`r`n") }
    $stream.Queue.Enqueue("`r`n" + $stream.Prompt)
    return $stream
}

# Stand-ins for the three Posh-SSH commands the tool uses. A function is found before a cmdlet of the same name, so the
# tool's session code calls these: no connection is ever made from this script.
$script:ReplayStream = $null
function New-SSHSession {
    [CmdletBinding()]
    param($ComputerName, $Port, $Credential, $ConnectionTimeout, $KeepAliveInterval, [switch]$AcceptKey, [switch]$ErrorOnUntrusted)
    return [pscustomobject]@{ Connected = $true; Host = [string]$ComputerName; Port = $Port; SessionId = 0 }
}
function New-SSHShellStream {
    [CmdletBinding()]
    param($SSHSession, $TerminalName, $Columns, $Rows, $Width, $Height, $BufferSize)
    return $script:ReplayStream
}
function Remove-SSHSession {
    [CmdletBinding()]
    param($SSHSession)
    return $true
}

$exitCode = 3
$workFolder = ''
try {
    $toolPath = [System.IO.Path]::Combine($PSScriptRoot, 'Invoke-PSCatToolsReadOnly.ps1')
    if (-not [System.IO.File]::Exists($toolPath)) { throw "Invoke-PSCatToolsReadOnly.ps1 was not found next to this script ($PSScriptRoot). Unpack the whole PSCatTools zip into one folder." }
    $platformPath = Resolve-FullPath -Value $Path
    if (-not [System.IO.File]::Exists($platformPath)) { throw "The platform file was not found: $platformPath" }
    $configDirectory = Resolve-FullPath -Value $ConfigPath

    # ---------------------------------------------------------------- 1. Check (the tool reads the file; nothing is written)
    Write-Host 'STEP 1: CHECK - the tool reads the platform file and asks its read-only guard about every command.' -ForegroundColor Cyan
    $pwshPath = (Get-Process -Id $PID).Path
    $checkOutput = & $pwshPath -NoLogo -NoProfile -NonInteractive -File $toolPath -ConfigPath $configDirectory -PlatformFile $platformPath
    $checkExit = $LASTEXITCODE
    foreach ($line in @($checkOutput)) { Write-Host ([string]$line) }
    if ($checkExit -eq 3) { throw 'The tool could not check the file (its message is shown above).' }
    if ($checkExit -ne 0) {
        Write-Host ''
        Write-Host 'The file did not pass the check. Correct what is listed above (PROBLEM and REFUSED), then run this script again.' -ForegroundColor Yellow
        $exitCode = 2
    }
    elseif (-not $PSBoundParameters.ContainsKey('SessionFile')) {
        Write-Host ''
        Write-Host 'The file passed the check. To see how a session would go, run this script again with -SessionFile (docs/platform-guide.md).'
        Write-Host 'To use the file: copy it to the folder platforms.local beside settings.json and approve it in the menu (option W).'
        $exitCode = 0
    }
    else {
        # ------------------------------------------------------------ 2. Replay (simulated device; no connection)
        Write-Host ''
        Write-Host 'STEP 2: REPLAY - the tool''s session code runs against the answers of the session file. No device is contacted.' -ForegroundColor Cyan
        $sessionPath = Resolve-FullPath -Value $SessionFile
        if (-not [System.IO.File]::Exists($sessionPath)) { throw "The session file was not found: $sessionPath" }
        $session = $null
        try { $session = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($sessionPath, [System.Text.UTF8Encoding]::new($false))) -AsHashtable -DateKind String -ErrorAction Stop }
        catch { throw "The session file is not valid JSON: $($_.Exception.Message)" }
        if ($session -isnot [System.Collections.IDictionary]) { throw 'The session file must hold one JSON object with the keys Prompt and Answers.' }
        foreach ($key in @($session.Keys)) { if ([string]$key -cnotin @('Prompt', 'Banner', 'Rejected', 'Answers') -and (-not ([string]$key).StartsWith('_'))) { throw "The session file has the unknown key '$key' (known: Prompt, Banner, Rejected, Answers; a key that starts with _ is a comment)." } }
        foreach ($name in 'Banner', 'Rejected', 'Answers') { if (-not $session.Contains($name)) { $session[$name] = $null } }
        if ((-not $session.Contains('Prompt')) -or ($session['Prompt'] -isnot [string]) -or ([string]::IsNullOrWhiteSpace([string]$session['Prompt']))) { throw 'The session file needs a Prompt: the prompt of the device, exactly as it shows it (for example "fw01>").' }
        if ($session['Answers'] -isnot [System.Collections.IDictionary]) { throw 'The session file needs Answers: an object with one entry per command, the command as its key and what the device printed as its value.' }

        # The functions and constants of the tool, defined here by dot-sourcing it with -LoadOnly: none of its own code runs.
        . $toolPath -LoadOnly
        foreach ($name in 'New-SSHSession', 'New-SSHShellStream', 'Remove-SSHSession') {
            $resolved = Get-Command -Name $name -ErrorAction Stop
            if (($resolved.CommandType -ne [System.Management.Automation.CommandTypes]::Function) -or (([string]$resolved.ScriptBlock.File) -ne $PSCommandPath)) { throw "The stand-in for $name is not the one this script defines, so the replay was not started (no connection is ever made from here)." }
        }
        $commonModule = [System.IO.Path]::Combine($PSScriptRoot, 'PSCatTools.Common.psm1')
        Import-Module -Name $commonModule -Force -ErrorAction Stop

        # The platform under test stands in the table of platforms as if it were approved - in this process only.
        $record = Read-PSCatToolsPlatformFile -Path $platformPath -Source 'Local'
        if ((-not $record.Valid) -or ($null -eq $record.Definition)) { throw "The platform file cannot be used: $(@($record.Problems) -join ' ')" }
        $refused = @(Get-PlatformCommandVerdict -Record $record | Where-Object { -not $_.Allowed })
        if ($refused.Count -gt 0) { throw 'The read-only guard refuses a command of the file; the replay was not started.' }
        $record.State = 'Approved'
        $record.Usable = $true
        $script:PlatformTable = @{ ([string]$record.Name) = $record }
        $script:PlatformUnusable = @{}
        $definition = $record.Definition

        $workFolder = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ('PSCatTools-replay-' + [guid]::NewGuid().ToString('N')))
        [void][System.IO.Directory]::CreateDirectory($workFolder)
        $settings = Get-DefaultSettings
        $settings.SecretVaultName = 'Replay'
        $settings.Paths.BackupRoot = [System.IO.Path]::Combine($workFolder, 'Backups')
        $settings.Paths.OutputRoot = [System.IO.Path]::Combine($workFolder, 'Output')
        $settings.Paths.LogRoot = [System.IO.Path]::Combine($workFolder, 'Logs')
        # a simulated device answers at once: a prompt that is not recognised should show after seconds, not minutes
        $settings.Throttle.ConnectTimeoutSeconds = 5
        $settings.Throttle.LoginTimeoutSeconds = 5
        $settings.Throttle.CommandTimeoutSeconds = 5
        $settings.Throttle.DeviceTimeoutSeconds = 120

        # One device of the platform and one job for everything the file describes, loaded the way the tool loads them.
        $inventoryDocument = [ordered]@{ Groups = @(); Devices = @([ordered]@{ Name = 'REPLAY-1'; Address = '192.0.2.1'; VendorProfile = [string]$record.Name; Port = 22; CredentialSecretName = 'Replay-Cred'; Enabled = $true }) }
        $jobs = [System.Collections.Generic.List[object]]::new()
        $jobs.Add([ordered]@{ Name = 'Backup'; Type = 'Device.Backup.RunningConfig'; Description = 'replay'; Targets = [ordered]@{ Devices = @('*') }; IncludeStartupConfig = (([string]$definition['Backup']['StartupConfig']).Length -gt 0) })
        $reportItems = @($definition['Reports'].Keys | ForEach-Object { [string]$_ })
        if ($reportItems.Count -gt 0) { $jobs.Add([ordered]@{ Name = 'Report'; Type = 'Device.Report'; Description = 'replay'; Targets = [ordered]@{ Devices = @('*') }; Items = $reportItems }) }
        foreach ($setName in @($definition['CommandSets'].Keys)) { $jobs.Add([ordered]@{ Name = ('Set.' + [string]$setName); Type = 'Device.CLI.ReadOnlyCommands'; Description = 'replay'; Targets = [ordered]@{ Devices = @('*') }; CommandSet = [string]$setName }) }
        if (@($definition['ExtraReadOnlyCommands']).Count -gt 0) { $jobs.Add([ordered]@{ Name = 'Extra'; Type = 'Device.CLI.ReadOnlyCommands'; Description = 'replay'; Targets = [ordered]@{ Devices = @('*') }; Commands = @($definition['ExtraReadOnlyCommands']) }) }
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        $inventoryPath = [System.IO.Path]::Combine($workFolder, 'inventory.json')
        $activitiesPath = [System.IO.Path]::Combine($workFolder, 'activities.json')
        [System.IO.File]::WriteAllText($inventoryPath, (ConvertTo-Json -InputObject $inventoryDocument -Depth 6), $utf8)
        [System.IO.File]::WriteAllText($activitiesPath, (ConvertTo-Json -InputObject ([ordered]@{ Activities = $jobs.ToArray() }) -Depth 6), $utf8)
        $inventory = Get-Inventory -Path $inventoryPath -Strict $false
        $device = @($inventory.Devices)[0]
        $activities = @(Get-Activities -Path $activitiesPath)
        $deviceProfile = Resolve-DeviceProfile -Device $device -Settings $settings

        $script:ReplayStream = New-ReplayStream -Session $session
        $password = [System.Security.SecureString]::new()
        $password.AppendChar('x')      # a dummy: no login is sent anywhere
        $stamp = [datetime]::UtcNow.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
        $work = Invoke-DeviceWork -Device $device -Profile $deviceProfile -Activity $activities -Credential ([pscredential]::new('replay', $password)) -EnableSecret $null -Settings $settings -FileStamp $stamp -TrustNewHostKeys $false

        Write-Host ''
        Write-Host ('Platform {0}, session {1}' -f $record.Name, $sessionPath)
        Write-Host 'What the tool sent, in order:'
        foreach ($sent in @($script:ReplayStream.Sent)) { Write-Host ('  > {0}' -f $sent) }
        Write-Host ''
        Write-Host 'How each job ended:'
        $failed = 0
        foreach ($result in @($work.Results)) {
            $ok = ($script:SuccessStatuses -contains [string]$result.Status)
            if (-not $ok) { $failed++ }
            Write-Host ('  {0,-22} {1,-24} {2}' -f $result.Activity, $result.Status, $result.Message) -ForegroundColor $(if ($ok) { 'Green' } else { 'Yellow' })
            if ((-not $ok) -and (([string]$result.Hint).Length -gt 0)) { Write-Host ('  {0,-22} hint: {1}' -f '', $result.Hint) }
        }
        if (@($work.Results).Count -eq 0) { $failed++; Write-Host '  (no job ran)' -ForegroundColor Yellow }
        $warnings = @($work.Log | Where-Object { [string]$_.level -in @('WARN', 'ERROR') })
        if ($warnings.Count -gt 0) {
            Write-Host ''
            Write-Host 'Warnings and errors the tool logged:'
            foreach ($entry in $warnings) { Write-Host ('  {0,-5} {1}: {2}' -f $entry.level, $entry.event, $entry.message) }
        }
        if ($script:ReplayStream.Missing.Count -gt 0) {
            Write-Host ''
            Write-Host 'Commands the session file has no answer for (they got the Rejected text, or nothing):' -ForegroundColor Yellow
            foreach ($missing in @($script:ReplayStream.Missing | Sort-Object -Unique)) { Write-Host ('  {0}' -f $missing) }
        }
        Write-Host ''
        Write-Host 'What the tool stored:'
        $stored = @(Get-ChildItem -LiteralPath $workFolder -Recurse -File | Where-Object { $_.FullName.StartsWith($settings.Paths.BackupRoot, [System.StringComparison]::Ordinal) -or $_.FullName.StartsWith($settings.Paths.OutputRoot, [System.StringComparison]::Ordinal) } | Sort-Object -Property FullName)
        foreach ($file in $stored) { Write-Host ('  {0}  ({1} line(s))' -f $file.FullName.Substring($workFolder.Length + 1), @([System.IO.File]::ReadAllLines($file.FullName)).Count) }
        if ($stored.Count -eq 0) { Write-Host '  (nothing)' }
        Write-Host ''
        if ($failed -eq 0) { Write-Host 'REPLAY RESULT: every job succeeded with these answers.' -ForegroundColor Green; $exitCode = 0 }
        else { Write-Host ('REPLAY RESULT: {0} job(s) did not succeed with these answers. See the lines above.' -f $failed) -ForegroundColor Yellow; $exitCode = 1 }
        Write-Host 'A replay shows how the tool reads the answers you saved. It cannot show how the real device behaves: the first real run is still the test.'
    }
}
catch {
    $exitCode = 3
    [Console]::Error.WriteLine("FATAL: $($_.Exception.Message)")
}
finally {
    if ($workFolder.Length -gt 0) {
        if ($KeepOutput) { Write-Host ('The folder with what the replay stored was kept: {0}' -f $workFolder) }
        else {
            # Only the folder this run created is removed: a new name under the temporary folder of this account.
            $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
            $isOwn = $workFolder.StartsWith($tempRoot, [System.StringComparison]::Ordinal) -and ([System.IO.Path]::GetFileName($workFolder) -cmatch '^PSCatTools-replay-[0-9a-f]{32}\z')
            if ($isOwn -and [System.IO.Directory]::Exists($workFolder)) {
                try { [System.IO.Directory]::Delete($workFolder, $true) } catch { Write-Host ('Note: the temporary folder could not be removed: {0}' -f $workFolder) }
            }
        }
    }
}
exit $exitCode
