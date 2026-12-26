# PSCatTools unit tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded from the scripts, through the AST: no script's own code runs, no switch is contacted.
# Every secret-looking value in these tests and in tests/data is made up.

BeforeAll {
    $toolPath = Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $toolPath).Path, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $false)
    foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }

    # The tool runs under strict mode, so the tests do too.
    Set-StrictMode -Version Latest

    # What the tool knows about each platform comes from the files in src/platforms, through the shared module.
    Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
    Initialize-PlatformTable -ToolRoot (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path

    # Script-scope values the loaded functions read.
    $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
    $script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'

    function New-TestFailure {
        param([string]$Device, [string]$Activity, [string]$Category, [string]$Status = 'Failed', [string]$RunId = 'PSCat_OLD')
        [pscustomobject]@{ Device = $Device; Activity = $Activity; Status = $Status; ErrorCategory = $Category; Message = "m-$Category"; RunId = $RunId }
    }
    function New-TestItem {
        param([string]$Device, [string]$Secret, [bool]$Usable = $true)
        $credential = $null
        if ($Usable) {
            # A dummy credential for the tests; no real password is involved.
            $dummy = [System.Security.SecureString]::new()
            $dummy.AppendChar('x')
            $credential = [pscredential]::new('u', $dummy)
        }
        [pscustomobject]@{ Device = [pscustomobject]@{ Name = $Device; CredentialSecretName = $Secret }; Credential = $credential; SecretFailure = '' }
    }
    function New-TestContext {
        param([string]$Folder, [string]$Device, [string]$Address, [int]$Port = 22)
        [pscustomobject]@{
            FolderName = $Folder; PreviousFolder = ''; TakenOverFrom = ''; FolderNote = ''
            Device = [pscustomobject]@{ Name = $Device; Address = $Address; Port = $Port }
            Log = [System.Collections.Generic.List[object]]::new()
        }
    }
}

Describe 'Merge-RunFailure' {
    BeforeAll {
        $script:valid = [string[]]@((Get-FailureKey 'SW1' 'Backup.Running'), (Get-FailureKey 'SW2' 'Backup.Running'), (Get-FailureKey 'SW2' 'Report.Mac'))
    }
    It 'keeps a failure whose device and job were not run this time' {
        $kept = @(Merge-RunFailure -Previous @(New-TestFailure 'SW2' 'Backup.Running' 'Timeout') -ScopeKey ([string[]]@((Get-FailureKey 'SW1' 'Backup.Running'))) -ValidKey $valid)
        $kept.Count | Should -Be 1
        $kept[0].Device | Should -Be 'SW2'
        $kept[0].CarriedOver | Should -BeTrue
        $kept[0].RunId | Should -Be 'PSCat_OLD'
    }
    It 'drops a failure whose device and job were run this time (the new result replaces it)' {
        @(Merge-RunFailure -Previous @(New-TestFailure 'SW2' 'Backup.Running' 'Timeout') -ScopeKey ([string[]]@((Get-FailureKey 'sw2' 'backup.running'))) -ValidKey $valid).Count | Should -Be 0
    }
    It 'keeps the failure of another job on the same device' {
        $kept = @(Merge-RunFailure -Previous @(New-TestFailure 'SW2' 'Report.Mac' 'Timeout') -ScopeKey ([string[]]@((Get-FailureKey 'SW2' 'Backup.Running'))) -ValidKey $valid)
        $kept.Count | Should -Be 1
        $kept[0].Activity | Should -Be 'Report.Mac'
    }
    It 'drops a failure for a device or job that no longer exists in the configuration' {
        @(Merge-RunFailure -Previous @((New-TestFailure 'GONE' 'Backup.Running' 'Timeout'), (New-TestFailure 'SW1' 'Old.Job' 'Timeout')) -ScopeKey ([string[]]@()) -ValidKey $valid).Count | Should -Be 0
    }
    It 'lists a pair once even when the old file held it twice' {
        @(Merge-RunFailure -Previous @((New-TestFailure 'SW2' 'Report.Mac' 'Timeout'), (New-TestFailure 'sw2' 'report.mac' 'Network')) -ScopeKey ([string[]]@()) -ValidKey $valid).Count | Should -Be 1
    }
    It 'returns nothing for an empty list' {
        @(Merge-RunFailure -Previous @() -ScopeKey ([string[]]@()) -ValidKey $valid).Count | Should -Be 0
    }
}

Describe 'Select-RetryPair' {
    It 'selects only causes a retry can cure' {
        $failures = @(
            (New-TestFailure 'SW1' 'Backup.Running' 'Network'), (New-TestFailure 'SW2' 'Backup.Running' 'Timeout'),
            (New-TestFailure 'SW3' 'Backup.Running' 'Incomplete'), (New-TestFailure 'SW4' 'Backup.Running' 'Interrupted'),
            (New-TestFailure 'SW5' 'Backup.Running' 'LoginSkipped'), (New-TestFailure 'SW6' 'Backup.Running' 'Authentication'),
            (New-TestFailure 'SW7' 'Backup.Running' 'HostKey'), (New-TestFailure 'SW8' 'Backup.Running' 'FolderCollision'),
            (New-TestFailure 'SW9' 'Backup.Running' 'PolicyBlock' 'BlockedByReadOnlyPolicy'), (New-TestFailure 'SW10' 'Backup.Running' 'Unexpected'),
            (New-TestFailure 'SW11' 'Backup.Running' 'DeviceError'), (New-TestFailure 'SW12' 'Backup.Running' 'Algorithm')
        )
        $map = Select-RetryPair -Failure $failures -ActivityPattern @('*')
        (@($map.Keys) | Sort-Object) -join ',' | Should -Be 'SW1,SW2,SW3,SW4,SW5'
    }
    It 'never selects a policy block even when its category looks retryable' {
        (Select-RetryPair -Failure @(New-TestFailure 'SW1' 'Backup.Running' 'Timeout' 'BlockedByReadOnlyPolicy') -ActivityPattern @('*')).Count | Should -Be 0
    }
    It 'limits the selection to the named activities' {
        $failures = @((New-TestFailure 'SW1' 'Report.Mac' 'Timeout'), (New-TestFailure 'SW2' 'Backup.Running' 'Timeout'))
        $map = Select-RetryPair -Failure $failures -ActivityPattern @('Backup.Running')
        @($map.Keys) | Should -Be @('SW2')
        (Select-RetryPair -Failure @(New-TestFailure 'SW1' 'Report.Mac' 'Timeout') -ActivityPattern @('Backup.Running')).Count | Should -Be 0
    }
    It 'collects every outstanding job of a device, once each' {
        $failures = @((New-TestFailure 'SW1' 'Report.Mac' 'Timeout'), (New-TestFailure 'SW1' 'Backup.Running' 'Network'), (New-TestFailure 'SW1' 'Report.Mac' 'Timeout'))
        $map = Select-RetryPair -Failure $failures -ActivityPattern @('*')
        (@($map['SW1']) | Sort-Object) -join ',' | Should -Be 'Backup.Running,Report.Mac'
    }
    It 'ignores names that are not safe device or activity names' {
        (Select-RetryPair -Failure @((New-TestFailure '../evil' 'Backup.Running' 'Timeout'), (New-TestFailure 'SW1' 'Bad*Name' 'Timeout')) -ActivityPattern @('*')).Count | Should -Be 0
    }
}

Describe 'Get-LoginGateState' {
    BeforeAll { $script:queue = [string[]]@('SW1', 'SW2', 'SW3', 'SW4', 'SW5') }
    It 'lets everyone log in once a switch accepted the login' {
        (Get-LoginGateState -AuthKey ([string[]]@('ok:cred-a', 'no:Cred-A:SW1')) -CredentialName 'Cred-A' -DeviceName 'SW5' -Limit 2 -Queue $queue).Action | Should -Be 'Go'
    }
    It 'sends no login once the limit of refusals is reached' {
        $state = Get-LoginGateState -AuthKey ([string[]]@('no:Cred-A:SW2', 'no:cred-a:SW1', 'done:Cred-A:SW1', 'done:Cred-A:SW2')) -CredentialName 'Cred-A' -DeviceName 'SW3' -Limit 2 -Queue $queue
        $state.Action | Should -Be 'Skip'
        $state.RefusedBy | Should -Be @('SW1', 'SW2')
    }
    It 'lets the first (limit) switches of the queue try, and makes the rest wait' {
        foreach ($name in 'SW1', 'SW2') { (Get-LoginGateState -AuthKey ([string[]]@()) -CredentialName 'Cred-A' -DeviceName $name -Limit 2 -Queue $queue).Action | Should -Be 'Turn' -Because $name }
        foreach ($name in 'SW3', 'SW4', 'SW5') { (Get-LoginGateState -AuthKey ([string[]]@()) -CredentialName 'Cred-A' -DeviceName $name -Limit 2 -Queue $queue).Action | Should -Be 'Wait' -Because $name }
    }
    It 'moves the queue on when a switch ahead has finished without an answer' {
        (Get-LoginGateState -AuthKey ([string[]]@('done:Cred-A:SW1')) -CredentialName 'Cred-A' -DeviceName 'SW3' -Limit 2 -Queue $queue).Action | Should -Be 'Turn'
        (Get-LoginGateState -AuthKey ([string[]]@('done:Cred-A:SW1')) -CredentialName 'Cred-A' -DeviceName 'SW4' -Limit 2 -Queue $queue).Action | Should -Be 'Wait'
    }
    It 'allows one login fewer in flight after each refusal' {
        # SW1 refused and is done; SW2 is still trying: SW3 has to wait, because one more refusal reaches the limit.
        (Get-LoginGateState -AuthKey ([string[]]@('no:Cred-A:SW1', 'done:Cred-A:SW1')) -CredentialName 'Cred-A' -DeviceName 'SW3' -Limit 2 -Queue $queue).Action | Should -Be 'Wait'
        (Get-LoginGateState -AuthKey ([string[]]@('no:Cred-A:SW1', 'done:Cred-A:SW1', 'done:Cred-A:SW2')) -CredentialName 'Cred-A' -DeviceName 'SW3' -Limit 2 -Queue $queue).Action | Should -Be 'Turn'
    }
    It 'does not count refusals or finished switches of another login' {
        (Get-LoginGateState -AuthKey ([string[]]@('no:Cred-AB:SW1', 'no:Cred-AB:SW2', 'ok:Cred-B', 'done:Cred-AB:SW1')) -CredentialName 'Cred-A' -DeviceName 'SW3' -Limit 2 -Queue $queue).Action | Should -Be 'Wait'
    }
    It 'does not gate a login that only one switch uses, or when the guard is off' {
        (Get-LoginGateState -AuthKey ([string[]]@()) -CredentialName 'Cred-B' -DeviceName 'NX1' -Limit 2 -Queue ([string[]]@('NX1'))).Action | Should -Be 'Go'
        (Get-LoginGateState -AuthKey ([string[]]@()) -CredentialName 'Cred-B' -DeviceName 'NX1' -Limit 2).Action | Should -Be 'Go'
        (Get-LoginGateState -AuthKey ([string[]]@('no:Cred-A:SW1', 'no:Cred-A:SW2')) -CredentialName 'Cred-A' -DeviceName 'SW5' -Limit 0 -Queue $queue).Action | Should -Be 'Go'
    }
    It 'never lets more switches refuse one login than the limit, whatever the order of events (<Limit> of <Count>, seed <Seed>)' -ForEach @(
        @{ Limit = 1; Count = 6; Seed = 11 }, @{ Limit = 2; Count = 9; Seed = 12 }, @{ Limit = 3; Count = 12; Seed = 13 }, @{ Limit = 2; Count = 30; Seed = 14 }, @{ Limit = 5; Count = 7; Seed = 15 }
    ) {
        # Simulation: every switch refuses the login or gives no answer. Workers ask the gate in a random order, and the
        # ones in flight finish in a random order. The wrong login must never reach more than Limit switches.
        $random = [System.Random]::new($Seed)
        $names = [string[]]@(1..$Count | ForEach-Object { 'SW{0:d2}' -f $_ })
        $keys = [System.Collections.Generic.List[string]]::new()
        $inFlight = [System.Collections.Generic.List[string]]::new()
        $finished = [System.Collections.Generic.HashSet[string]]::new()
        $loginsSent = 0
        $guard = 0
        while (($finished.Count -lt $Count) -and ($guard -lt 5000)) {
            $guard++
            $waiting = @($names | Where-Object { (-not $finished.Contains($_)) -and (-not $inFlight.Contains($_)) })
            if (($waiting.Count -gt 0) -and (($inFlight.Count -eq 0) -or ($random.Next(3) -gt 0))) {
                $name = $waiting[$random.Next($waiting.Count)]
                $state = Get-LoginGateState -AuthKey ([string[]]$keys.ToArray()) -CredentialName 'Cred-A' -DeviceName $name -Limit $Limit -Queue $names
                if ($state.Action -in @('Turn', 'Go')) { $inFlight.Add($name); $loginsSent++ }
                elseif ($state.Action -eq 'Skip') { $keys.Add("done:Cred-A:$name"); [void]$finished.Add($name) }
            }
            elseif ($inFlight.Count -gt 0) {
                $name = $inFlight[$random.Next($inFlight.Count)]
                [void]$inFlight.Remove($name)
                # Two in three refuse; the rest give no answer. The refusal is recorded before 'done', as the worker does.
                if ($random.Next(3) -gt 0) { $keys.Add("no:Cred-A:$name") }
                $keys.Add("done:Cred-A:$name")
                [void]$finished.Add($name)
            }
            $refusedNow = @($keys | Where-Object { $_.StartsWith('no:') }).Count
            ($refusedNow + $inFlight.Count) | Should -BeLessOrEqual $Limit -Because 'refusals so far plus logins in flight must never exceed the limit'
        }
        $finished.Count | Should -Be $Count -Because 'every switch must get an answer from the gate (no deadlock)'
        @($keys | Where-Object { $_.StartsWith('no:') }).Count | Should -BeLessOrEqual $Limit
    }
}

Describe 'New-LoginGate' {
    It 'queues the switches of a shared login in the order given and leaves the rest alone' {
        $items = @((New-TestItem 'SW3' 'Cred-A'), (New-TestItem 'NX1' 'Cred-B'), (New-TestItem 'SW1' 'Cred-A'), (New-TestItem 'SW2' 'Cred-A' $false), (New-TestItem 'SW4' 'Cred-A'))
        $gate = New-LoginGate -Item $items -Limit 2 -StepSeconds 60
        @($gate.Queues.Keys) | Should -Be @('Cred-A')
        $gate.Queues['cred-a'] | Should -Be @('SW3', 'SW1', 'SW4')
        $gate.WaitSeconds['Cred-A'] | Should -Be 210
        $gate.TotalWaitSeconds | Should -Be 210
    }
    It 'builds no queue when the guard is off' {
        $gate = New-LoginGate -Item @((New-TestItem 'SW1' 'Cred-A'), (New-TestItem 'SW2' 'Cred-A')) -Limit 0 -StepSeconds 60
        $gate.Queues.Count | Should -Be 0
        $gate.TotalWaitSeconds | Should -Be 0
    }
}

Describe 'Test-AlertTrigger' {
    BeforeAll { $script:quiet = [pscustomobject]@{ Total = 4; Succeeded = 4; Changed = 0; Blocked = 0; Failed = 0; FirstBackup = 0 } }
    It 'stays quiet for a clean run with nothing outstanding' {
        Test-AlertTrigger -Trigger 'OnErrorOnly' -Summary $quiet | Should -BeFalse
        Test-AlertTrigger -Trigger 'OnChangeOrError' -Summary $quiet | Should -BeFalse
        Test-AlertTrigger -Trigger 'Always' -Summary $quiet | Should -BeTrue
    }
    It 'alerts when failures of earlier runs are outstanding or a backup is overdue' {
        Test-AlertTrigger -Trigger 'OnErrorOnly' -Summary $quiet -Attention 1 | Should -BeTrue
        Test-AlertTrigger -Trigger 'OnChangeOrError' -Summary $quiet -Attention 3 | Should -BeTrue
    }
}

Describe 'Get-ErrorCategory' {
    It 'classifies <Text> as <Expected>' -ForEach @(
        @{ Text = 'An established connection was aborted by the server.'; Expected = 'Network' }
        @{ Text = "The server response does not contain an SSH identification string.`nThe connection to the remote server was probably closed"; Expected = 'Network' }
        @{ Text = 'Connection refused'; Expected = 'Network' }
        @{ Text = 'Connection reset by peer'; Expected = 'Network' }
        @{ Text = 'Client not connected.'; Expected = 'Network' }
        @{ Text = 'Permission denied (password).'; Expected = 'Authentication' }
        @{ Text = 'Permission denied (keyboard-interactive).'; Expected = 'Authentication' }
        @{ Text = 'Host key could not be verified.'; Expected = 'HostKey' }
        @{ Text = 'Socket read operation has timed out after 8000 milliseconds.'; Expected = 'Timeout' }
        @{ Text = 'No matching key exchange algorithm found'; Expected = 'Algorithm' }
        @{ Text = 'something nobody expected'; Expected = 'Unexpected' }
    ) {
        Get-ErrorCategory -Exception ([System.Exception]::new($Text)) | Should -Be $Expected
    }
    It 'classifies a TimeoutException as Timeout' {
        Get-ErrorCategory -Exception ([System.TimeoutException]::new('x')) | Should -Be 'Timeout'
    }
}

Describe 'Resolve-ExceptionOutcome' {
    It 'maps the lost-connection exception to a fatal Network failure' {
        $lost = [System.IO.IOException]::new('The SSH connection was closed by the device while waiting for its prompt (10 characters received).')
        $lost.Data['Kind'] = 'Network'
        $outcome = Resolve-ExceptionOutcome -Exception $lost
        $outcome.Category | Should -Be 'Network'
        $outcome.Status | Should -Be 'Failed'
        $outcome.Fatal | Should -BeTrue
    }
}

Describe 'Hide-DiffSecret' {
    It 'masks <Line>' -ForEach @(
        @{ Line = '+ standby 10 authentication PLAINSECRET' }
        @{ Line = '- standby authentication PLAINSECRET' }
        @{ Line = '+ standby 10 authentication md5 key-string PLAINSECRET' }
        @{ Line = '+ standby 10 authentication text PLAINSECRET' }
        @{ Line = '+enable secret 9 PLAINSECRET' }
        @{ Line = '+snmp-server community PLAINSECRET RO' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Not -Match 'PLAINSECRET'
    }
    It 'leaves <Line> readable' -ForEach @(
        @{ Line = '+ standby 10 ip 10.0.0.1' }
        @{ Line = '+ standby 10 priority 110' }
        @{ Line = '+ authentication port-control auto' }
        @{ Line = '+ switchport access vlan 20' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Be $Line
    }
}

Describe 'Read-RunStatus' {
    BeforeEach {
        $script:logRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $logRoot 'partial') -Force
    }
    It 'reports a missing file as not found, without a problem' {
        $state = Read-RunStatus -LogRoot $logRoot
        $state.Found | Should -BeFalse
        $state.Problem | Should -Be ''
        @($state.Failures).Count | Should -Be 0
    }
    It 'reports an unreadable file as a problem instead of throwing' {
        Set-Content -LiteralPath (Join-Path $logRoot 'status.json') -Value '{ this is not json' -NoNewline
        $state = Read-RunStatus -LogRoot $logRoot
        $state.Found | Should -BeFalse
        $state.Problem | Should -Match 'could not be read'
    }
    It 'reads a status file without a State as a finished run' {
        $old = @{ RunId = 'PSCat_A'; ExitCode = 1; Failures = @(@{ Device = 'SW1'; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'Timeout'; Message = 'm' }) }
        Set-Content -LiteralPath (Join-Path $logRoot 'status.json') -Value (ConvertTo-Json $old -Depth 5) -NoNewline
        $state = Read-RunStatus -LogRoot $logRoot
        $state.Found | Should -BeTrue
        $state.Interrupted | Should -BeFalse
        @($state.Failures).Count | Should -Be 1
        $state.Failures[0].RunId | Should -Be 'PSCat_A'
    }
    It 'resolves an interrupted run from the per-device records' {
        $running = @{
            RunId = 'PSCat_B'; State = 'Running'; FileStamp = '20260102-030405'; ExitCode = -1
            Planned = @(@{ Device = 'OK1'; Activity = 'Backup.Running' }, @{ Device = 'BAD1'; Activity = 'Backup.Running' }, @{ Device = 'NOTDONE'; Activity = 'Backup.Running' }, @{ Device = 'AUTH1'; Activity = 'Backup.Running' })
            Failures = @(
                @{ Device = 'AUTH1'; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'Authentication'; Message = 'earlier'; RunId = 'PSCat_A' },
                @{ Device = 'OTHER'; Activity = 'Report.Mac'; Status = 'Failed'; ErrorCategory = 'Timeout'; Message = 'earlier'; RunId = 'PSCat_A' },
                @{ Device = 'OK1'; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'Timeout'; Message = 'earlier'; RunId = 'PSCat_A' }
            )
        }
        Set-Content -LiteralPath (Join-Path $logRoot 'status.json') -Value (ConvertTo-Json $running -Depth 5) -NoNewline
        $okRecord = @{ Device = 'OK1'; Results = @(@{ Device = 'OK1'; Activity = 'Backup.Running'; Status = 'Unchanged'; ErrorCategory = ''; Message = '' }); Log = @(@{ ts = 't'; level = 'INFO'; event = 'e'; device = 'OK1'; message = 'x' }) }
        $badRecord = @{ Device = 'BAD1'; Results = @(@{ Device = 'BAD1'; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'DeviceError'; Message = 'rejected' }); Log = @() }
        Set-Content -LiteralPath (Join-Path $logRoot 'partial/20260102-030405-OK1.json') -Value (ConvertTo-Json $okRecord -Depth 5) -NoNewline
        Set-Content -LiteralPath (Join-Path $logRoot 'partial/20260102-030405-BAD1.json') -Value (ConvertTo-Json $badRecord -Depth 5) -NoNewline
        Set-Content -LiteralPath (Join-Path $logRoot 'partial/20250101-000000-STALE.json') -Value '{}' -NoNewline

        $state = Read-RunStatus -LogRoot $logRoot
        $state.Interrupted | Should -BeTrue
        $state.PlannedCount | Should -Be 4
        $state.FinishedCount | Should -Be 2
        @($state.PartialFiles).Count | Should -Be 2
        @($state.Log).Count | Should -Be 1
        $byDevice = @{}
        foreach ($failure in @($state.Failures)) { $byDevice[$failure.Device] = $failure }
        $byDevice.ContainsKey('OK1') | Should -BeFalse -Because 'it finished successfully, which also clears its earlier failure'
        $byDevice['BAD1'].ErrorCategory | Should -Be 'DeviceError'
        $byDevice['NOTDONE'].ErrorCategory | Should -Be 'Interrupted'
        $byDevice['AUTH1'].ErrorCategory | Should -Be 'Authentication' -Because 'an unfinished item keeps its earlier, non-retryable cause'
        $byDevice['OTHER'].ErrorCategory | Should -Be 'Timeout' -Because 'it was not part of the interrupted run'
        @($state.Failures).Count | Should -Be 4
    }
    It 'changes nothing on disk' {
        Set-Content -LiteralPath (Join-Path $logRoot 'status.json') -Value '{"RunId":"PSCat_C","State":"Running","FileStamp":"20260102-030405","Planned":[],"Failures":[]}' -NoNewline
        Set-Content -LiteralPath (Join-Path $logRoot 'partial/20260102-030405-X.json') -Value '{"Device":"X","Results":[],"Log":[]}' -NoNewline
        $null = Read-RunStatus -LogRoot $logRoot
        Test-Path -LiteralPath (Join-Path $logRoot 'partial/20260102-030405-X.json') | Should -BeTrue
    }
}

Describe 'Confirm-FolderOwner' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        $script:settings = @{ Paths = @{ BackupRoot = $root } }
    }
    It 'lets the first device claim a folder and keeps it on later runs' {
        Confirm-FolderOwner -Ctx (New-TestContext 'SW-A' 'InvA' '10.0.0.1') -Settings $settings
        $owner = Read-FolderOwner -Path (Join-Path $root 'SW-A/owner.json')
        $owner.Device | Should -Be 'InvA'
        $owner.Address | Should -Be '10.0.0.1'
        { Confirm-FolderOwner -Ctx (New-TestContext 'SW-A' 'InvA' '10.0.0.1') -Settings $settings } | Should -Not -Throw
        (Read-FolderOwner -Path (Join-Path $root 'SW-A/owner.json')).ClaimedUtc | Should -Be $owner.ClaimedUtc
    }
    It 'refuses another device that reports the same hostname from another address' {
        Confirm-FolderOwner -Ctx (New-TestContext 'Switch' 'InvA' '10.0.0.1') -Settings $settings
        $thrown = $null
        try { Confirm-FolderOwner -Ctx (New-TestContext 'Switch' 'InvB' '10.0.0.2') -Settings $settings } catch { $thrown = $_.Exception }
        $thrown | Should -Not -BeNullOrEmpty
        $thrown.Data['Kind'] | Should -Be 'FolderCollision'
        (Read-FolderOwner -Path (Join-Path $root 'Switch/owner.json')).Device | Should -Be 'InvA'
    }
    It 'refuses when only the port is the same but the address differs, and when the address is the same but the port differs' {
        Confirm-FolderOwner -Ctx (New-TestContext 'Switch' 'InvA' '10.0.0.1' 22) -Settings $settings
        { Confirm-FolderOwner -Ctx (New-TestContext 'Switch' 'InvB' '10.0.0.1' 2222) -Settings $settings } | Should -Throw
    }
    It 'lets the same switch keep its folder when its inventory name changes' {
        Confirm-FolderOwner -Ctx (New-TestContext 'SW-A' 'OldInvName' '10.0.0.1') -Settings $settings
        $ctx = New-TestContext 'SW-A' 'NewInvName' '10.0.0.1'
        { Confirm-FolderOwner -Ctx $ctx -Settings $settings } | Should -Not -Throw
        (Read-FolderOwner -Path (Join-Path $root 'SW-A/owner.json')).Device | Should -Be 'NewInvName'
        $ctx.PreviousFolder | Should -Be ''
    }
    It 'carries the last backup over when the switch hostname changes, and marks the old folder' {
        Confirm-FolderOwner -Ctx (New-TestContext 'OLD-NAME' 'InvA' '10.0.0.1') -Settings $settings
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'OLD-NAME/Current') -Force
        Set-Content -LiteralPath (Join-Path $root 'OLD-NAME/Current/running-config.txt') -Value "hostname OLD-NAME`nend`n" -NoNewline
        $ctx = New-TestContext 'NEW-NAME' 'InvA' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'OLD-NAME'
        Get-Content -LiteralPath (Join-Path $root 'NEW-NAME/Current/running-config.txt') -Raw | Should -Be "hostname OLD-NAME`nend`n"
        Test-Path -LiteralPath (Join-Path $root 'NEW-NAME/Current/startup-config.txt') | Should -BeFalse
        (Read-FolderOwner -Path (Join-Path $root 'OLD-NAME/owner.json')).RenamedTo | Should -Be 'NEW-NAME'
        Test-Path -LiteralPath (Join-Path $root 'OLD-NAME/Current/running-config.txt') | Should -BeTrue -Because 'nothing is moved or deleted'
        @($ctx.Log | Where-Object { $_.event -eq 'HostnameChanged' }).Count | Should -Be 1
    }
    It 'does not treat a folder of the same inventory name at another address as a rename' {
        Confirm-FolderOwner -Ctx (New-TestContext 'OLD-NAME' 'InvA' '10.0.0.9') -Settings $settings
        $ctx = New-TestContext 'NEW-NAME' 'InvA' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be ''
        (Read-FolderOwner -Path (Join-Path $root 'OLD-NAME/owner.json')).RenamedTo | Should -Be ''
    }
    It 'makes the old folder active again when the hostname changes back' {
        Confirm-FolderOwner -Ctx (New-TestContext 'NAME-1' 'InvA' '10.0.0.1') -Settings $settings
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'NAME-1/Current') -Force
        Set-Content -LiteralPath (Join-Path $root 'NAME-1/Current/running-config.txt') -Value "hostname NAME-1`nend`n" -NoNewline
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path $root 'NAME-1/Current/running-config.txt'), [datetime]::UtcNow.AddMinutes(-10))
        Confirm-FolderOwner -Ctx (New-TestContext 'NAME-2' 'InvA' '10.0.0.1') -Settings $settings
        Set-Content -LiteralPath (Join-Path $root 'NAME-2/Current/running-config.txt') -Value "hostname NAME-2`nvlan 20`nend`n" -NoNewline
        $ctx = New-TestContext 'NAME-1' 'InvA' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'NAME-2'
        (Read-FolderOwner -Path (Join-Path $root 'NAME-1/owner.json')).RenamedTo | Should -Be ''
        (Read-FolderOwner -Path (Join-Path $root 'NAME-2/owner.json')).RenamedTo | Should -Be 'NAME-1'
        Get-Content -LiteralPath (Join-Path $root 'NAME-1/Current/running-config.txt') -Raw | Should -Be "hostname NAME-2`nvlan 20`nend`n"
    }
    It 'fails closed when the owner file cannot be read' {
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'SW-A') -Force
        Set-Content -LiteralPath (Join-Path $root 'SW-A/owner.json') -Value 'not json at all' -NoNewline
        $thrown = $null
        try { Confirm-FolderOwner -Ctx (New-TestContext 'SW-A' 'InvA' '10.0.0.1') -Settings $settings } catch { $thrown = $_.Exception }
        $thrown.Data['Kind'] | Should -Be 'FolderCollision'
        Get-Content -LiteralPath (Join-Path $root 'SW-A/owner.json') -Raw | Should -Be 'not json at all'
    }
}

Describe 'the gate refuses a clear argument in a show command' {
    It 'refuses <Command> on every platform' -ForEach @(
        @{ Command = 'show platform hardware qfp active statistics drop clear' }
        @{ Command = 'show platform hardware qfp active statistics drop clea' }
        @{ Command = 'show platform hardware qfp active statistics drop cle' }
        @{ Command = 'show platform hardware qfp active statistics drop cl' }
        @{ Command = 'show platform hardware qfp active statistics drop c' }
        @{ Command = 'show platform hardware qfp active statistics drop CLEAR' }
        @{ Command = 'show policy-firewall stats clear | include x' }
        @{ Command = 'show clear' }
    ) {
        foreach ($vendor in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS') {
            $verdict = Test-ReadOnlyCommand -Command $Command -Rules (Get-PlatformGuardRule -Vendor $vendor)
            $verdict.Allowed | Should -BeFalse -Because $vendor
            $verdict.Rule | Should -BeExactly 'DeniedArgument'
        }
    }
    It 'still allows <Command>' -ForEach @(
        @{ Command = 'show clock' }
        @{ Command = 'show class-map' }
        @{ Command = 'show interfaces counters' }
        @{ Command = 'show ip route connected' }
        @{ Command = 'show running-config | include clear' }
        @{ Command = 'show logging | include c' }
        @{ Command = 'show crypto pki certificates' }
    ) {
        (Test-ReadOnlyCommand -Command $Command -Rules (Get-PlatformGuardRule -Vendor 'Cisco.IOSXE')).Allowed | Should -BeTrue
    }
    It 'passes the tool''s own self-test, which holds these commands too' {
        @(Invoke-PolicySelfTest).Count | Should -Be 0
        (Get-PolicySelfTestCorpus).MustBlock | Should -Contain 'show platform hardware qfp active statistics drop clear'
    }
    It 'fails closed, within seconds, when a pattern from the settings cannot finish on a command' {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $verdict = Test-ReadOnlyCommand -Command ('show ' + ('a' * 40) + ' |') -Rules (Get-PlatformGuardRule -Vendor 'Cisco.IOS') -ExtraBlockedPatterns @('^(\w+\s?)+$')
        $watch.Stop()
        $verdict.Allowed | Should -BeFalse
        $verdict.Rule | Should -BeExactly 'AdditionalPatternError'
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 15
    }
}

Describe 'the configuration-mode tripwire cannot be weakened from the settings' {
    BeforeAll {
        $script:KnownReportItems = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
        function New-TripDevice { param([string]$Vendor) return [pscustomobject]@{ Name = 'D1'; VendorProfile = $Vendor; EnableSecretName = ''; ProfileOverrides = $null } }
        function Get-TripRegex {
            param([string]$Vendor, $Pattern)
            $security = @{}
            if ($null -ne $Pattern) { $security['ConfigModePromptPattern'] = $Pattern }
            $resolved = Resolve-DeviceProfile -Device (New-TripDevice -Vendor $Vendor) -Settings @{ Profiles = @{}; Security = $security }
            return [regex]::new('(?:' + [string]$resolved.ConfigModePromptPattern + ')\s*\z')   # as New-DeviceContext builds it
        }
    }
    It 'still trips on every Cisco configuration prompt when the configured pattern is <Case>' -ForEach @(
        @{ Case = 'left out'; Pattern = $null }
        @{ Case = 'empty'; Pattern = '' }
        @{ Case = 'one that only matches the start of a prompt'; Pattern = '\(conf' }
        @{ Case = 'one that matches nothing'; Pattern = 'ZZZ-never' }
        @{ Case = 'the built-in one'; Pattern = '\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#' }
    ) {
        $regex = Get-TripRegex -Vendor 'Cisco.IOS' -Pattern $Pattern
        foreach ($prompt in 'sw(config)#', 'sw(config-if)#', 'sw(config-router)#', 'sw(cfg-crypto-trustpoint)#', 'sw(config)# ') { $regex.IsMatch($prompt) | Should -BeTrue -Because $prompt }
        foreach ($prompt in 'sw#', 'sw>', 'nexus-1#', 'show logging | include (config)# and more') { $regex.IsMatch($prompt) | Should -BeFalse -Because $prompt }
    }
    It 'adds a pattern from the settings to the built-in one' {
        $regex = Get-TripRegex -Vendor 'Cisco.IOS' -Pattern 'LAB-MODE>'
        $regex.IsMatch('sw LAB-MODE>') | Should -BeTrue
        $regex.IsMatch('sw(config)#') | Should -BeTrue
    }
    It 'keeps the PAN-OS rule (any prompt that ends in #) with and without a configured pattern' {
        foreach ($pattern in $null, '\(conf') {
            $regex = Get-TripRegex -Vendor 'PaloAlto.PANOS' -Pattern $pattern
            $regex.IsMatch('admin@fw1#') | Should -BeTrue
            $regex.IsMatch('admin@fw1(active)#') | Should -BeTrue
            $regex.IsMatch('admin@fw1>') | Should -BeFalse
        }
    }
    It 'builds the run-time pattern with a time limit' {
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        $text | Should -Match "TripwireRegex\s+= \[regex\]::new\('\(\?:' \+ \[string\]\`$Profile\.ConfigModePromptPattern \+ '\)\\s\*\\z', \[System\.Text\.RegularExpressions\.RegexOptions\]::None, \[timespan\]::FromSeconds\(2\)\)"
    }
}

Describe 'reading device output: the prompt the device waits at' {
    BeforeAll {
        function New-ReadCtx {
            param([string[]]$Chunks)
            $stream = [pscustomobject]@{ Queue = [System.Collections.Generic.Queue[string]]::new([string[]]$Chunks) }
            $stream | Add-Member -MemberType ScriptProperty -Name DataAvailable -Value { $this.Queue.Count -gt 0 }
            $stream | Add-Member -MemberType ScriptMethod -Name Read -Value { $this.Queue.Dequeue() }
            return [pscustomobject]@{
                Watch = [System.Diagnostics.Stopwatch]::StartNew(); DeviceTimeoutSeconds = 30; Stream = $stream; Session = [pscustomobject]@{ Connected = $true }
                TripwireRegex = [regex]::new('(?:\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#)\s*\z'); Log = [System.Collections.Generic.List[object]]::new(); Device = [pscustomobject]@{ Name = 'D1' }
            }
        }
        $script:EndPattern = [regex]::new('(?m)^SW1(?:\([^\)\r\n]*\))?[>#]\s*\z')
    }
    It 'stops at a configuration prompt that is followed by <Case>' -ForEach @(
        @{ Case = 'nothing'; Tail = 'SW1(config)#' }
        @{ Case = 'a space'; Tail = 'SW1(config)# ' }
        @{ Case = 'a line break'; Tail = "SW1(config)#`r`n" }
        @{ Case = 'two empty lines'; Tail = "SW1(config)#`r`n`r`n   `r`n" }
    ) {
        $ctx = New-ReadCtx -Chunks @("show version`r`nsome output`r`n", $Tail)
        $caught = $null
        try { $null = Read-ShellUntil -Ctx $ctx -EndPattern $script:EndPattern -TimeoutSeconds 5 -SentCommand 'show version' } catch { $caught = $_.Exception }
        $caught | Should -Not -BeNullOrEmpty
        $caught.Data['Kind'] | Should -BeExactly 'ConfigModeTripwire'
    }
    It 'returns the output when the device is back at its normal prompt, also with an empty line after it' {
        foreach ($tail in 'SW1#', "SW1#`r`n", "SW1> `r`n`r`n") {
            $ctx = New-ReadCtx -Chunks @("show version`r`nsome output`r`n", $tail)
            $text = Read-ShellUntil -Ctx $ctx -EndPattern $script:EndPattern -TimeoutSeconds 5 -SentCommand 'show version'
            $text | Should -Match 'some output'
        }
    }
    It 'does not stop at ordinary output when a chunk ends after <Case>' -ForEach @(
        @{ Case = 'a banner line that only ends in a configuration prompt'; Line = 'Example: sw(config)#' }
        @{ Case = 'a line with spaces that ends in (config-if)#'; Line = ' see SW1(config-if)#' }
        @{ Case = 'a line that holds a pager word'; Line = '---- more ----' }
        @{ Case = 'a description that ends in #'; Line = ' description uplink to core #' }
    ) {
        $ctx = New-ReadCtx -Chunks @("show running-config`r`n$Line`r`n", "`r`n", "hostname SW1`r`n", 'SW1#')
        $text = Read-ShellUntil -Ctx $ctx -EndPattern $script:EndPattern -TimeoutSeconds 5 -SentCommand 'show running-config'
        $text | Should -Match 'hostname SW1'
    }
    It 'stops at a PAN-OS configuration prompt that is followed by an empty line' {
        $ctx = New-ReadCtx -Chunks @("show system info`r`nhostname: fw1`r`n", "admin@fw1#`r`n")
        $ctx.TripwireRegex = [regex]::new('(?:(?:\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#)|(?:^|\n)[\w.\-\\@]+@[\w.\-]+(?:\([^\)\r\n]*\))?#)\s*\z')
        $caught = $null
        try { $null = Read-ShellUntil -Ctx $ctx -EndPattern ([regex]::new('(?m)^(?:[\w.\-\\@]+@)?fw1(?:\([^\)\r\n]*\))?[>#]\s*\z')) -TimeoutSeconds 5 -SentCommand 'show system info' } catch { $caught = $_.Exception }
        $caught.Data['Kind'] | Should -BeExactly 'ConfigModeTripwire'
    }
}

Describe 'the enable secret is one line of plain text, or it is not sent' {
    BeforeAll {
        function New-EnableCtx {
            $stream = [pscustomobject]@{ Lines = [System.Collections.Generic.List[string]]::new(); Flushed = 0 }
            $stream | Add-Member -MemberType ScriptMethod -Name WriteLine -Value { param($Text) $this.Lines.Add([string]$Text) }
            $stream | Add-Member -MemberType ScriptMethod -Name Flush -Value { $this.Flushed++ }
            return [pscustomobject]@{ EnableArmed = $true; Stream = $stream; Log = [System.Collections.Generic.List[object]]::new(); Device = [pscustomobject]@{ Name = 'D1' } }
        }
        function New-TestSecret {
            # made-up text for the tests; no real secret is involved
            param([string]$Text)
            $secure = [System.Security.SecureString]::new()
            foreach ($ch in $Text.ToCharArray()) { $secure.AppendChar($ch) }
            return $secure
        }
    }
    It 'sends a plain one-line value once' {
        $ctx = New-EnableCtx
        Send-EnableSecret -Ctx $ctx -Secret (New-TestSecret -Text 'Made-Up_Enable-1!')
        $ctx.Stream.Lines.Count | Should -Be 1
        $ctx.Stream.Lines[0] | Should -BeExactly 'Made-Up_Enable-1!'
        $ctx.EnableArmed | Should -BeFalse
        (@($ctx.Log) | ConvertTo-Json -Depth 5 -Compress) | Should -Not -Match 'Made-Up_Enable'
    }
    It 'sends nothing when the stored value holds <Case>, and does not repeat the value in the message' -ForEach @(
        @{ Case = 'a line feed'; Text = "MadeUpZQ9`nreload" }
        @{ Case = 'a carriage return'; Text = "MadeUpZQ9`rreload" }
        @{ Case = 'a tab'; Text = "MadeUpZQ9`treload" }
        @{ Case = 'an escape character'; Text = "MadeUpZQ9$([char]27)[2J" }
        @{ Case = 'a non-ASCII character'; Text = "MadeUpZQ9$([char]0x2028)reload" }
    ) {
        $ctx = New-EnableCtx
        $caught = $null
        try { Send-EnableSecret -Ctx $ctx -Secret (New-TestSecret -Text $Text) } catch { $caught = $_.Exception }
        $caught | Should -Not -BeNullOrEmpty
        $caught.Message | Should -Match 'was not sent'
        $caught.Message | Should -Not -Match 'ZQ9|reload'
        $ctx.Stream.Lines.Count | Should -Be 0
    }
    It 'refuses to send when no password prompt is pending' {
        $ctx = New-EnableCtx
        $ctx.EnableArmed = $false
        { Send-EnableSecret -Ctx $ctx -Secret (New-TestSecret -Text 'Made-Up_Enable-1!') } | Should -Throw -ExpectedMessage '*no enable Password: prompt is pending*'
        $ctx.Stream.Lines.Count | Should -Be 0
    }
}

Describe 'configuration rules: names and command lists' {
    BeforeAll {
        $script:KnownVendors = @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        $script:KnownReportItems = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
        $script:KnownActivityTypes = @('Device.Backup.RunningConfig', 'Device.CLI.ReadOnlyCommands', 'Device.Report')
        function Write-TestJson { param([string]$Name, [string]$Json) $path = Join-Path $TestDrive $Name; [System.IO.File]::WriteAllText($path, $Json); return $path }
        function New-InventoryJson { param([string]$DeviceName) return ('{"Groups":[{"Name":"G","Devices":["' + $DeviceName + '"]}],"Devices":[{"Name":"' + $DeviceName + '","Address":"192.0.2.1","VendorProfile":"Cisco.IOS","Port":22,"CredentialSecretName":"C","EnableSecretName":"","Enabled":true,"ProfileOverrides":{}}]}') }
    }
    It 'refuses a device named like the folder of the HTML reports, in any letter case' {
        foreach ($name in 'Reports', 'reports', 'REPORTS') {
            { Get-Inventory -Path (Write-TestJson -Name 'inv.json' -Json (New-InventoryJson -DeviceName $name)) } | Should -Throw -ExpectedMessage '*taken by the folder for the HTML reports*'
        }
        @((Get-Inventory -Path (Write-TestJson -Name 'inv.json' -Json (New-InventoryJson -DeviceName 'Reports-SW1'))).Devices).Count | Should -Be 1
    }
    It 'refuses a job whose command list for one platform is empty' {
        $json = '{"Activities":[{"Name":"A1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"Commands":["show version"],"CommandsByVendor":{"Cisco.NXOS":[]}}]}'
        { Get-Activities -Path (Write-TestJson -Name 'act.json' -Json $json) } | Should -Throw -ExpectedMessage "*CommandsByVendor 'Cisco.NXOS' lists no command*"
        $ok = '{"Activities":[{"Name":"A1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"Commands":["show version"],"CommandsByVendor":{"Cisco.NXOS":["show version"]}}]}'
        @(Get-Activities -Path (Write-TestJson -Name 'act.json' -Json $ok)).Count | Should -Be 1
    }
    It 'refuses a report item whose command list was emptied by an override' {
        $device = [pscustomobject]@{ Name = 'D1'; VendorProfile = 'Cisco.IOS'; EnableSecretName = ''; ProfileOverrides = @{ ReportCommands = @{ Mac = @() } } }
        { Resolve-DeviceProfile -Device $device -Settings @{ Profiles = @{}; Security = @{} } } | Should -Throw -ExpectedMessage "*ReportCommands 'Mac' lists no command*"
    }
    It 'has a hint for a job without a command for the platform, and marks that job as failed' {
        Get-ErrorHint -Category 'NoCommand' -Device ([pscustomobject]@{ VendorProfile = 'Cisco.NXOS' }) | Should -Match 'lists no command for the platform'
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        $text | Should -Match "if \(\`$total -eq 0\) \{ \`$status = 'Failed'; \`$category = 'NoCommand'"
    }
}

Describe 'report summary, archive copies and the order at start' {
    BeforeAll { $script:ToolText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1')) }
    It 'counts a neighbour once when it is seen by CDP and by LLDP' {
        $output = @{ Neighbors = @(
                [pscustomobject]@{ Command = 'show cdp neighbors detail'; Output = "Device ID: A`nx`nDevice ID: B" }
                [pscustomobject]@{ Command = 'show lldp neighbors detail'; Output = "Chassis id: 1`nChassis id: 2`nChassis id: 3" }
            ) }
        (Get-ReportSummary -Output $output)['Neighbors'] | Should -Be 3
        (Get-ReportSummary -Output @{ Neighbors = @([pscustomobject]@{ Command = 'show cdp neighbors detail'; Output = "Device ID: A`nDevice ID: B" }) })['Neighbors'] | Should -Be 2
    }
    It 'writes every archive copy and every diff file whole or not at all' {
        [regex]::Matches($script:ToolText, 'Write-TextFile -Path \$archivePath -Content \$ConfigText -Atomic').Count | Should -Be 2
        [regex]::Matches($script:ToolText, 'Write-TextFile -Path \$diffPath -Content \$comparison\.Text -Atomic').Count | Should -Be 1
        $script:ToolText | Should -Not -Match 'Write-TextFile -Path \$(?:archivePath|diffPath) -Content \S+\r?\n'
    }
    It 'keeps a first backup and a changed one working with the atomic writes' {
        $root = Join-Path $TestDrive 'Backups'
        $first = Save-ConfigBackup -BackupRoot $root -DeviceName 'SW1' -Kind 'running' -ConfigText "hostname SW1`nend`n" -FileStamp '20260101-000000'
        $first.Status | Should -Be 'FirstBackup'
        $second = Save-ConfigBackup -BackupRoot $root -DeviceName 'SW1' -Kind 'running' -ConfigText "hostname SW1`ninterface Vlan1`nend`n" -FileStamp '20260102-000000'
        $second.Status | Should -Be 'Changed'
        @(Get-ChildItem -LiteralPath (Join-Path $root 'SW1/Archive') -File | ForEach-Object Name | Sort-Object) -join ',' | Should -Be 'running-config_20260101-000000.txt,running-config_20260102-000000.diff,running-config_20260102-000000.txt'
        @(Get-ChildItem -LiteralPath (Join-Path $root 'SW1') -Recurse -File | Where-Object { $_.Name -like '*.tmp-*' }).Count | Should -Be 0
    }
    It 'compares the scripts with the sums before it loads the shared module' {
        # a run
        $check = $script:ToolText.IndexOf('$integrityProblems = @(Test-ToolIntegrity -Directory $PSScriptRoot)', [System.StringComparison]::Ordinal)
        $load = $script:ToolText.IndexOf('Import-Module -Name $commonModule -Force', [System.StringComparison]::Ordinal)
        $check | Should -BeGreaterThan 0
        $load | Should -BeGreaterThan $check
        # the offline platform listing (-ListPlatforms, -PlatformFile), which has a flow of its own
        $listCheck = $script:ToolText.IndexOf('$platformIntegrity = @(Test-ToolIntegrity -Directory $PSScriptRoot)', [System.StringComparison]::Ordinal)
        $listLoad = $script:ToolText.IndexOf('Import-Module -Name $platformModule -Force', [System.StringComparison]::Ordinal)
        $listCheck | Should -BeGreaterThan 0
        $listLoad | Should -BeGreaterThan $listCheck
        # and nowhere else is the module loaded
        [regex]::Matches($script:ToolText, 'Import-Module -Name \$(?:commonModule|platformModule)').Count | Should -Be 2
        [regex]::Matches($script:ToolText, 'PSCatTools\.Common\.psm1''\)').Count | Should -Be 2
        [regex]::Matches($script:ToolText, 'Import-Module -Name \$commonModule').Count | Should -Be 1
    }
    It 'also removes old archive copies for a folder whose job failed on one of its two configurations' {
        $script:ToolText | Should -Match '(?s)\$backupDevices = @\(\$allResults \| Where-Object \{.*?\(\(\$_\.Status -in \$storedStatuses\) -or \(@\(@\(\$_\.Items\) \| Where-Object \{ \(\$null -ne \$_\) -and \(\[string\]\$_\.Status -in \$storedStatuses\) \}\)\.Count -gt 0\)\)'
    }
}

Describe 'second look: messages and masking that depend on small details' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $script:KnownVendors = @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        $script:ToolText2 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
    }
    It 'says that the list has no enabled device when no filter was given, and names the filters when one was' {
        $inventory = [pscustomobject]@{ Devices = @([pscustomobject]@{ Name = 'SW1'; Enabled = $false; Groups = @('G') }); Groups = @() }
        $activity = @([pscustomobject]@{ Name = 'A1' })
        { Resolve-RunPlan -Inventory $inventory -Activity $activity -Settings @{} -ActivityName @('*') -DeviceFilter $null -GroupFilter $null -OnlyPair $null } | Should -Throw -ExpectedMessage 'inventory.json has no enabled device*'
        { Resolve-RunPlan -Inventory $inventory -Activity $activity -Settings @{} -ActivityName @('*') } | Should -Throw -ExpectedMessage 'inventory.json has no enabled device*'
        { Resolve-RunPlan -Inventory $inventory -Activity $activity -Settings @{} -ActivityName @('*') -DeviceFilter @('SW1') } | Should -Throw -ExpectedMessage 'No enabled inventory device matches the supplied*'
        { Resolve-RunPlan -Inventory $inventory -Activity $activity -Settings @{} -ActivityName @('*') -GroupFilter @('G') } | Should -Throw -ExpectedMessage 'No enabled inventory device matches the supplied*'
        # an empty text is a filter that was given (it matches nothing), not a missing one
        { Resolve-RunPlan -Inventory $inventory -Activity $activity -Settings @{} -ActivityName @('*') -DeviceFilter @('') } | Should -Throw -ExpectedMessage 'No enabled inventory device matches the supplied*'
    }
    It 'masks a removed or added line that itself starts with two hyphens or two plus signs, and leaves the real header lines alone' {
        $diff = "--- a/running-config (previous)`n+++ b/running-config (20260101-000000 UTC)`n@@ -1,2 +1,2 @@`n--- backup: ftp://admin:ZQ9pass@192.0.2.1/cfg`n+++ note: scp://ops:ZQ9pass@192.0.2.2/x"
        $out = @((Hide-DiffSecret -DiffText $diff) -split "`n")
        $out[0] | Should -BeExactly '--- a/running-config (previous)'
        $out[1] | Should -BeExactly '+++ b/running-config (20260101-000000 UTC)'
        ($out -join "`n") | Should -Not -Match 'ZQ9'
        $out[3] | Should -Match '^--- backup: ftp://admin:'
    }
    It 'masks a line that only starts like a header line' {
        $diff = "--- a/running-config (previous)`n+++ b/running-config (20260101-000000 UTC)`n--- a/ scp://ops:ZQ9pass@192.0.2.1/x`n+++ b/ ftp://ops:ZQ9pass@192.0.2.2/y`n--- a/running-config (previous) ftp://ops:ZQ9pass@192.0.2.3/z"
        $out = @((Hide-DiffSecret -DiffText $diff) -split "`n")
        $out.Count | Should -Be 5
        $out[0] | Should -BeExactly '--- a/running-config (previous)'
        $out[1] | Should -BeExactly '+++ b/running-config (20260101-000000 UTC)'
        ($out -join "`n") | Should -Not -Match 'ZQ9'
    }
    It 'does not let a slow ignore pattern pass as a problem of the backup folder' {
        $root = Join-Path $TestDrive 'B2'
        $null = Save-ConfigBackup -BackupRoot $root -DeviceName 'SW1' -Kind 'running' -ConfigText "hostname SW1`nend`n" -FileStamp '20260101-000000'
        $slow = $null
        try { $null = Save-ConfigBackup -BackupRoot $root -DeviceName 'SW1' -Kind 'running' -ConfigText ("hostname SW1`n" + ('a' * 40) + "!`nend`n") -FileStamp '20260102-000000' -IgnorePattern @('^(a+)+$') } catch { $slow = $_.Exception }
        $slow | Should -Not -BeNullOrEmpty
        $inner = $slow; while (($null -ne $inner) -and ($inner -isnot [System.Text.RegularExpressions.RegexMatchTimeoutException])) { $inner = $inner.InnerException }
        $inner | Should -Not -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath (Join-Path $root 'SW1/Archive') -File).Count | Should -Be 1
        $script:ToolText2 | Should -Match "(?s)while \(\(\`$null -ne \`$timedOut\) -and \(\`$timedOut -isnot \[System\.Text\.RegularExpressions\.RegexMatchTimeoutException\]\)\) \{ \`$timedOut = \`$timedOut\.InnerException \}.*?\`$patternFailure = \`$true"
        $script:ToolText2 | Should -Match "elseif \(\`$patternFailure\) \{ 'Pattern' \}"
        Get-ErrorHint -Category 'Pattern' -Device ([pscustomobject]@{ VendorProfile = 'Cisco.IOS' }) | Should -Match 'DiffIgnorePatterns'
    }
}
