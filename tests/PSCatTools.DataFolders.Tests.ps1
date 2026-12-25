# PSCatTools unit tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded from the scripts, through the AST: no script's own code runs, no switch is contacted.
# Every secret-looking value in these tests and in tests/data is made up.

BeforeAll {
    function Import-ScriptFunction {
        param([string]$Path)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path).Path, [ref]$null, [ref]$null)
        $ast.FindAll({
                $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
            }, $false)
    }
    foreach ($fn in (Import-ScriptFunction (Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1'))) { . ([scriptblock]::Create($fn.Extent.Text)) }
    Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
    Set-StrictMode -Version 3.0

    # Stand-ins for the menu's interactive and external parts.
    function Invoke-ToolValidateOnly { $script:ValidateExit = $script:NextValidateExit; $script:ValidateOutput = @('Pre-flight: test') }
    function Read-YesNo { param([string]$Prompt, [bool]$Default = $false) return $script:NextYesNo }
    function Write-Host { }

    $script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $script:PlaceholderRegex = '<[A-Z][A-Z0-9_]*>'
    $script:Cmdlet = [pscustomobject]@{}
    Add-Member -InputObject $script:Cmdlet -MemberType ScriptMethod -Name ShouldProcess -Value { param($target, $action) return $script:AllowWrite }

    $script:SampleSettings = @'
{
  "SchemaVersion": 1,
  "_note": "say \"BackupRoot\" here: it must not be touched",
  "SecretVaultName": "PSCatTools",
  "Paths": {
    "BackupRoot": "C:\\Users\\someone\\AppData\\Local\\PSCatTools\\Backups",
    "OutputRoot":   "C:\\Users\\someone\\AppData\\Local\\PSCatTools\\Output",
    "LogRoot": "C:\\Users\\someone\\AppData\\Local\\PSCatTools\\Logs"
  },
  "Throttle": { "MaxParallelThreads": 5 }
}
'@
}

Describe 'shared module: paths' {
    BeforeAll { $env:PSCAT_TEST_ROOT = '/srv/pscat' }
    AfterAll { Remove-Item Env:PSCAT_TEST_ROOT -ErrorAction SilentlyContinue }
    It 'replaces a %NAME% that is set' { Expand-PSCatToolsPath -Value '%PSCAT_TEST_ROOT%/Backups' | Should -Be '/srv/pscat/Backups' }
    It 'leaves a %NAME% that is not set, so the caller can report it' {
        $text = Expand-PSCatToolsPath -Value '%PSCAT_NO_SUCH_VARIABLE%/Backups'
        $text | Should -Be '%PSCAT_NO_SUCH_VARIABLE%/Backups'
        Test-PSCatToolsUnsetVariable -Value $text | Should -BeTrue
    }
    It 'returns a plain path unchanged' { Expand-PSCatToolsPath -Value 'C:\Data\PSCatTools\Backups' | Should -Be 'C:\Data\PSCatTools\Backups' }
    It 'returns an empty string for nothing' { Expand-PSCatToolsPath -Value '' | Should -Be ''; Expand-PSCatToolsPath -Value $null | Should -Be '' }
}

Describe 'menu: change the data folder' -Tag 'LinuxPaths' {
    BeforeEach {
        $script:ConfigDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:ConfigDir -Force
        $script:settingsFile = Join-Path $script:ConfigDir 'settings.json'
        [System.IO.File]::WriteAllText($settingsFile, $script:SampleSettings.Replace("`r`n", "`n"), $script:Utf8NoBom)
        $script:AllowWrite = $true
        $script:NextValidateExit = 0
        $script:NextYesNo = $false
        $script:BaselineExit = 0
        $script:SaveResult = ''
        $script:newValue = [ordered]@{ BackupRoot = '%LOCALAPPDATA%\PSCatTools\Backups'; OutputRoot = '%LOCALAPPDATA%\PSCatTools\Output'; LogRoot = '%LOCALAPPDATA%\PSCatTools\Logs' }
    }
    It 'reads the three paths as written and as they resolve' {
        $state = Get-DataFolderState
        $state.Ok | Should -BeTrue
        $state.Stored['BackupRoot'] | Should -Be 'C:\Users\someone\AppData\Local\PSCatTools\Backups'
        $state.Resolved['LogRoot'] | Should -Be 'C:\Users\someone\AppData\Local\PSCatTools\Logs'
    }
    It 'reports a settings.json without the Paths entries instead of guessing' {
        [System.IO.File]::WriteAllText($settingsFile, '{ "SchemaVersion": 1 }', $script:Utf8NoBom)
        $state = Get-DataFolderState
        $state.Ok | Should -BeFalse
        $state.Problem | Should -Match 'no Paths.BackupRoot entry'
    }
    It 'changes only the three values and keeps every other character' {
        $before = [System.IO.File]::ReadAllText($settingsFile)
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $script:SaveResult | Should -Be 'Written'
        $after = [System.IO.File]::ReadAllText($settingsFile)
        $document = ConvertFrom-Json $after
        $document.Paths.BackupRoot | Should -Be '%LOCALAPPDATA%\PSCatTools\Backups'
        $document.Paths.OutputRoot | Should -Be '%LOCALAPPDATA%\PSCatTools\Output'
        $document.Paths.LogRoot | Should -Be '%LOCALAPPDATA%\PSCatTools\Logs'
        $document._note | Should -Be 'say "BackupRoot" here: it must not be touched'
        $beforeLines = $before -split "`n"
        $afterLines = $after -split "`n"
        $afterLines.Count | Should -Be $beforeLines.Count
        $changed = @(0..($beforeLines.Count - 1) | Where-Object { $beforeLines[$_] -cne $afterLines[$_] })
        $changed.Count | Should -Be 3
        $afterLines[6] | Should -Be '    "OutputRoot":   "%LOCALAPPDATA%\\PSCatTools\\Output",' -Because 'spacing and the trailing comma stay as they were'
    }
    It 'keeps a dated copy that is identical to the previous file' {
        $hashBefore = (Get-FileHash -LiteralPath $settingsFile -Algorithm SHA256).Hash
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $copies = @(Get-ChildItem -LiteralPath $script:ConfigDir -Filter 'settings.json.pre-manage-*')
        $copies.Count | Should -Be 1
        (Get-FileHash -LiteralPath $copies[0].FullName -Algorithm SHA256).Hash | Should -Be $hashBefore
    }
    It 'writes a folder with spaces, a UNC share and quotes correctly' {
        $value = [ordered]@{ BackupRoot = '\\server\share\Cisco "A"\Backups'; OutputRoot = 'D:\My Data\Output'; LogRoot = 'D:\My Data\Logs' }
        Save-DataFolder -State (Get-DataFolderState) -NewValue $value -Summary 'test'
        $document = ConvertFrom-Json ([System.IO.File]::ReadAllText($settingsFile))
        $document.Paths.BackupRoot | Should -Be '\\server\share\Cisco "A"\Backups'
        $document.Paths.OutputRoot | Should -Be 'D:\My Data\Output'
    }
    It 'writes nothing in a -WhatIf rehearsal' {
        $script:AllowWrite = $false
        $before = [System.IO.File]::ReadAllText($settingsFile)
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $script:SaveResult | Should -Be 'Planned'
        [System.IO.File]::ReadAllText($settingsFile) | Should -Be $before
        @(Get-ChildItem -LiteralPath $script:ConfigDir).Count | Should -Be 1
    }
    It 'refuses when settings.json changed on disk after it was read' {
        $state = Get-DataFolderState
        Add-Content -LiteralPath $settingsFile -Value ' '
        { Save-DataFolder -State $state -NewValue $newValue -Summary 'test' } | Should -Throw '*changed on disk*'
        @(Get-ChildItem -LiteralPath $script:ConfigDir -Filter '*.pre-manage-*').Count | Should -Be 0
    }
    It 'refuses when a path name appears twice as a key' {
        $twice = $script:SampleSettings.Replace('"Throttle": { "MaxParallelThreads": 5 }', '"Other": { "BackupRoot": "x" }')
        [System.IO.File]::WriteAllText($settingsFile, $twice, $script:Utf8NoBom)
        $before = [System.IO.File]::ReadAllText($settingsFile)
        { Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test' } | Should -Throw '*exactly one is expected*'
        [System.IO.File]::ReadAllText($settingsFile) | Should -Be $before
    }
    It 'puts the previous file back when the tool rejects the new one and the user says yes' {
        $before = [System.IO.File]::ReadAllText($settingsFile)
        $script:NextValidateExit = 3
        $script:NextYesNo = $true
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $script:SaveResult | Should -Be 'Restored'
        [System.IO.File]::ReadAllText($settingsFile) | Should -Be $before
    }
    It 'keeps the new file when the tool rejects it and the user says no' {
        $script:NextValidateExit = 3
        $script:NextYesNo = $false
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $script:SaveResult | Should -Be 'WrittenRejected'
        (ConvertFrom-Json ([System.IO.File]::ReadAllText($settingsFile))).Paths.LogRoot | Should -Be '%LOCALAPPDATA%\PSCatTools\Logs'
    }
    It 'resolves a %NAME% path for the report and the zip, and gives nothing for one that is not set' {
        $env:PSCAT_TEST_ROOT = '/srv/pscat'
        try {
            $value = [ordered]@{ BackupRoot = '%PSCAT_TEST_ROOT%/Backups'; OutputRoot = '%PSCAT_NO_SUCH_VARIABLE%/Output'; LogRoot = '%PSCAT_TEST_ROOT%/Logs' }
            Save-DataFolder -State (Get-DataFolderState) -NewValue $value -Summary 'test'
            Get-SettingsPathValue -Name 'LogRoot' | Should -Be '/srv/pscat/Logs'
            Get-SettingsPathValue -Name 'OutputRoot' | Should -Be ''
            Get-BackupRoot | Should -Be '/srv/pscat/Backups'
        }
        finally { Remove-Item Env:PSCAT_TEST_ROOT -ErrorAction SilentlyContinue }
    }
}

Describe 'menu: settings.json encoding is respected' -Tag 'LinuxPaths' {
    BeforeEach {
        $script:ConfigDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:ConfigDir -Force
        $script:settingsFile = Join-Path $script:ConfigDir 'settings.json'
        $script:AllowWrite = $true; $script:NextValidateExit = 0; $script:NextYesNo = $false; $script:BaselineExit = 0
        $script:newValue = [ordered]@{ BackupRoot = 'D:\Data\Backups'; OutputRoot = 'D:\Data\Output'; LogRoot = 'D:\Data\Logs' }
    }
    It 'keeps a UTF-8 byte order mark and non-ASCII text in other values' {
        $text = $script:SampleSettings.Replace('it must not be touched', 'caf' + [char]0xE9 + ' must not be touched')
        $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $script:Utf8NoBom.GetBytes($text)
        [System.IO.File]::WriteAllBytes($settingsFile, $bytes)
        Save-DataFolder -State (Get-DataFolderState) -NewValue $newValue -Summary 'test'
        $after = [System.IO.File]::ReadAllBytes($settingsFile)
        ($after[0], $after[1], $after[2]) | Should -Be @(0xEF, 0xBB, 0xBF)
        $document = ConvertFrom-Json ([System.IO.File]::ReadAllText($settingsFile))
        $document._note | Should -Match ('caf' + [char]0xE9)
        $document.Paths.BackupRoot | Should -Be 'D:\Data\Backups'
    }
    It 'refuses to rewrite a file that is not valid UTF-8 (for example saved as ANSI)' {
        $ansi = [System.Text.Encoding]::Latin1.GetBytes($script:SampleSettings.Replace('it must not be touched', 'caf' + [char]0xE9))
        [System.IO.File]::WriteAllBytes($settingsFile, $ansi)
        $state = Get-DataFolderState
        $state.Ok | Should -BeFalse
        $state.Problem | Should -Match 'will not rewrite it'
        [System.IO.File]::ReadAllBytes($settingsFile).Length | Should -Be $ansi.Length
    }
}

Describe 'menu: which folders are accepted' -Tag 'LinuxPaths' {
    BeforeAll { $script:ConfigDir = '/opt/pscat-tool' }
    It 'accepts <Folder>' -ForEach @(
        @{ Folder = '/srv/cisco-backups' }
        @{ Folder = '/srv/cisco backups/site 1' }
    ) { Test-DataFolderName -Folder $Folder | Should -Be '' }
    It 'refuses <Folder> (<Why>)' -ForEach @(
        @{ Folder = '/'; Why = 'top of a drive' }
        @{ Folder = '/srv/nul'; Why = 'reserved' }
        @{ Folder = '/srv/COM1.txt/data'; Why = 'reserved' }
        @{ Folder = '/srv/data./x'; Why = 'ends with' }
        @{ Folder = '/srv/a:b'; Why = 'colon' }
        @{ Folder = '/opt/pscat-tool'; Why = 'own folder' }
        @{ Folder = '/opt/pscat-tool/data'; Why = 'own folder' }
    ) { Test-DataFolderName -Folder $Folder | Should -Match $Why }
    It 'does not mistake a neighbour of the tool folder for the tool folder' { Test-DataFolderName -Folder '/opt/pscat-tool-data' | Should -Be '' }
    It 'recognises the tool folder when the separators differ' {
        # Windows drive letters cannot be tested on Linux, so the mixed separators are tried on a path this platform can root.
        Test-DataFolderName -Folder '/opt\pscat-tool/data' | Should -Match 'own folder'
        Test-DataFolderName -Folder '/OPT/PSCAT-TOOL/data' | Should -Match 'own folder'
    }
    It 'does not rule out everything when the tool sits at the very top' {
        $script:ConfigDir = '/'
        try { Test-DataFolderName -Folder '/srv/cisco-backups' | Should -Be '' }
        finally { $script:ConfigDir = '/opt/pscat-tool' }
    }
    It 'keeps the rule for an unset variable in the shared module only' {
        foreach ($name in 'Invoke-PSCatToolsReadOnly.ps1', 'Manage-PSCatToolsDevices.ps1', 'Get-PSCatToolsPrereqs.ps1', 'Protect-PSCatToolsBackupRoot.ps1', 'Get-PSCatToolsBackupRootAcl.ps1', 'Initialize-PSCatTools.ps1') {
            $text = Get-Content -LiteralPath (Join-Path $PSScriptRoot "../src/$name") -Raw
            $text.Contains('ExpandEnvironmentVariables') | Should -BeFalse -Because $name
            $text.Contains('PSCatTools.Common.psm1') | Should -BeTrue -Because $name
        }
    }
    It 'treats any leftover %name% pair as a variable that is not set' {
        Test-PSCatToolsUnsetVariable -Value '%my-var%/Backups' | Should -BeTrue
        Test-PSCatToolsUnsetVariable -Value '/srv/50% done/Backups' | Should -BeFalse
    }
}

Describe 'shared module: reading the three data paths' {
    BeforeAll { $env:PSCAT_TEST_ROOT = (Join-Path $TestDrive 'data') }
    AfterAll { Remove-Item Env:PSCAT_TEST_ROOT -ErrorAction SilentlyContinue }
    It 'resolves %NAME% and reports each problem in plain words' {
        $file = Join-Path $TestDrive 'settings-a.json'
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $settings = @{ Paths = @{ BackupRoot = "%PSCAT_TEST_ROOT%${sep}Backups"; OutputRoot = '%PSCAT_NO_SUCH_VARIABLE%/Output'; LogRoot = '<LOG_ROOT_PATH>' } }
        Set-Content -LiteralPath $file -Value (ConvertTo-Json $settings) -NoNewline
        $paths = Get-PSCatToolsDataPath -SettingsPath $file
        $paths.Ok | Should -BeTrue
        $paths.BackupRoot.Resolved | Should -Be (Join-Path $env:PSCAT_TEST_ROOT 'Backups')
        $paths.BackupRoot.Problem | Should -Be ''
        $paths.OutputRoot.Problem | Should -Match 'not set for this account'
        $paths.OutputRoot.Resolved | Should -Be ''
        $paths.LogRoot.Problem | Should -Be 'still a placeholder'
    }
    It 'reports missing entries, relative paths and an unreadable file without throwing' {
        $file = Join-Path $TestDrive 'settings-b.json'
        Set-Content -LiteralPath $file -Value '{ "Paths": { "BackupRoot": "relative/folder", "OutputRoot": "" } }' -NoNewline
        $paths = Get-PSCatToolsDataPath -SettingsPath $file
        $paths.BackupRoot.Problem | Should -Be 'not a full path'
        $paths.OutputRoot.Problem | Should -Be 'empty'
        $paths.LogRoot.Problem | Should -Be 'missing'
        Set-Content -LiteralPath $file -Value '{ not json' -NoNewline
        (Get-PSCatToolsDataPath -SettingsPath $file).Ok | Should -BeFalse
        (Get-PSCatToolsDataPath -SettingsPath (Join-Path $TestDrive 'nothing.json')).Problem | Should -Match 'not found'
    }
}
