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
