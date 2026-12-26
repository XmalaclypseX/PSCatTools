# PSCatTools recorded-behaviour tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# These tests hold the behaviour of the four platforms the tool ships with (Cisco.IOS, Cisco.IOSXE, Cisco.NXOS, PaloAlto.PANOS)
# as it was recorded with release 1.0.1, in tests/data/golden/*.json:
#   - the resolved profile of a device of each platform, for four settings,
#   - the answer of the read-only guard to a fixed list of commands, and the pre-flight rows of the sample jobs,
#   - what a session against a simulated device stores, types and logs: every sample job, a second backup, eight faults, and the enable step.
# A change that moves platform knowledge from code into files must leave every one of them as it is. When a change of
# behaviour is intended, record again with the environment variable PSCATTOOLS_RECORD set to 1, read the difference in
# tests/data/golden with git, and say in the changelog what changed and why.

BeforeAll {
    . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')

    $script:RecordedProfileKeys = @('Vendor', 'DisablePagingCommand', 'EnableCommand', 'RunningConfigCommand', 'StartupConfigCommand', 'ExitCommand', 'ReportCommands',
        'DiffIgnorePatterns', 'CommandErrorPatterns', 'AllowEnable', 'EnableEffective', 'ExtraBlockedPatterns', 'ConfigModePromptPattern')

    function ConvertTo-RecordedProfile {
        # The values a resolved profile had in 1.0.1, in a fixed order. Values a later version adds are left to their own tests.
        param([Parameter(Mandatory = $true)]$Profile)
        $record = [ordered]@{}
        foreach ($key in $script:RecordedProfileKeys) {
            $value = $Profile.PSObject.Properties[$key].Value
            if ($key -eq 'ReportCommands') {
                $commands = [ordered]@{}
                foreach ($item in @($value.Keys | Sort-Object)) { $commands[[string]$item] = @($value[$item]) }
                $record[$key] = $commands
            }
            elseif ($value -is [bool]) { $record[$key] = $value }
            elseif ($value -is [string]) { $record[$key] = $value }
            else { $record[$key] = @($value) }
        }
        return $record
    }

    function Get-RecordedCommandList {
        # The commands the guard is asked about: the tool's own self-test lists, the PAN-OS list of that self-test, every
        # command of the sample jobs, and a few that only make sense on one platform or on none.
        $corpus = Get-PolicySelfTestCorpus
        $list = [System.Collections.Generic.List[string]]::new()
        foreach ($command in @($corpus.MustBlock) + @($corpus.MustAllow)) { $list.Add([string]$command) }
        foreach ($command in @(
                'set cli pager off', 'set cli pager on', 'Set cli pager off', 'SET CLI PAGER OFF', 'set  cli pager off', 'set cli pager off ', ' set cli pager off', 'set cli pager off | match x',
                'set cli config-output-format set', 'set cli scripting-mode on', 'set deviceconfig system hostname x', 'set password', 'configure', 'commit', 'commit force',
                'request restart system', 'request system private-data-reset', 'delete config saved x', 'load config from x', 'save config to x', 'revert config',
                'scp export configuration from running-config.xml to u@h:x', 'tftp export configuration from running-config.xml to h', 'debug software restart process management-server',
                'clear session all', 'test security-policy-match from a to b', 'ssh host h', 'ping host h', 'less mp-log x', 'tail follow yes mp-log x', 'grep pattern x', 'run x', 'edit x', 'rename x', 'move x', 'copy x', 'override x',
                'show config running', 'show system info', 'show arp all', 'show mac all', 'show interface all', 'show lldp neighbors all', 'show admins',
                'enable', 'Enable', 'en', 'terminal length 0', 'TERMINAL LENGTH 0', 'Terminal Length 0', 'exit', 'EXIT', 'logout', 'quit', 'end',
                'get system status', 'display current-configuration', 'show full-configuration', 'show module', 'show role', 'show user-account', 'show users', 'show privilege', 'show parser view all')) { $list.Add($command) }
        # the commands of the sample jobs of 1.0.1, job by job (a fixed list: the sample file may change, this list may not)
        foreach ($command in @(
                'show clock', 'show version', 'show inventory', 'show clock',
                'show version', 'show module', 'show clock', 'show system info',
                'show running-config | include ^aaa', 'show running-config | include ^parser view', 'show running-config | include ^tacacs', 'show running-config | include ^radius',
                'show privilege', 'show parser view all', 'show role', 'show user-account',
                'show running-config | include ^aaa', 'show running-config | include ^role', 'show running-config | include ^tacacs', 'show running-config | include ^radius',
                'show admins')) { $list.Add($command) }
        return [string[]]$list.ToArray()
    }

    $script:RecordedFaults = [ordered]@{
        'cut-off-config'  = @{ Jobs = @('Backup.Running'); Faults = @{ truncate = @{ 'show running-config' = 20; 'show config running' = 20 } } }
        'few-lines'       = @{ Jobs = @('Backup.Running'); Faults = @{ near_empty = $true } }
        'rejected'        = @{ Jobs = @('Report.Version', 'Backup.Running'); Faults = @{ reject = @{ 'show version' = 'invalid'; 'show system info' = 'Invalid syntax.'; 'show startup-config' = 'startup-config is not present' } } }
        'not-authorized'  = @{ Jobs = @('Backup.Running'); Faults = @{ reject = @{ 'show running-config' = 'invalid'; 'show config running' = 'Server error : not authorized' } } }
        'config-prompt'   = @{ Jobs = @('CLI.Health', 'Report.Mac'); Faults = @{ config_mode_after = 'show clock' } }
        'user-exec'       = @{ Jobs = @('CLI.Health'); Faults = @{ user_exec = $true } }
        'redrawn-line'    = @{ Jobs = @('Report.Neighbors', 'CLI.Health'); Faults = @{ echo_redraw = 3 } }
        'no-more-answer'  = @{ Jobs = @('CLI.Health', 'Report.Mac'); Faults = @{ stall = 'show clock' }; Timeout = 2 }
    }
}

Describe 'recorded: the resolved profile of each shipped platform' {
    It 'is what 1.0.1 resolved for <Platform>' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $root = Join-Path $TestDrive 'profile'
        $cases = [ordered]@{}
        $cases['default'] = ConvertTo-RecordedProfile -Profile (Get-TestProfile -Device (New-TestDeviceEntry -Platform $Platform) -Settings (Get-TestSettings -Root $root))
        $cases['enable-allowed'] = ConvertTo-RecordedProfile -Profile (Get-TestProfile -Device (New-TestDeviceEntry -Platform $Platform -EnableSecretName 'Sim-Enable') -Settings (Get-TestSettings -Root $root -Security @{ AllowEnableForReadOnlyBackup = $true }))
        $cases['settings-patterns'] = ConvertTo-RecordedProfile -Profile (Get-TestProfile -Device (New-TestDeviceEntry -Platform $Platform) -Settings (Get-TestSettings -Root $root -Security @{ ConfigModePromptPattern = 'LAB-MODE>'; AdditionalBlockedCommandPatterns = @('tech-support', '^show\s+logging') }))
        $withProfiles = Get-TestSettings -Root $root
        $withProfiles.Profiles = @{ ([string]$script:TestPlatforms[$Platform].Vendor) = @{ DiffIgnorePatterns = @('^! from settings') } }
        $cases['overrides'] = ConvertTo-RecordedProfile -Profile (Get-TestProfile -Device (New-TestDeviceEntry -Platform $Platform -Overrides @{ ReportCommands = @{ Mac = @('show mac address-table dynamic'); Arp = @('show arp') }; ExitCommand = 'logout' }) -Settings $withProfiles)
        Assert-TestRecord -Name "profile-$Platform" -Actual $cases
    }
}

Describe 'recorded: the answers of the read-only guard' {
    It 'answers every listed command as 1.0.1 did on <Platform>' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $vendor = [string]$script:TestPlatforms[$Platform].Vendor
        $rows = [System.Collections.Generic.List[string]]::new()
        $whole = [System.Text.StringBuilder]::new()
        foreach ($allowEnable in $false, $true) {
            foreach ($command in @(Get-RecordedCommandList) + @($null)) {
                $verdict = Invoke-TestGuard -Command $command -Vendor $vendor -AllowEnable $allowEnable
                $shown = if ($null -eq $command) { '<null>' } else { $command }
                $rows.Add(('{0}|{1}|{2}|{3}' -f $(if ($allowEnable) { 'enable' } else { 'plain' }), $(if ($verdict.Allowed) { 'ALLOW' } else { 'BLOCK' }), $verdict.Rule, $shown))
                [void]$whole.Append($shown).Append("`n").Append([string]$verdict.Allowed).Append("`n").Append([string]$verdict.Rule).Append("`n").Append([string]$verdict.Reason).Append("`n").Append([string]$verdict.Command).Append("`n")
            }
        }
        foreach ($extra in @(@('show version', @('version')), @('show version', @('([')), @('show ip arp', @('tech-support')))) {
            $verdict = Invoke-TestGuard -Command $extra[0] -Vendor $vendor -ExtraBlockedPatterns $extra[1]
            $rows.Add(('extra:{0}|{1}|{2}|{3}' -f ($extra[1] -join ','), $(if ($verdict.Allowed) { 'ALLOW' } else { 'BLOCK' }), $verdict.Rule, $extra[0]))
            [void]$whole.Append([string]$verdict.Reason).Append("`n")
        }
        # the rows can be read in the recorded file; the hash also holds every reason text, word for word
        $hash = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($whole.ToString()))).Replace('-', '')
        Assert-TestRecord -Name "guard-$Platform" -Actual ([ordered]@{ Count = $rows.Count; ReasonsSha256 = $hash; Rows = $rows.ToArray() })
    }
    It 'passes the tool''s own self-test' {
        @(Invoke-PolicySelfTest).Count | Should -Be 0
    }
    It 'gives the pre-flight rows of the sample jobs as 1.0.1 did on <Platform>' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $device = New-TestDeviceEntry -Platform $Platform
        $deviceProfile = Get-TestProfile -Device $device -Settings (Get-TestSettings -Root (Join-Path $TestDrive 'preflight'))
        $jobs = @(Get-TestActivity | Where-Object { @(Select-ActivityDevice -Activity $_ -Device @($device)).Count -gt 0 })
        $rows = @(Get-PreflightRow -Device $device -Profile $deviceProfile -Activity $jobs | ForEach-Object { '{0}|{1}|{2}|{3}|{4}|{5}|{6}' -f $_.Device, $_.Vendor, $_.Scope, $_.Role, $_.Command, $_.Allowed, $_.Rule })
        Assert-TestRecord -Name "preflight-$Platform" -Actual $rows
    }
}

Describe 'recorded: a session against a simulated device' {
    It 'stores, types and logs what 1.0.1 did for every sample job and a second backup (<Platform>)' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $first = Invoke-TestRun -Platform $Platform
        $firstRecord = Get-TestRunRecord -Run $first
        $second = Invoke-TestRun -Platform $Platform -ActivityName 'Backup.Running' -Root $first.Root -FileStamp '20261226-000100'
        $secondRecord = Get-TestRunRecord -Run $second
        $secondRecord.Remove('Files')      # the files are those of the first run: an unchanged configuration stores nothing new
        @($second.Results)[0].Status | Should -Be 'Unchanged'
        Assert-TestRecord -Name "session-$Platform" -Actual ([ordered]@{ EveryJob = $firstRecord; SecondBackup = $secondRecord })
    }
    It 'handles the recorded faults as 1.0.1 did (<Platform>)' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $record = [ordered]@{}
        foreach ($name in @($script:RecordedFaults.Keys)) {
            $case = $script:RecordedFaults[$name]
            $timeout = if ($case.ContainsKey('Timeout')) { [int]$case.Timeout } else { 0 }
            $record[$name] = Get-TestRunRecord -Run (Invoke-TestRun -Platform $Platform -Faults $case.Faults -ActivityName $case.Jobs -CommandTimeoutSeconds $timeout)
        }
        Assert-TestRecord -Name "faults-$Platform" -Actual $record
    }
    It 'raises an IOS or IOS-XE session with enable when the settings allow it, and never tries on the other platforms (<Platform>)' -ForEach @(@{ Platform = 'ios' }, @{ Platform = 'iosxe' }, @{ Platform = 'nxos' }, @{ Platform = 'panos' }) {
        $run = Invoke-TestRun -Platform $Platform -Faults @{ user_exec = $true; enable_password = 'made-up-enable' } -ActivityName 'CLI.Health' -Security @{ AllowEnableForReadOnlyBackup = $true } -EnableSecretText 'made-up-enable'
        $wrong = Invoke-TestRun -Platform $Platform -Faults @{ user_exec = $true; enable_password = 'made-up-enable' } -ActivityName 'CLI.Health' -Security @{ AllowEnableForReadOnlyBackup = $true } -EnableSecretText 'not-the-one'
        Assert-TestRecord -Name "enable-$Platform" -Actual ([ordered]@{ Accepted = (Get-TestRunRecord -Run $run); Refused = (Get-TestRunRecord -Run $wrong) })
    }
}
