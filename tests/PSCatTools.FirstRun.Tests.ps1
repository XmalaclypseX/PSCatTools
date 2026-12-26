# PSCatTools unit tests (Pester) for the first start of the menu (Manage-PSCatToolsDevices.ps1). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded, through the AST. Get-Module, Read-Host and Write-Host are mocked; nothing is started.

BeforeAll {
    $script:MenuPath = (Resolve-Path (Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1')).Path
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:MenuPath, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $false)
    foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }
    Set-StrictMode -Version 3.0
    $script:PlaceholderRegex = '<[A-Z][A-Z0-9_]*>'
    $script:InputEnded = $false
    $script:PlanOnly = $false
    $script:MenuText = [System.IO.File]::ReadAllText($script:MenuPath)
    $script:Sample = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
    function ConvertTo-Doc { param([string]$Json) return ConvertFrom-Json -InputObject $Json -DateKind String }
    $script:DoneSettings = ConvertTo-Doc '{"SecretVaultName":"PSCatTools","Paths":{"BackupRoot":"%LOCALAPPDATA%\\PSCatTools\\Backups","OutputRoot":"C:\\o","LogRoot":"C:\\l"}}'
    $script:DoneInventory = ConvertTo-Doc '{"Devices":[{"Name":"A","Address":"192.0.2.10"},{"Name":"B","Address":"<DEVICE_ADDRESS>"}]}'
}

Describe 'menu, first start: is this copy set up' {
    It 'finds nothing to do when the vault, the folders and one switch are filled in' {
        @(Get-FirstRunReason -Settings $script:DoneSettings -Inventory $script:DoneInventory).Count | Should -Be 0
    }

    It 'gives three reasons for the files as they come in the package (no vault, no folders, no switch)' {
        $settings = ConvertTo-Doc (Get-Content -LiteralPath (Join-Path $script:Sample 'settings.json') -Raw)
        $inventory = ConvertTo-Doc (Get-Content -LiteralPath (Join-Path $script:Sample 'inventory.json') -Raw)
        @(Get-FirstRunReason -Settings $settings -Inventory $inventory).Count | Should -Be 3
    }

    It 'names the vault when only the vault is not set' {
        $settings = ConvertTo-Doc '{"SecretVaultName":"<SECRET_VAULT_NAME>","Paths":{"BackupRoot":"C:\\b","OutputRoot":"C:\\o","LogRoot":"C:\\l"}}'
        $reasons = @(Get-FirstRunReason -Settings $settings -Inventory $script:DoneInventory)
        $reasons.Count | Should -Be 1
        $reasons[0] | Should -Match 'vault'
    }

    It 'names the folders when one of them is not set' {
        $settings = ConvertTo-Doc '{"SecretVaultName":"V","Paths":{"BackupRoot":"C:\\b","OutputRoot":"<OUTPUT_ROOT_PATH>","LogRoot":"C:\\l"}}'
        $reasons = @(Get-FirstRunReason -Settings $settings -Inventory $script:DoneInventory)
        $reasons.Count | Should -Be 1
        $reasons[0] | Should -Match 'folders'
    }

    It 'names the switch for <Json>' -ForEach @(
        @{ Json = '{"Devices":[{"Name":"A","Address":"<DEVICE_ADDRESS>"}]}' }
        @{ Json = '{"Devices":[{"Name":"A","Address":""},{"Name":"B","Address":"<DEVICE_ADDRESS>"}]}' }
    ) {
        $reasons = @(Get-FirstRunReason -Settings $script:DoneSettings -Inventory (ConvertTo-Doc $Json))
        $reasons.Count | Should -Be 1
        $reasons[0] | Should -Match 'no device'
    }

    It 'makes no offer for a set-up copy from which every switch was removed' {
        @(Get-FirstRunReason -Settings $script:DoneSettings -Inventory (ConvertTo-Doc '{"Devices":[]}')).Count | Should -Be 0
    }

    It 'makes no offer for a list the setup could not fill: <Json>' -ForEach @(
        @{ Json = '{"Devices":[{"Name":"A","Address":""},{"Name":"B"}]}' }
        @{ Json = '{}' }
    ) {
        @(Get-FirstRunReason -Settings $script:DoneSettings -Inventory (ConvertTo-Doc $Json)).Count | Should -Be 0
    }

    It 'does not fail on files with nothing in them' {
        { Get-FirstRunReason -Settings $null -Inventory $null } | Should -Not -Throw
        @(Get-FirstRunReason -Settings $null -Inventory $null).Count | Should -Be 0
    }
}

Describe 'menu, first start: the modules' {
    It 'lists all three when none is installed' {
        Mock Get-Module { }
        @(Get-MissingSetupModule).Count | Should -Be 3
    }

    It 'lists none when all are there' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        @(Get-MissingSetupModule).Count | Should -Be 0
    }

    It 'lists a module that is only there in an older version' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'1.0.6' } }
        $missing = @(Get-MissingSetupModule)
        $missing | Should -Contain 'Posh-SSH 4.0.0'
        $missing | Should -Contain 'Microsoft.PowerShell.SecretManagement 1.1.2'
        $missing | Should -Not -Contain 'Microsoft.PowerShell.SecretStore 1.0.6'
    }
}

Describe 'menu, first start: settings files that are filled in, on an account that is not set up' {
    BeforeAll { function Get-SecretVault { param($Name, $ErrorAction) } }

    It 'names the modules when they are missing' {
        Mock Get-Module { }
        @(Get-AccountSetupReason -VaultName 'PSCatTools')[0] | Should -Match 'modules'
    }

    It 'names the vault when this account has none of that name' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        Mock Get-SecretVault { }
        @(Get-AccountSetupReason -VaultName 'SiteVault')[0] | Should -Match "no vault named 'SiteVault'"
        Should -Invoke Get-SecretVault -Times 1 -Exactly -ParameterFilter { $Name -eq 'SiteVault' }
        # the real command writes an error for a name that is not registered; that must not be turned into "cannot find out"
        $script:MenuText | Should -Match 'Get-SecretVault -Name \$VaultName -ErrorAction SilentlyContinue\)\.Count -eq 0'
    }

    It 'finds nothing to do when the vault is there' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        Mock Get-SecretVault { [pscustomobject]@{ Name = 'SiteVault' } }
        @(Get-AccountSetupReason -VaultName 'SiteVault').Count | Should -Be 0
    }

    It 'makes no offer when the vault cannot be looked up, or when no vault is named' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        Mock Get-SecretVault { throw 'cannot' }
        @(Get-AccountSetupReason -VaultName 'SiteVault').Count | Should -Be 0
        @(Get-AccountSetupReason -VaultName '').Count | Should -Be 0
        @(Get-AccountSetupReason -VaultName '<SECRET_VAULT_NAME>').Count | Should -Be 0
    }

    It 'hands the vault name of settings.json on to the second part, and looks at the account only when the files are filled' {
        $script:MenuText | Should -Match "\`$arguments \+= @\('-VaultName', \`$VaultName\)"
        $script:MenuText | Should -Match 'if \(\$firstRunReasons\.Count -eq 0\) \{ \$firstRunReasons = @\(Get-AccountSetupReason -VaultName \$firstVaultName\) \}'
        $script:MenuText | Should -Match 'if \(\$configIsHere\) \{'
    }
}

Describe 'menu, first start: the offer' {
    BeforeEach {
        Mock Write-Host { }
        $script:PwshPath = 'this-must-never-be-started'
        $script:FirstRunResult = ''
    }

    It 'sends the person to Setup and ends when a module is missing, without asking' {
        Mock Get-Module { }
        Mock Read-Host { throw 'must not ask' }
        Invoke-FirstRunSetup -Reason @('r') | Should -BeNullOrEmpty
        $script:FirstRunResult | Should -Be 'Exit'
        Should -Invoke Read-Host -Times 0
    }

    It 'opens the menu without starting anything after <Typed>' -ForEach @(@{ Typed = 'n' }, @{ Typed = '' }, @{ Typed = 'later' }) {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        Mock Read-Host { $Typed }
        Invoke-FirstRunSetup -Reason @('r') | Should -BeNullOrEmpty
        $script:FirstRunResult | Should -Be 'Menu'
    }

    It 'opens the menu without starting anything when it cannot ask' {
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
        Mock Read-Host { throw 'no console' }
        Invoke-FirstRunSetup -Reason @('r') | Should -BeNullOrEmpty
        $script:FirstRunResult | Should -Be 'Menu'
    }

    It 'starts the second part only after the question, with the folder of the settings files' {
        $question = $script:MenuText.IndexOf("Read-YesNo -Prompt 'Finish the setup now? (n opens the menu without it)'", [System.StringComparison]::Ordinal)
        $start = $script:MenuText.IndexOf('& $script:PwshPath @arguments', [System.StringComparison]::Ordinal)
        $question | Should -BeGreaterThan 0
        $start | Should -BeGreaterThan $question
        $script:MenuText | Should -Match "\`$arguments = @\('-NoProfile', '-File', \`$initializePath, '-ConfigPath', \`$script:ConfigDir\)"
        $script:MenuText | Should -Match "if \(\`$script:PlanOnly\) \{ \`$arguments \+= '-WhatIf' \}"
    }

    It 'is offered before the menu does anything else, and only when there is a reason' {
        # (the file has Windows line endings in the package and Unix ones in a Git checkout)
        $offer = [regex]::Match($script:MenuText, "    Invoke-FirstRunSetup -Reason \`$firstRunReasons -VaultName \`$firstVaultName\r?\n    if \(\`$script:FirstRunResult -eq 'Exit'\) \{ exit 1 \}").Index
        $preflight = $script:MenuText.IndexOf("Write-Host 'Checking the current configuration", [System.StringComparison]::Ordinal)
        $offer | Should -BeGreaterThan 0
        $preflight | Should -BeGreaterThan $offer
        $script:MenuText | Should -Match 'if \(\$firstRunReasons\.Count -gt 0\) \{\s+Invoke-FirstRunSetup'
        # the output of the function is never captured: that would swallow the text and the questions of the script it starts
        $script:MenuText | Should -Not -Match '[=(|]\s*Invoke-FirstRunSetup'
    }
}

Describe 'run output: warnings, time stamps and hints' {
    BeforeAll {
        function Import-FunctionFrom {
            param([string]$File, [string[]]$Name)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "../src/$File"), [ref]$null, [ref]$null)
            $found = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in $Name }, $true)
            return @($found | ForEach-Object { $_.Extent.Text })
        }
        foreach ($text in @(Import-FunctionFrom -File 'Manage-PSCatToolsDevices.ps1' -Name 'Get-UntrustedTarget', 'Format-RunTime')) { . ([scriptblock]::Create($text)) }
        foreach ($text in @(Import-FunctionFrom -File 'Invoke-PSCatToolsReadOnly.ps1' -Name 'Get-RejectedCommandNote')) { . ([scriptblock]::Create($text)) }
        $script:Menu = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        $script:Init = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Initialize-PSCatTools.ps1'))
        $script:Tool = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        $script:Views = @(
            [pscustomobject]@{ Name = 'A'; Address = '192.0.2.1'; Enabled = $true; Trust = 'no' }
            [pscustomobject]@{ Name = 'B'; Address = '192.0.2.2'; Enabled = $true; Trust = 'yes' }
            [pscustomobject]@{ Name = 'C'; Address = '192.0.2.3'; Enabled = $false; Trust = 'no' }
            [pscustomobject]@{ Name = 'D'; Address = '192.0.2.4'; Enabled = $true; Trust = '?' }
            [pscustomobject]@{ Name = 'E'; Address = '192.0.2.5'; Enabled = $true; Trust = 'no' }
        )
    }

    It 'names the switched-on switches without a trusted key, and no others' {
        (Get-UntrustedTarget -View $script:Views -Status { param($v) $v.Trust }) -join '|' | Should -Be 'A (192.0.2.1)|E (192.0.2.5)'
    }
    It 'looks only at the one switch that was asked for' {
        (Get-UntrustedTarget -View $script:Views -DeviceName 'E' -Status { param($v) $v.Trust }) -join '|' | Should -Be 'E (192.0.2.5)'
        @(Get-UntrustedTarget -View $script:Views -DeviceName 'B' -Status { param($v) $v.Trust }).Count | Should -Be 0
        @(Get-UntrustedTarget -View @() -Status { param($v) $v.Trust }).Count | Should -Be 0
    }
    It 'gives the warning before the question, and the menu hands the list over' {
        $warn = $script:Menu.IndexOf('Note: no trusted host key yet for', [System.StringComparison]::Ordinal)
        $ask = $script:Menu.IndexOf("Back up {0} now (reads the vault", [System.StringComparison]::Ordinal)
        $warn | Should -BeGreaterThan 0
        $ask | Should -BeGreaterThan $warn
        $script:Menu | Should -Match 'Invoke-RunBackupNow -State \$state'
    }

    It 'shows a finish time in local time with the UTC time in brackets, without fractions' {
        $text = Format-RunTime -Text '2026-12-24T22:16:55.1982329Z'
        $text | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:55 local time \(22:16:55 UTC\)$'
        $expected = ([datetime]::new(2026, 12, 24, 22, 16, 55, [System.DateTimeKind]::Utc)).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
        $text | Should -BeLike "$expected local time*"
    }
    It 'leaves text that is not a time alone' {
        Format-RunTime -Text 'not a time' | Should -Be 'not a time'
        Format-RunTime -Text '' | Should -Be '(time not recorded)'
        $script:Menu | Should -Not -Match 'finished \{1\} UTC'
    }

    It 'adds the likely cause to an "Invalid input" answer, and to nothing else' {
        # the note is in the platform files of the Cisco platforms (Hints.RejectedNotes); a firewall has none
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $platforms = @(Get-PSCatToolsPlatform -ToolRoot (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path)
        foreach ($name in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS') {
            $notes = @(@($platforms | Where-Object Name -eq $name)[0].Definition['Hints']['RejectedNotes'])
            Get-RejectedCommandNote -ErrorLine "% Invalid input detected at '^' marker." -Note $notes | Should -Be ' Likely cause: the login does not have privilege level 15 (admin rights) on this switch.'
            Get-RejectedCommandNote -ErrorLine '% Incomplete command.' -Note $notes | Should -Be ''
            Get-RejectedCommandNote -ErrorLine '' -Note $notes | Should -Be ''
        }
        $firewall = @(@($platforms | Where-Object Name -eq 'PaloAlto.PANOS')[0].Definition['Hints']['RejectedNotes'])
        Get-RejectedCommandNote -ErrorLine "% Invalid input detected at '^' marker." -Note $firewall | Should -Be ''
        Get-RejectedCommandNote -ErrorLine "% Invalid input detected at '^' marker." | Should -Be ''
        Get-RejectedCommandNote -ErrorLine 'x' -Note @([pscustomobject]@{ Pattern = '(['; Text = 'never' }) | Should -Be ''
        $script:Tool | Should -Match 'Get-RejectedCommandNote -ErrorLine \(\[string\]\$captured\.ErrorLine\) -Note @\(\$Ctx\.Profile\.RejectedNotes\)'
    }

    It 'stamps the safety copies of the setup in local time' {
        $script:Init | Should -Match "\.pre-setup-`" \+ \[datetime\]::Now\.ToString\("
        $script:Init | Should -Not -Match 'pre-setup-" \+ \[datetime\]::UtcNow'
    }
    It 'does not announce a vault password question right after a reset' {
        $script:Init | Should -Match 'if \(-not \$storeWasReset\) \{ Write-Host "You may now be asked to create'
    }
    It 'says in the setup, the menu and the trust step that the login needs privilege level 15' {
        # the sentence is in the platform files of the three Cisco platforms; the setup and the trust step print it
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $rows = @(Get-PSCatToolsPlatformSummary -ToolRoot (Join-Path $PSScriptRoot '../src'))
        foreach ($name in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS') {
            $note = [string]@($rows | Where-Object Name -eq $name)[0].LoginNote
            $note | Should -Match 'privilege level 15 \(admin rights\)' -Because $name
            $note | Should -Match 'refuses "show running-config"' -Because $name
        }
        [string]@($rows | Where-Object Name -eq 'PaloAlto.PANOS')[0].LoginNote | Should -Match 'allowed to run "show config running"'
        [string]@($rows | Where-Object Name -eq 'PaloAlto.PANOS')[0].LoginNote | Should -Not -Match 'privilege level'
        $script:Init | Should -Match "Get-PlatformText -Platform \`$loginPlatform -Rows \`$script:PlatformRows -Field 'LoginNote'"
        $script:Menu | Should -Match "Write-Host \('  ' \+ \(Get-PlatformText -Vendor \(\[string\]\`$View\.VendorProfile\) -Field 'LoginNote'\)\)"
        [regex]::Matches($script:Init, 'privilege level 15').Count | Should -BeGreaterThan 0   # the introduction still says it
        [regex]::Matches($script:Menu, 'privilege level 15').Count | Should -BeGreaterThan 0
    }
}

Describe 'PAN-OS as a platform' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'), [ref]$null, [ref]$null)
        $names = 'Get-ReadOnlyPolicyData', 'New-PolicyVerdict', 'New-PolicyException', 'Split-CommandPipe', 'Test-ReadOnlyCommand', 'Get-PolicySelfTestCorpus', 'Invoke-PolicySelfTest',
            'Get-PromptHostname', 'Test-ShellPager', 'Get-BuiltInProfiles', 'Resolve-DeviceProfile', 'Merge-ConfigTable', 'Get-ConfigValue', 'Test-RegexList', 'Get-SessionCommandPlan', 'Get-ActivityCommandPlan',
            'Initialize-PlatformTable', 'ConvertTo-BaseProfile', 'Get-PlatformName', 'Get-PlatformRejectedHint', 'Get-PlatformGuardRule', 'New-GuardRule',
            'ConvertTo-PlatformGuardRule', 'Get-PlatformCommandVerdict', 'Get-PlatformUnusable', 'Test-SafeName'
        foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in $names }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        $script:KnownReportItems = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
        $script:Settings = @{ Profiles = @{}; Security = @{} }
        function New-TestDevice { param([string]$Vendor, $Overrides = $null) return [pscustomobject]@{ Name = 'D1'; VendorProfile = $Vendor; EnableSecretName = ''; ProfileOverrides = $Overrides } }
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        Initialize-PlatformTable -ToolRoot (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        $script:Fw = Resolve-DeviceProfile -Device (New-TestDevice -Vendor 'PaloAlto.PANOS') -Settings $script:Settings
        $script:Ios = Resolve-DeviceProfile -Device (New-TestDevice -Vendor 'Cisco.IOS') -Settings $script:Settings
    }

    It 'passes the tool''s own policy self-test, which now covers PAN-OS' {
        @(Invoke-PolicySelfTest).Count | Should -Be 0
    }
    It 'allows the one session command on PAN-OS only, exactly as written' {
        $v = Test-ReadOnlyCommand -Command 'set cli pager off' -Rules (Get-PlatformGuardRule -Vendor 'PaloAlto.PANOS')
        $v.Allowed | Should -BeTrue
        $v.Rule | Should -BeExactly 'Allow:set cli pager off'
        foreach ($vendor in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS') { (Test-ReadOnlyCommand -Command 'set cli pager off' -Rules (Get-PlatformGuardRule -Vendor $vendor)).Allowed | Should -BeFalse }
    }
    It 'refuses <Command> on PAN-OS' -ForEach @(
        @{ Command = 'configure' }, @{ Command = 'set cli pager on' }, @{ Command = 'Set cli pager off' }, @{ Command = 'set cli pager off ' }, @{ Command = 'set  cli pager off' }
        @{ Command = 'set cli config-output-format set' }, @{ Command = 'commit' }, @{ Command = 'request restart system' }, @{ Command = 'delete config saved x' }
        @{ Command = 'load config from x' }, @{ Command = 'save config to x' }, @{ Command = 'scp export configuration from running-config.xml to u@h:x' }
        @{ Command = 'debug cli on' }, @{ Command = 'ssh host h' }, @{ Command = 'set password' }, @{ Command = "set cli pager off`nconfigure" }, @{ Command = 'set cli pager off; configure' }
    ) {
        (Test-ReadOnlyCommand -Command $Command -Rules (Get-PlatformGuardRule -Vendor 'PaloAlto.PANOS') -AllowEnable $true).Allowed | Should -BeFalse
    }
    It 'reads the config with show config running, switches paging off first, and has no startup-config and no enable' {
        $script:Fw.DisablePagingCommand | Should -BeExactly 'set cli pager off'
        $script:Fw.RunningConfigCommand | Should -BeExactly 'show config running'
        $script:Fw.StartupConfigCommand | Should -Be ''
        $script:Fw.AllowEnable | Should -BeFalse
        $script:Fw.EnableEffective | Should -BeFalse
        (@(Get-SessionCommandPlan -Profile $script:Fw) | ForEach-Object { $_.Command }) -join '|' | Should -Be 'set cli pager off|exit'
        $activity = [pscustomobject]@{ Type = 'Device.Backup.RunningConfig'; IncludeStartupConfig = $true }
        (@((Get-ActivityCommandPlan -Activity $activity -Profile $script:Fw).Commands) | ForEach-Object { $_.Command }) -join '|' | Should -Be 'show config running'
        (@((Get-ActivityCommandPlan -Activity $activity -Profile $script:Ios).Commands) | ForEach-Object { $_.Command }) -join '|' | Should -Be 'show running-config|show startup-config'
    }
    It 'sends only commands the gate allows, for every built-in PAN-OS command' {
        $all = @($script:Fw.DisablePagingCommand, $script:Fw.RunningConfigCommand, $script:Fw.ExitCommand) + @($script:Fw.ReportCommands.Values | ForEach-Object { $_ })
        foreach ($command in $all) { (Test-ReadOnlyCommand -Command $command -Rules (Get-PlatformGuardRule -Vendor 'PaloAlto.PANOS')).Allowed | Should -BeTrue -Because $command }
    }
    It 'does not let a profile override change the paging command into anything else' {
        { Resolve-DeviceProfile -Device (New-TestDevice -Vendor 'PaloAlto.PANOS' -Overrides @{ DisablePagingCommand = 'set cli pager on' }) -Settings $script:Settings } | Should -Throw -ExpectedMessage "*must be 'set cli pager off'*"
        { Resolve-DeviceProfile -Device (New-TestDevice -Vendor 'Cisco.IOS' -Overrides @{ DisablePagingCommand = 'set cli pager off' }) -Settings $script:Settings } | Should -Throw -ExpectedMessage "*must be 'terminal length 0'*"
        { Resolve-DeviceProfile -Device (New-TestDevice -Vendor 'Cisco.IOS' -Overrides @{ StartupConfigCommand = '' }) -Settings $script:Settings } | Should -Throw
    }
    It 'learns the host name from the prompt <Prompt>' -ForEach @(
        @{ Prompt = 'admin@FW-LAB-1>'; Name = 'FW-LAB-1'; Level = '>' }, @{ Prompt = 'admin@FW-LAB-1(active)>'; Name = 'FW-LAB-1'; Level = '>' }
        @{ Prompt = 'admin@FW-LAB-1#'; Name = 'FW-LAB-1'; Level = '#' }, @{ Prompt = 'first.last@1234-FW> '; Name = '1234-FW'; Level = '>' }
        @{ Prompt = 'john@corp.example@FW-2>'; Name = 'FW-2'; Level = '>' }, @{ Prompt = 'dom\john@FW-2(passive)>'; Name = 'FW-2'; Level = '>' }
        @{ Prompt = 'SW-1#'; Name = 'SW-1'; Level = '#' }, @{ Prompt = 'SW-1(config)#'; Name = 'SW-1'; Level = '#' }, @{ Prompt = 'SW-1>'; Name = 'SW-1'; Level = '>' }
    ) {
        $info = Get-PromptHostname -CleanText ("Last login: x`n`n" + $Prompt) -PromptRegex ([regex]::new($script:Fw.PromptAnyPattern))
        $info.Hostname | Should -BeExactly $Name
        $info.Level | Should -BeExactly $Level
        $info.Text | Should -BeExactly $Prompt.Trim()
    }
    It 'takes no prompt from <Text>' -ForEach @(@{ Text = '@host>' }, @{ Text = 'admin@>' }, @{ Text = 'Password:' }, @{ Text = 'a b@host>' }) {
        Get-PromptHostname -CleanText $Text -PromptRegex ([regex]::new($script:Fw.PromptAnyPattern)) | Should -BeNullOrEmpty
    }
    It 'accepts the user part on PAN-OS only: a Cisco session does not take user@host for a prompt' {
        $cisco = [regex]::new($script:Ios.PromptAnyPattern)
        Get-PromptHostname -CleanText 'noc@example.com#' -PromptRegex $cisco | Should -BeNullOrEmpty
        Get-PromptHostname -CleanText 'admin@FW-LAB-1>' -PromptRegex $cisco | Should -BeNullOrEmpty
        (Get-PromptHostname -CleanText 'SW-1#' -PromptRegex $cisco).Hostname | Should -BeExactly 'SW-1'
    }
    It 'waits for the prompt of one host with the same pattern text that the shared module builds' {
        # the worker runspaces cannot call the module, so Open-DeviceSession puts the pattern together itself
        foreach ($resolved in $script:Fw, $script:Ios) {
            $inWorker = '(?m)' + '^(?:' + [string]$resolved.PromptPrefix + '(?:' + [regex]::Escape('fw.lab-1') + ')' + [string]$resolved.PromptSuffix + ')\s*\z'
            $definition = $script:PlatformTable[[string]$resolved.Vendor].Definition
            $inWorker | Should -BeExactly (Get-PSCatToolsPromptRegexText -Prefix $definition['Session']['PromptPrefix'] -Group $definition['Session']['PromptGroup'] -Suffix $definition['Session']['PromptSuffix'] -Hostname 'fw.lab-1')
        }
        $script:Tool2 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        $script:Tool2.Contains("`$hostPromptBody = '^(?:' + [string]`$Ctx.Profile.PromptPrefix + '(?:' + [regex]::Escape(`$promptInfo.Hostname) + ')' + [string]`$Ctx.Profile.PromptSuffix + ')\s*\z'") | Should -BeTrue
        $script:Tool2.Contains("`$Ctx.PromptRegex = [regex]::new('(?m)' + `$hostPromptBody, `$noOption, `$patternLimit)") | Should -BeTrue
    }
    It 'masks PAN-OS secret lines in a diff and in a shown line' {
        foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Hide-DiffSecret' }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        $masked = Hide-DiffSecret -DiffText "+        phash `$5`$abc`$defghij;`n-          authpwd -AQ==yyy;`n+          privpwd -AQ==zzz;`n+          bind-password -AQ==qqq;`n hostname FW;"
        $masked | Should -Not -Match 'defghij|yyy|zzz|qqq'
        $masked | Should -Match 'hostname FW;'
        foreach ($line in 'phash $5$abc$defghij;', 'authpwd -AQ==yyy;', 'privpwd -AQ==zzz;') { Hide-PSCatToolsConfigSecret -Text $line | Should -Not -Match 'defghij|yyy|zzz' }
    }
    It 'treats every PAN-OS prompt that ends in # as configuration mode, and no operational prompt' {
        $wire = [regex]::new('(?:' + [string]$script:Fw.ConfigModePromptPattern + ')\s*\z')
        foreach ($p in 'admin@FW-LAB-1#', 'admin@FW-LAB-1# ', 'admin@FW-LAB-1(active)#', 'a.b@fw-1(passive)# ', 'dom\admin@fw-1#', 'j@corp.example@fw-1#', 'SW(config)#') { $wire.IsMatch($p) | Should -BeTrue -Because $p }
        foreach ($p in 'admin@FW-LAB-1>', 'admin@FW-LAB-1(active)> ', 'hostname FW-LAB-1;', '  # comment', 'admin@FW-LAB-1# x') { $wire.IsMatch($p) | Should -BeFalse -Because $p }
        $cisco = [regex]::new('(?:' + [string]$script:Ios.ConfigModePromptPattern + ')\s*\z')
        $cisco.IsMatch('SW-1#') | Should -BeFalse
        $cisco.IsMatch('admin@FW-LAB-1#') | Should -BeFalse
    }
    It 'knows a pager line' {
        Test-ShellPager -LastLine 'lines 1-39 ' | Should -BeTrue
        Test-ShellPager -LastLine ' --More-- ' | Should -BeTrue
        Test-ShellPager -LastLine 'set lines 1-39 here' | Should -BeFalse
        Test-ShellPager -LastLine ' lines 1-4' | Should -BeFalse
    }
    It 'recognises a saved PAN-OS configuration, and applies no Cisco rule to it' {
        Test-PSCatToolsPanosConfig -Text "config {`n  mgt-config {`n  }`n  devices {`n    localhost.localdomain {`n      deviceconfig {`n      }`n    }`n  }`n}" | Should -BeTrue
        Test-PSCatToolsPanosConfig -Text "!`nhostname SW-1`nline vty 0 4`n transport input telnet`nend" | Should -BeFalse
        Test-PSCatToolsPanosConfig -Text '' | Should -BeFalse
    }
    It 'offers the platform in the menu, the setup, the prerequisite check and the sample jobs' {
        # the three scripts take the platforms from the platform files; none of them has a list of its own any more
        foreach ($file in 'Manage-PSCatToolsDevices.ps1', 'Initialize-PSCatTools.ps1', 'Get-PSCatToolsPrereqs.ps1') {
            $scriptText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "../src/$file"))
            $scriptText | Should -Match 'Get-PSCatToolsPlatformSummary -ToolRoot \$(?:PSScriptRoot|ToolRoot)' -Because $file
            $scriptText | Should -Not -Match "'Cisco\.(?:IOS|IOSXE|NXOS)'|'PaloAlto\.PANOS'" -Because "$file names no platform in its code"
        }
        # the sample command jobs name a command set, and the platform file of the firewall has a list for each of them
        $jobs = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/activities.json')))
        $commandJobs = @($jobs.Activities | Where-Object { $_.Type -eq 'Device.CLI.ReadOnlyCommands' })
        $commandJobs.Count | Should -Be 2
        foreach ($job in $commandJobs) {
            $job.CommandSet | Should -Not -BeNullOrEmpty -Because $job.Name
            $commands = @($script:Fw.CommandSets[[string]$job.CommandSet])
            $commands.Count | Should -BeGreaterThan 0 -Because $job.Name
            foreach ($command in $commands) { (Test-ReadOnlyCommand -Command $command -Rules (Get-PlatformGuardRule -Vendor 'PaloAlto.PANOS')).Allowed | Should -BeTrue -Because $command }
        }
    }
}

Describe 'a Firewalls group, and the login for a new credential name' {
    BeforeAll {
        $menuPath = Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'
        $menuAst = [System.Management.Automation.Language.Parser]::ParseFile($menuPath, [ref]$null, [ref]$null)
        foreach ($fn in $menuAst.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in 'Test-NewSecretName', 'Get-PreferredGroup', 'Get-PlatformText', 'Read-PlatformList' }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $script:Platforms = @(); $script:KnownVendors = @()
        (Read-PlatformList -ToolRoot (Join-Path $PSScriptRoot '../src')) | Should -BeExactly ''
        $script:MenuText = [System.IO.File]::ReadAllText($menuPath)
        $script:Inv = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/inventory.json')))
        $script:Jobs = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/activities.json')))
    }
    It 'ships three empty groups: Access-Switches, Core-Switches, Firewalls' {
        (@($script:Inv.Groups) | ForEach-Object { $_.Name }) -join ',' | Should -Be 'Access-Switches,Core-Switches,Firewalls'
        foreach ($group in @($script:Inv.Groups)) { @($group.Devices).Count | Should -Be 0 }
        @($script:Inv.Devices).Count | Should -Be 0
    }
    It 'includes the Firewalls group in the health job' {
        @(($script:Jobs.Activities | Where-Object { $_.Name -eq 'CLI.Health' }).Targets.Groups) | Should -Contain 'Firewalls'
    }
    It 'offers Firewalls first for a firewall, and the usual group for everything else' {
        (Get-PreferredGroup -Vendor 'PaloAlto.PANOS' -GroupNames 'Access-Switches', 'Core-Switches', 'Firewalls' -Fallback 'Access-Switches') -join ',' | Should -Be 'Firewalls'
        (Get-PreferredGroup -Vendor 'PaloAlto.PANOS' -GroupNames 'Access-Switches', 'Core-Switches' -Fallback 'Access-Switches') -join ',' | Should -Be 'Access-Switches'
        (Get-PreferredGroup -Vendor 'Cisco.IOS' -GroupNames 'Access-Switches', 'Firewalls' -Fallback 'Access-Switches') -join ',' | Should -Be 'Access-Switches'
        @(Get-PreferredGroup -Vendor 'PaloAlto.PANOS' -GroupNames @() -Fallback @()).Count | Should -Be 0
    }
    It 'knows a credential name no device used before' {
        Test-NewSecretName -Name 'PanOS-Cred' -Known 'Cisco-IOS-Cred' | Should -BeTrue
        Test-NewSecretName -Name 'cisco-ios-cred' -Known 'Cisco-IOS-Cred' | Should -BeFalse
        Test-NewSecretName -Name 'X' -Known @() | Should -BeTrue
        Test-NewSecretName -Name '' -Known @() | Should -BeFalse
        Test-NewSecretName -Name '<CRED_NAME>' -Known @() | Should -BeFalse
        Test-NewSecretName -Name 'core[1]' -Known @() | Should -BeFalse
    }
    It 'offers to store the login after the list was written and before the key is trusted' {
        $add = [regex]::Match($script:MenuText, '(?s)function Invoke-AddDevice \{.*?\r?\n\}\r?\n').Value
        $save = $add.IndexOf("Save-Inventory -State `$State -Summary ('Add device", [System.StringComparison]::Ordinal)
        $login = $add.IndexOf('Invoke-StoreDeviceLogin -SecretName $secret', [System.StringComparison]::Ordinal)
        $trust = $add.IndexOf("Read-YesNo -Prompt '  Trust its SSH host key now (no backup is run)'", [System.StringComparison]::Ordinal)
        $save | Should -BeGreaterThan 0
        $login | Should -BeGreaterThan $save
        $trust | Should -BeGreaterThan $login
    }
    It 'never replaces a login that is already in the vault, and never shows or logs the password' {
        $store = [regex]::Match($script:MenuText, '(?s)function Invoke-StoreDeviceLogin \{.*?\r?\n\}\r?\n').Value
        $exists = $store.IndexOf('if ($existing.Count -gt 0) {', [System.StringComparison]::Ordinal)
        $set = $store.IndexOf('Set-Secret -Name $SecretName -Secret $credential -Vault $vaultName -NoClobber', [System.StringComparison]::Ordinal)
        $exists | Should -BeGreaterThan 0
        $set | Should -BeGreaterThan $exists
        [regex]::Matches($store, 'Set-Secret ').Count | Should -Be 1
        $store | Should -Not -Match 'GetNetworkCredential|ConvertFrom-SecureString|SecureStringToBSTR'
        $store | Should -Not -Match '\.Password\b|Get-Credential'
        $store | Should -Match 'Read-Host -Prompt \("  Password for \{0\} \(not shown\)" -f \$userName\) -AsSecureString'
        $store | Should -Match '\$password\.Length -eq 0'
        $store | Should -Not -Match 'Read-YesNo'      # the user name is the next thing asked; Enter there stores nothing
        $store | Should -Match 'ShouldProcess'
    }
    It 'has the menu option L' {
        $script:MenuText | Should -Match "\[L\] Store the login for a device"
        $script:MenuText | Should -Match "\`$choice -eq 'L'\) \{\s+Invoke-DeviceLogin -State \`$state"
    }
}

Describe 'a firewall and a Cisco switch have logins of their own' {
    BeforeAll {
        $menuPath = Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'
        $menuAst = [System.Management.Automation.Language.Parser]::ParseFile($menuPath, [ref]$null, [ref]$null)
        foreach ($fn in $menuAst.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in 'Get-DefaultSecretName', 'Get-PlatformText', 'Read-PlatformList' }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $script:Platforms = @(); $script:KnownVendors = @()
        (Read-PlatformList -ToolRoot (Join-Path $PSScriptRoot '../src')) | Should -BeExactly ''
        $script:MenuText2 = [System.IO.File]::ReadAllText($menuPath)
        $script:InitText2 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Initialize-PSCatTools.ps1'))
    }
    It 'suggests PanOS-Cred for a firewall and Cisco-IOS-Cred for everything else' {
        Get-DefaultSecretName -Vendor 'PaloAlto.PANOS' | Should -BeExactly 'PanOS-Cred'
        foreach ($vendor in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', '', 'Some.Other') { Get-DefaultSecretName -Vendor $vendor | Should -BeExactly 'Cisco-IOS-Cred' }
        $script:KnownVendors -join ',' | Should -BeExactly 'Cisco.IOS,Cisco.IOSXE,Cisco.NXOS,PaloAlto.PANOS'
    }
    It 'takes the suggested login in the menu from devices of the same kind only' {
        # two platforms are of the same kind when their files suggest the same login name
        $script:MenuText2 | Should -Match '\$kindLogin = Get-DefaultSecretName -Vendor \$vendor'
        [regex]::Matches($script:MenuText2, [regex]::Escape('Where-Object { (Get-DefaultSecretName -Vendor ([string]$_.VendorProfile)) -ieq $kindLogin }')).Count | Should -Be 2
        $script:MenuText2 | Should -Match '-Fallback \(Get-DefaultSecretName -Vendor \$vendor\)'
        foreach ($cisco in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS') { (Get-DefaultSecretName -Vendor $cisco) -ieq (Get-DefaultSecretName -Vendor 'PaloAlto.PANOS') | Should -BeFalse }
    }
    It 'stores the login of a first device that is a firewall as PanOS-Cred in the setup, unless a name was given, and before anything is changed' {
        $set = $script:InitText2.IndexOf('$CredentialSecretName = $platformLogin', [System.StringComparison]::Ordinal)
        $set | Should -BeGreaterThan 0
        $script:InitText2 | Should -Match "\`$platformLogin = Get-PlatformText -Platform \`$newPlatform -Rows \`$script:PlatformRows -Field 'LoginName'"
        $script:InitText2 | Should -Match "\(\`$platformLogin -cne \`$CredentialSecretName\) -and \(-not \`$PSBoundParameters\.ContainsKey\('CredentialSecretName'\)\)"
        $script:InitText2.IndexOf('New-Item -ItemType Directory', [System.StringComparison]::Ordinal) | Should -BeGreaterThan $set
        $script:InitText2.IndexOf('$newDevice.CredentialSecretName = [string]$CredentialSecretName', [System.StringComparison]::Ordinal) | Should -BeGreaterThan $set
    }
}

Describe 'trusting a key without a backup' {
    BeforeAll {
        $script:Menu4 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        $script:Flow = [regex]::Match($script:Menu4, '(?s)function Invoke-TrustFlow \{.*?\r?\n\}\r?\n').Value
    }
    It 'asks after adding a device for the key only, and no longer for a first backup' {
        $script:Menu4 | Should -Not -Match 'Trust its SSH host key and take a first backup now'
        $script:Menu4 | Should -Match 'Invoke-TrustFlow -View \$view -KeyOnly \$true'
    }
    It 'leaves the flow, with -KeyOnly, before the tool is started' {
        $keyOnlyReturn = $script:Flow.IndexOf("Write-Host '  No backup was run. [N] runs a backup;", [System.StringComparison]::Ordinal)
        $run = $script:Flow.IndexOf('& $script:PwshPath -NoProfile -File $script:ToolPath', [System.StringComparison]::Ordinal)
        $keyOnlyReturn | Should -BeGreaterThan 0
        $run | Should -BeGreaterThan $keyOnlyReturn
        $script:Flow | Should -Match "(?s)if \(\`$KeyOnly\) \{\s+Write-Host '  No backup was run[^\r\n]*\r?\n\s+return\s+\}"
        [regex]::Matches($script:Flow, '& \$script:PwshPath').Count | Should -Be 1
    }
    It 'still needs YES typed in capitals before a key is stored, and never replaces a stored key' {
        $script:Flow | Should -Match "Read-Text -Prompt '  Type YES to store this key as trusted'"
        [regex]::Matches($script:Flow, "if \(\`$typed -cne 'YES'\)").Count | Should -Be 2
        $script:Flow | Should -Match 'HOST KEY MISMATCH'
        [regex]::Matches($script:Flow, 'New-SSHTrustedHost ').Count | Should -Be 1
    }
    It 'keeps option T as key plus first backup' {
        $script:Menu4 | Should -Match '(?s)function Invoke-TrustDevice \{.*?Invoke-TrustFlow -View \$view\r?\n\}'
    }
    It 'asks the same question for the first device, right after a finished setup' {
        $script:Menu4 | Should -Match "Back in the menu\. The setup reported no failure\.' -ForegroundColor Green\r?\n\s+\`$script:FirstRunDone = \`$true"
        $script:Menu4 | Should -Match "if \(\`$script:FirstRunDone -and \`$script:PoshSshReady\)"
        $script:Menu4 | Should -Match 'Invoke-TrustFlow -View \$firstView -KeyOnly \$true'
        $script:Menu4 | Should -Match '\$firstViews\.Count -eq 1'
    }
    It 'asks for the vault password up to three times when it is mistyped' {
        $store = [regex]::Match($script:Menu4, '(?s)function Invoke-StoreDeviceLogin \{.*?\r?\n\}\r?\n').Value
        $store | Should -Match 'for \(\$vaultTry = 1; \$vaultTry -le 3; \$vaultTry\+\+\)'
        $store | Should -Match "\(\`$vaultTry -ge 3\) -or \(\`$_\.Exception\.Message -notmatch '\(\?i\)valid password'\)\) \{ throw \}"
    }
}

Describe 'PAN-OS completeness, the file check and the key question' {
    BeforeAll {
        $toolPath = Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'
        $toolAst = [System.Management.Automation.Language.Parser]::ParseFile($toolPath, [ref]$null, [ref]$null)
        foreach ($fn in $toolAst.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in 'Get-BraceBlockShape', 'Get-ErrorHint' }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        $script:Tool5 = [System.IO.File]::ReadAllText($toolPath)
        $script:Menu5 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        $script:Init5 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Initialize-PSCatTools.ps1'))
        $script:Good = "config {`n  mgt-config {`n    users {`n      admin {`n        phash x;`n      }`n    }`n  }`n  devices {`n    localhost.localdomain {`n      deviceconfig {`n      }`n    }`n  }`n}`n"
        $script:Cut = "config {`n  mgt-config {`n    users {`n      admin {`n        phash x;`n"
        function New-TestFolder {
            param([string]$Text)
            $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.txt')
            [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($false))
            return [pscustomobject]@{ Device = 'FW-1'; Folder = 'FW-1'; RenamedTo = ''; RunningPath = $path; StartupPath = ''; LastCheckUtc = $null; StoredUtc = $null }
        }
    }

    Context 'the shape the backup step looks at' {
        It 'takes a text that starts with config { and ends with its closing brace as complete' {
            $shape = Get-BraceBlockShape -Text $script:Good -FirstLine 'config {'
            $shape.Known | Should -BeTrue
            $shape.EndsClosed | Should -BeTrue
            $shape.Balanced | Should -BeTrue
            $shape.Opened | Should -Be $shape.Closed
        }
        It 'takes the same text with Windows line ends and blank lines at the end the same way' {
            $shape = Get-BraceBlockShape -Text (($script:Good -replace "`n", "`r`n") + "`r`n`r`n") -FirstLine 'config {'
            ($shape.Known -and $shape.EndsClosed -and $shape.Balanced) | Should -BeTrue
        }
        It 'sees a capture that was cut off' {
            $shape = Get-BraceBlockShape -Text $script:Cut -FirstLine 'config {'
            $shape.Known | Should -BeTrue
            $shape.EndsClosed | Should -BeFalse
        }
        It 'still sees a cut-off capture when a stray line stands in front of config {' {
            $shape = Get-BraceBlockShape -Text ("Warning: something`n" + $script:Cut) -FirstLine 'config {'
            $shape.Known | Should -BeTrue
            $shape.EndsClosed | Should -BeFalse
            (@((Get-PSCatToolsPanosFileCheck -Text ("Warning: something`n" + $script:Cut)).Problems) -join ' ') | Should -Match 'cut off'
        }
        It 'does not judge another format, or an empty text' {
            (Get-BraceBlockShape -Text "<config version=`"11.1.0`">`n</config>" -FirstLine 'config {').Known | Should -BeFalse
            (Get-BraceBlockShape -Text '' -FirstLine 'config {').Known | Should -BeFalse
            (Get-BraceBlockShape -Text $null -FirstLine 'config {').Known | Should -BeFalse
        }
        It 'judges every text when the platform file names no first line, except an empty one' {
            (Get-BraceBlockShape -Text "system {`n  host-name x;`n}`n").Known | Should -BeTrue
            (Get-BraceBlockShape -Text "system {`n  host-name x;`n}`n").EndsClosed | Should -BeTrue
            (Get-BraceBlockShape -Text "system {`n  host-name x;`n").EndsClosed | Should -BeFalse
            (Get-BraceBlockShape -Text '').Known | Should -BeFalse
        }
        It 'calls a banner line that looks like a block start unbalanced, not cut off' {
            $shape = Get-BraceBlockShape -Text "config {`n  login-banner `"Authorised users only {`n  second line`";`n}`n" -FirstLine 'config {'
            $shape.EndsClosed | Should -BeTrue
            $shape.Balanced | Should -BeFalse
        }
        It 'refuses only the cut-off capture; a brace count that is off, or another format, is logged and stored' {
            $step = [regex]::Match($script:Tool5, '(?s)\$shape = Get-BraceBlockShape -Text \$text -FirstLine \$completeValue.*?elseif \(\$completeType -ceq ''LastLine''\)').Value
            $step.Length | Should -BeGreaterThan 200
            # two wordings of the one refusal (with and without a first line), and nothing else refuses
            [regex]::Matches($step, '\$incomplete = ').Count | Should -Be 2
            $step | Should -Match '(?s)if \(\$shape\.Known -and \(-not \$shape\.EndsClosed\)\) \{\s+if \(\$completeValue\.Length -gt 0\) \{ \$incomplete = '
            [regex]::Matches($step, 'Add-LogEntry ').Count | Should -Be 2
        }
        It 'is one of the functions the worker runspaces get' {
            $script:Tool5 | Should -Match "'Get-RejectedCommandNote', 'Get-BraceBlockShape'"
        }
    }

    Context 'the file check of the offline audit' {
        It 'finds nothing in a clean file' {
            $check = Get-PSCatToolsPanosFileCheck -Text $script:Good
            @($check.Problems).Count | Should -Be 0
            $check.PagerMarkers | Should -Be 0
            $check.ControlCharacters | Should -Be 0
        }
        It 'finds <What>' -ForEach @(
            @{ What = 'a pager marker'; Extra = 'lines 1-39 '; Field = 'PagerMarkers' }
            @{ What = 'a More marker'; Extra = ' --More-- '; Field = 'PagerMarkers' }
            @{ What = 'an escape character'; Extra = ("    x " + [char]27 + "[7m;"); Field = 'ControlCharacters' }
            @{ What = 'a prompt line'; Extra = 'admin@FW-1(active)>'; Field = 'PromptLines' }
            @{ What = 'an echoed command'; Extra = 'admin@FW-1> show config running'; Field = 'EchoedCommands' }
        ) {
            $text = $script:Good -replace "(?m)^  devices \{", ($Extra + "`n  devices {")
            $check = Get-PSCatToolsPanosFileCheck -Text $text
            $check.$Field | Should -Be 1
            @($check.Problems).Count | Should -BeGreaterThan 0
        }
        It 'calls a cut-off file cut off, and never returns a line of the file' {
            $check = Get-PSCatToolsPanosFileCheck -Text $script:Cut
            (@($check.Problems) -join ' ') | Should -Match 'cut off'
            (@($check.Problems) -join ' ') | Should -Not -Match 'phash'
        }
        It 'reports a clean firewall file in the audit with level Low, and a cut-off one with level Medium' {
            $clean = Get-PSCatToolsFolderAudit -Folder (New-TestFolder -Text $script:Good)
            $clean.PanOs | Should -BeTrue
            (@($clean.Findings) | ForEach-Object { $_.Id }) -join ',' | Should -Be 'PANOS'
            @($clean.Findings)[0].Level | Should -Be 'Low'
            @($clean.Findings)[0].Title | Should -Match 'looks complete and clean'
            @($clean.Secrets).Count | Should -Be 0
            $cut = Get-PSCatToolsFolderAudit -Folder (New-TestFolder -Text $script:Cut)
            (@($cut.Findings) | ForEach-Object { $_.Id }) -join ',' | Should -Be 'PANOS,PANOS-FILE'
            (@($cut.Findings) | Where-Object { $_.Id -eq 'PANOS-FILE' }).Level | Should -Be 'Medium'
            @($cut.Findings)[0].Title | Should -Not -Match 'clean'
        }
        It 'leaves a Cisco file alone' {
            $cisco = Get-PSCatToolsFolderAudit -Folder (New-TestFolder -Text "!`nhostname SW-1`n!`nline vty 0 4`n transport input ssh`n!`nend`n")
            $cisco.PanOs | Should -BeFalse
            (@($cisco.Findings) | ForEach-Object { $_.Id }) | Should -Not -Contain 'PANOS-FILE'
        }
    }

    Context 'hints and wording' {
        It 'gives a firewall its own hint for a refused command' {
            # the words are in the platform file (Hints.RejectedCommand) and travel with the device entry
            $platforms = @(Get-PSCatToolsPlatform -ToolRoot (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path)
            $firewallHint = [string]@($platforms | Where-Object Name -eq 'PaloAlto.PANOS')[0].Definition['Hints']['RejectedCommand']
            $switchHint = [string]@($platforms | Where-Object Name -eq 'Cisco.IOS')[0].Definition['Hints']['RejectedCommand']
            Get-ErrorHint -Category 'DeviceError' -Device ([pscustomobject]@{ VendorProfile = 'PaloAlto.PANOS'; RejectedCommandHint = $firewallHint }) | Should -Match 'firewall'
            Get-ErrorHint -Category 'DeviceError' -Device ([pscustomobject]@{ VendorProfile = 'PaloAlto.PANOS'; RejectedCommandHint = $firewallHint }) | Should -Not -Match 'privilege level 15'
            Get-ErrorHint -Category 'DeviceError' -Device ([pscustomobject]@{ VendorProfile = 'Cisco.IOS'; RejectedCommandHint = $switchHint }) | Should -Match 'privilege level 15'
            # a device entry without words of its platform gets plain ones that fit any device
            Get-ErrorHint -Category 'DeviceError' -Device ([pscustomobject]@{ Name = 'x' }) | Should -Be 'The device rejected a command. Check that the command exists in this version of its software (change it per device with ProfileOverrides) and that the account may run it.'
        }
        It 'says device where a firewall may be meant' {
            $script:Tool5 | Should -Match 'device\(s\); one line appears as each one finishes'
            $script:Init5 | Should -Not -Match 'Name of the switch|first switch|press T to check the key'
            $script:Init5 | Should -Match "Read-SetupLine -Prompt 'Name of the device'"
            $script:Menu5 | Should -Not -Match 'switch\(es\)'
        }
    }

    Context 'the key question after adding a device' {
        BeforeAll { $script:Add5 = [regex]::Match($script:Menu5, '(?s)function Invoke-AddDevice \{.*?\r?\n\}\r?\n').Value }
        It 'looks up whether the key is trusted before it asks' {
            $status = $script:Add5.IndexOf('$trustStatus = Get-TrustStatus -View $view', [System.StringComparison]::Ordinal)
            $ask = $script:Add5.IndexOf("Read-YesNo -Prompt '  Trust its SSH host key now (no backup is run)'", [System.StringComparison]::Ordinal)
            $status | Should -BeGreaterThan 0
            $ask | Should -BeGreaterThan $status
        }
        It 'asks only for a key that is not trusted yet, and says so for one that is' {
            $script:Add5 | Should -Match "(?s)if \(\`$trustStatus -ceq 'yes'\) \{\s+Write-Host '  Its SSH host key is already trusted"
            $script:Add5 | Should -Match "(?s)\} elseif \(\`$trustStatus -ceq 'no'\) \{\s+\`$trustNow = Read-YesNo"
            [regex]::Matches($script:Add5, 'Read-YesNo -Prompt ''  Trust its SSH host key').Count | Should -Be 1
        }
        It 'says so when the key cannot be looked up, and counts switched-off devices of the same kind for the suggested login' {
            $script:Add5 | Should -Match "(?s)\} else \{\s+Write-Host '  Whether its SSH host key is trusted could not be looked up"
            $script:Add5 | Should -Match 'if \(\$sameKind\.Count -eq 0\) \{ \$sameKind = @\(\$views \|'
        }
        It 'asks the key question after the setup for one device only; a list with more gets one line' {
            $script:Menu5 | Should -Match '(?s)if \(\$firstViews\.Count -eq 1\) \{.*?Invoke-TrustFlow -View \$firstView -KeyOnly \$true.*?\} elseif \(\$firstViews\.Count -gt 1\) \{'
            [regex]::Matches($script:Menu5, 'Invoke-TrustFlow -View \$firstView').Count | Should -Be 1
        }
        It 'shows the suggested new login as a numbered choice, and still treats it as new' {
            $script:Add5 | Should -Match '\$secretOptions = @\(\$knownSecrets\) \+ @\(\$secretDefault\)'
            $script:Add5 | Should -Match 'Read-SecretName -Known \$secretOptions -Default \$secretDefault'
            $script:Add5 | Should -Match 'Test-NewSecretName -Name \$secret -Known \$knownSecrets\)'
        }
    }
}

Describe 'the setup stores a login under the name the entry uses' {
    BeforeAll { $script:Init6 = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Initialize-PSCatTools.ps1')) }
    It 'takes the login name and the platform from an entry that is already on the list, unless a name was given' {
        $block = [regex]::Match($script:Init6, '(?s)\$targetNode = @\(@\(Get-Prop -Object \$inventory.*?\r?\n            \}\r?\n        \}\r?\n').Value
        $block.Length | Should -BeGreaterThan 900
        $block | Should -Match "\`$loginPlatform = \[string\]\(Get-Prop -Object \`$targetNode -Name 'VendorProfile'\)"
        $block | Should -Match "if \(-not \`$PSBoundParameters\.ContainsKey\('CredentialSecretName'\)\)"
        $block | Should -Match '\$CredentialSecretName = \$entrySecret'
        $block | Should -Match "\`$platformLogin = Get-PlatformText -Platform \`$loginPlatform -Rows \`$script:PlatformRows -Field 'LoginName'"
        $block | Should -Match '(?s)if \(\(\$platformLogin\.Length -gt 0\) -and \(\$platformLogin -cne \$CredentialSecretName\)\) \{\s+\$CredentialSecretName = \$platformLogin'
    }
    It 'decides the name before the plan and before the first change' {
        $decide = $script:Init6.IndexOf('$CredentialSecretName = $entrySecret', [System.StringComparison]::Ordinal)
        $plan = $script:Init6.IndexOf('$configPlans = [System.Collections.Generic.List[object]]::new()', [System.StringComparison]::Ordinal)
        $decide | Should -BeGreaterThan 0
        $plan | Should -BeGreaterThan $decide
        $script:Init6.IndexOf('New-Item -ItemType Directory', [System.StringComparison]::Ordinal) | Should -BeGreaterThan $plan
    }
    It 'does not promise a later question for the Cisco login when the firewall login already has that name' {
        $script:Init6 | Should -Not -Match 'The menu asks for the login of your Cisco switches when you add the first one'
        $script:Init6 | Should -Match '(?s)if \(\$sharedWith\.Count -gt 0\) \{\s+Write-Say \("  Note: the menu suggests that same name for devices of another kind'
    }
    It 'words the login prompt by the platform of that device' {
        $script:Init6 | Should -Match "\`$loginNote = Get-PlatformText -Platform \`$loginPlatform -Rows \`$script:PlatformRows -Field 'LoginNote'"
        $script:Init6 | Should -Match "Write-Say \('  ' \+ \`$loginNote\) 'Yellow'"
        $script:Init6 | Should -Match '\$loginPlatform = \$newPlatform'
    }
}

Describe 'menu: yes/no answers, device numbers and reading the list' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
        Mock Write-Host { }
        $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
        $script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'
        function Set-Answer { param([AllowNull()][object[]]$Answer) $script:Answers = [System.Collections.Generic.Queue[object]]::new(); foreach ($a in @($Answer)) { $script:Answers.Enqueue($a) }; $script:InputEnded = $false }
        Mock Read-Host { if ($script:Answers.Count -eq 0) { return $null }; return $script:Answers.Dequeue() }
        $script:Views = @([pscustomobject]@{ Index = 1; Name = 'SW-A' }, [pscustomobject]@{ Index = 2; Name = 'FW-b' }, [pscustomobject]@{ Index = 3; Name = '1' })
    }

    Context 'Read-YesNo' {
        It 'asks again after <First> and then takes <Second> as <Expected> (default yes)' -ForEach @(
            @{ First = 'yy'; Second = 'y'; Expected = $true }
            @{ First = 'ys'; Second = 'n'; Expected = $false }
            @{ First = 'true'; Second = 'yes'; Expected = $true }
            @{ First = '1'; Second = 'no'; Expected = $false }
        ) {
            Set-Answer -Answer @($First, $Second)
            Read-YesNo -Prompt 'q' -Default $true | Should -Be $Expected
            $script:Answers.Count | Should -Be 0
        }
        It 'takes Enter as the default, and y / n in any letter case' {
            Set-Answer -Answer @(''); Read-YesNo -Prompt 'q' -Default $true | Should -BeTrue
            Set-Answer -Answer @(''); Read-YesNo -Prompt 'q' -Default $false | Should -BeFalse
            Set-Answer -Answer @('Y'); Read-YesNo -Prompt 'q' -Default $false | Should -BeTrue
            Set-Answer -Answer @('NO'); Read-YesNo -Prompt 'q' -Default $true | Should -BeFalse
        }
        It 'takes five unusable answers as no, whatever the default' {
            Set-Answer -Answer @('a', 'b', 'c', 'd', 'e', 'y'); Read-YesNo -Prompt 'q' -Default $true | Should -BeFalse
            $script:Answers.Count | Should -Be 1
        }
        It 'takes the default when the input has ended' {
            Set-Answer -Answer @(); Read-YesNo -Prompt 'q' -Default $false | Should -BeFalse
        }
    }

    Context 'Resolve-DeviceInput' {
        It 'finds <Text> as <Expected>' -ForEach @(
            @{ Text = 'SW-A'; Expected = 'SW-A' }
            @{ Text = 'sw-a'; Expected = 'SW-A' }
            @{ Text = 'fw-B'; Expected = 'FW-b' }
            @{ Text = '2'; Expected = 'FW-b' }
            @{ Text = '1'; Expected = '1' }
            @{ Text = '3'; Expected = '1' }
            @{ Text = '4'; Expected = '' }
            @{ Text = '0'; Expected = '' }
            @{ Text = 'SW-B'; Expected = '' }
            @{ Text = ''; Expected = '' }
        ) {
            Resolve-DeviceInput -Views $script:Views -Text $Text | Should -BeExactly $Expected
        }
        It 'finds nothing in an empty list' {
            Resolve-DeviceInput -Views @() -Text 'SW-A' | Should -Be ''
            Resolve-DeviceInput -Views $null -Text '1' | Should -Be ''
        }
        It 'is what [N] and [X] use, and both stop at a number or name that is not on the list' {
            [regex]::Matches($script:MenuText, 'Resolve-DeviceInput -Views @\(\$State\.Views\) -Text \$deviceName').Count | Should -Be 2
            [regex]::Matches($script:MenuText, "No device on the list has the number or the name '\{0\}'\.").Count | Should -Be 2
            $script:MenuText | Should -Match 'Invoke-OneOffCommand -State \$state'
        }
    }

    Context 'the device name question' {
        It 'refuses the name of the report folder and asks again' {
            Set-Answer -Answer @('Reports', 'reports', 'SW-OK')
            Read-DeviceName | Should -BeExactly 'SW-OK'
        }
    }

    Context 'inventory.json is read strictly before it may be rewritten' {
        BeforeAll {
            $script:ConfigDir = Join-Path $TestDrive 'cfg'
            [void](New-Item -ItemType Directory -Path $script:ConfigDir)
            $script:InventoryPath = Join-Path $script:ConfigDir 'inventory.json'
            $script:GoodJson = '{"Groups":[{"Name":"G","Devices":["SW-A"]}],"Devices":[{"Name":"SW-A","Address":"192.0.2.1","VendorProfile":"Cisco.IOS","Port":22,"CredentialSecretName":"C","EnableSecretName":"","Enabled":true,"ProfileOverrides":{}}]}'
        }
        It 'reads a list that is valid UTF-8' {
            [System.IO.File]::WriteAllText($script:InventoryPath, $script:GoodJson, [System.Text.UTF8Encoding]::new($false))
            @((Read-InventoryState).Views).Count | Should -Be 1
        }
        It 'refuses a list with bytes that are not UTF-8 (a file saved in another encoding)' {
            $bytes = [System.Text.Encoding]::Latin1.GetBytes($script:GoodJson.Replace('"Name":"G"', '"Name":"G","Note":"B' + [char]0xFC + 'ro"'))
            [System.IO.File]::WriteAllBytes($script:InventoryPath, $bytes)
            { Read-InventoryState } | Should -Throw -ExpectedMessage 'inventory.json cannot be edited: it holds bytes that are not valid in its encoding*It was not changed.'
            [System.IO.File]::ReadAllBytes($script:InventoryPath).Length | Should -Be $bytes.Length
        }
        It 'writes through a link at every place that saves a file, so that the link stays a link' {
            $script:MenuText | Should -Match '(?s)if \(\$null -ne \[System\.IO\.FileInfo\]::new\(\$script:InventoryPath\)\.LinkTarget\) \{.{0,400}?\[System\.IO\.File\]::WriteAllText\(\$script:InventoryPath, \$json, \$script:Utf8NoBom\)'
            $script:MenuText | Should -Match '(?s)if \(\$null -ne \[System\.IO\.FileInfo\]::new\(\$settingsPath\)\.LinkTarget\) \{.{0,400}?\[System\.IO\.File\]::WriteAllBytes\(\$settingsPath, \$newBytes\)'
            # a write through a link that fails names the copy that was saved just before it
            ([regex]::Matches($script:MenuText, "catch \{ throw \('(?:inventory|settings)\.json is a link and was written in place; that write failed \(\{0\}\)\. The file may be incomplete\. Restore it from \{1\}\.' -f \`$_\.Exception\.Message, \`$backupPath\) \}")).Count | Should -Be 3
        }
        It 'still reads a list that was saved as UTF-16 with its mark' {
            [System.IO.File]::WriteAllBytes($script:InventoryPath, ([byte[]](0xFF, 0xFE) + [System.Text.UnicodeEncoding]::new($false, $false).GetBytes($script:GoodJson)))
            @((Read-InventoryState).Views).Count | Should -Be 1
        }
    }

    Context 'the health check' {
        It 'goes on when status.json is damaged, and says what to do' {
            $script:MenuText | Should -Match '(?s)\$statusDoc = \$null\s+try \{ \$statusDoc = Get-Content -LiteralPath \(\[System\.IO\.Path\]::Combine\(\$logRoot, ''status\.json''\)\)[^\r\n]*-ErrorAction Stop \| ConvertFrom-Json -DateKind String -ErrorAction Stop \} catch \{ \$statusDoc = \$null \}'
            $script:MenuText | Should -Match 'status\.json could not be read \(it is cut off or damaged\)'
            # the category for a pattern from the settings that did not finish has its own advice in [S]
            $script:MenuText | Should -Match "'Pattern' \{ 'A pattern in settings\.json \(DiffIgnorePatterns\) took too long on one line"
            # a file that is valid JSON but not what the tool writes (a bare number, or text as the exit code) counts as damaged too
            $script:MenuText | Should -Match "if \(\(\`$statusDoc -isnot \[pscustomobject\]\) -or \(-not \[int\]::TryParse\(\[string\]\(Get-Prop -Object \`$statusDoc -Name 'ExitCode'\), \[ref\]\`$exitNumber\)\)\) \{ \`$statusDoc = \`$null \}"
        }
        It 'does not end its advice with an empty quotation of the pre-flight' {
            $script:MenuText | Should -Match "else \{ 'The reason is in the FATAL message printed above this table\.' \}"
        }
    }
}
