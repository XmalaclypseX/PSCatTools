#Requires -Version 7.6
# PSCatTools.Common.psm1 - helpers shared by every PSCatTools script, so each rule exists in one place.
# READ-ONLY: nothing in this module creates, changes or deletes anything. It reads settings.json, environment variables and,
# for the saved-config audit, the files the backups stored. It never contacts a switch and never returns a secret value.
# Tested floor: PowerShell 7.6. Cmdlets used: Get-Content, ConvertFrom-Json, Where-Object, ForEach-Object, Sort-Object, Select-Object, Export-ModuleMember.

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
        [AllowNull()][AllowEmptyString()][string]$Section = ''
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
    return $lead + $masked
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
        [AllowNull()][AllowEmptyString()][string]$StartupText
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
        $shown = Hide-PSCatToolsConfigSecret -Text ([string]$entry.Text) -Section ([string]$entry.Parent)
        if (([string]$entry.Parent).Length -gt 0) { $shown = "$(Hide-PSCatToolsConfigSecret -Text ([string]$entry.Parent)) / $shown" }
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
    .PARAMETER Folder
        One object from Get-PSCatToolsBackupFolder.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Folder,
        [ValidateRange(0, 36500)][int]$StaleDays = 2,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $runningText = ''
    $startupText = ''
    if (([string]$Folder.RunningPath).Length -gt 0) { $runningText = [System.IO.File]::ReadAllText([string]$Folder.RunningPath, $utf8) }
    if (([string]$Folder.StartupPath).Length -gt 0) { $startupText = [System.IO.File]::ReadAllText([string]$Folder.StartupPath, $utf8) }
    $lines = @(ConvertTo-PSCatToolsConfigLine -Text $runningText)
    $isPanos = Test-PSCatToolsPanosConfig -Text $runningText
    $secrets = @(Get-PSCatToolsConfigSecret -Line $lines)
    $findings = @(Get-PSCatToolsConfigFinding -Line $lines -Secret $secrets)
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
    $unsaved = Compare-PSCatToolsSavedConfig -RunningText $runningText -StartupText $startupText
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
    }
}

function Get-PSCatToolsFleetAudit {
    <#
    .SYNOPSIS
        Audits the saved configs of every switch: one result per named device, or per backup folder when no device is named.
    .DESCRIPTION
        With DeviceName (the inventory names), a device with no backup folder is returned with HasConfig false, and folders
        of other devices are left out. A folder marked as renamed is used only when the device has no other folder.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$BackupRoot,
        [AllowEmptyCollection()][string[]]$DeviceName = @(),
        [ValidateRange(0, 36500)][int]$StaleDays = 2,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    $folders = @(Get-PSCatToolsBackupFolder -BackupRoot $BackupRoot)
    $results = [System.Collections.Generic.List[object]]::new()
    if ($DeviceName.Count -eq 0) {
        foreach ($folder in $folders) { $results.Add((Get-PSCatToolsFolderAudit -Folder $folder -StaleDays $StaleDays -NowUtc $NowUtc)) }
        return $results.ToArray()
    }
    foreach ($name in $DeviceName) {
        $own = @($folders | Where-Object { [string]$_.Device -ieq $name })
        $current = @($own | Where-Object { ([string]$_.RenamedTo).Length -eq 0 })
        if ($current.Count -gt 0) { $own = $current }
        # The folder that was backed up most recently is the switch's current one.
        $chosen = @($own | Sort-Object -Property @{ Expression = { if ($null -ne $_.LastCheckUtc) { [datetime]$_.LastCheckUtc } elseif ($null -ne $_.StoredUtc) { [datetime]$_.StoredUtc } else { [datetime]::MinValue } }; Descending = $true } | Select-Object -First 1)
        if ($chosen.Count -eq 0) {
            $results.Add([pscustomobject]@{ Device = $name; Folder = ''; RenamedTo = ''; HasConfig = $false; LastCheckUtc = $null; StoredUtc = $null; AgeDays = $null; Overdue = $false; Header = (Get-PSCatToolsConfigHeader -Text ''); Unsaved = [pscustomobject]@{ State = 'NotKnown'; OnlyRunning = @(); OnlyStartup = @() }; Secrets = @(); Findings = @() })
            continue
        }
        $audit = Get-PSCatToolsFolderAudit -Folder $chosen[0] -StaleDays $StaleDays -NowUtc $NowUtc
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
        [AllowEmptyCollection()][string[]]$DeviceName = @()
    )
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    $expression = if ($Regex) { $Pattern } else { [regex]::Escape($Pattern) }
    $matcher = [regex]::new($expression, $options, [timespan]::FromSeconds(2))
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($folder in @(Get-PSCatToolsBackupFolder -BackupRoot $BackupRoot)) {
        if (($DeviceName.Count -gt 0) -and (@($DeviceName | Where-Object { ([string]$folder.Device -like $_) -or ([string]$folder.Folder -like $_) }).Count -eq 0)) { continue }
        $files = [System.Collections.Generic.List[object]]::new()
        if (([string]$folder.RunningPath).Length -gt 0) { $files.Add(@('running', [string]$folder.RunningPath)) }
        if ($IncludeStartup -and (([string]$folder.StartupPath).Length -gt 0)) { $files.Add(@('startup', [string]$folder.StartupPath)) }
        foreach ($file in $files) {
            foreach ($entry in @(ConvertTo-PSCatToolsConfigLine -Text ([System.IO.File]::ReadAllText([string]$file[1], $utf8)))) {
                if (-not $matcher.IsMatch([string]$entry.Text)) { continue }
                $hits.Add([pscustomobject]@{ Device = [string]$folder.Device; Folder = [string]$folder.Folder; File = [string]$file[0]; Number = [int]$entry.Number; Section = (Hide-PSCatToolsConfigSecret -Text ([string]$entry.Parent)); Text = (Hide-PSCatToolsConfigSecret -Text ([string]$entry.Text) -Section ([string]$entry.Parent)) })
            }
        }
    }
    return $hits.ToArray()
}

#endregion Saved-config audit

Export-ModuleMember -Function Expand-PSCatToolsPath, Test-PSCatToolsUnsetVariable, Get-PSCatToolsTextProblem, Test-PSCatToolsPlaceholder, Resolve-PSCatToolsDataPath, Get-PSCatToolsDataPath,
    ConvertTo-PSCatToolsConfigLine, Test-PSCatToolsPanosConfig, Get-PSCatToolsPanosFileCheck, Get-PSCatToolsSecretStorage, Get-PSCatToolsConfigSecret, Hide-PSCatToolsConfigSecret, Get-PSCatToolsConfigHeader,
    Compare-PSCatToolsSavedConfig, Get-PSCatToolsConfigFinding, Get-PSCatToolsBackupFolder, Get-PSCatToolsFolderAudit, Get-PSCatToolsFleetAudit, Find-PSCatToolsConfigText
