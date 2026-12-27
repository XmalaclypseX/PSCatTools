# PSCatTools unit tests (Pester) for what 1.1.1 added to the menu (Manage-PSCatToolsDevices.ps1): the window that is
# cleared when the menu comes back, and the vault option V. Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded, through the AST. Read-Host, Write-Host, Clear-Host and the vault commands are
# mocked: no vault is opened, nothing is erased and nothing is started. The one exception is the last test of the
# first block, which starts the menu itself with redirected input, lets it show the last run (a read) and quits.

BeforeAll {
    $script:MenuPath = (Resolve-Path (Join-Path $PSScriptRoot '../src/Manage-PSCatToolsDevices.ps1')).Path
    $script:SourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../src')).Path
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:MenuPath, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
        }, $false)
    foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }
    # Stand-ins for the vault commands, so that they can be mocked on a PC that does not have the modules.
    function Get-SecretVault { param($Name, $ErrorAction) }
    function Get-SecretInfo { param($Name, $Vault, $ErrorAction) }
    Set-StrictMode -Version 3.0
    $script:PlaceholderRegex = '<[A-Z][A-Z0-9_]*>'
    $script:SecretNameRegex = '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z'
    $script:InputEnded = $false
    $script:PlanOnly = $false
    $script:VaultOpenResult = ''
    $script:VaultOpenNote = ''
    $script:VaultResetResult = ''
    $script:MenuText = [System.IO.File]::ReadAllText($script:MenuPath)

    function New-TestView {
        param([string]$Name, [string]$Address = '192.0.2.10', [string]$Login = 'Cisco-IOS-Cred', [string]$Enable = '', [bool]$Enabled = $true)
        [pscustomobject]@{ Index = 0; Name = $Name; Address = $Address; VendorProfile = 'Cisco.IOS'; Port = 22; CredentialSecretName = $Login; EnableSecretName = $Enable; Enabled = $Enabled; Groups = @(); Node = $null }
    }
    function New-TestOverview {
        param([string]$VaultName = 'PSCatTools', [bool]$Registered = $true, [string]$ModuleName = 'Microsoft.PowerShell.SecretStore', [string[]]$SameStore = @())
        [pscustomobject]@{ VaultName = $VaultName; Registered = $Registered; ModuleName = $ModuleName; SameStore = $SameStore; OtherKind = [string[]]@(); Problem = '' }
    }
    function Get-FunctionText {
        param([string]$Name)
        return [regex]::Match($script:MenuText, ('(?s)function {0} \{{.*?\r?\n\}}\r?\n' -f [regex]::Escape($Name))).Value
    }
}

Describe 'menu: the window is cleared when the menu comes back' {
    BeforeEach {
        $script:InputEnded = $false
        $script:Order = [System.Collections.Generic.List[string]]::new()
        Mock Write-Host { }
    }

    It 'may clear only at a real console and without -KeepScreen (keep=<Keep>, input redirected=<In>, output redirected=<Out>)' -ForEach @(
        @{ Keep = $false; In = $false; Out = $false; Want = $true }
        @{ Keep = $true; In = $false; Out = $false; Want = $false }
        @{ Keep = $false; In = $true; Out = $false; Want = $false }
        @{ Keep = $false; In = $false; Out = $true; Want = $false }
        @{ Keep = $true; In = $true; Out = $true; Want = $false }
        @{ Keep = $false; In = $true; Out = $true; Want = $false }
    ) {
        Test-ScreenClearable -KeepScreen $Keep -InputRedirected $In -OutputRedirected $Out | Should -Be $Want
    }

    It 'waits after an action, only clears after an empty choice, and leaves the start lines alone before the first action' {
        Get-MenuReturnMode -Choice 'S' -ActionDone $false | Should -BeExactly 'Wait'
        Get-MenuReturnMode -Choice 'S' -ActionDone $true | Should -BeExactly 'Wait'
        Get-MenuReturnMode -Choice '?' -ActionDone $false | Should -BeExactly 'Wait'    # 'Unknown choice.' was printed
        Get-MenuReturnMode -Choice '' -ActionDone $true | Should -BeExactly 'Clear'
        Get-MenuReturnMode -Choice '' -ActionDone $false | Should -BeExactly 'None'
    }

    It 'neither waits nor clears when the window may not be cleared' {
        Mock Read-Host { throw 'must not ask' }
        Mock Clear-Host { throw 'must not clear' }
        { Complete-MenuAction -Clearable $false } | Should -Not -Throw
        Should -Invoke Read-Host -Times 0
        Should -Invoke Clear-Host -Times 0
    }

    It 'waits for Enter first and clears after that' {
        Mock Read-Host { $script:Order.Add('ask:' + $Prompt); '' }
        Mock Clear-Host { $script:Order.Add('clear') }
        Complete-MenuAction -Clearable $true
        ($script:Order -join '|') | Should -BeExactly 'ask:Press Enter to go back to the menu|clear'
    }

    It 'clears whatever is typed at the question' {
        Mock Read-Host { 'q' }
        Mock Clear-Host { $script:Order.Add('clear') }
        Complete-MenuAction -Clearable $true
        $script:Order.Count | Should -Be 1
    }

    It 'clears without waiting when nothing was printed' {
        Mock Read-Host { throw 'must not ask' }
        Mock Clear-Host { $script:Order.Add('clear') }
        Complete-MenuAction -Clearable $true -Wait $false
        ($script:Order -join '|') | Should -BeExactly 'clear'
    }

    It 'does not clear when the input has ended' {
        Mock Read-Host { $null }
        Mock Clear-Host { throw 'must not clear' }
        { Complete-MenuAction -Clearable $true } | Should -Not -Throw
        $script:InputEnded | Should -BeTrue
        Should -Invoke Clear-Host -Times 0
    }

    It 'leaves a window that cannot be cleared as it is' {
        Mock Read-Host { '' }
        Mock Clear-Host { throw 'the handle is invalid' }
        { Complete-MenuAction -Clearable $true } | Should -Not -Throw
    }

    It 'has the switch -KeepScreen and decides once, from the console' {
        $script:MenuText | Should -Match '(?m)^\s+\[switch\]\$KeepScreen\r?$'
        $script:MenuText | Should -Match 'Test-ScreenClearable -KeepScreen \(\[bool\]\$KeepScreen\) -InputRedirected \(\[Console\]::IsInputRedirected\) -OutputRedirected \(\[Console\]::IsOutputRedirected\)'
        [regex]::Matches($script:MenuText, '\$script:ScreenClearable = Test-ScreenClearable').Count | Should -Be 1
    }

    It 'clears in one place only: after an action, never before the first menu and never on Quit' {
        [regex]::Matches($script:MenuText, '(?m)^[^#\r\n]*\bClear-Host\b').Count | Should -Be 1
        (Get-FunctionText -Name 'Complete-MenuAction') | Should -Match 'try \{ Clear-Host \} catch'
        $calls = [regex]::Matches($script:MenuText, "(?m)^\s+if \(\`$returnMode -cne 'None'\) \{ Complete-MenuAction -Clearable \`$script:ScreenClearable -Wait \(\`$returnMode -ceq 'Wait'\) \}\r?$")
        $calls.Count | Should -Be 1
        [regex]::Matches($script:MenuText, '(?m)^[^#\r\n]*\bComplete-MenuAction -').Count | Should -Be 1
        $script:MenuText | Should -Match '\$returnMode = Get-MenuReturnMode -Choice \$choice -ActionDone \$actionDone'
        $script:MenuText | Should -Match '(?m)^\$actionDone = \$false'
        $script:MenuText | Should -Match 'if \(\$choice\.Length -gt 0\) \{ \$actionDone = \$true \}'
        $loop = $script:MenuText.IndexOf('while (-not $done) {', [System.StringComparison]::Ordinal)
        $quit = $script:MenuText.IndexOf("if (`$script:InputEnded -or (`$choice -eq 'Q')) {", [System.StringComparison]::Ordinal)
        $unknown = $script:MenuText.IndexOf("Write-Host '  Unknown choice.'", [System.StringComparison]::Ordinal)
        $loop | Should -BeGreaterThan 0
        $quit | Should -BeGreaterThan $loop
        $unknown | Should -BeGreaterThan $quit
        $calls[0].Index | Should -BeGreaterThan $unknown
    }

    It 'never waits and never clears when its input is redirected' {
        $needed = @('Posh-SSH', 'Microsoft.PowerShell.SecretManagement', 'Microsoft.PowerShell.SecretStore' | Where-Object { @(Get-Module -ListAvailable -Name $_).Count -eq 0 })
        if ($needed.Count -gt 0) {
            Set-ItResult -Skipped -Because ('the menu ends before its first prompt without the module(s) ' + ($needed -join ', '))
            return
        }
        $copy = Join-Path $TestDrive 'copy'
        Copy-Item -LiteralPath $script:SourceRoot -Destination $copy -Recurse
        $data = Join-Path $TestDrive 'data'
        $settings = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $copy 'settings.json'))) -DateKind String
        $settings.SecretVaultName = 'PSCatTools-Test-No-Such-Vault'
        $settings.Paths.BackupRoot = (Join-Path $data 'Backups')
        $settings.Paths.OutputRoot = (Join-Path $data 'Output')
        $settings.Paths.LogRoot = (Join-Path $data 'Logs')
        [System.IO.File]::WriteAllText((Join-Path $copy 'settings.json'), (ConvertTo-Json -InputObject $settings -Depth 20), [System.Text.UTF8Encoding]::new($false))
        $inventory = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $copy 'inventory.json'))) -DateKind String
        $inventory.Devices = @([pscustomobject][ordered]@{ Name = 'DOC-SW-1'; Address = '192.0.2.10'; VendorProfile = 'Cisco.IOS'; Port = 22; CredentialSecretName = 'Doc-Cred'; EnableSecretName = ''; Enabled = $true; ProfileOverrides = [pscustomobject]@{} })
        [System.IO.File]::WriteAllText((Join-Path $copy 'inventory.json'), (ConvertTo-Json -InputObject $inventory -Depth 20), [System.Text.UTF8Encoding]::new($false))
        $pwsh = (Get-Process -Id $PID).Path
        # n = do not run the setup (this account has no vault of that name), s = show the last run, Enter, q = quit
        $shown = ('n', 's', '', 'q' | & $pwsh -NoProfile -File (Join-Path $copy 'Manage-PSCatToolsDevices.ps1') 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0
        $shown | Should -Match '\[V\] Vault'
        $shown | Should -Match 'No run has finished yet'
        $shown | Should -Not -Match 'Press Enter to go back to the menu'
        $shown.Contains([string][char]27 + '[2J') | Should -BeFalse
        $shown.Contains([string][char]27 + '[H') | Should -BeFalse
        Test-Path -LiteralPath $data | Should -BeFalse
        # and when the input ends without q, the menu ends with exit code 0 (with redirected input it never waits anyway)
        $cut = ('n', 's' | & $pwsh -NoProfile -File (Join-Path $copy 'Manage-PSCatToolsDevices.ps1') 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0
        $cut | Should -Match 'No run has finished yet'
        $cut | Should -Not -Match 'Press Enter to go back to the menu'
    }
}

Describe 'menu: the vault option' {
    BeforeEach {
        $script:InputEnded = $false
        $script:PlanOnly = $false
        $script:Shown = [System.Collections.Generic.List[string]]::new()
        $script:Typed = [System.Collections.Generic.Queue[object]]::new()
        Mock Write-Host { $script:Shown.Add([string]$Object) }
        Mock Read-Host { if ($script:Typed.Count -gt 0) { $script:Typed.Dequeue() } else { $null } }
        Mock Get-Module { [pscustomobject]@{ Version = [version]'9.0.0' } }
    }

    Context 'which saved logins the device list needs' {
        It 'gives one record per name, in the order of the list, with the devices that use it' {
            $need = @(Get-VaultNeed -Views @(
                    (New-TestView -Name 'SW-1'), (New-TestView -Name 'FW-1' -Address '192.0.2.20' -Login 'PanOS-Cred'), (New-TestView -Name 'SW-2' -Address '192.0.2.11')))
            $need.Count | Should -Be 2
            $need[0].SecretName | Should -BeExactly 'Cisco-IOS-Cred'
            ($need[0].Devices -join ',') | Should -BeExactly 'SW-1,SW-2'
            $need[0].Kind | Should -BeExactly 'login'
            $need[0].AskDevice | Should -BeExactly 'SW-1'
            $need[0].AskAddress | Should -BeExactly '192.0.2.10'
            $need[1].SecretName | Should -BeExactly 'PanOS-Cred'
            ($need[1].Devices -join ',') | Should -BeExactly 'FW-1'
        }

        It 'treats names that differ only in case as one saved login, as the vault does' {
            $need = @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Login 'Site-Cred'), (New-TestView -Name 'B' -Login 'site-cred')))
            $need.Count | Should -Be 1
            $need[0].SecretName | Should -BeExactly 'Site-Cred'
            ($need[0].Devices -join ',') | Should -BeExactly 'A,B'
        }

        It 'leaves out <Login>' -ForEach @(@{ Login = '' }, @{ Login = '   ' }, @{ Login = '<CRED_NAME>' }, @{ Login = 'core[1]' }, @{ Login = 'two words' }) {
            @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Login $Login))).Count | Should -Be 0
        }

        It 'names an enable secret as such, and as a login when one device also logs in with it' {
            $need = @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Enable 'Enable-1')))
            ($need | ForEach-Object { '{0}={1}' -f $_.SecretName, $_.Kind }) -join ';' | Should -BeExactly 'Cisco-IOS-Cred=login;Enable-1=enable secret'
            $both = @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Login 'One' -Enable 'Shared'), (New-TestView -Name 'B' -Login 'Shared')))
            ($both | Where-Object { $_.SecretName -ceq 'Shared' }).Kind | Should -BeExactly 'login'
        }

        It 'asks with the first device that has an address' {
            $need = @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Address '<DEVICE_ADDRESS>'), (New-TestView -Name 'B' -Address ''), (New-TestView -Name 'C' -Address '192.0.2.30')))
            $need[0].AskDevice | Should -BeExactly 'C'
            $need[0].AskAddress | Should -BeExactly '192.0.2.30'
            ($need[0].Devices -join ',') | Should -BeExactly 'A,B,C'
            @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Address '')))[0].AskDevice | Should -BeExactly ''
        }

        It 'never asks with a device that only uses the name as its enable secret' {
            $need = @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Login 'Other' -Enable 'Shared'), (New-TestView -Name 'B' -Address '192.0.2.40' -Login 'Shared')))
            $shared = @($need | Where-Object { $_.SecretName -ceq 'Shared' })[0]
            $shared.Kind | Should -BeExactly 'login'
            $shared.AskDevice | Should -BeExactly 'B'
            $shared.AskAddress | Should -BeExactly '192.0.2.40'
            ($shared.Devices -join ',') | Should -BeExactly 'A,B'
            # a name that is an enable secret only is never asked for, so it names no device
            @(Get-VaultNeed -Views @((New-TestView -Name 'A' -Enable 'Enable-1')) | Where-Object { $_.SecretName -ceq 'Enable-1' })[0].AskDevice | Should -BeExactly ''
        }

        It 'returns nothing for an empty list' {
            @(Get-VaultNeed -Views @()).Count | Should -Be 0
            @(Get-VaultNeed -Views $null).Count | Should -Be 0
        }

        It 'puts the needs into one short text' {
            $need = @(Get-VaultNeed -Views @((New-TestView -Name 'SW-1'), (New-TestView -Name 'SW-2'), (New-TestView -Name 'FW-1' -Login 'PanOS-Cred')))
            Format-VaultNeed -Need $need | Should -BeExactly 'Cisco-IOS-Cred (2 devices), PanOS-Cred (1 device)'
            Format-VaultNeed -Need @() | Should -BeExactly 'none'
        }
    }

    Context 'which device the setup script is given' {
        It 'takes the first enabled device that has an address and a login name' {
            $views = @((New-TestView -Name 'OFF-1' -Enabled $false), (New-TestView -Name 'NOADDR' -Address ''), (New-TestView -Name 'SW-1'), (New-TestView -Name 'SW-2'))
            (Select-VaultSetupDevice -Views $views).Name | Should -BeExactly 'SW-1'
        }

        It 'takes a device that is switched off when no enabled one can be used' {
            $views = @((New-TestView -Name 'NOADDR' -Address '<DEVICE_ADDRESS>'), (New-TestView -Name 'OFF-1' -Enabled $false))
            (Select-VaultSetupDevice -Views $views).Name | Should -BeExactly 'OFF-1'
        }

        It 'gives none for <Case>' -ForEach @(
            @{ Case = 'an empty list'; Views = @() }
            @{ Case = 'a device without an address'; Views = @([pscustomobject]@{ Name = 'A'; Address = ''; CredentialSecretName = 'X'; Enabled = $true }) }
            @{ Case = 'a device without a login name'; Views = @([pscustomobject]@{ Name = 'A'; Address = '192.0.2.1'; CredentialSecretName = ''; Enabled = $true }) }
            @{ Case = 'a name the setup script does not take'; Views = @([pscustomobject]@{ Name = '.hidden'; Address = '192.0.2.1'; CredentialSecretName = 'X'; Enabled = $true }) }
            @{ Case = 'a login name longer than the setup script takes'; Views = @([pscustomobject]@{ Name = 'A'; Address = '192.0.2.1'; CredentialSecretName = ('L' * 65); Enabled = $true }) }
        ) {
            Select-VaultSetupDevice -Views $Views | Should -BeNullOrEmpty
        }
    }

    Context 'what is known without opening the vault' {
        BeforeEach {
            $script:ConfigDir = Join-Path $TestDrive ('cfg-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $script:ConfigDir
            [System.IO.File]::WriteAllText((Join-Path $script:ConfigDir 'settings.json'), '{"SecretVaultName":"PSCatTools"}')
            Mock Get-SecretInfo { throw 'the vault must not be opened here' }
        }

        It 'says that the vault of this copy is registered, and names the other vaults of the account' {
            Mock Get-SecretVault {
                [pscustomobject]@{ Name = 'pscattools'; ModuleName = 'Microsoft.PowerShell.SecretStore' }
                [pscustomobject]@{ Name = 'Old-Name'; ModuleName = 'Microsoft.PowerShell.SecretStore' }
                [pscustomobject]@{ Name = 'KeePass'; ModuleName = 'SecretManagement.KeePass' }
            }
            $overview = Get-VaultOverview
            $overview.Problem | Should -BeExactly ''
            $overview.VaultName | Should -BeExactly 'PSCatTools'
            $overview.Registered | Should -BeTrue
            $overview.ModuleName | Should -BeExactly 'Microsoft.PowerShell.SecretStore'
            ($overview.SameStore -join ',') | Should -BeExactly 'Old-Name'
            ($overview.OtherKind -join ',') | Should -BeExactly 'KeePass'
            Should -Invoke Get-SecretInfo -Times 0
        }

        It 'says so when this account has no vault of that name' {
            Mock Get-SecretVault { [pscustomobject]@{ Name = 'Other'; ModuleName = 'Microsoft.PowerShell.SecretStore' } }
            $overview = Get-VaultOverview
            $overview.Registered | Should -BeFalse
            $overview.Problem | Should -BeExactly ''
            ($overview.SameStore -join ',') | Should -BeExactly 'Other'
        }

        It 'stops with a reason when settings.json names no vault yet' {
            [System.IO.File]::WriteAllText((Join-Path $script:ConfigDir 'settings.json'), '{"SecretVaultName":"<SECRET_VAULT_NAME>"}')
            Mock Get-SecretVault { throw 'must not look' }
            (Get-VaultOverview).Problem | Should -Match 'names no vault yet'
        }

        It 'stops with a reason when the vaults cannot be listed' {
            Mock Get-SecretVault { throw 'registry unreadable' }
            (Get-VaultOverview).Problem | Should -Match 'could not be looked up: registry unreadable'
        }
    }

    Context 'opening the vault' {
        It 'returns the names and types of what the vault holds' {
            Mock Get-SecretInfo { [pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential'; VaultName = 'PSCatTools' }; [pscustomobject]@{ Name = 'Note'; Type = 'String'; VaultName = 'PSCatTools' } }
            $entries = @(Get-VaultEntry -VaultName 'PSCatTools')
            $script:VaultOpenResult | Should -BeExactly 'Opened'
            ($entries | ForEach-Object { '{0}={1}' -f $_.Name, $_.Type }) -join ';' | Should -BeExactly 'Cisco-IOS-Cred=PSCredential;Note=String'
            Should -Invoke Get-SecretInfo -Times 1 -Exactly -ParameterFilter { $Vault -eq 'PSCatTools' }
        }

        It 'asks again after a password the vault does not accept, three times in all' {
            Mock Get-SecretInfo { throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.' }
            @(Get-VaultEntry -VaultName 'PSCatTools').Count | Should -Be 0
            $script:VaultOpenResult | Should -BeExactly 'WrongPassword'
            Should -Invoke Get-SecretInfo -Times 3 -Exactly
            @($script:Shown | Where-Object { $_ -match 'was not accepted \(try [12] of 3\)' }).Count | Should -Be 2
        }

        It 'goes on when the second password is the right one' {
            $script:Calls = 0
            Mock Get-SecretInfo {
                $script:Calls++
                if ($script:Calls -eq 1) { throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.' }
                [pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential' }
            }
            @(Get-VaultEntry -VaultName 'PSCatTools').Count | Should -Be 1
            $script:VaultOpenResult | Should -BeExactly 'Opened'
            $script:Calls | Should -Be 2
        }

        It 'does not ask again for another kind of failure' {
            Mock Get-SecretInfo { throw 'PowerShell is in NonInteractive mode.' }
            @(Get-VaultEntry -VaultName 'PSCatTools').Count | Should -Be 0
            $script:VaultOpenResult | Should -BeExactly 'Failed'
            $script:VaultOpenNote | Should -Match 'NonInteractive'
            Should -Invoke Get-SecretInfo -Times 1 -Exactly
        }

        It 'reports an empty vault as opened' {
            Mock Get-SecretInfo { }
            @(Get-VaultEntry -VaultName 'PSCatTools').Count | Should -Be 0
            $script:VaultOpenResult | Should -BeExactly 'Opened'
        }
    }

    Context 'choice 1: the check' {
        BeforeEach {
            $script:Need = @(Get-VaultNeed -Views @((New-TestView -Name 'SW-1'), (New-TestView -Name 'FW-1' -Login 'PanOS-Cred')))
        }

        It 'opens nothing when the vault is not registered' {
            Mock Get-SecretInfo { throw 'must not open' }
            Invoke-VaultCheck -Overview (New-TestOverview -Registered $false) -Need $script:Need
            Should -Invoke Get-SecretInfo -Times 0
            ($script:Shown -join "`n") | Should -Match 'not registered for this Windows account'
        }

        It 'says that every login is there' {
            Mock Get-SecretInfo { [pscustomobject]@{ Name = 'cisco-ios-cred'; Type = 'PSCredential' }; [pscustomobject]@{ Name = 'PanOS-Cred'; Type = 'PSCredential' } }
            Invoke-VaultCheck -Overview (New-TestOverview) -Need $script:Need
            $text = $script:Shown -join "`n"
            $text | Should -Match 'Every saved login the device list needs is there'
            $text | Should -Not -Match 'MISSING'
        }

        It 'names a missing login and how to store it' {
            Mock Get-SecretInfo { [pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential' }; [pscustomobject]@{ Name = 'Left-Over'; Type = 'String' } }
            Invoke-VaultCheck -Overview (New-TestOverview) -Need $script:Need
            $text = $script:Shown -join "`n"
            $text | Should -Match 'PanOS-Cred: MISSING, needed by 1 device\(s\); store it with \[L\] and FW-1'
            $text | Should -Match 'Also in the vault, not used by the device list: Left-Over'
            $text | Should -Match '1 of 2 saved login\(s\)'
        }

        It 'names a login that is stored as something other than a user name and password' {
            Mock Get-SecretInfo { [pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'String' }; [pscustomobject]@{ Name = 'PanOS-Cred'; Type = 'PSCredential' } }
            Invoke-VaultCheck -Overview (New-TestOverview) -Need $script:Need
            ($script:Shown -join "`n") | Should -Match 'Cisco-IOS-Cred: in the vault as String, but the tool needs a user name and password'
        }

        It 'points to choice 2 when the password is not accepted three times' {
            Mock Get-SecretInfo { throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.' }
            { Invoke-VaultCheck -Overview (New-TestOverview) -Need $script:Need } | Should -Not -Throw
            $text = $script:Shown -join "`n"
            $text | Should -Match 'did not open: the password was not accepted three times'
            $text | Should -Match 'choose \[V\] again and then 2'
        }

        It 'shows names and types only: it never reads a login' {
            $check = (Get-FunctionText -Name 'Invoke-VaultCheck') + (Get-FunctionText -Name 'Get-VaultEntry')
            $check | Should -Match 'Get-SecretInfo -Vault \$VaultName -ErrorAction Stop'
            $check | Should -Not -Match '\bGet-Secret\b(?!Info)'
            $check | Should -Not -Match 'Set-Secret|Remove-Secret|UserName|GetNetworkCredential|ConvertFrom-SecureString'
        }
    }

    Context 'choice 2: erase the vault and start new' {
        BeforeEach {
            $script:Folder = Join-Path $TestDrive ('tool-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $script:Folder
            [System.IO.File]::WriteAllText((Join-Path $script:Folder 'Initialize-PSCatTools.ps1'), '# stand-in; never run')
            $script:ToolPath = Join-Path $script:Folder 'Invoke-PSCatToolsReadOnly.ps1'
            $script:ConfigDir = $script:Folder
            $script:Started = $null
            $script:FakeExit = 0
            function Start-FakeSetup { $script:Started = @($args); $global:LASTEXITCODE = $script:FakeExit }
            $script:PwshPath = 'Start-FakeSetup'
            $script:Views = @((New-TestView -Name 'OFF-1' -Enabled $false), (New-TestView -Name 'SW-1'), (New-TestView -Name 'FW-1' -Address '192.0.2.20' -Login 'PanOS-Cred'))
            Mock Invoke-VaultRefill { }
        }

        It 'starts nothing after <Typed>' -ForEach @(@{ Typed = 'n' }, @{ Typed = '' }, @{ Typed = 'DELETE' }, @{ Typed = 'd' }) {
            $script:Typed.Enqueue($Typed)
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $script:Started | Should -BeNullOrEmpty
            $script:VaultResetResult | Should -BeExactly 'NotStarted'
            ($script:Shown -join "`n") | Should -Match 'Nothing was started and nothing was erased'
            Should -Invoke Invoke-VaultRefill -Times 0
        }

        It 'starts nothing when it cannot ask' {
            Mock Read-Host { throw 'no console' }
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $script:Started | Should -BeNullOrEmpty
        }

        It 'starts the setup script after y, with the settings folder, the vault name and the first enabled device' {
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            ($script:Started -join ' ') | Should -BeExactly ('-NoProfile -File {0} -ConfigPath {1} -VaultName PSCatTools -DeviceName SW-1' -f (Join-Path $script:Folder 'Initialize-PSCatTools.ps1'), $script:Folder)
            $script:VaultResetResult | Should -BeExactly 'Done'
        }

        It 'never hands the setup script an answer: erasing stays a question that the script itself asks' {
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            foreach ($word in '-ExistingVault', '-ReplaceCredential', '-Force', '-Confirm', 'Reset', 'Delete', 'DELETE', 'd') { $script:Started | Should -Not -Contain $word }
            $reset = Get-FunctionText -Name 'Invoke-VaultReset'
            $reset | Should -Not -Match 'ExistingVault|ReplaceCredential'
            $ask = $reset.IndexOf("Read-YesNo -Prompt '  Start the setup script now' -Default `$false", [System.StringComparison]::Ordinal)
            $start = $reset.IndexOf('& $script:PwshPath @arguments', [System.StringComparison]::Ordinal)
            $ask | Should -BeGreaterThan 0
            $start | Should -BeGreaterThan $ask
            # and the setup script still has no parameter value that erases
            $setup = [System.IO.File]::ReadAllText((Join-Path $script:SourceRoot 'Initialize-PSCatTools.ps1'))
            $setup | Should -Match "\[ValidateSet\('Use'\)\]\s+\[string\]\`$ExistingVault"
        }

        It 'says before the question what is lost, and that nothing is erased before DELETE is typed' {
            $script:Typed.Enqueue('n')
            Invoke-VaultReset -Overview (New-TestOverview -SameStore @('Old-Name')) -Views $script:Views
            $text = $script:Shown -join "`n"
            $text | Should -Match 'ERASE THE VAULT AND START NEW'
            $text | Should -Match 'Answer d, then type DELETE\. Until then nothing is erased'
            $text | Should -Match 'This cannot be undone'
            $text | Should -Match 'Lost with the vault: Cisco-IOS-Cred \(2 devices\), PanOS-Cred \(1 device\)'
            $text | Should -Match 'other vault names of that store are removed as well: Old-Name'
            $text | Should -Match "asks for the login 'Cisco-IOS-Cred' \(used by SW-1\), unless the vault already holds it"
            $text | Should -Match 'other login\(s\) the list needs: PanOS-Cred \(1 device\)'
            $text | Should -Match 'Save-PSCatToolsVaultPassword\.ps1 -Force'
        }

        It 'asks for the missing logins after the setup script ended with 0' {
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            Should -Invoke Invoke-VaultRefill -Times 1 -Exactly -ParameterFilter { ($VaultName -eq 'PSCatTools') -and (@($Need).Count -eq 2) }
        }

        It 'reminds of the saved vault password for a nightly task whenever an erase was possible, and not otherwise' {
            foreach ($case in @(
                    @{ Overview = (New-TestOverview); Reminds = $true },
                    @{ Overview = (New-TestOverview -Registered $false -ModuleName '' -SameStore @('Old-Name')); Reminds = $true },
                    @{ Overview = (New-TestOverview -Registered $false -ModuleName ''); Reminds = $false })) {
                $script:Shown.Clear()
                $script:Typed.Enqueue('y')
                Invoke-VaultReset -Overview $case.Overview -Views $script:Views
                (($script:Shown -join "`n") -match 'save the new vault password for it') | Should -Be $case.Reminds
            }
        }

        It 'asks for nothing and says that nothing was erased when the setup script stopped at a question (exit 2)' {
            $script:Typed.Enqueue('y')
            $script:FakeExit = 2
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $script:VaultResetResult | Should -BeExactly 'Stopped'
            ($script:Shown -join "`n") | Should -Match 'stopped at a question and changed nothing: nothing was erased'
            Should -Invoke Invoke-VaultRefill -Times 0
        }

        It 'asks for nothing and points to the check when the setup script failed (exit 1)' {
            $script:Typed.Enqueue('y')
            $script:FakeExit = 1
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $script:VaultResetResult | Should -BeExactly 'Failed'
            ($script:Shown -join "`n") | Should -Match 'did not finish \(exit code 1\)'
            Should -Invoke Invoke-VaultRefill -Times 0
        }

        It 'says so, and asks for no login, when the setup script cannot be started' {
            $script:Typed.Enqueue('y')
            $script:PwshPath = 'no-such-command-pscattools-test'
            { Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views } | Should -Not -Throw
            $text = $script:Shown -join "`n"
            $text | Should -Match 'could not be started'
            $text | Should -Match 'The setup script was not run'
            $script:VaultResetResult | Should -BeExactly 'NotStarted'
            Should -Invoke Invoke-VaultRefill -Times 0
        }

        It 'only plans with -WhatIf' {
            $script:PlanOnly = $true
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $script:Started[-1] | Should -BeExactly '-WhatIf'
            Should -Invoke Invoke-VaultRefill -Times 0
        }

        It 'names no device when the list has none that can be used' {
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview) -Views @()
            $script:Started | Should -Not -Contain '-DeviceName'
            ($script:Shown -join "`n") | Should -Match 'asks which device is meant'
        }

        It 'creates the vault the same way when this account has none of that name' {
            $script:Typed.Enqueue('y')
            Invoke-VaultReset -Overview (New-TestOverview -Registered $false -ModuleName '') -Views $script:Views
            $text = $script:Shown -join "`n"
            $text | Should -Match 'CREATE THE VAULT'
            $text | Should -Not -Match 'Lost with the vault'
            $text | Should -Not -Match 'erases EVERY'
            $text | Should -Match "3\. It asks for the login 'Cisco-IOS-Cred'"
            $script:Started | Should -Contain '-VaultName'
        }

        It 'warns that d erases the store when the account has a vault under another name' {
            $script:Typed.Enqueue('n')
            Invoke-VaultReset -Overview (New-TestOverview -Registered $false -ModuleName '' -SameStore @('Old-Name')) -Views $script:Views
            $text = $script:Shown -join "`n"
            $text | Should -Match 'vault under another name \(Old-Name\), so the setup asks: u or d'
            $text | Should -Match 'u uses that store and its password; the logins in it are kept'
            $text | Should -Match 'd, and then DELETE, erases EVERY login and secret'
            $text | Should -Match 'This cannot be undone'
            $text | Should -Match 'After an erase, a vault password saved for a nightly task'
            $text | Should -Not -Match 'Nothing else of this account is touched'
        }

        It 'does not say that the settings files are never touched' {
            $script:Typed.Enqueue('n')
            Invoke-VaultReset -Overview (New-TestOverview) -Views $script:Views
            $text = $script:Shown -join "`n"
            $text | Should -Match 'Not touched: the backups and reports, and the trusted SSH host keys'
            $text | Should -Match 'settings\.json and inventory\.json are changed only where a value is missing or still a <PLACEHOLDER>'
            $text | Should -Match 'on an empty list the first device you name is added'
        }

        It 'does not ask and starts nothing when <Case>' -ForEach @(
            @{ Case = 'the setup script is not there'; Prepare = { Remove-Item -LiteralPath (Join-Path $script:Folder 'Initialize-PSCatTools.ps1') }; Change = @{}; Says = 'Initialize-PSCatTools\.ps1 is not in the folder' }
            @{ Case = 'the settings files are somewhere else'; Prepare = { $script:ConfigDir = $TestDrive }; Change = @{}; Says = 'not in the folder of the scripts' }
            @{ Case = 'a module is missing'; Prepare = { Mock Get-Module { } }; Change = @{}; Says = 'modules the tool needs are not all installed' }
            @{ Case = 'the vault is of another kind'; Prepare = { }; Change = @{ ModuleName = 'SecretManagement.KeePass' }; Says = 'vault of another kind' }
            @{ Case = 'the vault name is not one the setup script takes'; Prepare = { }; Change = @{ VaultName = 'my vault' }; Says = 'not one the setup script takes' }
        ) {
            Mock Read-Host { throw 'must not ask' }
            . $Prepare
            $given = New-TestOverview
            foreach ($key in $Change.Keys) { $given.$key = $Change[$key] }
            Invoke-VaultReset -Overview $given -Views $script:Views
            $script:Started | Should -BeNullOrEmpty
            ($script:Shown -join "`n") | Should -Match $Says
            Should -Invoke Read-Host -Times 0
        }
    }

    Context 'after the setup script: the logins that are still missing' {
        BeforeEach {
            $script:Need = @(Get-VaultNeed -Views @((New-TestView -Name 'SW-1' -Enable 'Enable-1'), (New-TestView -Name 'FW-1' -Address '192.0.2.20' -Login 'PanOS-Cred')))
            $script:Held = @()
            $script:OpenAs = 'Opened'
            Mock Get-VaultEntry { $script:VaultOpenResult = $script:OpenAs; $script:VaultOpenNote = 'because'; if ($script:OpenAs -ceq 'Opened') { $script:Held } }
            Mock Invoke-StoreDeviceLogin { }
        }

        It 'asks for nothing when the vault holds every login' {
            $script:Held = @([pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential' }, [pscustomobject]@{ Name = 'panos-cred'; Type = 'PSCredential' }, [pscustomobject]@{ Name = 'Enable-1'; Type = 'SecureString' })
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $script:Need
            Should -Invoke Invoke-StoreDeviceLogin -Times 0
            ($script:Shown -join "`n") | Should -Match 'holds every login the device list needs'
        }

        It 'asks for each missing login once, naming a device that uses it, and never for one that is there' {
            $script:Held = @([pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential' }, [pscustomobject]@{ Name = 'Enable-1'; Type = 'SecureString' })
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $script:Need
            Should -Invoke Invoke-StoreDeviceLogin -Times 1 -Exactly
            Should -Invoke Invoke-StoreDeviceLogin -Times 1 -Exactly -ParameterFilter { ($SecretName -eq 'PanOS-Cred') -and ($DeviceName -eq 'FW-1') -and ($Address -eq '192.0.2.20') -and ($NewName -eq $false) }
        }

        It 'stops asking when the input has ended' {
            $script:Held = @()
            $two = @(Get-VaultNeed -Views @((New-TestView -Name 'SW-1'), (New-TestView -Name 'FW-1' -Address '192.0.2.20' -Login 'PanOS-Cred')))
            Mock Invoke-StoreDeviceLogin { $script:InputEnded = $true }
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $two
            Should -Invoke Invoke-StoreDeviceLogin -Times 1 -Exactly
        }

        It 'names a login that is there as something other than a user name and password, and does not call the vault complete' {
            $script:Held = @([pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'String' }, [pscustomobject]@{ Name = 'PanOS-Cred'; Type = 'PSCredential' }, [pscustomobject]@{ Name = 'Enable-1'; Type = 'SecureString' })
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $script:Need
            $text = $script:Shown -join "`n"
            $text | Should -Match "'Cisco-IOS-Cred' is in the vault as String, but the tool needs a user name and password"
            $text | Should -Not -Match 'holds every login the device list needs'
            Should -Invoke Invoke-StoreDeviceLogin -Times 0
        }

        It 'only names a missing enable secret' {
            $script:Held = @([pscustomobject]@{ Name = 'Cisco-IOS-Cred'; Type = 'PSCredential' }, [pscustomobject]@{ Name = 'PanOS-Cred'; Type = 'PSCredential' })
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $script:Need
            Should -Invoke Invoke-StoreDeviceLogin -Times 0
            ($script:Shown -join "`n") | Should -Match "'Enable-1' is an enable secret"
        }

        It 'asks for nothing and says where to look when the vault does not open (<OpenAs>)' -ForEach @(@{ OpenAs = 'WrongPassword'; Says = 'not accepted three times' }, @{ OpenAs = 'Failed'; Says = 'because' }) {
            $script:OpenAs = $OpenAs
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need $script:Need
            Should -Invoke Invoke-StoreDeviceLogin -Times 0
            $text = $script:Shown -join "`n"
            $text | Should -Match $Says
            $text | Should -Match 'Choose \[V\] and 1'
        }

        It 'opens no vault when the list needs no login' {
            Invoke-VaultRefill -VaultName 'PSCatTools' -Need @()
            Should -Invoke Get-VaultEntry -Times 0
        }
    }

    Context 'the option itself' {
        BeforeEach {
            $script:State = [pscustomobject]@{ Views = @((New-TestView -Name 'SW-1')) }
            Mock Get-VaultOverview { New-TestOverview }
            Mock Invoke-VaultCheck { }
            Mock Invoke-VaultReset { }
        }

        It 'does nothing after <Case>' -ForEach @(@{ Case = 'Enter'; Typed = '' }, @{ Case = 'something else'; Typed = '3' }, @{ Case = 'the letter d'; Typed = 'd' }) {
            $script:Typed.Enqueue($Typed)
            Invoke-VaultMenu -State $script:State
            Should -Invoke Invoke-VaultCheck -Times 0
            Should -Invoke Invoke-VaultReset -Times 0
        }

        It 'checks after 1 and offers the erase after 2' {
            $script:Typed.Enqueue('1')
            Invoke-VaultMenu -State $script:State
            Should -Invoke Invoke-VaultCheck -Times 1 -Exactly
            Should -Invoke Invoke-VaultReset -Times 0
            $script:Typed.Enqueue('2')
            Invoke-VaultMenu -State $script:State
            Should -Invoke Invoke-VaultReset -Times 1 -Exactly
        }

        It 'shows the vault and the logins before it asks, and opens nothing for that' {
            Mock Get-SecretInfo { throw 'the vault must not be opened here' }
            $script:Typed.Enqueue('')
            Invoke-VaultMenu -State $script:State
            $text = $script:Shown -join "`n"
            $text | Should -Match "Vault this copy uses: 'PSCatTools' \(settings\.json\), registered for this account"
            $text | Should -Match 'Cisco-IOS-Cred: SW-1'
            $text | Should -Match '2\) The vault password is forgotten or lost: erase the vault and start new'
            Should -Invoke Get-SecretInfo -Times 0
        }

        It 'asks nothing when the vault cannot be looked up' {
            Mock Get-VaultOverview { $o = New-TestOverview; $o.Problem = 'settings.json names no vault yet'; $o }
            Mock Read-Host { throw 'must not ask' }
            Invoke-VaultMenu -State $script:State
            Should -Invoke Read-Host -Times 0
            ($script:Shown -join "`n") | Should -Match 'names no vault yet'
        }

        It 'is in the menu as V' {
            $script:MenuText | Should -Match "Write-Host ' \[V\] Vault: check the saved logins, or erase it and start new when its password is lost'"
            $script:MenuText | Should -Match "\`$choice -eq 'V'\) \{\s+Invoke-VaultMenu -State \`$state"
            $script:MenuText | Should -Not -Match '[=(|]\s*Invoke-VaultMenu'
        }

        It 'has no command of its own that erases a vault, removes a login or changes the vault password' {
            foreach ($command in 'Reset-SecretStore', 'Unregister-SecretVault', 'Remove-Secret', 'Set-SecretStorePassword', 'Set-SecretStoreConfiguration', 'Register-SecretVault') {
                $script:MenuText.Contains($command) | Should -BeFalse -Because "$command must stay in the setup script, behind its questions"
            }
            # the one place where the menu writes to the vault is unchanged: a login is stored only when none is there
            [regex]::Matches($script:MenuText, 'Set-Secret ').Count | Should -Be 1
            $script:MenuText | Should -Match 'Set-Secret -Name \$SecretName -Secret \$credential -Vault \$vaultName -NoClobber'
        }
    }
}
