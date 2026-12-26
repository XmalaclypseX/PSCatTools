# Platform files: adding a device type

From release 1.1 on, everything PSCatTools knows about a device type is in one JSON file, its **platform file**. Adding a
device type means adding one such file. No script is changed, and nothing in the file is ever run: it holds data only.

This guide is for the person who writes a platform file. It says where the files are, what a file can hold, what it can
never do, how to test it without a device, and how it is approved.

## 1. Where the files are

| Folder | What is in it | Who changes it |
|---|---|---|
| `platforms` next to the scripts | The platforms that come with the tool: `Cisco.IOS`, `Cisco.IOSXE`, `Cisco.NXOS`, `PaloAlto.PANOS` | A release of the tool. `SHA256SUMS.txt` lists these files; a file in this folder that the list does not name is not used. |
| `platforms.local` beside `settings.json` | Your own platform files | You. The folder does not exist until you create it. |

A name can be used once. Your file cannot take the name of a platform that comes with the tool, and two of your files
cannot have names that differ only by upper and lower case.

The zip export of the menu (option B) holds `platforms.local`. The approvals are in `settings.json`, which is in the zip
as well.

## 2. From nothing to a first backup

1. Copy `docs/platform-template.json` to `platforms.local\<Name>.json`. The name of the file, without `.json`, is the
   name of the platform, and the key `Name` inside the file must say the same.
2. Fill it in (section 3). Take the prompts and the commands from a real session with the device.
3. Check it, offline:

   ```powershell
   pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\Example.OS.json
   ```

   The output lists what is wrong with the form of the file, any broad permission it asks for, and every command it can
   make the tool send, each with the answer of the read-only guard.
4. Optional, and recommended: replay a saved session (section 5).
5. Approve it: start the menu (`Manage-PSCatToolsDevices.ps1`), choose **W**, choose the platform, read the list of
   commands, and type the name of the platform. Until then no device can use the file.
6. Add a device with **A** and give it the new platform, then trust its host key and take the first backup with **T**.

The first run against the real device is the real test. A replay only shows how the tool reads answers you saved.

## 3. What a file can hold

Every key that starts with `_` or `$` is a comment. Any other key that is not listed here makes the file invalid, so a
misspelled key is never ignored silently. Upper and lower case in key names matter.

| Key | Meaning |
|---|---|
| `SchemaVersion` | `1`. |
| `Name` | The platform name; equals the file name without `.json`. Letters, digits, dot, underscore, hyphen. It is what `VendorProfile` of a device says. |
| `DisplayName`, `Hint` | Shown where a platform is chosen. The hint says how to tell that a device is of this kind. Text that is shown may hold letters of any language in the Basic Multilingual Plane, but no control, invisible or direction-changing character and no character outside that plane (an emoji, for example). |
| `Defaults.CredentialSecretName` | The name the menu suggests for the saved login of a device of this platform. Without it: `<Name>-Cred`. |
| `Defaults.Group` | The group the menu suggests for a new device, when `inventory.json` has that group. |
| `Defaults.LoginNote` | One sentence shown when the login is asked for: what the account must be able to do. |
| `Session.PromptPattern` | Regular expression for the prompt. The group `(?<host>...)` is the host name. |
| `Session.ConfigModePromptPattern` | A prompt that means configuration mode (see section 4, rule 5). |
| `Session.PagingCommand` | The command that switches paging off. Exactly one of the two the tool knows: `terminal length 0` or `set cli pager off`. Any other text makes the file invalid. |
| `Session.ExitCommand` | `exit` or `logout`. |
| `Session.SamplePrompts` | Real prompts. The file is refused if the pattern does not match each one, or if one sets off the configuration-mode alarm. |
| `Session.SampleConfigPrompts` | Real configuration-mode prompts. The file is refused if the alarm does not go off for each one. |
| `Session.UserExecPromptEnd` | For devices with a lower privilege level: the character a prompt of that level ends with (Cisco: `>`). |
| `Backup.RunningConfig` | The command for the configuration that is backed up. Like `StartupConfig` and every report command, it must be a `show` command or exactly one of `ExtraReadOnlyCommands`. |
| `Backup.StartupConfig` | Optional: the command for the saved configuration. |
| `Backup.Complete` | How a complete configuration is recognised: `{ "Type": "LastLine", "Value": "end" }`, `{ "Type": "BraceBlock", "Value": "config {" }` (first line; the block must be closed) or `{ "Type": "SizeOnly" }`. |
| `Backup.RequiredLines` | Patterns of lines every whole configuration has. A capture without one is not stored. |
| `Backup.IgnoreInDiff` | Patterns of lines that change by themselves and should not count as a change. |
| `Reports` | Commands for the report items `Version`, `Inventory`, `Arp`, `Mac`, `Interfaces`, `Neighbors`: `"Version": [ { "Command": "show version" } ]`. An item that is left out is not collected for this platform. `Optional` is read and kept, but release 1.1 does not act on it yet. |
| `CommandSets` | Named lists of commands. A job of the type `Device.CLI.ReadOnlyCommands` names a set with `CommandSet`. The sample jobs use `Health` and `AuthDiscovery`. |
| `AllowAnyShow` | `false` (default): a job may send only the `show` commands this file lists. `true`: any command that starts with `show`. This is a broad permission and is shown before the approval. |
| `ExtraReadOnlyCommands` | Exact commands that do not start with `show` and that a job may send, for a device whose read commands start with `display`, `get` or `list` (`display version`, `get system status`). Any other first word is refused; see rule 2 in section 4. |
| `Errors` | Patterns of the lines with which the device says it rejected a command. |
| `Hints` | Words for the person who reads a failure: `RejectedCommand`, `RejectedNotes` (`[{ "Pattern": ..., "Text": ... }]`), `CutOff`, `MissingLine`. |
| `Secrets` | Extra patterns for lines that hold a secret (rule 6). A group named `val` hides what it matches; without that group everything after the match is hidden. |
| `ReportSummary` | `None` (default) or `Cisco`. |
| `Audit` | Which rules the saved-config check applies: `None` (default), `Cisco` or `PanosFile`. |

How a job finds its commands: `CommandsByVendor[<platform>]` in `activities.json` comes first, then the `CommandSets`
entry of the platform file that the job names with `CommandSet`, then the job's own `Commands`.

`Profiles` in `settings.json` and `ProfileOverrides` of a device keep their names and meaning and are laid over the
values of the platform file, as before.

### What a file cannot describe

A web API, a login with extra steps (a menu, a second password, a banner that must be confirmed), or a configuration
that needs several commands in sequence. Such a device needs a release of the tool.

## 4. What a file can never do

A platform file can add exact commands. It can never weaken the read-only guard: the guard stays in the script and
checks every line before it is sent, whatever a file lists.

1. **The block list runs first.** Words such as `set`, `delete`, `configure` and `reload` stay blocked. So do redirects,
   forbidden characters and unsafe pipes. A file that lists such a command is not used; its devices fail with
   `PlatformInvalid`.
2. **Commands are exact text.** No wildcards and no patterns can allow a command. An extra command
   (`ExtraReadOnlyCommands`) must also **start with a read verb the tool knows: `display`, `get` or `list`** (lower
   case). The list is part of the tool, as the paging commands are: the tool cannot judge a verb it does not know, so a
   device whose read commands start with another word needs a release of the tool. On top of that, no word of an extra
   command may be one such as `reset`, `kill`, `delete`, `write`, `clear`, `install`, `execute`, `diagnostic` or `tftp`,
   or an abbreviation of one of four letters or more; the command is split at every character that is not a letter or
   a digit. And an extra command may not name a file or another host: no `=`, no word followed by a colon (`flash:/x`,
   `tftp://x`), no file name (`diag.zip`). This errs on the side of refusing: `display reset-reason` is refused
   although it only reads, and `display diagnostic-information` is refused because on some devices it writes a file.
   **The tool still cannot know what a command does on your device.** `display`, `get` and `list` are read verbs on the
   command lines the tool's authors know of; that they only read on yours is for you to check. Every extra command is
   shown before the approval, and whoever approves the file is the check that it only reads. Also restrict the account
   on the device itself (setup guide, section 3): that is the real boundary.
3. **Paging commands come from a list in the tool** (`terminal length 0`, `set cli pager off`). A file names one of
   the two, as exact text; a new one needs a release of the tool.
4. **`show` is not assumed safe on a new platform.** For your files only the listed commands run, unless the file sets
   `AllowAnyShow` to `true`. The platforms that come with the tool keep the rule they always had.
5. **The configuration-mode alarm can only get stricter.** The built-in pattern always applies; the pattern of the file
   is added to it.
6. **Secret masking can only grow.** The built-in rules always apply; the patterns of the file run after them.
7. **Slow patterns fail safely.** Every pattern has a two-second limit. A `Secrets` pattern that cannot be applied
   hides the whole line.

## 5. Testing without a device

`Test-PSCatToolsPlatform.ps1` contacts nothing, reads no secret and changes no file of the tool.

**Check** (always):

```powershell
pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\Example.OS.json
```

**Replay** a saved session:

```powershell
pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\Example.OS.json -SessionFile .\example-session.json
```

The session file is JSON. Copy the prompt and the answers from a terminal session with the device. Replace real
addresses, names and secrets with made-up ones before you keep or share the file.

```json
{
  "Prompt": "fw01>",
  "Banner": "text the device shows after login (optional)",
  "Rejected": "% Invalid input",
  "Answers": {
    "terminal length 0": "",
    "show running-config": [ "hostname fw01", "interface eth0", "end" ],
    "show version": "Example OS 9.1\nUptime 3 days"
  }
}
```

The tool's own session code then runs against these answers: it waits for the prompt, sends the paging command, takes
the backup, collects every report item, every command set and every extra command of the file, and leaves. The output
shows what the tool sent, in order; how each job ended; which commands had no saved answer; and what was stored. The
replay writes into a new folder under the temporary folder of your account and removes it at the end (`-KeepOutput`
keeps it).

Exit codes: `0` passed, `1` the replay ran and a job did not succeed, `2` the file did not pass the check, `3` the
check or the replay could not be run.

The tool itself has the same check as an offline mode:

```powershell
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ListPlatforms                          # every platform file
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ListPlatforms -PlatformName Example.OS # one of them
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -PlatformFile C:\Temp\Example.OS.json   # a file anywhere
```

## 6. Approval

A file of your own is used only when all of this holds:

- its form is right;
- the read-only guard accepts every command it lists;
- you approved it in the menu (option W), where you type its name to confirm. Before that the menu shows every
  command the file can send, what else the file decides (the prompt patterns, when a configuration counts as whole,
  which lines are ignored in a comparison, what counts as a rejected command, the extra secret patterns), and any
  broad permission it asks for. Besides `AllowAnyShow`, a broad permission is a setting that can hide a change or a
  failure: an `IgnoreInDiff` pattern that matches ordinary configuration lines, no `Errors` pattern at all, or
  `SizeOnly` without `RequiredLines`. The tool finds these by trying each pattern on a few sample lines, so a
  pattern can hide changes without being flagged: the patterns are listed for you to read, and "none found" is not
  "none";
- it has not changed since. The approval is the SHA-256 hash of the file, stored under `ApprovedPlatforms` in
  `settings.json`. When the file changes, even by one character, the approval ends.

What happens otherwise:

| State of the file | Devices of that platform | All other devices |
|---|---|---|
| Not approved, or changed after the approval | fail with `PlatformNotApproved`; they are not contacted | run as usual |
| Form not right, a listed command is refused by the guard, or the file is missing while `settings.json` still approves it | fail with `PlatformInvalid`; they are not contacted | run as usual |

So one edited file cannot stop a nightly backup. The pre-flight (`-ValidateOnly`) names such devices, the prerequisites
check (`Get-PSCatToolsPrereqs.ps1`) has a row for every platform file, and the menu says at its start when a file is
waiting for an approval.

**What the approval protects against, and what not.** The approval is stored in `settings.json`, in the same folder
as `platforms.local`. It makes sure that a file is used only as someone read it: an edit, by mistake or by a
colleague, ends it. It does not protect against a person or a program that can write to that folder, because whoever
can change the file can also write the approval. Keep write access to the settings folder to the people who
administer the tool and to nobody else; the account of the nightly task needs to read it only. No script of the tool
sets these permissions for you.

To withdraw an approval, remove its entry under `ApprovedPlatforms` in `settings.json`: the devices of that platform
then fail with `PlatformNotApproved` and are not contacted.

If the file itself is removed or renamed while `settings.json` still approves it, its devices fail with
`PlatformInvalid` (the file was not found) and all others run. If both the file and its entry are gone, a device that
still names the platform is a mistake in `inventory.json` like any unknown `VendorProfile`: the tool stops with a
`FATAL:` line before it contacts anything, also when that device is disabled. Give such a device another platform,
or remove it from the list, first.

## 7. What is still in the scripts

- The read-only guard and its block list, and the list of paging commands.
- The built-in configuration-mode alarm and the built-in secret rules.
- The secret and weak-setting rules of the saved-config check, which know Cisco IOS, IOS-XE and NX-OS syntax
  (`"Audit": "Cisco"`). A platform file chooses which of the existing rule sets applies; it cannot add rules.
