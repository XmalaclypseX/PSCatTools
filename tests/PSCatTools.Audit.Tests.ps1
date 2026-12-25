# PSCatTools unit tests (Pester). Run them with tests/Invoke-PSCatToolsChecks.ps1.
# Only function definitions are loaded from the scripts, through the AST: no script's own code runs, no switch is contacted.
# Every secret-looking value in these tests and in tests/data is made up.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../src/PSCatTools.Common.psm1') -Force
    function Import-ScriptFunction {
        param([string]$Path, [string[]]$Name)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path).Path, [ref]$null, [ref]$null)
        @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Parent -isnot [System.Management.Automation.Language.FunctionMemberAst] }, $false) | Where-Object { $_.Name -in $Name })
    }
    foreach ($fn in (Import-ScriptFunction (Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1') @('Test-ToolIntegrity', 'Test-SafeName', 'Write-RunStatus', 'Write-TextFile', 'Initialize-Directory'))) { . ([scriptblock]::Create($fn.Extent.Text)) }
    foreach ($fn in (Import-ScriptFunction (Join-Path $PSScriptRoot '../src/Get-PSCatToolsConfigAudit.ps1') @('ConvertTo-CsvField', 'Format-AuditTable'))) { . ([scriptblock]::Create($fn.Extent.Text)) }
    Set-StrictMode -Version Latest
    $script:SafeNameRegex = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'
    $script:ReservedNameRegex = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'
    $script:weakText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'data/ios-weak.txt'))
    $script:weakStartup = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'data/ios-weak-startup.txt'))
    $script:weakLines = @(ConvertTo-PSCatToolsConfigLine -Text $weakText)
    $script:weakSecrets = @(Get-PSCatToolsConfigSecret -Line $weakLines)
    function New-TestLine { param([string]$Text, [string]$Parent = '') [pscustomobject]@{ Number = 1; Text = $Text; Indent = 0; Parent = $Parent; Comment = $Text.StartsWith('!') } }
    function New-TestFolder {
        param([string]$Root, [string]$Folder, [string]$Device, [string]$Running, [string]$Startup = '', [string]$CheckedUtc = '', [string]$RenamedTo = '')
        $null = New-Item -ItemType Directory -Path (Join-Path $Root $Folder 'Current') -Force
        Set-Content -LiteralPath (Join-Path $Root $Folder 'owner.json') -Value (ConvertTo-Json @{ Device = $Device; Address = '192.0.2.1'; Port = 22; RenamedTo = $RenamedTo }) -NoNewline
        Set-Content -LiteralPath (Join-Path $Root $Folder 'Current' 'running-config.txt') -Value $Running -NoNewline
        if ($Startup.Length -gt 0) { Set-Content -LiteralPath (Join-Path $Root $Folder 'Current' 'startup-config.txt') -Value $Startup -NoNewline }
        if ($CheckedUtc.Length -gt 0) { Set-Content -LiteralPath (Join-Path $Root $Folder 'last-backup.json') -Value (ConvertTo-Json @{ Device = $Device; Folder = $Folder; CheckedUtc = $CheckedUtc; Status = 'Unchanged' }) -NoNewline }
    }
}

Describe 'ConvertTo-PSCatToolsConfigLine' {
    It 'numbers lines as in the file and knows the section of an indented line' {
        $key = $weakLines | Where-Object { $_.Text -eq 'key-string 7 094F471A1A0AFAKE' }
        $key.Number | Should -Be 25
        $key.Parent | Should -Be 'key 1'
        ($weakLines | Where-Object { $_.Text -like 'password 7 *' }).Parent | Should -Be 'line vty 0 4'
        ($weakLines | Where-Object { $_.Text -eq 'hostname TEST-WEAK-SW' }).Parent | Should -Be ''
    }
    It 'closes a section at a comment line on the left margin and handles NX-OS indentation without comment lines' {
        $lines = @(ConvertTo-PSCatToolsConfigLine -Text "interface Vlan1`n ip address 10.0.0.1 255.255.255.0`n!`nip http server`nvrf context management`n  ip route 0.0.0.0/0 10.0.0.254`nsnmp-server contact x")
        ($lines | Where-Object { $_.Text -eq 'ip http server' }).Parent | Should -Be ''
        ($lines | Where-Object { $_.Text -like 'ip route*' }).Parent | Should -Be 'vrf context management'
        ($lines | Where-Object { $_.Text -like 'snmp-server contact*' }).Parent | Should -Be ''
    }
    It 'returns nothing for an empty text' { @(ConvertTo-PSCatToolsConfigLine -Text '').Count | Should -Be 0 }
}

Describe 'Get-PSCatToolsSecretStorage' {
    It 'reads <Type> / <Value> as <Storage> (<Level>)' -ForEach @(
        @{ Type = '0'; Value = 'x'; Storage = 'plain text'; Level = 'High' }
        @{ Type = ''; Value = 'x'; Storage = 'plain text'; Level = 'High' }
        @{ Type = '7'; Value = '0822455D0A16'; Storage = 'type 7 (reversible)'; Level = 'High' }
        @{ Type = '5'; Value = '$1$abcd$efgh'; Storage = 'type 5 (MD5 hash)'; Level = 'Medium' }
        @{ Type = '5'; Value = '$5$abcd$efgh'; Storage = 'SHA-2 crypt hash'; Level = 'Info' }
        @{ Type = ''; Value = '$9$abcd$efgh'; Storage = 'type 9 (scrypt hash)'; Level = 'Info' }
        @{ Type = '8'; Value = '$8$abcd$efgh'; Storage = 'type 8 (PBKDF2 hash)'; Level = 'Info' }
        @{ Type = '6'; Value = 'AAAA'; Storage = 'type 6 (AES, needs the master key)'; Level = 'Info' }
        @{ Type = '4'; Value = 'AAAA'; Storage = 'type 4 (weak hash)'; Level = 'High' }
        @{ Type = ''; Value = '0x1a2b3c'; Storage = 'localized key (hashed)'; Level = 'Info' }
    ) {
        $result = Get-PSCatToolsSecretStorage -Type $Type -Value $Value
        $result.Storage | Should -Be $Storage
        $result.Level | Should -Be $Level
    }
}

Describe 'Get-PSCatToolsConfigSecret' {
    It 'never returns a secret value' {
        ($weakSecrets | ConvertTo-Json -Depth 4) | Should -Not -Match 'FAKE'
        ($weakSecrets | ForEach-Object { $_.Text }) | Should -Not -Match 'FAKE'
    }
    It 'finds every secret line of the sample and nothing else' {
        ($weakSecrets | ForEach-Object { $_.Number }) | Should -Be @(13, 14, 16, 17, 18, 25, 27, 32, 34, 35, 40, 51, 52, 53, 54, 57, 60, 63, 65, 70, 74)
    }
    It 'classifies line <Number> as <Kind>, <Storage>, <Level>' -ForEach @(
        @{ Number = 13; Kind = 'enable secret'; Storage = 'type 5 (MD5 hash)'; Level = 'Medium' }
        @{ Number = 14; Kind = 'enable password'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 16; Kind = 'local user password'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 17; Kind = 'local user password'; Storage = 'type 9 (scrypt hash)'; Level = 'Info' }
        @{ Number = 27; Kind = 'key chain key'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 34; Kind = 'gateway redundancy key'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 51; Kind = 'SNMP community'; Storage = 'plain text'; Level = 'Medium' }
        @{ Number = 52; Kind = 'SNMP community'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 54; Kind = 'SNMP trap community'; Storage = 'plain text'; Level = 'Medium' }
        @{ Number = 60; Kind = 'TACACS+ key'; Storage = 'plain text'; Level = 'High' }
        @{ Number = 63; Kind = 'RADIUS key'; Storage = 'type 6 (AES, needs the master key)'; Level = 'Info' }
        @{ Number = 65; Kind = 'NTP key'; Storage = 'type 7 (reversible)'; Level = 'High' }
        @{ Number = 74; Kind = 'line password'; Storage = 'plain text'; Level = 'High' }
    ) {
        $secret = $weakSecrets | Where-Object { $_.Number -eq $Number }
        $secret.Kind | Should -Be $Kind
        $secret.Storage | Should -Be $Storage
        $secret.Level | Should -Be $Level
    }
    It 'does not take a community that is spelled RW for the read-write keyword' {
        $secret = $weakSecrets | Where-Object { $_.Number -eq 53 }
        $secret.Note | Should -Be ''
        $secret.Text | Should -Be 'snmp-server community <hidden> RO 10'
    }
    It 'leaves lines without a secret alone: <Line>' -ForEach @(
        @{ Line = 'service password-encryption' }, @{ Line = 'no enable password' }, @{ Line = 'key chain OSPF-KEYS' }, @{ Line = 'key 1' }
        @{ Line = 'aaa authentication login default group tacacs+ local' }, @{ Line = 'description uplink password rotation due' }
        @{ Line = 'standby 12 authentication md5 key-chain OSPF-KEYS' }, @{ Line = 'snmp-server host 192.0.2.51 traps version 3 priv snmpuser' }
        @{ Line = 'snmp-server host 192.0.2.52 use-vrf management' }, @{ Line = 'username ghost nopassword' }, @{ Line = 'set community 65010:200' }
        @{ Line = 'neighbor 192.0.2.1 send-community both' }, @{ Line = 'ip ssh version 2' }, @{ Line = 'crypto key generate rsa' }, @{ Line = '! enable password FAKE-IN-A-COMMENT' }
    ) {
        @(Get-PSCatToolsConfigSecret -Line @(New-TestLine $Line)).Count | Should -Be 0
    }
    It 'needs the right section for a bare password or key line' {
        @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'password 7 121A0C04FAKE' 'line vty 0 4'))[0].Kind | Should -Be 'line password'
        @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'key 7 121A0C04FAKE' 'tacacs server T1'))[0].Kind | Should -Be 'TACACS+ key'
        @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'key 2' 'key chain K')).Count | Should -Be 0
    }
    It 'handles NX-OS forms' {
        $user = @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'username admin password 5 $5$FAKEFAKE$notarealhash  role network-admin'))[0]
        $user.Storage | Should -Be 'SHA-2 crypt hash'
        $user.Text | Should -Be 'username admin password 5 <hidden>'
        $snmp = @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'snmp-server user admin network-admin auth md5 0xFAKE1 priv aes-128 0xFAKE2 localizedkey'))[0]
        $snmp.Level | Should -Be 'Info'
        $snmp.Text | Should -Be 'snmp-server user admin network-admin auth <hidden>'
        @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'snmp-server community FAKECOMM group network-admin'))[0].Note | Should -Be 'read-write'
    }
    It 'lists a secret the specific rules do not know, with everything after the keyword hidden' {
        $other = @(Get-PSCatToolsConfigSecret -Line @(New-TestLine 'ip ftp password 7 0822FAKE extra'))[0]
        $other.Kind | Should -Be 'other secret'
        $other.Text | Should -Be 'ip ftp password 7 <hidden>'
    }
}

Describe 'no secret value is ever shown' {
    # Each line holds the made-up value Zz9FAKE (sometimes twice, or with spaces around it). Whatever the rules make of the
    # line, the value must not come back: not from the list of secrets, not from the masking, not as a section name.
    It 'hides the value in: <Line>' -ForEach @(
        @{ Line = 'client 10.0.0.9 server-key 7 Zz9FAKE'; Parent = 'aaa server radius dynamic-author' }
        @{ Line = 'server-key 7 Zz9FAKE'; Parent = 'aaa server radius dynamic-author' }
        @{ Line = 'path scp://bak:Zz9FAKE@10.0.0.2/c'; Parent = 'archive' }
        @{ Line = 'boot system tftp://u:Zz9FAKE@10.0.0.2/image.bin'; Parent = '' }
        @{ Line = 'enrollment url http://u:Zz9FAKE@ca.example/x'; Parent = 'crypto pki trustpoint TP' }
        @{ Line = 'action 1.0 cli command "copy run ftp://u:Zz9FAKE@10.0.0.2/x"'; Parent = 'event manager applet A' }
        @{ Line = 'authentication text Zz9FAKE'; Parent = 'hsrp 1' }
        @{ Line = 'authentication Zz9FAKE'; Parent = 'vrrp 10' }
        @{ Line = 'authentication md5 key-string 7 Zz9FAKE'; Parent = 'hsrp 2' }
        @{ Line = 'ipv6 ospf authentication ipsec spi 500 md5 Zz9FAKE'; Parent = 'interface Vlan1' }
        @{ Line = 'ospfv3 authentication ipsec spi 500 md5 7 Zz9FAKE'; Parent = 'interface Vlan1' }
        @{ Line = 'ipv6 ospf encryption ipsec spi 500 esp 3des Zz9FAKE sha1 Zz9FAKE'; Parent = 'interface Vlan1' }
        @{ Line = 'set session-key inbound esp 256 cipher Zz9FAKE authenticator Zz9FAKE'; Parent = 'crypto map M 10 ipsec-manual' }
        @{ Line = 'snmp-server user u g v3 auth sha Zz9FAKE priv aes 128 Zz9FAKE'; Parent = '' }
        @{ Line = 'snmp-server user u g v3 auth sha 7 Zz9FAKE'; Parent = '' }
        @{ Line = 'snmp-server mib community-map Zz9FAKE context x'; Parent = '' }
        @{ Line = 'pac key 7 Zz9FAKE'; Parent = 'radius server R' }
        @{ Line = 'failover key Zz9FAKE'; Parent = '' }
        @{ Line = 'user-pin Zz9FAKE'; Parent = 'crypto pki token default' }
        @{ Line = 'wireless mobility group key Zz9FAKE'; Parent = '' }
        @{ Line = 'event manager environment _pw Zz9FAKE'; Parent = '' }
        @{ Line = 'pre-shared-key address 192.0.2.1 key Zz9FAKE'; Parent = 'crypto keyring K' }
        @{ Line = 'pre-shared-key local 6 Zz9FAKE'; Parent = 'peer P' }
        @{ Line = 'tacacs-server key 0 my Zz9FAKE phrase'; Parent = '' }
        @{ Line = 'key 0 my Zz9FAKE phrase'; Parent = 'radius server R' }
        @{ Line = 'key Zz9FAKE'; Parent = 'some block these rules do not know' }
        @{ Line = 'username a password 7 "pass Zz9FAKE"'; Parent = '' }
        @{ Line = 'enable password two words Zz9FAKE'; Parent = '' }
        @{ Line = 'password 7 Zz9FAKE'; Parent = 'neighbor 192.0.2.1' }
        @{ Line = 'key-string my Zz9FAKE key'; Parent = 'key 1' }
        @{ Line = 'ntp authentication-key 5 md5 Zz9FAKE 7'; Parent = '' }
        @{ Line = 'description the password is Zz9FAKE'; Parent = 'interface Gi1' }
        @{ Line = 'no username x password Zz9FAKE'; Parent = '' }
        @{ Line = '! old enable secret Zz9FAKE'; Parent = '' }
        @{ Line = 'ip http client password 0 Zz9FAKE'; Parent = '' }
        @{ Line = 'some new feature secret Zz9FAKE extra'; Parent = '' }
        @{ Line = 'authentication mode hmac-sha-256 Zz9FAKE'; Parent = 'af-interface default' }
        @{ Line = 'authentication mode hmac-sha-256 7 Zz9FAKE'; Parent = 'af-interface default' }
        @{ Line = 'snmp-server community 0 Zz9FAKE'; Parent = '' }
        @{ Line = 'snmp-server community 7 Zz9FAKE RO'; Parent = '' }
        @{ Line = 'area 0 authentication ipsec spi 500 md5 Zz9FAKE'; Parent = 'router ospfv3 1' }
        @{ Line = 'area 0 encryption ipsec spi 500 esp null sha1 7 Zz9FAKE'; Parent = 'router ospfv3 1' }
        @{ Line = 'area 0 virtual-link 192.0.2.1 authentication ipsec spi 500 md5 Zz9FAKE'; Parent = 'router ospfv3 1' }
        @{ Line = 'authentication ipsec spi 256 sha1 7 Zz9FAKE'; Parent = '' }
        @{ Line = 'ip pim hello-authentication ah-md5 Zz9FAKE'; Parent = 'interface Vlan1' }
        @{ Line = 'ip pim hello-authentication ah-md5 3 Zz9FAKE'; Parent = 'interface Vlan1' }
        @{ Line = 'sap pmk Zz9FAKE mode-list gcm-encrypt'; Parent = 'cts manual' }
        @{ Line = 'cts sap pmk Zz9FAKE mode-list gcm-encrypt'; Parent = 'interface Vlan1' }
        @{ Line = 'path ftp://u:p@ssZz9FAKE@192.0.2.2/x'; Parent = 'archive' }
        @{ Line = 'mail-server u:Zz9FAKE@smtp.example priority 1'; Parent = 'call-home' }
        @{ Line = 'username a password 0 p role Zz9FAKE'; Parent = '' }
        @{ Line = 'authentication md5 Zz9FAKE'; Parent = 'vrrp 1' }
        @{ Line = 'snmp-server host 192.0.2.1 informs vrf X version 2c Zz9FAKE'; Parent = '' }
        @{ Line = 'snmp-server host 192.0.2.1 version 2c "Zz9FAKE Zz9FAKE"'; Parent = '' }
        @{ Line = 'aaa configuration radius password 0 Zz9FAKE'; Parent = '' }
        @{ Line = 'ip sla auth md5 Zz9FAKE'; Parent = '' }
        @{ Line = 'snmp-server user u network-admin priv Zz9FAKE'; Parent = '' }
        @{ Line = 'license smart register idtoken Zz9FAKE'; Parent = '' }
        @{ Line = 'event manager environment _community Zz9FAKE'; Parent = '' }
        @{ Line = 'alias exec x ssh -l u -pw Zz9FAKE 192.0.2.9'; Parent = '' }
        @{ Line = 'enrollment url scep://Zz9FAKE@ca.example'; Parent = 'crypto pki trustpoint T' }
    ) {
        Hide-PSCatToolsConfigSecret -Text " $Line" -Section $Parent | Should -Not -Match 'Zz9FAKE'
        $entry = [pscustomobject]@{ Number = 7; Text = $Line; Indent = 1; Parent = $Parent; Comment = $Line.StartsWith('!') }
        (@(Get-PSCatToolsConfigSecret -Line @($entry)) | ConvertTo-Json -Depth 3) | Should -Not -Match 'Zz9FAKE'
    }
    It 'masks a secret in the name of a section and in the lines under it' {
        $text = "aaa group server tacacs+ G`n server-private 192.0.2.5 key 7 Zz9FAKE`n  timeout 5`nend"
        $lines = @(ConvertTo-PSCatToolsConfigLine -Text $text)
        (@(Get-PSCatToolsConfigSecret -Line $lines) | ConvertTo-Json -Depth 3) | Should -Not -Match 'Zz9FAKE'
        $compare = Compare-PSCatToolsSavedConfig -RunningText $text -StartupText "aaa group server tacacs+ G`nend"
        $compare.State | Should -Be 'Unsaved'
        ($compare.OnlyRunning -join "`n") | Should -Not -Match 'Zz9FAKE'
        ($compare.OnlyRunning -join "`n") | Should -Match 'timeout 5'
    }
    It 'lists these as secrets: <Line>' -ForEach @(
        @{ Line = 'server-key 7 Zz9FAKE'; Parent = 'aaa server radius dynamic-author'; Kind = 'RADIUS key' }
        @{ Line = 'path scp://bak:Zz9FAKE@10.0.0.2/c'; Parent = 'archive'; Kind = 'password in a URL' }
        @{ Line = 'authentication text Zz9FAKE'; Parent = 'hsrp 1'; Kind = 'gateway redundancy key' }
        @{ Line = 'ipv6 ospf authentication ipsec spi 500 md5 Zz9FAKE'; Parent = 'interface Vlan1'; Kind = 'IPsec key' }
        @{ Line = 'event manager environment _pw Zz9FAKE'; Parent = ''; Kind = 'script variable' }
        @{ Line = 'password 7 Zz9FAKE'; Parent = 'neighbor 192.0.2.1'; Kind = 'routing neighbor password' }
    ) {
        $entry = [pscustomobject]@{ Number = 7; Text = $Line; Indent = 1; Parent = $Parent; Comment = $false }
        @(Get-PSCatToolsConfigSecret -Line @($entry))[0].Kind | Should -Be $Kind
    }
    It 'keeps the rest of a URL readable' {
        Hide-PSCatToolsConfigSecret -Text ' path scp://bak:Zz9FAKE@10.0.0.2/c' -Section 'archive' | Should -Be ' path scp://bak:<hidden>@10.0.0.2/c'
    }
}

Describe 'Hide-PSCatToolsConfigSecret' {
    It 'hides the value and keeps the indentation' { Hide-PSCatToolsConfigSecret -Text ' password 7 121AFAKE' -Section 'line vty 0 4' | Should -Be ' password 7 <hidden>' }
    It 'hides after any secret keyword when no rule matches' {
        Hide-PSCatToolsConfigSecret -Text 'some feature token FAKETOKEN more' | Should -Be 'some feature token <hidden>'
        Hide-PSCatToolsConfigSecret -Text ' key 7 0822FAKE' -Section 'some unknown server block' | Should -Be ' key <hidden>'
    }
    It 'leaves ordinary lines as they are: <Line>' -ForEach @(@{ Line = ' switchport access vlan 10' }, @{ Line = 'ip community-list standard CL1 permit 65010:100' }, @{ Line = ' key 1' }, @{ Line = 'service password-encryption' }, @{ Line = 'no service password-encryption' }, @{ Line = 'aaa authentication login default local' }, @{ Line = ' set community 65010:200' }, @{ Line = 'ip ssh version 2' }, @{ Line = 'crypto key generate rsa' }, @{ Line = ' rsakeypair TP-self-signed-1' }, @{ Line = '! Last configuration change at 09:15:02 UTC Wed Dec 23 2026 by jdoe' }, @{ Line = 'ip bgp-community new-format' }, @{ Line = ' bgp community new-format' }, @{ Line = 'aaa new-model' }, @{ Line = 'aaa group server tacacs+ G' }, @{ Line = ' hash md5' }, @{ Line = ' ip ospf authentication message-digest' }, @{ Line = 'snmp-server host 192.0.2.51 traps version 3 priv snmpuser' }, @{ Line = ' ip address 10.10.10.2 255.255.255.0' }, @{ Line = 'ip route 0.0.0.0 0.0.0.0 10.0.0.1' }, @{ Line = ' switchport trunk allowed vlan 10,20' }, @{ Line = 'access-list 10 permit 192.0.2.0 0.0.0.255' }, @{ Line = 'logging host 192.0.2.9' }) {
        Hide-PSCatToolsConfigSecret -Text $Line -Section 'key chain K' | Should -Be $Line
    }
}

Describe 'no secret value is shown by the search or in the report, whatever the syntax' {
    BeforeAll {
        foreach ($fn in (Import-ScriptFunction (Join-Path $PSScriptRoot '../src/Invoke-PSCatToolsReadOnly.ps1') @('Hide-DiffSecret'))) { . ([scriptblock]::Create($fn.Extent.Text)) }
    }
    # every value holds the marker ZQ9, so a value that is shown is easy to see
    It 'hides the value of <Line>' -ForEach @(
        @{ Line = 'snmp-community-string ZQ9comm;' }
        @{ Line = '          snmp-community-string ZQ9comm;' }
        @{ Line = '<phash>$5$ZQ9abc$ZQ9def</phash>' }
        @{ Line = '<snmp-community-string>ZQ9comm</snmp-community-string>' }
        @{ Line = '<password>ZQ9plain</password>' }
        @{ Line = '<bind-password>-AQ==ZQ9ZQ9ZQ9=</bind-password>' }
        @{ Line = '<entry name="x"><key>ZQ9key</key></entry>' }
        @{ Line = 'phash $5$ZQ9salt$ZQ9hash;' }
        @{ Line = 'password -AQ==ZQ9ZQ9ZQ9ZQ9=;' }
        @{ Line = 'something-unknown -AQ==ZQ9ZQ9ZQ9ZQ9=;' }
        @{ Line = 'unknown-word $6$ZQ9salt$ZQ9hashZQ9hash' }
        @{ Line = 'password prompt#ZQ9' }
        @{ Line = 'enable password recovery-ZQ9' }
        @{ Line = 'security wpa psk set-key ascii 0 ZQ9key' }
        @{ Line = 'snmp-server host 192.0.2.1 vrf MGMT version 2c ZQ9comm' }
        @{ Line = 'snmp-server host 192.0.2.1 vrf MGMT informs version 2c ZQ9comm' }
        @{ Line = 'snmp-server host 192.0.2.1 version 2c ZQ9comm' }
        @{ Line = 'authentication mode hmac-sha-256 0 ZQ9pass' }
        @{ Line = 'path ftp://admin:ZQ9pass@192.0.2.1/cfg' }
        @{ Line = 'mail-server admin:ZQ9pass@192.0.2.1' }
        @{ Line = 'event manager environment _smtp_pass ZQ9pass' }
        @{ Line = 'cts sap pmk ZQ91234ABCD' }
        @{ Line = 'license smart register idtoken ZQ9token' }
        @{ Line = 'user-pin ZQ9123456' }
        @{ Line = 'action 1 cli command "plink -pw ZQ9pass host"' }
        @{ Line = 'enable secret 9 $9$ZQ9salt$ZQ9hash' }
        @{ Line = 'snmp-server community ZQ9comm RO' }
        @{ Line = 'tacacs-server key 7 ZQ9070C285F4D06' }
    ) {
        Hide-PSCatToolsConfigSecret -Text $Line | Should -Not -Match 'ZQ9'
        foreach ($mark in '+', '-', ' ') { Hide-DiffSecret -DiffText ($mark + $Line) | Should -Not -Match 'ZQ9' }
    }
    It 'keeps the marker and the order of the diff lines, and leaves the header lines as they are' {
        $diff = "--- old`n+++ new`n@@ -1,2 +1,2 @@`n interface Vlan1`n-snmp-server host 192.0.2.1 vrf MGMT version 2c ZQ9comm`n+path ftp://admin:ZQ9pass@192.0.2.1/cfg"
        $out = @((Hide-DiffSecret -DiffText $diff) -split "`n")
        $out.Count | Should -Be 6
        $out[0] | Should -BeExactly '--- old'
        $out[1] | Should -BeExactly '+++ new'
        $out[2] | Should -BeExactly '@@ -1,2 +1,2 @@'
        $out[3] | Should -BeExactly ' interface Vlan1'
        $out[4][0] | Should -Be '-'
        $out[5][0] | Should -Be '+'
        ($out -join "`n") | Should -Not -Match 'ZQ9'
    }
    It 'still shows a line that only looks like one with a secret: <Line>' -ForEach @(
        @{ Line = 'password strength-check' }
        @{ Line = 'no service password-recovery' }
        @{ Line = 'service password-encryption' }
        @{ Line = 'ip community-list standard CL permit 65000:100' }
        @{ Line = '<hostname>fw1</hostname>' }
        @{ Line = 'route-map X permit 10' }
    ) {
        Hide-PSCatToolsConfigSecret -Text $Line | Should -BeExactly $Line
    }
    It 'lists the wireless key of a Catalyst 9800 as a secret, with the value hidden' {
        $found = @(Get-PSCatToolsConfigSecret -Line @(ConvertTo-PSCatToolsConfigLine -Text "wlan lab 1 lab`n security wpa psk set-key ascii 0 ZQ9key"))
        $found.Count | Should -Be 1
        $found[0].Kind | Should -Be 'wireless key'
        $found[0].Text | Should -Not -Match 'ZQ9'
    }
}

Describe 'Get-PSCatToolsTextProblem' {
    BeforeAll { $script:Sample = '{ "Note": "B' + [char]0xFC + 'ro" }' }
    It 'finds no problem in <Case>' -ForEach @(
        @{ Case = 'UTF-8 without a mark'; Bytes = { [System.Text.UTF8Encoding]::new($false).GetBytes($script:Sample) } }
        @{ Case = 'UTF-8 with a mark'; Bytes = { [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.UTF8Encoding]::new($false).GetBytes($script:Sample) } }
        @{ Case = 'UTF-16 little endian with its mark'; Bytes = { [byte[]](0xFF, 0xFE) + [System.Text.UnicodeEncoding]::new($false, $false).GetBytes($script:Sample) } }
        @{ Case = 'UTF-16 big endian with its mark'; Bytes = { [byte[]](0xFE, 0xFF) + [System.Text.UnicodeEncoding]::new($true, $false).GetBytes($script:Sample) } }
        @{ Case = 'plain ASCII'; Bytes = { [System.Text.Encoding]::ASCII.GetBytes('{ "a": 1 }') } }
    ) {
        Get-PSCatToolsTextProblem -Bytes ([byte[]](& $Bytes)) | Should -Be ''
    }
    It 'finds the problem in a file saved as ANSI, and in a UTF-16 file that is cut inside a character' {
        Get-PSCatToolsTextProblem -Bytes ([System.Text.Encoding]::Latin1.GetBytes($script:Sample)) | Should -Match 'not valid in its encoding'
        Get-PSCatToolsTextProblem -Bytes ([byte[]](0xFF, 0xFE, 0x41, 0x00, 0x00, 0xD8)) | Should -Match 'not valid in its encoding'
    }
    It 'finds no problem in an empty file or in none' {
        Get-PSCatToolsTextProblem -Bytes ([byte[]]@()) | Should -Be ''
        Get-PSCatToolsTextProblem -Bytes $null | Should -Be ''
    }
}

Describe 'Get-PSCatToolsConfigHeader' {
    It 'reads who changed and who saved, and notices a change after the last save' {
        $header = Get-PSCatToolsConfigHeader -Text $weakText
        $header.ChangedBy | Should -Be 'jdoe'
        $header.ChangedAt | Should -Be '09:15:02 UTC Wed Dec 23 2026'
        $header.SavedBy | Should -Be 'labadmin'
        $header.ChangedAfterSave | Should -BeTrue
    }
    It 'gives empty fields for a config without those lines, and no verdict across time zones' {
        (Get-PSCatToolsConfigHeader -Text "!Command: show running-config`nhostname X").ChangedBy | Should -Be ''
        (Get-PSCatToolsConfigHeader -Text "! Last configuration change at 09:15:02 CET Wed Dec 23 2026`n! NVRAM config last updated at 10:15:02 UTC Wed Dec 23 2026 by a").ChangedAfterSave | Should -BeNullOrEmpty
    }
}

Describe 'Compare-PSCatToolsSavedConfig' {
    It 'reports the lines that differ, with secrets hidden, and ignores how the two commands print' {
        $result = Compare-PSCatToolsSavedConfig -RunningText $weakText -StartupText $weakStartup
        $result.State | Should -Be 'Unsaved'
        $result.OnlyRunning | Should -Be @('no service password-encryption', 'ip http server', 'snmp-server community <hidden> RW 10')
        $result.OnlyStartup | Should -Be @('service password-encryption', 'snmp-server community <hidden> RO 10')
    }
    It 'says Saved when only comments and counters differ' {
        (Compare-PSCatToolsSavedConfig -RunningText "Building configuration...`nCurrent configuration : 10 bytes`n! x`nhostname A`nend" -StartupText "Using 10 out of 100 bytes`n! y`nhostname A`nend").State | Should -Be 'Saved'
    }
    It 'tells the same command under two interfaces apart' {
        $running = "interface Gi1`n shutdown`ninterface Gi2`n no shutdown"
        $startup = "interface Gi1`n no shutdown`ninterface Gi2`n shutdown"
        $result = Compare-PSCatToolsSavedConfig -RunningText $running -StartupText $startup
        $result.OnlyRunning | Should -Be @('interface Gi1 / shutdown', 'interface Gi2 / no shutdown')
    }
    It 'does not guess without a startup config' { (Compare-PSCatToolsSavedConfig -RunningText 'hostname A' -StartupText '').State | Should -Be 'NotKnown' }
}

Describe 'Compare-PSCatToolsSavedConfig: letter case' {
    It 'sees a difference when a line differs only in upper and lower case' {
        $r = Compare-PSCatToolsSavedConfig -RunningText "hostname A`nsnmp-server location Rack-A`ninterface Vlan1`n description Uplink" -StartupText "hostname A`nsnmp-server location rack-a`ninterface Vlan1`n description uplink"
        $r.State | Should -Be 'Unsaved'
        $r.OnlyRunning.Count | Should -Be 2
        $r.OnlyStartup.Count | Should -Be 2
    }
    It 'still reports Saved for two equal texts' {
        (Compare-PSCatToolsSavedConfig -RunningText "hostname A`ninterface Vlan1`n shutdown" -StartupText "hostname A`ninterface Vlan1`n shutdown").State | Should -Be 'Saved'
    }
}

Describe 'Get-PSCatToolsConfigFinding' {
    BeforeAll { $script:found = @(Get-PSCatToolsConfigFinding -Line $weakLines -Secret $weakSecrets) }
    It 'reports <Id> at level <Level>' -ForEach @(
        @{ Id = 'SEC-READABLE'; Level = 'High' }, @{ Id = 'SEC-ENABLE-PW'; Level = 'High' }, @{ Id = 'SEC-NOPASSWORD'; Level = 'High' }, @{ Id = 'SNMP-RW'; Level = 'High' }
        @{ Id = 'SNMP-V2C'; Level = 'Medium' }, @{ Id = 'SNMP-NO-ACL'; Level = 'Medium' }, @{ Id = 'MGMT-TELNET'; Level = 'High' }, @{ Id = 'MGMT-VTY-ACL'; Level = 'Medium' }
        @{ Id = 'MGMT-HTTP'; Level = 'Medium' }, @{ Id = 'SEC-NO-ENCRYPTION'; Level = 'Low' }, @{ Id = 'AAA-NONE'; Level = 'Info' }, @{ Id = 'LOG-NONE'; Level = 'Low' }, @{ Id = 'NTP-NONE'; Level = 'Low' }
    ) {
        @($found | Where-Object { ($_.Id -eq $Id) -and ($_.Level -eq $Level) }).Count | Should -BeGreaterThan 0
    }
    It 'names the lines and never shows a value' {
        ($found | Where-Object { $_.Id -eq 'SNMP-NO-ACL' }).Lines | Should -Be '51'
        ($found | Where-Object { $_.Id -eq 'MGMT-VTY-ACL' }).Lines | Should -Be '69'
        ($found | ConvertTo-Json -Depth 4) | Should -Not -Match 'FAKE'
    }
    It 'is quiet about a hardened config' {
        $good = "version 17.9`nservice password-encryption`nenable secret 9 `$9`$FAKE`$nothash`naaa new-model`nip ssh version 2`nno ip http server`nlogging host 192.0.2.9`nntp server 192.0.2.8`nline vty 0 4`n access-class 10 in`n exec-timeout 10 0`n transport input ssh`nend"
        $lines = @(ConvertTo-PSCatToolsConfigLine -Text $good)
        @(Get-PSCatToolsConfigFinding -Line $lines -Secret @(Get-PSCatToolsConfigSecret -Line $lines)).Count | Should -Be 0
    }
    It 'uses the NX-OS rules for an NX-OS config' {
        $lines = @(ConvertTo-PSCatToolsConfigLine -Text "!Command: show running-config`nfeature telnet`nno password strength-check`nhostname N")
        (@(Get-PSCatToolsConfigFinding -Line $lines -Secret @()) | ForEach-Object { $_.Id }) | Should -Be @('MGMT-TELNET', 'SEC-PW-STRENGTH', 'LOG-NONE', 'NTP-NONE')
    }
}

Describe 'backup folders, age and search' {
    BeforeAll {
        $script:root = Join-Path $TestDrive 'Backups'
        $now = [datetime]::new(2026, 12, 24, 12, 0, 0, [System.DateTimeKind]::Utc)
        $script:now = $now
        New-TestFolder -Root $root -Folder 'SW-FRESH' -Device 'SW-FRESH' -Running $weakText -Startup $weakStartup -CheckedUtc $now.AddHours(-6).ToString('o')
        New-TestFolder -Root $root -Folder 'SW-STALE' -Device 'SW-STALE' -Running "hostname SW-STALE`nend" -Startup "hostname SW-STALE`nend" -CheckedUtc $now.AddDays(-5).ToString('o')
        New-TestFolder -Root $root -Folder 'SW-OLDDATA' -Device 'SW-OLDDATA' -Running "hostname SW-OLDDATA`nend"
        New-TestFolder -Root $root -Folder 'OLD-NAME' -Device 'SW-FRESH' -Running "hostname OLD-NAME`nend" -CheckedUtc $now.AddDays(-40).ToString('o') -RenamedTo 'SW-FRESH'
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'not-a-switch') -Force
    }
    It 'lists the folders that belong to a switch' {
        (@(Get-PSCatToolsBackupFolder -BackupRoot $root) | ForEach-Object { $_.Folder }) | Should -Be @('OLD-NAME', 'SW-FRESH', 'SW-OLDDATA', 'SW-STALE')
        @(Get-PSCatToolsBackupFolder -BackupRoot (Join-Path $TestDrive 'nothing-here')).Count | Should -Be 0
    }
    It 'marks an old backup overdue, but not a folder without a recorded time or one kept under an old name' {
        $audits = @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 2 -NowUtc $now)
        ($audits | Where-Object { $_.Folder -eq 'SW-STALE' }).Overdue | Should -BeTrue
        ($audits | Where-Object { $_.Folder -eq 'SW-STALE' }).AgeDays | Should -Be 5
        ($audits | Where-Object { $_.Folder -eq 'SW-FRESH' }).Overdue | Should -BeFalse
        ($audits | Where-Object { $_.Folder -eq 'SW-OLDDATA' }).Overdue | Should -BeFalse
        ($audits | Where-Object { $_.Folder -eq 'SW-OLDDATA' }).AgeDays | Should -BeNullOrEmpty
        ($audits | Where-Object { $_.Folder -eq 'OLD-NAME' }).Overdue | Should -BeFalse
        @(Get-PSCatToolsFleetAudit -BackupRoot $root -StaleDays 0 -NowUtc $now | Where-Object { $_.Overdue }).Count | Should -Be 0
    }
    It 'gives one row per named switch, picks its current folder and reports a switch without a backup' {
        $audits = @(Get-PSCatToolsFleetAudit -BackupRoot $root -DeviceName ([string[]]@('SW-FRESH', 'SW-NEVER')) -StaleDays 2 -NowUtc $now)
        $audits.Count | Should -Be 2
        $audits[0].Folder | Should -Be 'SW-FRESH'
        $audits[0].Unsaved.State | Should -Be 'Unsaved'
        $audits[0].Header.ChangedBy | Should -Be 'jdoe'
        $audits[1].HasConfig | Should -BeFalse
        $audits[1].Overdue | Should -BeFalse
    }
    It 'finds a text in the saved configs and hides secrets in the hits' {
        $hits = @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern 'ENABLE PASSWORD')
        $hits.Count | Should -Be 1
        $hits[0].Device | Should -Be 'SW-FRESH'
        $hits[0].Number | Should -Be 14
        $hits[0].Text | Should -Be 'enable password <hidden>'
        @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern '^hostname\s' -Regex).Count | Should -Be 4
        @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern '^hostname\s' -Regex -DeviceName ([string[]]@('SW-ST*'))).Count | Should -Be 1
        @(Find-PSCatToolsConfigText -BackupRoot $root -Pattern 'service password-encryption' -IncludeStartup | Where-Object { $_.File -eq 'startup' }).Count | Should -Be 1
        { Find-PSCatToolsConfigText -BackupRoot $root -Pattern '(' -Regex } | Should -Throw
    }
}

Describe 'audit script helpers' {
    It 'quotes a CSV field and defuses a leading formula character' {
        ConvertTo-CsvField -Text 'say "hi", please' | Should -Be '"say ""hi"", please"'
        ConvertTo-CsvField -Text '=cmd|x' | Should -Be '"''=cmd|x"'
        ConvertTo-CsvField -Text '-ok' | Should -Be '"''-ok"'
        ConvertTo-CsvField -Text '' | Should -Be '""'
    }
    It 'pads every column but the last' {
        $lines = @(Format-AuditTable -Column @('A', 'Text') -Row @([pscustomobject]@{ A = 'long value'; Text = 'x' }, [pscustomobject]@{ A = 'b'; Text = 'yy' }))
        $lines[0] | Should -Be 'A           Text'
        $lines[3] | Should -Be 'b           yy'
    }
}

Describe 'integrity check and status heartbeat' {
    It 'checks the shared module as well as the scripts' {
        $folder = Join-Path $TestDrive 'integrity'
        $null = New-Item -ItemType Directory -Path $folder -Force
        Set-Content -LiteralPath (Join-Path $folder 'A.ps1') -Value 'a' -NoNewline
        Set-Content -LiteralPath (Join-Path $folder 'M.psm1') -Value 'm' -NoNewline
        $sums = foreach ($name in 'A.ps1', 'M.psm1') { '{0}  {1}' -f (Get-FileHash -LiteralPath (Join-Path $folder $name) -Algorithm SHA256).Hash, $name }
        Set-Content -LiteralPath (Join-Path $folder 'SHA256SUMS.txt') -Value $sums
        @(Test-ToolIntegrity -Directory $folder).Count | Should -Be 0
        Set-Content -LiteralPath (Join-Path $folder 'M.psm1') -Value 'changed' -NoNewline
        @(Test-ToolIntegrity -Directory $folder) | Should -Match 'M\.psm1 does not match'
    }
    It 'writes who is running and how far the run is' {
        $script:ToolName = 'T'; $script:ToolVersion = '1.0.0'; $script:RunId = 'PSCat_TEST'; $script:FileStamp = '20261224-000000'; $script:RunStartUtc = [datetime]::UtcNow
        $logRoot = Join-Path $TestDrive 'Logs'
        $null = New-Item -ItemType Directory -Path $logRoot -Force
        $zero = [pscustomobject]@{ Total = 0; Succeeded = 0; Changed = 0; Blocked = 0; Failed = 0; FirstBackup = 0 }
        Write-RunStatus -LogRoot $logRoot -State 'Running' -Summary $zero -ExitCode -1 -Planned @([pscustomobject]@{ Device = 'A'; Activity = 'B' }) -DevicesDone 3 -DevicesTotal 7
        $status = Get-Content -LiteralPath (Join-Path $logRoot 'status.json') -Raw | ConvertFrom-Json -DateKind String
        $status.State | Should -Be 'Running'
        $status.Pid | Should -Be $PID
        $status.Host | Should -Be ([Environment]::MachineName)
        $status.DevicesDone | Should -Be 3
        $status.DevicesTotal | Should -Be 7
        $status.UpdatedUtc | Should -Match '^\d{4}-\d{2}-\d{2}T'
        @($status.Planned).Count | Should -Be 1
    }
}
