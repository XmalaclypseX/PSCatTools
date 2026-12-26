# Shared by the session tests: simulated devices that live inside the test, and what the tool's functions need around them.
# Dot-source this file in a BeforeAll block. It is not a test file; nothing here contacts a device, a vault or the network.
#
#   - The tool's functions are loaded from src/Invoke-PSCatToolsReadOnly.ps1 through the AST: its own code does not run.
#   - New-SSHSession, New-SSHShellStream and Remove-SSHSession (Posh-SSH) are replaced by stand-ins that hand out a stream made
#     by New-TestStream. That stream answers with the text in tests/data/sim/answers.json (made by
#     tests/fake-switch/export_answers.py from the simulator) and keeps a list of every line the tool typed.
#   - Invoke-TestRun runs sample jobs on one simulated device through Invoke-DeviceWork, into a folder of its own under the
#     Pester test drive.

$toolPath = Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'
$toolAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $toolPath).Path, [ref]$null, [ref]$null)
$toolFunctions = $toolAst.FindAll({
        $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
    }, $false)
foreach ($toolFunction in $toolFunctions) { . ([scriptblock]::Create($toolFunction.Extent.Text)) }
Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force

# The tool runs under strict mode, so the tests do too.
Set-StrictMode -Version Latest

# Script-scope values the loaded functions read.
$script:ToolName = 'Invoke-PSCatToolsReadOnly'
$script:AdHocActivityName = 'AdHoc'
$script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
$script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'
$script:KnownVendors = @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
$script:KnownActivityTypes = @('Device.Backup.RunningConfig', 'Device.CLI.ReadOnlyCommands', 'Device.Report')
$script:KnownReportItems = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
$script:SuccessStatuses = @('Succeeded', 'Changed', 'Unchanged', 'FirstBackup')
$script:ParentLog = [System.Collections.Generic.List[object]]::new()
$script:LogFlushIndex = 0
$script:LogTextPath = $null
$script:LogJsonlPath = $null

$script:TestSourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
Initialize-PlatformTable -ToolRoot $script:TestSourceRoot
$script:TestAnswers = ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data/sim/answers.json') -Raw) -AsHashtable
$script:TestNextStream = $null
$script:TestPlatforms = [ordered]@{
    ios   = @{ Vendor = 'Cisco.IOS'; Name = 'SIM-IOS'; Address = '192.0.2.11'; Group = 'Access-Switches' }
    iosxe = @{ Vendor = 'Cisco.IOSXE'; Name = 'SIM-IOSXE'; Address = '192.0.2.12'; Group = 'Core-Switches' }
    nxos  = @{ Vendor = 'Cisco.NXOS'; Name = 'SIM-NXOS'; Address = '192.0.2.13'; Group = 'Core-Switches' }
    panos = @{ Vendor = 'PaloAlto.PANOS'; Name = 'SIM-PANOS'; Address = '192.0.2.14'; Group = 'Firewalls' }
}

# The lockout guard and the folder claims keep their tables for the whole process; a test run starts without them.
foreach ($slot in 'PSCatTools.AuthState', 'PSCatTools.LoginGate', 'PSCatTools.FolderClaims', 'PSCatTools.FolderGate') { [System.AppDomain]::CurrentDomain.SetData($slot, $null) }

function New-SSHSession {
    # Stand-in for the Posh-SSH cmdlet: no connection is made.
    [CmdletBinding()]
    param($ComputerName, $Port, $Credential, $ConnectionTimeout, $KeepAliveInterval, [switch]$AcceptKey, [switch]$ErrorOnUntrusted)
    return [pscustomobject]@{ Connected = $true; Host = [string]$ComputerName; Port = $Port }
}

function New-SSHShellStream {
    # Stand-in for the Posh-SSH cmdlet: hands out the simulated stream that the test prepared.
    [CmdletBinding()]
    param($SSHSession, $Columns, $Rows, $BufferSize)
    return $script:TestNextStream
}

function Remove-SSHSession {
    # Stand-in for the Posh-SSH cmdlet.
    [CmdletBinding()]
    param($SSHSession)
}

function New-TestStream {
    # A simulated device behind the three members the tool uses of a shell stream: DataAvailable, Read and WriteLine (and
    # Flush / Dispose, which do nothing). Faults, as in tests/fake-switch/fakeios.py:
    #   echo_redraw = n                 n lines with the prompt and the command again, a prompt on its own and an empty line,
    #                                   in front of every answer
    #   stall = '<command>'             half of that answer arrives and then nothing more, not even a prompt
    #   reject = @{ '<command>' = '<answer>' }   the device rejects that command ('auth' and 'invalid' give the Cisco texts)
    #   near_empty = $true              show running-config / show startup-config answer with a few lines and 'end'
    #   truncate = @{ '<command>' = n } only the first n lines of that answer
    #   slow_command = @{ '<command>' = milliseconds }   wait that long before the answer
    #   config_mode_after = '<command>' the prompt after that command is a configuration-mode prompt
    #   user_exec = $true               the prompt ends in '>' where it would end in '#' (a login that starts in user EXEC)
    #   enable_password = '<text>'      with user_exec: 'enable' asks for a password and that text raises the session
    #   answers = @{ '<command>' = @(lines) }    other answers than the recorded ones
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Spec,
        [hashtable]$Faults = @{}
    )
    $stream = [pscustomobject]@{
        Spec   = $Spec
        Faults = $Faults
        Queue  = [System.Collections.Generic.Queue[string]]::new()
        Sent   = [System.Collections.Generic.List[string]]::new()
        Mode   = ''
        Closed = $false
        Raised = $false      # 'enable' succeeded: the prompt ends in '#' again
        AwaitEnable = $false
    }
    $stream | Add-Member -MemberType ScriptProperty -Name DataAvailable -Value { $this.Queue.Count -gt 0 }
    $stream | Add-Member -MemberType ScriptMethod -Name Read -Value { $this.Queue.Dequeue() }
    $stream | Add-Member -MemberType ScriptMethod -Name Flush -Value { }
    $stream | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Closed = $true }
    $stream | Add-Member -MemberType ScriptMethod -Name GetPrompt -Value {
        $prompt = [string]$this.Spec['Prompt']
        if ($this.Mode -eq 'config') {
            if ($prompt.Contains('>')) { return $prompt.Replace('>', '#') }      # user@host# is configuration mode on PAN-OS
            return $prompt.Replace('#', '(config)#')
        }
        if ($this.Faults.ContainsKey('user_exec') -and $this.Faults['user_exec'] -and (-not $this.Raised)) { return $prompt.Replace('#', '>') }
        return $prompt
    }
    $stream | Add-Member -MemberType ScriptMethod -Name WriteLine -Value {
        param([string]$Text)
        $faults = $this.Faults
        if ($this.AwaitEnable) {
            # the line after 'enable' is the enable secret: it is not echoed and not kept
            $this.AwaitEnable = $false
            $this.Sent.Add('<enable secret>')
            if ($faults.ContainsKey('enable_password') -and ($Text -ceq [string]$faults['enable_password'])) { $this.Raised = $true; $this.Queue.Enqueue("`r`n" + $this.GetPrompt()) }
            else { $this.Queue.Enqueue("`r`n% Access denied`r`n`r`n" + $this.GetPrompt()) }
            return
        }
        $this.Sent.Add($Text)
        $key = ($Text.Trim().ToLowerInvariant() -split '\s+') -join ' '
        if ($key -in @('exit', 'logout', 'quit')) { $this.Closed = $true; return }
        if (($key -eq 'enable') -and $faults.ContainsKey('user_exec') -and $faults['user_exec'] -and (-not $this.Raised)) {
            $this.Queue.Enqueue($Text + "`r`n")
            $this.AwaitEnable = $true
            $this.Queue.Enqueue('Password: ')
            return
        }
        $out = $null
        if ($faults.ContainsKey('answers') -and $faults['answers'].ContainsKey($key)) { $out = @($faults['answers'][$key]) }
        elseif ($this.Spec['Answers'].Contains($key)) { $out = @($this.Spec['Answers'][$key]) }
        else { $out = @($this.Spec['Invalid']) }
        if ($faults.ContainsKey('reject') -and $faults['reject'].ContainsKey($key)) {
            $kind = [string]$faults['reject'][$key]
            if ($kind -eq 'auth') { $out = @('Command authorization failed.', '') }
            elseif ($kind -eq 'invalid') { $out = @($this.Spec['Invalid']) }
            else { $out = @($kind) }
        }
        if ($faults.ContainsKey('near_empty') -and $faults['near_empty'] -and ($key -in @('show running-config', 'show startup-config'))) {
            $out = @('Building configuration...', '', 'Current configuration : 66 bytes', '!', '!', '!', 'end', '')
        }
        if ($faults.ContainsKey('truncate') -and $faults['truncate'].ContainsKey($key)) { $out = @($out | Select-Object -First ([int]$faults['truncate'][$key])) }
        if ($faults.ContainsKey('slow_command') -and $faults['slow_command'].ContainsKey($key)) { Start-Sleep -Milliseconds ([int]$faults['slow_command'][$key]) }
        $this.Queue.Enqueue($Text + "`r`n")
        if ($faults.ContainsKey('stall') -and ([string]$faults['stall'] -eq $key)) {
            $half = @($out | Select-Object -First ([Math]::Max(1, [int]($out.Count / 2))))
            $this.Queue.Enqueue(($half -join "`r`n") + "`r`n")
            return
        }
        $body = ''
        if ($faults.ContainsKey('echo_redraw') -and ([int]$faults['echo_redraw'] -gt 0)) {
            $again = $this.GetPrompt() + $Text.Trim()
            $leftover = @(@(1..([int]$faults['echo_redraw']) | ForEach-Object { $again }) + @($this.GetPrompt(), ''))
            $body += ($leftover -join "`r`n") + "`r`n"
        }
        if ($out.Count -gt 0) { $body += ($out -join "`r`n") + "`r`n" }
        if ($faults.ContainsKey('config_mode_after') -and ([string]$faults['config_mode_after'] -eq $key)) { $this.Mode = 'config' }
        $this.Queue.Enqueue($body + $this.GetPrompt())
    }
    $motd = [string]$Spec['Motd']
    if ($motd.Length -gt 0) { $stream.Queue.Enqueue("`r`n" + $motd.Replace("`n", "`r`n") + "`r`n") }
    $stream.Queue.Enqueue("`r`n" + $stream.GetPrompt())
    return $stream
}

function Get-TestSettings {
    # The tool's default settings with the three data folders under Root.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, [int]$SlowCommandSeconds = 20, [hashtable]$Security = @{})
    $settings = Get-DefaultSettings
    $settings.SecretVaultName = 'TestVault'
    $settings.Paths.BackupRoot = [System.IO.Path]::Combine($Root, 'Backups')
    $settings.Paths.OutputRoot = [System.IO.Path]::Combine($Root, 'Output')
    $settings.Paths.LogRoot = [System.IO.Path]::Combine($Root, 'Logs')
    $settings.Throttle.SlowCommandSeconds = $SlowCommandSeconds
    foreach ($key in @($Security.Keys)) { $settings.Security[$key] = $Security[$key] }
    return $settings
}

function Get-TestSettingsLoad {
    # Writes a settings.json with the given Throttle values into the test drive and loads it the way the tool does.
    [CmdletBinding()]
    param([hashtable]$Throttle = @{})
    $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($root)
    $document = [ordered]@{
        SecretVaultName = 'TestVault'
        Paths           = [ordered]@{ BackupRoot = [System.IO.Path]::Combine($root, 'Backups'); OutputRoot = [System.IO.Path]::Combine($root, 'Output'); LogRoot = [System.IO.Path]::Combine($root, 'Logs') }
        Throttle        = $Throttle
    }
    $path = Join-Path $root 'settings.json'
    Set-Content -LiteralPath $path -Value (ConvertTo-Json -InputObject $document -Depth 5) -Encoding utf8NoBOM
    return (Get-Settings -Path $path -Strict $true)
}

function New-TestDeviceEntry {
    # One inventory device for a simulated platform ('ios', 'iosxe', 'nxos', 'panos').
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Platform, [hashtable]$Overrides = @{}, [string]$EnableSecretName = '')
    $known = $script:TestPlatforms[$Platform]
    return [pscustomobject]@{
        Name = [string]$known.Name; Address = [string]$known.Address; VendorProfile = [string]$known.Vendor; Port = 22
        CredentialSecretName = 'Sim-Cred'; EnableSecretName = $EnableSecretName; Enabled = $true; ProfileOverrides = $Overrides
        Groups = @([string]$known.Group)
        RejectedCommandHint = (Get-PlatformRejectedHint -Vendor ([string]$known.Vendor))      # as the tool's own list of devices carries it
    }
}

function Get-TestProfile {
    # The resolved profile of a device, as the tool builds it before a run.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Device, [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Settings)
    return (Resolve-DeviceProfile -Device $Device -Settings $Settings)
}

function Invoke-TestGuard {
    # The read-only guard's answer for one command on one platform.
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Command, [Parameter(Mandatory = $true)][string]$Vendor, [bool]$AllowEnable = $false, [string[]]$ExtraBlockedPatterns = @())
    return (Test-ReadOnlyCommand -Command $Command -Rules (Get-PlatformGuardRule -Vendor $Vendor) -AllowEnable $AllowEnable -ExtraBlockedPatterns $ExtraBlockedPatterns)
}

function Get-TestActivity {
    # The jobs of the sample activities.json, by name (wildcards allowed).
    [CmdletBinding()]
    param([string[]]$Name = @('*'))
    $all = @(Get-Activities -Path ([System.IO.Path]::Combine($script:TestSourceRoot, 'activities.json')))
    return @($all | Where-Object { Test-NameMatch -Name $_.Name -Pattern $Name })
}

function Invoke-TestRun {
    # Runs sample jobs on one simulated device through the tool's worker (Invoke-DeviceWork) and returns what it stored,
    # logged and typed. Give -Root to run again into the folders of an earlier run (a second backup).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Platform,
        [hashtable]$Faults = @{},
        [string[]]$ActivityName = @('*'),
        [string]$Root = '',
        [int]$SlowCommandSeconds = 20,
        [hashtable]$Overrides = @{},
        [string]$FileStamp = '20261226-000000',
        [int]$CommandTimeoutSeconds = 0,
        [hashtable]$Security = @{},
        [string]$EnableSecretText = ''
    )
    if ($Root.Length -eq 0) { $Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) }
    [void][System.IO.Directory]::CreateDirectory($Root)
    $settings = Get-TestSettings -Root $Root -SlowCommandSeconds $SlowCommandSeconds -Security $Security
    $enableName = ''
    $enableSecret = $null
    if ($EnableSecretText.Length -gt 0) {
        $enableName = 'Sim-Enable'
        $enableSecret = [System.Security.SecureString]::new()      # made-up text for the simulated device
        foreach ($character in $EnableSecretText.ToCharArray()) { $enableSecret.AppendChar($character) }
    }
    $device = New-TestDeviceEntry -Platform $Platform -Overrides $Overrides -EnableSecretName $enableName
    $deviceProfile = Get-TestProfile -Device $device -Settings $settings
    $activities = @(Get-TestActivity -Name $ActivityName | Where-Object { @(Select-ActivityDevice -Activity $_ -Device @($device)).Count -gt 0 })
    if ($CommandTimeoutSeconds -gt 0) { foreach ($activity in $activities) { $activity.CommandTimeoutSeconds = $CommandTimeoutSeconds } }
    $password = [System.Security.SecureString]::new()
    $password.AppendChar('x')      # a dummy credential for the tests; no real password is involved
    $stream = New-TestStream -Spec $script:TestAnswers['Platforms'][$Platform] -Faults $Faults
    $script:TestNextStream = $stream
    $work = Invoke-DeviceWork -Device $device -Profile $deviceProfile -Activity $activities -Credential ([pscredential]::new('backupuser', $password)) -EnableSecret $enableSecret -Settings $settings -FileStamp $FileStamp -TrustNewHostKeys $false
    return [pscustomobject]@{ Root = $Root; Results = @($work.Results); Log = @($work.Log); Sent = [string[]]$stream.Sent.ToArray(); Stream = $stream; Device = $device; Profile = $deviceProfile }
}

function Get-TestFileHash {
    # SHA-256 of one stored file, named by its path below the run's folder (with forward slashes).
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$RelativePath)
    $path = [System.IO.Path]::Combine([string[]](@([string]$Run.Root) + @($RelativePath.Split('/'))))
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}

function Get-TestRunRecord {
    # What one run left behind, without anything that changes from run to run: the result of every job, every line the
    # tool typed, the log events in their order, and a hash of every stored file. Used by the recorded-behaviour tests.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Run)
    $results = @($Run.Results | ForEach-Object {
            $summary = $null
            if ($null -ne $_.Summary) { $summary = [ordered]@{}; foreach ($key in @($_.Summary.Keys | Sort-Object)) { $summary[[string]$key] = [string]$_.Summary[$key] } }
            [ordered]@{
                Activity = [string]$_.Activity; Status = [string]$_.Status; ErrorCategory = [string]$_.ErrorCategory; Message = [string]$_.Message; Hint = [string]$_.Hint
                Added = [int]$_.Added; Removed = [int]$_.Removed; BlockedCommand = [string]$_.BlockedCommand; BlockedRule = [string]$_.BlockedRule
                Items = @(@($_.Items) | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Kind, $_.Status, $_.Command, $_.Message })
                Summary = $summary
            }
        })
    $files = [ordered]@{}
    $rootFull = [System.IO.Path]::GetFullPath([string]$Run.Root)
    foreach ($top in 'Backups', 'Output') {
        $folder = [System.IO.Path]::Combine($rootFull, $top)
        if (-not [System.IO.Directory]::Exists($folder)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -Recurse -File | Sort-Object -Property FullName)) {
            $relative = $file.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
            if ($file.Name -in @('owner.json', 'last-backup.json')) {
                # only the values that do not hold a time; keys that a later version adds are compared by their own tests
                $document = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($file.FullName)) -DateKind String
                $kept = [ordered]@{}
                foreach ($name in 'Device', 'Folder', 'Address', 'Port', 'Status', 'FileStamp') { if ($null -ne $document.PSObject.Properties[$name]) { $kept[$name] = [string]$document.PSObject.Properties[$name].Value } }
                $files[$relative] = (ConvertTo-Json -InputObject $kept -Compress)
            }
            else { $files[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash }
        }
    }
    $events = @($Run.Log | ForEach-Object { '{0}|{1}|{2}' -f $_.level, $_.event, $_.activity })
    return [ordered]@{ Results = $results; Sent = @($Run.Sent); Events = $events; Files = $files }
}

function Assert-TestRecord {
    # Compares a value with the copy recorded in tests/data/golden/<Name>.json (as JSON text, line by line). With the
    # environment variable PSCATTOOLS_RECORD set to 1 the file is written instead: do that only when a change of behaviour is
    # intended, and read the difference before you commit it.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)]$Actual)
    $path = [System.IO.Path]::Combine($PSScriptRoot, 'data', 'golden', "$Name.json")
    $text = (ConvertTo-Json -InputObject $Actual -Depth 12).Replace("`r`n", "`n") + "`n"
    if ($env:PSCATTOOLS_RECORD -eq '1') {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $text, [System.Text.UTF8Encoding]::new($false))
        Set-ItResult -Skipped -Because "recorded $Name.json"
        return
    }
    [System.IO.File]::Exists($path) | Should -BeTrue -Because "the recorded copy $path must exist"
    $expected = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n")
    if ($text -cne $expected) {
        $actualLines = $text.Split("`n")
        $expectedLines = $expected.Split("`n")
        $index = 0
        while (($index -lt $actualLines.Length) -and ($index -lt $expectedLines.Length) -and ($actualLines[$index] -ceq $expectedLines[$index])) { $index++ }
        $was = if ($index -lt $expectedLines.Length) { $expectedLines[$index] } else { '(end of the recorded copy)' }
        $now = if ($index -lt $actualLines.Length) { $actualLines[$index] } else { '(end)' }
        throw "$Name differs from the recorded copy at line $($index + 1).`n  recorded: $was`n  now:      $now"
    }
}
