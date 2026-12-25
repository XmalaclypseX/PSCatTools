# PSCatTools unit tests (Pester) for Setup-PSCatTools.ps1 (first-time setup, part 1: the modules). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded from the script, through the AST: the script's own code never runs, nothing is installed
# and PSGallery is not contacted. Get-Module and Read-Host are mocked.

BeforeAll {
    $script:SetupPath = (Resolve-Path (Join-Path $PSScriptRoot '../src/Setup-PSCatTools.ps1')).Path
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $false)
    foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }
    Set-StrictMode -Version 3.0
    $script:SetupText = [System.IO.File]::ReadAllText($script:SetupPath)
    $script:LogPath = ''
    function Find-At { param([string]$Text) return $script:SetupText.IndexOf($Text, [System.StringComparison]::Ordinal) }
}

Describe 'setup, part 1: an answer to a y/N question' {
    It 'goes on only for Yes' {
        Get-SetupDecision -Answer 'Yes' | Should -Be 'Go'
    }

    It 'stops for <Answer>' -ForEach @(@{ Answer = 'No' }, @{ Answer = '' }, @{ Answer = 'yes' }, @{ Answer = 'y' }, @{ Answer = ' Yes' }, @{ Answer = 'maybe' }) {
        Get-SetupDecision -Answer $Answer | Should -Be 'StopNo'
    }

    It 'stops when nothing was answered at all' {
        Get-SetupDecision -Answer $null | Should -Be 'StopNo'
    }

    It 'has its own result when the session cannot ask' {
        Get-SetupDecision -Answer 'CannotAsk' | Should -Be 'StopCannotAsk'
    }

    It 'reads <Typed> as Yes' -ForEach @(@{ Typed = 'y' }, @{ Typed = 'Y' }, @{ Typed = 'yes' }, @{ Typed = 'YES' }, @{ Typed = '  y  ' }) {
        Mock Read-Host { $Typed }
        Read-YesNo -Prompt 'q' | Should -Be 'Yes'
    }

    It 'reads <Typed> as No' -ForEach @(@{ Typed = '' }, @{ Typed = 'n' }, @{ Typed = 'no' }, @{ Typed = 'ja' }, @{ Typed = 'yes please' }, @{ Typed = '1' }) {
        Mock Read-Host { $Typed }
        Read-YesNo -Prompt 'q' | Should -Be 'No'
    }

    It 'reports CannotAsk when the session cannot prompt' {
        Mock Read-Host { throw 'no console' }
        Read-YesNo -Prompt 'q' | Should -Be 'CannotAsk'
    }
}

Describe 'setup, part 1: looking for a module' {
    It 'is missing when nothing is installed' {
        Mock Get-Module { }
        $state = Get-ModuleState -Name 'Posh-SSH' -Version '4.0.0'
        $state.Present | Should -BeFalse
        $state.Older | Should -Be ''
    }

    It 'is too old when only an older version is installed, and says which' {
        Mock Get-Module { [pscustomobject]@{ Name = 'Posh-SSH'; Version = [version]'3.0.8'; Path = '/m/3.0.8' }, [pscustomobject]@{ Name = 'Posh-SSH'; Version = [version]'3.1.0'; Path = '/m/3.1.0' } }
        $state = Get-ModuleState -Name 'Posh-SSH' -Version '4.0.0'
        $state.Present | Should -BeFalse
        $state.Older | Should -Be '3.1.0'
    }

    It 'is present with the needed version itself, and with a later one' {
        Mock Get-Module { [pscustomobject]@{ Name = 'Posh-SSH'; Version = [version]'4.0.0'; Path = '/m/4.0.0' } }
        (Get-ModuleState -Name 'Posh-SSH' -Version '4.0.0').Present | Should -BeTrue
        Mock Get-Module { [pscustomobject]@{ Name = 'Posh-SSH'; Version = [version]'3.0.8'; Path = '/m/3' }, [pscustomobject]@{ Name = 'Posh-SSH'; Version = [version]'4.2.0'; Path = '/m/4.2' } }
        $state = Get-ModuleState -Name 'Posh-SSH' -Version '4.0.0'
        $state.Present | Should -BeTrue
        $state.Found | Should -Be '4.2.0'
        $state.Path | Should -Be '/m/4.2'
    }

    It 'asks for the module that was named' {
        Mock Get-Module { } -Verifiable -ParameterFilter { $ListAvailable -and ($Name -eq 'Microsoft.PowerShell.SecretStore') }
        $null = Get-ModuleAtOrAbove -Name 'Microsoft.PowerShell.SecretStore' -Version '1.0.6'
        Should -InvokeVerifiable
    }

    It 'words the line for <Case>' -ForEach @(
        @{ Case = 'found'; State = [pscustomobject]@{ Name = 'M'; Needed = '1.0.0'; Present = $true; Found = '1.5.0'; Older = ''; Path = 'p' }; Expected = '  [found]    M  (version 1.5.0)' }
        @{ Case = 'too old'; State = [pscustomobject]@{ Name = 'M'; Needed = '1.0.0'; Present = $false; Found = ''; Older = '0.9.0'; Path = '' }; Expected = '  [too old]  M  (version 0.9.0 is installed; 1.0.0 or later is needed)' }
        @{ Case = 'missing'; State = [pscustomobject]@{ Name = 'M'; Needed = '1.0.0'; Present = $false; Found = ''; Older = ''; Path = '' }; Expected = '  [missing]  M  (version 1.0.0 or later is needed)' }
    ) {
        Format-ModuleLine -State $State | Should -Be $Expected
    }
}

Describe 'setup, part 1: the order of what it does' {
    It 'asks whether to proceed before it looks for anything' {
        $welcome = Find-At "Read-YesNo -Prompt 'Do you want to proceed (y/N)'"
        $scan = Find-At '$state = Get-ModuleState -Name $spec.Name -Version $spec.Version'
        $lookup = Find-At 'Find-PSResource -Name'
        $welcome | Should -BeGreaterThan 0
        $scan | Should -BeGreaterThan $welcome
        $lookup | Should -BeGreaterThan $scan
    }

    It 'asks before it installs, and installs in one place only' {
        $question = Find-At "Read-YesNo -Prompt ('Install the {0} missing module(s) automatically now (y/N)'"
        $install = Find-At '    Install-PSResource -Name'
        $question | Should -BeGreaterThan (Find-At 'Find-PSResource -Name')
        $install | Should -BeGreaterThan $question
        [regex]::Matches($script:SetupText, '(?m)^\s*Install-PSResource -Name').Count | Should -Be 1
    }

    It 'goes on after each question only for the decision Go' {
        [regex]::Matches($script:SetupText, [regex]::Escape("if (`$decision -ne 'Go') {")).Count | Should -Be 2
    }

    It 'ends without a lookup or a question when all modules are present' {
        $allPresent = Find-At 'if ($missing.Count -eq 0) {'
        $allPresent | Should -BeGreaterThan 0
        (Find-At 'Find-PSResource -Name') | Should -BeGreaterThan $allPresent
    }

    It 'does nothing but the modules' {
        foreach ($word in 'Register-SecretVault', 'Set-Secret', 'Get-Credential', 'New-Item', 'settings.json', 'inventory.json', 'Uninstall-PSResource', 'Remove-Item', '-Reinstall') {
            $script:SetupText.Contains($word) | Should -BeFalse -Because $word
        }
    }

    It 'sends the output of the install command to the log, not to the screen' {
        # line by line as it arrives, so that the log also has it when the command fails
        $script:SetupText | Should -Match 'Install-PSResource [^\n]* -Confirm:\$false \*>&1 \|\s+ForEach-Object \{ Write-SetupLog -Text \(\$_ \| Out-String\)\.TrimEnd\(\) \}'
        $script:SetupText | Should -Not -Match '\$raw\b'
        $script:SetupText | Should -Match 'Find-PSResource [^\n]* -WarningAction SilentlyContinue -WarningVariable lookupWarnings'
    }

    It 'tells an older PowerShell what is needed, before anything else, and has no Requires line that would hide that' {
        $script:SetupText | Should -Not -Match '(?m)^#Requires'
        $check = Find-At "if (`$PSVersionTable.PSVersion -lt [version]'7.6') {"
        $check | Should -BeGreaterThan 0
        $check | Should -BeLessThan (Find-At 'Set-StrictMode -Version Latest')
    }

    It 'counts a module declined at the confirmation prompt as an answer, not as a failure' {
        $script:SetupText | Should -Match '\$declined\+\+'
        $script:SetupText | Should -Match '\} elseif \(\$failed -eq 0\) \{\s+\$exitCode = 2'
    }

    It 'takes no parameter of its own' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetupPath, [ref]$null, [ref]$null)
        @($ast.ParamBlock.Parameters).Count | Should -Be 0
    }

    It 'names the same three modules and versions as the second part and the menu' {
        foreach ($file in 'Setup-PSCatTools.ps1', 'Initialize-PSCatTools.ps1', 'Manage-PSCatToolsDevices.ps1') {
            $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "../src/$file"))
            foreach ($pair in @("'Posh-SSH'; Version = '4.0.0'", "'Microsoft.PowerShell.SecretManagement'; Version = '1.1.2'", "'Microsoft.PowerShell.SecretStore'; Version = '1.0.6'")) {
                $text.Contains("Name = $pair") | Should -BeTrue -Because "$file / $pair"
            }
        }
    }
}

Describe 'setup, part 1: the log' {
    It 'writes what was said on the screen into the log as well' {
        $script:LogPath = Join-Path $TestDrive 'setup.log'
        Mock Write-Host { }
        Write-Say 'hello there'
        (Get-Content -LiteralPath $script:LogPath -Raw) | Should -Match 'SCREEN  hello there'
        $script:LogPath = ''
    }

    It 'never writes what was typed into the log' {
        $script:LogPath = Join-Path $TestDrive 'typed.log'
        Mock Read-Host { 'Typed-By-Mistake-123' }
        Read-YesNo -Prompt 'Do it' | Should -Be 'No'
        (Get-Content -LiteralPath $script:LogPath -Raw) | Should -Not -Match 'Typed-By-Mistake'
        $script:LogPath = ''
    }

    It 'logs the question and the answer' {
        $script:LogPath = Join-Path $TestDrive 'answer.log'
        Mock Read-Host { 'y' }
        $null = Read-YesNo -Prompt 'Do it'
        (Get-Content -LiteralPath $script:LogPath -Raw) | Should -Match "ANSWER  question 'Do it' -> taken as Yes"
        $script:LogPath = ''
    }

    It 'puts the log next to the script' {
        $script:SetupText | Should -Match '\[System\.IO\.Path\]::Combine\(\$PSScriptRoot, \$logName\)'
    }
}
