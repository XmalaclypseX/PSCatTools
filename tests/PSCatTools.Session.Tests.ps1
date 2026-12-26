# PSCatTools session tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# The tool's own session code (login, paging, commands, backup, reports) runs here against simulated devices that live inside
# the test: no SSH, no network, no vault. The devices answer with the text in tests/data/sim/answers.json, which
# tests/fake-switch/export_answers.py made from the simulator (fakeios.py). Every secret-looking value is made up.
# Only function definitions are loaded from the script, through the AST: the script's own code does not run.

BeforeAll {
    . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
}

Describe 'what is taken off the top of an answer (Skip-CommandEcho)' {
    BeforeAll {
        $script:Sw = [regex]::new('(?m)^SW1(?:\([^\)\r\n]*\))?[>#]\s*\z')
        $script:Fw = [regex]::new('(?m)^(?:[\w.\-\\@]+@)?fw1(?:\([^\)\r\n]*\))?[>#]\s*\z')
    }
    It 'removes the echo of the command and keeps the answer' {
        $r = Skip-CommandEcho -Line @('show version', 'Cisco IOS Software', 'SW1#') -Command 'show version' -PromptRegex $Sw
        $r.Lines | Should -Be @('Cisco IOS Software', 'SW1#')
        $r.Removed | Should -Be 1
    }
    It 'removes an echo that stands on the second or third line, with what is in front of it, as 1.0.0 did' {
        (Skip-CommandEcho -Line @('', 'SW1#show version', 'answer') -Command 'show version' -PromptRegex $Sw).Lines | Should -Be @('answer')
        (Skip-CommandEcho -Line @('x', 'y', 'show version', 'answer') -Command 'show version' -PromptRegex $Sw).Lines | Should -Be @('answer')
    }
    It 'removes every further line that is empty, holds only the prompt or holds the command again behind the prompt' {
        $lines = @('show lldp neighbors all', 'admin@fw1> show lldp neighbors all', 'admin@fw1> ', '', 'admin@fw1> show lldp neighbors all', '   ', 'Neighbors (0):', 'admin@fw1> ')
        $r = Skip-CommandEcho -Line $lines -Command 'show lldp neighbors all' -PromptRegex $Fw
        $r.Lines | Should -Be @('Neighbors (0):', 'admin@fw1> ')
        $r.Removed | Should -Be 6
    }
    It 'stops at the first line of real output, also when the command stands again further down' {
        $lines = @('show clock', 'Mon Jan 01', 'admin@fw1> show clock', 'again')
        (Skip-CommandEcho -Line $lines -Command 'show clock' -PromptRegex $Fw).Lines | Should -Be @('Mon Jan 01', 'admin@fw1> show clock', 'again')
    }
    It 'keeps a line of real output that only ends with the command (NX-OS: !Command: show running-config)' {
        $lines = @('show running-config', '', '!Command: show running-config', '!Time: Wed Dec 23', 'version 9.3(8)')
        (Skip-CommandEcho -Line $lines -Command 'show running-config' -PromptRegex $Sw).Lines | Should -Be @('!Command: show running-config', '!Time: Wed Dec 23', 'version 9.3(8)')
    }
    It 'takes away ten lines at most' {
        $lines = @('show x') + @(1..14 | ForEach-Object { 'SW1#show x' }) + @('answer')
        $r = Skip-CommandEcho -Line $lines -Command 'show x' -PromptRegex $Sw
        $r.Removed | Should -Be 10
        $r.Lines.Count | Should -Be 6
        $r.Lines[5] | Should -Be 'answer'
    }
    It 'leaves the lines alone when there is no echo and the first line is real output' {
        (Skip-CommandEcho -Line @('answer', 'show x', 'more') -Command 'show y' -PromptRegex $Sw).Lines | Should -Be @('answer', 'show x', 'more')
    }
    It 'does not treat a line as an echo when something other than the prompt stands in front of the command' {
        (Skip-CommandEcho -Line @('show x', 'note: show x', 'answer') -Command 'show x' -PromptRegex $Sw).Lines | Should -Be @('note: show x', 'answer')
    }
    It 'returns nothing for an answer that holds nothing but the echo and the prompt' {
        $r = Skip-CommandEcho -Line @('terminal length 0', 'SW1#') -Command 'terminal length 0' -PromptRegex $Sw
        @($r.Lines).Count | Should -Be 0
    }
    It 'copes with an empty answer' {
        @((Skip-CommandEcho -Line @() -Command 'show x' -PromptRegex $Sw).Lines).Count | Should -Be 0
    }
}

Describe 'a command line that is redrawn while the command arrives (PAN-OS)' {
    It 'saves the answers without the leftover lines' {
        $run = Invoke-TestRun -Platform 'panos' -Faults @{ echo_redraw = 3 } -ActivityName 'Report.Neighbors', 'CLI.Health'
        @($run.Results | Where-Object { $_.Status -ne 'Succeeded' }).Count | Should -Be 0
        foreach ($file in @($run.Results | ForEach-Object { $_.Files })) {
            $text = [System.IO.File]::ReadAllText([string]$file)
            $text | Should -Not -Match 'backupuser@TEST-PANOS-1>'
            @($text -split "`n" | Where-Object { $_ -match '^show ' }).Count | Should -Be 0
        }
        [System.IO.File]::ReadAllText([string]@($run.Results | Where-Object { $_.Activity -eq 'Report.Neighbors' })[0].Files[0]) | Should -Match 'Neighbors \(0\):'
    }
    It 'still sees that the device rejected a command when six leftover lines stand in front of the rejection' {
        $run = Invoke-TestRun -Platform 'panos' -Faults @{ echo_redraw = 6; reject = @{ 'show lldp neighbors all' = 'Invalid syntax.' } } -ActivityName 'Report.Neighbors'
        $run.Results[0].Status | Should -Be 'Failed'
        $run.Results[0].ErrorCategory | Should -Be 'DeviceError'
        $run.Results[0].Message | Should -Match 'Invalid syntax'
    }
    It 'backs up the configuration unchanged by the leftover lines' {
        $plain = Invoke-TestRun -Platform 'panos' -ActivityName 'Backup.Running'
        $redrawn = Invoke-TestRun -Platform 'panos' -Faults @{ echo_redraw = 4 } -ActivityName 'Backup.Running'
        $redrawn.Results[0].Status | Should -Be 'FirstBackup'
        (Get-TestFileHash -Run $redrawn -RelativePath 'Backups/TEST-PANOS-1/Current/running-config.txt') | Should -Be (Get-TestFileHash -Run $plain -RelativePath 'Backups/TEST-PANOS-1/Current/running-config.txt')
    }
}

Describe 'an IOS or IOS-XE configuration without a hostname line is not stored' {
    It 'refuses a first backup of a few lines that finishes with end (<Platform>)' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }) {
        $run = Invoke-TestRun -Platform $Platform -Faults @{ near_empty = $true } -ActivityName 'Backup.Running'
        $run.Results[0].Status | Should -Be 'Failed'
        $run.Results[0].ErrorCategory | Should -Be 'Incomplete'
        $run.Results[0].Message | Should -Match 'has no hostname line'
        $run.Results[0].Message | Should -Match 'privilege level 15'
        $run.Results[0].Hint | Should -Match 'no hostname line'
        @(Get-ChildItem -LiteralPath (Join-Path $run.Root 'Backups') -Recurse -File -Filter '*-config*' -ErrorAction SilentlyContinue).Count | Should -Be 0
    }
    It 'leaves a stored copy alone when a later capture has no hostname line' {
        $first = Invoke-TestRun -Platform 'ios' -ActivityName 'Backup.Running'
        $before = Get-TestFileHash -Run $first -RelativePath 'Backups/TEST-IOS-1/Current/running-config.txt'
        $second = Invoke-TestRun -Platform 'ios' -Faults @{ near_empty = $true } -ActivityName 'Backup.Running' -Root $first.Root
        $second.Results[0].Status | Should -Be 'Failed'
        $second.Results[0].ErrorCategory | Should -Be 'Incomplete'
        # the reason is the missing hostname line, not the older rule about a copy that shrank to less than half
        $second.Results[0].Message | Should -Match 'has no hostname line'
        $second.Results[0].Message | Should -Not -Match 'less than half the size'
        (Get-TestFileHash -Run $first -RelativePath 'Backups/TEST-IOS-1/Current/running-config.txt') | Should -Be $before
    }
    It 'still stores a whole configuration, and still reports a missing end line as before' {
        (Invoke-TestRun -Platform 'ios' -ActivityName 'Backup.Running').Results[0].Status | Should -Be 'FirstBackup'
        $cut = Invoke-TestRun -Platform 'ios' -Faults @{ truncate = @{ 'show running-config' = 20 } } -ActivityName 'Backup.Running'
        $cut.Results[0].Message | Should -Match "does not finish with the 'end' line"
    }
    It 'does not ask NX-OS or PAN-OS for a hostname line' {
        (Invoke-TestRun -Platform 'nxos' -ActivityName 'Backup.Running').Results[0].Status | Should -Be 'FirstBackup'
        (Invoke-TestRun -Platform 'panos' -ActivityName 'Backup.Running').Results[0].Status | Should -Be 'FirstBackup'
    }
}

Describe 'the time of every command is logged, and a slow one gets a warning' {
    It 'logs one CommandTime line for each command that was sent and answered' {
        $run = Invoke-TestRun -Platform 'ios' -ActivityName 'CLI.Health'
        $times = @($run.Log | Where-Object { $_.event -eq 'CommandTime' })
        # paging off, and the three commands of the job; 'exit' gets no answer and is not timed
        $times.Count | Should -Be 4
        @($times | ForEach-Object { [string]$_.data['command'] }) | Should -Be @('terminal length 0', 'show clock', 'show version', 'show inventory')
        @($run.Log | Where-Object { $_.event -eq 'SlowCommand' }).Count | Should -Be 0
    }
    It 'warns about a command that takes longer than Throttle.SlowCommandSeconds, and the job still succeeds' {
        $run = Invoke-TestRun -Platform 'ios' -Faults @{ slow_command = @{ 'show clock' = 1300 } } -ActivityName 'CLI.Health' -SlowCommandSeconds 1
        $run.Results[0].Status | Should -Be 'Succeeded'
        $slow = @($run.Log | Where-Object { $_.event -eq 'SlowCommand' })
        $slow.Count | Should -Be 1
        $slow[0].level | Should -Be 'WARN'
        $slow[0].data['command'] | Should -Be 'show clock'
        $slow[0].message | Should -Match 'longer than Throttle\.SlowCommandSeconds \(1 s\)'
    }
    It 'logs the time of a command that reaches its time limit, and warns about it as well' {
        $run = Invoke-TestRun -Platform 'ios' -Faults @{ stall = 'show version' } -ActivityName 'CLI.Health' -SlowCommandSeconds 1 -CommandTimeoutSeconds 2
        $run.Results[0].Status | Should -Be 'Failed'
        $run.Results[0].ErrorCategory | Should -Be 'Timeout'
        $times = @($run.Log | Where-Object { $_.event -eq 'CommandTime' })
        @($times | ForEach-Object { [string]$_.data['command'] }) | Should -Be @('terminal length 0', 'show clock', 'show version')
        $times[2].data['finished'] | Should -BeFalse
        $times[2].message | Should -Match 'did not finish'
        $times[1].data['finished'] | Should -BeTrue
        $slow = @($run.Log | Where-Object { $_.event -eq 'SlowCommand' })
        $slow.Count | Should -Be 1
        $slow[0].data['command'] | Should -Be 'show version'
        $slow[0].message | Should -Match 'was stopped after'
        # the session is not typed into after a time limit: no further command and no exit
        $run.Sent | Should -Be @('terminal length 0', 'show clock', 'show version')
    }
    It 'does not warn when the setting is 0' {
        $run = Invoke-TestRun -Platform 'ios' -Faults @{ slow_command = @{ 'show clock' = 1300 } } -ActivityName 'CLI.Health' -SlowCommandSeconds 0
        @($run.Log | Where-Object { $_.event -eq 'SlowCommand' }).Count | Should -Be 0
    }
    It 'has the setting in the defaults and in the sample file, and checks its range' {
        (Get-DefaultSettings).Throttle.SlowCommandSeconds | Should -Be 20
        (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../src/settings.json') -Raw | ConvertFrom-Json).Throttle.SlowCommandSeconds | Should -Be 20
        (Get-TestSettingsLoad -Throttle @{ SlowCommandSeconds = 0 }).Settings.Throttle.SlowCommandSeconds | Should -Be 0
        (Get-TestSettingsLoad -Throttle @{}).Settings.Throttle.SlowCommandSeconds | Should -Be 20
        { Get-TestSettingsLoad -Throttle @{ SlowCommandSeconds = 3601 } } | Should -Throw -ExpectedMessage '*Throttle.SlowCommandSeconds must be an integer between 0 and 3600*'
        { Get-TestSettingsLoad -Throttle @{ SlowCommandSeconds = 'soon' } } | Should -Throw -ExpectedMessage '*Throttle.SlowCommandSeconds*'
    }
}

Describe 'the sample jobs after 1.0.1' {
    It 'asks a firewall for its system information once in Report.Version and says that Inventory is not defined' {
        $run = Invoke-TestRun -Platform 'panos' -ActivityName 'Report.Version'
        $run.Results[0].Status | Should -Be 'Succeeded'
        $run.Results[0].Message | Should -Be '1 report item(s) collected. Not defined for this profile: Inventory.'
        @($run.Sent | Where-Object { $_ -eq 'show system info' }).Count | Should -Be 1
    }
    It 'fails a report job of your own that asks a firewall for Inventory alone, instead of reporting success with nothing collected' {
        $job = [pscustomobject]@{ Name = 'Report.OnlyInventory'; Type = 'Device.Report'; Description = ''; TargetGroups = @(); TargetDevices = @('*'); IncludeStartupConfig = $false; Commands = @(); CommandsByVendor = @{}; Items = @('Inventory'); CommandTimeoutSeconds = 0 }
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $settings = Get-TestSettings -Root $root
        $device = New-TestDeviceEntry -Platform 'panos'
        $password = [System.Security.SecureString]::new()
        $password.AppendChar('x')      # a dummy credential for the tests; no real password is involved
        $stream = New-TestStream -Spec $script:TestAnswers['Platforms']['panos']
        $script:TestNextStream = $stream
        $work = Invoke-DeviceWork -Device $device -Profile (Get-TestProfile -Device $device -Settings $settings) -Activity @($job) -Credential ([pscredential]::new('backupuser', $password)) -EnableSecret $null -Settings $settings -FileStamp '20261226-000000' -TrustNewHostKeys $false
        $work.Results[0].Status | Should -Be 'Failed'
        $work.Results[0].ErrorCategory | Should -Be 'NoCommand'
        $work.Results[0].Message | Should -Match 'None of the report items of this job is defined for this platform \(Inventory\)'
        $stream.Sent | Should -Be @('set cli pager off', 'exit')
    }
    It 'still collects version and inventory from a switch' {
        $run = Invoke-TestRun -Platform 'iosxe' -ActivityName 'Report.Version'
        $run.Results[0].Message | Should -Be '2 report item(s) collected.'
        $run.Sent | Should -Contain 'show inventory'
    }
    It 'no longer sends show users in any sample job' {
        $text = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../src/activities.json') -Raw
        $text | Should -Not -Match 'show users'
        foreach ($platform in 'ios', 'iosxe', 'nxos', 'panos') {
            (Invoke-TestRun -Platform $platform -ActivityName 'CLI.DeviceAuthDiscovery').Sent | Should -Not -Contain 'show users'
        }
    }
}
