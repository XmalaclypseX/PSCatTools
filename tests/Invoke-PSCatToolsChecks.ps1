#Requires -Version 7.6
<#
.SYNOPSIS
    Invoke-PSCatToolsChecks - READ-ONLY checks of the PSCatTools scripts: parse, PSScriptAnalyzer, SHA256SUMS.txt and the
    Pester unit tests. This is what the GitHub workflow runs on every push; you can run it by hand as well.

.DESCRIPTION
    Nothing is installed, created or changed outside Pester's own temporary test folder, and no switch is contacted.
      1. Parse    every *.ps1 and *.psm1 in the src folder (and the tests) with the PowerShell parser.
      2. Lint     PSScriptAnalyzer with the default rules. An Error-severity finding fails the check; warnings are counted.
      3. Sums     every script and module in the src folder, and every platform file in src/platforms, must be listed in
                  src/SHA256SUMS.txt with a matching hash.
      4. Tests    the Pester tests in this folder. On Windows the tests tagged LinuxPaths are left out: they were written
                  with Linux-style paths and have been run on Linux only.
    It needs the modules PSScriptAnalyzer and Pester (5.5 or later); a missing module fails that step with a message.

.PARAMETER SkipAnalyzer
    Leave out step 2.
.PARAMETER SkipTests
    Leave out step 4.

.NOTES
    Tested floor : PowerShell 7.6, PSScriptAnalyzer 1.25.0, Pester 6.3.0, on Linux. Not run on Windows by its author.
    Cmdlets used : Get-ChildItem, Get-FileHash, Get-Module, Import-Module, Invoke-ScriptAnalyzer, New-PesterConfiguration,
                   Invoke-Pester, Where-Object, ForEach-Object, Sort-Object, Group-Object, Write-Host.
    Exit codes   : 0 = every step passed | 1 = at least one step failed.
    Expected     : four lines starting PASS, then 'RESULT: all checks passed'.
#>
[CmdletBinding()]
param(
    [switch]$SkipAnalyzer,
    [switch]$SkipTests
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($PSScriptRoot, '..', 'src'))
$failed = 0
$toolFiles = @(Get-ChildItem -LiteralPath $root -File | Where-Object { $_.Extension -in @('.ps1', '.psm1') } | Sort-Object -Property Name)
$testFiles = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.ps1' | Sort-Object -Property Name)
$platformFolder = [System.IO.Path]::Combine($root, 'platforms')
$platformFiles = @()
if ([System.IO.Directory]::Exists($platformFolder)) { $platformFiles = @(Get-ChildItem -LiteralPath $platformFolder -File -Filter '*.json' | Sort-Object -Property Name) }
Write-Host "PSCatTools checks in $root (PowerShell $($PSVersionTable.PSVersion), $([System.Runtime.InteropServices.RuntimeInformation]::OSDescription))"
if ($toolFiles.Count -eq 0) { Write-Host "FAIL  no script found in $root"; exit 1 }

# 1. Parse
$parseProblems = 0
foreach ($file in @($toolFiles) + @($testFiles)) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    foreach ($problem in @($errors)) {
        $parseProblems++
        Write-Host ("      {0} line {1}: {2}" -f $file.Name, $problem.Extent.StartLineNumber, $problem.Message)
    }
}
if ($parseProblems -gt 0) { $failed++; Write-Host "FAIL  parse: $parseProblems error(s)" }
else { Write-Host "PASS  parse: $($toolFiles.Count + $testFiles.Count) file(s)" }

# 2. Lint
if ($SkipAnalyzer) { Write-Host 'SKIP  lint (-SkipAnalyzer)' }
elseif (-not (Get-Module -ListAvailable -Name 'PSScriptAnalyzer')) { $failed++; Write-Host 'FAIL  lint: the module PSScriptAnalyzer is not installed' }
else {
    Import-Module -Name 'PSScriptAnalyzer' -ErrorAction Stop
    $findings = [System.Collections.Generic.List[object]]::new()
    foreach ($file in $toolFiles) {
        # Explicit settings, so a settings file lying next to the scripts cannot switch rules off. The path is escaped
        # because -Path treats [ ] * ? as wildcards.
        foreach ($finding in @(Invoke-ScriptAnalyzer -Path ([System.Management.Automation.WildcardPattern]::Escape($file.FullName)) -Settings @{ IncludeDefaultRules = $true })) { $findings.Add($finding) }
    }
    $errorFindings = @($findings | Where-Object { [string]$_.Severity -in @('Error', 'ParseError') })
    foreach ($finding in $errorFindings) { Write-Host ("      {0} line {1} {2}: {3}" -f $finding.ScriptName, $finding.Line, $finding.RuleName, $finding.Message) }
    $counts = (@($findings | Group-Object -Property Severity | Sort-Object -Property Name | ForEach-Object { '{0} {1}' -f $_.Count, $_.Name }) -join ', ')
    if ($counts.Length -eq 0) { $counts = 'no findings' }
    if ($errorFindings.Count -gt 0) { $failed++; Write-Host "FAIL  lint: $($errorFindings.Count) Error finding(s) ($counts; PSScriptAnalyzer $((Get-Module PSScriptAnalyzer).Version))" }
    else { Write-Host "PASS  lint: no Error finding ($counts; PSScriptAnalyzer $((Get-Module PSScriptAnalyzer).Version))" }
}

# 3. Sums
$sumsPath = [System.IO.Path]::Combine($root, 'SHA256SUMS.txt')
$sumProblems = [System.Collections.Generic.List[string]]::new()
if (-not [System.IO.File]::Exists($sumsPath)) { $sumProblems.Add('SHA256SUMS.txt is missing') }
else {
    $listed = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($sumsPath)) {
        $match = [regex]::Match($line, '^\s*([0-9A-Fa-f]{64})\s+\*?(\S+)\s*$')
        if ($match.Success) { $listed[$match.Groups[2].Value] = $match.Groups[1].Value }
    }
    # a script is listed by its name, a platform file as platforms/<name>.json
    $expected = [ordered]@{}
    foreach ($file in $toolFiles) { $expected[$file.Name] = $file.FullName }
    foreach ($file in $platformFiles) { $expected['platforms/' + $file.Name] = $file.FullName }
    foreach ($name in @($expected.Keys)) {
        if (-not $listed.ContainsKey($name)) { $sumProblems.Add("$name is not listed"); continue }
        if ((Get-FileHash -LiteralPath ([string]$expected[$name]) -Algorithm SHA256).Hash -ine [string]$listed[$name]) { $sumProblems.Add("$name does not match") }
    }
    # the other direction: a file that the list names and that is no longer there
    foreach ($name in @($listed.Keys | Sort-Object)) {
        if (-not $expected.Contains($name)) { $sumProblems.Add("$name is listed but the file is missing") }
    }
}
if ($sumProblems.Count -gt 0) {
    $failed++
    Write-Host "FAIL  sums: $($sumProblems -join '; ')"
    Write-Host '      A script or a platform file was changed after SHA256SUMS.txt was made. If the change is intended, make the file again in the'
    Write-Host '      tool folder (this overwrites SHA256SUMS.txt) and commit it:'
    Write-Host "      @(Get-ChildItem -File | Where-Object Extension -in '.ps1','.psm1' | Sort-Object Name | ForEach-Object { '{0}  {1}' -f (Get-FileHash -LiteralPath `$_.FullName -Algorithm SHA256).Hash, `$_.Name }) + @(Get-ChildItem -LiteralPath platforms -File -Filter '*.json' | Sort-Object Name | ForEach-Object { '{0}  platforms/{1}' -f (Get-FileHash -LiteralPath `$_.FullName -Algorithm SHA256).Hash, `$_.Name }) | Set-Content -LiteralPath SHA256SUMS.txt -Encoding utf8NoBOM"
}
else { Write-Host "PASS  sums: $($toolFiles.Count + $platformFiles.Count) file(s) match SHA256SUMS.txt" }

# 4. Tests
if ($SkipTests) { Write-Host 'SKIP  tests (-SkipTests)' }
elseif (-not (Get-Module -ListAvailable -Name 'Pester' | Where-Object { $_.Version -ge [version]'5.5.0' })) { $failed++; Write-Host 'FAIL  tests: Pester 5.5 or later is not installed' }
else {
    Import-Module -Name 'Pester' -MinimumVersion '5.5.0' -ErrorAction Stop
    $configuration = New-PesterConfiguration
    $configuration.Run.Path = $PSScriptRoot
    $configuration.Run.PassThru = $true
    $configuration.Output.Verbosity = 'Normal'
    if ($IsWindows) { $configuration.Filter.ExcludeTag = @('LinuxPaths') }
    $result = Invoke-Pester -Configuration $configuration
    $summary = "$($result.PassedCount) passed, $($result.FailedCount) failed, $($result.SkippedCount) skipped, $($result.NotRunCount) not run (Pester $((Get-Module Pester).Version))"
    if (($result.Result -ne 'Passed') -or ($result.PassedCount -eq 0) -or ($result.FailedContainersCount -gt 0)) { $failed++; Write-Host "FAIL  tests: $summary" }
    else { Write-Host "PASS  tests: $summary" }
}

Write-Host ''
if ($failed -gt 0) { Write-Host "RESULT: $failed step(s) failed"; exit 1 }
Write-Host 'RESULT: all checks passed'
exit 0
