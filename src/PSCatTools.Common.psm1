#Requires -Version 7.6
# PSCatTools.Common.psm1 - helpers shared by every PSCatTools script, so each rule exists in one place.
# READ-ONLY: nothing in this module creates, changes or deletes anything. It reads settings.json, environment variables, the
# platform files and, for the saved-config audit, the files the backups stored. It never contacts a switch and never returns a
# secret value. Nothing from a platform file is ever run: the files hold data only.
# Tested floor: PowerShell 7.6. Cmdlets used: Get-Content, Get-ChildItem, ConvertFrom-Json, Where-Object, ForEach-Object, Sort-Object, Select-Object, Export-ModuleMember.

Set-StrictMode -Version Latest

# A %NAME% pair that is still in a path after expansion: that environment variable is not set for this account.
$script:UnsetVariablePattern = '%[^%\\/:*?"<>|]+%'
# An unfilled <ALL_CAPS> placeholder from the sample files.
$script:PlaceholderPattern = '<[A-Z][A-Z0-9_]*>'
$script:DataPathNames = @('BackupRoot', 'OutputRoot', 'LogRoot')

function Expand-PSCatToolsPath {
    <#
    .SYNOPSIS
        Replaces %NAME% in a path with that environment variable (for example %LOCALAPPDATA%\PSCatTools\Backups).
    .DESCRIPTION
        One settings.json then serves every Windows account. A %NAME% that is not set for this account is left in place by .NET;
        Test-PSCatToolsUnsetVariable finds it. Only the percent-sign form is expanded (no ~, no $env:).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return [System.Environment]::ExpandEnvironmentVariables($Value)
}

function Test-PSCatToolsUnsetVariable {
    <#
    .SYNOPSIS
        True when an expanded path still holds a %NAME% pair, that is, a variable that is not set for this account.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    return ($Value -match $script:UnsetVariablePattern)
}

function Get-PSCatToolsTextProblem {
    <#
    .SYNOPSIS
        Says why the bytes of a text file cannot be decoded without loss; an empty string when they can.
    .DESCRIPTION
        A file that starts with a UTF-16 byte order mark is decoded as UTF-16, every other file as UTF-8 (with or without
        its mark). The decoding is strict: bytes that are not valid are a problem, they are not replaced by a substitute
        character. Used before a settings file is rewritten, so that a file saved in another encoding (ANSI) is never
        written back with damaged characters.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyCollection()][byte[]]$Bytes)
    if (($null -eq $Bytes) -or ($Bytes.Length -eq 0)) { return '' }
    try {
        if (($Bytes.Length -ge 2) -and ($Bytes[0] -eq 0xFF) -and ($Bytes[1] -eq 0xFE)) { $null = [System.Text.UnicodeEncoding]::new($false, $true, $true).GetString($Bytes) }
        elseif (($Bytes.Length -ge 2) -and ($Bytes[0] -eq 0xFE) -and ($Bytes[1] -eq 0xFF)) { $null = [System.Text.UnicodeEncoding]::new($true, $true, $true).GetString($Bytes) }
        else { $null = [System.Text.UTF8Encoding]::new($false, $true).GetString($Bytes) }
    } catch {
        return 'it holds bytes that are not valid in its encoding (UTF-8, or UTF-16 when the file starts with that mark); it was probably saved as ANSI. Save it as UTF-8'
    }
    return ''
}

function Test-PSCatToolsPlaceholder {
    <#
    .SYNOPSIS
        True when a value still holds an unfilled <ALL_CAPS> placeholder from the sample files.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()]$Value)
    return (($Value -is [string]) -and ($Value -cmatch $script:PlaceholderPattern))
}

function Resolve-PSCatToolsDataPath {
    <#
    .SYNOPSIS
        Turns one Paths value from settings.json into the folder to use, or says in plain words why it cannot be used.
    .OUTPUTS
        An object with Stored (as written), Resolved (after %NAME% expansion) and Problem ('' when the folder is usable).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()]$Value)
    $stored = ''
    if ($Value -is [string]) { $stored = [string]$Value }
    $resolved = ''
    $problem = ''
    if ($Value -isnot [string]) { $problem = 'missing' }
    elseif ([string]::IsNullOrWhiteSpace($stored)) { $problem = 'empty' }
    elseif (Test-PSCatToolsPlaceholder -Value $stored) { $problem = 'still a placeholder' }
    else {
        $resolved = Expand-PSCatToolsPath -Value $stored
        if (Test-PSCatToolsUnsetVariable -Value $resolved) { $problem = 'names an environment variable that is not set for this account' }
        elseif (-not [System.IO.Path]::IsPathFullyQualified($resolved)) { $problem = 'not a full path' }
    }
    if ($problem.Length -gt 0) { $resolved = '' }
    return [pscustomobject]@{ Stored = $stored; Resolved = $resolved; Problem = $problem }
}

function Get-PSCatToolsDataPath {
    <#
    .SYNOPSIS
        Reads settings.json and returns where backups, reports and logs go for the account that runs this.
    .DESCRIPTION
        Read-only. Ok is $false, with the reason in Problem, when the file cannot be read; each of BackupRoot, OutputRoot and
        LogRoot carries Stored, Resolved and its own Problem.
    .EXAMPLE
        (Get-PSCatToolsDataPath -SettingsPath .\settings.json).BackupRoot.Resolved
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][string]$SettingsPath)
    $result = [ordered]@{ Ok = $false; Problem = ''; SettingsPath = $SettingsPath }
    foreach ($name in $script:DataPathNames) { $result[$name] = Resolve-PSCatToolsDataPath -Value $null }
    if (-not [System.IO.File]::Exists($SettingsPath)) {
        $result['Problem'] = 'settings.json was not found.'
        return [pscustomobject]$result
    }
    try {
        $document = ConvertFrom-Json -InputObject ([string](Get-Content -LiteralPath $SettingsPath -Raw -Encoding utf8NoBOM -ErrorAction Stop)) -DateKind String -ErrorAction Stop
    }
    catch {
        $result['Problem'] = "settings.json could not be read: $($_.Exception.Message)"
        return [pscustomobject]$result
    }
    $paths = $null
    if (($null -ne $document) -and ($null -ne $document.PSObject.Properties['Paths'])) { $paths = $document.PSObject.Properties['Paths'].Value }
    foreach ($name in $script:DataPathNames) {
        $value = $null
        if (($null -ne $paths) -and ($null -ne $paths.PSObject.Properties[$name])) { $value = $paths.PSObject.Properties[$name].Value }
        $result[$name] = Resolve-PSCatToolsDataPath -Value $value
    }
    $result['Ok'] = $true
    return [pscustomobject]$result
}

#region Saved-config audit (offline; reads the files the backups stored; never contacts a switch)

# How a secret is stored in a config, by the type number Cisco prints in front of it. Level: High = readable or easily
# reversed, Medium = dated hash, Info = hashed or encrypted with a current method.
$script:SecretTypeTable = @{
    '0' = @('plain text', 'High')
    '7' = @('type 7 (reversible)', 'High')
    '4' = @('type 4 (weak hash)', 'High')
    '5' = @('type 5 (MD5 hash)', 'Medium')
    '3' = @('type 3 (reversible)', 'High')
    '6' = @('type 6 (AES, needs the master key)', 'Info')
    '8' = @('type 8 (PBKDF2 hash)', 'Info')
    '9' = @('type 9 (scrypt hash)', 'Info')
}

# Lines that mention a secret keyword but hold no secret.
$script:SecretExcludePattern = '^(?:no\s|service\s+password|password\s+encryption|security\s+passwords|aaa\s+password\s+restriction|enable\s+algorithm-type\s*$|key\s+chain\s|key\s+\d+\s*$|crypto\s+key\s|.*password-policy|.*\bpassword\s+(?:strength-check|prompt|recovery|secure-mode)(?=\s|$)|.*\bnopassword\b|ip\s+ssh\s|username\s+\S+\s+(?:role|keypair|sshkey)\b|description\s|remark\s|\d+\s+remark\s|(?:set|match)\s+(?:extcommunity|community)\b|ip\s+(?:extcommunity|community)-list\b|neighbor\s+\S+\s+send-community\b|(?:ip\s+)?bgp[- ]community\s+new-format)'

# Used when no specific rule matched: everything after one of these words is hidden.
$script:SecretRuleSet = $null     # built on first use (Get-PSCatToolsSecretRule)
$script:SecretRegexSet = $null
$script:SecretKeywordPattern = 'snmp-community-string|community-string|phash|authpwd|privpwd|bind-password|private-key|password|passwd|secret|community|community-map|key-string|pre-shared-key|psk|ppk|pmk|authentication-key|encryption-key|auth-key|priv-key|server-key|session-key|localizedkey|localizedv2key|message-digest-key|passphrase|credential|token|idtoken|user-pin|hmac-sha-256|md5|sha1|key'
# Known forms that mention one of those words but hold no value (an optional 'no' in front): shown as they are.
$script:SecretSafePattern = '^(?:no\s+)?(?:service\s+password-encryption|password\s+encryption\s+aes|security\s+passwords\s|aaa\s+password\s+restriction|key\s+chain\s|key\s+\d+\s*$|crypto\s+key\s|ip\s+ssh\s|(?:set|match)\s+(?:extcommunity|community)\b|ip\s+(?:extcommunity|community)-list\b|neighbor\s+\S+\s+send-community\b|(?:ip\s+)?bgp[- ]community\s+new-format|(?:hash|integrity|authentication\s+mode|.*\bmessage-digest)\s+(?:md5|sha1)\s*$|.*\bpassword\s+(?:strength-check|prompt|recovery|secure-mode)(?=\s|$)|username\s+\S+\s+nopassword\b)'

function ConvertTo-PSCatToolsConfigLine {
    <#
    .SYNOPSIS
        Splits a saved config into numbered lines and notes, for each indented line, the line it sits under (its section).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $lines = [System.Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrEmpty($Text)) { return $lines.ToArray() }
    $stack = [System.Collections.Generic.List[object]]::new()   # open sections: @(indent, text)
    $number = 0
    foreach ($raw in $Text.Replace("`r`n", "`n").Replace("`r", "`n").Split("`n")) {
        $number++
        $line = $raw.TrimEnd()
        $trimmed = $line.TrimStart()
        if ($trimmed.Length -eq 0) { continue }
        $indent = $line.Length - $trimmed.Length
        if ($trimmed.StartsWith('!')) {
            # A comment line: at the left margin it also closes every open section.
            if ($indent -eq 0) { $stack.Clear() }
            $lines.Add([pscustomobject]@{ Number = $number; Text = $trimmed; Indent = $indent; Parent = ''; Comment = $true })
            continue
        }
        while (($stack.Count -gt 0) -and ([int]$stack[$stack.Count - 1][0] -ge $indent)) { $stack.RemoveAt($stack.Count - 1) }
        $parent = ''
        if ($stack.Count -gt 0) { $parent = [string]$stack[$stack.Count - 1][1] }
        $lines.Add([pscustomobject]@{ Number = $number; Text = $trimmed; Indent = $indent; Parent = $parent; Comment = $false })
        $stack.Add(@($indent, $trimmed))
    }
    return $lines.ToArray()
}

function Get-PSCatToolsSecretStorage {
    <#
    .SYNOPSIS
        Says how a secret is stored (plain text, type 7, a hash ...) from its type number, or from its shape when there is none.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Type,
        [AllowNull()][AllowEmptyString()][string]$Value
    )
    # The value's own shape wins over the type number: NX-OS prints 'password 5' in front of a SHA-2 crypt hash.
    $text = [string]$Value
    if ($text -cmatch '^\$1\$') { return [pscustomobject]@{ Storage = 'type 5 (MD5 hash)'; Level = 'Medium' } }
    if ($text -cmatch '^\$8\$') { return [pscustomobject]@{ Storage = 'type 8 (PBKDF2 hash)'; Level = 'Info' } }
    if ($text -cmatch '^\$9\$') { return [pscustomobject]@{ Storage = 'type 9 (scrypt hash)'; Level = 'Info' } }
    if ($text -cmatch '^\$(?:5|6)\$') { return [pscustomobject]@{ Storage = 'SHA-2 crypt hash'; Level = 'Info' } }
    if ((-not [string]::IsNullOrEmpty($Type)) -and $script:SecretTypeTable.ContainsKey($Type)) {
        return [pscustomobject]@{ Storage = [string]$script:SecretTypeTable[$Type][0]; Level = [string]$script:SecretTypeTable[$Type][1] }
    }
    if ($text -match '^0x[0-9a-f]+$') { return [pscustomobject]@{ Storage = 'localized key (hashed)'; Level = 'Info' } }
    if (-not [string]::IsNullOrEmpty($Type)) { return [pscustomobject]@{ Storage = "type $Type (not known to this check)"; Level = 'Medium' } }
    return [pscustomobject]@{ Storage = 'plain text'; Level = 'High' }
}

function Hide-PSCatToolsMatchValue {
    # Replaces the named groups 'val' and 'val2' of a match with <hidden>, working from the end of the line.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][System.Text.RegularExpressions.Match]$Match
    )
    $result = $Text
    $groups = @(@('val2', 'val') | ForEach-Object { $Match.Groups[$_] } | Where-Object { $_.Success -and ($_.Length -gt 0) } | Sort-Object -Property Index -Descending)
    foreach ($group in $groups) { $result = $result.Substring(0, $group.Index) + '<hidden>' + $result.Substring($group.Index + $group.Length) }
    return $result
}

function Get-PSCatToolsSecretRule {
    # The rules that recognise a secret on one config line. Each: Kind, Pattern (named groups type, val, val2), and optionally
    # Section (a pattern the section line must match), Level (a floor for the level) and Storage (a fixed description, for
    # values whose storage cannot be read from the line). Where the secret runs to the end of the line (a key or password may
    # contain spaces), 'val' takes the rest of the line, so nothing after it can show.
    [CmdletBinding()]
    [OutputType([object[]])]
    param()
    if ($null -ne $script:SecretRuleSet) { return $script:SecretRuleSet }
    $type = '(?:(?<type>\d)\s+)?'
    $rules = @(
        @{ Kind = 'enable password'; Pattern = '^enable\s+password(?:\s+level\s+\d+)?\s+' + $type + '(?<val>.+)$'; Level = 'High' }
        @{ Kind = 'enable secret'; Pattern = '^enable\s+(?:algorithm-type\s+\S+\s+)?secret(?:\s+level\s+\d+)?\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'local user password'; Pattern = '^username\s+\S+\s+(?:.*?\s)?(?:password|secret)\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'line password'; Pattern = '^password\s+' + $type + '(?<val>.+)$'; Section = '^line\s' }
        @{ Kind = 'routing neighbor password'; Pattern = '^password\s+' + $type + '(?<val>.+)$'; Section = '^neighbor\s' }
        @{ Kind = 'SNMP community'; Pattern = '^snmp-server\s+community\s+(?<val>[07]\s+\S+|\S+)'; Level = 'Medium' }
        @{ Kind = 'SNMP community'; Pattern = '^snmp-server\s+mib\s+community-map\s+(?<val>\S+)'; Level = 'Medium' }
        @{ Kind = 'SNMP user keys'; Pattern = '^snmp-server\s+user\s+\S+\s+.*?\b(?:auth|priv)\s+(?<val>.+)$' }
        @{ Kind = 'SNMP trap community'; Pattern = '^snmp-server\s+host\s+\S+\s+(?!.*\bversion\s+3\b)(?!use-vrf\b|source-interface\b|filter-vrf\b)(?:(?:vrf\s+\S+|informs|traps|version\s+(?:1|2c))\s+)*(?<val>.+)$'; Level = 'Medium' }
        @{ Kind = 'TACACS+ key'; Pattern = '^tacacs-server\s+(?:host\s+\S+\s+(?:.*?\s)?)?key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'RADIUS key'; Pattern = '^radius-server\s+(?:host\s+\S+\s+(?:.*?\s)?)?key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'TACACS+ key'; Pattern = '^key\s+' + $type + '(?<val>.+)$'; Section = '^(?:tacacs\s+server|aaa\s+group\s+server\s+tacacs)' }
        @{ Kind = 'RADIUS key'; Pattern = '^key\s+' + $type + '(?<val>.+)$'; Section = '^(?:radius\s+server|aaa\s+group\s+server\s+radius)' }
        @{ Kind = 'RADIUS key'; Pattern = '^(?:client\s+\S+\s+)?server-key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'RADIUS key'; Pattern = '^pac\s+key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'AAA server key'; Pattern = '^server-private\s+\S+\s+(?:.*?\s)?key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'key chain key'; Pattern = '^key-string\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'OSPF key'; Pattern = '^ip\s+ospf\s+authentication-key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'OSPF key'; Pattern = '^ip\s+ospf\s+message-digest-key\s+\d+\s+md5\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'IPsec key'; Pattern = '\bipsec\s+spi\s+\d+\s+(?<val>.+)$'; Storage = 'not classified'; Level = 'Medium' }
        @{ Kind = 'EIGRP key'; Pattern = '^authentication\s+mode\s+hmac-sha-256\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'PIM key'; Pattern = '^ip\s+pim\s+hello-authentication\s+ah-md5\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'link encryption key'; Pattern = '^(?:cts\s+)?sap\s+pmk\s+(?<val>\S+)'; Storage = 'not classified'; Level = 'Medium' }
        @{ Kind = 'licensing token'; Pattern = '\bidtoken\s+(?<val>\S+)'; Storage = 'not classified'; Level = 'Medium' }
        @{ Kind = 'mail server password'; Pattern = '^mail-server\s+[^:\s@]+:(?<val>\S+)@'; Storage = 'plain text'; Level = 'High' }
        @{ Kind = 'IPsec key'; Pattern = '^set\s+session-key\s+(?:inbound|outbound)\s+\S+\s+\d+\s+(?<val>.+)$'; Storage = 'not classified'; Level = 'Medium' }
        @{ Kind = 'gateway redundancy key'; Pattern = '^(?:standby|vrrp|glbp)\s+(?:\d+\s+)?authentication\s+md5\s+key-string\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'gateway redundancy key'; Pattern = '^(?:standby|vrrp|glbp)\s+(?:\d+\s+)?authentication\s+(?:text\s+)?(?!md5\b|text\b)(?<val>\S+)\s*$'; Level = 'High' }
        @{ Kind = 'gateway redundancy key'; Pattern = '^authentication\s+text\s+(?<val>.+)$'; Level = 'High' }
        @{ Kind = 'gateway redundancy key'; Pattern = '^authentication\s+(?!.*\bkey-chain\b)(?:(?:md5|text)\s+)?(?:key-string\s+)?' + $type + '(?<val>.+)$'; Section = '^(?:hsrp|vrrp|vrrpv3|glbp)\b' }
        @{ Kind = 'routing neighbor password'; Pattern = '^neighbor\s+\S+\s+password\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'NTP key'; Pattern = '^ntp\s+authentication-key\s+\d+\s+\S+\s+(?<val>\S+(?:\s+(?<type>\d))?)\s*$' }
        @{ Kind = 'VPN pre-shared key'; Pattern = '^crypto\s+isakmp\s+key\s+' + $type + '(?<val>\S+)\s+(?:address|hostname)\b' }
        @{ Kind = 'VPN pre-shared key'; Pattern = '^pre-shared-key\s+(?:(?:local|remote)\s+)?' + $type + '(?<val>.+)$' }
        @{ Kind = 'failover key'; Pattern = '^failover\s+(?:ipsec\s+pre-shared-key|key)\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'wireless key'; Pattern = '^wireless\s+mobility\s+group\s+key\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'wireless key'; Pattern = '^wpa-psk\s+(?:ascii|hex)\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'wireless key'; Pattern = '^security\s+wpa\s+psk\s+set-key\s+(?:ascii|hex)\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'NHRP key'; Pattern = '^(?:ip\s+|ipv6\s+)?nhrp\s+authentication\s+(?<val>.+)$'; Level = 'High' }
        @{ Kind = 'PPP password'; Pattern = '^ppp\s+(?:chap|pap)\s+(?:sent-username\s+\S+\s+)?password\s+' + $type + '(?<val>.+)$' }
        @{ Kind = 'PKI token PIN'; Pattern = '^user-pin\s+(?<val>.+)$'; Storage = 'not classified'; Level = 'Medium' }
        @{ Kind = 'script variable'; Pattern = '^event\s+manager\s+environment\s+\S*(?:pw|pass|secret|key|token|cred)\S*\s+(?<val>.+)$'; Storage = 'plain text'; Level = 'High' }
        @{ Kind = 'password in a URL'; Pattern = '\w+://[^:/\s@]+:(?<val>[^/\s]*)@'; Storage = 'plain text'; Level = 'High' }
    )
    # Built once per session: a regex object per rule is much faster than re-reading the pattern text for every config line.
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    foreach ($rule in $rules) {
        $rule['Regex'] = [regex]::new([string]$rule['Pattern'], $options)
        $rule['SectionRegex'] = $null
        if ($rule.ContainsKey('Section')) { $rule['SectionRegex'] = [regex]::new([string]$rule['Section'], $options) }
    }
    $script:SecretRegexSet = @{
        # A line without any of these cannot match a rule: most config lines are dismissed by this one test.
        Candidate = [regex]::new('password|secret|community|key|authentication|ipsec\s+spi|snmp-server\s+(?:host|user)|passphrase|wpa-psk|user-pin|://|event\s+manager\s+environment|pmk|idtoken|mail-server', $options)
        Exclude   = [regex]::new($script:SecretExcludePattern, $options)
        Safe      = [regex]::new($script:SecretSafePattern, $options)
        Generic   = [regex]::new('^(?<pre>.*?\b(?:password|secret|key-string|pre-shared-key|authentication-key|passphrase)\s+)(?:(?<type>\d)\s+)?(?<val>\S+)', $options)
        Keyword   = [regex]::new('^(.*?\b(?:' + $script:SecretKeywordPattern + ')\b)\s+\S.*$', $options)
        # A password may itself contain '@': everything up to the last '@' before the host is hidden.
        Url       = [regex]::new('(\w+://[^:/\s@]+:)[^/\s]*(@)', $options)
        # User information without a password (a token used as the user name) is hidden whole.
        UrlUser   = [regex]::new('(\w+://)[^:/\s@]+(@)', $options)
        Script    = [regex]::new('^(event\s+manager\s+environment\s+\S+)\s+.+$', $options)
        Switch    = [regex]::new('(\s-pw\s+)\S+', $options)
        # Value shapes that are hidden wherever they stand, whatever word is in front of them:
        # an XML element whose name holds a secret word (a PAN-OS configuration shown as XML),
        Xml       = [regex]::new('<((?:[A-Za-z0-9_.]+-)*(?:' + $script:SecretKeywordPattern + ')(?:-[A-Za-z0-9_.]+)*)(\s[^>]*)?>[^<]+', $options)
        # a value PAN-OS stores encrypted (it starts with -AQ==),
        Cipher    = [regex]::new('-AQ==[A-Za-z0-9+/=]+', $options)
        # and a password hash in the $<id>$<salt>$<hash> form.
        Hash      = [regex]::new('\$(?:[0-9]{1,2}[a-z]?|y)\$[^\s;<"'']{4,}', $options)
    }
    $script:SecretRuleSet = $rules
    return $script:SecretRuleSet
}

function Get-PSCatToolsSecretMatch {
    # One config line (trimmed) and the line it sits under: returns $null, or Kind / Storage / Level / Note / Text for the
    # secret on it, with the value replaced by <hidden>. Used by the list of secrets and by the masking of shown lines.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()][string]$Text,
        [AllowEmptyString()][string]$Parent = ''
    )
    $rules = @(Get-PSCatToolsSecretRule)
    $set = $script:SecretRegexSet
    if ([string]::IsNullOrEmpty($Text) -or (-not $set['Candidate'].IsMatch($Text))) { return $null }
    if ($set['Exclude'].IsMatch($Text) -and (-not $set['Url'].IsMatch($Text))) { return $null }
    $order = [string[]]@('Info', 'Low', 'Medium', 'High')
    foreach ($rule in $rules) {
        if (($null -ne $rule['SectionRegex']) -and (-not $rule['SectionRegex'].IsMatch($Parent))) { continue }
        $match = $rule['Regex'].Match($Text)
        if (-not $match.Success) { continue }
        $kind = [string]$rule['Kind']
        $storage = Get-PSCatToolsSecretStorage -Type $match.Groups['type'].Value -Value $match.Groups['val'].Value
        $storageText = [string]$storage.Storage
        $level = [string]$storage.Level
        if ($rule.ContainsKey('Storage')) {
            $storageText = [string]$rule['Storage']
            $level = [string]$rule['Level']
        }
        elseif ($rule.ContainsKey('Level') -and ([array]::IndexOf($order, [string]$rule['Level']) -gt [array]::IndexOf($order, $level))) {
            # A fixed level never lowers what the storage says: it is a floor.
            $level = [string]$rule['Level']
        }
        $note = ''
        $masked = $set['Url'].Replace((Hide-PSCatToolsMatchValue -Text $Text -Match $match), '$1<hidden>$2')
        if ($kind -eq 'SNMP community') {
            # A community is stored and sent in clear text. Read-write is judged on the masked line, so a community that
            # is itself spelled 'RW' cannot be mistaken for the keyword.
            $storageText = 'plain text'
            $level = 'Medium'
            if ([regex]::IsMatch($masked, '<hidden>(?:\s+view\s+\S+)?\s+RW\b|<hidden>\s+group\s+network-admin\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) { $level = 'High'; $note = 'read-write' }
        }
        elseif ($kind -eq 'SNMP trap community') { $storageText = 'plain text'; $level = 'Medium' }
        elseif ($kind -eq 'SNMP user keys') {
            $storageText = 'not classified'
            $level = 'Medium'
            if ([regex]::IsMatch($Text, '\blocalized(?:v2)?key\b|\bauth\s+\S+\s+0x[0-9a-f]+\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) { $storageText = 'localized key (hashed)'; $level = 'Info' }
        }
        elseif ($kind -eq 'enable password') { $note = 'enable secret is the hashed form' }
        return [pscustomobject]@{ Kind = $kind; Storage = $storageText; Level = $level; Note = $note; Text = $masked }
    }
    # No specific rule: a line that still pairs a secret keyword with a value is listed with everything after the keyword hidden.
    $generic = $set['Generic'].Match($Text)
    if ($generic.Success -and (-not $set['Exclude'].IsMatch($Text))) {
        $storage = Get-PSCatToolsSecretStorage -Type $generic.Groups['type'].Value -Value $generic.Groups['val'].Value
        $shown = $generic.Groups['pre'].Value + $(if ($generic.Groups['type'].Success) { $generic.Groups['type'].Value + ' ' } else { '' }) + '<hidden>'
        return [pscustomobject]@{ Kind = 'other secret'; Storage = [string]$storage.Storage; Level = [string]$storage.Level; Note = ''; Text = $shown }
    }
    return $null
}

function Hide-PSCatToolsConfigSecret {
    <#
    .SYNOPSIS
        Returns one config line with any secret on it hidden, for showing search results, differing lines and section names.
    .DESCRIPTION
        Hides more than Get-PSCatToolsConfigSecret lists: when no specific rule matches, everything after a secret keyword
        (password, secret, key, community, token ...) is hidden, in comments, descriptions and 'no' lines too, and a password
        inside a URL is hidden wherever it stands. Only a short list of known forms that hold no value is left as it is. The
        aim is that a line is never shown with a secret these rules do not know how to classify; the price is that some
        harmless text after such a word is hidden as well.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [AllowNull()][AllowEmptyString()][string]$Section = '',
        # Patterns of a platform file (Secrets). They are applied after the built-in rules, so they can only hide more.
        [AllowNull()][AllowEmptyCollection()][string[]]$ExtraPattern = @()
    )
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $trimmed = $Text.Trim()
    $lead = $Text.Substring(0, $Text.Length - $Text.TrimStart().Length)
    $null = Get-PSCatToolsSecretRule
    $set = $script:SecretRegexSet
    $masked = $null
    if (-not $trimmed.StartsWith('!')) {
        $hit = Get-PSCatToolsSecretMatch -Text $trimmed -Parent ([string]$Section)
        if ($null -ne $hit) { $masked = [string]$hit.Text }
    }
    if ($null -eq $masked) {
        $masked = $trimmed
        if (-not $set['Safe'].IsMatch($trimmed)) {
            $masked = $set['Keyword'].Replace($trimmed, '$1 <hidden>')
            # A bare 'key <value>' line outside a key chain (a server key in a section these rules do not know).
            if (($masked -eq $trimmed) -and [regex]::IsMatch($trimmed, '^key\s+(?:\d\s+)?\S+', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) -and (-not [regex]::IsMatch($trimmed, '^key\s+\d+\s*$'))) { $masked = 'key <hidden>' }
        }
        $masked = $set['Script'].Replace($masked, '$1 <hidden>')
        $masked = $set['Switch'].Replace($masked, '$1<hidden>')
        $masked = $set['UrlUser'].Replace($set['Url'].Replace($masked, '$1<hidden>$2'), '$1<hidden>$2')
    }
    # Last, on every line: the value shapes that are secrets whatever stands in front of them.
    $masked = $set['Xml'].Replace($masked, '<$1$2><hidden>')
    $masked = $set['Cipher'].Replace($masked, '<hidden>')
    $masked = $set['Hash'].Replace($masked, '<hidden>')
    if (($null -ne $ExtraPattern) -and ($ExtraPattern.Count -gt 0)) { $masked = Hide-PSCatToolsExtraSecret -Text $masked -Pattern $ExtraPattern }
    return $lead + $masked
}

function Hide-PSCatToolsExtraSecret {
    <#
    .SYNOPSIS
        Hides on one line what the Secrets patterns of a platform file match. Used after the built-in rules, never in their place.
    .DESCRIPTION
        A pattern with a group named val (and val2) hides what those groups matched. A pattern without such a group names
        what stands in front of a secret: everything after the match, to the end of the line, is hidden (also after a
        match that has no length, such as a look-behind). Letter case is ignored. A pattern that cannot be used, or that takes longer than two seconds on the line, hides the whole line:
        when in doubt, nothing is shown.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [AllowNull()][AllowEmptyCollection()][string[]]$Pattern = @()
    )
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $result = $Text
    foreach ($one in @($Pattern)) {
        if ([string]::IsNullOrWhiteSpace($one)) { continue }
        try {
            $regex = [regex]::new([string]$one, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [timespan]::FromSeconds($script:PlatformPatternSeconds))
            $found = @($regex.Matches($result))
            # from the end of the line backwards, so that the places of the earlier matches stay right
            for ($i = $found.Count - 1; $i -ge 0; $i--) {
                $match = $found[$i]
                $named = @(@('val2', 'val') | ForEach-Object { $match.Groups[$_] } | Where-Object { $_.Success -and ($_.Length -gt 0) })
                if ($named.Count -gt 0) { $result = Hide-PSCatToolsMatchValue -Text $result -Match $match; continue }
                $end = $match.Index + $match.Length
                if ($end -lt $result.Length) { $result = $result.Substring(0, $end).TrimEnd() + ' <hidden>' }
            }
        }
        catch { return '<hidden: a Secrets pattern of the platform file could not be applied to this line>' }
    }
    return $result
}

function Get-PSCatToolsConfigSecret {
    <#
    .SYNOPSIS
        Lists every line of a saved config that holds a secret, with the value hidden.
    .DESCRIPTION
        For each secret: where it is (line number and section), what it is (enable password, SNMP community, TACACS+ key ...),
        how it is stored (plain text, type 7, a hash ...) and a level. The secret itself is never returned: Text shows the line
        with the value replaced by <hidden>, and the section name is masked the same way. Best effort: the rules cover common
        Cisco IOS / IOS-XE / NX-OS syntax, not every feature, so a line these rules do not know can still hold a secret.
        Comment lines, descriptions, remarks and 'no' lines are not listed (they are free text or switch something off).
    .PARAMETER Line
        The lines from ConvertTo-PSCatToolsConfigLine.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Line)
    $found = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $Line) {
        if ($entry.Comment) { continue }
        $hit = Get-PSCatToolsSecretMatch -Text ([string]$entry.Text) -Parent ([string]$entry.Parent)
        if ($null -eq $hit) { continue }
        $found.Add([pscustomobject]@{ Number = [int]$entry.Number; Section = (Hide-PSCatToolsConfigSecret -Text ([string]$entry.Parent)); Kind = [string]$hit.Kind; Storage = [string]$hit.Storage; Level = [string]$hit.Level; Note = [string]$hit.Note; Text = [string]$hit.Text })
    }
    return $found.ToArray()
}

function ConvertTo-PSCatToolsDeviceTime {
    # Parses the time a Cisco IOS config header prints, such as '14:11:11 UTC Tue Dec 22 2026'. Returns $null when it has
    # another shape. The time is in the switch's own time zone, whose name is returned unchanged.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $match = [regex]::Match($Text.Trim(), '^[*.]?(?<h>\d{1,2}):(?<m>\d{2}):(?<s>\d{2})(?:\.\d+)?\s+(?<zone>\S+)\s+[A-Za-z]{3}\s+(?<mon>[A-Za-z]{3})\s+(?<d>\d{1,2})\s+(?<y>\d{4})$')
    if (-not $match.Success) { return $null }
    $months = [string[]]@('jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec')
    $month = [array]::IndexOf($months, $match.Groups['mon'].Value.ToLowerInvariant()) + 1
    if ($month -lt 1) { return $null }
    try {
        $time = [datetime]::new([int]$match.Groups['y'].Value, $month, [int]$match.Groups['d'].Value, [int]$match.Groups['h'].Value, [int]$match.Groups['m'].Value, [int]$match.Groups['s'].Value, [System.DateTimeKind]::Unspecified)
    }
    catch { return $null }
    return [pscustomobject]@{ Time = $time; Zone = $match.Groups['zone'].Value }
}

function Get-PSCatToolsConfigHeader {
    <#
    .SYNOPSIS
        Reads who last changed and who last saved a config, from the comment lines Cisco IOS / IOS-XE print at its top.
    .DESCRIPTION
        '! Last configuration change at <time> by <user>' and '! NVRAM config last updated at <time> by <user>'. Other
        platforms (NX-OS) do not print a user there; the fields are then empty. The stored file is rewritten only when the
        config changes, so these lines are as old as the last change the backups recorded.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $header = [ordered]@{ ChangedAt = ''; ChangedBy = ''; SavedAt = ''; SavedBy = ''; ChangedAfterSave = $null }
    if ([string]::IsNullOrEmpty($Text)) { return [pscustomobject]$header }
    $count = 0
    foreach ($raw in $Text.Replace("`r", '').Split("`n")) {
        $count++
        if ($count -gt 40) { break }
        $changed = [regex]::Match($raw, '^!\s*Last configuration change at\s+(?<when>.+?)(?:\s+by\s+(?<who>\S+))?\s*$')
        if ($changed.Success) { $header['ChangedAt'] = $changed.Groups['when'].Value; $header['ChangedBy'] = $changed.Groups['who'].Value; continue }
        $saved = [regex]::Match($raw, '^!\s*NVRAM config last updated at\s+(?<when>.+?)(?:\s+by\s+(?<who>\S+))?\s*$')
        if ($saved.Success) { $header['SavedAt'] = $saved.Groups['when'].Value; $header['SavedBy'] = $saved.Groups['who'].Value }
    }
    $changedTime = ConvertTo-PSCatToolsDeviceTime -Text $header['ChangedAt']
    $savedTime = ConvertTo-PSCatToolsDeviceTime -Text $header['SavedAt']
    if (($null -ne $changedTime) -and ($null -ne $savedTime) -and ($changedTime.Zone -eq $savedTime.Zone)) { $header['ChangedAfterSave'] = ($changedTime.Time -gt $savedTime.Time) }
    return [pscustomobject]$header
}

function Compare-PSCatToolsSavedConfig {
    <#
    .SYNOPSIS
        Unsaved changes: compares a saved running-config with the saved startup-config of the same switch.
    .DESCRIPTION
        Lines that only differ because of how the two commands print (comments, the byte counter, the clock period) are left
        out. State is 'Saved' (no difference), 'Unsaved' (the running config has lines the startup config lacks, or the other
        way round) or 'NotKnown' (no startup-config was stored: turn on IncludeStartupConfig for the backup activity).
        OnlyRunning and OnlyStartup hold the differing lines with secrets hidden.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyString()][string]$RunningText,
        [AllowNull()][AllowEmptyString()][string]$StartupText,
        # Secrets patterns of the platform file of this device; they hide more in the differing lines.
        [AllowNull()][AllowEmptyCollection()][string[]]$ExtraPattern = @()
    )
    if ([string]::IsNullOrWhiteSpace($RunningText) -or [string]::IsNullOrWhiteSpace($StartupText)) {
        return [pscustomobject]@{ State = 'NotKnown'; OnlyRunning = @(); OnlyStartup = @() }
    }
    $noise = [regex]::new('^(?:Building configuration|Current configuration\s*:|Using \d+ out of \d+ bytes|ntp clock-period\b|end\s*$|version \S+ Bios:)')
    # Keys are compared letter for letter: a community or a description that differs only in upper and lower case is a difference.
    $counts = [hashtable]::new([System.StringComparer]::Ordinal)
    $sample = [hashtable]::new([System.StringComparer]::Ordinal)
    foreach ($side in @(@(1, $RunningText), @(-1, $StartupText))) {
        foreach ($entry in @(ConvertTo-PSCatToolsConfigLine -Text ([string]$side[1]))) {
            if ($entry.Comment -or $noise.IsMatch([string]$entry.Text)) { continue }
            # The section is part of the key: 'shutdown' under two interfaces is two different lines.
            $key = [string]$entry.Parent + "`n" + [string]$entry.Text
            $counts[$key] = [int]$counts[$key] + [int]$side[0]
            if (-not $sample.ContainsKey($key)) { $sample[$key] = $entry }
        }
    }
    $onlyRunning = [System.Collections.Generic.List[string]]::new()
    $onlyStartup = [System.Collections.Generic.List[string]]::new()
    foreach ($key in @($counts.Keys | Sort-Object { [int]$sample[$_].Number })) {
        if ([int]$counts[$key] -eq 0) { continue }
        $entry = $sample[$key]
        $shown = Hide-PSCatToolsConfigSecret -Text ([string]$entry.Text) -Section ([string]$entry.Parent) -ExtraPattern $ExtraPattern
        if (([string]$entry.Parent).Length -gt 0) { $shown = "$(Hide-PSCatToolsConfigSecret -Text ([string]$entry.Parent) -ExtraPattern $ExtraPattern) / $shown" }
        if ([int]$counts[$key] -gt 0) { $onlyRunning.Add($shown) } else { $onlyStartup.Add($shown) }
    }
    $state = 'Saved'
    if (($onlyRunning.Count + $onlyStartup.Count) -gt 0) { $state = 'Unsaved' }
    return [pscustomobject]@{ State = $state; OnlyRunning = $onlyRunning.ToArray(); OnlyStartup = $onlyStartup.ToArray() }
}

function Get-PSCatToolsConfigFinding {
    <#
    .SYNOPSIS
        Checks a saved config for common management-plane weaknesses (Telnet, plain HTTP, SNMP v1/v2c, open VTY lines ...).
    .DESCRIPTION
        Best effort and deliberately short: each finding names the rule, a level, the line numbers and what to look at. A config
        with no findings is not thereby secure, and a finding can be intended. Defaults differ between software versions, so a
        setting that is absent is reported as 'not stated' (level Info), not as a fault.
    .PARAMETER Line
        The lines from ConvertTo-PSCatToolsConfigLine.
    .PARAMETER Secret
        The result of Get-PSCatToolsConfigSecret for the same lines.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Line,
        [AllowEmptyCollection()][object[]]$Secret = @()
    )
    $found = [System.Collections.Generic.List[object]]::new()
    $realList = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $Line) { if (-not $entry.Comment) { $realList.Add($entry) } }
    $real = $realList.ToArray()
    if ($real.Count -eq 0) { return $found.ToArray() }
    $ignoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    $add = {
        param($Id, $Level, $Title, $Numbers, $Advice)
        $found.Add([pscustomobject]@{ Id = [string]$Id; Level = [string]$Level; Title = [string]$Title; Lines = (@($Numbers | Sort-Object -Unique) -join ', '); Advice = [string]$Advice })
    }
    $where = {
        # A plain loop with regex objects: a pipeline per rule is too slow for a fleet of configs.
        param($Pattern, $SectionPattern)
        $lineRegex = [regex]::new([string]$Pattern, $ignoreCase)
        $sectionRegex = $null
        if ($null -ne $SectionPattern) { $sectionRegex = [regex]::new([string]$SectionPattern, $ignoreCase) }
        $hits = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $real) {
            if ($lineRegex.IsMatch([string]$entry.Text) -and (($null -eq $sectionRegex) -or $sectionRegex.IsMatch([string]$entry.Parent))) { $hits.Add($entry) }
        }
        return $hits.ToArray()
    }
    $nxos = (@(& $where '^(?:feature\s+\S+|vdc\s+\S+\s+id\s+\d+)' $null).Count -gt 0)
    if (-not $nxos) {
        foreach ($entry in $Line) {
            if ($entry.Comment -and ([string]$entry.Text).StartsWith('!Command: show ', [System.StringComparison]::OrdinalIgnoreCase)) { $nxos = $true; break }
        }
    }

    # Secrets that anyone who sees the config can read.
    $readable = @($Secret | Where-Object { ($_.Level -eq 'High') -and ($_.Kind -notlike 'SNMP*') })
    if ($readable.Count -gt 0) { & $add 'SEC-READABLE' 'High' "$($readable.Count) secret(s) stored in plain text or in a reversible form" @($readable | ForEach-Object { $_.Number }) 'Replace them with hashed forms (secret / type 8 or 9) where the feature allows it, and treat every stored backup as sensitive.' }
    $enablePassword = @($Secret | Where-Object { $_.Kind -eq 'enable password' })
    if ($enablePassword.Count -gt 0) { & $add 'SEC-ENABLE-PW' 'High' "'enable password' is set" @($enablePassword | ForEach-Object { $_.Number }) "Use 'enable secret' (hashed) and remove 'enable password'." }
    $noPassword = @(& $where '^username\s+\S+\s+(?:.*\s)?nopassword\b' $null)
    if ($noPassword.Count -gt 0) { & $add 'SEC-NOPASSWORD' 'High' 'A local user has no password' @($noPassword | ForEach-Object { $_.Number }) 'Give the account a secret or remove it.' }

    # SNMP v1/v2c.
    $communities = @($Secret | Where-Object { $_.Kind -eq 'SNMP community' })
    $writable = @($communities | Where-Object { $_.Note -eq 'read-write' })
    if ($writable.Count -gt 0) { & $add 'SNMP-RW' 'High' 'A read-write SNMP community is configured' @($writable | ForEach-Object { $_.Number }) 'A read-write community can change the config. Remove it, or use SNMPv3 with authentication and privacy.' }
    if ($communities.Count -gt 0) {
        & $add 'SNMP-V2C' 'Medium' "$($communities.Count) SNMP community string(s) (SNMP v1/v2c sends them in clear text)" @($communities | ForEach-Object { $_.Number }) 'Prefer SNMPv3 (authPriv); keep any community read-only and bound to an access list.'
        # IOS / IOS-XE: the access list is the last word of the line. (NX-OS binds it on a line of its own.)
        $openCommunity = @($communities | Where-Object { (-not $nxos) -and ([string]$_.Text -match '<hidden>(?:\s+view\s+\S+)?(?:\s+(?:RO|RW))?\s*$') })
        if ($openCommunity.Count -gt 0) { & $add 'SNMP-NO-ACL' 'Medium' 'An SNMP community has no access list' @($openCommunity | ForEach-Object { $_.Number }) 'Add an access list so only the monitoring hosts can use it.' }
    }

    if ($nxos) {
        $telnet = @(& $where '^feature\s+telnet\b' $null)
        if ($telnet.Count -gt 0) { & $add 'MGMT-TELNET' 'High' 'Telnet is switched on (feature telnet)' @($telnet | ForEach-Object { $_.Number }) 'Telnet sends logins in clear text. Use SSH only.' }
        $strength = @(& $where '^no\s+password\s+strength-check\b' $null)
        if ($strength.Count -gt 0) { & $add 'SEC-PW-STRENGTH' 'Medium' 'The password strength check is switched off' @($strength | ForEach-Object { $_.Number }) "Remove 'no password strength-check'." }
        if (@(& $where '^logging\s+server\s+\S+' $null).Count -eq 0) { & $add 'LOG-NONE' 'Low' 'No remote syslog server was found in the config' @() 'Without one, the log is lost on reload and nobody is told about events.' }
        if (@(& $where '^ntp\s+(?:server|peer)\s+\S+' $null).Count -eq 0) { & $add 'NTP-NONE' 'Low' 'No NTP server was found in the config' @() 'Log times and certificate checks depend on the clock.' }
        return $found.ToArray()
    }

    # IOS / IOS-XE.
    $vtyLines = @(& $where '^line\s+vty\b' $null)
    foreach ($vty in $vtyLines) {
        # The lines of this very section: the ones after it, up to the next line that is not indented deeper.
        $children = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $real) {
            if ($entry.Number -le $vty.Number) { continue }
            if ($entry.Indent -le $vty.Indent) { break }
            $children.Add($entry)
        }
        $transport = @($children | Where-Object { [string]$_.Text -match '^transport\s+input\s+' })
        $telnetOn = @($transport | Where-Object { [string]$_.Text -match '\b(?:telnet|all)\b' })
        if ($telnetOn.Count -gt 0) { & $add 'MGMT-TELNET' 'High' "Telnet is allowed on '$([string]$vty.Text)'" @($telnetOn | ForEach-Object { $_.Number }) "Telnet sends logins in clear text. Use 'transport input ssh'." }
        elseif ($transport.Count -eq 0) { & $add 'MGMT-TRANSPORT' 'Info' "'$([string]$vty.Text)' does not state 'transport input'" @($vty.Number) 'Whether Telnet is then allowed depends on the software version. State transport input ssh.' }
        if (@($children | Where-Object { [string]$_.Text -match '^(?:ipv6\s+)?access-class\s+\S+\s+in\b' }).Count -eq 0) { & $add 'MGMT-VTY-ACL' 'Medium' "'$([string]$vty.Text)' has no access-class" @($vty.Number) 'Any address that reaches the switch can try to log in. Limit the lines to the management network.' }
        $never = @($children | Where-Object { [string]$_.Text -match '^exec-timeout\s+0(?:\s+0)?\s*$' })
        if ($never.Count -gt 0) { & $add 'MGMT-TIMEOUT' 'Medium' "Sessions on '$([string]$vty.Text)' never time out" @($never | ForEach-Object { $_.Number }) "Set an exec-timeout, so an abandoned session closes." }
    }
    $consoleNever = @(& $where '^exec-timeout\s+0(?:\s+0)?\s*$' '^line\s+con\b')
    if ($consoleNever.Count -gt 0) { & $add 'MGMT-TIMEOUT' 'Low' 'Console sessions never time out' @($consoleNever | ForEach-Object { $_.Number }) 'Set an exec-timeout on line con 0.' }
    $http = @(& $where '^ip\s+http\s+server\s*$' $null)
    if ($http.Count -gt 0) { & $add 'MGMT-HTTP' 'Medium' 'The plain HTTP server is on (ip http server)' @($http | ForEach-Object { $_.Number }) "Web management over HTTP is not encrypted. Use 'no ip http server'; keep 'ip http secure-server' only if the web interface is needed." }
    $sshOne = @(& $where '^ip\s+ssh\s+version\s+1\s*$' $null)
    if ($sshOne.Count -gt 0) { & $add 'MGMT-SSH1' 'High' 'SSH version 1 is configured' @($sshOne | ForEach-Object { $_.Number }) "Use 'ip ssh version 2'." }
    elseif (@(& $where '^ip\s+ssh\s+version\s+2\s*$' $null).Count -eq 0) { & $add 'MGMT-SSH-VERSION' 'Info' "'ip ssh version 2' is not stated" @() 'Whether SSH version 1 is then accepted depends on the software version. State ip ssh version 2.' }
    $plainCandidates = @($Secret | Where-Object { $_.Storage -eq 'plain text' -and ($_.Kind -notlike 'SNMP*') })
    if (($plainCandidates.Count -gt 0) -and (@(& $where '^service\s+password-encryption\s*$' $null).Count -eq 0)) { & $add 'SEC-NO-ENCRYPTION' 'Low' "'service password-encryption' is off while plain-text passwords are present" @($plainCandidates | ForEach-Object { $_.Number }) 'It only obscures (type 7), but it keeps passwords off a screen that someone is looking at. Hashed secrets remain the real fix.' }
    if (@(& $where '^aaa\s+new-model\s*$' $null).Count -eq 0) { & $add 'AAA-NONE' 'Info' "'aaa new-model' is not configured" @() 'Logins are then checked against line or local passwords only, with no central accounts or accounting.' }
    if (@(& $where '^logging\s+(?:host\s+)?(?:\d{1,3}(?:\.\d{1,3}){3}|[0-9A-Fa-f:]*:[0-9A-Fa-f:]+|host\s+\S+)' $null).Count -eq 0) { & $add 'LOG-NONE' 'Low' 'No remote syslog server was found in the config' @() 'Without one, the log is lost on reload and nobody is told about events.' }
    if (@(& $where '^(?:ntp|sntp)\s+(?:server|peer)\s+\S+' $null).Count -eq 0) { & $add 'NTP-NONE' 'Low' 'No NTP server was found in the config' @() 'Log times and certificate checks depend on the clock.' }
    return $found.ToArray()
}

function Get-PSCatToolsBackupFolder {
    <#
    .SYNOPSIS
        Lists the backup folders under BackupRoot: which switch owns each one, where its saved configs are and when it was last backed up.
    .DESCRIPTION
        Reads owner.json and last-backup.json in each folder. LastCheckUtc is when a backup last succeeded (changed or not);
        it is empty for a folder that has no last-backup.json (for example one that was copied in from elsewhere).
        Platform is the platform the device had at its last successful backup (last-backup.json records it from release
        1.1 on); it is empty for a folder whose last backup is older than that.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$BackupRoot)
    $folders = [System.Collections.Generic.List[object]]::new()
    if (-not [System.IO.Directory]::Exists($BackupRoot)) { return $folders.ToArray() }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $readJson = {
        param($Path)
        if (-not [System.IO.File]::Exists($Path)) { return $null }
        try { return (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path, $utf8)) -DateKind String -ErrorAction Stop) }
        catch { return $null }
    }
    $text = {
        param($Document, $Name)
        if (($null -eq $Document) -or ($null -eq $Document.PSObject.Properties[$Name])) { return '' }
        return [string]$Document.PSObject.Properties[$Name].Value
    }
    foreach ($directory in @([System.IO.Directory]::GetDirectories($BackupRoot) | Sort-Object)) {
        $name = [System.IO.Path]::GetFileName($directory)
        $running = [System.IO.Path]::Combine($directory, 'Current', 'running-config.txt')
        $startup = [System.IO.Path]::Combine($directory, 'Current', 'startup-config.txt')
        $owner = & $readJson ([System.IO.Path]::Combine($directory, 'owner.json'))
        $last = & $readJson ([System.IO.Path]::Combine($directory, 'last-backup.json'))
        $hasRunning = [System.IO.File]::Exists($running)
        if (($null -eq $owner) -and (-not $hasRunning)) { continue }
        $lastCheck = $null
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse((& $text $last 'CheckedUtc'), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { $lastCheck = $parsed }
        $stored = $null
        if ($hasRunning) { $stored = [System.IO.File]::GetLastWriteTimeUtc($running) }
        $device = & $text $owner 'Device'
        if ($device.Length -eq 0) { $device = $name }
        $folders.Add([pscustomobject]@{
                Folder       = $name
                Path         = $directory
                Device       = $device
                Address      = (& $text $owner 'Address')
                RenamedTo    = (& $text $owner 'RenamedTo')
                RunningPath  = $(if ($hasRunning) { $running } else { '' })
                StartupPath  = $(if ([System.IO.File]::Exists($startup)) { $startup } else { '' })
                LastCheckUtc = $lastCheck
                LastStatus   = (& $text $last 'Status')
                StoredUtc    = $stored
                Platform     = (& $text $last 'Platform')
            })
    }
    return $folders.ToArray()
}

function Test-PSCatToolsPanosConfig {
    <#
    .SYNOPSIS
        True when a saved configuration looks like PAN-OS output ('show config running'): a 'deviceconfig' or 'mgt-config' block.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Text)
    return [regex]::IsMatch($Text, '(?m)^\s*(?:(?:deviceconfig|mgt-config)\s*\{|<(?:deviceconfig|mgt-config)>)')
}

function Get-PSCatToolsPanosFileCheck {
    <#
    .SYNOPSIS
        Checks a saved PAN-OS configuration file for signs that the capture went wrong.
    .DESCRIPTION
        Looks for a cut-off file (it starts with 'config {' but does not end with a closing brace in column 0), braces that
        do not pair up, pager markers ('lines 1-39', '--More--', '(END)'), control characters, and a prompt or an echoed
        command left in the text. It reads the text only and returns no line of it. Problems is empty for a clean file.
        A brace count that does not pair up can also come from a multi-line text such as a login banner.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $lines = @()
    if (-not [string]::IsNullOrEmpty($Text)) { $lines = @($Text -split "`n" | ForEach-Object { ([string]$_).TrimEnd("`r") }) }
    $content = @($lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $last = ''
    if ($content.Count -gt 0) { $last = ([string]$content[$content.Count - 1]).TrimEnd() }
    $depth = 0
    $opened = 0
    $closed = 0
    $below = $false
    $pager = 0
    $control = 0
    $prompt = 0
    $echo = 0
    foreach ($line in $lines) {
        $trimmed = ([string]$line).TrimEnd()
        if ($trimmed.EndsWith('{', [System.StringComparison]::Ordinal)) { $depth++; $opened++ }
        elseif ($trimmed.Trim() -ceq '}') { $depth--; $closed++; if ($depth -lt 0) { $below = $true } }
        if ($trimmed -match '^\s*lines \d+-\d+\s*$|--\s*[Mm]ore\s*--|^\s*\(END\)\s*$') { $pager++ }
        if ([string]$line -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]') { $control++ }
        if ($trimmed -match '^[\w.\-\\@]+@[\w.\-]+(?:\([^\)]*\))?[>#]\s*$') { $prompt++ }
        if ($trimmed -match '^(?:\S+[>#]\s*)?(?:show config running|set cli pager off)\s*$') { $echo++ }
    }
    $known = (@($content | Select-Object -First 5 | ForEach-Object { ([string]$_).TrimEnd() }) -ccontains 'config {')
    $endsClosed = ($last -ceq '}')
    $balanced = (($depth -eq 0) -and (-not $below))
    $problems = [System.Collections.Generic.List[string]]::new()
    if (-not $known) { $problems.Add("it does not start with 'config {' (another output format?), so its completeness cannot be judged") }
    elseif (-not $endsClosed) { $problems.Add("it starts with 'config {' but does not end with the closing brace of that block: it looks cut off") }
    elseif (-not $balanced) { $problems.Add("its braces do not pair up ($opened opened, $closed closed); a multi-line text such as a banner can cause this") }
    if ($pager -gt 0) { $problems.Add("$pager line(s) look like pager markers") }
    if ($control -gt 0) { $problems.Add("$control line(s) hold control characters") }
    if ($prompt -gt 0) { $problems.Add("$prompt line(s) look like a CLI prompt") }
    if ($echo -gt 0) { $problems.Add("$echo line(s) look like an echoed command") }
    return [pscustomobject]@{
        Known             = $known
        EndsClosed        = $endsClosed
        Balanced          = $balanced
        Opened            = $opened
        Closed            = $closed
        Lines             = $content.Count
        PagerMarkers      = $pager
        ControlCharacters = $control
        PromptLines       = $prompt
        EchoedCommands    = $echo
        Problems          = $problems.ToArray()
    }
}

function Get-PSCatToolsFolderAudit {
    <#
    .SYNOPSIS
        Audits the saved configs of one backup folder: backup age, unsaved changes, who changed it, secrets and weak settings.
    .DESCRIPTION
        Offline: reads Current\running-config.txt and Current\startup-config.txt of the folder and nothing else. No secret
        value is returned. Overdue is true when the last successful backup is older than StaleDays (0 switches that off, and
        a folder with no recorded backup time is never called overdue).

        Which rules are applied (the result's Rules) goes by the platform of the folder: 'Cisco' (the secret and
        weak-setting rules, which know IOS, IOS-XE and NX-OS syntax), 'PanosFile' (is the saved PAN-OS file whole and clean)
        or 'None'. The platform is the one last-backup.json records, looked up in PlatformAudit. A folder that records no
        platform, or one that PlatformAudit does not hold, is judged from its text as before release 1.1: PAN-OS output
        gets 'PanosFile', everything else 'Cisco'.
    .PARAMETER Folder
        One object from Get-PSCatToolsBackupFolder.
    .PARAMETER PlatformAudit
        Platform name -> 'Cisco', 'PanosFile' or 'None', from Get-PSCatToolsPlatformAudit. Left out: every folder is judged
        from its text.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Folder,
        [ValidateRange(0, 36500)][int]$StaleDays = 2,
        [datetime]$NowUtc = [datetime]::UtcNow,
        [AllowNull()][System.Collections.IDictionary]$PlatformAudit = $null,
        # Platform name -> the Secrets patterns of its file (Get-PSCatToolsPlatformSecret): more is hidden in the lines shown.
        [AllowNull()][System.Collections.IDictionary]$PlatformSecret = $null
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $runningText = ''
    $startupText = ''
    if (([string]$Folder.RunningPath).Length -gt 0) { $runningText = [System.IO.File]::ReadAllText([string]$Folder.RunningPath, $utf8) }
    if (([string]$Folder.StartupPath).Length -gt 0) { $startupText = [System.IO.File]::ReadAllText([string]$Folder.StartupPath, $utf8) }
    $lines = @(ConvertTo-PSCatToolsConfigLine -Text $runningText)
    # Which rules: by the platform the backup recorded; for a folder without one, by what the text looks like.
    $platform = ''
    if ($null -ne $Folder.PSObject.Properties['Platform']) { $platform = [string]$Folder.Platform }
    $rules = ''
    $rulesFrom = 'Text'
    if (($platform.Length -gt 0) -and ($null -ne $PlatformAudit)) {
        foreach ($key in @($PlatformAudit.Keys)) {
            if (([string]$key -ceq $platform) -and ($script:PlatformAuditTypes -ccontains [string]$PlatformAudit[$key])) { $rules = [string]$PlatformAudit[$key]; $rulesFrom = 'Platform' }
        }
    }
    if ($rules.Length -eq 0) { $rules = if (Test-PSCatToolsPanosConfig -Text $runningText) { 'PanosFile' } else { 'Cisco' } }
    $isPanos = ($rules -ceq 'PanosFile')
    $secrets = @()
    $findings = @()
    if ($rules -ceq 'Cisco') {
        $secrets = @(Get-PSCatToolsConfigSecret -Line $lines)
        $findings = @(Get-PSCatToolsConfigFinding -Line $lines -Secret $secrets)
    }
    if ($rules -ceq 'None') {
        # The platform file says that none of the checks fits this kind of configuration.
        $findings = @([pscustomobject]@{ Id = 'NOCHECK'; Level = 'Low'; Title = ("Configuration of platform {0}: the secret and weak-setting checks were not applied" -f $platform); Lines = ''; Advice = 'These checks know Cisco IOS, IOS-XE and NX-OS syntax only. The file was saved; review it with the tools of the device.' })
    }
    if ($isPanos) {
        # The secret and weak-setting rules know Cisco syntax. On a PAN-OS configuration they would only produce noise.
        $secrets = @()
        $findings = @([pscustomobject]@{ Id = 'PANOS'; Level = 'Low'; Title = 'PAN-OS configuration: the secret and weak-setting checks were not applied'; Lines = ''; Advice = 'These checks know Cisco IOS, IOS-XE and NX-OS syntax only. The file was saved; review it with the tools of the firewall.' })
        # A clean file is said in the one notice a firewall gets anyway; only a file that does not look clean adds a finding.
        $fileCheck = Get-PSCatToolsPanosFileCheck -Text $runningText
        if (@($fileCheck.Problems).Count -eq 0) {
            $findings[0].Title = ('PAN-OS configuration: the file looks complete and clean ({0} lines, {1} blocks opened and closed, no pager marker, control character, prompt or echoed command). The Cisco secret and weak-setting checks were not applied' -f $fileCheck.Lines, $fileCheck.Opened)
        } else {
            $findings += [pscustomobject]@{ Id = 'PANOS-FILE'; Level = 'Medium'; Title = ('PAN-OS file check: ' + (@($fileCheck.Problems) -join '; ')); Lines = ''; Advice = 'Take a new backup and compare. If it repeats, open the file and look at the places named.' }
        }
    }
    $header = Get-PSCatToolsConfigHeader -Text $runningText
    $extraSecret = [string[]]@()
    if (($platform.Length -gt 0) -and ($null -ne $PlatformSecret)) {
        foreach ($key in @($PlatformSecret.Keys)) { if ([string]$key -ceq $platform) { $extraSecret = [string[]]@($PlatformSecret[$key]) } }
    }
    $unsaved = Compare-PSCatToolsSavedConfig -RunningText $runningText -StartupText $startupText -ExtraPattern $extraSecret
    $ageDays = $null
    $overdue = $false
    if ($null -ne $Folder.LastCheckUtc) {
        $ageDays = [Math]::Round(($NowUtc - [datetime]$Folder.LastCheckUtc).TotalDays, 1)
        if ($ageDays -lt 0) { $ageDays = 0 }
        # A folder kept under a switch's old name is no longer backed up, so it is never overdue.
        $overdue = ($StaleDays -gt 0) -and ($ageDays -gt $StaleDays) -and (([string]$Folder.RenamedTo).Length -eq 0)
    }
    return [pscustomobject]@{
        Device       = [string]$Folder.Device
        Folder       = [string]$Folder.Folder
        RenamedTo    = [string]$Folder.RenamedTo
        HasConfig    = ($runningText.Length -gt 0)
        LastCheckUtc = $Folder.LastCheckUtc
        StoredUtc    = $Folder.StoredUtc
        AgeDays      = $ageDays
        Overdue      = $overdue
        Header       = $header
        Unsaved      = $unsaved
        Secrets      = $secrets
        Findings     = $findings
        PanOs        = $isPanos
        Platform     = $platform
        Rules        = $rules
        RulesFrom    = $rulesFrom
    }
}

function Get-PSCatToolsFleetAudit {
    <#
    .SYNOPSIS
        Audits the saved configs of every switch: one result per named device, or per backup folder when no device is named.
    .DESCRIPTION
        With DeviceName (the inventory names), a device with no backup folder is returned with HasConfig false, and folders
        of other devices are left out. A folder marked as renamed is used only when the device has no other folder.
        PlatformAudit (from Get-PSCatToolsPlatformAudit) chooses the rules by the platform each backup recorded; see
        Get-PSCatToolsFolderAudit.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [AllowEmptyCollection()][string[]]$DeviceName = @(),
        [ValidateRange(0, 36500)][int]$StaleDays = 2,
        [datetime]$NowUtc = [datetime]::UtcNow,
        [AllowNull()][System.Collections.IDictionary]$PlatformAudit = $null,
        [AllowNull()][System.Collections.IDictionary]$PlatformSecret = $null
    )
    $folders = @(Get-PSCatToolsBackupFolder -BackupRoot $BackupRoot)
    $results = [System.Collections.Generic.List[object]]::new()
    if ($DeviceName.Count -eq 0) {
        foreach ($folder in $folders) { $results.Add((Get-PSCatToolsFolderAudit -Folder $folder -StaleDays $StaleDays -NowUtc $NowUtc -PlatformAudit $PlatformAudit -PlatformSecret $PlatformSecret)) }
        return $results.ToArray()
    }
    foreach ($name in $DeviceName) {
        $own = @($folders | Where-Object { [string]$_.Device -ieq $name })
        $current = @($own | Where-Object { ([string]$_.RenamedTo).Length -eq 0 })
        if ($current.Count -gt 0) { $own = $current }
        # The folder that was backed up most recently is the switch's current one.
        $chosen = @($own | Sort-Object -Property @{ Expression = { if ($null -ne $_.LastCheckUtc) { [datetime]$_.LastCheckUtc } elseif ($null -ne $_.StoredUtc) { [datetime]$_.StoredUtc } else { [datetime]::MinValue } }; Descending = $true } | Select-Object -First 1)
        if ($chosen.Count -eq 0) {
            $results.Add([pscustomobject]@{ Platform = ''; Rules = ''; RulesFrom = ''; Device = $name; Folder = ''; RenamedTo = ''; HasConfig = $false; LastCheckUtc = $null; StoredUtc = $null; AgeDays = $null; Overdue = $false; Header = (Get-PSCatToolsConfigHeader -Text ''); Unsaved = [pscustomobject]@{ State = 'NotKnown'; OnlyRunning = @(); OnlyStartup = @() }; Secrets = @(); Findings = @() })
            continue
        }
        $audit = Get-PSCatToolsFolderAudit -Folder $chosen[0] -StaleDays $StaleDays -NowUtc $NowUtc -PlatformAudit $PlatformAudit -PlatformSecret $PlatformSecret
        $audit.Device = $name
        $results.Add($audit)
    }
    return $results.ToArray()
}

function Find-PSCatToolsConfigText {
    <#
    .SYNOPSIS
        Searches the saved configs of every switch for a text and returns the matching lines with secrets hidden.
    .DESCRIPTION
        Offline. The text is matched without regard to case; with -Regex it is a regular expression. Each hit names the switch,
        the file (running or startup), the line number and the section the line sits under. Secret values are hidden in the
        returned lines, but the search itself runs on the real text, so searching for a password would confirm where it is used.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Pattern,
        [switch]$Regex,
        [switch]$IncludeStartup,
        [AllowEmptyCollection()][string[]]$DeviceName = @(),
        # Platform name -> the Secrets patterns of its file (Get-PSCatToolsPlatformSecret): more is hidden in the lines shown.
        [AllowNull()][System.Collections.IDictionary]$PlatformSecret = $null
    )
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    $expression = if ($Regex) { $Pattern } else { [regex]::Escape($Pattern) }
    $matcher = [regex]::new($expression, $options, [timespan]::FromSeconds(2))
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($folder in @(Get-PSCatToolsBackupFolder -BackupRoot $BackupRoot)) {
        if (($DeviceName.Count -gt 0) -and (@($DeviceName | Where-Object { ([string]$folder.Device -like $_) -or ([string]$folder.Folder -like $_) }).Count -eq 0)) { continue }
        $extraSecret = [string[]]@()
        if ((([string]$folder.Platform).Length -gt 0) -and ($null -ne $PlatformSecret)) {
            foreach ($key in @($PlatformSecret.Keys)) { if ([string]$key -ceq [string]$folder.Platform) { $extraSecret = [string[]]@($PlatformSecret[$key]) } }
        }
        $files = [System.Collections.Generic.List[object]]::new()
        if (([string]$folder.RunningPath).Length -gt 0) { $files.Add(@('running', [string]$folder.RunningPath)) }
        if ($IncludeStartup -and (([string]$folder.StartupPath).Length -gt 0)) { $files.Add(@('startup', [string]$folder.StartupPath)) }
        foreach ($file in $files) {
            foreach ($entry in @(ConvertTo-PSCatToolsConfigLine -Text ([System.IO.File]::ReadAllText([string]$file[1], $utf8)))) {
                if (-not $matcher.IsMatch([string]$entry.Text)) { continue }
                $hits.Add([pscustomobject]@{ Device = [string]$folder.Device; Folder = [string]$folder.Folder; File = [string]$file[0]; Number = [int]$entry.Number; Section = (Hide-PSCatToolsConfigSecret -Text ([string]$entry.Parent) -ExtraPattern $extraSecret); Text = (Hide-PSCatToolsConfigSecret -Text ([string]$entry.Text) -Section ([string]$entry.Parent) -ExtraPattern $extraSecret) })
            }
        }
    }
    return $hits.ToArray()
}

#endregion Saved-config audit

#region Platform plug-ins (one JSON file per device type; data only, nothing in a file is ever run)

# A platform file describes how one device type behaves at its command line: prompts, the command that switches paging off,
# the commands for a backup and for the report items, what a complete configuration looks like, and how the device says
# that it rejected a command. The files that come with the tool are in <tool folder>\platforms; your own are in
# <settings folder>\platforms.local. Everything here only reads. Whether a command may be sent is never decided here: the
# read-only guard in Invoke-PSCatToolsReadOnly.ps1 checks every line, whatever a file lists.

$script:PlatformSchemaVersion = 1
$script:PlatformMaxFileBytes = 262144
$script:PlatformPatternSeconds = 2
$script:PlatformNamePattern = '^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?\z'      # the tool's rule for names that become file names; use with -cmatch
$script:PlatformReservedNamePattern = '^(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)'    # Windows reserved device names
$script:PlatformSecretNamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z'
$script:PlatformReportItems = @('Version', 'Inventory', 'Arp', 'Mac', 'Interfaces', 'Neighbors')
$script:PlatformCompleteTypes = @('LastLine', 'BraceBlock', 'SizeOnly')
$script:PlatformSummaryTypes = @('None', 'Cisco')
$script:PlatformAuditTypes = @('None', 'Cisco', 'PanosFile')
# The commands that switch paging off. The list is part of the tool: a platform file names one of them and cannot add one
# (the read-only guard in Invoke-PSCatToolsReadOnly.ps1 holds the same list and checks again).
$script:PlatformPagingCommands = @('terminal length 0', 'set cli pager off')
# Text of a platform file that is shown to a person (names, hints, notes, sample prompts) must not hold a character that
# hides or reorders what a terminal shows: control and format characters (C0 and C1 controls, soft hyphen, zero-width and
# direction-changing characters, byte order mark, tag characters), line and paragraph separators, surrogates, private-use
# and unassigned characters, and the characters that are drawn as nothing (Hangul fillers, the blank Braille pattern, the
# combining grapheme joiner, variation selectors, two Khmer vowels). Because surrogates are refused, so is every character
# outside the Basic Multilingual Plane; ordinary letters of other languages inside it are taken.
$script:PlatformUnsafeTextPattern = '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Cs}\p{Co}\p{Cn}\u115F\u1160\u3164\uFFA0\u2800\u034F\u17B4\u17B5\u180B-\u180D\u180F\uFE00-\uFE0F]'
# The configuration-mode alarm that applies to every device, whatever a platform file or the settings say.
$script:BuiltInConfigPromptPattern = '\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#'
# Lines that make a careless pattern (a repeated group inside another repetition) take very long: tried on every pattern of a file.
$script:PlatformProbeLines = @((('a' * 28) + '!'), (('a ' * 24) + '!'), (('1' * 28) + 'x'), (('ab-' * 12) + '!'))

function Get-PSCatToolsConfigPromptPattern {
    <#
    .SYNOPSIS
        The built-in pattern for a configuration-mode prompt. It applies to every device; a platform file or the settings can add to it, never take it away.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return $script:BuiltInConfigPromptPattern
}

function Get-PSCatToolsReportItem {
    <#
    .SYNOPSIS
        The names of the report items a job or a platform file can use.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return [string[]]@($script:PlatformReportItems)
}

function Get-PSCatToolsPlatformFolder {
    <#
    .SYNOPSIS
        Where platform files are read from: the folder that comes with the tool, and the folder for your own files.
    .DESCRIPTION
        Shipped is <ToolRoot>\platforms: those files are replaced with every update of the tool. Local is
        <ConfigPath>\platforms.local, beside settings.json: an update leaves it alone. Neither folder is created here.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = ''
    )
    $local = ''
    if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) { $local = [System.IO.Path]::Combine($ConfigPath, 'platforms.local') }
    return [pscustomobject]@{ Shipped = [System.IO.Path]::Combine($ToolRoot, 'platforms'); Local = $local }
}

function Split-PSCatToolsPromptPattern {
    <#
    .SYNOPSIS
        Cuts a prompt pattern into what stands in front of its (?<host>...) group, the group itself, and what follows it.
    .DESCRIPTION
        The tool learns the host name of a device from its first prompt and then waits for exactly that name. For that it
        puts the name, as fixed text, in the place of the group. Problem says why a pattern cannot be used; it is empty
        when the cut worked. Nothing is matched here.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$Pattern)
    $text = [string]$Pattern
    $result = [ordered]@{ Prefix = ''; Group = ''; Suffix = ''; Problem = '' }
    $open = '(?<host>'
    $start = $text.IndexOf($open, [System.StringComparison]::Ordinal)
    if ($start -lt 0) { $result['Problem'] = "it has no (?<host>...) group; the tool needs one to learn the host name from the prompt"; return [pscustomobject]$result }
    if ($text.IndexOf($open, $start + 1, [System.StringComparison]::Ordinal) -ge 0) { $result['Problem'] = 'it has more than one (?<host>...) group'; return [pscustomobject]$result }
    $depth = 1
    $index = $start + $open.Length
    $end = -1
    while ($index -lt $text.Length) {
        $character = $text[$index]
        if ($character -ceq '\') { $index += 2; continue }
        if ($character -ceq '[') {
            # a character class: parentheses in it are ordinary characters; a ']' right after '[' or '[^' is one too
            $index++
            if (($index -lt $text.Length) -and ($text[$index] -ceq '^')) { $index++ }
            if (($index -lt $text.Length) -and ($text[$index] -ceq ']')) { $index++ }
            while (($index -lt $text.Length) -and ($text[$index] -cne ']')) { if ($text[$index] -ceq '\') { $index++ }; $index++ }
            $index++
            continue
        }
        if ($character -ceq '(') { $depth++ }
        elseif ($character -ceq ')') { $depth--; if ($depth -eq 0) { $end = $index; break } }
        $index++
    }
    if ($end -lt 0) { $result['Problem'] = 'its (?<host>...) group is not closed'; return [pscustomobject]$result }
    $result['Prefix'] = $text.Substring(0, $start)
    $result['Group'] = $text.Substring($start, $end - $start + 1)
    $result['Suffix'] = $text.Substring($end + 1)
    return [pscustomobject]$result
}

function Get-PSCatToolsPromptRegexText {
    <#
    .SYNOPSIS
        The pattern text the tool waits for at the end of an answer: any prompt of the platform, or the prompt of one host.
    .DESCRIPTION
        Without Hostname: the prompt pattern as the platform file gives it. With Hostname: the same pattern with that name,
        as fixed text, in the place of the (?<host>...) group. Both are tied to the start of a line and to the end of the text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prefix,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Group,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Suffix,
        [AllowEmptyString()][string]$Hostname = ''
    )
    $middle = $Group
    if ($Hostname.Length -gt 0) { $middle = '(?:' + [regex]::Escape($Hostname) + ')' }
    return ('(?m)^(?:' + $Prefix + $middle + $Suffix + ')\s*\z')
}

function Test-PSCatToolsPlatformPattern {
    # One pattern of a platform file: it must compile, must not be empty, and must not take longer than the time limit on
    # the probe lines. Adds what is wrong to Problems and returns $true when the pattern can be used.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]$Pattern,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Problems
    )
    if ($Pattern -isnot [string]) { $Problems.Add("$Where must be text (a regular expression)."); return $false }
    if ([string]::IsNullOrWhiteSpace($Pattern)) { $Problems.Add("$Where is empty (it would match every line)."); return $false }
    if ($Pattern.Length -gt 1000) { $Problems.Add("$Where is longer than 1000 characters."); return $false }
    $limit = [timespan]::FromSeconds($script:PlatformPatternSeconds)
    try { $regex = [regex]::new($Pattern, [System.Text.RegularExpressions.RegexOptions]::None, $limit) }
    catch { $Problems.Add("$Where is not a valid regular expression: $($_.Exception.Message)"); return $false }
    foreach ($probe in $script:PlatformProbeLines) {
        try { [void]$regex.IsMatch($probe) }
        catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
            $Problems.Add("$Where took longer than $($script:PlatformPatternSeconds) seconds on a short test line. Make it simpler: avoid a repeated group inside another repetition, such as (a+)+.")
            return $false
        }
    }
    return $true
}

function Test-PSCatToolsPlatformCommandText {
    # The form of one command in a platform file: one line of plain printable text. Whether it may be sent is the guard's
    # decision, not this function's.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]$Command,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Problems
    )
    if ($Command -isnot [string]) { $Problems.Add("$Where must be text (one command)."); return $false }
    if ($Command.Length -eq 0) { $Problems.Add("$Where is empty."); return $false }
    if ($Command.Length -gt 512) { $Problems.Add("$Where is longer than 512 characters."); return $false }
    if ($Command -cmatch '[^\x20-\x7E]') { $Problems.Add("$Where holds a line break, a control character or a character outside plain ASCII."); return $false }
    if ($Command -cne $Command.Trim()) { $Problems.Add("$Where starts or ends with a space."); return $false }
    return $true
}

function Test-PSCatToolsPlatformKey {
    # Unknown keys are an error, as in the settings files: a misspelled key would otherwise be ignored without a word.
    # Keys that start with '_' or '$' are comments.
    [CmdletBinding()]
    param(
        [AllowNull()]$Table,
        [Parameter(Mandatory = $true)][string[]]$Allowed,
        [Parameter(Mandatory = $true)][string]$Where,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Problems
    )
    if ($Table -isnot [System.Collections.IDictionary]) { return }
    $seen = @{}
    foreach ($key in @($Table.Keys)) {
        $keyText = [string]$key
        if ($keyText.StartsWith('_') -or $keyText.StartsWith('$')) { continue }
        $lower = $keyText.ToLowerInvariant()
        if ($seen.ContainsKey($lower)) { $Problems.Add("$Where has keys that differ only by case: '$($seen[$lower])' and '$keyText'."); continue }
        $seen[$lower] = $keyText
        if (@($Allowed | Where-Object { $_ -ceq $keyText }).Count -eq 0) {
            $Problems.Add("$Where has an unknown key '$keyText' (allowed: $($Allowed -join ', '); the spelling is case-sensitive). A misspelled key would be ignored silently.")
        }
    }
}

function Get-PSCatToolsPlatformValue {
    # Case-sensitive read of one key of a parsed JSON object; $null when it is not there.
    [CmdletBinding()]
    param([AllowNull()]$Table, [Parameter(Mandatory = $true)][string]$Name)
    if ($Table -isnot [System.Collections.IDictionary]) { return $null }
    # the comma keeps a list a list: without it a list of one element would come back as that element, and an empty one as nothing
    foreach ($key in @($Table.Keys)) { if ([string]$key -ceq $Name) { return , $Table[$key] } }
    return $null
}

function ConvertTo-PSCatToolsPlatformList {
    # A JSON array as a .NET array (also when it holds one element or none); $null for anything that is not an array.
    [CmdletBinding()]
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    if (($Value -is [string]) -or ($Value -is [System.Collections.IDictionary]) -or ($Value -isnot [System.Collections.IEnumerable])) { return $null }
    return , [object[]]@($Value)
}

function Read-PSCatToolsPlatformFile {
    <#
    .SYNOPSIS
        Reads one platform file and checks its form. Never runs anything from the file and contacts no device.
    .DESCRIPTION
        Returns one record: Name (from the file name), FileName, Path, Source, Sha256 of the bytes, Valid, Problems (why the
        file cannot be used), Notes (what you should know about a file that can be used) and Definition (the checked
        values, with every optional value filled in; $null when the file is not valid).
        The checks: size, JSON, no unknown or doubled key, the fixed set of values for each key, every pattern compiles and
        is quick on short test lines, every command is one line of plain text, and the sample prompts behave as the file
        says: a sample prompt is found by the prompt pattern, gives a host name, and does not set off the
        configuration-mode alarm; a sample configuration prompt does set it off. A file from the Local folder may not
        switch on what only the tool's own platforms may use (Session.SupportsEnable).
    .PARAMETER Source
        Shipped (the file came with the tool) or Local (your own file).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][ValidateSet('Shipped', 'Local')][string]$Source
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    # A file name can hold characters that hide or reorder what a terminal shows. The name and the file name of the record
    # are what every script shows and compares, so they never hold such a character (a file with one has no plain name and
    # is not valid anyway). Path stays what the file system says; it is cleaned where it is shown.
    $fileName = ConvertTo-PSCatToolsShownText -Text ([System.IO.Path]::GetFileName($Path))
    $name = ConvertTo-PSCatToolsShownText -Text ([System.IO.Path]::GetFileNameWithoutExtension($Path))
    $record = [ordered]@{ Name = $name; FileName = $fileName; Path = $Path; Source = $Source; Sha256 = ''; Valid = $false; Problems = @(); Notes = @(); Definition = $null; State = 'Invalid'; Usable = $false }
    $finish = {
        # a problem text can quote a key or a value of the file: nothing of it reaches a screen with a control character
        $record['Problems'] = [string[]]@($problems.ToArray() | ForEach-Object { ConvertTo-PSCatToolsShownText -Text $_ })
        $record['Notes'] = [string[]]@($notes.ToArray() | ForEach-Object { ConvertTo-PSCatToolsShownText -Text $_ })
        $record['Valid'] = ($problems.Count -eq 0) -and ($null -ne $record['Definition'])
        if (-not $record['Valid']) { $record['Definition'] = $null }
        return [pscustomobject]$record
    }

    if ((-not ($name -cmatch $script:PlatformNamePattern)) -or ($name -match $script:PlatformReservedNamePattern)) {
        $problems.Add("the file name '$fileName' is not '<platform name>.json' with a plain name (ASCII letters, digits, '.', '_', '-'; at most 64 characters; it starts with a letter or digit and does not end with a dot).")
    }
    $bytes = $null
    try {
        $info = [System.IO.FileInfo]::new($Path)
        if (-not $info.Exists) { $problems.Add('the file was not found.'); return (& $finish) }
        if ($info.Length -gt $script:PlatformMaxFileBytes) { $problems.Add("the file is larger than $($script:PlatformMaxFileBytes) bytes."); return (& $finish) }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
    }
    catch { $problems.Add("the file could not be read: $($_.Exception.Message)"); return (& $finish) }
    $record['Sha256'] = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '')
    $textProblem = Get-PSCatToolsTextProblem -Bytes $bytes
    if ($textProblem.Length -gt 0) { $problems.Add($textProblem + '.'); return (& $finish) }
    $text = ''
    if (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFF) -and ($bytes[1] -eq 0xFE)) { $text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2) }
    elseif (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFE) -and ($bytes[1] -eq 0xFF)) { $text = [System.Text.Encoding]::BigEndianUnicode.GetString($bytes, 2, $bytes.Length - 2) }
    elseif (($bytes.Length -ge 3) -and ($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF)) { $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) }
    else { $text = [System.Text.Encoding]::UTF8.GetString($bytes) }
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $text -AsHashtable -DateKind String -ErrorAction Stop }
    catch { $problems.Add("it is not valid JSON: $($_.Exception.Message)"); return (& $finish) }
    if ($document -isnot [System.Collections.IDictionary]) { $problems.Add('its top-level value must be a JSON object.'); return (& $finish) }

    $topKeys = @('SchemaVersion', 'Name', 'DisplayName', 'Hint', 'Defaults', 'Session', 'Backup', 'Reports', 'CommandSets', 'ExtraReadOnlyCommands', 'AllowAnyShow', 'Errors', 'Hints', 'ReportSummary', 'Audit', 'Secrets')
    Test-PSCatToolsPlatformKey -Table $document -Allowed $topKeys -Where 'the file' -Problems $problems

    # ---- SchemaVersion, Name, DisplayName, Hint
    $schema = Get-PSCatToolsPlatformValue -Table $document -Name 'SchemaVersion'
    if (($schema -isnot [int]) -and ($schema -isnot [long])) { $problems.Add("SchemaVersion is required and must be the whole number $($script:PlatformSchemaVersion).") }
    elseif ([long]$schema -ne $script:PlatformSchemaVersion) { $problems.Add("SchemaVersion is $schema; this version of the tool reads SchemaVersion $($script:PlatformSchemaVersion) only.") }
    $declaredName = Get-PSCatToolsPlatformValue -Table $document -Name 'Name'
    if ($declaredName -isnot [string]) { $problems.Add('Name is required and must be text.') }
    elseif ($declaredName -cne $name) { $problems.Add("Name is '$declaredName' but the file is called '$fileName'. The file of a platform is named '<Name>.json', letter for letter.") }
    $displayName = Get-PSCatToolsPlatformValue -Table $document -Name 'DisplayName'
    if (($displayName -isnot [string]) -or [string]::IsNullOrWhiteSpace($displayName) -or ($displayName.Length -gt 80) -or ($displayName -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add('DisplayName is required: one line of text, at most 80 characters.'); $displayName = '' }
    $hint = Get-PSCatToolsPlatformValue -Table $document -Name 'Hint'
    if ($null -eq $hint) { $hint = '' }
    elseif (($hint -isnot [string]) -or ($hint.Length -gt 200) -or ($hint -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add('Hint must be one line of text, at most 200 characters.'); $hint = '' }

    # ---- Defaults
    # What the menu and the setup suggest for a new device of this platform: the name its login is saved under, its group,
    # and what the account must be able to do (LoginNote; shown when the login is asked for).
    $defaults = [ordered]@{ CredentialSecretName = ''; Group = ''; LoginNote = '' }
    $defaultsRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'Defaults'
    if ($null -ne $defaultsRaw) {
        if ($defaultsRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Defaults must be a JSON object.') }
        else {
            Test-PSCatToolsPlatformKey -Table $defaultsRaw -Allowed @('CredentialSecretName', 'Group', 'LoginNote') -Where 'Defaults' -Problems $problems
            $loginNote = Get-PSCatToolsPlatformValue -Table $defaultsRaw -Name 'LoginNote'
            if ($null -ne $loginNote) {
                if (($loginNote -isnot [string]) -or [string]::IsNullOrWhiteSpace($loginNote) -or ($loginNote.Length -gt 600) -or ($loginNote -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add('Defaults.LoginNote must be one line of text, at most 600 characters.') }
                else { $defaults['LoginNote'] = $loginNote }
            }
            $secretName = Get-PSCatToolsPlatformValue -Table $defaultsRaw -Name 'CredentialSecretName'
            if ($null -ne $secretName) {
                if (($secretName -isnot [string]) -or (-not ($secretName -cmatch $script:PlatformSecretNamePattern))) { $problems.Add("Defaults.CredentialSecretName must be a plain name (ASCII letters, digits, '.', '_', '-'; at most 128 characters).") }
                else { $defaults['CredentialSecretName'] = $secretName }
            }
            $group = Get-PSCatToolsPlatformValue -Table $defaultsRaw -Name 'Group'
            if ($null -ne $group) {
                if (($group -isnot [string]) -or (-not ($group -cmatch $script:PlatformNamePattern)) -or ($group -match $script:PlatformReservedNamePattern)) { $problems.Add("Defaults.Group must be a plain group name (ASCII letters, digits, '.', '_', '-'; at most 64 characters).") }
                else { $defaults['Group'] = $group }
            }
        }
    }

    # ---- Session
    $session = [ordered]@{ PromptPattern = ''; PromptPrefix = ''; PromptGroup = ''; PromptSuffix = ''; ConfigModePromptPattern = ''; PagingCommand = ''; ExitCommand = ''; SamplePrompts = @(); SampleConfigPrompts = @(); UserExecPromptEnd = ''; SupportsEnable = $false }
    $sessionRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'Session'
    if ($sessionRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Session is required and must be a JSON object.') }
    else {
        Test-PSCatToolsPlatformKey -Table $sessionRaw -Allowed @('PromptPattern', 'ConfigModePromptPattern', 'PagingCommand', 'ExitCommand', 'SamplePrompts', 'SampleConfigPrompts', 'UserExecPromptEnd', 'SupportsEnable') -Where 'Session' -Problems $problems
        $promptPattern = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'PromptPattern'
        $promptOk = Test-PSCatToolsPlatformPattern -Pattern $promptPattern -Where 'Session.PromptPattern' -Problems $problems
        if ($promptOk) {
            $cut = Split-PSCatToolsPromptPattern -Pattern $promptPattern
            if (([string]$cut.Problem).Length -gt 0) { $problems.Add("Session.PromptPattern cannot be used: $([string]$cut.Problem).") ; $promptOk = $false }
            else { $session['PromptPattern'] = $promptPattern; $session['PromptPrefix'] = [string]$cut.Prefix; $session['PromptGroup'] = [string]$cut.Group; $session['PromptSuffix'] = [string]$cut.Suffix }
        }
        $configPattern = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'ConfigModePromptPattern'
        $configOk = $true
        if ($null -ne $configPattern) {
            $configOk = Test-PSCatToolsPlatformPattern -Pattern $configPattern -Where 'Session.ConfigModePromptPattern' -Problems $problems
            if ($configOk) { $session['ConfigModePromptPattern'] = $configPattern }
        }
        $paging = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'PagingCommand'
        if (Test-PSCatToolsPlatformCommandText -Command $paging -Where 'Session.PagingCommand' -Problems $problems) {
            if ($script:PlatformPagingCommands -ccontains $paging) { $session['PagingCommand'] = $paging }
            else { $problems.Add("Session.PagingCommand must be one of the commands the tool knows for switching paging off: $(@($script:PlatformPagingCommands | ForEach-Object { "'$_'" }) -join ', ') (exact text). A device that needs another one needs a release of the tool.") }
        }
        $exit = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'ExitCommand'
        if (($exit -isnot [string]) -or (@('exit', 'logout') -cnotcontains $exit)) { $problems.Add("Session.ExitCommand is required and must be 'exit' or 'logout'.") }
        else { $session['ExitCommand'] = $exit }
        $userExecEnd = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'UserExecPromptEnd'
        if ($null -ne $userExecEnd) {
            if (($userExecEnd -isnot [string]) -or ($userExecEnd.Length -eq 0) -or ($userExecEnd.Length -gt 8) -or ($userExecEnd -cmatch '[^\x21-\x7E]')) { $problems.Add('Session.UserExecPromptEnd must be 1 to 8 printable characters without a space (the end of a prompt that stands for a login without full rights, for example ">").') }
            else { $session['UserExecPromptEnd'] = $userExecEnd }
        }
        $supportsEnable = Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'SupportsEnable'
        if ($null -ne $supportsEnable) {
            if ($supportsEnable -isnot [bool]) { $problems.Add('Session.SupportsEnable must be true or false.') }
            elseif ($supportsEnable -and ($Source -ne 'Shipped')) { $problems.Add("Session.SupportsEnable is true. Raising a session with 'enable' is a login with an extra step, which only the platforms that come with the tool can use; a file of your own cannot switch it on.") }
            else { $session['SupportsEnable'] = [bool]$supportsEnable }
        }
        # the sample prompts prove the two patterns
        $samples = ConvertTo-PSCatToolsPlatformList -Value (Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'SamplePrompts')
        $configSamples = ConvertTo-PSCatToolsPlatformList -Value (Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'SampleConfigPrompts')
        $sampleOk = $true
        if (($null -eq $samples) -or ($samples.Count -eq 0)) { $problems.Add('Session.SamplePrompts is required: a list with at least one prompt as the device shows it, for example ["fw01>"].'); $sampleOk = $false }
        if (($null -ne (Get-PSCatToolsPlatformValue -Table $sessionRaw -Name 'SampleConfigPrompts')) -and ($null -eq $configSamples)) { $problems.Add('Session.SampleConfigPrompts must be a list of prompts.'); $sampleOk = $false }
        if ($null -eq $configSamples) { $configSamples = [object[]]@() }
        if (($session['ConfigModePromptPattern'].Length -gt 0) -and ($configSamples.Count -eq 0)) { $problems.Add('Session.SampleConfigPrompts is required when Session.ConfigModePromptPattern is given: at least one configuration-mode prompt that the pattern has to catch.'); $sampleOk = $false }
        foreach ($sample in @($samples) + @($configSamples)) {
            if (($sample -isnot [string]) -or ($sample.Length -eq 0) -or ($sample.Length -gt 200) -or ($sample -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add('Session.SamplePrompts and Session.SampleConfigPrompts hold prompts as text: one line each, at most 200 characters.'); $sampleOk = $false; break }
        }
        if ($sampleOk -and $promptOk -and $configOk) {
            $session['SamplePrompts'] = [string[]]@($samples)
            $session['SampleConfigPrompts'] = [string[]]@($configSamples)
            $limit = [timespan]::FromSeconds($script:PlatformPatternSeconds)
            $none = [System.Text.RegularExpressions.RegexOptions]::None
            try {
                $anyPrompt = [regex]::new((Get-PSCatToolsPromptRegexText -Prefix $session['PromptPrefix'] -Group $session['PromptGroup'] -Suffix $session['PromptSuffix']), $none, $limit)
                # the alarm as the tool applies it: the built-in pattern and the file's pattern, tied to the end of the line
                $alarmText = $script:BuiltInConfigPromptPattern
                if ($session['ConfigModePromptPattern'].Length -gt 0) { $alarmText = '(?:' + $alarmText + ')|' + $session['ConfigModePromptPattern'] }
                $alarm = [regex]::new('(?:' + $alarmText + ')\s*\z', $none, $limit)
                foreach ($sample in $session['SamplePrompts']) {
                    $match = $anyPrompt.Match($sample)
                    if (-not $match.Success) { $problems.Add("Session.SamplePrompts: the prompt pattern does not find the sample prompt '$sample' (the pattern has to cover the whole prompt, from the start of the line to its end)."); continue }
                    $hostName = [string]$match.Groups['host'].Value
                    if ($hostName.Length -eq 0) { $problems.Add("Session.SamplePrompts: the (?<host>...) group is empty for the sample prompt '$sample'."); continue }
                    $thisHost = [regex]::new((Get-PSCatToolsPromptRegexText -Prefix $session['PromptPrefix'] -Group $session['PromptGroup'] -Suffix $session['PromptSuffix'] -Hostname $hostName), $none, $limit)
                    if (-not $thisHost.IsMatch($sample)) { $problems.Add("Session.SamplePrompts: with the host name '$hostName' in the place of the (?<host>...) group, the pattern no longer finds the sample prompt '$sample'.") }
                    if ($alarm.IsMatch($sample)) { $problems.Add("Session.SamplePrompts: the sample prompt '$sample' sets off the configuration-mode alarm, so every session would end at once. A normal prompt must not look like a configuration-mode prompt.") }
                }
                foreach ($sample in $session['SampleConfigPrompts']) {
                    if (-not $alarm.IsMatch($sample)) { $problems.Add("Session.SampleConfigPrompts: the configuration-mode alarm does not catch the sample prompt '$sample'. Session.ConfigModePromptPattern has to match it at the end of the line.") }
                }
            }
            catch [System.Text.RegularExpressions.RegexMatchTimeoutException] { $problems.Add("Session: a prompt pattern took longer than $($script:PlatformPatternSeconds) seconds on one of the sample prompts. Make the pattern simpler.") }
            catch { $problems.Add("Session: the prompt patterns could not be tried on the sample prompts: $($_.Exception.Message)") }
        }
    }

    # ---- Backup
    $backup = [ordered]@{ RunningConfig = ''; StartupConfig = ''; Complete = [ordered]@{ Type = 'SizeOnly'; Value = '' }; RequiredLines = @(); IgnoreInDiff = @() }
    $backupRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'Backup'
    if ($backupRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Backup is required and must be a JSON object.') }
    else {
        Test-PSCatToolsPlatformKey -Table $backupRaw -Allowed @('RunningConfig', 'StartupConfig', 'Complete', 'RequiredLines', 'IgnoreInDiff') -Where 'Backup' -Problems $problems
        $running = Get-PSCatToolsPlatformValue -Table $backupRaw -Name 'RunningConfig'
        if (Test-PSCatToolsPlatformCommandText -Command $running -Where 'Backup.RunningConfig' -Problems $problems) { $backup['RunningConfig'] = $running }
        $startup = Get-PSCatToolsPlatformValue -Table $backupRaw -Name 'StartupConfig'
        if (($null -ne $startup) -and (-not (($startup -is [string]) -and ($startup.Length -eq 0)))) {
            if (Test-PSCatToolsPlatformCommandText -Command $startup -Where 'Backup.StartupConfig' -Problems $problems) { $backup['StartupConfig'] = $startup }
        }
        $completeRaw = Get-PSCatToolsPlatformValue -Table $backupRaw -Name 'Complete'
        if ($completeRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Backup.Complete is required: { "Type": "LastLine", "Value": "<the last line>" }, { "Type": "BraceBlock" } or { "Type": "SizeOnly" }.') }
        else {
            Test-PSCatToolsPlatformKey -Table $completeRaw -Allowed @('Type', 'Value') -Where 'Backup.Complete' -Problems $problems
            $completeType = Get-PSCatToolsPlatformValue -Table $completeRaw -Name 'Type'
            $completeValue = Get-PSCatToolsPlatformValue -Table $completeRaw -Name 'Value'
            if (($completeType -isnot [string]) -or ($script:PlatformCompleteTypes -cnotcontains $completeType)) { $problems.Add("Backup.Complete.Type must be one of: $($script:PlatformCompleteTypes -join ', ').") }
            else {
                $valueIsLine = ($completeValue -is [string]) -and ($completeValue.Trim().Length -gt 0) -and ($completeValue.Length -le 200) -and (-not ($completeValue -cmatch $script:PlatformUnsafeTextPattern)) -and ($completeValue -ceq $completeValue.Trim())
                if ($completeType -ceq 'LastLine') {
                    if (-not $valueIsLine) { $problems.Add('Backup.Complete.Value is required for the type LastLine: the line a complete configuration finishes with, for example "end".') }
                    else { $backup['Complete'] = [ordered]@{ Type = 'LastLine'; Value = $completeValue } }
                }
                elseif ($completeType -ceq 'BraceBlock') {
                    if ($null -eq $completeValue) { $backup['Complete'] = [ordered]@{ Type = 'BraceBlock'; Value = '' } }
                    elseif (-not $valueIsLine) { $problems.Add('Backup.Complete.Value, for the type BraceBlock, is the line a configuration starts with (for example "config {"); leave the key out to judge every capture.') }
                    else { $backup['Complete'] = [ordered]@{ Type = 'BraceBlock'; Value = $completeValue } }
                }
                else {
                    if ($null -ne $completeValue) { $problems.Add('Backup.Complete.Value is not used with the type SizeOnly; leave it out.') }
                    else { $backup['Complete'] = [ordered]@{ Type = 'SizeOnly'; Value = '' } }
                }
            }
        }
        foreach ($listName in 'RequiredLines', 'IgnoreInDiff') {
            $listRaw = Get-PSCatToolsPlatformValue -Table $backupRaw -Name $listName
            if ($null -eq $listRaw) { continue }
            $list = ConvertTo-PSCatToolsPlatformList -Value $listRaw
            if ($null -eq $list) { $problems.Add("Backup.$listName must be a list of patterns."); continue }
            $kept = [System.Collections.Generic.List[string]]::new()
            for ($i = 0; $i -lt $list.Count; $i++) { if (Test-PSCatToolsPlatformPattern -Pattern $list[$i] -Where ('Backup.{0}[{1}]' -f $listName, $i) -Problems $problems) { $kept.Add([string]$list[$i]) } }
            $backup[$listName] = [string[]]$kept.ToArray()
        }
    }

    # ---- Reports
    $reports = [ordered]@{}
    $reportsRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'Reports'
    $optionalCount = 0
    if ($null -ne $reportsRaw) {
        if ($reportsRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Reports must be a JSON object.') }
        else {
            Test-PSCatToolsPlatformKey -Table $reportsRaw -Allowed $script:PlatformReportItems -Where 'Reports' -Problems $problems
            foreach ($item in $script:PlatformReportItems) {
                $entriesRaw = Get-PSCatToolsPlatformValue -Table $reportsRaw -Name $item
                if ($null -eq $entriesRaw) { continue }
                $entries = ConvertTo-PSCatToolsPlatformList -Value $entriesRaw
                if (($null -eq $entries) -or ($entries.Count -eq 0)) { $problems.Add("Reports.$item must be a list with at least one entry such as { `"Command`": `"show version`" }. Leave the item out when the platform has no command for it."); continue }
                $rows = [System.Collections.Generic.List[object]]::new()
                for ($i = 0; $i -lt $entries.Count; $i++) {
                    $entry = $entries[$i]
                    $where = 'Reports.{0}[{1}]' -f $item, $i
                    if ($entry -isnot [System.Collections.IDictionary]) { $problems.Add("$where must be a JSON object such as { `"Command`": `"show version`" }."); continue }
                    Test-PSCatToolsPlatformKey -Table $entry -Allowed @('Command', 'Optional') -Where $where -Problems $problems
                    $optional = Get-PSCatToolsPlatformValue -Table $entry -Name 'Optional'
                    if ($null -eq $optional) { $optional = $false }
                    elseif ($optional -isnot [bool]) { $problems.Add("$where.Optional must be true or false."); $optional = $false }
                    if ($optional) { $optionalCount++ }
                    $command = Get-PSCatToolsPlatformValue -Table $entry -Name 'Command'
                    if (Test-PSCatToolsPlatformCommandText -Command $command -Where "$where.Command" -Problems $problems) { $rows.Add([pscustomobject]@{ Command = [string]$command; Optional = [bool]$optional }) }
                }
                $reports[$item] = [object[]]$rows.ToArray()
            }
        }
    }
    if ($optionalCount -gt 0) { $notes.Add("$optionalCount report command(s) are marked Optional. This version of the tool reads the mark and does not act on it yet: a command the device rejects still fails its job.") }

    # ---- CommandSets, ExtraReadOnlyCommands, AllowAnyShow
    $commandSets = [ordered]@{}
    $setsRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'CommandSets'
    if ($null -ne $setsRaw) {
        if ($setsRaw -isnot [System.Collections.IDictionary]) { $problems.Add('CommandSets must be a JSON object: a name and its list of commands.') }
        else {
            $seenSets = @{}
            foreach ($setKey in @($setsRaw.Keys)) {
                $setName = [string]$setKey
                if ($setName.StartsWith('_') -or $setName.StartsWith('$')) { continue }
                if ((-not ($setName -cmatch $script:PlatformNamePattern)) -or ($setName -match $script:PlatformReservedNamePattern)) { $problems.Add("CommandSets: '$setName' is not a plain name (ASCII letters, digits, '.', '_', '-'; at most 64 characters)."); continue }
                if ($seenSets.ContainsKey($setName.ToLowerInvariant())) { $problems.Add("CommandSets has names that differ only by case: '$($seenSets[$setName.ToLowerInvariant()])' and '$setName'."); continue }
                $seenSets[$setName.ToLowerInvariant()] = $setName
                $commands = ConvertTo-PSCatToolsPlatformList -Value $setsRaw[$setKey]
                if (($null -eq $commands) -or ($commands.Count -eq 0)) { $problems.Add("CommandSets.$setName must be a list with at least one command."); continue }
                $kept = [System.Collections.Generic.List[string]]::new()
                for ($i = 0; $i -lt $commands.Count; $i++) { if (Test-PSCatToolsPlatformCommandText -Command $commands[$i] -Where ('CommandSets.{0}[{1}]' -f $setName, $i) -Problems $problems) { $kept.Add([string]$commands[$i]) } }
                $commandSets[$setName] = [string[]]$kept.ToArray()
            }
        }
    }
    $extraCommands = [string[]]@()
    $extraRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'ExtraReadOnlyCommands'
    if ($null -ne $extraRaw) {
        $extraList = ConvertTo-PSCatToolsPlatformList -Value $extraRaw
        if ($null -eq $extraList) { $problems.Add('ExtraReadOnlyCommands must be a list of commands.') }
        else {
            $kept = [System.Collections.Generic.List[string]]::new()
            for ($i = 0; $i -lt $extraList.Count; $i++) {
                $where = 'ExtraReadOnlyCommands[{0}]' -f $i
                if (-not (Test-PSCatToolsPlatformCommandText -Command $extraList[$i] -Where $where -Problems $problems)) { continue }
                if ([string]$extraList[$i] -match '^show(?:\s|\z)') { $problems.Add("$where is a show command. ExtraReadOnlyCommands is for exact commands that do not start with 'show'; list a show command under Reports or CommandSets."); continue }
                if ([string]$extraList[$i] -match '[|*]') { $problems.Add("$where holds '|' or '*'. An extra command is exact text: no pipe and no wildcard."); continue }
                $kept.Add([string]$extraList[$i])
            }
            $extraCommands = [string[]]$kept.ToArray()
        }
    }
    $allowAnyShow = Get-PSCatToolsPlatformValue -Table $document -Name 'AllowAnyShow'
    if ($null -eq $allowAnyShow) { $allowAnyShow = $false }
    elseif ($allowAnyShow -isnot [bool]) { $problems.Add('AllowAnyShow must be true or false.'); $allowAnyShow = $false }
    if ($allowAnyShow -and ($Source -eq 'Local')) { $notes.Add("AllowAnyShow is true: every 'show ...' command of a job or of a one-off command can be sent to a device of this platform, not only the commands this file lists. On a platform where a show command can change something, leave it out.") }

    # ---- Errors, Hints, ReportSummary, Audit, Secrets
    $patternLists = [ordered]@{ Errors = [string[]]@(); Secrets = [string[]]@() }
    foreach ($listName in 'Errors', 'Secrets') {
        $listRaw = Get-PSCatToolsPlatformValue -Table $document -Name $listName
        if ($null -eq $listRaw) { continue }
        $list = ConvertTo-PSCatToolsPlatformList -Value $listRaw
        if ($null -eq $list) { $problems.Add("$listName must be a list of patterns."); continue }
        $kept = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $list.Count; $i++) { if (Test-PSCatToolsPlatformPattern -Pattern $list[$i] -Where ('{0}[{1}]' -f $listName, $i) -Problems $problems) { $kept.Add([string]$list[$i]) } }
        $patternLists[$listName] = [string[]]$kept.ToArray()
    }
    # Hints are words for the person who reads a failure: RejectedCommand (the device rejected a command), RejectedNotes (a
    # likely cause, added when the rejection matches a pattern), CutOff (a capture that does not finish as Backup.Complete
    # says) and MissingLine (a capture without a line of Backup.RequiredLines). The tool has plain words of its own for each.
    $hints = [ordered]@{ RejectedCommand = ''; RejectedNotes = @(); CutOff = ''; MissingLine = '' }
    $hintsRaw = Get-PSCatToolsPlatformValue -Table $document -Name 'Hints'
    if ($null -ne $hintsRaw) {
        if ($hintsRaw -isnot [System.Collections.IDictionary]) { $problems.Add('Hints must be a JSON object.') }
        else {
            Test-PSCatToolsPlatformKey -Table $hintsRaw -Allowed @('RejectedCommand', 'RejectedNotes', 'CutOff', 'MissingLine') -Where 'Hints' -Problems $problems
            foreach ($hintName in 'RejectedCommand', 'CutOff', 'MissingLine') {
                $hintText = Get-PSCatToolsPlatformValue -Table $hintsRaw -Name $hintName
                if ($null -eq $hintText) { continue }
                if (($hintText -isnot [string]) -or [string]::IsNullOrWhiteSpace($hintText) -or ($hintText.Length -gt 600) -or ($hintText -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add("Hints.$hintName must be one line of text, at most 600 characters.") }
                else { $hints[$hintName] = $hintText }
            }
            $notesRaw = Get-PSCatToolsPlatformValue -Table $hintsRaw -Name 'RejectedNotes'
            if ($null -ne $notesRaw) {
                $noteList = ConvertTo-PSCatToolsPlatformList -Value $notesRaw
                if ($null -eq $noteList) { $problems.Add('Hints.RejectedNotes must be a list of { "Pattern": "...", "Text": "..." }.') }
                else {
                    $rows = [System.Collections.Generic.List[object]]::new()
                    for ($i = 0; $i -lt $noteList.Count; $i++) {
                        $entry = $noteList[$i]
                        $where = 'Hints.RejectedNotes[{0}]' -f $i
                        if ($entry -isnot [System.Collections.IDictionary]) { $problems.Add("$where must be a JSON object with Pattern and Text."); continue }
                        Test-PSCatToolsPlatformKey -Table $entry -Allowed @('Pattern', 'Text') -Where $where -Problems $problems
                        $noteText = Get-PSCatToolsPlatformValue -Table $entry -Name 'Text'
                        $patternOk = Test-PSCatToolsPlatformPattern -Pattern (Get-PSCatToolsPlatformValue -Table $entry -Name 'Pattern') -Where "$where.Pattern" -Problems $problems
                        if (($noteText -isnot [string]) -or [string]::IsNullOrWhiteSpace($noteText) -or ($noteText.Length -gt 400) -or ($noteText -cmatch $script:PlatformUnsafeTextPattern)) { $problems.Add("$where.Text must be one line of text, at most 400 characters."); continue }
                        if ($patternOk) { $rows.Add([pscustomobject]@{ Pattern = [string](Get-PSCatToolsPlatformValue -Table $entry -Name 'Pattern'); Text = [string]$noteText }) }
                    }
                    $hints['RejectedNotes'] = [object[]]$rows.ToArray()
                }
            }
        }
    }
    $reportSummary = Get-PSCatToolsPlatformValue -Table $document -Name 'ReportSummary'
    if ($null -eq $reportSummary) { $reportSummary = 'None' }
    elseif (($reportSummary -isnot [string]) -or ($script:PlatformSummaryTypes -cnotcontains $reportSummary)) { $problems.Add("ReportSummary must be one of: $($script:PlatformSummaryTypes -join ', ')."); $reportSummary = 'None' }
    $audit = Get-PSCatToolsPlatformValue -Table $document -Name 'Audit'
    if ($null -eq $audit) { $audit = 'None' }
    elseif (($audit -isnot [string]) -or ($script:PlatformAuditTypes -cnotcontains $audit)) { $problems.Add("Audit must be one of: $($script:PlatformAuditTypes -join ', ')."); $audit = 'None' }

    $record['Definition'] = [ordered]@{
        SchemaVersion         = $script:PlatformSchemaVersion
        Name                  = $name
        DisplayName           = [string]$displayName
        Hint                  = [string]$hint
        Defaults              = $defaults
        Session               = $session
        Backup                = $backup
        Reports               = $reports
        CommandSets           = $commandSets
        ExtraReadOnlyCommands = $extraCommands
        AllowAnyShow          = [bool]$allowAnyShow
        Errors                = $patternLists['Errors']
        Hints                 = $hints
        ReportSummary         = [string]$reportSummary
        Audit                 = [string]$audit
        Secrets               = $patternLists['Secrets']
    }
    return (& $finish)
}

function Get-PSCatToolsPlatformApproval {
    <#
    .SYNOPSIS
        Reads which of your own platform files were approved, from ApprovedPlatforms in settings.json.
    .DESCRIPTION
        Read-only. Returns Approved (platform name, without regard to case, and the SHA-256 hash the file had when it was
        approved) and Problem ('' when settings.json could be read). A file that cannot be read gives no approval.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$SettingsPath = '')
    $approved = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ([string]::IsNullOrWhiteSpace($SettingsPath) -or (-not [System.IO.File]::Exists($SettingsPath))) { return [pscustomobject]@{ Approved = $approved; Problem = 'settings.json was not found.' } }
    try {
        $document = ConvertFrom-Json -InputObject ([string](Get-Content -LiteralPath $SettingsPath -Raw -Encoding utf8NoBOM -ErrorAction Stop)) -AsHashtable -DateKind String -ErrorAction Stop
    }
    catch { return [pscustomobject]@{ Approved = $approved; Problem = "settings.json could not be read: $($_.Exception.Message)" } }
    if ($document -isnot [System.Collections.IDictionary]) { return [pscustomobject]@{ Approved = $approved; Problem = 'settings.json does not hold a JSON object.' } }
    $section = $null
    foreach ($key in @($document.Keys)) { if ([string]$key -ieq 'ApprovedPlatforms') { $section = $document[$key] } }
    if ($section -is [System.Collections.IDictionary]) {
        foreach ($key in @($section.Keys)) {
            $entry = $section[$key]
            $hash = ''
            if ($entry -is [System.Collections.IDictionary]) { foreach ($entryKey in @($entry.Keys)) { if ([string]$entryKey -ieq 'Sha256') { $hash = [string]$entry[$entryKey] } } }
            if ($hash -match '^[0-9A-Fa-f]{64}\z') { $approved[[string]$key] = $hash.ToUpperInvariant() }
        }
    }
    return [pscustomobject]@{ Approved = $approved; Problem = '' }
}

function Get-PSCatToolsPlatform {
    <#
    .SYNOPSIS
        Lists every platform: the ones that come with the tool and your own, each with its state.
    .DESCRIPTION
        Read-only. Reads <ToolRoot>\platforms\*.json (Source Shipped) and <ConfigPath>\platforms.local\*.json (Source
        Local), checks each file (Read-PSCatToolsPlatformFile) and adds State and Usable:
          Shipped       the file came with the tool and its form is right
          Approved      your file, with the hash it had when it was approved in the menu
          NotApproved   your file, never approved
          Changed       your file, changed since it was approved: the approval has ended
          Invalid       the form of the file is not right (Problems says why)
        Usable is true for Shipped and Approved. A name can be used once: your file cannot take the name of a platform that
        comes with the tool, and two of your files cannot have names that differ only by case. A file in the tool's own
        platforms folder that SHA256SUMS.txt does not list did not come with the tool: it is Invalid, with Stray set.
    .PARAMETER Approval
        Platform name and approved SHA-256 hash. Left out, ApprovedPlatforms is read from <ConfigPath>\settings.json.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = '',
        [AllowNull()][System.Collections.IDictionary]$Approval = $null
    )
    $folders = Get-PSCatToolsPlatformFolder -ToolRoot $ToolRoot -ConfigPath $ConfigPath
    $approved = $Approval
    if (($null -eq $approved) -and (-not [string]::IsNullOrWhiteSpace($ConfigPath))) { $approved = (Get-PSCatToolsPlatformApproval -SettingsPath ([System.IO.Path]::Combine($ConfigPath, 'settings.json'))).Approved }
    $records = [System.Collections.Generic.List[object]]::new()
    $shippedNames = @{}
    # Which files came with the tool: SHA256SUMS.txt lists them as 'platforms/<name>.json'. A file in that folder that the
    # list does not name was put there by hand; it is not used, so that a file of your own always goes through an approval.
    # Without SHA256SUMS.txt this cannot be told (the integrity check of the tool says that the list is missing).
    $listed = $null
    $sumsPath = [System.IO.Path]::Combine($ToolRoot, 'SHA256SUMS.txt')
    if ([System.IO.File]::Exists($sumsPath)) {
        $listed = @{}
        try {
            foreach ($line in [System.IO.File]::ReadAllLines($sumsPath)) {
                $entry = [regex]::Match($line, '^\s*[0-9A-Fa-f]{64}\s+\*?platforms/(\S+\.json)\s*\z')
                if ($entry.Success) { $listed[$entry.Groups[1].Value.ToLowerInvariant()] = $true }
            }
        }
        catch { $listed = $null }
    }
    if ([System.IO.Directory]::Exists([string]$folders.Shipped)) {
        foreach ($file in @(Get-ChildItem -LiteralPath ([string]$folders.Shipped) -File -Filter '*.json' | Sort-Object -Property Name)) {
            $record = Read-PSCatToolsPlatformFile -Path $file.FullName -Source 'Shipped'
            $record | Add-Member -NotePropertyName 'Stray' -NotePropertyValue $false
            if (($null -ne $listed) -and (-not $listed.ContainsKey(([string]$record.FileName).ToLowerInvariant()))) {
                $record.Stray = $true
                $record.Valid = $false; $record.Definition = $null
                $record.Problems = [string[]](@("it is in the folder for the platforms that come with the tool, but SHA256SUMS.txt does not list it, so it did not come with the tool. Move a platform of your own to the folder platforms.local beside settings.json and approve it in the menu.") + @($record.Problems))
                $records.Add($record)
                continue
            }
            if ($shippedNames.ContainsKey(([string]$record.Name).ToLowerInvariant())) {
                $record.Valid = $false; $record.Definition = $null
                $record.Problems = [string[]](@($record.Problems) + @("another file in the same folder has a name that differs only by case ('$($shippedNames[([string]$record.Name).ToLowerInvariant()])')."))
            }
            else { $shippedNames[([string]$record.Name).ToLowerInvariant()] = [string]$record.FileName }
            if ($record.Valid) { $record.State = 'Shipped'; $record.Usable = $true }
            $records.Add($record)
        }
    }
    $localNames = @{}
    if ((([string]$folders.Local).Length -gt 0) -and [System.IO.Directory]::Exists([string]$folders.Local)) {
        foreach ($file in @(Get-ChildItem -LiteralPath ([string]$folders.Local) -File -Filter '*.json' | Sort-Object -Property Name)) {
            $record = Read-PSCatToolsPlatformFile -Path $file.FullName -Source 'Local'
            $record | Add-Member -NotePropertyName 'Stray' -NotePropertyValue $false
            $lower = ([string]$record.Name).ToLowerInvariant()
            $extra = [System.Collections.Generic.List[string]]::new()
            if ($shippedNames.ContainsKey($lower)) { $extra.Add("the name '$([string]$record.Name)' belongs to a platform that comes with the tool. A file of your own cannot replace it: give your platform a name of its own.") }
            if ($localNames.ContainsKey($lower)) { $extra.Add("another of your files has a name that differs only by case ('$($localNames[$lower])'). A name can be used once.") }
            else { $localNames[$lower] = [string]$record.FileName }
            if ($extra.Count -gt 0) {
                $record.Valid = $false; $record.Definition = $null
                $record.Problems = [string[]](@($record.Problems) + @($extra.ToArray()))
            }
            if ($record.Valid) {
                $record.State = 'NotApproved'
                $approvedHash = ''
                if ($null -ne $approved) { foreach ($approvedName in @($approved.Keys)) { if ([string]$approvedName -ieq [string]$record.Name) { $approvedHash = [string]$approved[$approvedName] } } }
                if ($approvedHash.Length -gt 0) {
                    if ($approvedHash -ieq [string]$record.Sha256) { $record.State = 'Approved'; $record.Usable = $true }
                    else { $record.State = 'Changed' }
                }
            }
            $records.Add($record)
        }
    }
    foreach ($record in $records) { $record.Problems = [string[]]@(@($record.Problems) | ForEach-Object { ConvertTo-PSCatToolsShownText -Text $_ }) }
    return $records.ToArray()
}

function Get-PSCatToolsPlatformCommand {
    <#
    .SYNOPSIS
        Every command a platform file lists, with what it is for. This is what an approval shows.
    .DESCRIPTION
        Read-only. Role is Paging, Exit, RunningConfig, StartupConfig, Report:<item>, Set:<name> or Extra. A command that
        stands in several places is listed for each.
    .PARAMETER Definition
        The Definition of a record from Get-PSCatToolsPlatform.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Definition)
    $rows = [System.Collections.Generic.List[object]]::new()
    $add = { param($Role, $Command, $Optional) if (([string]$Command).Length -gt 0) { $rows.Add([pscustomobject]@{ Role = [string]$Role; Command = [string]$Command; Optional = [bool]$Optional }) } }
    & $add 'Paging' $Definition['Session']['PagingCommand'] $false
    & $add 'RunningConfig' $Definition['Backup']['RunningConfig'] $false
    & $add 'StartupConfig' $Definition['Backup']['StartupConfig'] $false
    foreach ($item in @($Definition['Reports'].Keys)) { foreach ($entry in @($Definition['Reports'][$item])) { & $add "Report:$item" $entry.Command $entry.Optional } }
    foreach ($setName in @($Definition['CommandSets'].Keys)) { foreach ($command in @($Definition['CommandSets'][$setName])) { & $add "Set:$setName" $command $false } }
    foreach ($command in @($Definition['ExtraReadOnlyCommands'])) { & $add 'Extra' $command $false }
    & $add 'Exit' $Definition['Session']['ExitCommand'] $false
    return $rows.ToArray()
}

function Get-PSCatToolsPlatformAudit {
    <#
    .SYNOPSIS
        Platform name -> the rules the saved-config check applies to a configuration of that platform: Cisco, PanosFile or None.
    .DESCRIPTION
        Read-only. One entry per platform file that can be used (the files that come with the tool and your approved own
        files). The names are compared exactly. Pass the result as -PlatformAudit to Get-PSCatToolsFleetAudit or
        Get-PSCatToolsFolderAudit.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = ''
    )
    $map = [hashtable]::new([System.StringComparer]::Ordinal)
    foreach ($record in @(Get-PSCatToolsPlatform -ToolRoot $ToolRoot -ConfigPath $ConfigPath)) {
        if ($record.Usable -and ($null -ne $record.Definition)) { $map[[string]$record.Name] = [string]$record.Definition['Audit'] }
    }
    return $map
}

function Get-PSCatToolsPlatformSecret {
    <#
    .SYNOPSIS
        Platform name -> the Secrets patterns of its platform file, for hiding more in lines that are shown.
    .DESCRIPTION
        Read-only. One entry per platform file that can be used and that lists Secrets patterns. The names are compared
        exactly. Pass the result as -PlatformSecret to Get-PSCatToolsFleetAudit or Find-PSCatToolsConfigText.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = ''
    )
    $map = [hashtable]::new([System.StringComparer]::Ordinal)
    foreach ($record in @(Get-PSCatToolsPlatform -ToolRoot $ToolRoot -ConfigPath $ConfigPath)) {
        if ($record.Usable -and ($null -ne $record.Definition) -and (@($record.Definition['Secrets']).Count -gt 0)) { $map[[string]$record.Name] = [string[]]@($record.Definition['Secrets']) }
    }
    return $map
}

function ConvertTo-PSCatToolsShownText {
    <#
    .SYNOPSIS
        A text as it may be shown on a screen: every control, invisible or direction-changing character is replaced by '?'.
    .DESCRIPTION
        For text that comes from a platform file or its name (a problem that quotes a key, a file name, a pattern). Such
        text must not be able to move the cursor, clear the screen or reorder what is shown. Pure.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [regex]::Replace($Text, $script:PlatformUnsafeTextPattern, '?')
}

function Get-PSCatToolsPlatformPagingCommand {
    <#
    .SYNOPSIS
        The commands a platform file can name for switching paging off. The list is part of the tool.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return [string[]]@($script:PlatformPagingCommands)
}

function Get-PSCatToolsPlatformSummary {
    <#
    .SYNOPSIS
        One row per platform file for the menu, the setup and the checks: its name and state, and what is suggested for a new device.
    .DESCRIPTION
        Read-only. For a file that can be read: DisplayName, Hint, LoginName (the name suggested for the saved login of a
        device of this platform: Defaults.CredentialSecretName, or '<platform name>-Cred' when the file names none), Group
        (Defaults.Group or ''), LoginNote (what the account must be able to do: Defaults.LoginNote, or a sentence that names
        the command for the configuration backup) and Commands (Get-PSCatToolsPlatformCommand). For a file that is not
        valid these are empty and Problems says why. State and Usable are those of Get-PSCatToolsPlatform.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$ToolRoot,
        [AllowEmptyString()][string]$ConfigPath = ''
    )
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($record in @(Get-PSCatToolsPlatform -ToolRoot $ToolRoot -ConfigPath $ConfigPath)) {
        $row = [ordered]@{
            Name = [string]$record.Name; FileName = [string]$record.FileName; Path = [string]$record.Path; Source = [string]$record.Source; State = [string]$record.State
            Usable = [bool]$record.Usable; Stray = [bool]$record.Stray; Sha256 = [string]$record.Sha256; Problems = [string[]]@($record.Problems); Notes = [string[]]@($record.Notes)
            DisplayName = ''; Hint = ''; LoginName = ''; Group = ''; LoginNote = ''; AllowAnyShow = $false; Commands = @()
        }
        if ($null -ne $record.Definition) {
            $definition = $record.Definition
            $row['DisplayName'] = [string]$definition['DisplayName']
            $row['Hint'] = [string]$definition['Hint']
            $loginName = [string]$definition['Defaults']['CredentialSecretName']
            if ($loginName.Length -eq 0) {
                $stem = [string]$record.Name
                if ($stem.Length -gt 59) { $stem = $stem.Substring(0, 59).TrimEnd('.', '_', '-') }
                $loginName = $stem + '-Cred'
            }
            $row['LoginName'] = $loginName
            $row['Group'] = [string]$definition['Defaults']['Group']
            $loginNote = [string]$definition['Defaults']['LoginNote']
            if ($loginNote.Length -eq 0) { $loginNote = "The account must be allowed to run `"$([string]$definition['Backup']['RunningConfig'])`" on the device." }
            $row['LoginNote'] = $loginNote
            $row['AllowAnyShow'] = [bool]$definition['AllowAnyShow']
            $row['Commands'] = @(Get-PSCatToolsPlatformCommand -Definition $definition)
        }
        $rows.Add([pscustomobject]$row)
    }
    return $rows.ToArray()
}

#endregion Platform plug-ins

Export-ModuleMember -Function Expand-PSCatToolsPath, Test-PSCatToolsUnsetVariable, Get-PSCatToolsTextProblem, Test-PSCatToolsPlaceholder, Resolve-PSCatToolsDataPath, Get-PSCatToolsDataPath,
    ConvertTo-PSCatToolsConfigLine, Test-PSCatToolsPanosConfig, Get-PSCatToolsPanosFileCheck, Get-PSCatToolsSecretStorage, Get-PSCatToolsConfigSecret, Hide-PSCatToolsConfigSecret, Get-PSCatToolsConfigHeader,
    Compare-PSCatToolsSavedConfig, Get-PSCatToolsConfigFinding, Get-PSCatToolsBackupFolder, Get-PSCatToolsFolderAudit, Get-PSCatToolsFleetAudit, Find-PSCatToolsConfigText,
    Get-PSCatToolsConfigPromptPattern, Get-PSCatToolsReportItem, Get-PSCatToolsPlatformFolder, Split-PSCatToolsPromptPattern, Get-PSCatToolsPromptRegexText, Read-PSCatToolsPlatformFile,
    Get-PSCatToolsPlatformApproval, Get-PSCatToolsPlatform, Get-PSCatToolsPlatformCommand, Get-PSCatToolsPlatformSummary, Get-PSCatToolsPlatformAudit, Get-PSCatToolsPlatformSecret, Hide-PSCatToolsExtraSecret, Get-PSCatToolsPlatformPagingCommand, ConvertTo-PSCatToolsShownText
