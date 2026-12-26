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
    Set-StrictMode -Version Latest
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
    function Set-TestCurrent {
        # Writes a Current\running-config.txt for a folder with a chosen last-write time (so "newest backup" is deterministic).
        param([string]$Root, [string]$Folder, [string]$Text, [int]$MinutesAgo)
        $directory = Join-Path $Root "$Folder/Current"
        $null = New-Item -ItemType Directory -Path $directory -Force
        $file = Join-Path $directory 'running-config.txt'
        Set-Content -LiteralPath $file -Value $Text -NoNewline
        [System.IO.File]::SetLastWriteTimeUtc($file, [datetime]::UtcNow.AddMinutes(-$MinutesAgo))
    }
    function Get-TestCurrent { param([string]$Root, [string]$Folder) Get-Content -LiteralPath (Join-Path $Root "$Folder/Current/running-config.txt") -Raw }
    function Get-TestOwner { param([string]$Root, [string]$Folder) Read-FolderOwner -Path (Join-Path $Root "$Folder/owner.json") }
    function Get-ActiveFolder {
        param([string]$Root, [string]$Device)
        @(Get-ChildItem -LiteralPath $Root -Directory | Where-Object {
                $o = Read-FolderOwner -Path (Join-Path $_.FullName 'owner.json')
                ($null -ne $o) -and ($o.Device -eq $Device) -and ($o.RenamedTo -eq '')
            } | ForEach-Object { $_.Name } | Sort-Object)
    }
}

Describe 'strict mode is on in these tests' {
    It 'throws on an undefined variable' { { $null = $thisVariableDoesNotExist } | Should -Throw }
}

Describe 'Confirm-FolderOwner: a hostname that became free' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        $script:settings = @{ Paths = @{ BackupRoot = $root } }
    }
    It 'lets another switch take over a folder whose owner now has a different hostname' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'core1' "hostname core1`nA-config`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'core1-old' 'A' '10.0.0.1') -Settings $settings
        (Get-TestOwner $root 'core1').RenamedTo | Should -Be 'core1-old'

        $ctx = New-TestContext 'core1' 'B' '10.0.0.2'
        { Confirm-FolderOwner -Ctx $ctx -Settings $settings } | Should -Not -Throw
        $owner = Get-TestOwner $root 'core1'
        $owner.Device | Should -Be 'B'
        $owner.RenamedTo | Should -Be ''
        $ctx.TakenOverFrom | Should -Be 'A'
        $ctx.PreviousFolder | Should -Be ''
        $owner.BaselineFrom | Should -Be 'A'
        Get-TestCurrent $root 'core1' | Should -Be "hostname core1`nA-config`nend`n" -Because 'B has no earlier backup of its own, so nothing is overwritten'
        @($ctx.Log | Where-Object { $_.event -eq 'FolderTakenOver' }).Count | Should -Be 1
        Get-ActiveFolder $root 'A' | Should -Be @('core1-old')
        Get-ActiveFolder $root 'B' | Should -Be @('core1')
    }
    It 'compares the new owner with its own last backup when it had a folder before' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'core1' "hostname core1`nA-config`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'core1-old' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'staging' 'B' '10.0.0.2') -Settings $settings
        Set-TestCurrent $root 'staging' "hostname staging`nB-config`nend`n" 10

        $ctx = New-TestContext 'core1' 'B' '10.0.0.2'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'staging'
        $ctx.TakenOverFrom | Should -Be ''
        Get-TestCurrent $root 'core1' | Should -Be "hostname staging`nB-config`nend`n"
        (Get-TestOwner $root 'staging').RenamedTo | Should -Be 'core1'
        Get-ActiveFolder $root 'B' | Should -Be @('core1')
    }
    It 'still refuses while the owner has not reported another hostname, and says how to hand the folder over' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        $thrown = $null
        try { Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'B' '10.0.0.2') -Settings $settings } catch { $thrown = $_.Exception }
        $thrown.Data['Kind'] | Should -Be 'FolderCollision'
        $thrown.Message | Should -Match 'owner\.json'
        $thrown.Message | Should -Not -Match 'reports the same hostname'
    }
    It 'sorts out two switches that swapped hostnames within two runs' {
        Confirm-FolderOwner -Ctx (New-TestContext 'n1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'n1' "hostname n1`nA`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'n2' 'B' '10.0.0.2') -Settings $settings
        Set-TestCurrent $root 'n2' "hostname n2`nB`nend`n" 30

        # Run 1: A now reports n2 (still B's), B now reports n1.
        { Confirm-FolderOwner -Ctx (New-TestContext 'n2' 'A' '10.0.0.1') -Settings $settings } | Should -Throw
        (Get-TestOwner $root 'n1').RenamedTo | Should -Be 'n2' -Because 'A no longer uses n1'
        { Confirm-FolderOwner -Ctx (New-TestContext 'n1' 'B' '10.0.0.2') -Settings $settings } | Should -Not -Throw
        (Get-TestOwner $root 'n1').Device | Should -Be 'B'
        (Get-TestOwner $root 'n2').RenamedTo | Should -Be 'n1'
        # Run 2: A gets n2.
        { Confirm-FolderOwner -Ctx (New-TestContext 'n2' 'A' '10.0.0.1') -Settings $settings } | Should -Not -Throw
        (Get-TestOwner $root 'n2').Device | Should -Be 'A'
        { Confirm-FolderOwner -Ctx (New-TestContext 'n1' 'B' '10.0.0.2') -Settings $settings } | Should -Not -Throw
        Get-ActiveFolder $root 'A' | Should -Be @('n2')
        Get-ActiveFolder $root 'B' | Should -Be @('n1')
    }
    It 'gives a switch its own folder back after a wrong (duplicate) hostname was corrected' {
        Confirm-FolderOwner -Ctx (New-TestContext 'nA' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'nB' 'B' '10.0.0.2') -Settings $settings
        Set-TestCurrent $root 'nB' "hostname nB`nB`nend`n" 30
        { Confirm-FolderOwner -Ctx (New-TestContext 'nA' 'B' '10.0.0.2') -Settings $settings } | Should -Throw
        (Get-TestOwner $root 'nA').Device | Should -Be 'A'
        $ctx = New-TestContext 'nB' 'B' '10.0.0.2'
        { Confirm-FolderOwner -Ctx $ctx -Settings $settings } | Should -Not -Throw
        (Get-TestOwner $root 'nB').RenamedTo | Should -Be ''
        Get-TestCurrent $root 'nB' | Should -Be "hostname nB`nB`nend`n"
        $ctx.PreviousFolder | Should -Be ''
    }
}

Describe 'Confirm-FolderOwner: several renames of one switch' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        $script:settings = @{ Paths = @{ BackupRoot = $root } }
    }
    It 'uses the newest backup and leaves exactly one active folder after na -> nb -> nc -> na' {
        Confirm-FolderOwner -Ctx (New-TestContext 'na' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'na' "hostname na`ncfgA`nend`n" 40
        Confirm-FolderOwner -Ctx (New-TestContext 'nb' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'nb' "hostname nb`ncfgB`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'nc' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'nc' "hostname nc`ncfgC`nend`n" 20
        Get-ActiveFolder $root 'A' | Should -Be @('nc')

        $ctx = New-TestContext 'na' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'nc'
        Get-TestCurrent $root 'na' | Should -Be "hostname nc`ncfgC`nend`n"
        Get-ActiveFolder $root 'A' | Should -Be @('na')
        (Get-TestOwner $root 'nc').RenamedTo | Should -Be 'na'
        (Get-TestOwner $root 'nb').RenamedTo | Should -Be 'nc'

        # ... and on to nc again: the baseline is now na's.
        Set-TestCurrent $root 'na' "hostname na`ncfgA2`nend`n" 5
        $ctx = New-TestContext 'nc' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'na'
        Get-TestCurrent $root 'nc' | Should -Be "hostname na`ncfgA2`nend`n"
        Get-ActiveFolder $root 'A' | Should -Be @('nc')
    }
    It 'finishes a rename that an earlier run started but did not complete' {
        Confirm-FolderOwner -Ctx (New-TestContext 'old' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'old' "hostname old`ncfg`nend`n" 30
        # State after a run that died between marking the old folder and writing the new owner record.
        $oldOwner = Get-TestOwner $root 'old'
        $marked = [pscustomobject][ordered]@{ Device = $oldOwner.Device; Address = $oldOwner.Address; Port = $oldOwner.Port; ClaimedUtc = $oldOwner.ClaimedUtc; RenamedTo = 'new' }
        Set-Content -LiteralPath (Join-Path $root 'old/owner.json') -Value (ConvertTo-Json $marked) -NoNewline
        Get-ActiveFolder $root 'A' | Should -Be @()

        $ctx = New-TestContext 'new' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be 'old'
        Get-TestCurrent $root 'new' | Should -Be "hostname old`ncfg`nend`n"
        Get-ActiveFolder $root 'A' | Should -Be @('new')
    }
    It 'seeds a second time without harm when only the owner record was missing' {
        Confirm-FolderOwner -Ctx (New-TestContext 'old' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'old' "hostname old`ncfg`nend`n" 30
        Set-TestCurrent $root 'new' "hostname old`ncfg`nend`n" 1      # seeded by the run that died before any owner change
        $ctx = New-TestContext 'new' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        Get-TestCurrent $root 'new' | Should -Be "hostname old`ncfg`nend`n"
        Get-ActiveFolder $root 'A' | Should -Be @('new')
    }
    It 'never replaces a newer backup with an older one after owner.json was deleted by hand' {
        Confirm-FolderOwner -Ctx (New-TestContext 'old' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'old' "hostname old`nOLDER`nend`n" 60
        Confirm-FolderOwner -Ctx (New-TestContext 'new' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'new' "hostname new`nNEWER`nend`n" 5
        Remove-Item -LiteralPath (Join-Path $root 'new/owner.json')
        $ctx = New-TestContext 'new' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        Get-TestCurrent $root 'new' | Should -Be "hostname new`nNEWER`nend`n"
        $ctx.PreviousFolder | Should -Be ''
        $ctx.FolderNote | Should -Match "newer backup than this switch's last one under 'old'"
        @($ctx.Log | Where-Object { $_.event -eq 'SeedSkipped' }).Count | Should -Be 1
        Get-ActiveFolder $root 'A' | Should -Be @('new')
    }
    It 'says so when a hand-over by deleting owner.json leaves the other switch''s newer backup as the baseline' {
        Confirm-FolderOwner -Ctx (New-TestContext 'staging' 'B' '10.0.0.2') -Settings $settings
        Set-TestCurrent $root 'staging' "hostname staging`nB-config`nend`n" 60
        Confirm-FolderOwner -Ctx (New-TestContext 'core' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'core' "hostname core`nA-config`nend`n" 5
        { Confirm-FolderOwner -Ctx (New-TestContext 'core' 'B' '10.0.0.2') -Settings $settings } | Should -Throw
        Remove-Item -LiteralPath (Join-Path $root 'core/owner.json')
        $ctx = New-TestContext 'core' 'B' '10.0.0.2'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        Get-TestCurrent $root 'core' | Should -Be "hostname core`nA-config`nend`n"
        $ctx.FolderNote | Should -Match 'expect a large difference'
        $ctx.PreviousFolder | Should -Be ''
        (Get-TestOwner $root 'core').Device | Should -Be 'B'
        Get-ActiveFolder $root 'B' | Should -Be @('core')
    }
    It 'has nothing to say when a switch simply claims its existing folder (a folder without an owner record)' {
        Set-TestCurrent $root 'sw1' "hostname sw1`ncfg`nend`n" 600
        $ctx = New-TestContext 'sw1' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.FolderNote | Should -Be ''
        $ctx.PreviousFolder | Should -Be ''
        $ctx.TakenOverFrom | Should -Be ''
        Get-TestCurrent $root 'sw1' | Should -Be "hostname sw1`ncfg`nend`n"
    }
    It 'does not touch the folders of another device while resolving a rename' {
        Confirm-FolderOwner -Ctx (New-TestContext 'x1' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'y1' 'B' '10.0.0.2') -Settings $settings
        Set-TestCurrent $root 'y1' "hostname y1`nB`nend`n" 1
        Confirm-FolderOwner -Ctx (New-TestContext 'x2' 'A' '10.0.0.1') -Settings $settings
        (Get-TestOwner $root 'y1').RenamedTo | Should -Be ''
        Get-TestCurrent $root 'y1' | Should -Be "hostname y1`nB`nend`n"
        Test-Path -LiteralPath (Join-Path $root 'x2/Current/running-config.txt') | Should -BeFalse
    }
    It 'ignores a RenamedTo value that is not a plain folder name' {
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'sw') -Force
        Set-Content -LiteralPath (Join-Path $root 'sw/owner.json') -Value '{"Device":"A","Address":"10.0.0.1","Port":22,"ClaimedUtc":"x","RenamedTo":"..\\..\\evil"}' -NoNewline
        $ctx = New-TestContext 'sw' 'A' '10.0.0.1'
        { Confirm-FolderOwner -Ctx $ctx -Settings $settings } | Should -Not -Throw
        (Get-TestOwner $root 'sw').RenamedTo | Should -Be ''
        @(Get-ChildItem -LiteralPath $root -Directory).Count | Should -Be 1
    }
}

Describe 'Get-LoginProbeRank' {
    It 'ranks proven switches first and switches whose login was refused last' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'folder-good'), (Join-Path $root 'folder-bad'), (Join-Path $root 'no-owner') -Force
        Set-Content -LiteralPath (Join-Path $root 'folder-good/owner.json') -Value '{"Device":"GOOD","Address":"10.0.0.1","Port":22}' -NoNewline
        Set-Content -LiteralPath (Join-Path $root 'folder-bad/owner.json') -Value '{"Device":"REFUSED","Address":"10.0.0.2","Port":22}' -NoNewline
        $previous = @((New-TestFailure 'REFUSED' 'Backup.Running' 'Authentication'), (New-TestFailure 'SLOW' 'Backup.Running' 'Timeout'), (New-TestFailure 'BOTH' 'Report.Mac' 'Timeout'), (New-TestFailure 'BOTH' 'Backup.Running' 'Authentication'))
        $rank = Get-LoginProbeRank -DeviceName ([string[]]@('GOOD', 'NEW', 'SLOW', 'REFUSED', 'BOTH')) -PreviousFailure $previous -BackupRoot $root
        $rank['GOOD'] | Should -Be 0
        $rank['NEW'] | Should -Be 1
        $rank['SLOW'] | Should -Be 2
        $rank['REFUSED'] | Should -Be 3
        $rank['BOTH'] | Should -Be 3
    }
    It 'does not hold it against a switch that was only skipped by the lockout guard or cut short' {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'folder-a') -Force
        Set-Content -LiteralPath (Join-Path $root 'folder-a/owner.json') -Value '{"Device":"SKIPPED","Address":"10.0.0.1","Port":22}' -NoNewline
        $previous = @((New-TestFailure 'SKIPPED' 'Backup.Running' 'LoginSkipped'), (New-TestFailure 'CUT' 'Backup.Running' 'Interrupted'), (New-TestFailure 'DOWN' 'Backup.Running' 'Network'))
        $rank = Get-LoginProbeRank -DeviceName ([string[]]@('SKIPPED', 'CUT', 'DOWN')) -PreviousFailure $previous -BackupRoot $root
        $rank['SKIPPED'] | Should -Be 0
        $rank['CUT'] | Should -Be 1
        $rank['DOWN'] | Should -Be 2
    }
    It 'works when the backup folder does not exist yet' {
        $rank = Get-LoginProbeRank -DeviceName ([string[]]@('A')) -PreviousFailure @() -BackupRoot (Join-Path $TestDrive 'does-not-exist')
        $rank['A'] | Should -Be 1
    }
}

Describe 'Get-KeptCauseKey' {
    It 'keeps an earlier refused login when the switch was only skipped this time' {
        $previous = @((New-TestFailure 'SW1' 'Backup.Running' 'Authentication'), (New-TestFailure 'SW2' 'Backup.Running' 'Timeout'))
        $fresh = @((New-TestFailure 'sw1' 'backup.running' 'LoginSkipped'), (New-TestFailure 'SW2' 'Backup.Running' 'LoginSkipped'), (New-TestFailure 'SW3' 'Backup.Running' 'LoginSkipped'))
        $keys = @(Get-KeptCauseKey -Fresh $fresh -Previous $previous)
        $keys | Should -Be @((Get-FailureKey 'SW1' 'Backup.Running'))
    }
    It 'does not keep the earlier entry when the switch was really tried again' {
        $previous = @(New-TestFailure 'SW1' 'Backup.Running' 'Authentication')
        @(Get-KeptCauseKey -Fresh @(New-TestFailure 'SW1' 'Backup.Running' 'Network') -Previous $previous).Count | Should -Be 0
        @(Get-KeptCauseKey -Fresh @() -Previous $previous).Count | Should -Be 0
    }
    It 'keeps -RetryFailed away from the refused switch end to end' {
        $previous = @(New-TestFailure 'SW1' 'Backup.Running' 'Authentication')
        $fresh = @((New-TestFailure 'SW1' 'Backup.Running' 'LoginSkipped' 'Failed' 'PSCat_NEW'), (New-TestFailure 'SW2' 'Backup.Running' 'LoginSkipped' 'Failed' 'PSCat_NEW'))
        $scope = [string[]]@((Get-FailureKey 'SW1' 'Backup.Running'), (Get-FailureKey 'SW2' 'Backup.Running'))
        $kept = [string[]]@(Get-KeptCauseKey -Fresh $fresh -Previous $previous)
        $fresh = @($fresh | Where-Object { $kept -notcontains (Get-FailureKey $_.Device $_.Activity) })
        $scope = [string[]]@($scope | Where-Object { $kept -notcontains $_ })
        $carried = @(Merge-RunFailure -Previous $previous -ScopeKey $scope -ValidKey ([string[]]@((Get-FailureKey 'SW1' 'Backup.Running'), (Get-FailureKey 'SW2' 'Backup.Running'))))
        $map = Select-RetryPair -Failure @($fresh + $carried) -ActivityPattern @('*')
        @($map.Keys) | Should -Be @('SW2')
        $carried[0].ErrorCategory | Should -Be 'Authentication'
    }
}

Describe 'Read-RunStatus: skipped login in an interrupted run' {
    It 'keeps the earlier refused login' {
        $logRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path (Join-Path $logRoot 'partial') -Force
        $running = @{
            RunId = 'PSCat_B'; State = 'Running'; FileStamp = '20260102-030405'; ExitCode = -1
            Planned = @(@{ Device = 'AUTH1'; Activity = 'Backup.Running' }, @{ Device = 'SKIP1'; Activity = 'Backup.Running' })
            Failures = @(@{ Device = 'AUTH1'; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'Authentication'; Message = 'earlier'; RunId = 'PSCat_A' })
        }
        Set-Content -LiteralPath (Join-Path $logRoot 'status.json') -Value (ConvertTo-Json $running -Depth 5) -NoNewline
        foreach ($name in 'AUTH1', 'SKIP1') {
            $record = @{ Device = $name; Results = @(@{ Device = $name; Activity = 'Backup.Running'; Status = 'Failed'; ErrorCategory = 'LoginSkipped'; Message = 'skipped' }); Log = @() }
            Set-Content -LiteralPath (Join-Path $logRoot "partial/20260102-030405-$name.json") -Value (ConvertTo-Json $record -Depth 5) -NoNewline
        }
        $state = Read-RunStatus -LogRoot $logRoot
        $byDevice = @{}
        foreach ($failure in @($state.Failures)) { $byDevice[$failure.Device] = $failure }
        $byDevice['AUTH1'].ErrorCategory | Should -Be 'Authentication'
        $byDevice['AUTH1'].RunId | Should -Be 'PSCat_A'
        $byDevice['SKIP1'].ErrorCategory | Should -Be 'LoginSkipped'
    }
}

Describe 'Hide-DiffSecret: other first-hop protocols' {
    It 'masks <Line>' -ForEach @(
        @{ Line = '+ vrrp 1 authentication PLAINSECRET' }
        @{ Line = '+ vrrp 1 authentication text PLAINSECRET' }
        @{ Line = '- glbp 10 authentication PLAINSECRET' }
        @{ Line = '+ glbp 10 authentication md5 key-string PLAINSECRET' }
        @{ Line = '+  authentication text PLAINSECRET' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Not -Match 'PLAINSECRET'
    }
    It 'leaves <Line> readable' -ForEach @(
        @{ Line = '+ vrrp 1 ip 10.0.0.1' }
        @{ Line = '+ glbp 10 priority 110' }
        @{ Line = '+ vrrp 1 authentication' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Be $Line
    }
}

Describe 'Confirm-FolderOwner: what the first backup is compared with survives a failed session' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        $script:settings = @{ Paths = @{ BackupRoot = $root } }
    }
    It 'repeats the take-over note until a backup was saved, then drops it' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'core1' "hostname core1`nA-config`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'core1-old' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'B' '10.0.0.2') -Settings $settings      # take-over; the session then fails

        $second = New-TestContext 'core1' 'B' '10.0.0.2'
        Confirm-FolderOwner -Ctx $second -Settings $settings
        $second.TakenOverFrom | Should -Be 'A'

        Clear-FolderOwnerNote -Ctx $second -Settings $settings
        $third = New-TestContext 'core1' 'B' '10.0.0.2'
        Confirm-FolderOwner -Ctx $third -Settings $settings
        $third.TakenOverFrom | Should -Be ''
        $owner = Get-TestOwner $root 'core1'
        $owner.Device | Should -Be 'B'
        $owner.BaselineFrom | Should -Be ''
        $owner.Address | Should -Be '10.0.0.2'
        $owner.Port | Should -Be 22
    }
    It 'repeats the rename note until a backup was saved, then drops it' {
        Confirm-FolderOwner -Ctx (New-TestContext 'old' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'old' "hostname old`ncfg`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'new' 'A' '10.0.0.1') -Settings $settings
        $second = New-TestContext 'new' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $second -Settings $settings
        $second.PreviousFolder | Should -Be 'old'
        Clear-FolderOwnerNote -Ctx $second -Settings $settings
        $third = New-TestContext 'new' 'A' '10.0.0.1'
        Confirm-FolderOwner -Ctx $third -Settings $settings
        $third.PreviousFolder | Should -Be ''
        (Get-TestOwner $root 'new').RenamedTo | Should -Be ''
    }
    It 'does nothing when there is no note or no owner file' {
        { Clear-FolderOwnerNote -Ctx (New-TestContext 'nothing-here' 'A' '10.0.0.1') -Settings $settings } | Should -Not -Throw
        Confirm-FolderOwner -Ctx (New-TestContext 'plain' 'A' '10.0.0.1') -Settings $settings
        $before = Get-Content -LiteralPath (Join-Path $root 'plain/owner.json') -Raw
        Clear-FolderOwnerNote -Ctx (New-TestContext 'plain' 'A' '10.0.0.1') -Settings $settings
        Get-Content -LiteralPath (Join-Path $root 'plain/owner.json') -Raw | Should -Be $before
    }
    It 'never uses a folder that still holds another switch''s backup as its own source' {
        Confirm-FolderOwner -Ctx (New-TestContext 'n1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'n1' "hostname n1`ncfgA`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'n2' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'n1' 'B' '10.0.0.2') -Settings $settings      # B takes n1 over; no backup is saved
        $ctx = New-TestContext 'n3' 'B' '10.0.0.2'                                              # B is renamed before it ever saved one
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.PreviousFolder | Should -Be ''
        Test-Path -LiteralPath (Join-Path $root 'n3/Current/running-config.txt') | Should -BeFalse
        $left = Get-TestOwner $root 'n1'
        $left.RenamedTo | Should -Be 'n3'
        $left.BaselineFrom | Should -Be 'A' -Because 'the folder still holds the other switch''s backup'
        Get-ActiveFolder $root 'B' | Should -Be @('n3')

        $back = New-TestContext 'n1' 'B' '10.0.0.2'                                             # ... and comes back to n1
        Confirm-FolderOwner -Ctx $back -Settings $settings
        $back.TakenOverFrom | Should -Be 'A'
        $back.PreviousFolder | Should -Be ''
        Get-TestCurrent $root 'n1' | Should -Be "hostname n1`ncfgA`nend`n"
        (Get-TestOwner $root 'n1').BaselineFrom | Should -Be 'A'
    }
    It 'treats another inventory device at the old owner''s address as a take-over, not as a return' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        Set-TestCurrent $root 'core1' "hostname core1`nA-config`nend`n" 30
        Confirm-FolderOwner -Ctx (New-TestContext 'core1-old' 'A' '10.0.0.1') -Settings $settings
        $ctx = New-TestContext 'core1' 'C' '10.0.0.1'
        Confirm-FolderOwner -Ctx $ctx -Settings $settings
        $ctx.TakenOverFrom | Should -Be 'A'
        @($ctx.Log | Where-Object { $_.event -eq 'FolderTakenOver' }).Count | Should -Be 1
    }
}

Describe 'Confirm-FolderOwner: in-run claim and gate' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        $script:settings = @{ Paths = @{ BackupRoot = $root } }
        $script:claims = [System.Collections.Concurrent.ConcurrentDictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $script:gate = [object]::new()
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderClaims', $claims)
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderGate', $gate)
    }
    AfterEach {
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderClaims', $null)
        [System.AppDomain]::CurrentDomain.SetData('PSCatTools.FolderGate', $null)
    }
    It 'lets only the first of two new switches with the same hostname use the folder in one run' {
        Confirm-FolderOwner -Ctx (New-TestContext 'twin' 'A' '10.0.0.1') -Settings $settings
        $thrown = $null
        try { Confirm-FolderOwner -Ctx (New-TestContext 'twin' 'B' '10.0.0.2') -Settings $settings } catch { $thrown = $_.Exception }
        $thrown.Data['Kind'] | Should -Be 'FolderCollision'
        (Get-TestOwner $root 'twin').Device | Should -Be 'A'
        [System.Threading.Monitor]::IsEntered($gate) | Should -BeFalse -Because 'the gate is released after a refusal too'
    }
    It 'does not let a refused switch hold the in-run claim against the rightful owner' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        $claims.Clear()                                                       # a new run starts
        { Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'B' '10.0.0.2') -Settings $settings } | Should -Throw
        $claims.ContainsKey('core1') | Should -BeFalse
        { Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings } | Should -Not -Throw
        $claims['core1'] | Should -Be 'A'
        [System.Threading.Monitor]::IsEntered($gate) | Should -BeFalse
    }
    It 'lets only one of two switches take over a freed folder in one run' {
        Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'A' '10.0.0.1') -Settings $settings
        Confirm-FolderOwner -Ctx (New-TestContext 'core1-old' 'A' '10.0.0.1') -Settings $settings
        $claims.Clear()
        { Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'B' '10.0.0.2') -Settings $settings } | Should -Not -Throw
        { Confirm-FolderOwner -Ctx (New-TestContext 'core1' 'C' '10.0.0.3') -Settings $settings } | Should -Throw
        (Get-TestOwner $root 'core1').Device | Should -Be 'B'
    }
}

Describe 'Select-RetryPair: a switch listed with a refused login' {
    It 'is left alone for every activity' {
        $failures = @(
            (New-TestFailure 'SW1' 'Backup.Running' 'Authentication'), (New-TestFailure 'SW1' 'Report.Mac' 'LoginSkipped'), (New-TestFailure 'SW1' 'Report.Version' 'Timeout'),
            (New-TestFailure 'SW2' 'Report.Mac' 'LoginSkipped')
        )
        $map = Select-RetryPair -Failure $failures -ActivityPattern @('*')
        @($map.Keys) | Should -Be @('SW2')
    }
}

Describe 'Hide-DiffSecret: a lone authentication line inside a block' {
    It 'masks <Line>' -ForEach @(
        @{ Line = '+  authentication PLAINSECRET' }
        @{ Line = '-    authentication PLAINSECRET  ' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Not -Match 'PLAINSECRET'
    }
    It 'leaves <Line> readable' -ForEach @(
        @{ Line = '+  authentication pre-share' }
        @{ Line = '+  authentication port-control auto' }
        @{ Line = '+  authentication open' }
        @{ Line = '+  authentication order dot1x mab' }
    ) {
        Hide-DiffSecret -DiffText $Line | Should -Be $Line
    }
}

Describe 'backup-folder permissions: which folders are refused' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '../src/Protect-PSCatToolsBackupRoot.ps1'), [ref]$null, [ref]$null)
        foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -in 'Get-ProtectRefusal', 'Get-LinkInPath' }, $false)) { . ([scriptblock]::Create($fn.Extent.Text)) }
        $script:ProtectText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Protect-PSCatToolsBackupRoot.ps1'))
        # made-up folder names in the Windows form; the function works on the text only
        $script:Above = @('C:\Users\lab', 'C:\Users\lab\AppData\Local', 'C:\Users\lab\AppData\Roaming', 'C:\ProgramData', 'C:\Users\Public')
        $script:Below = @('C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)')
    }
    It 'refuses <Path>' -ForEach @(
        @{ Path = 'D:\' }
        @{ Path = 'D:' }
        @{ Path = 'c:\' }
        @{ Path = '\\server\share' }
        @{ Path = '\\server\share\' }
        @{ Path = '\\server' }
        @{ Path = 'C:\Users' }
        @{ Path = 'C:\Users\lab' }
        @{ Path = 'c:\users\LAB\' }
        @{ Path = 'C:\Users\lab\AppData\Local' }
        @{ Path = 'C:\Users\lab\AppData' }
        @{ Path = 'C:\ProgramData' }
        @{ Path = 'C:\Windows' }
        @{ Path = 'C:\Windows\Temp\Backups' }
        @{ Path = 'C:\Program Files\PSCatTools\Backups' }
        @{ Path = 'C:/Program Files (x86)/x' }
        @{ Path = '' }
        @{ Path = '\\?\C:\Windows' }
        @{ Path = '\\?\D:\PSCatTools\Backups' }
        @{ Path = '\\.\C:\Users\lab' }
        @{ Path = '\\localhost\C$\Users\lab' }
        @{ Path = '\\server\d$' }
        @{ Path = '\\localhost\ADMIN$\Temp' }
        @{ Path = '\\localhost\admin$' }
        @{ Path = '\??\C:\Windows' }
        @{ Path = '\\?\UNC\server\share\x' }
        @{ Path = 'C:\PROGRA~1\PSCatTools' }
        @{ Path = 'D:\DATA~2' }
        @{ Path = 'D:\MICROS~1.COM\x' }
        @{ Path = 'D:\data\..\..' }
        @{ Path = 'D:\data\.\Backups' }
        @{ Path = 'D:\data.\Backups' }
        @{ Path = 'D:\data \Backups' }
    ) {
        (Get-ProtectRefusal -Path $Path -NotThisNorAbove $script:Above -NotThisNorBelow $script:Below).Length | Should -BeGreaterThan 0
    }
    It 'accepts <Path>' -ForEach @(
        @{ Path = 'C:\Users\lab\AppData\Local\PSCatTools\Backups' }
        @{ Path = 'D:\PSCatTools\Backups' }
        @{ Path = 'C:\ProgramData\PSCatTools\Logs' }
        @{ Path = '\\server\share\PSCatTools\Backups' }
        @{ Path = 'C:\Users\labrador\Backups' }
        @{ Path = 'C:\WindowsOld\Backups' }
        @{ Path = 'D:\PSCatTools.Data\Backups' }
        @{ Path = 'D:\My Data\v1.0\Backups' }
        @{ Path = '\\server\share$\PSCatTools' }
        @{ Path = 'D:\Backup~2024\x' }
        @{ Path = 'D:\PSCatTools~1backup\Backups' }
        @{ Path = '\\server\administration$\PSCatTools' }
    ) {
        Get-ProtectRefusal -Path $Path -NotThisNorAbove $script:Above -NotThisNorBelow $script:Below | Should -Be ''
    }
    It 'ignores an environment folder that is not set' {
        Get-ProtectRefusal -Path 'D:\PSCatTools\Backups' -NotThisNorAbove @($null, '') -NotThisNorBelow @($null, '') | Should -Be ''
    }
    It 'checks every folder before the question and before any permission is changed' {
        $check = $script:ProtectText.IndexOf('$refusal = Get-ProtectRefusal -Path $target -NotThisNorAbove $notAbove -NotThisNorBelow $notBelow', [System.StringComparison]::Ordinal)
        $check | Should -BeGreaterThan 0
        $check | Should -BeLessThan $script:ProtectText.IndexOf("Read-Host 'Type PROTECT to continue'", [System.StringComparison]::Ordinal)
        $check | Should -BeLessThan $script:ProtectText.IndexOf('Set-Acl -LiteralPath $target', [System.StringComparison]::Ordinal)
    }
    It 'checks the path as written and in its full form, and then works on the full form only' {
        $script:ProtectText | Should -Match '(?s)\$fullTarget = \[System\.IO\.Path\]::GetFullPath\(\$target\)\s+\$refusal = Get-ProtectRefusal -Path \$fullTarget'
        $script:ProtectText | Should -Match '\$targets\[\$checkIndex\] = \$fullTarget'
    }
    It 'looks for a link or a junction in all three paths before the question and before the first change' {
        $link = $script:ProtectText.IndexOf('$linkAt = Get-LinkInPath -Path $fullTarget', [System.StringComparison]::Ordinal)
        $link | Should -BeGreaterThan 0
        $link | Should -BeLessThan $script:ProtectText.IndexOf("Read-Host 'Type PROTECT to continue'", [System.StringComparison]::Ordinal)
        $link | Should -BeLessThan $script:ProtectText.IndexOf('Set-Acl -LiteralPath $target', [System.StringComparison]::Ordinal)
        $script:ProtectText | Should -Not -Match 'FileAttributes\]::ReparsePoint'
    }
    It 'finds a link in the path itself and in a folder above it, and none in a real folder' -Skip:([System.OperatingSystem]::IsWindows()) {
        $real = Join-Path $TestDrive 'real-data'
        $null = New-Item -ItemType Directory -Path (Join-Path $real 'Backups') -Force
        $link = Join-Path $TestDrive 'linked-data'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $real
        Get-LinkInPath -Path $link | Should -BeExactly $link
        Get-LinkInPath -Path (Join-Path $link 'Backups') | Should -BeExactly $link
        Get-LinkInPath -Path (Join-Path $link 'not-there') | Should -BeExactly $link
        # nothing inside the test folder is reported for the real path (a link above the test folder itself would be)
        Get-LinkInPath -Path (Join-Path $real 'Backups') | Should -Not -BeLike "$TestDrive*"
    }
    It 'resolves a relative config path once, and prints an undo command that survives an apostrophe in a path' {
        $script:ProtectText | Should -Match '\$ConfigPath = \[System\.IO\.Path\]::GetFullPath\(\$ExecutionContext\.SessionState\.Path\.GetUnresolvedProviderPathFromPSPath\(\$ConfigPath\)\)'
        $script:ProtectText | Should -Match "\`$quotedTarget = `"'`" \+ \`$target\.Replace\(`"'`", `"''`"\) \+ `"'`""
        $script:ProtectText | Should -Not -Match "Set-Acl -LiteralPath '\`$target'"
    }
}

Describe 'scheduled task: the program it starts' {
    BeforeAll {
        $script:RegisterText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Register-PSCatToolsNightlyTask.ps1'))
        $script:TaskText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot '../src/Get-PSCatToolsNightlyTask.ps1'))
    }
    It 'warns, in the plan, when PowerShell was installed from the Microsoft Store' {
        $warn = $script:RegisterText.IndexOf("if (`$pwshPath -match '(?i)\\WindowsApps\\') {", [System.StringComparison]::Ordinal)
        $warn | Should -BeGreaterThan 0
        $warn | Should -BeLessThan $script:RegisterText.IndexOf('Register-ScheduledTask -TaskName', [System.StringComparison]::Ordinal)
        'C:\Program Files\WindowsApps\Microsoft.PowerShell_7.6.0.0_x64__8wekyb3d8bbwe\pwsh.exe' -match '(?i)\\WindowsApps\\' | Should -BeTrue
        'C:\Program Files\PowerShell\7\pwsh.exe' -match '(?i)\\WindowsApps\\' | Should -BeFalse
    }
    It 'checks that the program of the task is still there' {
        $script:TaskText | Should -Match 'if \(\[System\.IO\.Path\]::IsPathFullyQualified\(\$program\)\) \{ \$programOk = \[System\.IO\.File\]::Exists\(\$program\) \}'
        $script:TaskText | Should -Match 'Write-Check -Ok \$programOk -Text "Program: \$program'
    }
}

Describe 'the checks script compares the list of sums in both directions' {
    It 'fails on a script that is listed and no longer there' {
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Invoke-PSCatToolsChecks.ps1'))
        $text | Should -Match 'if \(-not \$expected\.Contains\(\$name\)\) \{ \$sumProblems\.Add\("\$name is listed but the file is missing"\) \}'
    }
    It 'expects the platform files on the list as well, under platforms/' {
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Invoke-PSCatToolsChecks.ps1'))
        $text | Should -Match "foreach \(\`$file in \`$platformFiles\) \{ \`$expected\['platforms/' \+ \`$file\.Name\] = \`$file\.FullName \}"
    }
}
