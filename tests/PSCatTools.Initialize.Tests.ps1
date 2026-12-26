# PSCatTools unit tests (Pester) for the checks and questions of Initialize-PSCatTools.ps1 (first-time setup, part 2). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded from the script, through the AST: the script's own code never runs, nothing is installed
# and nothing is changed. Read-Host is mocked.

BeforeAll {
    $script:SetupPath = (Resolve-Path (Join-Path $PSScriptRoot '../src/Initialize-PSCatTools.ps1')).Path
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $false)
    foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }
    Set-StrictMode -Version 3.0
    $script:SetupText = [System.IO.File]::ReadAllText($script:SetupPath)
    # the platforms the setup offers: read from the platform files, as the script does after it has imported the module
    Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
    $script:PlatformRows = @(Get-PSCatToolsPlatformSummary -ToolRoot (Join-Path $PSScriptRoot '../src') | Where-Object { $_.Usable })
}

Describe 'first-time setup, part 2: choosing the entry for the first device' {
    BeforeAll { $script:Names = [string[]]@('SAMPLE-IOS-1', 'SAMPLE-IOSXE-1', 'SAMPLE-NXOS-1') }

    It 'takes <Answer> as <Expected>' -ForEach @(
        @{ Answer = '1'; Expected = 'SAMPLE-IOS-1' }
        @{ Answer = '3'; Expected = 'SAMPLE-NXOS-1' }
        @{ Answer = ' 2 '; Expected = 'SAMPLE-IOSXE-1' }
        @{ Answer = 'SAMPLE-IOSXE-1'; Expected = 'SAMPLE-IOSXE-1' }
        @{ Answer = 'sample-nxos-1'; Expected = 'SAMPLE-NXOS-1' }
    ) {
        Resolve-EntryChoice -Name $script:Names -Answer $Answer | Should -BeExactly $Expected
    }

    It 'takes <Answer> as no choice' -ForEach @(
        @{ Answer = '' }
        @{ Answer = '   ' }
        @{ Answer = '0' }
        @{ Answer = '4' }
        @{ Answer = '-1' }
        @{ Answer = '+1' }
        @{ Answer = '1.0' }
        @{ Answer = '1 2' }
        @{ Answer = 'SAMPLE' }
        @{ Answer = 'SAMPLE-IOS-1 ; reload' }
        @{ Answer = '99999999999999999999' }
    ) {
        Resolve-EntryChoice -Name $script:Names -Answer $Answer | Should -BeExactly ''
    }

    It 'lets a name win over a number' {
        Resolve-EntryChoice -Name ([string[]]@('2', 'core')) -Answer '2' | Should -BeExactly '2'
        Resolve-EntryChoice -Name ([string[]]@('core', '1')) -Answer '1' | Should -BeExactly '1'
    }

    It 'finds nothing in an empty list' {
        Resolve-EntryChoice -Name ([string[]]@()) -Answer '1' | Should -BeExactly ''
    }
}

Describe 'first-time setup, part 2: the address that is typed in' {
    It 'accepts <Value>' -ForEach @(
        @{ Value = '192.0.2.11' }
        @{ Value = 'sw-floor2' }
        @{ Value = 'sw1.example.net' }
        @{ Value = '1' }
    ) {
        Test-DeviceAddressText -Value $Value | Should -BeTrue
    }

    It 'refuses <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = '<DEVICE_ADDRESS>' }
        @{ Value = '192.0.2.11 ; reload' }
        @{ Value = '-sw1' }
        @{ Value = '.sw1' }
        @{ Value = '2001:db8::1' }
        @{ Value = 'sw 1' }
        @{ Value = "sw1`n" }
        @{ Value = 'sw_1' }
    ) {
        Test-DeviceAddressText -Value $Value | Should -BeFalse
    }

    It 'refuses nothing at all' {
        Test-DeviceAddressText -Value $null | Should -BeFalse
    }

    It 'uses the same rules as the two parameters' {
        [regex]::Matches($script:SetupText, [regex]::Escape("'^[A-Za-z0-9][A-Za-z0-9.\-]{0,252}\z'")).Count | Should -Be 2
        [regex]::Matches($script:SetupText, [regex]::Escape("'^[A-Za-z0-9_][A-Za-z0-9._\-]{0,63}\z'")).Count | Should -Be 2
    }

    It 'knows a usable entry name from an unusable one' {
        Test-DeviceNameText -Value 'SAMPLE-IOS-1' | Should -BeTrue
        Test-DeviceNameText -Value '_lab.sw-1' | Should -BeTrue
        Test-DeviceNameText -Value 'bad name' | Should -BeFalse
        Test-DeviceNameText -Value '' | Should -BeFalse
        Test-DeviceNameText -Value ('a' * 65) | Should -BeFalse
    }
}

Describe 'first-time setup, part 2: a question about the switch that gets no answer' {
    BeforeEach { $script:StoppedAtQuestion = $false }

    It 'goes on when something was typed' {
        { Assert-SetupReply -Reply ([pscustomobject]@{ Asked = $true; Text = '1' }) -Missing 'The entry' } | Should -Not -Throw
        $script:StoppedAtQuestion | Should -BeFalse
    }

    It 'stops, and marks the stop, after Enter' {
        { Assert-SetupReply -Reply ([pscustomobject]@{ Asked = $true; Text = '' }) -Missing 'The entry' } | Should -Throw -ExpectedMessage 'The entry was not entered*This script changed nothing.'
        $script:StoppedAtQuestion | Should -BeTrue
    }

    It 'stops, and marks the stop, when the session cannot ask' {
        { Assert-SetupReply -Reply ([pscustomobject]@{ Asked = $false; Text = '' }) -Missing 'The entry' } | Should -Throw -ExpectedMessage '*cannot ask a question*This script changed nothing.'
        $script:StoppedAtQuestion | Should -BeTrue
    }

    It 'stops when there is no reply object at all' {
        { Assert-SetupReply -Reply $null -Missing 'The entry' } | Should -Throw
        $script:StoppedAtQuestion | Should -BeTrue
    }

    It 'reads a typed line trimmed, and says when it cannot ask' {
        Mock Read-Host { return '  SAMPLE-IOS-1  ' }
        $reply = Read-SetupLine -Prompt 'test'
        $reply.Asked | Should -BeTrue
        $reply.Text | Should -BeExactly 'SAMPLE-IOS-1'
        Mock Read-Host { throw 'PowerShell is in NonInteractive mode.' }
        $reply = Read-SetupLine -Prompt 'test'
        $reply.Asked | Should -BeFalse
        $reply.Text | Should -BeExactly ''
    }
}

Describe 'first-time setup, part 2: an address typed at the question' {
    It 'takes <Value>' -ForEach @(
        @{ Value = '192.0.2.11' }
        @{ Value = '0.0.0.0' }
        @{ Value = '255.255.255.255' }
        @{ Value = 'sw-floor2' }
        @{ Value = 'sw1.example.net' }
        @{ Value = 'sw1.example.net.' }
        @{ Value = '10a' }
        @{ Value = 'node' }
        @{ Value = 'stopper' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Be ''
    }

    It 'refuses <Value> as a word that answers another question' -ForEach @(
        @{ Value = 'y' }
        @{ Value = 'YES' }
        @{ Value = 'n' }
        @{ Value = 'No' }
        @{ Value = 'q' }
        @{ Value = 'quit' }
        @{ Value = 'exit' }
        @{ Value = 'stop' }
        @{ Value = 'cancel' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'another question'
    }

    It 'refuses <Value> as an incomplete or impossible IPv4 address' -ForEach @(
        @{ Value = '2' }
        @{ Value = '10' }
        @{ Value = '10.1.1' }
        @{ Value = '10.1.1.1.1' }
        @{ Value = '10.1.1.256' }
        @{ Value = '10.1.1.' }
        @{ Value = '10..1.1' }
        @{ Value = '010.1.1.1' }
        @{ Value = '10.1.1.1.' }
        @{ Value = '1234.1.1.1' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'four numbers'
    }

    It 'refuses <Value> by the rule of the parameter' -ForEach @(
        @{ Value = '' }
        @{ Value = '<DEVICE_ADDRESS>' }
        @{ Value = '192.0.2.11 ; reload' }
        @{ Value = '2001:db8::1' }
        @{ Value = 'sw_1' }
        @{ Value = '.5' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'not an IPv4 address or a host name'
    }

    It 'refuses nothing at all' {
        Get-TypedAddressProblem -Text $null | Should -Not -Be ''
    }

    It 'refuses <Value>, a word with a dot behind it' -ForEach @(
        @{ Value = 'y.' }
        @{ Value = 'no.' }
        @{ Value = 'stop.' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'another question'
    }

    It 'refuses <Value>, which starts like an IPv4 address and is not one' -ForEach @(
        @{ Value = '10.1.1.1O' }
        @{ Value = '10.1.1.1-' }
        @{ Value = '10.1.1.l' }
        @{ Value = '1.2.3.example' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'four numbers'
    }

    It 'refuses <Value> for a part between the dots' -ForEach @(
        @{ Value = 'a..b' }
        @{ Value = 'sw1-.example.net' }
        @{ Value = 'sw1.-example.net' }
        @{ Value = 'sw1-' }
        @{ Value = 'sw1..' }
    ) {
        Get-TypedAddressProblem -Text $Value | Should -Match 'part between the dots'
    }

    It 'says how a refused real name can still be given' {
        Get-TypedAddressProblem -Text 'stop' | Should -Match '-DeviceAddress'
        Get-TypedAddressProblem -Text '10.1.1' | Should -Match '-DeviceAddress'
        Get-TypedAddressProblem -Text 'a..b' | Should -Match '-DeviceAddress'
    }
}

Describe 'first-time setup, part 2: an address that is already in the entry' {
    It 'accepts <Value>, as the tool does' -ForEach @(
        @{ Value = '192.0.2.20' }
        @{ Value = 'sw_1' }
        @{ Value = 'sw1.example.net' }
        @{ Value = '2001:db8::1' }
        @{ Value = '10.1.1' }
    ) {
        Test-ToolAddressText -Value $Value | Should -BeTrue
    }

    It 'refuses <Value>, as the tool does' -ForEach @(
        @{ Value = '' }
        @{ Value = '<DEVICE-ADDRESS>' }
        @{ Value = ' <DEVICE_ADDRESS>' }
        @{ Value = 'bad address!' }
        @{ Value = '192.0.2.1 ' }
        @{ Value = "sw1`n" }
    ) {
        Test-ToolAddressText -Value $Value | Should -BeFalse
    }

    It 'uses the very pattern that the tool and the device menu use' {
        $pattern = "'^[A-Za-z0-9][A-Za-z0-9._:\[\]%-]*\z'"
        $toolText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        $menuText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        [regex]::Matches($script:SetupText, [regex]::Escape($pattern)).Count | Should -Be 1
        [regex]::Matches($toolText, [regex]::Escape($pattern)).Count | Should -BeGreaterThan 0
        [regex]::Matches($menuText, [regex]::Escape($pattern)).Count | Should -BeGreaterThan 0
    }
}

Describe 'first-time setup, part 2: the entries of inventory.json' {
    It 'lists the entries in file order with what their address is' {
        $inventory = ConvertFrom-Json -InputObject '{"Devices":[{"Name":"A","VendorProfile":"Cisco.IOS","Address":"<DEVICE_ADDRESS>","Enabled":true},{"Name":"B","VendorProfile":"Cisco.NXOS","Address":"192.0.2.20","Enabled":false},{"Name":"C","Address":""},{"Name":"D"},{"Name":"E","Address":"   "},{"Name":"F","Address":null}]}'
        $views = @(Get-InventoryEntryView -Inventory $inventory)
        $views.Count | Should -Be 6
        ($views | ForEach-Object { $_.Name }) -join ',' | Should -Be 'A,B,C,D,E,F'
        ($views | ForEach-Object { $_.AddressState }) -join ',' | Should -Be 'Placeholder,Set,Empty,Missing,Empty,Empty'
        ($views | ForEach-Object { [string]$_.Enabled }) -join ',' | Should -Be 'True,False,True,True,True,True'
        $views[0].Platform | Should -Be 'Cisco.IOS'
        $views[1].Address | Should -Be '192.0.2.20'
        $views[3].Platform | Should -Be ''
    }

    It 'gives no rows for <Json>' -ForEach @(
        @{ Json = '{}' }
        @{ Json = '{"Devices":null}' }
        @{ Json = '{"Devices":[]}' }
        @{ Json = '{"Devices":[null]}' }
    ) {
        @(Get-InventoryEntryView -Inventory (ConvertFrom-Json -InputObject $Json)).Count | Should -Be 0
    }

    It 'gives no rows when there is no inventory at all' {
        @(Get-InventoryEntryView -Inventory $null).Count | Should -Be 0
    }

    It 'takes a single entry that is not in a list' {
        $views = @(Get-InventoryEntryView -Inventory (ConvertFrom-Json -InputObject '{"Devices":{"Name":"ONLY","Address":"<DEVICE_ADDRESS>"}}'))
        $views.Count | Should -Be 1
        $views[0].Name | Should -Be 'ONLY'
    }

    It 'treats Enabled as on unless it is exactly false' {
        $views = @(Get-InventoryEntryView -Inventory (ConvertFrom-Json -InputObject '{"Devices":[{"Name":"A","Enabled":"false"},{"Name":"B","Enabled":false},{"Name":"C","Enabled":0}]}'))
        ($views | ForEach-Object { [string]$_.Enabled }) -join ',' | Should -Be 'True,False,True'
    }

    It 'accepts a usable list' {
        $views = @([pscustomobject]@{ Name = 'A' }, [pscustomobject]@{ Name = 'B' })
        Get-EntryListProblem -View $views | Should -Be ''
    }

    It 'accepts an empty list: then the setup creates the first device' {
        Get-EntryListProblem -View @() | Should -Be ''
    }

    It 'refuses an entry without a name, and says which one' {
        $views = @([pscustomobject]@{ Name = 'A' }, [pscustomobject]@{ Name = ' ' })
        Get-EntryListProblem -View $views | Should -Match 'entry number 2 .* has no Name'
    }

    It 'refuses two entries with the same name, whatever the letter case' {
        $views = @([pscustomobject]@{ Name = 'Core-1' }, [pscustomobject]@{ Name = 'B' }, [pscustomobject]@{ Name = 'CORE-1' })
        Get-EntryListProblem -View $views | Should -Match "more than one device entry named 'CORE-1'"
    }

    It 'shows <State> (enabled <Enabled>) as <Expected>' -ForEach @(
        @{ State = 'Placeholder'; Enabled = $true; Address = '<DEVICE_ADDRESS>'; Expected = '(no address yet)' }
        @{ State = 'Placeholder'; Enabled = $false; Address = '<DEVICE_ADDRESS>'; Expected = '(no address yet)  (off)' }
        @{ State = 'Set'; Enabled = $true; Address = '192.0.2.20'; Expected = '192.0.2.20' }
        @{ State = 'Set'; Enabled = $false; Address = '192.0.2.20'; Expected = '192.0.2.20  (off)' }
        @{ State = 'Empty'; Enabled = $true; Address = ''; Expected = '(no Address value: this setup cannot fill it)' }
        @{ State = 'Missing'; Enabled = $true; Address = ''; Expected = '(no Address value: this setup cannot fill it)' }
    ) {
        Format-EntryNote -View ([pscustomobject]@{ Address = $Address; AddressState = $State; Enabled = $Enabled }) | Should -Be $Expected
    }
}

Describe 'first-time setup, part 2: what is done about the address of the chosen entry' {
    It 'decides <Expected> for state <State> and given address <Given>' -ForEach @(
        @{ State = 'Placeholder'; Given = ''; Expected = 'Ask' }
        @{ State = 'Placeholder'; Given = '192.0.2.30'; Expected = 'UseGiven' }
        @{ State = 'Set'; Given = ''; Expected = 'Keep' }
        @{ State = 'Set'; Given = '192.0.2.30'; Expected = 'UseGiven' }
        @{ State = 'Empty'; Given = ''; Expected = 'Stop' }
        @{ State = 'Empty'; Given = '192.0.2.30'; Expected = 'Stop' }
        @{ State = 'Missing'; Given = ''; Expected = 'Stop' }
        @{ State = 'Missing'; Given = '192.0.2.30'; Expected = 'Stop' }
        @{ State = ''; Given = ''; Expected = 'Stop' }
        @{ State = 'placeholder'; Given = ''; Expected = 'Stop' }
        @{ State = 'SomethingNew'; Given = '192.0.2.30'; Expected = 'Stop' }
    ) {
        Get-EntryAddressDecision -AddressState $State -GivenAddress $Given | Should -Be $Expected
    }

    It 'asks when no address was given at all' {
        Get-EntryAddressDecision -AddressState 'Placeholder' -GivenAddress $null | Should -Be 'Ask'
    }

    It 'names the entry and the remedy when it has to stop' {
        $text = Get-EntryAddressStopText -Name 'SAMPLE-IOS-1'
        $text | Should -Match "'SAMPLE-IOS-1'"
        $text | Should -Match '<DEVICE_ADDRESS>'
        $text | Should -Match 'changed nothing'
    }

    It 'stops the setup for an entry it cannot fill, in front of the address question' {
        $stop = $script:SetupText.IndexOf("if (`$addressDecision -eq 'Stop') { throw", [System.StringComparison]::Ordinal)
        $address = $script:SetupText.LastIndexOf('Read-SetupLine -Prompt ("IP address or host name of the device for', [System.StringComparison]::Ordinal)
        $stop | Should -BeGreaterThan 0
        $address | Should -BeGreaterThan $stop
    }
}

Describe 'first-time setup, part 2: a question that gets no usable answer in the allowed tries' {
    BeforeEach { $script:StoppedAtQuestion = $false }

    It 'goes on when an answer was found' {
        { Assert-SetupAnswerFound -Answer 'SAMPLE-IOS-1' -What 'The entry' -Tries 5 } | Should -Not -Throw
        $script:StoppedAtQuestion | Should -BeFalse
    }

    It 'stops, marks the stop and says how many tries there were' {
        { Assert-SetupAnswerFound -Answer '' -What 'The entry' -Tries 5 } | Should -Throw -ExpectedMessage 'The entry: no usable answer in 5 tries*changed nothing*'
        $script:StoppedAtQuestion | Should -BeTrue
    }

    It 'gives up after the same number of tries at every question' {
        [regex]::Matches($script:SetupText, [regex]::Escape('($try -le $maxTries)')).Count | Should -Be 7
        [regex]::Matches($script:SetupText, [regex]::Escape('-Tries $maxTries')).Count | Should -Be 7
        $script:SetupText | Should -Match '\$maxTries = 5'
    }
}

Describe 'first-time setup, part 2: nothing is changed before the questions' {
    BeforeAll {
        function Find-At { param([string]$Text) return $script:SetupText.IndexOf($Text, [System.StringComparison]::Ordinal) }
        $script:FirstChange = Find-At 'New-Item -ItemType Directory'
    }

    It 'installs nothing and looks nothing up' {
        foreach ($word in 'Install-PSResource', 'Find-PSResource', 'Install-Module', 'Save-PSResource', 'Update-PSResource') {
            $script:SetupText.Contains($word) | Should -BeFalse -Because $word
        }
    }

    It 'stops when a module is missing, in front of every question and every change' {
        $stop = Find-At 'if ($missingModules.Count -gt 0) { throw "Missing module(s):'
        $which = Find-At "Read-SetupLine -Prompt 'Number or name of the entry'"
        $stop | Should -BeGreaterThan 0
        $which | Should -BeGreaterThan $stop
        $script:FirstChange | Should -BeGreaterThan $which
    }

    It 'reads the two JSON files, refuses unusable entries, asks about the switch and plans the edits before the first change' {
        $order = @(
            (Find-At '$settings = ConvertFrom-Json -InputObject $settingsText'),
            (Find-At '$inventory = ConvertFrom-Json -InputObject $inventoryText'),
            (Find-At 'Get-EntryListProblem -View $entryViews'),
            (Find-At "(Get-EntryAddressDecision -AddressState `$givenView.AddressState -GivenAddress `$DeviceAddress) -eq 'Stop') { throw (Get-EntryAddressStopText"),
            (Find-At "Read-SetupLine -Prompt 'Number or name of the entry'"),
            ($script:SetupText.LastIndexOf('Read-SetupLine -Prompt ("IP address or host name of the device for', [System.StringComparison]::Ordinal)),
            (Find-At '$configPlans = [System.Collections.Generic.List[object]]::new()'),
            $script:FirstChange
        )
        $order[0] | Should -BeGreaterThan 0
        for ($i = 1; $i -lt $order.Count; $i++) { $order[$i] | Should -BeGreaterThan $order[$i - 1] -Because "position $i" }
        [regex]::Matches($script:SetupText, [regex]::Escape('ConvertFrom-Json -InputObject $settingsText')).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape('ConvertFrom-Json -InputObject $inventoryText')).Count | Should -Be 1
    }

    It 'makes every other change after the first one' {
        foreach ($change in 'Register-SecretVault -Name', 'Set-Secret -Name', 'Write-JsonEditPlan -Plan') {
            (Find-At $change) | Should -BeGreaterThan $script:FirstChange -Because $change
        }
    }

    It 'can be started without any parameter' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
        @($ast.ParamBlock.Parameters | Where-Object { @($_.Attributes | Where-Object { ($_ -is [System.Management.Automation.Language.AttributeAst]) -and ($_.Extent.Text -match 'Mandatory') }).Count -gt 0 }).Count | Should -Be 0
    }

    It 'never assigns to a parameter that carries a validation rule' {
        $body = $script:SetupText.Substring($script:SetupText.IndexOf('Set-StrictMode -Version Latest', [System.StringComparison]::Ordinal))
        [regex]::Matches($body, '\$DeviceName\s*=[^=]').Count | Should -Be 0
        [regex]::Matches($body, '\$DeviceAddress\s*=[^=]').Count | Should -Be 0
    }

    It 'holds a typed address to the stricter rule, and an address that is already there to the rule of the tool' {
        # two places ask for an address (a new first device, and an entry of an existing list); both use the stricter rule
        [regex]::Matches($script:SetupText, [regex]::Escape('Get-TypedAddressProblem -Text $reply.Text')).Count | Should -Be 2
        [regex]::Matches($script:SetupText, [regex]::Escape('= Read-SetupLine -Prompt ("IP address or host name of the device for')).Count | Should -Be 2
        [regex]::Matches($script:SetupText, [regex]::Escape('Test-DeviceAddressText -Value')).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape('if (-not (Test-ToolAddressText -Value $targetView.Address)) { throw')).Count | Should -Be 1
    }

    It 'keeps the lines that carry the answers into the plan' {
        [regex]::Matches($script:SetupText, [regex]::Escape('$targetAddress = $targetView.Address')).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape('$targetAddress = $chosenAddress')).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape("@{ Name = 'Address'; New = `$targetAddress }")).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape("-eq `$targetName) { `$targetIndex = `$i }")).Count | Should -Be 1
        [regex]::Matches($script:SetupText, [regex]::Escape("Account for device '`$nameAfter' (`$entryAddressAfter). It is stored in vault")).Count | Should -Be 1
    }

    It 'warns about a chosen entry that is switched off, before the first change' {
        $warn = [regex]::Match($script:SetupText, "if \(\`$targetView\.Enabled -ne \`$true\) \{\s+Add-Step -Step 'Prerequisites' -Item 'First device' -Result 'WARN'")
        $warn.Success | Should -BeTrue
        $warn.Index | Should -BeLessThan $script:FirstChange
    }
}

Describe 'first-time setup, part 2: what the screen shows and what only the log gets' {
    It 'shows a <Result> row' -ForEach @(@{ Result = 'DONE' }, @{ Result = 'WOULD' }, @{ Result = 'WARN' }, @{ Result = 'FAIL' }) {
        Test-StepShown -Step 'Folders' -Item 'x' -Result $Result | Should -BeTrue
    }

    It 'keeps a <Result> row for the log only' -ForEach @(@{ Result = 'INFO' }, @{ Result = 'SKIP' }) {
        Test-StepShown -Step 'Prerequisites' -Item 'Files' -Result $Result | Should -BeFalse
        Test-StepShown -Step 'Config' -Item 'settings.json' -Result $Result | Should -BeFalse
    }

    It 'shows what one of the four steps left as it was, so that no step is silent' {
        foreach ($step in 'Folders', 'Vault', 'Credential') { Test-StepShown -Step $step -Item 'x' -Result 'SKIP' | Should -BeTrue }
        Test-StepShown -Step 'Folders' -Item 'x' -Result 'INFO' | Should -BeFalse
    }

    It 'shows which switch was chosen and with which address, and that other vaults share the store' {
        Test-StepShown -Step 'Prerequisites' -Item 'First device' -Result 'INFO' | Should -BeTrue
        Test-StepShown -Step 'Vault' -Item 'Other SecretStore vaults' -Result 'INFO' | Should -BeTrue
    }

    It 'says so when the last step has nothing to write' {
        $script:SetupText | Should -Match "if \(\`$configPlans\.Count -eq 0\) \{ Write-Say '  \[nothing to do\]"
    }

    It 'always shows why the setup stopped at a question, and the reminder to record the vault password' {
        Test-StepShown -Step 'Question' -Item 'Setup stopped' -Result 'INFO' | Should -BeTrue
        Test-StepShown -Step 'Credential' -Item 'SecretStore password' -Result 'INFO' | Should -BeTrue
    }

    It 'shows the planned values under -WhatIf only' {
        Test-StepShown -Step 'Config' -Item 'settings.json' -Result 'INFO' -PlanMode $true | Should -BeTrue
        Test-StepShown -Step 'Prerequisites' -Item 'Files' -Result 'INFO' -PlanMode $true | Should -BeFalse
        Test-StepShown -Step 'Config' -Item 'x' -Result 'SKIP' -PlanMode $true | Should -BeFalse
    }

    It 'writes every row to the log and prints a row only through the one test' {
        $script:SetupText | Should -Match "Write-SetupLog -Text \('\{0\} \| \{1\} \| \{2\}' -f \`$Step, \`$Item, \`$Detail\) -Kind \`$Result"
        [regex]::Matches($script:SetupText, 'Format-Table').Count | Should -Be 1
        $script:SetupText | Should -Match 'Write-SetupLog -Text \(\$script:Rows \| Format-Table'
    }

    It 'writes its log into a file, with the time in front of each line' {
        $script:LogPath = Join-Path $TestDrive 'log.txt'
        Write-SetupLog -Text "one`ntwo" -Kind 'INFO'
        $lines = @(Get-Content -LiteralPath $script:LogPath)
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}  INFO    one$'
        $lines[1] | Should -Match 'two$'
        $script:LogPath = ''
    }

    It 'writes no log when no log file is set' {
        $script:LogPath = ''
        { Write-SetupLog -Text 'x' } | Should -Not -Throw
    }

    It 'never hands a password or a login to the log' {
        foreach ($line in ($script:SetupText -split "`n" | Where-Object { $_ -match 'Write-SetupLog|Write-Say|Add-Step' })) {
            $line | Should -Not -Match '\$credential\b|GetNetworkCredential|\.Password\b' -Because $line.Trim()
        }
    }
}

Describe 'first-time setup, part 2: the name the entry gets' {
    It 'takes <Value>' -ForEach @(@{ Value = 'SW-CORE-1' }, @{ Value = 'sw-24p.core' }, @{ Value = 'a' }, @{ Value = 'sw_1' }, @{ Value = ('a' * 64) }) {
        Get-NewNameProblem -Text $Value -OtherName @('SAMPLE-IOSXE-1', 'SAMPLE-NXOS-1') | Should -Be ''
    }

    It 'refuses <Value> by the rules for a device name' -ForEach @(
        @{ Value = 'bad name' }, @{ Value = '-sw1' }, @{ Value = 'sw1.' }, @{ Value = 'sw/1' }, @{ Value = '<DEVICE_NAME>' }, @{ Value = ('a' * 65) }, @{ Value = "sw1`n" }
    ) {
        Get-NewNameProblem -Text $Value -OtherName @() | Should -Match 'use letters, digits'
    }

    It 'refuses nothing at all' {
        Get-NewNameProblem -Text '' -OtherName @() | Should -Match 'required'
        Get-NewNameProblem -Text $null -OtherName @() | Should -Match 'required'
    }

    It 'refuses the reserved Windows name <Value>' -ForEach @(@{ Value = 'con' }, @{ Value = 'NUL' }, @{ Value = 'com1' }, @{ Value = 'lpt9.x' }) {
        Get-NewNameProblem -Text $Value -OtherName @() | Should -Match 'reserved'
    }

    It 'refuses the name of another entry, whatever the letter case' {
        Get-NewNameProblem -Text 'sample-nxos-1' -OtherName @('SAMPLE-IOSXE-1', 'SAMPLE-NXOS-1') | Should -Match "already called 'SAMPLE-NXOS-1'"
    }

    It 'refuses <Value> as a typed answer only' -ForEach @(@{ Value = 'y' }, @{ Value = 'NO' }, @{ Value = 'quit' }) {
        Get-NewNameProblem -Text $Value -OtherName @() -Typed $true | Should -Match 'another question'
        Get-NewNameProblem -Text $Value -OtherName @() | Should -Be ''
    }

    It 'uses the very rules of the tool and the device menu' {
        $menuText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1')) + [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1'))
        foreach ($pattern in "'^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'", "'^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'") {
            $script:SetupText.Contains($pattern) | Should -BeTrue -Because $pattern
            $menuText.Contains($pattern) | Should -BeTrue -Because $pattern
        }
    }

    It 'asks for the name after the entry and before the address, and only for a sample entry without an address in a guided run' {
        $entry = $script:SetupText.IndexOf("Read-SetupLine -Prompt 'Number or name of the entry'", [System.StringComparison]::Ordinal)
        $name = $script:SetupText.LastIndexOf("Read-SetupLine -Prompt 'Name of the device'", [System.StringComparison]::Ordinal)
        $address = $script:SetupText.LastIndexOf('Read-SetupLine -Prompt ("IP address or host name of the device for', [System.StringComparison]::Ordinal)
        $name | Should -BeGreaterThan $entry
        $address | Should -BeGreaterThan $name
        $script:SetupText | Should -Match "\} elseif \(\(\`$DeviceName\.Length -eq 0\) -and \(\`$targetView\.AddressState -ceq 'Placeholder'\) -and \(\`$targetName -like 'SAMPLE-\*'\)\) \{"
    }

    It 'plans the new name for the entry and for every group that lists it, and nothing is written before the plan' {
        $script:SetupText | Should -Match 'Path = "`\$\.Devices\[\$i\]\.Name"; Old = \[string\]\$targetName; New = \[string\]\$nameAfter'
        $script:SetupText | Should -Match 'Path = "`\$\.Groups\[\$g\]\.Devices\[\$k\]"; Old = \[string\]\$members\[\$k\]; New = \[string\]\$nameAfter'
        $rename = $script:SetupText.IndexOf('$device.Name = [string]$nameAfter', [System.StringComparison]::Ordinal)
        $rename | Should -BeGreaterThan 0
        $rename | Should -BeLessThan $script:SetupText.IndexOf('New-Item -ItemType Directory', [System.StringComparison]::Ordinal)
    }

    Context 'the rename block of the script, run on parsed documents and proved by the script''s own plan check' {
        BeforeAll {
            Mock Write-Host { }
            $script:Rows = [System.Collections.Generic.List[object]]::new()   # Add-Step, called by the plan check, collects its rows here
            $script:LogPath = ''
            # the whole block of the script, from its "if" to its closing brace, as it stands in the file
            $script:RenameBlock = [regex]::Match($script:SetupText, '(?s)                if \(\$nameAfter -cne \$targetName\) \{\r?\n                    # The entry gets its new name.*?\r?\n                \}\r?\n').Value
            function Invoke-Rename {
                param([string]$Json, [string]$Old, [string]$New)
                $inventory = ConvertFrom-Json -InputObject $Json -DateKind String
                $inventoryChanges = [System.Collections.Generic.List[object]]::new()
                $targetName = $Old; $nameAfter = $New; $i = 0
                $device = @($inventory.Devices)[0]
                . ([scriptblock]::Create($script:RenameBlock))
                $path = Join-Path $TestDrive 'inventory.json'
                $plan = New-JsonEditPlan -Path $path -OriginalText $Json -Object $inventory -Change $inventoryChanges.ToArray() -Label 'inventory.json'
                return [pscustomobject]@{ Plan = $plan; Changes = $inventoryChanges; After = (ConvertFrom-Json -InputObject $plan.NewText -DateKind String) }
            }
        }

        It 'finds the block' {
            $script:RenameBlock.Length | Should -BeGreaterThan 800
            $script:RenameBlock | Should -Match '\$device\.Name = \[string\]\$nameAfter'
        }

        It 'renames the entry and its place in every group, and the plan check accepts exactly that' {
            $r = Invoke-Rename -Json '{"Groups":[{"Name":"G1","Devices":["SAMPLE-IOS-1","OTHER"]},{"Name":"G2","Devices":["sample-ios-1"]},{"Name":"G3","Devices":[]}],"Devices":[{"Name":"SAMPLE-IOS-1","Address":"<DEVICE_ADDRESS>"},{"Name":"OTHER","Address":"<DEVICE_ADDRESS>"}]}' -Old 'SAMPLE-IOS-1' -New 'SW-CORE-1'
            ($r.Changes | ForEach-Object { $_.Path }) -join ' ' | Should -Be '$.Devices[0].Name $.Groups[0].Devices[0] $.Groups[1].Devices[0]'
            ($r.Changes | ForEach-Object { $_.Old }) -join ',' | Should -Be 'SAMPLE-IOS-1,SAMPLE-IOS-1,sample-ios-1'
            ($r.Changes | ForEach-Object { $_.New } | Sort-Object -Unique) | Should -Be 'SW-CORE-1'
            $r.After.Devices[0].Name | Should -Be 'SW-CORE-1'
            $r.After.Devices[1].Name | Should -Be 'OTHER'
            $r.After.Groups[0].Devices -join ',' | Should -Be 'SW-CORE-1,OTHER'
            @($r.After.Groups[1].Devices) -join ',' | Should -Be 'SW-CORE-1'
        }

        It 'renames a member list that was written as one text' {
            $r = Invoke-Rename -Json '{"Groups":[{"Name":"G1","Devices":"S1"}],"Devices":[{"Name":"S1","Address":"<DEVICE_ADDRESS>"}]}' -Old 'S1' -New 'NEW'
            ($r.Changes | ForEach-Object { $_.Path }) -join ' ' | Should -Be '$.Devices[0].Name $.Groups[0].Devices'
            $r.After.Groups[0].Devices | Should -Be 'NEW'
        }

        It 'plans nothing for a member that already has the new spelling' {
            $r = Invoke-Rename -Json '{"Groups":[{"Name":"G1","Devices":["s1","S1"]}],"Devices":[{"Name":"S1","Address":"<DEVICE_ADDRESS>"}]}' -Old 'S1' -New 's1'
            ($r.Changes | ForEach-Object { $_.Path }) -join ' ' | Should -Be '$.Devices[0].Name $.Groups[0].Devices[1]'
            $r.After.Groups[0].Devices -join ',' | Should -Be 's1,s1'
        }

        It 'leaves groups without the entry, and odd group shapes, alone' {
            $r = Invoke-Rename -Json '{"Groups":[{"Name":"G1","Devices":["OTHER"]},{"Name":"G2","Devices":null},{"Name":"G3"},null],"Devices":[{"Name":"S1","Address":"<DEVICE_ADDRESS>"}]}' -Old 'S1' -New 'NEW'
            ($r.Changes | ForEach-Object { $_.Path }) -join ' ' | Should -Be '$.Devices[0].Name'
        }
    }
}

Describe 'first-time setup, part 2: a vault that is already there' {
    It 'says which password is wanted when the vault is already there, and says nothing about a password in a plan run' {
        $script:SetupText | Should -Match "\} elseif \(\`$vaultWasThere\) \{\s+Write-Say \(""  This Windows account already has the vault"
        $script:SetupText | Should -Match 'If a vault password was chosen then, enter that one'
        $script:SetupText | Should -Match "Not done in this run: the vault is not opened"
        [regex]::Matches($script:SetupText, [regex]::Escape('$vaultWasThere = $true')).Count | Should -Be 1
    }

    It 'explains a vault that could not be opened, says what was left unchanged, and keeps the words of the vault module' {
        $script:SetupText | Should -Match "if \(\`$vaultSaid -match 'valid password is required'\) \{ \`$lead = ""The vault password was not accepted"
        $script:SetupText | Should -Match 'settings\.json and inventory\.json were not changed'
        $script:SetupText | Should -Match '\(The vault module said: \$vaultSaid\)'
    }
}

Describe 'first-time setup, part 2: an account that already has a vault' {
    It 'reads <Answer> as <Expected>' -ForEach @(
        @{ Answer = 'u'; Expected = 'Use' }, @{ Answer = 'U'; Expected = 'Use' }, @{ Answer = ' use '; Expected = 'Use' }
        @{ Answer = 'd'; Expected = 'Reset' }, @{ Answer = 'D'; Expected = 'Reset' }, @{ Answer = 'delete'; Expected = 'Reset' }
    ) {
        Resolve-VaultChoice -Answer $Answer | Should -Be $Expected
    }

    It 'reads <Answer> as no choice' -ForEach @(@{ Answer = '' }, @{ Answer = 'y' }, @{ Answer = 'yes' }, @{ Answer = 'n' }, @{ Answer = 'del' }, @{ Answer = 'ud' }, @{ Answer = '1' }, @{ Answer = 'reset' }) {
        Resolve-VaultChoice -Answer $Answer | Should -Be ''
    }

    It 'reads nothing at all as no choice' {
        Resolve-VaultChoice -Answer $null | Should -Be ''
    }

    It 'takes only the exact word DELETE as confirmation' {
        Test-ResetConfirmation -Text 'DELETE' | Should -BeTrue
    }

    It 'does not take <Text> as confirmation' -ForEach @(@{ Text = 'delete' }, @{ Text = 'Delete' }, @{ Text = ' DELETE' }, @{ Text = 'DELETE ' }, @{ Text = 'DELETE!' }, @{ Text = "DEL$([char]0x200B)ETE" }, @{ Text = 'y' }, @{ Text = 'yes' }, @{ Text = '' }, @{ Text = 'D' }) {
        Test-ResetConfirmation -Text $Text | Should -BeFalse
    }

    It 'does not take nothing at all as confirmation' {
        Test-ResetConfirmation -Text $null | Should -BeFalse
    }

    Context 'where the erasing sits in the script' {
        BeforeAll {
            function Find-At { param([string]$Text) return $script:SetupText.IndexOf($Text, [System.StringComparison]::Ordinal) }
            $script:ResetAt = Find-At 'Reset-SecretStore -Force -Confirm:$false'
        }

        It 'erases in one place only, and that place is inside the check for the choice Reset (by the syntax tree, not by text)' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.CommandAst]) -and ([string]$args[0].GetCommandName() -match '(?i)Reset-SecretStore$') }, $true))
            $calls.Count | Should -Be 1
            $guards = @()
            for ($node = $calls[0].Parent; $null -ne $node; $node = $node.Parent) {
                if ($node -is [System.Management.Automation.Language.IfStatementAst]) { $guards += $node.Clauses[0].Item1.Extent.Text }
            }
            $guards | Should -Contain "`$vaultChoice -ceq 'Reset'"
            # no other way to run it: no call by a text, and nothing that builds the name
            $script:SetupText | Should -Not -Match '(?i)Invoke-Expression|\biex\b'
            [regex]::Matches($script:SetupText, '(?i)Reset-SecretStore -Force -Confirm').Count | Should -Be 1
        }

        It 'gives the choice its value in three places only, whatever the spelling or spacing' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
            $assigned = @($ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.AssignmentStatementAst]) -and ($args[0].Left.Extent.Text -match '(?i)^\$(?:script:|global:)?vaultChoice$') }, $true) | ForEach-Object { $_.Right.Extent.Text.Trim() })
            $assigned.Count | Should -Be 3
            $assigned[0] | Should -Be "'None'"
            $assigned[1] | Should -Be "'Use'"
            $assigned[2] | Should -Be '$resolved'
            $script:SetupText | Should -Not -Match '(?i)Set-Variable[^\r\n]*vaultChoice'
        }

        It 'never assigns to a parameter, under any spelling (only -DataRoot is filled in when it was left out)' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
            $names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            $names.Count | Should -BeGreaterThan 5
            $written = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true) | ForEach-Object { $_.Left.Extent.Text -replace '^\[[^\]]+\]', '' -replace '^\$(?:script:|global:)?', '' })
            $written += @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.ForEachStatementAst] }, $true) | ForEach-Object { $_.Variable.VariablePath.UserPath })
            $clashes = @($written | Where-Object { ($names -contains $_) -and ($_ -notin @('DataRoot', 'CredentialSecretName')) } | Sort-Object -Unique)
            $clashes | Should -BeNullOrEmpty
        }

        It 'asks u or d, then for the word DELETE, before the questions about the switch and before the first change, and erases only after it' {
            $choice = Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'"
            $confirm = Find-At "Read-SetupLine -Prompt 'Type DELETE in capitals to confirm (anything else stops the setup)'"
            $firstChange = Find-At 'New-Item -ItemType Directory'
            $choice | Should -BeGreaterThan 0
            $confirm | Should -BeGreaterThan $choice
            (Find-At "Read-SetupLine -Prompt 'Number or name of the entry'") | Should -BeGreaterThan $confirm
            $firstChange | Should -BeGreaterThan $confirm
            $script:ResetAt | Should -BeGreaterThan $firstChange
        }

        It 'stops, marked as a stop at a question, when DELETE was not typed or could not be asked' {
            $script:SetupText | Should -Match "if \(\(\`$reply\.Asked -ne \`$true\) -or \(-not \(Test-ResetConfirmation -Text \`$reply\.Text\)\)\) \{\s+\`$script:StoppedAtQuestion = \`$true\s+throw 'DELETE was not typed, so nothing was erased"
        }

        It 'refuses a vault name that belongs to another kind of vault before it asks anything' {
            $refuse = Find-At 'Pick another -VaultName. This script changed nothing.'
            $refuse | Should -BeGreaterThan 0
            $refuse | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'")
        }

        It 'says before the erase that the old secrets count as erased from here on, and marks the start' {
            $say = Find-At 'From here on the old secrets count as erased'
            $mark = Find-At '$resetStarted = $true'
            $say | Should -BeGreaterThan 0
            $mark | Should -BeGreaterThan $say
            $script:ResetAt | Should -BeGreaterThan $mark
            $script:SetupText | Should -Match '(?s)Reset-SecretStore -Force -Confirm:\$false\s+\$storeWasReset = \$true\s+\} catch \{\s+throw "The reset of the store did not finish\. The old secrets may already be erased'
        }

        It 'treats an erased store without a stored login as a failure, and says so at the end' {
            $script:SetupText | Should -Match "if \(\`$resetStarted -and \(-not \`$loginStored\)\) \{\s+Add-Step -Step 'Credential' -Item \`$CredentialSecretName -Result 'FAIL'"
            $script:SetupText | Should -Match 'treat every secret that was in it as ERASED'
            [regex]::Matches($script:SetupText, [regex]::Escape('$loginStored = $true')).Count | Should -Be 2
        }

        It 'tells about the lost settings of the store before DELETE is asked for' {
            $warn = Find-At 'go back to their defaults.'' -ForegroundColor Red'
            $warn | Should -BeGreaterThan 0
            $warn | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Type DELETE in capitals to confirm (anything else stops the setup)'")
        }

        It 'has no parameter value that erases' {
            $script:SetupText | Should -Match "\[ValidateSet\('Use'\)\]\s+\[string\]\`$ExistingVault"
        }

        It 'does not read the vault list in a plan run' {
            $script:SetupText | Should -Match "if \(-not \`$WhatIfPreference\) \{\s+Import-Module -Name 'Microsoft\.PowerShell\.SecretManagement'"
        }

        It 'looks only at SecretStore vaults, never at vaults of another kind' {
            $script:SetupText | Should -Match "\`$storeVaults = @\(Get-SecretVault -ErrorAction SilentlyContinue \| Where-Object \{ \[string\]\`$_\.ModuleName -eq 'Microsoft\.PowerShell\.SecretStore' \}\)"
        }

        It 'removes vault names in one place only: inside the check for the choice Reset, after the erase, by the pattern of the plan' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.CommandAst]) -and ([string]$args[0].GetCommandName() -match '(?i)Unregister-SecretVault$') }, $true))
            $calls.Count | Should -Be 1
            $calls[0].Extent.Text | Should -BeExactly 'Unregister-SecretVault -Name $removal.Pattern -Confirm:$false -ErrorAction Stop'
            $guards = @()
            for ($node = $calls[0].Parent; $null -ne $node; $node = $node.Parent) {
                if ($node -is [System.Management.Automation.Language.IfStatementAst]) { $guards += $node.Clauses[0].Item1.Extent.Text }
            }
            $guards | Should -Contain "`$vaultChoice -ceq 'Reset'"
            $calls[0].Extent.StartOffset | Should -BeGreaterThan $script:ResetAt
            [regex]::Matches($script:SetupText, '(?i)Unregister-SecretVault -').Count | Should -Be 1
        }

        It 'says before DELETE is asked for that the vault names go as well, and names vaults of another kind as not touched' {
            $names = Find-At 'The vault name(s) listed above are removed as well.'
            $names | Should -BeGreaterThan 0
            $names | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'")
            (Find-At 'Not touched in either case: {0} vault(s) of another kind') | Should -BeGreaterThan $names
            (Find-At 'and to remove its vault name(s): {1}.') | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Type DELETE in capitals to confirm (anything else stops the setup)'")
        }

        It 'says in its first line that it can erase the store' {
            ($script:SetupText -split "`n")[0] | Should -Match 'IRREVERSIBLE only if you choose it and type DELETE'
        }
    }
}

Describe 'first-time setup, part 2: which vault names are removed after the erase' {
    BeforeAll {
        function New-V { param([string]$Name, [string]$Module = 'Microsoft.PowerShell.SecretStore') return [pscustomobject]@{ Name = $Name; ModuleName = $Module } }
    }

    It 'plans every SecretStore vault name and no vault of another kind' {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V 'PSCatTools'), (New-V 'Old.Vault-2'), (New-V 'KeePass' 'SecretManagement.KeePass'), (New-V 'Third')))
        ($plan | ForEach-Object { $_.Name }) -join ',' | Should -BeExactly 'PSCatTools,Old.Vault-2,Third'
        ($plan | ForEach-Object { $_.Pattern }) -join ',' | Should -BeExactly 'PSCatTools,Old.Vault-2,Third'
        @($plan | Where-Object { -not $_.Safe }).Count | Should -Be 0
    }
    It 'turns <Name> into the pattern <Pattern>, which still meets the name itself' -ForEach @(
        @{ Name = 'Lab*'; Pattern = 'Lab?' }
        @{ Name = 'Od[d]x'; Pattern = 'Od?d?x' }
        @{ Name = 'a?b'; Pattern = 'a?b' }
        @{ Name = 'tick`s'; Pattern = 'tick?s' }
        @{ Name = '**'; Pattern = '??' }
    ) {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V $Name)))
        $plan[0].Pattern | Should -BeExactly $Pattern
        ($Name -like $plan[0].Pattern) | Should -BeTrue
        $plan[0].Safe | Should -BeTrue
    }
    It 'does not let a pattern reach further than one character per special character' {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V 'Lab*'), (New-V 'LabOther' 'Other.Module'), (New-V 'Labs' 'Other.Module')))
        $plan.Count | Should -Be 1
        $plan[0].Pattern | Should -BeExactly 'Lab?'
        $plan[0].Safe | Should -BeFalse
        $plan[0].Blockers -join ',' | Should -BeExactly 'Labs'
    }
    It 'marks a name as not safe when a vault of another kind has the same name in other letter case' {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V 'shared'), (New-V 'SHARED' 'Other.Module')))
        $plan[0].Safe | Should -BeFalse
    }
    It 'with -Only, marks a SecretStore vault that is not in the list as not listed and never safe' {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V 'Old1'), (New-V 'Late')) -Only @('old1'))
        ($plan | Where-Object { $_.Name -eq 'Old1' }).Listed | Should -BeTrue
        ($plan | Where-Object { $_.Name -eq 'Old1' }).Safe | Should -BeTrue
        ($plan | Where-Object { $_.Name -eq 'Late' }).Listed | Should -BeFalse
        ($plan | Where-Object { $_.Name -eq 'Late' }).Safe | Should -BeFalse
    }
    It 'with -Only, counts a SecretStore vault that is not in the list as standing in the way of a pattern' {
        $plan = @(Get-VaultRemovalPlan -Vault @((New-V 'Od*'), (New-V 'Odd')) -Only @('Od*'))
        ($plan | Where-Object { $_.Name -eq 'Od*' }).Safe | Should -BeFalse
        ($plan | Where-Object { $_.Name -eq 'Od*' }).Blockers -join ',' | Should -BeExactly 'Odd'
    }
    It 'with an empty -Only list, removes nothing' {
        @(Get-VaultRemovalPlan -Vault @((New-V 'Old1')) -Only @() | Where-Object { $_.Safe }).Count | Should -Be 0
    }
    It 'gives an empty plan for no vault, for $null, and for vaults of another kind only' {
        @(Get-VaultRemovalPlan -Vault @()).Count | Should -Be 0
        @(Get-VaultRemovalPlan -Vault $null).Count | Should -Be 0
        @(Get-VaultRemovalPlan -Vault @((New-V 'K' 'Other.Module'))).Count | Should -Be 0
    }

    Context 'the removal block of the script, run with stand-ins for the vault commands' {
        BeforeAll {
            Mock Write-Host { }
            $script:LogPath = ''
            $script:RemovalBlock = [regex]::Match($script:SetupText, '(?s)            foreach \(\$removal in @\(Get-VaultRemovalPlan.*?\r?\n            else \{ Add-Step -Step ''Vault'' -Item ''Vault names'' -Result ''WARN''[^\r\n]*\r?\n').Value.Replace('$PSCmdlet.ShouldProcess(', '$confirmer.ShouldProcess(')   # a test cannot stand in for $PSCmdlet itself
            function Get-SecretVault { param($Name, $ErrorAction) return @($script:Registered) }
            function Unregister-SecretVault {
                param($Name, [switch]$Confirm, $ErrorAction)
                $script:Unregistered += [string]$Name
                if ([string]$Name -ceq 'Fails') { throw 'made-up failure' }
                $script:Registered = @($script:Registered | Where-Object { -not (([string]$_.Name) -like [string]$Name) })
            }
            function Invoke-Removal {
                param([object[]]$Vaults, [bool]$Answer = $true, [string[]]$Confirmed = $null)
                $script:Registered = @($Vaults); $script:Unregistered = @(); $script:Rows = [System.Collections.Generic.List[object]]::new()
                # the names shown before DELETE was typed: by default every SecretStore vault of the test
                $confirmedVaultNames = [string[]]@($Vaults | Where-Object { $_.ModuleName -eq 'Microsoft.PowerShell.SecretStore' } | ForEach-Object { [string]$_.Name })
                if ($null -ne $Confirmed) { $confirmedVaultNames = $Confirmed }
                $savedPasswordFile = ''
                $confirmer = [pscustomobject]@{ Answer = $Answer }
                $confirmer | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { param($Target, $Action) return $this.Answer }
                $VaultName = 'PSCatTools'
                . ([scriptblock]::Create($script:RemovalBlock))
                return [pscustomobject]@{ Called = @($script:Unregistered); Left = @($script:Registered | ForEach-Object { [string]$_.Name }); Rows = @($script:Rows) }
            }
        }

        It 'finds the block' {
            $script:RemovalBlock.Length | Should -BeGreaterThan 1500
            $script:RemovalBlock | Should -Match 'Unregister-SecretVault -Name \$removal\.Pattern'
            $script:RemovalBlock | Should -Match '\$confirmer\.ShouldProcess\('
            $script:RemovalBlock | Should -Not -Match 'PSCmdlet'
        }
        It 'removes every SecretStore vault name and leaves a vault of another kind' {
            $r = Invoke-Removal -Vaults @((New-V 'PSCatTools'), (New-V 'Old1'), (New-V 'KeePass' 'Other.Module'), (New-V 'Old2'))
            $r.Called -join ',' | Should -BeExactly 'PSCatTools,Old1,Old2'
            $r.Left -join ',' | Should -BeExactly 'KeePass'
            @($r.Rows | Where-Object { $_.Result -eq 'WARN' }).Count | Should -Be 0
            ($r.Rows | Select-Object -Last 1).Detail | Should -BeExactly 'checked: no SecretStore vault name of the earlier setup is left'
        }
        It 'does not remove a name whose pattern would also meet a vault of another kind, and says which' {
            $r = Invoke-Removal -Vaults @((New-V 'Lab*'), (New-V 'Labs' 'Other.Module'), (New-V 'Old1'))
            $r.Called -join ',' | Should -BeExactly 'Old1'
            $r.Left -join ',' | Should -BeExactly 'Lab*,Labs'
            $warn = @($r.Rows | Where-Object { $_.Result -eq 'WARN' })
            $warn.Count | Should -Be 2
            $warn[0].Detail | Should -Match 'NOT removed: removing it would also remove Labs, which this setup may not touch'
            $warn[1].Detail | Should -Match '^still registered after the clean-up: Lab\*\.'
        }
        It 'goes on after a name that cannot be removed, and reports it as still registered' {
            $r = Invoke-Removal -Vaults @((New-V 'Fails'), (New-V 'Old1'))
            $r.Called -join ',' | Should -BeExactly 'Fails,Old1'
            $r.Left -join ',' | Should -BeExactly 'Fails'
            @($r.Rows | Where-Object { $_.Result -eq 'WARN' }).Count | Should -Be 2
            @($r.Rows | Where-Object { $_.Detail -like 'the vault name could not be removed: made-up failure' }).Count | Should -Be 1
        }
        It 'does not call the removal twice for a name that went together with an earlier one' {
            $r = Invoke-Removal -Vaults @((New-V 'Od?'), (New-V 'Odd'))
            $r.Called -join ',' | Should -BeExactly 'Od?'
            $r.Left.Count | Should -Be 0
            @($r.Rows | Where-Object { $_.Detail -eq 'vault name removed (together with a name before it)' }).Count | Should -Be 1
        }
        It 'leaves a SecretStore vault that was registered after the question, and says so' {
            $r = Invoke-Removal -Vaults @((New-V 'Old1'), (New-V 'Late')) -Confirmed @('Old1')
            $r.Called -join ',' | Should -BeExactly 'Old1'
            $r.Left -join ',' | Should -BeExactly 'Late'
            @($r.Rows | Where-Object { $_.Detail -like 'the vault name was registered after the question was asked*' }).Count | Should -Be 1
        }
        It 'does not remove a listed name whose pattern would take a name with it that was not listed' {
            $r = Invoke-Removal -Vaults @((New-V 'Od?'), (New-V 'Odd')) -Confirmed @('Od?')
            $r.Called.Count | Should -Be 0
            $r.Left -join ',' | Should -BeExactly 'Od?,Odd'
        }
        It 'reminds of a saved vault password that no longer opens the vault' {
            $script:RemovalBlock | Should -Match "if \(\`$savedPasswordFile\.Length -gt 0\) \{ Add-Step -Step 'Vault' -Item 'Saved vault password' -Result 'WARN'"
        }
        It 'removes nothing when the confirmation prompt is answered with no' {
            $r = Invoke-Removal -Vaults @((New-V 'Old1'), (New-V 'Old2')) -Answer $false
            $r.Called.Count | Should -Be 0
            $r.Left -join ',' | Should -BeExactly 'Old1,Old2'
            @($r.Rows | Where-Object { $_.Detail -like 'the vault name was left registered*' }).Count | Should -Be 2
        }
    }
}

Describe 'first-time setup, part 2: creating the first device when the list is empty' {
    BeforeAll {
        Mock Write-Host { }
        $script:Rows = [System.Collections.Generic.List[object]]::new()
        $script:LogPath = ''
        function Find-At { param([string]$Text) return $script:SetupText.IndexOf($Text, [System.StringComparison]::Ordinal) }
        # the block of the script that plans the new switch, from its "if" to the "} else {" that starts the list flow
        $script:CreateBlock = [regex]::Match($script:SetupText, '(?s)    if \(\$createNew\) \{\r?\n        # The new switch is built from parsed JSON.*?\r?\n    \} else \{\r?\n').Value -replace '\} else \{\r?\n$', '}'
        function Invoke-Create {
            param([string]$Json, [string]$Name, [string]$Address, [string]$PlatformName)
            $inventory = ConvertFrom-Json -InputObject $Json -DateKind String
            $inventoryChanges = [System.Collections.Generic.List[object]]::new()
            $createNew = $true; $nameAfter = $Name; $targetAddress = $Address; $newPlatform = $PlatformName; $CredentialSecretName = 'Cisco-IOS-Cred'
            . ([scriptblock]::Create($script:CreateBlock))
            $plan = New-JsonEditPlan -Path (Join-Path $TestDrive 'inventory.json') -OriginalText $Json -Object $inventory -Change $inventoryChanges.ToArray() -Label 'inventory.json'
            return [pscustomobject]@{ Plan = $plan; Changes = $inventoryChanges; After = (ConvertFrom-Json -InputObject $plan.NewText -DateKind String) }
        }
        $script:Shipped = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/inventory.json'))
    }

    It 'ships an inventory with groups and without any switch' {
        $doc = ConvertFrom-Json -InputObject $script:Shipped -DateKind String
        @($doc.Devices).Count | Should -Be 0
        @($doc.Groups).Count | Should -BeGreaterThan 0
        foreach ($group in @($doc.Groups)) { @($group.Devices).Count | Should -Be 0 }
        $script:Shipped | Should -Not -Match 'SAMPLE-'
        $script:Shipped | Should -Not -Match '<DEVICE_ADDRESS>'
    }

    It 'finds the block' {
        $script:CreateBlock.Length | Should -BeGreaterThan 1500
        $script:CreateBlock | Should -Match 'Removed = @\(''\$\.Devices=\[\]''\)'
    }

    It 'adds the switch and puts it into the first group of the shipped file, and the plan check accepts exactly that' {
        $r = Invoke-Create -Json $script:Shipped -Name 'SW-CORE-1' -Address '192.0.2.11' -PlatformName 'Cisco.IOS'
        $r.Changes.Count | Should -Be 2
        $d = @($r.After.Devices)
        $d.Count | Should -Be 1
        $d[0].Name | Should -Be 'SW-CORE-1'
        $d[0].Address | Should -Be '192.0.2.11'
        $d[0].VendorProfile | Should -Be 'Cisco.IOS'
        $d[0].Port | Should -Be 22
        $d[0].CredentialSecretName | Should -Be 'Cisco-IOS-Cred'
        $d[0].EnableSecretName | Should -Be ''
        $d[0].Enabled | Should -BeTrue
        @($d[0].ProfileOverrides.PSObject.Properties).Count | Should -Be 0
        @($r.After.Groups[0].Devices) -join ',' | Should -Be 'SW-CORE-1'
        @($r.After.Groups[1].Devices).Count | Should -Be 0
        ($r.After.Groups | ForEach-Object { $_.Name }) -join ',' | Should -Be (((ConvertFrom-Json -InputObject $script:Shipped).Groups | ForEach-Object { $_.Name }) -join ',')
    }

    It 'writes the same property names, in the same order, as the menu writes for a new device' {
        $r = Invoke-Create -Json $script:Shipped -Name 'A' -Address '192.0.2.1' -PlatformName 'Cisco.NXOS'
        (@($r.After.Devices)[0].PSObject.Properties | ForEach-Object { $_.Name }) -join ',' | Should -Be 'Name,Address,VendorProfile,Port,CredentialSecretName,EnableSecretName,Enabled,ProfileOverrides'
        $menuText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        $menuText | Should -Match '(?s)\$device = \[pscustomobject\]\[ordered\]@\{\s+Name\s+= \$name\s+Address\s+= \$address\s+VendorProfile\s+= \$vendor\s+Port\s+= \$port\s+CredentialSecretName = \$secret\s+EnableSecretName\s+= ''''\s+Enabled\s+= \$enabled\s+ProfileOverrides\s+= '
    }

    It 'puts a firewall into the group Firewalls when the file has one, and into the first group when it has none' {
        $r = Invoke-Create -Json $script:Shipped -Name 'FW-1' -Address '192.0.2.31' -PlatformName 'PaloAlto.PANOS'
        (@($r.After.Groups) | Where-Object { @($_.Devices) -contains 'FW-1' } | ForEach-Object { $_.Name }) -join ',' | Should -Be 'Firewalls'
        @($r.After.Devices)[0].VendorProfile | Should -Be 'PaloAlto.PANOS'
        $r2 = Invoke-Create -Json '{"Groups":[{"Name":"G1","Devices":[]},{"Name":"G2","Devices":[]}],"Devices":[]}' -Name 'FW-1' -Address '192.0.2.31' -PlatformName 'PaloAlto.PANOS'
        (@($r2.After.Groups) | Where-Object { @($_.Devices) -contains 'FW-1' } | ForEach-Object { $_.Name }) -join ',' | Should -Be 'G1'
    }

    It 'joins a group that already has members, behind them' {
        $r = Invoke-Create -Json '{"Groups":[{"Name":"G1","Devices":["X","Y"]}],"Devices":[]}' -Name 'NEW' -Address 'sw1' -PlatformName 'Cisco.IOSXE'
        @($r.After.Groups[0].Devices) -join ',' | Should -Be 'X,Y,NEW'
    }

    It 'adds the switch without a group, with a note, when the file has no group' {
        $r = Invoke-Create -Json '{"Groups":[],"Devices":[]}' -Name 'NEW' -Address 'sw1' -PlatformName 'Cisco.IOS'
        $r.Changes.Count | Should -Be 1
        @($r.After.Devices)[0].Name | Should -Be 'NEW'
        @($script:Rows | Where-Object { ($_.Result -eq 'WARN') -and ($_.Item -eq 'inventory.json groups') }).Count | Should -BeGreaterThan 0
    }

    It 'is refused by the plan check when the list was not really empty' {
        { Invoke-Create -Json '{"Groups":[],"Devices":[null]}' -Name 'NEW' -Address 'sw1' -PlatformName 'Cisco.IOS' } | Should -Throw -ExpectedMessage '*differs from the original in more than the intended values*'
    }

    It 'asks platform, name and address in that order, after the vault question and before the plan and the first change' {
        $vault = Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'"
        $platform = Find-At "Read-SetupLine -Prompt 'Platform (number or name)'"
        $name = Find-At "Read-SetupLine -Prompt 'Name of the device'"
        $address = Find-At 'Read-SetupLine -Prompt ("IP address or host name of the device for'
        $plan = Find-At '$configPlans = [System.Collections.Generic.List[object]]::new()'
        $platform | Should -BeGreaterThan $vault
        $name | Should -BeGreaterThan $platform
        $address | Should -BeGreaterThan $name
        $plan | Should -BeGreaterThan $address
        (Find-At 'New-Item -ItemType Directory') | Should -BeGreaterThan $plan
    }

    It 'reads <Answer> as the platform <Expected>' -ForEach @(
        @{ Answer = '1'; Expected = 'Cisco.IOS' }, @{ Answer = '2'; Expected = 'Cisco.IOSXE' }, @{ Answer = '3'; Expected = 'Cisco.NXOS' }, @{ Answer = 'cisco.nxos'; Expected = 'Cisco.NXOS' }
        @{ Answer = '4'; Expected = 'PaloAlto.PANOS' }, @{ Answer = 'paloalto.panos'; Expected = 'PaloAlto.PANOS' }, @{ Answer = '5'; Expected = '' }, @{ Answer = 'ios'; Expected = '' }, @{ Answer = '0'; Expected = '' }
    ) {
        # the numbers are the places in the list the setup reads from the platform files
        Resolve-EntryChoice -Name ([string[]]@($script:PlatformRows | ForEach-Object { [string]$_.Name })) -Answer $Answer | Should -Be $Expected
    }

    It 'takes the platform names from the platform files, as the tool and the menu do' {
        $menuText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))
        $menuText | Should -Match '\$script:Platforms = @\(Get-PSCatToolsPlatformSummary -ToolRoot \$ToolRoot'
        $menuText | Should -Match '\$script:KnownVendors = @\(\$script:Platforms \| Where-Object \{ \$_\.Usable \}'
        $script:SetupText | Should -Match '\$script:PlatformRows = @\(Get-PSCatToolsPlatformSummary -ToolRoot \$PSScriptRoot'
        $script:SetupText | Should -Not -Match 'ValidateSet\([^)]*Cisco'
        ($script:PlatformRows | ForEach-Object { [string]$_.Name }) -join ',' | Should -BeExactly 'Cisco.IOS,Cisco.IOSXE,Cisco.NXOS,PaloAlto.PANOS'
    }

    It 'refuses a -Platform that has no platform file, before anything is asked or changed, and takes the spelling of the file' {
        $check = [regex]::Match($script:SetupText, '(?s)    \$platformGiven = \x27\x27[^\r\n]*\r?\n    if \(\$Platform\.Length -gt 0\) \{\r?\n.*?\r?\n    \}\r?\n').Value
        $check.Length | Should -BeGreaterThan 200
        function Invoke-PlatformCheck { param([string]$Platform) . ([scriptblock]::Create($check)); return $platformGiven }
        Invoke-PlatformCheck -Platform '' | Should -BeExactly ''
        $script:SetupText | Should -Match '\$newPlatform = \$platformGiven'
        Invoke-PlatformCheck -Platform 'cisco.nxos' | Should -BeExactly 'Cisco.NXOS'
        Invoke-PlatformCheck -Platform 'PaloAlto.PANOS' | Should -BeExactly 'PaloAlto.PANOS'
        { Invoke-PlatformCheck -Platform 'Example.OS' } | Should -Throw -ExpectedMessage "*-Platform 'Example.OS' is not a platform this tool has a file for*Cisco.IOS, Cisco.IOSXE, Cisco.NXOS, PaloAlto.PANOS*This script changed nothing."
        { Invoke-PlatformCheck -Platform '2' } | Should -Throw -ExpectedMessage '*is not a platform this tool has a file for*'
        (Find-At '$platformGiven = Resolve-EntryChoice') | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'")
        (Find-At '$platformGiven = Resolve-EntryChoice') | Should -BeLessThan (Find-At 'New-Item -ItemType Directory')
    }

    It 'refuses -DeviceName, and a file without a list of switches, before any question' {
        $noList = Find-At 'inventory.json has no usable "Devices" list'
        $noName = Find-At "inventory.json has no device yet, so there is no entry named"
        $first = Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'"
        $noList | Should -BeGreaterThan 0
        $noName | Should -BeGreaterThan $noList
        $first | Should -BeGreaterThan $noName
    }
}

Describe 'first-time setup, part 2: the login name of an entry that is already on the list' {
    BeforeAll {
        Mock Write-Host { }
        $script:Rows = [System.Collections.Generic.List[object]]::new()
        $script:LogPath = ''
        # The two blocks as they stand in the file. In the first one only the test for "was the parameter given" is
        # replaced by a variable, because a test cannot bind the parameter of the script.
        $script:DecideBlock = ([regex]::Match($script:SetupText, '(?s)        \$targetNode = @\(@\(Get-Prop -Object \$inventory.*?\r?\n            \}\r?\n        \}\r?\n').Value).Replace("`$PSBoundParameters.ContainsKey('CredentialSecretName')", '$nameGiven')
        $script:WantedBlock = [regex]::Match($script:SetupText, '(?s)                \$wanted = @\(\r?\n.*?\r?\n                foreach \(\$w in \$wanted\) \{\r?\n.*?\r?\n                \}\r?\n').Value
        function New-OneDeviceJson {
            param([string]$Vendor, [string]$SecretLine)
            $lines = @('{', '  "Groups": [ { "Name": "G", "Devices": [ "D1" ] } ],', '  "Devices": [', '    {', '      "Name": "D1",', '      "Address": "192.0.2.9",', ('      "VendorProfile": "{0}",' -f $Vendor), '      "Port": 22,')
            if ($SecretLine.Length -gt 0) { $lines += $SecretLine }
            $lines += @('      "Enabled": true', '    }', '  ]', '}')
            return (($lines -join "`n") + "`n")
        }
        function Invoke-LoginName {
            param([string]$Json, [bool]$Given = $false, [string]$Name = 'Cisco-IOS-Cred')
            $inventory = ConvertFrom-Json -InputObject $Json -DateKind String
            $inventoryChanges = [System.Collections.Generic.List[object]]::new()
            $targetName = 'D1'; $nameGiven = $Given; $CredentialSecretName = $Name; $loginPlatform = ''
            . ([scriptblock]::Create($script:DecideBlock))
            $device = @($inventory.Devices)[0]; $i = 0; $targetAddress = '192.0.2.9'; $label = "inventory.json device 'D1'"
            . ([scriptblock]::Create($script:WantedBlock))
            $after = $null
            if ($inventoryChanges.Count -gt 0) {
                $plan = New-JsonEditPlan -Path (Join-Path $TestDrive 'inventory.json') -OriginalText $Json -Object $inventory -Change $inventoryChanges.ToArray() -Label 'inventory.json'
                $after = ConvertFrom-Json -InputObject $plan.NewText -DateKind String
            }
            return [pscustomobject]@{ Name = $CredentialSecretName; Platform = $loginPlatform; Changes = $inventoryChanges; After = $after }
        }
    }

    It 'finds both blocks' {
        $script:DecideBlock.Length | Should -BeGreaterThan 900
        $script:DecideBlock | Should -Match '\$nameGiven'
        $script:DecideBlock | Should -Not -Match 'PSBoundParameters'
        $script:WantedBlock | Should -Match "Name = 'CredentialSecretName'; New = \`$CredentialSecretName"
    }
    It 'gives a firewall entry with <Case> the name PanOS-Cred and writes it into the entry' -ForEach @(
        @{ Case = 'a placeholder'; Line = '      "CredentialSecretName": "<CREDENTIAL_SECRET_NAME>",'; Old = '<CREDENTIAL_SECRET_NAME>' }
        @{ Case = 'an empty name'; Line = '      "CredentialSecretName": "",'; Old = '' }
        @{ Case = 'a name of blanks'; Line = '      "CredentialSecretName": "  ",'; Old = '  ' }
    ) {
        $r = Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine $Line)
        $r.Name | Should -BeExactly 'PanOS-Cred'
        $r.Platform | Should -BeExactly 'PaloAlto.PANOS'
        $r.Changes.Count | Should -Be 1
        $r.Changes[0].Old | Should -BeExactly $Old
        $r.Changes[0].New | Should -BeExactly 'PanOS-Cred'
        @($r.After.Devices)[0].CredentialSecretName | Should -BeExactly 'PanOS-Cred'
        @($r.After.Devices)[0].Address | Should -BeExactly '192.0.2.9'
    }
    It 'gives a Cisco entry with an empty name the name Cisco-IOS-Cred and writes it into the entry' {
        $r = Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'Cisco.IOSXE' -SecretLine '      "CredentialSecretName": "",')
        $r.Name | Should -BeExactly 'Cisco-IOS-Cred'
        @($r.After.Devices)[0].CredentialSecretName | Should -BeExactly 'Cisco-IOS-Cred'
    }
    It 'keeps the name an entry already uses, and changes nothing in the file for it' {
        $r = Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine '      "CredentialSecretName": "My-Fw.Login_1",')
        $r.Name | Should -BeExactly 'My-Fw.Login_1'
        $r.Changes.Count | Should -Be 0
        $c = Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'Cisco.IOS' -SecretLine '      "CredentialSecretName": "Site-B-Cred",')
        $c.Name | Should -BeExactly 'Site-B-Cred'
        $c.Changes.Count | Should -Be 0
    }
    It 'uses a name that was given, and leaves the entry as it is' {
        $r = Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine '      "CredentialSecretName": "My-Fw-Login",') -Given $true -Name 'Given-Name'
        $r.Name | Should -BeExactly 'Given-Name'
        $r.Changes.Count | Should -Be 0
    }
    It 'stops, before any change, at an entry without the line or with a name it cannot store a login under' {
        { Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine '') } | Should -Throw -ExpectedMessage '*has no CredentialSecretName value*This script changed nothing.'
        { Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'Cisco.IOS' -SecretLine '      "CredentialSecretName": "two words",') } | Should -Throw -ExpectedMessage "*names the saved login 'two words'*This script changed nothing."
        { Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'Cisco.IOS' -SecretLine '') -Given $true -Name 'Given-Name' } | Should -Throw -ExpectedMessage '*has no CredentialSecretName value*'
        { Invoke-LoginName -Json (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine '      "CredentialSecretName": null,') } | Should -Throw -ExpectedMessage '*has no CredentialSecretName value*'
        $decide = $script:SetupText.IndexOf('has no CredentialSecretName value', [System.StringComparison]::Ordinal)
        $decide | Should -BeGreaterThan 0
        $script:SetupText.IndexOf('New-Item -ItemType Directory', [System.StringComparison]::Ordinal) | Should -BeGreaterThan $decide
    }
    It 'names each value to enter by hand when inventory.json cannot be rewritten (comments in the file)' {
        $block = [regex]::Match($script:SetupText, "(?s)        \`$plan = New-JsonEditPlan -Path \`$inventoryPath.*?\r?\n        \}\r?\n").Value
        $block | Should -Match '\$inventoryReflectsDisk = \$false'
        $script:Rows.Clear()
        $json = (New-OneDeviceJson -Vendor 'PaloAlto.PANOS' -SecretLine '      "CredentialSecretName": "",') + "// a comment`n"
        $inventory = ConvertFrom-Json -InputObject $json -DateKind String
        $inventoryChanges = [System.Collections.Generic.List[object]]::new()
        $inventoryChanges.Add([pscustomobject]@{ Path = '$.Devices[0].CredentialSecretName'; Old = ''; New = 'PanOS-Cred' })
        $inventoryChanges.Add([pscustomobject]@{ Path = '$.Devices[1].Enabled'; Old = $true; New = $false })
        $inventoryChanges.Add([pscustomobject]@{ Text = 'something added'; Removed = @(); Added = @('x') })
        $configPlans = [System.Collections.Generic.List[object]]::new()
        $inventoryPath = Join-Path $TestDrive 'inventory.json'; $inventoryText = $json; $inventoryReflectsDisk = $true
        . ([scriptblock]::Create($block))
        $inventoryReflectsDisk | Should -BeFalse
        $configPlans.Count | Should -Be 0
        $byHand = @($script:Rows | Where-Object { ([string]$_.Detail) -like 'not written; enter it by hand:*' })
        $byHand.Count | Should -Be 2
        $byHand[0].Detail | Should -BeExactly "not written; enter it by hand: `$.Devices[0].CredentialSecretName = 'PanOS-Cred'"
        $byHand[1].Detail | Should -BeExactly 'not written; enter it by hand: $.Devices[1].Enabled = false'
        $byHand[0].Result | Should -BeExactly 'WARN'
    }
}

Describe 'first-time setup, part 2: checks before the first change and the writing of the two files' {
    BeforeAll {
        Mock Write-Host { }
        $script:Rows = [System.Collections.Generic.List[object]]::new()
        $script:LogPath = ''
        function Find-At { param([string]$Text) return $script:SetupText.IndexOf($Text, [System.StringComparison]::Ordinal) }
    }
    It 'refuses the name of the report folder as the name of a device' {
        Get-NewNameProblem -Text 'Reports' -OtherName @() | Should -Match 'folder for the HTML reports'
        Get-NewNameProblem -Text 'reports' -OtherName @() | Should -Match 'folder for the HTML reports'
        Get-NewNameProblem -Text 'Reports-1' -OtherName @() | Should -Be ''
    }
    It 'tries both files for writing before it asks anything and before the first change' {
        $probe = Find-At 'cannot be opened for writing'
        $probe | Should -BeGreaterThan 0
        $probe | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'")
        $probe | Should -BeLessThan (Find-At 'New-Item -ItemType Directory')
        $script:SetupText | Should -Match '\[System\.IO\.File\]::Open\(\$probePath, \[System\.IO\.FileMode\]::Open, \[System\.IO\.FileAccess\]::ReadWrite, \[System\.IO\.FileShare\]::Read\)'
    }
    It 'checks, before any change, that both files can be decoded without loss, and only warns about write protection in a plan run' {
        $decode = Find-At 'cannot be rewritten: $textProblem, then run the setup again. This script changed nothing.'
        $decode | Should -BeGreaterThan 0
        $decode | Should -BeLessThan (Find-At 'New-Item -ItemType Directory')
        $script:SetupText | Should -Match "if \(\`$WhatIfPreference\) \{ Add-Step -Step 'Prerequisites' -Item \`$probeName -Result 'WARN' -Detail \`$probeText \}\s+else \{ throw"
    }
    It 'stops, before any change, at a list that already holds an entry named like the report folder' {
        $stop = Find-At "An entry of inventory.json is named 'Reports'."
        $stop | Should -BeGreaterThan 0
        $stop | Should -BeLessThan (Find-At "Read-SetupLine -Prompt 'Use the existing vault, or delete everything and start new (u/d)'")
        $stop | Should -BeLessThan (Find-At 'New-Item -ItemType Directory')
    }
    It 'writes through a link, so that the link stays a link and the file it points to gets the text' -Skip:([System.OperatingSystem]::IsWindows()) {
        $real = Join-Path $TestDrive 'real-settings.json'
        $link = Join-Path $TestDrive 'linked-settings.json'
        $json = "{`n  ""A"": ""<X_Y>""`n}`n"
        [System.IO.File]::WriteAllText($real, $json)
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $real
        $document = ConvertFrom-Json -InputObject $json -DateKind String
        $document.A = 'v'
        $plan = New-JsonEditPlan -Path $link -OriginalText $json -Object $document -Change @([pscustomobject]@{ Path = '$.A'; Old = '<X_Y>'; New = 'v' }) -Label 'settings.json'
        Write-JsonEditPlan -Plan $plan -Confirm:$false
        [System.IO.FileInfo]::new($link).LinkTarget | Should -Not -BeNullOrEmpty
        (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($real))).A | Should -BeExactly 'v'
    }
    It 'saves a copy before it writes through a link, and the message for a failed write names that copy' -Skip:([System.OperatingSystem]::IsWindows()) {
        $real = Join-Path $TestDrive 'real2-settings.json'
        $link = Join-Path $TestDrive 'linked2-settings.json'
        $json = "{`n  ""A"": ""<X_Y>""`n}`n"
        [System.IO.File]::WriteAllText($real, $json)
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $real
        $document = ConvertFrom-Json -InputObject $json -DateKind String
        $document.A = 'v'
        $plan = New-JsonEditPlan -Path $link -OriginalText $json -Object $document -Change @([pscustomobject]@{ Path = '$.A'; Old = '<X_Y>'; New = 'v' }) -Label 'settings.json'
        Write-JsonEditPlan -Plan $plan -Confirm:$false
        $copies = @(Get-ChildItem -LiteralPath $TestDrive -Filter 'linked2-settings.json.pre-setup-*')
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -BeExactly $json
        # the failing write itself is not provoked here; the text of its message is checked
        $script:SetupText | Should -Match 'is a link and was written in place; that write failed \(\$\(\$_\.Exception\.Message\)\)\. The file may be incomplete\. Restore it from \$backup\.'
    }
    It 'stops, before any change, at another entry with a placeholder address and no Enabled line' {
        $stop = Find-At 'still has a placeholder address and no Enabled line'
        $stop | Should -BeGreaterThan 0
        $stop | Should -BeLessThan (Find-At 'New-Item -ItemType Directory')
        $script:SetupText | Should -Match '(?s)\$enabled = Get-Prop -Object \$device -Name ''Enabled''\s+if \(\$null -eq \$enabled\) \{.*?throw "The entry'
    }
    It 'says before DELETE is asked for what else is lost: the default mark, the logins of all devices, a saved vault password' {
        $confirm = Find-At "Read-SetupLine -Prompt 'Type DELETE in capitals to confirm (anything else stops the setup)'"
        foreach ($text in 'that mark goes with it.', 'The logins of ALL your devices are erased', 'A vault password saved for unattended runs') {
            $at = Find-At $text
            $at | Should -BeGreaterThan 0 -Because $text
            $at | Should -BeLessThan $confirm -Because $text
        }
    }
    It 'writes a file whole or not at all, keeps a copy of the old one and leaves no temporary file' {
        $path = Join-Path $TestDrive 'settings.json'
        $json = "{`n  ""SecretVaultName"": ""<SECRET_VAULT_NAME>"",`n  ""Other"": 1`n}`n"
        [System.IO.File]::WriteAllText($path, $json)
        $document = ConvertFrom-Json -InputObject $json -DateKind String
        $document.SecretVaultName = 'PSCatTools'
        $plan = New-JsonEditPlan -Path $path -OriginalText $json -Object $document -Change @([pscustomobject]@{ Path = '$.SecretVaultName'; Old = '<SECRET_VAULT_NAME>'; New = 'PSCatTools' }) -Label 'settings.json'
        Write-JsonEditPlan -Plan $plan -Confirm:$false
        (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($path))).SecretVaultName | Should -BeExactly 'PSCatTools'
        $names = @(Get-ChildItem -LiteralPath $TestDrive -File | Where-Object { $_.Name -like 'settings.json*' } | ForEach-Object Name)
        @($names | Where-Object { $_ -like 'settings.json.pre-setup-*' }).Count | Should -Be 1
        @($names | Where-Object { $_ -like '*.tmp-*' }).Count | Should -Be 0
        [System.IO.File]::ReadAllText((Join-Path $TestDrive (@($names | Where-Object { $_ -like 'settings.json.pre-setup-*' })[0]))) | Should -BeExactly $json
    }
    It 'does not write, and leaves no temporary file, when the file changed after it was planned' {
        $path = Join-Path $TestDrive 'inventory.json'
        $json = "{`n  ""A"": ""<X_Y>""`n}`n"
        [System.IO.File]::WriteAllText($path, $json)
        $document = ConvertFrom-Json -InputObject $json -DateKind String
        $document.A = 'v'
        $plan = New-JsonEditPlan -Path $path -OriginalText $json -Object $document -Change @([pscustomobject]@{ Path = '$.A'; Old = '<X_Y>'; New = 'v' }) -Label 'inventory.json'
        [System.IO.File]::WriteAllText($path, $json + ' ')
        { Write-JsonEditPlan -Plan $plan -Confirm:$false } | Should -Throw -ExpectedMessage '*changed on disk after it was planned*'
        @(Get-ChildItem -LiteralPath $TestDrive -File | Where-Object { $_.Name -like 'inventory.json.*' }).Count | Should -Be 0
    }
}
