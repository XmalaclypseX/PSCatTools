# PSCatTools platform plug-in tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# A platform is one JSON file. These tests cover the loader in PSCatTools.Common.psm1: what a file may hold, what makes it
# invalid, the state of a file (shipped, approved, not approved, changed, invalid) and the rule that a name is used once.
# Nothing here contacts a device; every file is written into the Pester test drive. All values are made up.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
    Set-StrictMode -Version Latest

    function New-ExampleDefinition {
        # The example of the design plan, as an ordered table that a test can change before it is written.
        return [ordered]@{
            SchemaVersion         = 1
            Name                  = 'Example.OS'
            DisplayName           = 'Example firewall'
            Hint                  = "Run 'show version'; the first line says Example OS"
            Defaults              = [ordered]@{ CredentialSecretName = 'Example-Cred'; Group = 'Firewalls' }
            Session               = [ordered]@{
                PromptPattern           = '(?<host>[\w.\-]+)>'
                ConfigModePromptPattern = '[\w.\-]+#'
                PagingCommand           = 'terminal length 0'
                ExitCommand             = 'exit'
                SamplePrompts           = @('fw01>')
                SampleConfigPrompts     = @('fw01#')
            }
            Backup                = [ordered]@{
                RunningConfig = 'show running-config'
                Complete      = [ordered]@{ Type = 'LastLine'; Value = 'end' }
                RequiredLines = @('^hostname\s')
                IgnoreInDiff  = @('^! Generated at')
            }
            Reports               = [ordered]@{
                Version   = @([ordered]@{ Command = 'show version' })
                Neighbors = @([ordered]@{ Command = 'show lldp neighbors'; Optional = $true })
            }
            ExtraReadOnlyCommands = @()
            Errors                = @('^% Invalid')
            Secrets               = @()
        }
    }

    function New-PlatformRoot {
        # A tool folder and a settings folder of their own, both empty.
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $tool = Join-Path $root 'tool'
        $config = Join-Path $root 'config'
        foreach ($folder in @((Join-Path $tool 'platforms'), (Join-Path $config 'platforms.local'))) { [void][System.IO.Directory]::CreateDirectory($folder) }
        return [pscustomobject]@{ Tool = $tool; Config = $config; Shipped = (Join-Path $tool 'platforms'); Local = (Join-Path $config 'platforms.local') }
    }

    function Write-PlatformFile {
        # Writes a definition (or raw text) as <Name>.json into a folder and returns the path.
        param([Parameter(Mandatory = $true)][string]$Folder, [string]$FileName = 'Example.OS.json', $Definition = $null, [string]$Text = '')
        $path = Join-Path $Folder $FileName
        if ($null -ne $Definition) { $Text = ConvertTo-Json -InputObject $Definition -Depth 8 }
        [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($false))
        return $path
    }

    function Read-Changed {
        # The example with one change, read as a file of your own. The change is a script block that gets the definition.
        param([Parameter(Mandatory = $true)][scriptblock]$Change, [string]$Source = 'Local', [string]$FileName = 'Example.OS.json')
        $definition = New-ExampleDefinition
        & $Change $definition
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($folder)
        return (Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -FileName $FileName -Definition $definition) -Source $Source)
    }
}

Describe 'a platform file: what it holds' {
    It 'reads the example of the design plan' {
        $record = Read-Changed -Change { }
        $record.Problems | Should -BeNullOrEmpty
        $record.Valid | Should -BeTrue
        $record.Name | Should -BeExactly 'Example.OS'
        $record.Sha256 | Should -Match '^[0-9A-F]{64}\z'
        $definition = $record.Definition
        $definition['DisplayName'] | Should -Be 'Example firewall'
        $definition['Defaults']['CredentialSecretName'] | Should -Be 'Example-Cred'
        $definition['Session']['PagingCommand'] | Should -Be 'terminal length 0'
        $definition['Session']['SupportsEnable'] | Should -BeFalse
        $definition['Backup']['StartupConfig'] | Should -Be ''
        $definition['Backup']['Complete']['Type'] | Should -Be 'LastLine'
        $definition['Backup']['RequiredLines'] | Should -Be @('^hostname\s')
        @($definition['Reports'].Keys) | Should -Be @('Version', 'Neighbors')
        $definition['Reports']['Neighbors'][0].Optional | Should -BeTrue
        $definition['AllowAnyShow'] | Should -BeFalse
        $definition['ReportSummary'] | Should -Be 'None'
        $definition['Audit'] | Should -Be 'None'
    }
    It 'says that an Optional mark is read and not acted on yet' {
        (Read-Changed -Change { }).Notes -join ' ' | Should -Match 'marked Optional.*does not act on it yet'
    }
    It 'says what AllowAnyShow means when a file of your own asks for it' {
        (Read-Changed -Change { param($d) $d['AllowAnyShow'] = $true }).Notes -join ' ' | Should -Match "every 'show \.\.\.' command"
    }
    It 'lists every command of the file with what it is for' {
        $record = Read-Changed -Change { param($d) $d['CommandSets'] = [ordered]@{ Health = @('show clock', 'show version') }; $d['ExtraReadOnlyCommands'] = @('get system status'); $d['Backup']['StartupConfig'] = 'show startup-config' }
        $record.Problems | Should -BeNullOrEmpty
        $rows = @(Get-PSCatToolsPlatformCommand -Definition $record.Definition | ForEach-Object { '{0}={1}' -f $_.Role, $_.Command })
        $rows | Should -Be @('Paging=terminal length 0', 'RunningConfig=show running-config', 'StartupConfig=show startup-config', 'Report:Version=show version', 'Report:Neighbors=show lldp neighbors',
            'Set:Health=show clock', 'Set:Health=show version', 'Extra=get system status', 'Exit=exit')
    }
    It 'takes keys that start with an underscore as comments' {
        $record = Read-Changed -Change { param($d) $d['_comment'] = 'made for the lab'; $d['Session']['_why'] = 'the prompt ends in >' }
        $record.Valid | Should -BeTrue
    }
    It 'accepts the three ways to recognise a complete configuration' {
        (Read-Changed -Change { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'BraceBlock'; Value = 'config {' } }).Valid | Should -BeTrue
        (Read-Changed -Change { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'BraceBlock' } }).Valid | Should -BeTrue
        (Read-Changed -Change { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'SizeOnly' } }).Valid | Should -BeTrue
    }
}

Describe 'a platform file: what makes it invalid' {
    It 'refuses <Case>' -ForEach @(
        @{ Case = 'an unknown key at the top'; Change = { param($d) $d['Scripts'] = @('x.ps1') }; Expected = "*unknown key 'Scripts'*" }
        @{ Case = 'a misspelled key in Session'; Change = { param($d) $d['Session']['PagingComand'] = 'terminal length 0' }; Expected = "*Session has an unknown key 'PagingComand'*" }
        @{ Case = 'an unknown key in a report entry'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'show version'; Pattern = '.*' }) }; Expected = "*Reports.Version``[0``] has an unknown key 'Pattern'*" }
        @{ Case = 'another schema version'; Change = { param($d) $d['SchemaVersion'] = 2 }; Expected = '*reads SchemaVersion 1 only*' }
        @{ Case = 'a schema version that is text'; Change = { param($d) $d['SchemaVersion'] = '1' }; Expected = '*SchemaVersion is required and must be the whole number 1*' }
        @{ Case = 'a name that is not the file name'; Change = { param($d) $d['Name'] = 'Other.OS' }; Expected = "*Name is 'Other.OS' but the file is called 'Example.OS.json'*" }
        @{ Case = 'a name in another letter case than the file name'; Change = { param($d) $d['Name'] = 'example.os' }; Expected = "*letter for letter*" }
        @{ Case = 'no display name'; Change = { param($d) $d.Remove('DisplayName') }; Expected = '*DisplayName is required*' }
        @{ Case = 'no Session'; Change = { param($d) $d.Remove('Session') }; Expected = '*Session is required*' }
        @{ Case = 'no Backup'; Change = { param($d) $d.Remove('Backup') }; Expected = '*Backup is required*' }
        @{ Case = 'a prompt pattern without a host group'; Change = { param($d) $d['Session']['PromptPattern'] = '[\w.\-]+>' }; Expected = '*has no (?<host>...) group*' }
        @{ Case = 'a prompt pattern with two host groups'; Change = { param($d) $d['Session']['PromptPattern'] = '(?<host>\w+)@(?<host>\w+)>' }; Expected = '*more than one (?<host>...) group*' }
        @{ Case = 'a prompt pattern that is not a regular expression'; Change = { param($d) $d['Session']['PromptPattern'] = '(?<host>[\w+>' }; Expected = '*Session.PromptPattern is not a valid regular expression*' }
        @{ Case = 'a sample prompt the pattern does not find'; Change = { param($d) $d['Session']['SamplePrompts'] = @('fw01$') }; Expected = "*does not find the sample prompt 'fw01``$'*" }
        @{ Case = 'a sample prompt that sets off the configuration alarm'; Change = { param($d) $d['Session']['PromptPattern'] = '(?<host>[\w.\-]+)[>#]'; $d['Session']['SamplePrompts'] = @('fw01#') }; Expected = "*sets off the configuration-mode alarm*" }
        @{ Case = 'a sample configuration prompt the alarm does not catch'; Change = { param($d) $d['Session']['SampleConfigPrompts'] = @('fw01(edit)%') }; Expected = "*does not catch the sample prompt 'fw01(edit)%'*" }
        @{ Case = 'a configuration pattern without a sample for it'; Change = { param($d) $d['Session'].Remove('SampleConfigPrompts') }; Expected = '*SampleConfigPrompts is required when Session.ConfigModePromptPattern is given*' }
        @{ Case = 'no sample prompt'; Change = { param($d) $d['Session']['SamplePrompts'] = @() }; Expected = '*SamplePrompts is required*' }
        @{ Case = 'an exit command that is not exit or logout'; Change = { param($d) $d['Session']['ExitCommand'] = 'quit' }; Expected = "*ExitCommand is required and must be 'exit' or 'logout'*" }
        @{ Case = 'enable in a file of your own'; Change = { param($d) $d['Session']['SupportsEnable'] = $true }; Expected = '*a file of your own cannot switch it on*' }
        @{ Case = 'a command with a line break'; Change = { param($d) $d['Backup']['RunningConfig'] = "show running-config`nreload" }; Expected = '*Backup.RunningConfig holds a line break*' }
        @{ Case = 'a command with a space at its end'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'show version ' }) }; Expected = '*Reports.Version`[0`].Command starts or ends with a space*' }
        @{ Case = 'a command of more than 512 characters'; Change = { param($d) $d['CommandSets'] = [ordered]@{ Health = @('show ' + ('a' * 520)) } }; Expected = '*CommandSets.Health`[0`] is longer than 512 characters*' }
        @{ Case = 'a command that is not text'; Change = { param($d) $d['CommandSets'] = [ordered]@{ Health = @(42) } }; Expected = '*CommandSets.Health`[0`] must be text*' }
        @{ Case = 'an empty command set'; Change = { param($d) $d['CommandSets'] = [ordered]@{ Health = @() } }; Expected = '*CommandSets.Health must be a list with at least one command*' }
        @{ Case = 'a show command among the extra commands'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('show tech-support') }; Expected = "*ExtraReadOnlyCommands``[0``] is a show command*" }
        @{ Case = 'an extra command with a pipe'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('get system status | grep x') }; Expected = "*no pipe and no wildcard*" }
        @{ Case = 'an extra command with a wildcard'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('get *') }; Expected = "*no pipe and no wildcard*" }
        @{ Case = 'a report item the tool does not have'; Change = { param($d) $d['Reports']['Vlans'] = @([ordered]@{ Command = 'show vlan' }) }; Expected = "*Reports has an unknown key 'Vlans'*" }
        @{ Case = 'a report item without a command'; Change = { param($d) $d['Reports']['Version'] = @() }; Expected = '*Reports.Version must be a list with at least one entry*' }
        @{ Case = 'a report entry that is only text'; Change = { param($d) $d['Reports']['Version'] = @('show version') }; Expected = '*Reports.Version`[0`] must be a JSON object*' }
        @{ Case = 'an Optional mark that is text'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'show version'; Optional = 'yes' }) }; Expected = '*Optional must be true or false*' }
        @{ Case = 'an unknown way to recognise a complete configuration'; Change = { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'Regex'; Value = '.*' } }; Expected = '*Backup.Complete.Type must be one of: LastLine, BraceBlock, SizeOnly*' }
        @{ Case = 'LastLine without the line'; Change = { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'LastLine' } }; Expected = '*Value is required for the type LastLine*' }
        @{ Case = 'SizeOnly with a value'; Change = { param($d) $d['Backup']['Complete'] = [ordered]@{ Type = 'SizeOnly'; Value = 'end' } }; Expected = '*not used with the type SizeOnly*' }
        @{ Case = 'an error pattern that is not a regular expression'; Change = { param($d) $d['Errors'] = @('^% Invalid', '([') }; Expected = '*Errors`[1`] is not a valid regular expression*' }
        @{ Case = 'an empty pattern'; Change = { param($d) $d['Backup']['IgnoreInDiff'] = @('') }; Expected = '*Backup.IgnoreInDiff`[0`] is empty*' }
        @{ Case = 'AllowAnyShow that is text'; Change = { param($d) $d['AllowAnyShow'] = 'true' }; Expected = '*AllowAnyShow must be true or false*' }
        @{ Case = 'an unknown report summary'; Change = { param($d) $d['ReportSummary'] = 'Juniper' }; Expected = '*ReportSummary must be one of: None, Cisco*' }
        @{ Case = 'an unknown audit'; Change = { param($d) $d['Audit'] = 'All' }; Expected = '*Audit must be one of: None, Cisco, PanosFile*' }
        @{ Case = 'a default login name with a space'; Change = { param($d) $d['Defaults']['CredentialSecretName'] = 'my login' }; Expected = '*Defaults.CredentialSecretName must be a plain name*' }
        @{ Case = 'a hint for a rejected command that holds a line break'; Change = { param($d) $d['Hints'] = [ordered]@{ RejectedCommand = "line one`nline two" } }; Expected = '*Hints.RejectedCommand must be one line*' }
    ) {
        $record = Read-Changed -Change $Change
        $record.Valid | Should -BeFalse
        $record.Definition | Should -BeNullOrEmpty
        ($record.Problems -join "`n") | Should -BeLike $Expected
    }
    It 'refuses a key that is written in another letter case, and a key that stands twice in two cases' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($folder)
        $json = ConvertTo-Json -InputObject (New-ExampleDefinition) -Depth 8
        $lower = Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Text $json.Replace('"Session"', '"session"')) -Source 'Local'
        ($lower.Problems -join "`n") | Should -BeLike "*unknown key 'session'*"
        $twice = Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Text $json.Replace('"Hint"', '"errors": [], "Hint"')) -Source 'Local'
        $twice.Valid | Should -BeFalse
        ($twice.Problems -join "`n") | Should -BeLike "*unknown key 'errors'*"
    }
    It 'refuses a pattern that takes very long, and does so within seconds (<Where>)' -ForEach @(
        @{ Where = 'Errors'; Change = { param($d) $d['Errors'] = @('^(\w+\s?)+$') } }
        @{ Where = 'Backup.IgnoreInDiff'; Change = { param($d) $d['Backup']['IgnoreInDiff'] = @('^(a+)+$') } }
        @{ Where = 'Secrets'; Change = { param($d) $d['Secrets'] = @('^(\d+)+$') } }
        @{ Where = 'Session.ConfigModePromptPattern'; Change = { param($d) $d['Session']['ConfigModePromptPattern'] = '(?:(a+)+$)|[\w.\-]+#' } }
    ) {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $record = Read-Changed -Change $Change
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 20
        $record.Valid | Should -BeFalse
        ($record.Problems -join "`n") | Should -Match 'took longer than 2 seconds'
    }
    It 'refuses a file that is not JSON, that is too large, or that was saved as ANSI' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($folder)
        (Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Text '{ "SchemaVersion": 1, ') -Source 'Local').Problems -join ' ' | Should -Match 'not valid JSON'
        (Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Text '[1, 2]') -Source 'Local').Problems -join ' ' | Should -Match 'top-level value must be a JSON object'
        (Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Text ('{ "_pad": "' + ('x' * 300000) + '" }')) -Source 'Local').Problems -join ' ' | Should -Match 'larger than 262144 bytes'
        $ansi = Join-Path $folder 'Ansi.OS.json'
        [System.IO.File]::WriteAllBytes($ansi, [byte[]](0x7B, 0x22, 0x4E, 0x61, 0x6D, 0x65, 0x22, 0x3A, 0x22, 0xE9, 0x22, 0x7D))
        (Read-PSCatToolsPlatformFile -Path $ansi -Source 'Local').Problems -join ' ' | Should -Match 'probably saved as ANSI'
        (Read-PSCatToolsPlatformFile -Path (Join-Path $folder 'Missing.OS.json') -Source 'Local').Problems -join ' ' | Should -Match 'was not found'
    }
    It 'refuses a file whose name is not a plain platform name' {
        $record = Read-Changed -Change { param($d) $d['Name'] = 'my platform' } -FileName 'my platform.json'
        ($record.Problems -join ' ') | Should -Match "is not '<platform name>\.json' with a plain name"
    }
    It 'lets a platform that comes with the tool use enable' {
        (Read-Changed -Change { param($d) $d['Session']['SupportsEnable'] = $true } -Source 'Shipped').Valid | Should -BeTrue
    }
}

Describe 'the prompt pattern and the host name' {
    It 'cuts a pattern at its host group (<Pattern>)' -ForEach @(
        @{ Pattern = '(?<host>[\w.\-]+)>'; Prefix = ''; Group = '(?<host>[\w.\-]+)'; Suffix = '>' }
        @{ Pattern = '(?:[\w.\-\\@]+@)?(?<host>[\w.\-]+)(?:\([^\)\r\n]*\))?[>#]'; Prefix = '(?:[\w.\-\\@]+@)?'; Group = '(?<host>[\w.\-]+)'; Suffix = '(?:\([^\)\r\n]*\))?[>#]' }
        @{ Pattern = '<(?<host>[^>()]+)>'; Prefix = '<'; Group = '(?<host>[^>()]+)'; Suffix = '>' }
        @{ Pattern = '(?<host>(?:sw|fw)\d+\)?[)]x)#'; Prefix = ''; Group = '(?<host>(?:sw|fw)\d+\)?[)]x)'; Suffix = '#' }
        @{ Pattern = '(?<host>[]a-z)]+)\$'; Prefix = ''; Group = '(?<host>[]a-z)]+)'; Suffix = '\$' }
    ) {
        $cut = Split-PSCatToolsPromptPattern -Pattern $Pattern
        $cut.Problem | Should -Be ''
        $cut.Prefix | Should -BeExactly $Prefix
        $cut.Group | Should -BeExactly $Group
        $cut.Suffix | Should -BeExactly $Suffix
    }
    It 'says why a pattern cannot be cut' {
        (Split-PSCatToolsPromptPattern -Pattern '\w+>').Problem | Should -Match 'has no'
        (Split-PSCatToolsPromptPattern -Pattern '(?<host>\w+').Problem | Should -Match 'not closed'
        (Split-PSCatToolsPromptPattern -Pattern '').Problem | Should -Match 'has no'
    }
    It 'waits for any prompt of the platform, or for the prompt of one host' {
        $cut = Split-PSCatToolsPromptPattern -Pattern '(?:[\w.\-\\@]+@)?(?<host>[\w.\-]+)(?:\([^\)\r\n]*\))?[>#]'
        $any = [regex]::new((Get-PSCatToolsPromptRegexText -Prefix $cut.Prefix -Group $cut.Group -Suffix $cut.Suffix))
        $one = [regex]::new((Get-PSCatToolsPromptRegexText -Prefix $cut.Prefix -Group $cut.Group -Suffix $cut.Suffix -Hostname 'fw.lab-1'))
        foreach ($text in "some output`nadmin@fw.lab-1> ", 'admin@fw.lab-1(active)>', "x`nfw.lab-1#`n") { $any.IsMatch($text) | Should -BeTrue -Because $text; $one.IsMatch($text) | Should -BeTrue -Because $text }
        $any.Match('admin@fw.lab-1> ').Groups['host'].Value | Should -Be 'fw.lab-1'
        $one.IsMatch('admin@fwXlab-1>') | Should -BeFalse -Because 'the host name is fixed text: its dot is a dot'
        $one.IsMatch('admin@other>') | Should -BeFalse
        $any.IsMatch('admin@other>') | Should -BeTrue
        $any.IsMatch("admin@fw.lab-1> show clock") | Should -BeFalse -Because 'the prompt has to be the end of the text'
    }
}

Describe 'the list of platforms and the state of each file' {
    BeforeEach {
        $script:Root = New-PlatformRoot
        $shipped = New-ExampleDefinition
        $shipped['Name'] = 'Shipped.OS'
        [void](Write-PlatformFile -Folder $Root.Shipped -FileName 'Shipped.OS.json' -Definition $shipped)
        $script:LocalPath = Write-PlatformFile -Folder $Root.Local -Definition (New-ExampleDefinition)
        function Set-Approval { param([string]$Hash) [System.IO.File]::WriteAllText((Join-Path $Root.Config 'settings.json'), (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ SecretVaultName = 'V'; ApprovedPlatforms = [ordered]@{ 'Example.OS' = [ordered]@{ Sha256 = $Hash; ApprovedUtc = '2026-12-26T00:00:00Z' } } }))) }
    }
    It 'lists a shipped platform as usable and a file of your own as not approved' {
        $all = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config)
        @($all | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Name, $_.Source, $_.State, $_.Usable }) | Should -Be @('Shipped.OS|Shipped|Shipped|True', 'Example.OS|Local|NotApproved|False')
    }
    It 'takes a file of your own as approved when settings.json holds its hash, in either letter case' {
        $hash = (Get-FileHash -LiteralPath $LocalPath -Algorithm SHA256).Hash
        Set-Approval -Hash $hash.ToLowerInvariant()
        $record = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Name -eq 'Example.OS')[0]
        $record.State | Should -Be 'Approved'
        $record.Usable | Should -BeTrue
        $record.Sha256 | Should -Be $hash
    }
    It 'ends the approval when the file changes afterwards, even by one character' {
        Set-Approval -Hash (Get-FileHash -LiteralPath $LocalPath -Algorithm SHA256).Hash
        [System.IO.File]::AppendAllText($LocalPath, ' ')
        $record = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Name -eq 'Example.OS')[0]
        $record.Valid | Should -BeTrue
        $record.State | Should -Be 'Changed'
        $record.Usable | Should -BeFalse
    }
    It 'does not let an approval make an invalid file usable' {
        $broken = New-ExampleDefinition
        $broken['Session']['ExitCommand'] = 'reload'
        [void](Write-PlatformFile -Folder $Root.Local -Definition $broken)
        Set-Approval -Hash (Get-FileHash -LiteralPath $LocalPath -Algorithm SHA256).Hash
        $record = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Name -eq 'Example.OS')[0]
        $record.State | Should -Be 'Invalid'
        $record.Usable | Should -BeFalse
    }
    It 'does not let a file of your own take the name of a platform that comes with the tool' {
        $copy = New-ExampleDefinition
        $copy['Name'] = 'Shipped.OS'
        $copy['Backup']['RunningConfig'] = 'show everything'
        [void](Write-PlatformFile -Folder $Root.Local -FileName 'Shipped.OS.json' -Definition $copy)
        $all = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Name -eq 'Shipped.OS')
        $all.Count | Should -Be 2
        @($all | Where-Object Source -eq 'Shipped')[0].Usable | Should -BeTrue
        @($all | Where-Object Source -eq 'Shipped')[0].Definition['Backup']['RunningConfig'] | Should -Be 'show running-config'
        $mine = @($all | Where-Object Source -eq 'Local')[0]
        $mine.State | Should -Be 'Invalid'
        ($mine.Problems -join ' ') | Should -Match 'belongs to a platform that comes with the tool'
    }
    It 'refuses the second of two files whose names differ only by case' -Skip:$IsWindows {
        $twin = New-ExampleDefinition
        $twin['Name'] = 'example.os'
        [void](Write-PlatformFile -Folder $Root.Local -FileName 'example.os.json' -Definition $twin)
        $states = @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Source -eq 'Local' | ForEach-Object { $_.State })
        @($states | Where-Object { $_ -eq 'Invalid' }).Count | Should -Be 1
    }
    It 'works without a folder for your own files, and without a settings folder' {
        [System.IO.Directory]::Delete($Root.Local, $true)
        @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config).Count | Should -Be 1
        @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool).Count | Should -Be 1
    }
    It 'gives no approval when settings.json cannot be read' {
        [System.IO.File]::WriteAllText((Join-Path $Root.Config 'settings.json'), '{ not json')
        (Get-PSCatToolsPlatformApproval -SettingsPath (Join-Path $Root.Config 'settings.json')).Problem | Should -Match 'could not be read'
        @(Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config | Where-Object Name -eq 'Example.OS')[0].State | Should -Be 'NotApproved'
    }
    It 'changes nothing on disk' {
        $before = @(Get-ChildItem -LiteralPath (Split-Path $Root.Tool) -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.FullName, (Get-FileHash -LiteralPath $_.FullName).Hash })
        [void](Get-PSCatToolsPlatform -ToolRoot $Root.Tool -ConfigPath $Root.Config)
        @(Get-ChildItem -LiteralPath (Split-Path $Root.Tool) -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.FullName, (Get-FileHash -LiteralPath $_.FullName).Hash }) | Should -Be $before
    }
}

Describe 'values the loader shares with the tool' {
    BeforeAll { $script:ToolText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1')) }
    It 'has the report items the tool has' {
        $match = [regex]::Match($ToolText, "KnownReportItems\s+= @\(([^)]*)\)")
        $match.Success | Should -BeTrue
        @($match.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim("'") }) | Should -Be @(Get-PSCatToolsReportItem)
    }
    It 'has the built-in configuration-mode pattern that the sample settings and the tool''s defaults have' {
        $pattern = Get-PSCatToolsConfigPromptPattern
        (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../src/settings.json') -Raw | ConvertFrom-Json).Security.ConfigModePromptPattern | Should -BeExactly $pattern
        $ToolText.Contains("ConfigModePromptPattern          = '$pattern'") | Should -BeTrue
    }
}

Describe 'the platform files that come with the tool' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        function Copy-ToolFolder {
            # A copy of the tool folder in the test drive, to change files in.
            $target = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $SourceRoot -Destination $target -Recurse
            return $target
        }
    }
    It 'has one valid file for each of the four platforms, and nothing else' {
        $all = @(Get-PSCatToolsPlatform -ToolRoot $SourceRoot)
        @($all | ForEach-Object { '{0}|{1}|{2}' -f $_.Name, $_.State, $_.Usable }) | Should -Be @('Cisco.IOS|Shipped|True', 'Cisco.IOSXE|Shipped|True', 'Cisco.NXOS|Shipped|True', 'PaloAlto.PANOS|Shipped|True')
        foreach ($record in $all) { $record.Problems | Should -BeNullOrEmpty; $record.Notes | Should -BeNullOrEmpty }
    }
    It 'lets every shipped platform send any show command, as before, and only the two Cisco IOS families use enable' {
        $all = @(Get-PSCatToolsPlatform -ToolRoot $SourceRoot)
        foreach ($record in $all) { $record.Definition['AllowAnyShow'] | Should -BeTrue -Because $record.Name; @($record.Definition['ExtraReadOnlyCommands']).Count | Should -Be 0 }
        @($all | Where-Object { $_.Definition['Session']['SupportsEnable'] } | ForEach-Object { $_.Name }) | Should -Be @('Cisco.IOS', 'Cisco.IOSXE')
    }
    It 'lists every platform file in SHA256SUMS.txt, so the integrity check covers them' {
        @(Test-ToolIntegrity -Directory $SourceRoot).Count | Should -Be 0
        $sums = [System.IO.File]::ReadAllText((Join-Path $SourceRoot 'SHA256SUMS.txt'))
        foreach ($name in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS') { $sums | Should -Match ("(?m)^[0-9A-F]{64}  platforms/" + [regex]::Escape($name) + "\.json$") }
    }
    It 'reports a platform file that was changed or removed after the sums were made' {
        $copy = Copy-ToolFolder
        [System.IO.File]::AppendAllText((Join-Path $copy 'platforms/Cisco.NXOS.json'), ' ')
        [System.IO.File]::Delete((Join-Path $copy 'platforms/PaloAlto.PANOS.json'))
        $problems = @(Test-ToolIntegrity -Directory $copy)
        ($problems -join "`n") | Should -Match 'platforms/Cisco\.NXOS\.json does not match SHA256SUMS\.txt'
        ($problems -join "`n") | Should -Match 'platforms/PaloAlto\.PANOS\.json is listed in SHA256SUMS\.txt but is missing'
        $problems.Count | Should -Be 2
    }
    It 'does not take a file as shipped that someone put into the tool''s platforms folder, and still loads the others' {
        $copy = Copy-ToolFolder
        $stray = [System.IO.File]::ReadAllText((Join-Path $copy 'platforms/Cisco.IOS.json')).Replace('"Name": "Cisco.IOS"', '"Name": "My.Switch"')
        [System.IO.File]::WriteAllText((Join-Path $copy 'platforms/My.Switch.json'), $stray)
        $record = @(Get-PSCatToolsPlatform -ToolRoot $copy | Where-Object Name -eq 'My.Switch')[0]
        $record.Stray | Should -BeTrue
        $record.Usable | Should -BeFalse
        ($record.Problems -join ' ') | Should -Match 'did not come with the tool'
        $script:ParentLog.Clear()
        Initialize-PlatformTable -ToolRoot $copy 6>$null
        @($script:PlatformTable.Keys | Sort-Object) | Should -Be @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        @($script:ParentLog | Where-Object { $_.event -eq 'PlatformFileNotUsed' }).Count | Should -Be 1
        Initialize-PlatformTable -ToolRoot $SourceRoot
    }
    It 'stops with a clear message when a platform file that came with the tool is broken or the folder is missing' {
        $copy = Copy-ToolFolder
        [System.IO.File]::WriteAllText((Join-Path $copy 'platforms/Cisco.IOS.json'), '{ "SchemaVersion": 1 ')
        { Initialize-PlatformTable -ToolRoot $copy } | Should -Throw -ExpectedMessage '*A platform file that comes with the tool cannot be used*Cisco.IOS.json*not valid JSON*'
        [System.IO.Directory]::Delete((Join-Path $copy 'platforms'), $true)
        { Initialize-PlatformTable -ToolRoot $copy } | Should -Throw -ExpectedMessage '*No platform file was found*'
        Initialize-PlatformTable -ToolRoot $SourceRoot
    }
    It 'gives each platform the base profile under the names Profiles and ProfileOverrides have always used' {
        $base = Get-BuiltInProfiles
        @($base.Keys | Sort-Object) | Should -Be @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        @($base['Cisco.IOS'].Keys | Sort-Object) | Should -Be @('CommandErrorPatterns', 'DiffIgnorePatterns', 'DisablePagingCommand', 'EnableCommand', 'ExitCommand', 'ReportCommands', 'RunningConfigCommand', 'StartupConfigCommand', 'SupportsEnable')
        $base['PaloAlto.PANOS'].StartupConfigCommand | Should -Be ''
        $base['PaloAlto.PANOS'].DisablePagingCommand | Should -Be 'set cli pager off'
        $base['Cisco.NXOS'].ReportCommands['Neighbors'] | Should -Be @('show cdp neighbors detail', 'show lldp neighbors detail')
    }
}

Describe 'jobs and the command sets of the platform files' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        function Read-Job {
            param([string]$Json)
            $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($path, $Json)
            return @(Get-Activities -Path $path)
        }
        function Get-JobCommand {
            # the commands a device of the simulated platform gets for a job
            param([string]$Platform, $Job)
            $device = New-TestDeviceEntry -Platform $Platform
            $resolved = Get-TestProfile -Device $device -Settings (Get-TestSettings -Root (Join-Path $TestDrive 'jobs'))
            return @((Get-ActivityCommandPlan -Activity $Job -Profile $resolved).Commands | ForEach-Object { [string]$_.Command })
        }
    }
    It 'gives each platform the commands of its own set' {
        $job = (Read-Job -Json '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"Health"}]}')[0]
        Get-JobCommand -Platform 'ios' -Job $job | Should -Be @('show clock', 'show version', 'show inventory')
        Get-JobCommand -Platform 'nxos' -Job $job | Should -Be @('show clock', 'show version', 'show module')
        Get-JobCommand -Platform 'panos' -Job $job | Should -Be @('show clock', 'show system info')
    }
    It 'puts the job''s own list for a platform first, then the set, then the general list' {
        $json = '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"Health","Commands":["show general"],"CommandsByVendor":{"Cisco.NXOS":["show mine"]}},' +
            '{"Name":"J2","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"NoSuchSet","Commands":["show general"]},' +
            '{"Name":"J3","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"NoSuchSet"}]}'
        $jobs = Read-Job -Json $json
        Get-JobCommand -Platform 'nxos' -Job $jobs[0] | Should -Be @('show mine')
        Get-JobCommand -Platform 'ios' -Job $jobs[0] | Should -Be @('show clock', 'show version', 'show inventory')
        Get-JobCommand -Platform 'ios' -Job $jobs[1] | Should -Be @('show general')
        @(Get-JobCommand -Platform 'ios' -Job $jobs[2]).Count | Should -Be 0
    }
    It 'keeps a job file of 1.0.1 working as it did (Commands and CommandsByVendor, no set)' {
        $json = '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"Commands":["show clock","show version","show inventory"],"CommandsByVendor":{"Cisco.NXOS":["show clock","show version","show module"],"PaloAlto.PANOS":["show clock","show system info"]}}]}'
        $job = (Read-Job -Json $json)[0]
        Get-JobCommand -Platform 'iosxe' -Job $job | Should -Be @('show clock', 'show version', 'show inventory')
        Get-JobCommand -Platform 'nxos' -Job $job | Should -Be @('show clock', 'show version', 'show module')
        Get-JobCommand -Platform 'panos' -Job $job | Should -Be @('show clock', 'show system info')
    }
    It 'refuses a command job without any command source, and a set name that is not a plain name' {
        { Read-Job -Json '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]}}]}' } | Should -Throw -ExpectedMessage '*Commands (or CommandsByVendor, or CommandSet) is required*'
        { Read-Job -Json '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"my set"}]}' } | Should -Throw -ExpectedMessage '*CommandSet must be the plain name*'
        { Read-Job -Json '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"Commands":["show x"],"CommandsByVendor":{"No.Such":["show y"]}}]}' } | Should -Throw -ExpectedMessage "*CommandsByVendor key 'No.Such' is not a known VendorProfile*"
    }
    It 'fails a job, without a word to the device beyond opening and closing the session, when the platform has neither the set nor a list' {
        $job = (Read-Job -Json '{"Activities":[{"Name":"J1","Type":"Device.CLI.ReadOnlyCommands","Targets":{"Devices":["*"]},"CommandSet":"NoSuchSet"}]}')[0]
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $settings = Get-TestSettings -Root $root
        $device = New-TestDeviceEntry -Platform 'ios'
        $password = [System.Security.SecureString]::new()
        $password.AppendChar('x')      # a dummy credential for the tests; no real password is involved
        $stream = New-TestStream -Spec $script:TestAnswers['Platforms']['ios']
        $script:TestNextStream = $stream
        $work = Invoke-DeviceWork -Device $device -Profile (Get-TestProfile -Device $device -Settings $settings) -Activity @($job) -Credential ([pscredential]::new('backupuser', $password)) -EnableSecret $null -Settings $settings -FileStamp '20261226-000000' -TrustNewHostKeys $false
        $work.Results[0].Status | Should -Be 'Failed'
        $work.Results[0].ErrorCategory | Should -Be 'NoCommand'
        $stream.Sent | Should -Be @('terminal length 0', 'exit')
    }
    It 'has the sets Health and AuthDiscovery in every platform file that comes with the tool, as the sample jobs name them' {
        $sample = @(Get-TestActivity | Where-Object { $_.Type -eq 'Device.CLI.ReadOnlyCommands' })
        @($sample | ForEach-Object { $_.CommandSet } | Sort-Object) | Should -Be @('AuthDiscovery', 'Health')
        foreach ($record in @(Get-PSCatToolsPlatform -ToolRoot $script:TestSourceRoot)) {
            foreach ($set in 'Health', 'AuthDiscovery') { @($record.Definition['CommandSets'][$set]).Count | Should -BeGreaterThan 0 -Because "$($record.Name) $set" }
        }
    }
}

Describe 'what the platform file decides in a session' {
    BeforeAll { . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1') }
    It 'recognises a complete configuration the way the file says: <Platform> is <Type>' -ForEach @(
        @{ Platform = 'ios'; Type = 'LastLine'; Value = 'end' }, @{ Platform = 'iosxe'; Type = 'LastLine'; Value = 'end' }
        @{ Platform = 'nxos'; Type = 'SizeOnly'; Value = '' }, @{ Platform = 'panos'; Type = 'BraceBlock'; Value = 'config {' }
    ) {
        $resolved = Get-TestProfile -Device (New-TestDeviceEntry -Platform $Platform) -Settings (Get-TestSettings -Root (Join-Path $TestDrive 'p'))
        $resolved.CompleteType | Should -Be $Type
        $resolved.CompleteValue | Should -Be $Value
    }
    It 'names the missing line by the word its pattern starts with, and by the pattern when there is no such word' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:TestSourceRoot 'Invoke-PSCatToolsReadOnly.ps1'))
        $text | Should -Match "has no \`$requiredWord line, so it is not a whole configuration"
        $text | Should -Match "has no line that matches '\`$requiredPattern', so it is not a whole configuration"
        [regex]::Match('^hostname\s', '^\^?([A-Za-z][A-Za-z0-9-]*)').Groups[1].Value | Should -Be 'hostname'
        [regex]::Match('^\s*sysname ', '^\^?([A-Za-z][A-Za-z0-9-]*)').Groups[1].Value | Should -Be ''
    }
    It 'leaves the numbers of the report summary to the platforms whose file asks for them' {
        (Invoke-TestRun -Platform 'ios' -ActivityName 'Report.Version').Results[0].Summary['Version'] | Should -Be '15.2(7)E7'
        (Invoke-TestRun -Platform 'panos' -ActivityName 'Report.Version').Results[0].Summary['Version'] | Should -Be ''
    }
    It 'does not let Profiles or ProfileOverrides change what only the platform file decides' {
        $settings = Get-TestSettings -Root (Join-Path $TestDrive 'p')
        { Get-TestProfile -Device (New-TestDeviceEntry -Platform 'ios' -Overrides @{ CompleteType = 'SizeOnly' }) -Settings $settings } | Should -Throw -ExpectedMessage "*unknown profile key 'CompleteType'*"
        { Get-TestProfile -Device (New-TestDeviceEntry -Platform 'ios' -Overrides @{ PromptAnyPattern = '.*' }) -Settings $settings } | Should -Throw -ExpectedMessage "*unknown profile key 'PromptAnyPattern'*"
        { Get-TestProfile -Device (New-TestDeviceEntry -Platform 'nxos' -Overrides @{ DisablePagingCommand = 'set cli pager off' }) -Settings $settings } | Should -Throw -ExpectedMessage "*must be 'terminal length 0'*"
        $allowing = Get-TestSettings -Root (Join-Path $TestDrive 'p') -Security @{ AllowEnableForReadOnlyBackup = $true }
        (Get-TestProfile -Device (New-TestDeviceEntry -Platform 'panos' -Overrides @{ SupportsEnable = $true } -EnableSecretName 'x') -Settings $allowing).AllowEnable | Should -BeFalse
        (Get-TestProfile -Device (New-TestDeviceEntry -Platform 'nxos' -Overrides @{ SupportsEnable = $true } -EnableSecretName 'x') -Settings $allowing).AllowEnable | Should -BeFalse
        (Get-TestProfile -Device (New-TestDeviceEntry -Platform 'ios' -EnableSecretName 'x') -Settings $allowing).AllowEnable | Should -BeTrue
    }
    It 'no longer keeps a list of platforms in the script' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:TestSourceRoot 'Invoke-PSCatToolsReadOnly.ps1'))
        $text | Should -Not -Match 'KnownVendors'
        $text | Should -Not -Match 'isPanos'
    }
}

Describe 'the read-only guard and the rules of a platform' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        function Add-ExamplePlatform {
            # The example of the design plan as a platform of your own, taken as approved: read from a file in the test drive
            # and put into the tool's table of platforms. The change is a script block that gets the definition first.
            param([scriptblock]$Change = { })
            $definition = New-ExampleDefinition
            $definition['CommandSets'] = [ordered]@{ Health = @('show clock', 'show version') }
            $definition['ExtraReadOnlyCommands'] = @('get system status')
            & $Change $definition
            $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($folder)
            $record = Read-PSCatToolsPlatformFile -Path (Write-PlatformFile -Folder $folder -Definition $definition) -Source 'Local'
            $record.Problems | Should -BeNullOrEmpty
            $record.State = 'Approved'
            $record.Usable = $true
            $script:PlatformTable['Example.OS'] = $record
            return $record
        }
        $script:Harmful = @(
            'configure terminal', 'conf t', 'write memory', 'copy running-config startup-config', 'reload', 'delete flash:x', 'erase startup-config', 'no shutdown', 'shutdown',
            'clear counters', 'debug all', 'set x y', 'install add file x', 'request restart system', 'tclsh', 'bash', 'archive config', 'license install x', 'format flash:',
            'commit', 'load config from x', 'save config to x', 'execute reboot', 'restore x', 'reset x', 'upgrade x', 'scp x', 'tftp x', 'ssh 192.0.2.1', 'telnet 192.0.2.1',
            'ping 192.0.2.1', 'edit x', 'rename x', 'move x', 'enable', 'terminal monitor', 'quit', 'end'
        )
    }
    AfterAll { Initialize-PlatformTable -ToolRoot $script:TestSourceRoot }

    It 'gives the guard the same rules for the four shipped platforms as its self-test has written down' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:TestSourceRoot 'Invoke-PSCatToolsReadOnly.ps1'))
        foreach ($row in @(
                @{ Name = 'Cisco.IOS'; Paging = 'terminal length 0'; Enable = $true }, @{ Name = 'Cisco.IOSXE'; Paging = 'terminal length 0'; Enable = $true }
                @{ Name = 'Cisco.NXOS'; Paging = 'terminal length 0'; Enable = $false }, @{ Name = 'PaloAlto.PANOS'; Paging = 'set cli pager off'; Enable = $false })) {
            $rule = Get-PlatformGuardRule -Vendor $row.Name
            $rule.PagingCommand | Should -BeExactly $row.Paging
            $rule.SupportsEnable | Should -Be $row.Enable
            $rule.AllowAnyShow | Should -BeTrue
            @($rule.ExactCommands).Count | Should -Be 0
            $line = "'{0}'{1}= New-GuardRule -Name '{0}' -PagingCommand '{2}'{3} -AllowAnyShow `$true" -f $row.Name, '\s+', $row.Paging, $(if ($row.Enable) { ' -SupportsEnable $true' } else { '' })
            $text | Should -Match ([regex]::Escape($line).Replace('\\s\+', '\s+')) -Because $row.Name
        }
    }
    It 'passes the self-test, and the script names no platform outside the rule table of that self-test' {
        @(Invoke-PolicySelfTest).Count | Should -Be 0
        $text = [System.IO.File]::ReadAllText((Join-Path $script:TestSourceRoot 'Invoke-PSCatToolsReadOnly.ps1'))
        $text | Should -Not -Match "VendorProfile -c(?:eq|ne) '"
        $text | Should -Not -Match 'ValidateSet\(''Cisco'
        $text | Should -Not -Match '\$VendorProfile'
        $selfTest = [regex]::Match($text, '(?s)function Invoke-PolicySelfTest \{.*?\n\}\r?\n').Value
        $selfTest.Length | Should -BeGreaterThan 1000
        $text.Replace($selfTest, '') | Should -Not -Match "'(?:Cisco\.(?:IOS|IOSXE|NXOS)|PaloAlto\.PANOS)'"
    }
    It 'sends only the commands the file lists to a platform that does not ask for every show command' {
        [void](Add-ExamplePlatform)
        $rule = Get-PlatformGuardRule -Vendor 'Example.OS'
        $rule.AllowAnyShow | Should -BeFalse
        foreach ($command in 'terminal length 0', 'show running-config', 'show version', 'show lldp neighbors', 'show clock', 'get system status', 'exit') {
            (Test-ReadOnlyCommand -Command $command -Rules $rule).Allowed | Should -BeTrue -Because $command
        }
        (Test-ReadOnlyCommand -Command 'get system status' -Rules $rule).Rule | Should -BeExactly 'Allow:Platform'
        foreach ($command in 'show inventory', 'show running-config | include x', 'show version detail', 'SHOW VERSION', 'show  version', 'show startup-config') {
            $verdict = Test-ReadOnlyCommand -Command $command -Rules $rule
            $verdict.Allowed | Should -BeFalse -Because $command
            $verdict.Rule | Should -BeExactly 'NotListedForPlatform' -Because $command
            $verdict.Reason | Should -Match "platform file of 'Example\.OS' does not list this command"
        }
        foreach ($command in 'Get system status', 'get system status ', 'get system', 'get system status now', 'get system status | include x', 'get system performance status', 'display version') {
            (Test-ReadOnlyCommand -Command $command -Rules $rule).Allowed | Should -BeFalse -Because $command
        }
    }
    It 'sends every show command to a platform whose file asks for that, and still nothing else' {
        [void](Add-ExamplePlatform -Change { param($d) $d['AllowAnyShow'] = $true })
        $rule = Get-PlatformGuardRule -Vendor 'Example.OS'
        (Test-ReadOnlyCommand -Command 'show inventory' -Rules $rule).Allowed | Should -BeTrue
        (Test-ReadOnlyCommand -Command 'show running-config | include x' -Rules $rule).Allowed | Should -BeTrue
        foreach ($command in $Harmful + @('show running-config | redirect flash:x', 'show version; reload', 'display version', 'get system')) { (Test-ReadOnlyCommand -Command $command -Rules $rule -AllowEnable $true).Allowed | Should -BeFalse -Because $command }
    }
    It 'refuses every harmful command also when a file lists it as an extra command and as a listed command' {
        $commands = @($Harmful + @('show running-config | redirect flash:x', 'show version | tee flash:x', 'show version; reload', 'show version > flash:x', 'show interfaces counters clear',
                'show logging process btman to-file bootflash:x', 'show running-config | include (a|redirect flash:x)', 'show version | vsh', 'set cli pager off', 'set cli pager on',
                'get system status | grep x', 'exec x', 'factoryreset', 'factory-reset now', 'sync config', 'sudo x', 'shell'))
        $commands.Count | Should -BeGreaterThan 50
        foreach ($command in $commands) {
            foreach ($anyShow in $false, $true) {
                $rule = New-GuardRule -Name 'Hostile.OS' -PagingCommand 'terminal length 0' -AllowAnyShow $anyShow -ListedCommands @($command) -ExactCommands @($command)
                (Test-ReadOnlyCommand -Command $command -Rules $rule -AllowEnable $false).Allowed | Should -BeFalse -Because "$command (AllowAnyShow $anyShow)"
            }
        }
    }
    It 'allows a paging command that is an exception to the block list only as the paging command of that very platform' {
        (Test-ReadOnlyCommand -Command 'set cli pager off' -Rules (New-GuardRule -Name 'A' -PagingCommand 'set cli pager off')).Allowed | Should -BeTrue
        (Test-ReadOnlyCommand -Command 'set cli pager off' -Rules (New-GuardRule -Name 'A' -PagingCommand 'terminal length 0' -ExactCommands @('set cli pager off') -ListedCommands @('set cli pager off'))).Allowed | Should -BeFalse
        (Test-ReadOnlyCommand -Command 'SET CLI PAGER OFF' -Rules (New-GuardRule -Name 'A' -PagingCommand 'SET CLI PAGER OFF')).Allowed | Should -BeFalse
        (Test-ReadOnlyCommand -Command 'screen-length 0 temporary' -Rules (New-GuardRule -Name 'A' -PagingCommand 'screen-length 0 temporary')).Allowed | Should -BeFalse -Because 'a new paging command needs a release of the tool'
        (Test-ReadOnlyCommand -Command 'set cli pager on' -Rules (New-GuardRule -Name 'A' -PagingCommand 'set cli pager on')).Allowed | Should -BeFalse
    }
    It 'never allows a harmful command glued to a listed one (4,000 made-up lines)' {
        $rule = New-GuardRule -Name 'Example.OS' -PagingCommand 'terminal length 0' -ListedCommands @('show version', 'get system status', 'show clock') -ExactCommands @('get system status')
        $anyShow = New-GuardRule -Name 'Example.Any' -PagingCommand 'terminal length 0' -AllowAnyShow $true -ListedCommands @('show version', 'get system status') -ExactCommands @('get system status')
        $good = @('show version', 'get system status', 'show clock')
        $glue = @(' ; ', ';', ' && ', ' | ', '|', "`n", "`r`n", "`t", ' ', '  ', ' & ', ' `', ' $(', ' > ', ' | redirect ', ' | tee ', ' | include (a|', ' | include "a | ')
        $random = [System.Random]::new(20261226)
        $allowed = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt 4000; $i++) {
            $first = $good[$random.Next($good.Count)]
            $bad = $Harmful[$random.Next($Harmful.Count)]
            $join = $glue[$random.Next($glue.Count)]
            $line = if ($random.Next(2) -eq 0) { $first + $join + $bad } else { $bad + $join + $first }
            foreach ($candidate in $rule, $anyShow) { if ((Test-ReadOnlyCommand -Command $line -Rules $candidate -AllowEnable $true).Allowed) { $allowed.Add($line) } }
        }
        # with every show command allowed, 'show version <words>' is a show command with arguments; nothing that starts with a harmful word may pass
        @($allowed | Where-Object { $_ -notmatch '^show (?:version|clock) [a-z0-9 .:-]+$' }) | Should -BeNullOrEmpty
        @($allowed | Where-Object { $_ -match '\b(?:redirect|tee)\b|[;&|>`$]|\r|\n|\t' }) | Should -BeNullOrEmpty
    }
    It 'takes a job command that is an extra command of the platform file, and refuses one that is neither that nor a show command' {
        [void](Add-ExamplePlatform)
        $device = [pscustomobject]@{ Name = 'EX1'; Address = '192.0.2.50'; VendorProfile = 'Example.OS'; Port = 22; CredentialSecretName = 'Example-Cred'; EnableSecretName = ''; Enabled = $true; ProfileOverrides = @{}; Groups = @('Firewalls'); RejectedCommandHint = '' }
        $resolved = Get-TestProfile -Device $device -Settings (Get-TestSettings -Root (Join-Path $TestDrive 'x'))
        $job = [pscustomobject]@{ Name = 'J1'; Type = 'Device.CLI.ReadOnlyCommands'; Description = ''; TargetGroups = @(); TargetDevices = @('*'); IncludeStartupConfig = $false; Commands = @('get system status', 'show version', 'show inventory', 'exit', 'terminal length 0'); CommandsByVendor = @{}; CommandSet = ''; Items = @(); CommandTimeoutSeconds = 0 }
        $rows = @(Get-PreflightRow -Device $device -Profile $resolved -Activity @($job) | Where-Object Scope -eq 'J1' | ForEach-Object { '{0}|{1}|{2}' -f $_.Command, $_.Allowed, $_.Rule })
        $rows | Should -Be @('get system status|True|Allow:Platform', 'show version|True|Allow:Show', 'show inventory|False|NotListedForPlatform', 'exit|False|CliShowOnly', 'terminal length 0|False|CliShowOnly')
    }
    It 'lets an override name an extra command of the file as the configuration command, and nothing else that is not a show command' {
        [void](Add-ExamplePlatform)
        $make = { param($Overrides) [pscustomobject]@{ Name = 'EX1'; Address = '192.0.2.50'; VendorProfile = 'Example.OS'; Port = 22; CredentialSecretName = 'c'; EnableSecretName = ''; Enabled = $true; ProfileOverrides = $Overrides; Groups = @(); RejectedCommandHint = '' } }
        $settings = Get-TestSettings -Root (Join-Path $TestDrive 'x')
        (Get-TestProfile -Device (& $make @{ RunningConfigCommand = 'get system status' }) -Settings $settings).RunningConfigCommand | Should -Be 'get system status'
        { Get-TestProfile -Device (& $make @{ RunningConfigCommand = 'display current-configuration' }) -Settings $settings } | Should -Throw -ExpectedMessage "*must be a literal show command, or one of the extra commands of the platform file (get system status)*"
        { Get-TestProfile -Device (& $make @{ DisablePagingCommand = 'set cli pager off' }) -Settings $settings } | Should -Throw -ExpectedMessage "*must be 'terminal length 0'*"
    }
}

Describe 'the other scripts read the platform list from the loader' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRoot6 = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        function Copy-ToolWithExample {
            # A copy of the tool folder with one more platform file, listed in the copy's SHA256SUMS.txt as a release would
            # list it. No script in the copy is changed.
            $target = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $script:SourceRoot6 -Destination $target -Recurse
            $definition = New-ExampleDefinition
            $definition['Defaults']['LoginNote'] = 'The account must be allowed to run "show running-config" on the example device.'
            $definition['Audit'] = 'None'
            $path = Write-PlatformFile -Folder (Join-Path $target 'platforms') -Definition $definition
            $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            [System.IO.File]::AppendAllText((Join-Path $target 'SHA256SUMS.txt'), "$hash  platforms/Example.OS.json`n")
            return $target
        }
        function Import-ScriptFunction {
            # Loads named functions of a script through the AST: the script's own code never runs.
            param([string]$Path, [string[]]$Name)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
            return @($ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($args[0].Name -in $Name) }, $true) | ForEach-Object { $_.Extent.Text })
        }
        function New-BackupFolder {
            # One backup folder as the tool leaves it: Current\running-config.txt and last-backup.json.
            param([string]$Root, [string]$Name, [string]$Text, [string]$Platform = '')
            $folder = Join-Path $Root $Name
            [void][System.IO.Directory]::CreateDirectory((Join-Path $folder 'Current'))
            [System.IO.File]::WriteAllText((Join-Path $folder 'Current/running-config.txt'), $Text)
            $last = [ordered]@{ Device = $Name; Folder = $Name; CheckedUtc = '2026-12-01T03:00:00.0000000Z'; Status = 'Unchanged'; FileStamp = '20261201-030000' }
            if ($Platform.Length -gt 0) { $last['Platform'] = $Platform }
            [System.IO.File]::WriteAllText((Join-Path $folder 'last-backup.json'), (ConvertTo-Json -InputObject ([pscustomobject]$last)))
        }
        $script:CiscoText = "!`nhostname SW-1`n!`nenable password 0 made-up-secret-1`n!`nline vty 0 4`n transport input telnet`n!`nend`n"
        $script:PanosText = "config {`n  mgt-config {`n  }`n  devices {`n    localhost.localdomain {`n      deviceconfig {`n      }`n    }`n  }`n}`n"
    }

    It 'gives one summary row per platform file: name, state, hint and what is suggested for a new device' {
        $rows = @(Get-PSCatToolsPlatformSummary -ToolRoot $script:SourceRoot6)
        @($rows | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f $_.Name, $_.State, $_.Usable, $_.LoginName, $_.Group }) | Should -Be @(
            'Cisco.IOS|Shipped|True|Cisco-IOS-Cred|', 'Cisco.IOSXE|Shipped|True|Cisco-IOS-Cred|', 'Cisco.NXOS|Shipped|True|Cisco-IOS-Cred|', 'PaloAlto.PANOS|Shipped|True|PanOS-Cred|Firewalls')
        @($rows | ForEach-Object { $_.Hint }) | Should -Be @('IOS 15.x', 'IOS-XE 16.x or 17.x (for example Catalyst 9000)', 'Nexus', 'Palo Alto Networks firewall (PAN-OS)')
        foreach ($row in $rows) { $row.LoginNote.Length | Should -BeGreaterThan 40; @($row.Commands).Count | Should -BeGreaterThan 5 }
    }
    It 'suggests a login name made from the platform name, and a sentence about the backup command, when a file names neither' {
        $root = New-PlatformRoot
        $definition = New-ExampleDefinition
        $definition['Defaults'] = [ordered]@{}
        $path = Write-PlatformFile -Folder $root.Shipped -Definition $definition
        [System.IO.File]::WriteAllText((Join-Path $root.Tool 'SHA256SUMS.txt'), ("{0}  platforms/Example.OS.json`n" -f (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash))
        $row = @(Get-PSCatToolsPlatformSummary -ToolRoot $root.Tool)[0]
        $row.State | Should -Be 'Shipped'
        $row.LoginName | Should -BeExactly 'Example.OS-Cred'
        $row.Group | Should -BeExactly ''
        $row.LoginNote | Should -BeExactly 'The account must be allowed to run "show running-config" on the device.'
    }
    It 'refuses a login note that is not one line of text' -ForEach @(
        @{ Value = "two`nlines" }, @{ Value = '' }, @{ Value = ('x' * 601) }, @{ Value = 5 }
    ) {
        $record = Read-Changed -Change { param($d) $d['Defaults']['LoginNote'] = $Value }.GetNewClosure()
        $record.Valid | Should -BeFalse
        ($record.Problems -join ' ') | Should -Match 'Defaults\.LoginNote must be one line of text'
    }

    It 'offers a platform in the menu when its file is added, with its login name, group and note, and changes no script for it' {
        $copy = Copy-ToolWithExample
        foreach ($text in @(Import-ScriptFunction -Path (Join-Path $copy 'Manage-PSCatToolsDevices.ps1') -Name 'Read-PlatformList', 'Get-PlatformText', 'Get-DefaultSecretName', 'Get-PreferredGroup')) { . ([scriptblock]::Create($text)) }
        $script:Platforms = @(); $script:KnownVendors = @()
        Read-PlatformList -ToolRoot $copy | Should -BeExactly ''
        $script:KnownVendors -join ',' | Should -BeExactly 'Cisco.IOS,Cisco.IOSXE,Cisco.NXOS,Example.OS,PaloAlto.PANOS'
        Get-DefaultSecretName -Vendor 'Example.OS' | Should -BeExactly 'Example-Cred'
        (Get-PreferredGroup -Vendor 'Example.OS' -GroupNames 'Access-Switches', 'firewalls' -Fallback 'Access-Switches') -join ',' | Should -BeExactly 'firewalls'
        Get-PlatformText -Vendor 'Example.OS' -Field 'LoginNote' | Should -BeExactly 'The account must be allowed to run "show running-config" on the example device.'
        Get-PlatformText -Vendor 'Example.OS' -Field 'Hint' | Should -BeExactly "Run 'show version'; the first line says Example OS"
        # a platform without a usable file: the answers the menu gave before there were platform files
        Get-DefaultSecretName -Vendor 'Not.There' | Should -BeExactly 'Cisco-IOS-Cred'
        @(Get-PreferredGroup -Vendor 'Not.There' -GroupNames 'Firewalls' -Fallback 'G1') | Should -Be @('G1')
        Get-PlatformText -Vendor 'Not.There' -Field 'LoginNote' | Should -Match 'allowed to show the whole configuration'
    }
    It 'tells the menu what went wrong when no platform file can be read, and then offers no platform' {
        foreach ($text in @(Import-ScriptFunction -Path (Join-Path $script:SourceRoot6 'Manage-PSCatToolsDevices.ps1') -Name 'Read-PlatformList')) { . ([scriptblock]::Create($text)) }
        $script:Platforms = @('x'); $script:KnownVendors = @('x')
        Read-PlatformList -ToolRoot (Join-Path $TestDrive 'no-such-tool-folder') | Should -Match "no platform file could be read|platforms"
        @($script:KnownVendors).Count | Should -Be 0
    }
    It 'offers the added platform in the first-time setup, as number 4, and takes its login name' {
        $copy = Copy-ToolWithExample
        foreach ($text in @(Import-ScriptFunction -Path (Join-Path $copy 'Initialize-PSCatTools.ps1') -Name 'Get-PlatformText', 'Resolve-EntryChoice')) { . ([scriptblock]::Create($text)) }
        $rows = @(Get-PSCatToolsPlatformSummary -ToolRoot $copy | Where-Object { $_.Usable })
        $names = [string[]]@($rows | ForEach-Object { [string]$_.Name })
        Resolve-EntryChoice -Name $names -Answer '4' | Should -BeExactly 'Example.OS'
        Resolve-EntryChoice -Name $names -Answer '5' | Should -BeExactly 'PaloAlto.PANOS'
        Resolve-EntryChoice -Name $names -Answer 'example.os' | Should -BeExactly 'Example.OS'
        Get-PlatformText -Platform 'Example.OS' -Rows $rows -Field 'LoginName' | Should -BeExactly 'Example-Cred'
        Get-PlatformText -Platform 'Example.OS' -Rows $rows -Field 'Group' | Should -BeExactly 'Firewalls'
        Get-PlatformText -Platform 'example.os' -Rows $rows -Field 'LoginName' | Should -BeExactly ''
        Get-PlatformText -Platform 'Example.OS' -Rows @() -Field 'LoginName' | Should -BeExactly ''
    }
    It 'lists the added platform in the prerequisites check and accepts a device of that platform' {
        $copy = Copy-ToolWithExample
        $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($config)
        foreach ($name in 'settings.json', 'activities.json') { Copy-Item -LiteralPath (Join-Path $copy $name) -Destination $config }
        $inventory = '{ "Groups": [], "Devices": [ { "Name": "EX-1", "Address": "192.0.2.61", "VendorProfile": "Example.OS", "Port": 22, "CredentialSecretName": "Example-Cred", "Enabled": true }, { "Name": "ODD-1", "Address": "192.0.2.62", "VendorProfile": "Unknown.OS", "Port": 22, "CredentialSecretName": "Example-Cred", "Enabled": true } ] }'
        [System.IO.File]::WriteAllText((Join-Path $config 'inventory.json'), $inventory)
        # the script prints one table; it is read here as text, one row per line
        $table = (& (Join-Path $copy 'Get-PSCatToolsPrereqs.ps1') -ConfigPath $config 6>$null | Out-String -Width 500)
        $lines = @($table -split "`r?`n")
        @($lines | Where-Object { $_ -match '^Platforms\s' }).Count | Should -Be 5
        @($lines | Where-Object { $_ -match '^Platforms\s+Example\.OS\s+PASS\s+comes with the tool \(platforms\\Example\.OS\.json\): Example firewall' }).Count | Should -Be 1
        $own = @($lines | Where-Object { $_ -match '^Inventory\s+EX-1\s' })
        $own.Count | Should -Be 1
        $own[0] | Should -Match '^Inventory\s+EX-1\s+PASS\s'
        $own[0] | Should -Not -Match 'PROBLEMS'
        $odd = @($lines | Where-Object { $_ -match '^Inventory\s+ODD-1\s' })
        $odd.Count | Should -Be 1
        $odd[0] | Should -Match "^Inventory\s+ODD-1\s+FAIL\s.*VendorProfile 'Unknown\.OS' is not one of Cisco\.IOS, Cisco\.IOSXE, Cisco\.NXOS, Example\.OS, PaloAlto\.PANOS"
        $table | Should -Match 'read-only; nothing was changed'
    }

    It 'records the platform of the device in last-backup.json' {
        foreach ($platform in 'ios', 'panos') {
            $run = Invoke-TestRun -Platform $platform -ActivityName 'Backup.Running'
            @($run.Results).Count | Should -BeGreaterThan 0
            @($run.Results | ForEach-Object { [string]$_.Status }) | Should -Be @('FirstBackup') -Because $platform
            $lastFile = @(Get-ChildItem -LiteralPath $run.Root -Recurse -Filter 'last-backup.json')
            $lastFile.Count | Should -Be 1
            $last = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($lastFile[0].FullName))
            $last.Platform | Should -BeExactly $run.Device.VendorProfile
            @($last.PSObject.Properties.Name) | Should -Be @('Device', 'Folder', 'CheckedUtc', 'Status', 'FileStamp', 'Platform')
        }
    }
    It 'gives the saved-config check the rules of each usable platform file' {
        $map = Get-PSCatToolsPlatformAudit -ToolRoot $script:SourceRoot6
        @($map.Keys | Sort-Object) | Should -Be @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        $map['Cisco.IOS'] | Should -BeExactly 'Cisco'
        $map['Cisco.NXOS'] | Should -BeExactly 'Cisco'
        $map['PaloAlto.PANOS'] | Should -BeExactly 'PanosFile'
        $map.ContainsKey('cisco.ios') | Should -BeFalse
        (Get-PSCatToolsPlatformAudit -ToolRoot (Copy-ToolWithExample))['Example.OS'] | Should -BeExactly 'None'
    }
    It 'chooses the rules of a saved config by the platform its backup recorded' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-BackupFolder -Root $root -Name 'A-CISCO' -Text $script:CiscoText -Platform 'Cisco.IOS'
        New-BackupFolder -Root $root -Name 'B-PANOS' -Text $script:PanosText -Platform 'PaloAlto.PANOS'
        New-BackupFolder -Root $root -Name 'C-EXAMPLE' -Text $script:CiscoText -Platform 'Example.OS'
        # a firewall whose saved text holds nothing the guess looks for: the recorded platform still decides
        New-BackupFolder -Root $root -Name 'D-PANOS-ODD' -Text "config {`n  shared {`n  }`n}`n" -Platform 'PaloAlto.PANOS'
        $map = Get-PSCatToolsPlatformAudit -ToolRoot (Copy-ToolWithExample)
        $audits = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0 -PlatformAudit $map)
        @($audits | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Folder, $_.Platform, $_.Rules, $_.RulesFrom }) | Should -Be @(
            'A-CISCO|Cisco.IOS|Cisco|Platform', 'B-PANOS|PaloAlto.PANOS|PanosFile|Platform', 'C-EXAMPLE|Example.OS|None|Platform', 'D-PANOS-ODD|PaloAlto.PANOS|PanosFile|Platform')
        @($audits[0].Secrets).Count | Should -BeGreaterThan 0
        @($audits[0].Findings).Count | Should -BeGreaterThan 0
        $audits[1].PanOs | Should -BeTrue
        @($audits[1].Secrets).Count | Should -Be 0
        @($audits[1].Findings | ForEach-Object { $_.Id }) | Should -Be @('PANOS')
        # the platform file says None: no Cisco rule is applied to that text, and the result says so once
        @($audits[2].Secrets).Count | Should -Be 0
        @($audits[2].Findings | ForEach-Object { $_.Id }) | Should -Be @('NOCHECK')
        $audits[2].Findings[0].Title | Should -Match 'platform Example\.OS: the secret and weak-setting checks were not applied'
        $audits[2].PanOs | Should -BeFalse
        $audits[3].PanOs | Should -BeTrue
        @($audits[3].Findings | ForEach-Object { $_.Id }) | Should -Contain 'PANOS'
    }
    It 'keeps the guess from the text for a folder of an older backup, for a platform it does not know, and without a list' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-BackupFolder -Root $root -Name 'A-OLD-CISCO' -Text $script:CiscoText
        New-BackupFolder -Root $root -Name 'B-OLD-PANOS' -Text $script:PanosText
        New-BackupFolder -Root $root -Name 'C-GONE' -Text $script:PanosText -Platform 'Removed.OS'
        New-BackupFolder -Root $root -Name 'D-CASE' -Text $script:CiscoText -Platform 'paloalto.panos'
        $map = Get-PSCatToolsPlatformAudit -ToolRoot $script:SourceRoot6
        $withMap = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0 -PlatformAudit $map)
        @($withMap | ForEach-Object { '{0}|{1}|{2}' -f $_.Folder, $_.Rules, $_.RulesFrom }) | Should -Be @('A-OLD-CISCO|Cisco|Text', 'B-OLD-PANOS|PanosFile|Text', 'C-GONE|PanosFile|Text', 'D-CASE|Cisco|Text')
        $without = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0)
        @($without | ForEach-Object { '{0}|{1}|{2}' -f $_.Folder, $_.Rules, $_.RulesFrom }) | Should -Be @('A-OLD-CISCO|Cisco|Text', 'B-OLD-PANOS|PanosFile|Text', 'C-GONE|PanosFile|Text', 'D-CASE|Cisco|Text')
        # a list with a value that is not one of the three rule names is not followed
        $odd = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0 -PlatformAudit @{ 'Removed.OS' = 'Everything' })
        @($odd | Where-Object Folder -eq 'C-GONE')[0].RulesFrom | Should -Be 'Text'
        # a device that was never backed up still gets a row, with no rules
        $never = @(Get-PSCatToolsFleetAudit -BackupRoot $root -DeviceName ([string[]]@('NEVER-1')) -StaleDays 0 -PlatformAudit $map)
        $never[0].HasConfig | Should -BeFalse
        $never[0].Rules | Should -BeExactly ''
    }
    It 'gives the same findings for a Cisco config with and without the recorded platform' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-BackupFolder -Root $root -Name 'A-NEW' -Text $script:CiscoText -Platform 'Cisco.IOSXE'
        New-BackupFolder -Root $root -Name 'B-OLD' -Text $script:CiscoText
        $audits = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0 -PlatformAudit (Get-PSCatToolsPlatformAudit -ToolRoot $script:SourceRoot6))
        (ConvertTo-Json -InputObject @($audits[0].Findings) -Depth 4) | Should -BeExactly (ConvertTo-Json -InputObject @($audits[1].Findings) -Depth 4)
        (ConvertTo-Json -InputObject @($audits[0].Secrets) -Depth 4) | Should -BeExactly (ConvertTo-Json -InputObject @($audits[1].Secrets) -Depth 4)
    }
    It 'passes the platform list to the saved-config check in the tool and in the check script' {
        $toolText = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot6 'Invoke-PSCatToolsReadOnly.ps1'))
        $toolText | Should -Match 'Get-PSCatToolsFleetAudit -BackupRoot \(\[string\]\$settings\.Paths\.BackupRoot\) -DeviceName \$enabledNames -StaleDays \(\[int\]\$settings\.Report\.StaleBackupDays\) -PlatformAudit \$platformAudit'
        $checkText = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot6 'Get-PSCatToolsConfigAudit.ps1'))
        $checkText | Should -Match '\$platformAudit = Get-PSCatToolsPlatformAudit -ToolRoot \$PSScriptRoot'
        $checkText | Should -Match 'Get-PSCatToolsFleetAudit -BackupRoot \$backupRoot -StaleDays \$staleDays -PlatformAudit \$platformAudit'
    }
}

Describe 'your own platform files: approval, and what happens without it' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRoot7 = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        $script:Pwsh = (Get-Process -Id $PID).Path
        function Import-MenuFunction {
            param([string[]]$Name)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:SourceRoot7 'Manage-PSCatToolsDevices.ps1'), [ref]$null, [ref]$null)
            return @($ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($args[0].Name -in $Name) }, $true) | ForEach-Object { $_.Extent.Text })
        }
        foreach ($text in @(Import-MenuFunction -Name 'Get-JsonObjectExtent', 'Get-ApprovalText', 'Get-ZipPlan')) { . ([scriptblock]::Create($text)) }
        $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'

        function New-FullExample {
            # The example of the design plan with a list for every sample job, so that a device of it can run all of them.
            $definition = New-ExampleDefinition
            $definition['Reports'] = [ordered]@{
                Version = @([ordered]@{ Command = 'show version' }); Inventory = @([ordered]@{ Command = 'show inventory' }); Arp = @([ordered]@{ Command = 'show arp' })
                Mac = @([ordered]@{ Command = 'show mac table' }); Interfaces = @([ordered]@{ Command = 'show interfaces' }); Neighbors = @([ordered]@{ Command = 'show lldp neighbors' })
            }
            $definition['CommandSets'] = [ordered]@{ Health = @('show clock', 'show version'); AuthDiscovery = @('show users') }
            return $definition
        }
        function New-ConfigFolder {
            # A settings folder with the sample settings and jobs, one Cisco switch, one device of the example platform, and
            # the example platform file in platforms.local (not approved).
            param($Definition = (New-FullExample))
            $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory((Join-Path $config 'platforms.local'))
            foreach ($name in 'settings.json', 'activities.json') { Copy-Item -LiteralPath (Join-Path $script:SourceRoot7 $name) -Destination $config }
            $inventory = [ordered]@{
                Groups  = @([ordered]@{ Name = 'Access-Switches'; Devices = @('SW-1') }, [ordered]@{ Name = 'Core-Switches'; Devices = @() }, [ordered]@{ Name = 'Firewalls'; Devices = @('EX-1') })
                Devices = @(
                    [ordered]@{ Name = 'SW-1'; Address = '192.0.2.11'; VendorProfile = 'Cisco.IOS'; Port = 22; CredentialSecretName = 'Cisco-IOS-Cred'; Enabled = $true }
                    [ordered]@{ Name = 'EX-1'; Address = '192.0.2.61'; VendorProfile = 'Example.OS'; Port = 22; CredentialSecretName = 'Example-Cred'; Enabled = $true }
                )
            }
            [System.IO.File]::WriteAllText((Join-Path $config 'inventory.json'), (ConvertTo-Json -InputObject $inventory -Depth 6))
            $file = Write-PlatformFile -Folder (Join-Path $config 'platforms.local') -Definition $Definition
            return [pscustomobject]@{ Path = $config; File = $file; Settings = (Join-Path $config 'settings.json') }
        }
        function Approve-Example {
            # What the menu writes when the name is typed: the hash of the file under ApprovedPlatforms in settings.json.
            param($Config, [string]$Name = 'Example.OS')
            $hash = (Get-FileHash -LiteralPath $Config.File -Algorithm SHA256).Hash
            $text = [System.IO.File]::ReadAllText($Config.Settings)
            [System.IO.File]::WriteAllText($Config.Settings, (Get-ApprovalText -Text $text -Name $Name -Sha256 $hash -ApprovedUtc '2026-12-26T12:00:00Z'))
        }
        function Get-Plan {
            param($Config)
            $script:ParentLog.Clear()
            Initialize-PlatformTable -ToolRoot $script:SourceRoot7 -ConfigPath $Config.Path 6>$null
            $settings = (Get-Settings -Path $Config.Settings -Strict $false).Settings
            $inventory = Get-Inventory -Path (Join-Path $Config.Path 'inventory.json') -Strict $false
            $activities = @(Get-Activities -Path (Join-Path $Config.Path 'activities.json'))
            return (Resolve-RunPlan -Inventory $inventory -Activity $activities -Settings $settings -ActivityName @('*') -DeviceFilter $null -GroupFilter $null -OnlyPair $null)
        }
        function Invoke-Tool {
            # The tool as a process of its own, as the menu and a scheduled task start it. Returns its exit code and its lines.
            param([string[]]$Argument)
            $output = & $script:Pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $script:SourceRoot7 'Invoke-PSCatToolsReadOnly.ps1') @Argument 2>&1
            return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($output | ForEach-Object { [string]$_ }) -join "`n") }
        }
    }
    AfterAll { Initialize-PlatformTable -ToolRoot $script:TestSourceRoot }

    Context 'a file that is not approved' {
        It 'fails only the devices of that platform, with PlatformNotApproved, and never resolves or contacts them' {
            $plan = Get-Plan -Config (New-ConfigFolder)
            @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
            @($plan.Work[0].Activities).Count | Should -Be 7
            $failed = @($plan.BlockedResults)
            $failed.Count | Should -Be 7
            @($failed | ForEach-Object { $_.Device } | Sort-Object -Unique) | Should -Be @('EX-1')
            @($failed | ForEach-Object { $_.Status } | Sort-Object -Unique) | Should -Be @('Failed')
            @($failed | ForEach-Object { $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('PlatformNotApproved')
            $failed[0].Message | Should -Match 'platforms\.local\\Example\.OS\.json has not been approved'
            $failed[0].Hint | Should -Match 'choose W'
            $rows = @($plan.Rows | Where-Object { $_.Device -eq 'EX-1' })
            $rows.Count | Should -Be 1
            $rows[0].Scope | Should -Be '(platform)'
            $rows[0].Allowed | Should -BeFalse
            $rows[0].Rule | Should -Be 'PlatformNotApproved'
            @($plan.Rows | Where-Object { ($_.Device -eq 'SW-1') -and (-not $_.Allowed) }).Count | Should -Be 0
            @($script:ParentLog | Where-Object { $_.event -eq 'PlatformNotApproved' }).Count | Should -Be 8   # one for the file, one per job
            Get-PlatformName | Should -Not -Contain 'Example.OS'
            Get-PlatformName -IncludeUnusable | Should -Contain 'Example.OS'
        }
        It 'still refuses a device whose platform has no file at all' {
            $config = New-ConfigFolder
            $text = [System.IO.File]::ReadAllText((Join-Path $config.Path 'inventory.json')).Replace('"Example.OS"', '"Other.OS"')
            [System.IO.File]::WriteAllText((Join-Path $config.Path 'inventory.json'), $text)
            { Get-Plan -Config $config } | Should -Throw -ExpectedMessage "*VendorProfile 'Other.OS' must be one of: Cisco.IOS, Cisco.IOSXE, Cisco.NXOS, PaloAlto.PANOS*"
        }
        It 'does not offer the platform for a new device in the menu or the setup' {
            $config = New-ConfigFolder
            $rows = @(Get-PSCatToolsPlatformSummary -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path)
            $own = @($rows | Where-Object Name -eq 'Example.OS')[0]
            $own.State | Should -Be 'NotApproved'
            $own.Usable | Should -BeFalse
            @($rows | Where-Object { $_.Usable } | ForEach-Object { $_.Name }) | Should -Be @('Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS')
        }
        It 'says so in the pre-flight of the tool, with exit code 2, and writes nothing' {
            $config = New-ConfigFolder
            $before = @(Get-ChildItem -LiteralPath $config.Path -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.FullName, (Get-FileHash -LiteralPath $_.FullName).Hash })
            $run = Invoke-Tool -Argument '-ConfigPath', $config.Path, '-ValidateOnly'
            $run.Exit | Should -Be 2
            $run.Text | Should -Match 'has not been approved, so it is not used'
            $run.Text | Should -Match 'Pre-flight: \d+ command\(s\) checked, 0 blocked by the read-only policy'
            $run.Text | Should -Match 'Pre-flight: 1 device\(s\) will fail because their platform file is not approved or not valid: EX-1 \(Example\.OS\)'
            @(Get-ChildItem -LiteralPath $config.Path -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.FullName, (Get-FileHash -LiteralPath $_.FullName).Hash }) | Should -Be $before
        }
    }

    Context 'an approved file' {
        It 'is used: the device runs every sample job with the commands of its file, and the guard accepts each one' {
            $config = New-ConfigFolder
            Approve-Example -Config $config
            $plan = Get-Plan -Config $config
            @($plan.BlockedResults).Count | Should -Be 0
            @($plan.Work | ForEach-Object { $_.Device.Name } | Sort-Object) | Should -Be @('EX-1', 'SW-1')
            $example = @($plan.Work | Where-Object { $_.Device.Name -eq 'EX-1' })[0]
            @($example.Activities).Count | Should -Be 7
            $rows = @($plan.Rows | Where-Object { $_.Device -eq 'EX-1' })
            @($rows | Where-Object { -not $_.Allowed }).Count | Should -Be 0
            @($rows | ForEach-Object { $_.Command } | Sort-Object -Unique) | Should -Be @('exit', 'show arp', 'show clock', 'show interfaces', 'show inventory', 'show lldp neighbors', 'show mac table', 'show running-config', 'show users', 'show version', 'terminal length 0')
            $example.Profile.GuardRules.AllowAnyShow | Should -BeFalse
            @($script:ParentLog | Where-Object { $_.event -in 'PlatformNotApproved', 'PlatformInvalid' }).Count | Should -Be 0
        }
        It 'passes the pre-flight of the tool with exit code 0' {
            $config = New-ConfigFolder
            Approve-Example -Config $config
            $run = Invoke-Tool -Argument '-ConfigPath', $config.Path, '-ValidateOnly'
            $run.Exit | Should -Be 0
            $run.Text | Should -Not -Match 'will fail because their platform file'
            $run.Text | Should -Match 'EX-1\s+Backup\.Running\s+\S+\s+True\s+\S+\s+show running-config'
        }
        It 'loses its approval when the file is edited afterwards, even by one character' {
            $config = New-ConfigFolder
            Approve-Example -Config $config
            [System.IO.File]::AppendAllText($config.File, ' ')
            $plan = Get-Plan -Config $config
            @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
            @($plan.BlockedResults | ForEach-Object { $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('PlatformNotApproved')
            $plan.BlockedResults[0].Message | Should -Match 'was changed after it was approved, so its approval has ended'
            @(Get-PSCatToolsPlatformSummary -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path | Where-Object Name -eq 'Example.OS')[0].State | Should -Be 'Changed'
        }
        It 'is not approved by the hash of another file, or by an entry for another name' {
            $config = New-ConfigFolder
            $text = [System.IO.File]::ReadAllText($config.Settings)
            [System.IO.File]::WriteAllText($config.Settings, (Get-ApprovalText -Text $text -Name 'Example.OS' -Sha256 ('A' * 64) -ApprovedUtc '2026-12-26T12:00:00Z'))
            @((Get-Plan -Config $config).BlockedResults | ForEach-Object { $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('PlatformNotApproved')
            $other = New-ConfigFolder
            Approve-Example -Config $other -Name 'Example.Other'
            @((Get-Plan -Config $other).BlockedResults | ForEach-Object { $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('PlatformNotApproved')
        }
    }

    Context 'hostile files' {
        It 'refuses <Case>, whatever the file lists, and the device fails with PlatformInvalid although the file was approved' -ForEach @(
            @{ Case = 'a blocked verb as the backup command'; Change = { param($d) $d['Backup']['RunningConfig'] = 'copy running-config tftp://192.0.2.9/x' }; Rule = '.' }
            @{ Case = 'configure terminal as an extra command'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('configure terminal') }; Rule = '.' }
            @{ Case = 'reload in a command set'; Change = { param($d) $d['CommandSets']['Health'] = @('show clock', 'reload in 5') }; Rule = 'BlockedVerb' }
            @{ Case = 'delete as a report command'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'delete flash:config.text' }) }; Rule = 'BlockedVerb' }
            @{ Case = 'set as an extra command'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('set system hostname x') }; Rule = '.' }
            @{ Case = 'a redirect after a show command'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'show version | redirect tftp://192.0.2.9/x' }) }; Rule = '.' }
            @{ Case = 'a redirect with > in a show command'; Change = { param($d) $d['CommandSets']['Health'] = @('show running-config > flash:x') }; Rule = '.' }
            @{ Case = 'a second command hidden behind a semicolon'; Change = { param($d) $d['CommandSets']['Health'] = @('show clock ; reload') }; Rule = '.' }
            @{ Case = 'a pipe to a command that writes'; Change = { param($d) $d['Reports']['Arp'] = @([ordered]@{ Command = 'show arp | tee flash:arp.txt' }) }; Rule = '.' }
            @{ Case = 'a pipe hidden in a backup command'; Change = { param($d) $d['Backup']['RunningConfig'] = 'show running-config | append flash:x' }; Rule = '.' }
            @{ Case = 'an extra command that leaves the session'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('logout') }; Rule = '.' }
            @{ Case = 'enable as an extra command'; Change = { param($d) $d['ExtraReadOnlyCommands'] = @('enable') }; Rule = '.' }
        ) {
            $definition = New-FullExample
            & $Change $definition
            $config = New-ConfigFolder -Definition $definition
            $record = @(Get-PSCatToolsPlatform -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path | Where-Object Name -eq 'Example.OS')[0]
            if ($record.Valid) {
                # the form of the file is right: then the guard is what refuses it
                $report = @(Get-PlatformReport -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path -Name 'Example.OS')[0]
                $report.Refused | Should -BeGreaterThan 0
                $report.Passed | Should -BeFalse
                @($report.Commands | Where-Object { -not $_.Allowed })[0].Rule | Should -Match $Rule
                Approve-Example -Config $config
            }
            $plan = Get-Plan -Config $config
            @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
            @($plan.BlockedResults | ForEach-Object { $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('PlatformInvalid')
            Get-PlatformName | Should -Not -Contain 'Example.OS'
        }
        It 'refuses a paging command that is not on the list in the tool' -ForEach @(
            @{ Paging = 'terminal pager 0' }, @{ Paging = 'set cli scripting-mode on' }, @{ Paging = 'screen-length 0 temporary' }, @{ Paging = 'no page' }
        ) {
            $definition = New-FullExample
            $definition['Session']['PagingCommand'] = $Paging
            $config = New-ConfigFolder -Definition $definition
            $record = @(Get-PSCatToolsPlatform -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path | Where-Object Name -eq 'Example.OS')[0]
            $refusedByForm = -not $record.Valid
            $refusedByGuard = $false
            if ($record.Valid) { $refusedByGuard = (@(Get-PlatformReport -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path -Name 'Example.OS')[0].Refused -gt 0) }
            ($refusedByForm -or $refusedByGuard) | Should -BeTrue
        }
        It 'accepts set cli pager off as the paging command of your own file, and nothing else that starts with set' {
            $definition = New-FullExample
            $definition['Session']['PagingCommand'] = 'set cli pager off'
            $config = New-ConfigFolder -Definition $definition
            $report = @(Get-PlatformReport -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path -Name 'Example.OS')[0]
            $report.Problems | Should -BeNullOrEmpty
            $report.Refused | Should -Be 0
            # the exception is for the paging command of that platform only: the same words as a job command are refused
            (Test-ReadOnlyCommand -Command 'set cli pager on' -Rules (New-GuardRule -Name 'Example.OS' -PagingCommand 'set cli pager off')).Allowed | Should -BeFalse
        }
        It 'refuses a slow pattern, a wildcard in a command, a reused name and a name that differs only by case' {
            (Read-Changed -Change { param($d) $d['Errors'] = @('(a+)+$') }).Valid | Should -BeFalse
            (Read-Changed -Change { param($d) $d['Secrets'] = @('(a+)+$') }).Valid | Should -BeFalse
            (Read-Changed -Change { param($d) $d['ExtraReadOnlyCommands'] = @('display *') }).Valid | Should -BeFalse
            $config = New-ConfigFolder
            $twin = New-FullExample
            $twin['Name'] = 'cisco.ios'
            $null = Write-PlatformFile -Folder (Join-Path $config.Path 'platforms.local') -FileName 'cisco.ios.json' -Definition $twin
            $record = @(Get-PSCatToolsPlatform -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path | Where-Object { ([string]$_.Source -eq 'Local') -and ([string]$_.FileName -ceq 'cisco.ios.json') })[0]
            $record.Valid | Should -BeFalse
            ($record.Problems -join ' ') | Should -Match 'belongs to a platform that comes with the tool'
            # the platform that comes with the tool is untouched, and its devices run
            $plan = Get-Plan -Config $config
            @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
            $script:PlatformTable['Cisco.IOS'].Source | Should -Be 'Shipped'
            $script:PlatformUnusable.ContainsKey('cisco.ios') | Should -BeFalse
        }
        It 'cannot switch the configuration-mode alarm off or make the built-in secret rules hide less' {
            $definition = New-FullExample
            $definition['Session']['ConfigModePromptPattern'] = 'never-matches-anything-\d{40}'
            $definition['Session']['SampleConfigPrompts'] = @()
            $definition['Secrets'] = @('^nothing-here$')
            $config = New-ConfigFolder -Definition $definition
            $record = @(Get-PSCatToolsPlatform -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path | Where-Object Name -eq 'Example.OS')[0]
            if ($record.Valid) {
                Approve-Example -Config $config
                $plan = Get-Plan -Config $config
                $trip = [regex]::new([string](@($plan.Work | Where-Object { $_.Device.Name -eq 'EX-1' })[0].Profile.ConfigPromptPattern))
                $trip.IsMatch('fw01(config)#') | Should -BeTrue
                $trip.IsMatch('fw01(config-if)#') | Should -BeTrue
            }
            (Hide-PSCatToolsConfigSecret -Text 'enable password 0 made-up-secret-2' -ExtraPattern @('^nothing-here$')) | Should -Not -Match 'made-up-secret-2'
        }
    }

    Context 'the offline listing of the tool (-ListPlatforms, -PlatformFile)' {
        It 'lists the four platforms that come with the tool with exit code 0, and needs no settings or list of devices' {
            $empty = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($empty)
            $run = Invoke-Tool -Argument '-ConfigPath', $empty, '-ListPlatforms'
            $run.Exit | Should -Be 0
            foreach ($name in 'Cisco.IOS', 'Cisco.IOSXE', 'Cisco.NXOS', 'PaloAlto.PANOS') { $run.Text | Should -Match ("== " + [regex]::Escape($name) + "  \[comes with the tool\]") }
            $run.Text | Should -Match 'BROAD PERMISSION: AllowAnyShow'
            $run.Text | Should -Match 'BROAD PERMISSION: SupportsEnable'
            $run.Text | Should -Not -Match 'REFUSED'
            @(Get-ChildItem -LiteralPath $empty -Recurse -Force).Count | Should -Be 0
        }
        It 'shows every command of your file and what the guard says, with exit code 2 when one is refused' {
            $definition = New-FullExample
            $definition['ExtraReadOnlyCommands'] = @('display health', 'delete flash:x')
            $config = New-ConfigFolder -Definition $definition
            $run = Invoke-Tool -Argument '-ConfigPath', $config.Path, '-ListPlatforms', '-PlatformName', 'Example.OS'
            $run.Exit | Should -Be 2
            $run.Text | Should -Match '== Example\.OS  \[your file, NOT APPROVED'
            $run.Text | Should -Match 'Broad permissions: none found\. Only the commands listed below can be sent\. The patterns under "What else this file decides" were tried on a few sample lines only'
            $run.Text | Should -Match 'Extra\s+display health\s+allowed'
            $run.Text | Should -Match 'Extra\s+delete flash:x\s+REFUSED \(BlockedVerb\)'
            $run.Text | Should -Match 'RESULT : 1 command\(s\) refused'
            $run.Text | Should -Not -Match 'Cisco\.IOS'
            $hash = (Get-FileHash -LiteralPath $config.File -Algorithm SHA256).Hash
            $run.Text | Should -Match ("SHA-256: " + $hash)
        }
        It 'checks one file wherever it is, approves nothing, and ends with 3 for a name that is not there' {
            $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($folder)
            $file = Write-PlatformFile -Folder $folder -Definition (New-FullExample)
            $run = Invoke-Tool -Argument '-ConfigPath', $folder, '-PlatformFile', $file
            $run.Exit | Should -Be 0
            $run.Text | Should -Match 'RESULT : the form of the file is right and the read-only guard accepts every command it lists\.'
            @(Get-ChildItem -LiteralPath $folder -Recurse -File).Count | Should -Be 1
            (Invoke-Tool -Argument '-ConfigPath', $folder, '-ListPlatforms', '-PlatformName', 'Not.There').Exit | Should -Be 3
            (Invoke-Tool -Argument '-ConfigPath', $folder, '-ListPlatforms', '-ValidateOnly').Exit | Should -Be 3
            (Invoke-Tool -Argument '-ConfigPath', $folder, '-PlatformName', 'Cisco.IOS', '-ValidateOnly').Exit | Should -Be 3
        }
        It 'refuses a file of your own that takes the name of a platform that comes with the tool' {
            $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($folder)
            $definition = New-FullExample
            $definition['Name'] = 'PaloAlto.PANOS'
            $file = Write-PlatformFile -Folder $folder -FileName 'PaloAlto.PANOS.json' -Definition $definition
            $report = @(Get-PlatformReport -ToolRoot $script:SourceRoot7 -File $file)[0]
            $report.Passed | Should -BeFalse
            ($report.Problems -join ' ') | Should -Match 'belongs to a platform that comes with the tool'
        }
    }

    Context 'the approval in settings.json' {
        BeforeAll { $script:SettingsText = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot7 'settings.json')) }
        It 'adds ApprovedPlatforms to the sample settings and changes nothing else' {
            $new = Get-ApprovalText -Text $script:SettingsText -Name 'Example.OS' -Sha256 ('ab' * 32) -ApprovedUtc '2026-12-26T12:00:00Z'
            $new.StartsWith($script:SettingsText.TrimEnd().TrimEnd('}').TrimEnd()) | Should -BeTrue
            $after = ConvertFrom-Json -InputObject $new -AsHashtable -DateKind String
            $after['ApprovedPlatforms']['Example.OS']['Sha256'] | Should -BeExactly ('AB' * 32)
            $after['ApprovedPlatforms']['Example.OS']['ApprovedUtc'] | Should -BeExactly '2026-12-26T12:00:00Z'
            $before = ConvertFrom-Json -InputObject $script:SettingsText -AsHashtable -DateKind String
            $after.Remove('ApprovedPlatforms')
            (ConvertTo-Json -InputObject $after -Depth 20 -Compress) | Should -BeExactly (ConvertTo-Json -InputObject $before -Depth 20 -Compress)
            # the tool reads the new file
            $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($path, $new)
            (Get-Settings -Path $path -Strict $false).Settings['ApprovedPlatforms']['Example.OS']['Sha256'] | Should -BeExactly ('AB' * 32)
        }
        It 'replaces the entry of the same name, keeps the others, and keeps the line ends of the file' {
            $first = Get-ApprovalText -Text $script:SettingsText.Replace("`r`n", "`n").Replace("`n", "`r`n") -Name 'One.OS' -Sha256 ('1' * 64) -ApprovedUtc '2026-12-01T00:00:00Z'
            $second = Get-ApprovalText -Text $first -Name 'Two.OS' -Sha256 ('2' * 64) -ApprovedUtc '2026-12-02T00:00:00Z'
            $third = Get-ApprovalText -Text $second -Name 'one.os' -Sha256 ('3' * 64) -ApprovedUtc '2026-12-03T00:00:00Z'
            $doc = ConvertFrom-Json -InputObject $third -AsHashtable
            @($doc['ApprovedPlatforms'].Keys | Sort-Object) | Should -Be @('one.os', 'Two.OS')
            $doc['ApprovedPlatforms']['one.os']['Sha256'] | Should -BeExactly ('3' * 64)
            $doc['ApprovedPlatforms']['Two.OS']['Sha256'] | Should -BeExactly ('2' * 64)
            ($third -replace "`r`n", '').Contains("`n") | Should -BeFalse
            [regex]::Matches($third, '"ApprovedPlatforms"').Count | Should -Be 1
        }
        It 'works on a file that holds only {} and on one with braces inside a text' {
            (ConvertFrom-Json -InputObject (Get-ApprovalText -Text '{}' -Name 'A.B' -Sha256 ('c' * 64) -ApprovedUtc 'x') -AsHashtable)['ApprovedPlatforms']['A.B']['Sha256'] | Should -BeExactly ('C' * 64)
            $odd = '{ "SecretVaultName": "a } \" { b", "ApprovedPlatforms": { "Old.OS": { "Sha256": "' + ('d' * 64) + '" } }, "Paths": { "BackupRoot": "x" } }'
            $doc = ConvertFrom-Json -InputObject (Get-ApprovalText -Text $odd -Name 'New.OS' -Sha256 ('e' * 64) -ApprovedUtc 'x') -AsHashtable
            $doc['SecretVaultName'] | Should -BeExactly 'a } " { b'
            $doc['Paths']['BackupRoot'] | Should -BeExactly 'x'
            @($doc['ApprovedPlatforms'].Keys | Sort-Object) | Should -Be @('New.OS', 'Old.OS')
        }
        It 'writes nothing and gives the lines to add by hand when the file cannot be edited safely' -ForEach @(
            @{ Text = "{ // a comment`n  `"SchemaVersion`": 1 }"; Like = '*cannot be edited by this menu*Add this by hand*"ApprovedPlatforms": { "Example.OS": { "Sha256"*' }
            @{ Text = '{ "ApprovedPlatforms": [ ] }'; Like = '*not a JSON object*' }
            @{ Text = '[ 1, 2 ]'; Like = '*does not hold a JSON object*' }
        ) {
            { Get-ApprovalText -Text $Text -Name 'Example.OS' -Sha256 ('a' * 64) -ApprovedUtc 'x' } | Should -Throw -ExpectedMessage $Like
        }
        It 'refuses a name or a hash that is not one' {
            { Get-ApprovalText -Text '{}' -Name 'bad name' -Sha256 ('a' * 64) -ApprovedUtc 'x' } | Should -Throw -ExpectedMessage '*is not a platform name*'
            { Get-ApprovalText -Text '{}' -Name 'A.B' -Sha256 'abc' -ApprovedUtc 'x' } | Should -Throw -ExpectedMessage '*not a SHA-256 hash*'
        }
        It 'is checked by the tool: a wrong entry is refused with a pointer to the menu' -ForEach @(
            @{ Entry = '"ApprovedPlatforms": { "Example.OS": { "Sha256": "abc" } }'; Like = '*ApprovedPlatforms.Example.OS.Sha256 must be the SHA-256 hash*' }
            @{ Entry = '"ApprovedPlatforms": { "Example.OS": "yes" }'; Like = '*ApprovedPlatforms.Example.OS must be a JSON object*' }
            @{ Entry = '"ApprovedPlatforms": { "bad name": { "Sha256": "x" } }'; Like = "*'bad name', which is not a platform name*" }
            @{ Entry = '"ApprovedPlatforms": { "Example.OS": { "Sha256": "' + ('a' * 64) + '", "Trusted": true } }'; Like = "*unknown key 'Trusted'*" }
            @{ Entry = '"ApprovedPlatforms": 5'; Like = '*ApprovedPlatforms must be a JSON object*' }
        ) {
            $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($path, ('{ "SchemaVersion": 1, ' + $Entry + ' }'))
            { Get-Settings -Path $path -Strict $false } | Should -Throw -ExpectedMessage $Like
        }
        It 'has the menu ask for the typed name, compare the hash that was shown, and write only then' {
            $menu = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot7 'Manage-PSCatToolsDevices.ps1'))
            $body = [regex]::Match($menu, '(?s)function Invoke-PlatformMenu \{.*?\r?\n\}\r?\n').Value
            $typed = $body.IndexOf('if ($typed -cne [string]$row.Name) {', [System.StringComparison]::Ordinal)
            $refusedExit = $body.IndexOf('if ($listing.Exit -ne 0) {', [System.StringComparison]::Ordinal)
            $compare = $body.IndexOf('The file changed while it was shown', [System.StringComparison]::Ordinal)
            $save = $body.IndexOf('Save-PlatformApproval -Name', [System.StringComparison]::Ordinal)
            $refusedExit | Should -BeGreaterThan 0
            $typed | Should -BeGreaterThan $refusedExit
            $compare | Should -BeGreaterThan $typed
            $save | Should -BeGreaterThan $compare
            [regex]::Matches($menu, 'Save-PlatformApproval -Name').Count | Should -Be 1
            $menu | Should -Match "\`$choice -eq 'W'\) \{\s+Invoke-PlatformMenu"
            $menu | Should -Match '(?s)function Save-PlatformApproval \{.*?ShouldProcess\(\$settingsPath, \$summary\).*?\[System\.IO\.File\]::Copy\(\$settingsPath, \$backupPath, \$false\).*?Read-back check FAILED'
        }
    }

    Context 'the zip export and the secret patterns' {
        It 'puts your platform files into the zip plan, and nothing else from that folder' {
            $config = New-ConfigFolder
            [System.IO.File]::WriteAllText((Join-Path $config.Path 'platforms.local/notes.txt'), 'x')
            $script:ConfigDir = $config.Path
            $script:ZipSkipped = [System.Collections.Generic.List[string]]::new()
            $plan = @(Get-ZipPlan -BackupRoot '')
            @($plan | ForEach-Object { $_.Entry }) | Should -Contain 'Config/platforms.local/Example.OS.json'
            @($plan | ForEach-Object { $_.Entry }) | Should -Contain 'Config/settings.json'
            @($plan | Where-Object { $_.Entry -like '*notes.txt' }).Count | Should -Be 0
            ($script:ZipSkipped -join '|') | Should -Match 'platforms\.local\\notes\.txt \(not a platform file\)'
        }
        It 'hides what a Secrets pattern of the platform file matches, after the built-in rules' {
            Hide-PSCatToolsExtraSecret -Text 'api-token abc123 for collector' -Pattern @('^api-token\s+(?<val>\S+)') | Should -BeExactly 'api-token <hidden> for collector'
            Hide-PSCatToolsExtraSecret -Text 'shared-phrase open sesame' -Pattern @('^shared-phrase') | Should -BeExactly 'shared-phrase <hidden>'
            Hide-PSCatToolsExtraSecret -Text 'hostname fw01' -Pattern @('^api-token\s+(?<val>\S+)') | Should -BeExactly 'hostname fw01'
            Hide-PSCatToolsExtraSecret -Text 'API-TOKEN abc123' -Pattern @('^api-token\s+(?<val>\S+)') | Should -BeExactly 'API-TOKEN <hidden>'
            Hide-PSCatToolsExtraSecret -Text 'x' -Pattern @() | Should -BeExactly 'x'
            Hide-PSCatToolsConfigSecret -Text '  api-token abc123' -ExtraPattern @('^api-token\s+(?<val>\S+)') | Should -BeExactly '  api-token <hidden>'
            # without the pattern the built-in rules leave this made-up line alone, so the pattern is what hides it
            Hide-PSCatToolsConfigSecret -Text 'shared-phrase open sesame' | Should -BeExactly 'shared-phrase open sesame'
            Hide-PSCatToolsConfigSecret -Text 'shared-phrase open sesame' -ExtraPattern @('^shared-phrase') | Should -BeExactly 'shared-phrase <hidden>'
        }
        It 'hides the whole line when a pattern cannot be used or takes too long' {
            Hide-PSCatToolsExtraSecret -Text 'api-token abc123' -Pattern @('(') | Should -Match '^<hidden: a Secrets pattern'
            $slow = Hide-PSCatToolsExtraSecret -Text (('a' * 40) + '!') -Pattern @('^(a+)+$')
            $slow | Should -Match '^<hidden: a Secrets pattern'
            $slow | Should -Not -Match 'aaaa'
        }
        It 'uses the patterns of the platform in the diff of a report and in the saved-config search' {
            $diff = "--- a/running-config (previous)`n+++ b/running-config (20261226-000000 UTC)`n hostname fw01`n-shared-phrase open sesame`n+shared-phrase new words`n+enable password 0 made-up-secret-3"
            $plain = Hide-DiffSecret -DiffText $diff
            $plain | Should -Match 'open sesame'
            $plain | Should -Not -Match 'made-up-secret-3'
            $masked = Hide-DiffSecret -DiffText $diff -ExtraPattern @('^shared-phrase')
            $masked | Should -Not -Match 'open sesame|new words|made-up-secret-3'
            $masked | Should -Match '(?m)^-shared-phrase <hidden>$'
            $masked | Should -Match '(?m)^ hostname fw01$'
            $definition = New-FullExample
            $definition['Secrets'] = @('^shared-phrase')
            $config = New-ConfigFolder -Definition $definition
            (Get-PSCatToolsPlatformSecret -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path).Count | Should -Be 0     # not approved: not used
            Approve-Example -Config $config
            $map = Get-PSCatToolsPlatformSecret -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path
            @($map['Example.OS']) | Should -Be @('^shared-phrase')
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory((Join-Path $root 'EX-1/Current'))
            [System.IO.File]::WriteAllText((Join-Path $root 'EX-1/Current/running-config.txt'), "hostname fw01`nshared-phrase open sesame`nend`n")
            [System.IO.File]::WriteAllText((Join-Path $root 'EX-1/last-backup.json'), '{ "Device": "EX-1", "Folder": "EX-1", "CheckedUtc": "2026-12-01T03:00:00.0000000Z", "Status": "Unchanged", "Platform": "Example.OS" }')
            @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern 'shared-phrase')[0].Text | Should -BeExactly 'shared-phrase open sesame'
            @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern 'shared-phrase' -PlatformSecret $map)[0].Text | Should -BeExactly 'shared-phrase <hidden>'
            Initialize-PlatformTable -ToolRoot $script:SourceRoot7 -ConfigPath $config.Path 6>$null
            Get-PlatformSecretPattern -Vendor 'Example.OS' | Should -Be @('^shared-phrase')
            @(Get-PlatformSecretPattern -Vendor 'Cisco.IOS').Count | Should -Be 0
        }
    }
}

Describe 'tools for the author of a platform file' {
    BeforeAll {
        $script:SourceRoot8 = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        $script:DocsRoot8 = (Resolve-Path (Join-Path $PSScriptRoot '../docs')).Path
        $script:Pwsh8 = (Get-Process -Id $PID).Path
        function Invoke-AuthorTool {
            param([string[]]$Argument)
            $output = & $script:Pwsh8 -NoLogo -NoProfile -NonInteractive -File (Join-Path $script:SourceRoot8 'Test-PSCatToolsPlatform.ps1') @Argument 2>&1
            return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($output | ForEach-Object { [string]$_ }) -join "`n") }
        }
        function New-WorkFolder {
            $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($folder)
            return $folder
        }
        function Get-ReplayFolder { return @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'PSCatTools-replay-*' | ForEach-Object { $_.FullName }) }
        $script:SessionText = '{ "Prompt": "fw01>", "Banner": "Example OS 9.1 - made up", "Rejected": "% Invalid input", "Answers": { "terminal length 0": "", "show running-config": [ "! made up", "hostname fw01", "interface eth0", "end" ], "show version": "Example OS 9.1\nUptime 3 days", "show lldp neighbors": "Neighbors: 0", "show clock": "12:00:00 UTC", "show users": "backupuser cli" } }'
    }

    It 'ships a template that is a valid platform file under its own name and explains every key a file can have' {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        Copy-Item -LiteralPath (Join-Path $script:DocsRoot8 'platform-template.json') -Destination $path
        $record = Read-PSCatToolsPlatformFile -Path $path -Source 'Local'
        $record.Problems | Should -BeNullOrEmpty
        $record.Notes | Should -BeNullOrEmpty
        $record.Valid | Should -BeTrue
        $record.Definition['AllowAnyShow'] | Should -BeFalse
        $template = [System.IO.File]::ReadAllText($path)
        foreach ($key in 'SchemaVersion', 'Name', 'DisplayName', 'Hint', 'Defaults', 'Session', 'Backup', 'Reports', 'CommandSets', 'ExtraReadOnlyCommands', 'AllowAnyShow', 'Errors', 'Secrets', 'ReportSummary', 'Audit',
            'CredentialSecretName', 'Group', 'LoginNote', 'PromptPattern', 'ConfigModePromptPattern', 'PagingCommand', 'ExitCommand', 'SamplePrompts', 'SampleConfigPrompts', 'RunningConfig', 'StartupConfig', 'Complete', 'RequiredLines', 'IgnoreInDiff') {
            $template | Should -Match ('"_?' + $key + '"\s*:') -Because $key
        }
    }
    It 'checks a file and says how to go on, without a session and without writing anything' {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        Copy-Item -LiteralPath (Join-Path $script:DocsRoot8 'platform-template.json') -Destination $path
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-ConfigPath', $folder
        $run.Exit | Should -Be 0
        $run.Text | Should -Match 'STEP 1: CHECK'
        $run.Text | Should -Match 'RESULT : the form of the file is right and the read-only guard accepts every command it lists\.'
        $run.Text | Should -Match 'approve it in the menu \(option W\)'
        $run.Text | Should -Not -Match 'STEP 2'
        @(Get-ChildItem -LiteralPath $folder -Recurse -File).Count | Should -Be 1
    }
    It 'stops after the check, with exit code 2, when the guard refuses a command of the file' {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        $text = [System.IO.File]::ReadAllText((Join-Path $script:DocsRoot8 'platform-template.json')).Replace('"ExtraReadOnlyCommands": []', '"ExtraReadOnlyCommands": [ "reload" ]')
        [System.IO.File]::WriteAllText($path, $text)
        $session = Join-Path $folder 'session.json'
        [System.IO.File]::WriteAllText($session, $script:SessionText)
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-SessionFile', $session, '-ConfigPath', $folder
        $run.Exit | Should -Be 2
        $run.Text | Should -Match 'Extra\s+reload\s+REFUSED'
        $run.Text | Should -Match 'did not pass the check'
        $run.Text | Should -Not -Match 'STEP 2'
    }
    It 'replays a saved session: shows what the tool would send, how each job ends and what it stores, then removes its folder' {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        Copy-Item -LiteralPath (Join-Path $script:DocsRoot8 'platform-template.json') -Destination $path
        $session = Join-Path $folder 'session.json'
        [System.IO.File]::WriteAllText($session, $script:SessionText)
        $before = @(Get-ReplayFolder)
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-SessionFile', $session, '-ConfigPath', $folder
        $run.Text | Should -Match 'REPLAY RESULT: every job succeeded with these answers\.'
        $run.Exit | Should -Be 0
        $sent = @([regex]::Matches($run.Text, '(?m)^  > (.+)$') | ForEach-Object { $_.Groups[1].Value.Trim() })
        $sent | Should -Be @('terminal length 0', 'show running-config', 'show version', 'show lldp neighbors', 'show clock', 'show version', 'show users', 'exit')
        $run.Text | Should -Match 'Backup\s+FirstBackup'
        $run.Text | Should -Match 'Backups[\\/]fw01[\\/]Current[\\/]running-config\.txt\s+\(4 line\(s\)\)'
        $run.Text | Should -Not -Match 'no answer for'
        @(Get-ReplayFolder) | Should -Be $before
        @(Get-ChildItem -LiteralPath $folder -Recurse -File).Count | Should -Be 2
    }
    It 'ends with exit code 1 and names the reason when the saved answers do not fit the file: <Case>' -ForEach @(
        @{ Case = 'a configuration without its last line'; Old = '"interface eth0", "end"'; New = '"interface eth0"'; Like = 'Backup\s+Failed' }
        @{ Case = 'a configuration without a required line'; Old = '"hostname fw01", '; New = ''; Like = 'Backup\s+Failed' }
        @{ Case = 'a command the device rejects'; Old = '"show clock": "12:00:00 UTC"'; New = '"show clock": "% Invalid input"'; Like = 'Set\.Health\s+Failed' }
        @{ Case = 'a command with no saved answer'; Old = ', "show users": "backupuser cli"'; New = ''; Like = 'no answer for[^\n]*\n\s+show users' }
        @{ Case = 'a prompt the pattern does not know'; Old = '"Prompt": "fw01>"'; New = '"Prompt": "fw01 $"'; Like = 'Failed' }
        @{ Case = 'a configuration-mode prompt'; Old = '"Prompt": "fw01>"'; New = '"Prompt": "fw01#"'; Like = 'Failed' }
    ) {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        Copy-Item -LiteralPath (Join-Path $script:DocsRoot8 'platform-template.json') -Destination $path
        $session = Join-Path $folder 'session.json'
        $script:SessionText.Contains($Old) | Should -BeTrue
        [System.IO.File]::WriteAllText($session, $script:SessionText.Replace($Old, $New))
        $before = @(Get-ReplayFolder)
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-SessionFile', $session, '-ConfigPath', $folder
        $run.Exit | Should -Be 1
        $run.Text | Should -Match $Like
        $run.Text | Should -Match 'REPLAY RESULT: \d+ job\(s\) did not succeed'
        @(Get-ReplayFolder) | Should -Be $before
    }
    It 'replays the recorded answers of <Platform> with the platform file that comes with the tool, and every job succeeds' -ForEach @(
        @{ Platform = 'ios'; File = 'Cisco.IOS.json' }, @{ Platform = 'iosxe'; File = 'Cisco.IOSXE.json' }, @{ Platform = 'nxos'; File = 'Cisco.NXOS.json' }, @{ Platform = 'panos'; File = 'PaloAlto.PANOS.json' }
    ) {
        # The same answers the recorded-behaviour tests use. A shipped file is checked under a name of its own, as an
        # author would do with a copy: the check refuses a file that takes the name of a platform that comes with the tool.
        $answers = (ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data/sim/answers.json') -Raw) -AsHashtable)['Platforms'][$Platform]
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Copy.Of.json'
        $text = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot8 "platforms/$File")) -replace '"Name":\s*"[^"]+"', '"Name": "Copy.Of"' -replace '"SupportsEnable":\s*true,?', ''
        [System.IO.File]::WriteAllText($path, $text)
        $session = Join-Path $folder 'session.json'
        [System.IO.File]::WriteAllText($session, (ConvertTo-Json -InputObject ([ordered]@{ Prompt = [string]$answers['Prompt']; Banner = [string]$answers['Motd']; Rejected = @($answers['Invalid']); Answers = $answers['Answers'] }) -Depth 6))
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-SessionFile', $session, '-ConfigPath', $folder
        $run.Text | Should -Match 'REPLAY RESULT: every job succeeded with these answers\.'
        $run.Exit | Should -Be 0
    }
    It 'refuses a session file that is not in the form the guide describes' -ForEach @(
        @{ Text = '{ "Answers": {} }'; Like = 'needs a Prompt' }, @{ Text = '{ "Prompt": "fw01>" }'; Like = 'needs Answers' }
        @{ Text = '{ "Prompt": "fw01>", "Answers": {}, "Password": "x" }'; Like = "unknown key 'Password'" }, @{ Text = 'not json'; Like = 'not valid JSON' }
    ) {
        $folder = New-WorkFolder
        $path = Join-Path $folder 'Example.OS.json'
        Copy-Item -LiteralPath (Join-Path $script:DocsRoot8 'platform-template.json') -Destination $path
        $session = Join-Path $folder 'session.json'
        [System.IO.File]::WriteAllText($session, $Text)
        $run = Invoke-AuthorTool -Argument '-Path', $path, '-SessionFile', $session, '-ConfigPath', $folder
        $run.Exit | Should -Be 3
        $run.Text | Should -Match $Like
    }
    It 'never reaches Posh-SSH: the three commands are stand-ins of the script, checked before the replay starts' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot8 'Test-PSCatToolsPlatform.ps1'))
        foreach ($name in 'New-SSHSession', 'New-SSHShellStream', 'Remove-SSHSession') { $text | Should -Match ("(?m)^function " + $name + " \{") }
        $check = $text.IndexOf("is not the one this script defines, so the replay was not started", [System.StringComparison]::Ordinal)
        $start = $text.IndexOf('$work = Invoke-DeviceWork', [System.StringComparison]::Ordinal)
        $check | Should -BeGreaterThan 0
        $start | Should -BeGreaterThan $check
        $text | Should -Not -Match 'Import-Module[^\r\n]*Posh-SSH'
        $text | Should -Not -Match 'Get-Secret|Unlock-SecretStore'
    }
    It 'does nothing and ends with 3 when the tool is started with -LoadOnly instead of being dot-sourced' {
        $folder = New-WorkFolder
        $output = & $script:Pwsh8 -NoLogo -NoProfile -NonInteractive -File (Join-Path $script:SourceRoot8 'Invoke-PSCatToolsReadOnly.ps1') -ConfigPath $folder -LoadOnly 2>&1
        $LASTEXITCODE | Should -Be 3
        (@($output | ForEach-Object { [string]$_ }) -join ' ') | Should -Match '-LoadOnly is only for a script that dot-sources this one'
        @(Get-ChildItem -LiteralPath $folder -Recurse -Force).Count | Should -Be 0
    }
    It 'lists the author tool in SHA256SUMS.txt and in the guide' {
        [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot8 'SHA256SUMS.txt')) | Should -Match '(?m)^[0-9A-F]{64}  Test-PSCatToolsPlatform\.ps1$'
        $guide = [System.IO.File]::ReadAllText((Join-Path $script:DocsRoot8 'platform-guide.md'))
        foreach ($word in 'Test-PSCatToolsPlatform.ps1', 'platform-template.json', 'platforms.local', 'PlatformNotApproved', 'PlatformInvalid', 'AllowAnyShow', 'SessionFile', 'option W', '-ListPlatforms') { $guide | Should -Match ([regex]::Escape($word)) -Because $word }
    }
}

Describe 'menu option W, from the list to the written approval' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRootW = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        # every function of the menu, loaded through the AST: the menu's own code never runs
        $menuAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:SourceRootW 'Manage-PSCatToolsDevices.ps1'), [ref]$null, [ref]$null)
        foreach ($fn in $menuAst.FindAll({ ($args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]) }, $false)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
        $script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $script:PwshPath = (Get-Process -Id $PID).Path
        $script:ToolPath = Join-Path $script:SourceRootW 'Invoke-PSCatToolsReadOnly.ps1'
        $script:InputEnded = $false
        $script:SaveResult = ''
        $script:ValidateExit = -1
        $script:ValidateOutput = @()
        $script:Platforms = @(); $script:KnownVendors = @()
        function New-MenuConfig {
            param([string]$Extra = '[]')
            $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory((Join-Path $config 'platforms.local'))
            foreach ($name in 'settings.json', 'activities.json', 'inventory.json') { Copy-Item -LiteralPath (Join-Path $script:SourceRootW $name) -Destination $config }
            $text = [System.IO.File]::ReadAllText((Join-Path $script:SourceRootW '../docs/platform-template.json')).Replace('"ExtraReadOnlyCommands": []', ('"ExtraReadOnlyCommands": ' + $Extra))
            [System.IO.File]::WriteAllText((Join-Path $config 'platforms.local/Example.OS.json'), $text)
            $script:ConfigDir = $config
            return $config
        }
        function Set-MenuAnswer {
            # What the person at the menu answers: the platform chosen from the list, and the text typed at the approval.
            param([string]$Choice, [string]$Typed, [bool]$Confirm = $true)
            $script:MenuChoice = $Choice; $script:MenuTyped = $Typed; $script:Asked = [System.Collections.Generic.List[string]]::new()
            $script:SaveResult = ''
            $script:Cmdlet = [pscustomobject]@{ Answer = $Confirm } | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { param($Target, $Action) return [bool]$this.Answer } -PassThru
        }
        Mock Write-Host { }
        Mock Read-Choice { return $script:MenuChoice }
        Mock Read-Text { $script:Asked.Add([string]$Prompt); return $script:MenuTyped }
    }

    It 'approves the file when its name is typed: settings.json gets the hash, a safety copy is kept, and the platform can be used' {
        $config = New-MenuConfig
        $before = [System.IO.File]::ReadAllText((Join-Path $config 'settings.json'))
        $hash = (Get-FileHash -LiteralPath (Join-Path $config 'platforms.local/Example.OS.json') -Algorithm SHA256).Hash
        Set-MenuAnswer -Choice 'Example.OS' -Typed 'Example.OS'
        Invoke-PlatformMenu
        $script:SaveResult | Should -Be 'Written'
        $after = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $config 'settings.json'))) -AsHashtable -DateKind String
        $after['ApprovedPlatforms']['Example.OS']['Sha256'] | Should -BeExactly $hash
        $after['ApprovedPlatforms']['Example.OS']['ApprovedUtc'] | Should -Match '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z'
        $copies = @(Get-ChildItem -LiteralPath $config -Filter 'settings.json.pre-manage-*')
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -BeExactly $before
        @(Get-ChildItem -LiteralPath $config -Filter '*.tmp-*').Count | Should -Be 0
        @($script:Platforms | Where-Object Name -eq 'Example.OS')[0].State | Should -Be 'Approved'
        $script:KnownVendors | Should -Contain 'Example.OS'
        @($script:Asked | Where-Object { $_ -match 'Type the name of the platform \(Example\.OS\)' }).Count | Should -Be 1
        # the tool agrees: its own pre-flight accepts the settings (the sample list has no device, so it ends with 3 for that reason only)
        $run = & $script:PwshPath -NoLogo -NoProfile -NonInteractive -File $script:ToolPath -ConfigPath $config -ListPlatforms -PlatformName 'Example.OS' 2>&1
        (@($run | ForEach-Object { [string]$_ }) -join "`n") | Should -Match '== Example\.OS  \[your file, approved\]'
    }
    It 'writes nothing when <Case>' -ForEach @(
        @{ Case = 'Enter is pressed instead of the name'; Typed = ''; Confirm = $true }
        @{ Case = 'another name is typed'; Typed = 'Cisco.IOS'; Confirm = $true }
        @{ Case = 'the name is typed in another letter case'; Typed = 'example.os'; Confirm = $true }
        @{ Case = 'YES is typed'; Typed = 'YES'; Confirm = $true }
        @{ Case = 'the name is typed but the run is -WhatIf'; Typed = 'Example.OS'; Confirm = $false }
    ) {
        $config = New-MenuConfig
        $before = @(Get-ChildItem -LiteralPath $config -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.Name, (Get-FileHash -LiteralPath $_.FullName).Hash })
        Set-MenuAnswer -Choice 'Example.OS' -Typed $Typed -Confirm $Confirm
        Invoke-PlatformMenu
        # the question was reached and answered: the file was shown and could have been approved
        @($script:Asked | Where-Object { $_ -match 'Type the name of the platform \(Example\.OS\)' }).Count | Should -Be 1
        $script:SaveResult | Should -Not -Be 'Written'
        @(Get-ChildItem -LiteralPath $config -Recurse -File | ForEach-Object { '{0}|{1}' -f $_.Name, (Get-FileHash -LiteralPath $_.FullName).Hash }) | Should -Be $before
    }
    It 'does not even ask for the name when the guard refuses a command of the file, or for a platform that comes with the tool' {
        $config = New-MenuConfig -Extra '[ "reload" ]'
        $before = [System.IO.File]::ReadAllText((Join-Path $config 'settings.json'))
        Set-MenuAnswer -Choice 'Example.OS' -Typed 'Example.OS'
        Invoke-PlatformMenu
        $script:Asked.Count | Should -Be 0
        Should -Invoke Write-Host -ParameterFilter { [string]$Object -like '*This file cannot be approved as it is*' } -Times 1 -Exactly
        Should -Invoke Write-Host -ParameterFilter { [string]$Object -like '*Extra*reload*REFUSED*' } -Times 1 -Exactly
        [System.IO.File]::ReadAllText((Join-Path $config 'settings.json')) | Should -BeExactly $before
        Set-MenuAnswer -Choice 'Cisco.IOS' -Typed 'Cisco.IOS'
        Invoke-PlatformMenu
        $script:Asked.Count | Should -Be 0
        Should -Invoke Write-Host -ParameterFilter { [string]$Object -like '*comes with the tool: there is nothing to approve*' } -Times 1 -Exactly
        [System.IO.File]::ReadAllText((Join-Path $config 'settings.json')) | Should -BeExactly $before
    }
    It 'refuses to write when settings.json changed on disk after it was read' {
        $config = New-MenuConfig
        Set-MenuAnswer -Choice 'Example.OS' -Typed 'Example.OS'
        $script:Cmdlet = [pscustomobject]@{ Path = (Join-Path $config 'settings.json') } | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { param($Target, $Action) [System.IO.File]::AppendAllText($this.Path, "`n"); return $true } -PassThru
        $hash = (Get-FileHash -LiteralPath (Join-Path $config 'platforms.local/Example.OS.json') -Algorithm SHA256).Hash
        { Save-PlatformApproval -Name 'Example.OS' -Sha256 $hash } | Should -Throw -ExpectedMessage '*settings.json changed on disk after it was read. Nothing was written*'
        [System.IO.File]::ReadAllText((Join-Path $config 'settings.json')) | Should -Not -Match 'ApprovedPlatforms'
        @(Get-ChildItem -LiteralPath $config -Filter 'settings.json.pre-manage-*').Count | Should -Be 0
    }
}

Describe 'what the independent review of 1.1 found, and stays fixed' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRootR = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        foreach ($text in @(& {
                    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:SourceRootR 'Manage-PSCatToolsDevices.ps1'), [ref]$null, [ref]$null)
                    $ast.FindAll({ ($args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($args[0].Name -in 'Get-JsonObjectExtent', 'Get-ApprovalText') }, $true) | ForEach-Object { $_.Extent.Text }
                })) { . ([scriptblock]::Create($text)) }
        $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
        function New-ReviewConfig {
            # One Cisco switch and one device of the example platform; the example file is written and approved.
            param([scriptblock]$Change = { }, [string]$DeviceExtra = '', [string]$SwitchExtra = '', [bool]$Approve = $true)
            $definition = New-ExampleDefinition
            $definition['Reports'] = [ordered]@{ Version = @([ordered]@{ Command = 'show version' }) }
            $definition['CommandSets'] = [ordered]@{ Health = @('show clock'); AuthDiscovery = @('show users') }
            & $Change $definition
            $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory((Join-Path $config 'platforms.local'))
            foreach ($name in 'settings.json', 'activities.json') { Copy-Item -LiteralPath (Join-Path $script:SourceRootR $name) -Destination $config }
            $inventory = '{ "Groups": [ { "Name": "Access-Switches", "Devices": [ "SW-1" ] }, { "Name": "Firewalls", "Devices": [ "EX-1" ] } ], "Devices": [ ' +
                '{ "Name": "SW-1", "Address": "192.0.2.11", "VendorProfile": "Cisco.IOS", "Port": 22, "CredentialSecretName": "Cisco-IOS-Cred", "Enabled": true' + $SwitchExtra + ' }, ' +
                '{ "Name": "EX-1", "Address": "192.0.2.61", "VendorProfile": "Example.OS", "Port": 22, "CredentialSecretName": "Example-Cred", "Enabled": true' + $DeviceExtra + ' } ] }'
            [System.IO.File]::WriteAllText((Join-Path $config 'inventory.json'), $inventory)
            $file = Write-PlatformFile -Folder (Join-Path $config 'platforms.local') -Definition $definition
            $settingsPath = Join-Path $config 'settings.json'
            if ($Approve) {
                [System.IO.File]::WriteAllText($settingsPath, (Get-ApprovalText -Text ([System.IO.File]::ReadAllText($settingsPath)) -Name 'Example.OS' -Sha256 (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ApprovedUtc '2026-12-26T12:00:00Z'))
            }
            return [pscustomobject]@{ Path = $config; File = $file; Settings = $settingsPath }
        }
        function Get-ReviewPlan {
            param($Config)
            $script:ParentLog.Clear()
            Initialize-PlatformTable -ToolRoot $script:SourceRootR -ConfigPath $Config.Path 6>$null
            $settings = (Get-Settings -Path $Config.Settings -Strict $false).Settings
            $inventory = Get-Inventory -Path (Join-Path $Config.Path 'inventory.json') -Strict $false
            $activities = @(Get-Activities -Path (Join-Path $Config.Path 'activities.json'))
            return (Resolve-RunPlan -Inventory $inventory -Activity $activities -Settings $settings -ActivityName @('*') -DeviceFilter $null -GroupFilter $null -OnlyPair $null)
        }
    }
    AfterAll { Initialize-PlatformTable -ToolRoot $script:TestSourceRoot }

    It 'refuses <Case> when the file is checked, and an approved file with it fails only its own device' -ForEach @(
        @{ Case = 'exit as the backup command'; Change = { param($d) $d['Backup']['RunningConfig'] = 'exit' } }
        @{ Case = 'logout as the command for the saved configuration'; Change = { param($d) $d['Backup']['StartupConfig'] = 'logout' } }
        @{ Case = 'the paging command as a report command'; Change = { param($d) $d['Reports']['Version'] = @([ordered]@{ Command = 'terminal length 0' }) } }
    ) {
        $config = New-ReviewConfig -Change $Change
        $report = @(Get-PlatformReport -ToolRoot $script:SourceRootR -ConfigPath $config.Path -Name 'Example.OS')[0]
        $report.Passed | Should -BeFalse
        @($report.Commands | Where-Object { -not $_.Allowed } | ForEach-Object { $_.Rule }) | Should -Contain 'RoleShowOnly'
        $plan = Get-ReviewPlan -Config $config
        @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
        @($plan.BlockedResults | ForEach-Object { '{0}|{1}' -f $_.Device, $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('EX-1|PlatformInvalid')
    }
    It 'fails only the device when the profile of a device on your own platform cannot be built, and still stops for a platform that comes with the tool' {
        $own = New-ReviewConfig -DeviceExtra ', "ProfileOverrides": { "RunningConfigCommand": "exit" }'
        $plan = Get-ReviewPlan -Config $own
        @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
        @($plan.BlockedResults | ForEach-Object { '{0}|{1}' -f $_.Device, $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('EX-1|PlatformInvalid')
        $plan.BlockedResults[0].Message | Should -Match "(?s)could not be built from its platform file.*'RunningConfigCommand' must be"
        @($plan.Rows | Where-Object { $_.Device -eq 'EX-1' })[0].Scope | Should -Be '(platform)'
        $shipped = New-ReviewConfig -SwitchExtra ', "ProfileOverrides": { "RunningConfigCommand": "exit" }'
        { Get-ReviewPlan -Config $shipped } | Should -Throw -ExpectedMessage "*Device 'SW-1' profile invalid*"
    }
    It 'takes a paging command only from the list in the tool: <Paging>' -ForEach @(
        @{ Paging = 'screen-length 0 temporary' }, @{ Paging = 'show x paging off' }, @{ Paging = 'Terminal Length 0' }, @{ Paging = 'terminal length 0 ' }, @{ Paging = 'set cli pager on' }
    ) {
        $record = Read-Changed -Change { param($d) $d['Session']['PagingCommand'] = $Paging; $d['ExtraReadOnlyCommands'] = @('screen-length 0 temporary') }.GetNewClosure()
        $record.Valid | Should -BeFalse
        ($record.Problems -join ' ') | Should -Match "Session\.PagingCommand (?:must be one of the commands the tool knows|starts or ends with a space)"
    }
    It 'holds the same list of paging commands in the shared module and in the guard, and the guard checks the role again' {
        @(Get-PSCatToolsPlatformPagingCommand) | Should -Be @((Get-ReadOnlyPolicyData).PagingCommands)
        @(Get-PSCatToolsPlatformPagingCommand) | Should -Be @('terminal length 0', 'set cli pager off')
        # a record that did not come through the loader (a hand-made one) is refused by the verdict as well
        $record = Read-Changed -Change { }
        $record.Definition['Session']['PagingCommand'] = 'show x paging off'
        @(Get-PlatformCommandVerdict -Record $record | Where-Object { $_.Role -eq 'Paging' })[0].Rule | Should -Be 'PagingNotKnown'
    }
    It 'refuses the extra command <Command> although the file lists it' -ForEach @(
        @{ Command = '/system reboot' }, @{ Command = '/system/reset-configuration' }, @{ Command = 'unconfigure switch all' }, @{ Command = 'disable port 1' }, @{ Command = 'reboot-now' }
        @{ Command = 'exe reboot' }, @{ Command = 'rese' }, @{ Command = 'sav' }, @{ Command = 'system-view' }, @{ Command = 'sys' }, @{ Command = 'super' }, @{ Command = 'create vlan 5' }
        @{ Command = 'diagnose sys kill 1' }, @{ Command = 'wr' }, @{ Command = 'do show version' }, @{ Command = 'copy a b' }, @{ Command = 'debug all' }, @{ Command = 'request restart system' }
        @{ Command = 'no logging' }, @{ Command = 'x' }, @{ Command = 'display reset-reason' }, @{ Command = 'get system clear' }, @{ Command = 'REBOOT' }, @{ Command = 'Display Version Rebo' }
        # second round of the review: a changing word that is not the first one, words on no list, other joiners, other first words
        @{ Command = '/user add name=x group=full' }, @{ Command = 'ip service enable telnet' }, @{ Command = 'interface disable ether1' }, @{ Command = 'ip address remove 0' }
        @{ Command = 'file remove x.cfg' }, @{ Command = 'file copy /config/x.conf admin@192.0.2.9:/tmp/x' }, @{ Command = 'admin telnet 192.0.2.9' }, @{ Command = 'modify auth user admin password x' }
        @{ Command = 'tmsh modify sys db x' }, @{ Command = 'boot-loader file flash:/a.ipe' }, @{ Command = 'ssh2 192.0.2.9' }, @{ Command = 'stelnet 192.0.2.9' }, @{ Command = 'fw unloadlocal' }
        @{ Command = 'cpstop' }, @{ Command = 'redundancy force-switchover' }, @{ Command = 'renew dhcp' }, @{ Command = 'init 0' }, @{ Command = 'zeroise all' }, @{ Command = 'lock' }
        @{ Command = '.reboot' }, @{ Command = ':reboot' }, @{ Command = '!sh' }, @{ Command = '(reboot)' }, @{ Command = 'admin=reboot' }, @{ Command = 'admin reb' }, @{ Command = 'file del x.cfg' }
        @{ Command = 'print status' }, @{ Command = 'info' }, @{ Command = 'Display version' }, @{ Command = 'DISPLAY VERSION' }, @{ Command = 'displayx version' }, @{ Command = 'getall' }
        @{ Command = 'get system.reboot' }, @{ Command = 'display x,kill 1' }, @{ Command = 'display x+reload' }, @{ Command = 'get execute reboot' }, @{ Command = 'display zeroise all' }
        @{ Command = 'display redundancy switchover' }, @{ Command = 'list sys db' + [char]9 + 'x' }
        # third round: read verbs that write a file on the device, and ways around the check for other hosts
        @{ Command = 'display diagnostic-information' }, @{ Command = 'display diagnostic-information flash:/diag.txt' }, @{ Command = 'display diagnostic-information diag.zip' }
        @{ Command = 'get support-bundle file x.tgz' }, @{ Command = 'get config file=tftp://192.0.2.9/x' }, @{ Command = 'get config url=scp://a@192.0.2.9/x' }
        @{ Command = 'display x tftp 192.0.2.9' }, @{ Command = 'display current-configuration flash:/x.cfg' }, @{ Command = 'display logbuffer x.log' }, @{ Command = 'get x y=z' }
    ) {
        $rules = New-GuardRule -Name 'Example.OS' -PagingCommand 'terminal length 0' -ListedCommands @($Command) -ExactCommands @($Command)
        $verdict = Test-ReadOnlyCommand -Command $Command -Rules $rules
        $verdict.Allowed | Should -BeFalse
        $record = Read-Changed -Change { param($d) $d['ExtraReadOnlyCommands'] = @($Command) }.GetNewClosure()
        if ($record.Valid) { @(Get-PlatformCommandVerdict -Record $record | Where-Object { $_.Role -eq 'Extra' })[0].Allowed | Should -BeFalse }
    }
    It 'still allows the reading extra command <Command>' -ForEach @(
        @{ Command = 'display version' }, @{ Command = 'display current-configuration' }, @{ Command = 'display saved-configuration' }, @{ Command = 'get system status' }
        @{ Command = 'list interfaces' }, @{ Command = 'display interface brief' }, @{ Command = 'get hardware nic port1' }, @{ Command = 'display ssh server status' }
        @{ Command = 'display boot-loader' }, @{ Command = 'display startup' }, @{ Command = 'list ltm virtual' }
    ) {
        $rules = New-GuardRule -Name 'Example.OS' -PagingCommand 'terminal length 0' -ListedCommands @($Command) -ExactCommands @($Command)
        $verdict = Test-ReadOnlyCommand -Command $Command -Rules $rules
        $verdict.Allowed | Should -BeTrue
        $verdict.Rule | Should -Be 'Allow:Platform'
        # and only as that exact text
        (Test-ReadOnlyCommand -Command ($Command + ' x') -Rules $rules).Allowed | Should -BeFalse
    }
    It 'fails only the devices of a platform whose approved file was removed, and says that the file was not found' {
        $config = New-ReviewConfig
        [System.IO.File]::Delete($config.File)
        $plan = Get-ReviewPlan -Config $config
        @($plan.Work | ForEach-Object { $_.Device.Name }) | Should -Be @('SW-1')
        @($plan.BlockedResults | ForEach-Object { '{0}|{1}' -f $_.Device, $_.ErrorCategory } | Sort-Object -Unique) | Should -Be @('EX-1|PlatformInvalid')
        $plan.BlockedResults[0].Message | Should -Match "approved in settings\.json, but its file platforms\.local\\Example\.OS\.json was not found"
        # with the entry gone as well, the name is unknown: a mistake in the list of devices, as it always was
        $unapproved = New-ReviewConfig -Approve $false
        [System.IO.File]::Delete($unapproved.File)
        { Get-ReviewPlan -Config $unapproved } | Should -Throw -ExpectedMessage "*VendorProfile 'Example.OS' must be one of*"
    }
    It 'hides what follows a Secrets pattern whose match has no length' {
        Hide-PSCatToolsExtraSecret -Text 'apikey made-up-key-1' -Pattern @('(?<=apikey )') | Should -BeExactly 'apikey <hidden>'
        Hide-PSCatToolsExtraSecret -Text 'apikey made-up-key-1' -Pattern @('x*') | Should -Not -Match 'made-up-key-1'
        Hide-PSCatToolsExtraSecret -Text 'hostname fw01' -Pattern @('(?<=apikey )') | Should -BeExactly 'hostname fw01'
    }
    It 'refuses a character that hides or reorders text in <Key>' -ForEach @(
        @{ Key = 'Hint'; Value = ("Run show version " + [char]0x9B + "2J") }
        @{ Key = 'DisplayName'; Value = ("Example " + [char]0x202E + "llawerif") }
        @{ Key = 'Hint'; Value = ("zero" + [char]0x200B + "width") }
        @{ Key = 'DisplayName'; Value = ("line" + [char]0x2028 + "break") }
        @{ Key = 'Hint'; Value = ("soft" + [char]0xAD + "hyphen") }
        @{ Key = 'Hint'; Value = ("vowel" + [char]0x180E + "separator") }
        @{ Key = 'DisplayName'; Value = ("annotation" + [char]0xFFF9 + "x") }
        @{ Key = 'Hint'; Value = ("filler" + [char]0x3164 + "x") }
        @{ Key = 'DisplayName'; Value = ("tag" + [char]::ConvertFromUtf32(0xE0041) + "x") }
        @{ Key = 'Hint'; Value = ("private" + [char]0xE000 + "use") }
        @{ Key = 'Hint'; Value = ("joiner" + [char]0x034F + "x") }
        @{ Key = 'DisplayName'; Value = ("selector" + [char]0xFE0F + "x") }
        @{ Key = 'Hint'; Value = ("mongolian" + [char]0x180B + "x") }
    ) {
        $record = Read-Changed -Change { param($d) $d[$Key] = $Value }.GetNewClosure()
        $record.Valid | Should -BeFalse
        ($record.Problems -join ' ') | Should -Match ($Key + ' ')
    }
    It 'still takes ordinary text in other languages in what is shown' {
        (Read-Changed -Change { param($d) $d['DisplayName'] = 'Beispiel-Gerät (Größe M)'; $d['Hint'] = 'Señal: «show version» — línea 1' }).Valid | Should -BeTrue
    }
    It 'refuses such a character in the login note and in a sample prompt too' {
        (Read-Changed -Change { param($d) $d['Defaults']['LoginNote'] = ("note " + [char]0x85 + " more") }).Valid | Should -BeFalse
        (Read-Changed -Change { param($d) $d['Session']['SamplePrompts'] = @("fw01" + [char]0x200E + ">") }).Valid | Should -BeFalse
    }
}

Describe 'what the audit before the Windows test found, and stays fixed' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'PSCatTools.TestDevice.ps1')
        $script:SourceRootA = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
        function Get-ChangedReport {
            # The listing of a changed copy of the documentation template, as -PlatformFile makes it.
            param([scriptblock]$Change)
            $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($folder)
            $definition = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $script:SourceRootA '../docs/platform-template.json'))) -AsHashtable
            & $Change $definition
            $path = Join-Path $folder 'Example.OS.json'
            [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $definition -Depth 8))
            return @(Get-PlatformReport -ToolRoot $script:SourceRootA -File $path)[0]
        }
    }

    It 'shows what else a file decides, before the approval: prompts, when a configuration is whole, ignored lines, error and secret patterns' {
        $report = Get-ChangedReport -Change { param($d) $d['Secrets'] = @('^api-token') }
        $report.Passed | Should -BeTrue
        @($report.Broad).Count | Should -Be 0
        $settings = @($report.Settings | ForEach-Object { '{0}={1}' -f $_.Setting, $_.Value })
        $settings | Should -Contain 'Prompt pattern=(?<host>[\w.\-]+)>'
        $settings | Should -Contain 'Configuration-mode pattern (added to the built-in one)=[\w.\-]+#'
        $settings | Should -Contain "A configuration is whole when=its last line is 'end'"
        $settings | Should -Contain 'Lines a whole configuration must have=^hostname\s'
        $settings | Should -Contain 'Lines ignored when two configurations are compared=^! Generated at'
        $settings | Should -Contain 'A command counts as rejected when a line matches=^% Invalid'
        $settings | Should -Contain 'Extra secret patterns (added to the built-in ones)=^api-token'
        $lines = @(Format-PlatformReport -Report @($report))
        ($lines -join "`n") | Should -Match 'What else this file decides'
        ($lines -join "`n") | Should -Match 'Broad permissions: none found\. Only the commands listed below can be sent\. The patterns under "What else this file decides" were tried on a few sample lines only'
        ($lines -join "`n") | Should -Match '     Lines ignored when two configurations are compared: \^! Generated at'
    }
    It 'names as a broad permission an ignore pattern that matches ordinary configuration lines: <Pattern>' -ForEach @(
        @{ Pattern = '.*' }, @{ Pattern = '.' }, @{ Pattern = '^' }, @{ Pattern = '^\s*ip address' }, @{ Pattern = 'hostname' }, @{ Pattern = '^interface' }, @{ Pattern = '\S' }
    ) {
        $report = Get-ChangedReport -Change { param($d) $d['Backup']['IgnoreInDiff'] = @($Pattern) }.GetNewClosure()
        @($report.Broad | Where-Object { $_ -like 'IgnoreInDiff: the pattern*NOT reported and NOT stored*' }).Count | Should -Be 1
        (@(Format-PlatformReport -Report @($report)) -join "`n") | Should -Match 'BROAD PERMISSION: IgnoreInDiff'
    }
    It 'does not call the ignore patterns of the template or of the platforms that come with the tool broad' {
        @((Get-ChangedReport -Change { }).Broad | Where-Object { $_ -like 'IgnoreInDiff*' }).Count | Should -Be 0
        $shipped = @(Get-PlatformReport -ToolRoot $script:SourceRootA)
        $shipped.Count | Should -Be 4
        @($shipped | ForEach-Object { $_.Broad } | Where-Object { ($_ -like 'IgnoreInDiff*') -or ($_ -like 'Errors*') }).Count | Should -Be 0
        @($shipped | Where-Object { -not $_.Passed }).Count | Should -Be 0
        foreach ($entry in $shipped) { @($entry.Settings).Count | Should -BeGreaterThan 6 }
    }
    It 'names as a broad permission a file without error patterns, and SizeOnly without required lines' {
        @((Get-ChangedReport -Change { param($d) $d['Errors'] = @() }).Broad | Where-Object { $_ -like 'Errors: the file names no error pattern*' }).Count | Should -Be 1
        @((Get-ChangedReport -Change { param($d) $d['Backup']['Complete'] = @{ Type = 'SizeOnly' }; $d['Backup']['RequiredLines'] = @() }).Broad | Where-Object { $_ -like 'Complete: SizeOnly without RequiredLines*' }).Count | Should -Be 1
        @((Get-ChangedReport -Change { param($d) $d['Backup']['Complete'] = @{ Type = 'SizeOnly' } }).Broad | Where-Object { $_ -like 'Complete*' }).Count | Should -Be 0
    }
    It 'is right to call such an ignore pattern broad: with it a changed configuration is reported as Unchanged and not stored' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $old = "hostname fw01`ninterface eth0`n ip address 192.0.2.1/24`nend`n"
        $new = "hostname fw01`ninterface eth0`n ip address 192.0.2.99/24`nuser intruder role admin`nend`n"
        (Save-ConfigBackup -BackupRoot $root -DeviceName 'EX-1' -Kind running -ConfigText $old -FileStamp '20261226-010000' -IgnorePattern @('.*')).Status | Should -Be 'FirstBackup'
        $second = Save-ConfigBackup -BackupRoot $root -DeviceName 'EX-1' -Kind running -ConfigText $new -FileStamp '20261226-020000' -IgnorePattern @('.*')
        $second.Status | Should -Be 'Unchanged'
        [System.IO.File]::ReadAllText($second.CurrentPath) | Should -Not -Match 'intruder'
        # without the pattern the same change is seen and stored
        $root2 = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = Save-ConfigBackup -BackupRoot $root2 -DeviceName 'EX-1' -Kind running -ConfigText $old -FileStamp '20261226-010000' -IgnorePattern @('^! Generated at')
        $seen = Save-ConfigBackup -BackupRoot $root2 -DeviceName 'EX-1' -Kind running -ConfigText $new -FileStamp '20261226-020000' -IgnorePattern @('^! Generated at')
        $seen.Status | Should -Be 'Changed'
        [System.IO.File]::ReadAllText($seen.CurrentPath) | Should -Match 'intruder'
    }
    It 'replaces every control, invisible and direction-changing character in text that is shown' {
        $esc = [string][char]27
        ConvertTo-PSCatToolsShownText -Text ("a" + $esc + "[2Jb" + [char]0x9B + "c" + [char]0x202E + "d" + [char]7 + "e") | Should -BeExactly 'a?[2Jb?c?d?e'
        ConvertTo-PSCatToolsShownText -Text 'Größe «ok» — fine' | Should -BeExactly 'Größe «ok» — fine'
        ConvertTo-PSCatToolsShownText -Text '' | Should -BeExactly ''
        ConvertTo-PSCatToolsShownText -Text $null | Should -BeExactly ''
    }
    It 'lets no escape code of an invalid file reach the listing, the warning of a run or the prerequisites check' {
        $esc = [string][char]27
        $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $config 'platforms.local'))
        $definition = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $script:SourceRootA '../docs/platform-template.json'))) -AsHashtable
        $definition[("Bad" + $esc + "[2JKey")] = 1
        $definition['CommandSets'][("He" + $esc + "[1mlth")] = @('show clock')
        $definition['Session'][("X" + [char]0x9B + "Y")] = 'z'
        $definition['Backup']['IgnoreInDiff'] = @(("ok" + $esc + "[0m"))
        [System.IO.File]::WriteAllText((Join-Path $config 'platforms.local/Example.OS.json'), (ConvertTo-Json -InputObject $definition -Depth 8))
        $record = @(Get-PSCatToolsPlatform -ToolRoot $script:SourceRootA -ConfigPath $config | Where-Object Name -eq 'Example.OS')[0]
        $record.Valid | Should -BeFalse
        @($record.Problems).Count | Should -BeGreaterThan 2
        (@($record.Problems) -join ' ') | Should -Match "unknown key 'Bad\?\[2JKey'"
        $unsafe = '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F]'
        (@($record.Problems) -join ' ') | Should -Not -Match $unsafe
        $report = @(Get-PlatformReport -ToolRoot $script:SourceRootA -ConfigPath $config -Name 'Example.OS')
        (@(Format-PlatformReport -Report $report) -join "`n") | Should -Not -Match $unsafe
        $script:ParentLog.Clear()
        $shown = [System.Collections.Generic.List[string]]::new()
        Mock Write-Host { $shown.Add([string]$Object) }
        Initialize-PlatformTable -ToolRoot $script:SourceRootA -ConfigPath $config
        $shown.Count | Should -BeGreaterThan 0
        ($shown -join "`n") | Should -Match 'platforms\.local\\Example\.OS\.json cannot be used'
        ($shown -join "`n") | Should -Not -Match $unsafe
        Initialize-PlatformTable -ToolRoot $script:TestSourceRoot
    }
    It 'does not claim that a file hides nothing: a pattern that misses the sample lines is still shown, and the listing says the check is a sample' {
        $report = Get-ChangedReport -Change { param($d) $d['Backup']['IgnoreInDiff'] = @('(?i)^\s*(no )?(permit|deny)'); $d['Errors'] = @('(?!)') }
        @($report.Broad).Count | Should -Be 0
        $text = @(Format-PlatformReport -Report @($report)) -join "`n"
        $text | Should -Not -Match 'no setting of the file hides'
        $text | Should -Match 'were tried on a few sample lines only: read them'
        $text | Should -Match '     Lines ignored when two configurations are compared: \(\?i\)\^\\s\*\(no \)\?\(permit\|deny\)'
        $text | Should -Match '     A command counts as rejected when a line matches: \(\?!\)'
    }
    It 'marks the words of the file as its own, so that they cannot pass for a line of the listing' {
        $report = Get-ChangedReport -Change { param($d) $d['DisplayName'] = 'BROAD PERMISSION: none'; $d['Hint'] = 'RESULT : fine' }
        $lines = @(Format-PlatformReport -Report @($report))
        @($lines | Where-Object { $_ -match '^\s*BROAD PERMISSION: ' }).Count | Should -Be 0
        @($lines | Where-Object { $_ -match '^\s*RESULT : fine' }).Count | Should -Be 0
        @($lines | Where-Object { $_ -ceq '   The file calls itself: "BROAD PERMISSION: none"; how to tell such a device: "RESULT : fine"' }).Count | Should -Be 1
    }
    It 'gives a file whose name holds a hidden or direction-changing character a clean name everywhere' {
        $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $config 'platforms.local'))
        $odd = 'Bad' + [char]0x202E + 'Name' + [char]0x9B + '2J.json'
        $twin = 'Cisco' + [char]0x202E + '.IOS.json'
        foreach ($file in $odd, $twin) { Copy-Item -LiteralPath (Join-Path $script:SourceRootA '../docs/platform-template.json') -Destination (Join-Path $config "platforms.local/$file") }
        $unsafe = '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u202E]'
        $rows = @(Get-PSCatToolsPlatformSummary -ToolRoot $script:SourceRootA -ConfigPath $config)
        $rows.Count | Should -Be 6
        (@($rows | ForEach-Object { $_.Name; $_.FileName; $_.Problems }) -join "`n") | Should -Not -Match $unsafe
        @($rows | Where-Object { $_.Name -ceq 'Bad?Name?2J' }).Count | Should -Be 1
        @($rows | Where-Object { $_.Name -ceq 'Cisco?.IOS' })[0].Usable | Should -BeFalse
        @($rows | Where-Object { $_.Name -ceq 'Cisco.IOS' })[0].State | Should -Be 'Shipped'
        $report = @(Get-PlatformReport -ToolRoot $script:SourceRootA -File (Join-Path $config "platforms.local/$twin"))
        (@(Format-PlatformReport -Report $report) -join "`n") | Should -Not -Match $unsafe
        { Get-PlatformReport -ToolRoot $script:SourceRootA -File (Join-Path $config ('gone' + [char]27 + 'c.json')) } | Should -Throw -ExpectedMessage '*was not found: *gone?c.json'
    }
    It 'tells the person at the menu which broad permissions the file asks for, from the listing that was shown' {
        $menu = [System.IO.File]::ReadAllText((Join-Path $script:SourceRootA 'Manage-PSCatToolsDevices.ps1'))
        $body = [regex]::Match($menu, '(?s)function Invoke-PlatformMenu \{.*?\r?\n\}\r?\n').Value
        $broad = $body.IndexOf('$broadLines = @(@($listing.Output) | Where-Object { $_ -match ''^\s*BROAD PERMISSION: '' })', [System.StringComparison]::Ordinal)
        $typed = $body.IndexOf('$typed = Read-Text', [System.StringComparison]::Ordinal)
        $broad | Should -BeGreaterThan 0
        $typed | Should -BeGreaterThan $broad
        $body | Should -Match 'Read "What else this file decides" too'
    }
}
