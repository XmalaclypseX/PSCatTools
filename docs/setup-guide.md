# Invoke-PSCatToolsReadOnly — architecture, guardrails, setup plan

Audience: the administrator who sets the tool up and answers for it. Every claim below carries a label that says how far it was confirmed: `[Fact — source]` (confirmed by the named source; `Linux test` means it was observed when the author ran this package on Linux, `internal` means it follows from this package's own code), `[Inference]` (reasoned from facts), `[Hypothesis]` (untested) or `[Unverified]` (not confirmed).
Version 1.1.1. Tested floor: PowerShell 7.6+ and Posh-SSH 4.0+.

**Execution status.** `[Fact — Linux test]` This release was parsed with the PowerShell 7.6 parser, linted with PSScriptAnalyzer, unit-tested with Pester and run end to end against simulated SSH devices, all on Linux. `[Fact — author's test]` On Windows (PowerShell 7.7) the author of the tool ran release 1.0.0 in full: the setup, the menu, and backups and every sample job on three Cisco switches (`Cisco.IOS` profile) and one standalone PAN-OS firewall. Release 1.1.0 was run there in part: the setup, the menu and a backup of the firewall. This release, 1.1.1, was run there with the settings and device list of the 1.1.0 copy: the parse and hash checks, the offline pre-flight, the prerequisites check, one run of every sample job on the same three switches and the firewall, and in the menu the clearing of the window, the vault check (`V`, `1`) and a rehearsal of the vault reset (`V`, `2` with `-WhatIf`). `[Fact — GitHub]` For 1.0.0 the workflow passed on a Windows and a Linux runner. `[Unverified]` Not run on Windows for this release: the first-time setup, `-KeepScreen`, the vault reset for real, a platform file of your own, PSScriptAnalyzer and the unit tests. The workflow has not run for a release after 1.0.0. The other Windows-only scripts (folder permissions, saved vault password, scheduled task) were parsed and linted only. `CHANGELOG.md` lists what was checked. The [user guide](user-guide.md) is the guide for day-to-day use; this file is the background.

## 1. Package contents

| File | Purpose |
|---|---|
| `Invoke-PSCatToolsReadOnly.ps1` | The tool (single file, `#region` blocks 01–16) |
| `Manage-PSCatToolsDevices.ps1` | The menu: device list, host-key trust, zip export, data folders, and the read-only views of the last run and the saved configs |
| `settings.json`, `inventory.json`, `activities.json` | Sample config: `<ALL_CAPS>` placeholders, three empty groups and no device (the setup adds the first one) |
| `Setup-PSCatTools.ps1` | Phase 2 CHANGE, run first: checks the three modules and installs the missing ones after two questions; logs next to itself; supports `-WhatIf` |
| `Initialize-PSCatTools.ps1` | Phase 2 CHANGE, started by the menu on a copy that is not set up: vault, login, data folders, placeholders; logs next to itself; supports `-WhatIf` |
| `Get-PSCatToolsBackupRootAcl.ps1`, `Protect-PSCatToolsBackupRoot.ps1` | Folder permissions: read-only report, and the CHANGE script (dry run unless `-Apply`) |
| `Get-PSCatToolsPrereqs.ps1` | Phase 1 DISCOVERY, strictly read-only; uses its own folder, or `-ConfigPath` |
| `PSCatTools.Common.psm1` | Shared read-only module (path expansion, saved-config audit, the loader for platform files); loaded by every script; covered by `SHA256SUMS.txt` |
| `platforms\*.json` | One file per device type that comes with the tool; covered by `SHA256SUMS.txt` (a file in that folder that the list does not name is not used) |
| `Test-PSCatToolsPlatform.ps1` | Offline check of a platform file, and replay of a saved session against a simulated device; covered by `SHA256SUMS.txt` |
| `Get-PSCatToolsConfigAudit.ps1` | Read-only, offline audit of saved configs: unsaved changes, secrets (values hidden), weak settings, backup age, text search |
| `Get-PSCatToolsNightlyTask.ps1` | Unattended run, phase 1 DISCOVERY and phase 3 VERIFY (read-only) |
| `Save-PSCatToolsVaultPassword.ps1`, `Register-PSCatToolsNightlyTask.ps1` | Unattended run, phase 2 CHANGE (each supports `-WhatIf`) |
| `tests/` (repository) | Pester unit tests, `Invoke-PSCatToolsChecks.ps1` and the SSH simulator (`tests/fake-switch`, described in [simulated-switch.md](simulated-switch.md)). The GitHub workflow that runs the checks is `.github/workflows/checks.yml` |

## 2. Guardrail model (defense in depth)

1. **No write code paths.** No config push, no `write memory`, no password rotation, no uploads. `[Fact — internal]`
2. **Gate before every transmit.** `Test-ReadOnlyCommand` runs before the only two ShellStream write sites (`Send-ShellLine`, `Send-EnableSecret`). A failed check records `BlockedByReadOnlyPolicy` and the command is never sent.
3. **Allowlist, default deny.** Accepts only `show …` (literal `show`), `terminal length 0`, `exit`, `logout`, `enable` (IOS/IOS-XE only, only when `Security.AllowEnableForReadOnlyBackup` is true), and `set cli pager off` (exactly that text, case-sensitive, and only for a `PaloAlto.PANOS` device; every other `set` is refused on every platform).
4. **Denylist on verb tokens**, not on arguments: `show running-config` must pass although `conf` is on the list. Pipes: only full-word modifiers from an allowlist; `redirect|tee|append|sscp|perl|python` and any word that abbreviates a dangerous modifier are refused, including inside quotes, groups and brackets and after skipped punctuation. Refused characters: `; ? > < & `` ` `` $(`, CR/LF, control and non-ASCII characters, and a backslash before `"`, `(` or `[`. Refused arguments: `to-file` and every abbreviation of it from `to-` up (e.g. `show logging process btman to-file bootflash:x` writes a file on the device), the bare tokens `t` and `to` in the command part before the first pipe (shorter abbreviations of `to-file` on parsers that accept any unique prefix; `[Unverified]` whether IOS-XE accepts them, refused anyway), the argument `clear` and every abbreviation of it (`c`, `cl`, `cle`, `clea`) in that same part, because some show commands reset the counters they show when it is given (`[Unverified]` example from Cisco usage: `show platform hardware qfp active statistics drop clear`; `show clock` is one word and stays allowed), and URL-style `tftp:`/`ftp:`/`scp:`/`sftp:`/`http:`/`https:` arguments. A pipe word is judged by its leading letters, so `redir'`, `redir.` and `redir,` count as `redir`. `Device.CLI.ReadOnlyCommands` additionally accepts literal `show` commands only (`CliShowOnly`).
5. **Prompt tripwire**, default `\((?:conf|cfg|ca|dhcp|vlan)[^)]*\)#`, evaluated after every read on the line the device waits at (the text after the last line feed; when only empty lines follow a line that is a prompt as a whole, that prompt is the line, so a configuration prompt followed by an empty line still counts) **and on any data pending before every write**, with the echoed command stripped first. The built-in pattern always applies: `Security.ConfigModePromptPattern` is added to it and cannot replace or weaken it. A configured pattern is sample-tested at load the way it is applied, tied to the end of the line (a warning when it misses `sw(config)#`, `sw(config-if)#` or `sw(cfg-crypto-trustpoint)#`, an error when it matches `sw#` or `sw>`). On a hit the session is aborted and nothing further is sent. The device deadline is also checked before every write.
6. **`exit` only after a clean run, fail-closed.** `SkipExit` starts `true` and is cleared only after the session opened cleanly and every activity finished without a fatal abort. It is never typed after a pager, timeout, tripwire, policy abort, a failed session open, Ctrl+C or any unexpected exception (a stuck `--More--` or `Password:` prompt would interpret the keystrokes); the channel is disposed instead.
7. **Startup self-test** runs on every invocation (including `-ValidateOnly`); exit 3 if any must-block command is allowed.
8. **settings.json can only add** block patterns (`Security.AdditionalBlockedCommandPatterns`). The allow and block lists are fixed in code; attempts to override them in a profile are rejected.
9. **Enable secret path.** The configured enable command is validated against the gate **before** it is sent (rule must be exactly `Allow:enable`). The enable secret is typed only after that command produced a `Password:` prompt, and only when the stored value is one line of printable ASCII: a value with a line break, a control character or a non-ASCII character is not sent (it would not pass the gate, and a line break in it would start a second line). A rejected secret (re-prompt) is classified Authentication and no second attempt is made. If the device goes straight to a `#` prompt without asking (AAA enable method `none`), that counts as success and no secret is sent; a `>` prompt without a password prompt is an Authentication failure.
10. **Profile role validation.** Profile values are validated when the configuration loads: paging must be `terminal length 0` (on `PaloAlto.PANOS`: `set cli pager off`), enable `enable`, exit `exit` or `logout`, running/startup config and every `ReportCommands` entry a literal `show` command. Unknown keys in a profile override are rejected, so a typo cannot silently fall back to a default.
11. **Platform files add data, never permission (release 1.1).** A device type is described by one JSON file (`platforms\*.json`, and your own in `platforms.local`; see [platform-guide.md](platform-guide.md)). The gate takes the platform's checked values instead of a platform name; its lists and the order of its checks are as before. For a file of your own: only the `show` commands it lists are allowed unless it sets `AllowAnyShow` (rule `NotListedForPlatform`); an exact extra command that does not start with `show` is allowed only when it starts with one of the read verbs in the tool's own list (`display`, `get`, `list`; else `ExtraVerbNotKnown`) names no file or other host (else `DeniedExtraArgument`) and no word of it is on the list for extra commands (rule `Allow:Platform`, else `DeniedExtraVerb`); its paging command must be one of the two in the tool's own list; its configuration-mode pattern and secret patterns are added to the built-in ones. A file of your own is used only after an approval in the menu, recorded as its SHA-256 hash in `settings.json`, and a device on a file that is not approved, was changed or is not valid is never contacted (`PlatformNotApproved`, `PlatformInvalid`) while all others run. The tool cannot know what `display`, `get` or `list` followed by other words does on a given device: the approval, by a person who read the commands, and the device-side restriction below are what the tool relies on there. `[Fact — internal]` for what the code does; whether a listed extra command is harmless on a given device is `[Unverified]` by construction.
12. **Device-side enforcement (section 3) is the control that survives a bug in this script.** The client-side gate is not a substitute for it. `[Inference]`

## 3. Device-side enforcement (do this; it is the real boundary)

**IOS / IOS-XE.**
- `[Fact — Cisco IOS-XE 16 Role-Based CLI Access doc]` A restricted CLI view is built with `parser view <name>`, a view `secret`, and `commands exec include <command>` lines. It requires `aaa new-model`; maximum 15 views. The view must also permit `terminal length` and `exit` or the session setup fails. For an ordinary (non-root) view the binding is the AAA attribute `cli-view-name`.
- `[Unverified]` Binding a *local* username to a view. Prefer TACACS+ (below) so the question does not arise.
- `[Unverified]` TACACS+ command authorization alternative: authorize `show`, `terminal length 0`, `exit`, `logout` for the backup account and deny everything else, including `configure`, `write`, `copy`, `reload`, `enable` if you do not use it. Confirm `show running-config` is permitted for that account.
- `[Unverified]` On IOS, `show running-config` normally needs privilege 15 (or the command re-leveled). That is why `AllowEnableForReadOnlyBackup` exists; keep it `false` unless a device needs it, and bind the account to a view/TACACS profile instead.

**PAN-OS.**
- The tool stays in operational mode and never sends `configure`. On PAN-OS any prompt ending in `#` is configuration mode; the tripwire treats it so in code, in addition to `Security.ConfigModePromptPattern`.
- `[Unverified]` A read-only administrator role should be enough for `show config running`; this was not checked against a firewall. Use the least privileged role that can run it.

**NX-OS.**
- `[Fact — Cisco NX-OS 10.4 RBAC chapter]` The built-in `network-operator` role cannot run `show running-config` or `show startup-config`, so a **custom role** is required (`role name <NAME>`, then `rule <N> permit command <…>` lines, including the two config-show commands).
- `[Fact — Cisco NX-OS 10.4 RBAC chapter]` `configure terminal` is always permitted and is not governed by role rules. On NX-OS the client-side gate and the prompt tripwire are therefore the primary guard against config mode; RBAC still limits what an attacker could do once in config mode. `[Inference]`
- NX-OS has no `enable`; the script never uses it there.

Device-side change commands are **not** part of this repository: they are network changes that depend on your AAA design. Take the output of the discovery below as the before-snapshot, make the change under your own change control, and run the same discovery again to verify.

**Read-only device discovery** (type on one device per OS; output goes in your before-snapshot):

```
IOS / IOS-XE:  show running-config | include ^aaa
               show running-config | include ^parser view
               show running-config | include ^tacacs
               show privilege
               show parser view all
NX-OS:         show role
               show user-account
               show running-config | include ^aaa
               show running-config | include ^role
               show cli syntax roles
```

`CLI.DeviceAuthDiscovery` in the sample `activities.json` runs a similar list through the tool: it adds the TACACS+ and RADIUS lines, and leaves out `show cli syntax roles` and, since 1.0.1, `show users` (on some switches that command takes close to a minute). `[Fact — internal]` It deliberately omits `username` lines so no password hashes are collected.

## 4. Phases

| Phase | What it is done with | Content |
|---|---|---|
| 1 DISCOVERY (read-only) | `Get-PSCatToolsPrereqs.ps1`, `-ValidateOnly`, the blocked-command test in section 5, the device discovery above, `Get-PSCatToolsBackupRootAcl.ps1`, `Get-PSCatToolsNightlyTask.ps1` | The before-snapshot: modules, vault, config files, folders and their permissions, scheduled task, device-side AAA |
| 2 CHANGE | `Setup-PSCatTools.ps1` and `Initialize-PSCatTools.ps1`; `T` in the menu; `Protect-PSCatToolsBackupRoot.ps1`; `Save-PSCatToolsVaultPassword.ps1` and `Register-PSCatToolsNightlyTask.ps1` | Module install, vault and saved login, data folders, placeholders in the config files; host-key onboarding (`hosts.json`); folder ACLs; unattended run. Not in this package: MailKit DLLs for e-mail alerts, device-side RBAC |
| 3 VERIFY (read-only) | The phase 1 scripts again; `D` in the menu; `Get-PSCatToolsNightlyTask.ps1 -TestUnlock` | Compare with the before-snapshot |

Every script that changes something says so in its first lines (`CHANGE ACTION`), and shows its plan first: `-WhatIf` for setup, the saved vault password and the scheduled task, a dry run unless `-Apply` for the folder permissions. The menu asks before every write.

The first real run of the tool makes no device change, but it creates folders and files under `BackupRoot`, `OutputRoot` and `LogRoot`, and `-TrustNewHostKeys` writes `hosts.json`.

## 5. Phase 1 commands (all read-only)

Assumption: current directory is the folder holding the scripts and JSON files.

Discovery. The script uses its own folder; give `-ConfigPath` if the JSON files are elsewhere:

```powershell
pwsh -NoProfile -File .\Get-PSCatToolsPrereqs.ps1
```

Pass/fail criteria are in the script header. Keep the whole table as the before-snapshot. The discovery script checks that the files parse and that names, booleans and references are sane; it does **not** run the full schema validation (unknown keys, numeric ranges, tripwire pattern, profile role checks). Those run in the `-ValidateOnly` pre-flight below, so a configuration can pass discovery and still be rejected there.

Blocked-command test. Each line below asks the tool, offline, whether it would send one command that must never be sent. Expected: exit code 2 for every line, nothing connects, no secret is read and nothing is written. The test needs at least one device on the list (after the setup): with the list as it is shipped, empty, every line ends with exit code 3 and the message that `inventory.json` has no enabled device.

```powershell
$mustBlock = 'configure terminal', 'conf t', 'write memory', 'copy running-config startup-config', 'reload', 'no shutdown', 'delete flash:x', 'show running-config | redirect flash:x', 'show running-config | redir flash:x', 'show version; reload', 'sh run', 'enable', 'python', 'show platform hardware qfp active statistics drop clear'
foreach ($command in $mustBlock) {
    pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -Command $command -ValidateOnly | Out-Null
    '{0,-45} exit code {1}' -f $command, $LASTEXITCODE
}
```

The same question for a command that is allowed. Expected exit code 0:

```powershell
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -Command 'show version' -ValidateOnly | Out-Null
"exit code: $LASTEXITCODE"
```

Pre-flight your real activities offline (placeholders tolerated, no network, no secrets, no files). Expected exit code 0:

```powershell
$CfgDir = [string]<REPLACE_CONFIG_DIR>
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName '*' -ConfigPath $CfgDir -ValidateOnly
"exit code: $LASTEXITCODE"
```

`[Fact — Linux test]` With the sample configuration of this repository and one made-up device added to `inventory.json`, on Linux, all fourteen lines returned exit code 2, the allowed command returned 0, and no file was created in the tool folder. With the list empty, as shipped, every line returned 3. The tool also runs its own must-block list at every start (section 2, item 7).

## 6. Interface

`-ActivityName` (wildcards; optional, every activity runs when it is left out), `-Command`, `-VaultPasswordFile`, `-RetryFailed`, `-RequireIntegrity`, `-DeviceFilter`, `-GroupFilter`, `-ConfigPath` (a directory holding the three JSON files; default `$PSScriptRoot`), `-ThrottleLimit` (1–64), `-TrustNewHostKeys`, `-UseNewRunspace`, `-PassThru`, `-ValidateOnly`, `-WhatIf`, `-Confirm`, `-Verbose`.

`-ConfigPath` is resolved once against the PowerShell location (not the process working directory) and must resolve to an existing folder.

Exit codes: 0 all succeeded, 1 at least one Failed and nothing blocked, 2 at least one BlockedByReadOnlyPolicy (**takes precedence over 1**), 3 fatal (config invalid, self-test failed, prerequisite missing, nothing to run). The exit code is fixed from the per-device results **before** prune, report and alert run; failures in those three steps are logged, printed as `WARNING` and counted in the closing line, but never change the exit code.

`-WhatIf`/`-Confirm` affect **only** archive pruning (`Invoke-ArchivePrune`, `SupportsShouldProcess`). All other writers are local and unconditional by design. Pruning deletes only `(running|startup)-config_<yyyyMMdd-HHmmss>.(txt|diff)` directly inside `<BackupRoot>\<Device>\Archive`, ranks only snapshots that have a `.txt`, never deletes the newest, skips an Archive path that contains a reparse point, and records (rather than aborts on) a failed delete. `[Fact — internal]`

## 7. Design decisions you should know about

1. Denylist is anchored to verb tokens (see 2.4); a denylist matched against the whole line would block `show running-config`.
2. Added `-ValidateOnly` and a static pre-flight before any connection; blocked activities never connect.
3. `-ConfigPath` is a directory, not a file.
4. The enable secret goes through a separate narrow `Send-EnableSecret` path (second write site), only after a gate-approved `enable` and a `Password:` prompt, never logged.
5. `-TrustNewHostKeys` forces throttle 1. `[Hypothesis]` concurrent `hosts.json` writes are unsafe; test by onboarding two hosts at once on a scratch account.
6. Alert triggers count Changed, Failed and Blocked, plus failures still outstanding from earlier runs and backups older than `Report.StaleBackupDays`; `FirstBackup` does not alert.
7. HTML report masks secret-looking diff lines (`Report.RedactSecretsInReport`, default true). Stored `.diff` and config files are raw and contain secrets: ACL them like credentials.
8. Alert transport: MailKit with `StartTls` or `SslOnConnect` only; certificate validation is never disabled; webhook must be https with the URL held as a secret.
9. Names (device, group, activity) are case-sensitive ASCII `[A-Za-z0-9._-]`, start alphanumeric, no trailing `.`, no Windows reserved device names (`CON`, `NUL`, `COM1`…), max 64, no duplicates.
10. JSON files are rejected when two keys differ only by case (lookups are case-insensitive, so the file would be ambiguous). `Enabled`, `IncludeStartupConfig`, `SupportsEnable`, `Security.AllowEnableForReadOnlyBackup`, `Report.RedactSecretsInReport` and the Smtp/Webhook `Enabled`/`AttachHtmlReport` flags must be real JSON booleans: the string `"false"` is an error, not `true`.
11. `Paths.BackupRoot/OutputRoot/LogRoot` must be fully qualified after any `%NAME%` in them has been replaced (item 20); `Diff.MaxEditDistance` is capped at 3000 (the Myers trace is kept in memory).
12. A run in which no selected activity targets any selected enabled device exits 3 instead of reporting an empty success.
13. `settings.json` keys are validated against the built-in schema: an unknown key (top level, any section, Alerting.Smtp/Webhook) or an unknown `Profiles.<vendor>` name is an error, because a misspelled `Security.AdditionalBlockedCommandPatterns` would otherwise silently fall back to the default. `Alerting.Smtp.Port` is 1-65535; the SMTP/webhook timeouts are 1-600 seconds.
14. A first backup is `FirstBackup`, not a change: it does not count as Changed and does not trigger the default `OnChangeOrError` alert.
15. `-PassThru` output carries the same masked diff text as the report and e-mail (unless `Report.RedactSecretsInReport` is false). Stored `.diff` and config files stay raw.
16. When the edit distance exceeds `Diff.MaxEditDistance` the stored diff degrades to remove-all/add-all and the activity message says `Diff truncated`.
17. Lockout guard (login gate). Every device starts in one parallel run and only the login step is gated. A saved login that several devices share may be in flight on at most (`Security.AuthFailureLimit` minus the refusals so far) devices until one device has accepted it; from then on all log in at once (default limit 2, 0 = off, 0-50). Once that many devices have refused it and none has accepted it, no further login is sent with it and the remaining devices report `LoginSkipped`. Devices take their turn by rank, inventory order within a rank: 0 = has a backup folder of its own and no outstanding failure, 1 = no outstanding failure and no backup folder yet, 2 = an outstanding failure that is not a refused login (a device that was only skipped by the guard, or whose run was cut short, does not count as failed), 3 = its login was refused in an earlier run. A device that gives no answer holds its place until its connection attempt ends (`Throttle.ConnectTimeoutSeconds`). The guard counts devices, not sign-in methods. A `LoginSkipped` result never replaces an outstanding `Authentication` entry, and `-RetryFailed` leaves a device that is listed with `Authentication` alone for every activity. `[Fact — Linux test]` With a wrong saved login on 30 simulated switches, 2 switches received a login (limit 2) and the other 28 reported `LoginSkipped`; the same 2 when the first 8 gave no answer; a unit test replays random orders of events and checks that refusals plus logins in flight never exceed the limit. `[Inference]` The bound holds because a switch may start its login only while fewer than (limit - refusals) switches ahead of it in the queue are still at their login step, and a refusal is recorded before the switch leaves that step.
18. Folder ownership. `<BackupRoot>\<hostname>\owner.json` binds a folder to one inventory device (name, address, port). The same name at any address, or the same address and port under any name, keeps the folder. Another device is refused with `FolderCollision` while the owner record is active and takes the folder over once the record carries `RenamedTo`. A refused device has its own active folder marked `RenamedTo`, which lets two devices that swapped hostnames settle over two runs. When a device reports a new hostname, the target folder's `Current` files are overwritten with those of the device's own newest folder (same name, address and port), then its other folders are marked, then the owner record is written; a run that dies in between repeats the steps. An overwritten `Current` file still has its dated copy in that folder's `Archive`. An owner file that cannot be read fails closed. The decision runs under one process-wide gate and includes the in-run claim; a device that is refused does not take that claim, so the rightful owner later in the same run is not refused in its place. In a folder the device claims or returns to, an existing `Current` file is never replaced by an older one. What the first backup is compared with (`SeededFrom` or `BaselineFrom` in the owner record) is kept until a running-config has been saved in the folder, so the note in the result survives a session that fails first. A folder whose record still carries `BaselineFrom` holds another device's backup and is never used as a seed source. Not recognised as a rename: a hostname change that comes together with a new address or a new inventory name (the old folder then stays active until its owner file is deleted).
19. `status.json` is written three times: `State = Running` with the `Planned` items before the first session, then `Finished`, or `Fatal` from the fatal handler. Failures of earlier runs whose device and activity were not run this time are carried over (`CarriedOver`, original `RunId`). A `Running` file found at start is resolved from `Logs\partial\`: items without a record become `Interrupted`, except that an item with an earlier failure keeps that failure's category, so an authentication failure never becomes retryable this way. A fatal stop after the marker is resolved the same way before `Fatal` is written. An unreadable `status.json` is copied to `status.unreadable-<stamp>.json` before it is replaced. Policy-blocked items of a run that ends in a fatal error are not listed; the next run reports them again.
20. Data folders. A `Paths` value may contain `%NAME%`; it is replaced with `[System.Environment]::ExpandEnvironmentVariables` when settings are loaded, and the expanded path is what every later step uses. `[Fact — Microsoft Learn, Environment.ExpandEnvironmentVariables]` A variable that is not set is left in place by .NET, which the tool reports as a validation error (exit 3). Any `%...%` pair left after expansion counts as a variable that is not set, so a folder whose name contains a pair of percent signs is refused. `settings.json` must still name the three folders (the built-in values are the `<..._PATH>` placeholders); `Setup-PSCatTools.ps1` and the menu write the `%LOCALAPPDATA%\PSCatTools\...` form. Only the percent-sign form is expanded: no `~`, no `$env:`. The run lock, `status.json` and `owner.json` live under the expanded folders, so two accounts that use the per-account form have separate history, and two accounts that share one fixed folder share the lock and the history. The menu's `P` rewrites only the three values in `settings.json`, by position, after a dated copy; it never creates, moves or deletes a folder. It refuses the top of a drive or share, reserved device names, a name ending in a space or dot, and a folder inside the tool's own folder, and it rewrites `settings.json` only when the file is valid UTF-8 (a byte order mark is kept). The prerequisites script and both ACL scripts expand the same way; they act on the folders of the account that runs them.

## 8. Operational notes

- **Posh-SSH 4.0 key exchange.** `[Fact — Posh-SSH 4.0.0 release notes]` 4.0 is built on vanilla SSH.NET 2025.1.0 and drops the Cisco-patched fork, so older IOS releases may fail algorithm negotiation. `Get-SSHAlgorithm -ComputerName <HOST>` (new in 4.0) shows what a device offers (read-only probe; run it manually against one device per OS before any CHANGE).
- **hosts.json.** `[Fact — Posh-SSH 4.0.0 release notes]` 4.0 uses a multi-key `hosts.json` that 3.x cannot read; keep a copy before upgrading. `[Unverified]` location `~/.poshssh/hosts.json`. Known hosts are per Windows account: onboard with the same account that runs the scheduled task.
- **Host keys.** `-ErrorOnUntrusted` is the default; `-AcceptKey` is used only with `-TrustNewHostKeys`. A changed key is a failure, never auto-accepted.
- **MailKit and BouncyCastle.** `[Hypothesis]` MailKit's `BouncyCastle.Cryptography.dll` can conflict with the copy Posh-SSH ships if versions differ and both load into one process. Discovery lists both versions. Test with SMTP alerting disabled first.
- **SecretManagement/SecretStore.** `[Fact — Learn]` 1.1.2 and 1.0.6 are feature-complete and the repos are archived; no further features are planned. Secrets are resolved once in the parent and passed to workers; nothing secret is written to logs.
- **Backups contain secrets** (enable secrets, SNMP communities, hashes). Restrict `BackupRoot` to the service account and admins; encrypt the volume. `[Inference]`
- **Statuses.** Backup: `Changed`, `Unchanged`, `FirstBackup`, `BlockedByReadOnlyPolicy`, `Failed`. CLI/Report: `Succeeded`, `BlockedByReadOnlyPolicy`, `Failed`. Results also carry `ChangeDetected`: a backup whose running-config was saved as Changed but whose startup-config then failed is `Failed` **and** still counted and alerted as a change.
- **Partial results survive an abort.** If a command times out or trips the pager/tripwire part-way through an activity, what was already saved (backup items, files, the CLI output collected so far, the report items so far) is kept and reported; the remaining commands and activities of that device are marked skipped.
- **Webhook.** HTTPS only, redirects refused (`-MaximumRedirection 0`), payload carries no local file paths. The URL is a secret (many webhook URLs carry a token in the path): error messages from the request are scrubbed of it before they are logged or printed.
- **Pending device output.** Before every command the tool inspects every unsolicited output line that arrived since the last read (tripwire and pager checks), then discards it and logs a DEBUG `PendingDataDiscarded` entry.
- **Host-key vs algorithm errors.** `[Unverified]` With `-ErrorOnUntrusted` (the default) SSH.NET may report an untrusted host key as a failed key exchange, which the tool classifies as `Algorithm`; the hint for that category names all three causes (not in `hosts.json` yet: verify the fingerprint and trust it from the menu with `T`; already in `hosts.json` but the fingerprint changed: treat as a changed key, verify out-of-band, then re-trust it from the menu; or no common algorithm: `Get-SSHAlgorithm`). The hint does not recommend `-TrustNewHostKeys`, which accepts any key without checking it (`-AcceptKey`).
- **`Ssh.KeepAliveSeconds` = 0** passes no value, so the Posh-SSH default (10 s) applies; it does not turn keep-alive off.
- **Archive retention.** `ArchiveKeepCount` and `ArchiveKeepDays` are OR-ed: a snapshot is pruned when it is beyond the newest N **or** older than the day limit (0 days switches the age rule off), so an old snapshot goes even when fewer than N exist in total. Ranking uses the timestamp in the file name (UTC), so a clock that steps backwards can make the newest snapshot rank lower; with `ArchiveKeepCount` 1 raise it instead. The newest snapshot with a `.txt` is never deleted.
- **First backups.** The first run for a device creates `Current` and the first archive entry and does not alert; later changes do.
- **Short or error-only backups are not stored.** A capture with fewer than 3 lines, or one whose first non-empty lines match the profile's `CommandErrorPatterns` (which include `Command authorization failed`, `% Unknown command`, `% Access denied`, `startup-config is not present`), is a `Failed` item and never overwrites `Current`. Since 1.0.1 the same holds for an IOS or IOS-XE capture without a `hostname` line (category `Incomplete`): a login without full rights is shown a text of a few lines that finishes with `end`, and that text must not become the stored copy.
- **What is taken off the top of every answer.** The echo of the command (the first of the first three lines that ends with it, and anything in front of it), then every further line that is empty, holds only the prompt, or holds the command again with nothing or only the prompt in front of it. At most ten lines are taken away, all from the top, and it stops at the first line of real output; the command is never looked for further down, because real output can hold the same text (NX-OS prints `!Command: show running-config` in its configuration). The check for a rejected command looks at the first five lines of what is left. A leading empty line of a real answer is therefore no longer in the report files.

## 9. Accepted limitations (known, not fixed)

- Patterns from the settings (additional blocked commands, tripwire, error and ignore patterns) run with a limit of 2 seconds per match. A pattern that exceeds it fails closed: the command is refused, the session ends, the command counts as failed, or the comparison is not finished (the backup job then fails with the word `Pattern`, and nothing is stored).
- The lockout guard counts refused SSH logins. A wrong enable secret is not counted: it is sent once to every device that logs in, which an AAA server may count as failed attempts.
- The per-command timeout is absolute, not inactivity-based, and the receive buffer is unbounded: a very large `show running-config` slower than `Throttle.CommandTimeoutSeconds` fails while data is still flowing; raise the setting. The time of every command is in the log (`CommandTime`); one that takes longer than `Throttle.SlowCommandSeconds` (default 20, 0 = off) is logged as `SlowCommand` and named in a `NOTE:` line at the end of the run.
- A remote close is noticed between reads from the session's connected flag and fails the device as `Network`. `[Inference]` A peer that disappears without closing the connection (power loss, a dropped path) is still found only by the SSH keep-alive or the command timeout.
- IOS-XE profile noise filter hides hex certificate lines (`^\s+[0-9A-Fa-f]{8}(\s…)*$`) from **diffs**; certificate changes will not show as a change. The stored backup file still contains them.
- `Protect-LogText` and `Hide-DiffSecret` are keyword based and best effort (a bare `key` without a recognised keyword, vendor-specific syntaxes). Treat stored `.diff`, backups and logs as sensitive.
- The nested-pipe check refuses a regex alternative that looks like a pipe modifier: `(Gi|Te)` is refused because `Te` abbreviates `tee`; write `Gi1/0/1|Te1/0/1` (digits follow) or two commands. Un-parenthesised alternation after a pipe (`| include up|down`) is split as a second pipe segment and refused: write `| include (up|down)`.
- Vault error text is passed through the log redaction, which also redacts the word after `secret`/`password` in that text (the secret *name* is shown separately as "vault entry 'NAME'").
- The diff engine is O(D squared) in interpreted PowerShell; keep `Diff.MaxEditDistance` at the default 1000 unless you need more (3000 is about 4.5 million loop iterations and tens of MB per worker).
- The parallel pipeline timeout is `batches x Throttle.DeviceTimeoutSeconds + 60`, capped at 2,000,000 s.
- A command whose partially received echo happens to end exactly in a config-style prompt text could trip the tripwire (fails closed).
- Text pasted from the device that matches `CommandErrorPatterns` in the first five non-empty lines is treated as a device error.

## 10. Not verified

`Select-Object -Property *` as an object copy in `-PassThru` masking · whether IOS-XE accepts `t`/`to` as abbreviations of `to-file` (refused regardless) · the exact SSH.NET text for an untrusted host key under `-ErrorOnUntrusted` · whether `exit` can still be written from a `finally` block while the pipeline is stopping (the design never sends it then)

Run behavior of the Windows-only scripts (setup, folder permissions, saved vault password, scheduled task) · ShellStream `WriteLine`/`Flush`/`BufferSize` semantics under Posh-SSH 4.0 · `Import-Module Posh-SSH` across parallel runspaces · changed-host-key behavior and `hosts.json` concurrency · MailKit/MimeKit API calls and BouncyCastle conflicts · pipe-modifier allowlist and abbreviation list (not verified against Cisco documentation) · IOS-XE/NX-OS noise-filter patterns · report-summary parsing regexes · TACACS+ and local-user view binding · `hosts.json` location · `Get-ScheduledTask` under PowerShell 7 · exact device `show` commands in section 3 (e.g. `show cli syntax roles`, `show parser view all`, `show user-account`) per OS release.

## 11. More design notes

21. **Unattended run.** `[Fact — Microsoft Learn, "Use the SecretStore in automation"]` The vault password is exported as a SecureString with `Export-Clixml` and the run unlocks the vault with `Unlock-SecretStore -Password (Import-Clixml ...)`; the file is tied to the Windows account that wrote it. `[Fact — Microsoft Learn, TASK_LOGON_TYPE]` Logon type S4U stores no password but has no access to the network or to encrypted files, so `Register-PSCatToolsNightlyTask.ps1` offers only `Interactive` and `Password`. `[Fact — Microsoft Learn, Register-ScheduledTask]` `-Password` is a plain string and the cmdlet has no `-WhatIf`; the script's own `-WhatIf` prints the plan. `[Unverified]` `Register-ScheduledTask -Force` replacing an existing task of the same name; the numeric task results 267011 (has not run) and 267009 (running) used by the verify script.
22. **Saved-config audit.** `[Unverified]` The rules for secrets and weak settings were not verified against Cisco documentation and were exercised on made-up configs only. Treat the lists as a starting point. `[Fact — Linux test]` For every sample line in the unit tests, the value is replaced by `<hidden>` in the audit, the search and the differing lines. `[Inference]` Further forms exist that the rules do not know: the masking works from a list of known syntax plus keyword fallbacks, so it cannot be complete.
23. **Who changed a config.** `[Unverified]` Taken from the comment lines `! Last configuration change at ... by <user>` and `! NVRAM config last updated at ... by <user>` that IOS / IOS-XE print at the top of `show running-config`. The stored file is rewritten only when the config changes, so the name shown belongs to the last change the backups recorded. NX-OS prints no user there.
24. **`-Command`.** One-off show commands run as the built-in activity `AdHoc`: same pre-flight, same gate, same `CliShowOnly` rule. The run holds the run lock but writes neither the running marker nor the final `status.json`, and sends no alert.
