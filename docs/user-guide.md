# PSCatTools user guide

This guide is for the IT staff who run the tool day to day. "The administrator" below means the person who set it up. For what the tool is and the seven-step quick start, see the [README](../README.md). The deeper technical background is in the [setup guide](setup-guide.md).

---

## 1. What is in the tool folder

The tool runs from one folder: your copy of the repository's `src` folder (see the quick start). Keep all of its files together in that folder.

New PC or new person? Follow the quick start in the [README](../README.md). Section 9.1 has the details.

| File | What it is for |
|---|---|
| `Manage-PSCatToolsDevices.ps1` | **The menu.** Add, change or remove a switch, trust a new switch, and zip up the saved configs. Start here. |
| `Invoke-PSCatToolsReadOnly.ps1` | **The tool.** Runs the backups and reports. |
| `inventory.json` | The list of switches. Change it through the menu, not by hand. The tool folder comes with a sample (section 9.1). |
| `activities.json` | The jobs the tool can run (backups and reports). The tool folder comes with a sample set. |
| `settings.json` | Where files are saved, how many old copies to keep, and similar settings. The tool folder comes with a sample that setup fills in. |
| `Get-PSCatToolsPrereqs.ps1` | Checks that this PC has everything the tool needs. It changes nothing. |
| `Get-PSCatToolsConfigAudit.ps1` | Checks the configurations that are already saved: unsaved changes, secrets (flagged, never shown), weak settings, backup age, and a text search. It contacts no switch and changes nothing. Menu options `C` and `F` run it. |
| `PSCatTools.Common.psm1` | Shared code that every script loads. Keep it in the same folder as the scripts. |
| `platforms` (folder) | One JSON file per device type the tool comes with (Cisco IOS, IOS-XE, NX-OS, PAN-OS): prompts, commands, how a complete configuration is recognised. Keep the folder next to the scripts and do not put files of your own into it. See section 9.11. |
| `Test-PSCatToolsPlatform.ps1` | For someone who adds a device type: checks a platform file and replays a saved session without contacting a device. See section 9.11. |
| `Save-PSCatToolsVaultPassword.ps1`, `Register-PSCatToolsNightlyTask.ps1`, `Get-PSCatToolsNightlyTask.ps1` | For a nightly backup with nobody at the keyboard. See section 9.7. |
| `Get-PSCatToolsBackupRootAcl.ps1`, `Protect-PSCatToolsBackupRoot.ps1` | Show, and restrict, who can read the backup folders. See section 9.6. |
| `Setup-PSCatTools.ps1` | **Run this first on a new PC.** It checks the PowerShell modules the tool needs and offers to install them. See section 9.1. |
| `Initialize-PSCatTools.ps1` | The second part of the first-time setup (folders, vault, device login, first device). The menu starts it for you. |
| `SHA256SUMS.txt` | The list the tool checks its own script files against. Leave it in place. |
| Files ending in `.pre-...` | Safety copies made before a file was changed. Leave them alone. |

## 2. Four things to know first

1. **You will be asked for the vault password.** The device login is kept in a password-protected vault on this PC, not in any file. Each run shows `Vault PSCatTools requires a password`. This is a separate password, not your Windows login, and being asked every time is normal.
2. **The setup belongs to one Windows account.** The saved login and the list of trusted switches belong to the Windows account that set them up. Someone signing in with a different account has to be set up first (section 9.1).
3. **Saved configurations contain passwords and other secrets.** Treat the backup folders, and any zip you make, like a password list.
4. **Nothing runs by itself** unless the administrator has set up the nightly task (section 9.7). Without it, a backup happens only when someone runs it.

## 3. Open the menu

Open PowerShell 7.6 or later (`pwsh`), go to the folder the tool is in, and start the menu. Replace `<REPLACE_TOOL_FOLDER>` with that folder's full path in single quotes:

```powershell
Set-Location -LiteralPath <REPLACE_TOOL_FOLDER>
pwsh -NoProfile -File .\Manage-PSCatToolsDevices.ps1
```

The menu first checks the settings, then shows the switches it knows about:

```
 #  Name          Address     Platform     Port  Credential      Enabled  Groups           Host key trusted
 1  SW-ACCESS-01  192.0.2.11  Cisco.IOS    22    Cisco-IOS-Cred  True     Access-Switches  yes
 2  SW-ACCESS-02  192.0.2.12  Cisco.IOS    22    Cisco-IOS-Cred  True     Access-Switches  yes
 3  SW-ACCESS-03  192.0.2.13  Cisco.IOSXE  22    Cisco-IOS-Cred  True     Access-Switches  no
 4  SW-CORE-01    192.0.2.21  Cisco.NXOS   22    Cisco-IOS-Cred  True     Core-Switches    yes

 [A] Add a device
 [E] Edit a device
 [T] Trust host key + first backup
 [L] Store the login for a device in the vault (when it is not there yet)
 [R] Remove a device
 [B] Back up config files to a zip
 [N] Run a backup now (all devices, or one)
 [O] Open the last HTML report
 [S] Show the last run in plain words
 [D] Doctor: check that everything is ready
 [P] Change where backups, reports and logs are saved
 [C] Check the saved configs: unsaved changes, secrets, weak settings (offline)
 [F] Find a text in the saved configs (offline)
 [X] Run one show command on the devices
 [W] Platforms (device types): list them, look at a file of your own and approve it
 [V] Vault: check the saved logins, or erase it and start new when its password is lost
 [Q] Quit
```

The switch names and addresses in this guide are made-up examples.

- **Enabled** `True` means the switch is included in backups.
- **Host key trusted** `yes` means this PC already holds a trusted key for that switch. `no` means you still need to trust it (section 4.2). `-` means the entry has no real address yet. `?` means the switch uses a port other than 22 (so `T` cannot be used for it) or the trusted list could not be read. `n/a` means the SSH add-on the tool needs did not load, and `T` is switched off. For `?` or `n/a`, tell the administrator.

Type a letter and press Enter. Nothing is changed until you confirm. At the first question of a task, pressing Enter on an empty line backs out.

When a task is done, the menu waits for you (`Press Enter to go back to the menu`), then clears the window and shows the list again, so the menu is always at the top. The lines shown when the menu starts stay until the first task is done. What was on the screen before a clear may then be gone from the window. To keep everything on the screen, for example to copy a whole session, add `-KeepScreen` to the end of the command; the menu then works as it did before version 1.1.1.

**Want to practise first?** Add `-WhatIf` to the end of the command. The menu then asks everything as usual but writes nothing and does not log in to any switch. (In `T` it still asks the switch for its fingerprint.)

## 4. Everyday tasks in the menu

### 4.1 Add a switch (`A`)

You are asked for:

| Question | What to enter |
|---|---|
| Device name | A short name for the switch: letters, numbers, `.`, `_` and `-` only, starting with a letter or number, at most 64 characters, no dot at the end, and not a name another switch already has. Using the switch's own hostname keeps things simple. |
| IP address or host name | The address you use to reach the switch. |
| Platform | The switch's software family. **Type the number. Do not just press Enter** (see below). |
| SSH port | The number the switch listens on for remote login. Press Enter for 22 unless told otherwise. |
| Credential secret name | The name of the saved login in the vault. Press Enter unless told otherwise. |
| Groups | Press Enter to keep the suggested group. Some jobs only cover switches in certain groups (section 5). |
| Enabled | Press Enter for yes. |

**Which platform?** Run `show version` on the switch and look at the version number.

| Version shown | Type | Platform |
|---|---|---|
| 15.x (older Catalyst, such as the 2960 series) | `1` | `Cisco.IOS` |
| 16.x or 17.x (Catalyst 9000 series) | `2` | `Cisco.IOSXE` |
| A Nexus switch | `3` | `Cisco.NXOS` |
| A Palo Alto Networks firewall (PAN-OS) | `4` | `PaloAlto.PANOS` |

Pressing Enter at this question picks whichever platform most of your switches use, which may be wrong for this one. A wrong choice between the first two can make the tool say a switch changed when it did not, or say nothing when it did. A wrong Nexus choice can make jobs fail. You can correct it later with `E`.

The menu shows a summary and asks `Write this to inventory.json (y/N)`. Type `y`. When the switch's SSH host key is not trusted yet, the menu then asks whether to trust it now; no backup is taken at that point. Answer `y` and check the fingerprint as the next section describes. Take the first backup afterwards with `N` (or with `T`, which also backs up).

### 4.2 Trust a switch and take its first backup (`T`)

Every switch has a **host key**, which works like an ID card. The tool will only log in to a switch whose ID card it already knows. This step is where you tell it to trust a new one.

1. Choose the switch by its number or name.
2. The menu shows the switch's **fingerprint**, a short code that identifies its host key:
   `offered now : ssh-rsa  SHA256:<a long code of letters and digits>`
3. Check that code against one you trust, ideally the one the switch itself shows when you are plugged straight into it with a console cable. If nobody has given you a way to check it, ask the administrator before going on.
4. Type `YES` (capitals). This stores the key on this PC, then logs in to the switch and takes a backup.
5. Enter the vault password when asked.
6. Look for these lines:
   `Stored and read back: this key is now trusted for ...` (shown just before the backup starts)
   `Tool exit code: 0 (all succeeded)` and `RESULT: PASS` (shown at the end)

If you do not see `RESULT: PASS`, treat the step as not finished. You may instead see `RESULT: FAIL` or `RESULT: the key is trusted, but the run did not succeed`. Pass on what the screen shows, including the table printed above it.

If the switch is already trusted, the menu skips the `YES` step and simply asks whether to run a backup for it now. `T` does nothing for a switch that is not `Enabled`: enable it first with `E`.

If you see **`HOST KEY MISMATCH`**, stop. It means the switch is showing a different ID card than the one on file. Do not try again. Tell the administrator. This also happens when a switch has been replaced by a new one at the same address.

### 4.3 Change a switch's details (`E`)

Choose the switch, then press Enter at every question you do not want to change. The menu lists exactly what will change before it asks you to confirm.

If you change the address, you need to trust the switch again with `T`.

### 4.4 Remove a switch (`R`)

Choose the switch and type its name exactly, capitals included, to confirm. This only takes it off the list. Its saved configurations and its trusted key stay where they are.

To undo a removal, ask the administrator: the list as it was is kept in the `inventory.json.pre-manage-...` file made at the time of the removal (the date and time are in its name).

### 4.5 Save all configurations to one zip file (`B`)

This makes a single zip holding the latest configuration of every switch that has a backup folder (including folders left by switches that were removed or renamed), the older dated copies with their change records, and the three configuration files of the tool. Reports and logs are not included.

1. The menu shows how many files it will include.
2. Type the full path of a folder that already exists, for example `D:\Exports`.
3. Read the warning, then type `YES`.
4. Look for `RESULT: PASS`. The menu also shows the zip's name, its size, and a long code that proves the file is intact. You do not need to check the code.

> **The zip is not encrypted and it contains switch passwords.** Save it only to a folder that just the IT administrators can open. Never a shared folder. Move or delete it when you are done.

The zip is named `PSCatTools-configs-<date>-<time>.zip`. An existing file is never overwritten.

### 4.6 Run a backup, see the result, check health (`N`, `S`, `O`, `D`)

- `N` runs a backup now, for every enabled switch or for one name you type. It asks the vault password, like the commands in section 5. While it runs, one line appears for each switch as it finishes, for example `[12/30] SW-NAME: Backup.Running Unchanged`.
- `S` shows the last run in plain words, with what to do for each failed switch. It also lists failures from earlier runs that have not been run again since. When the last run has not finished, it tells you which of the two it is: a backup that is running right now (and how many switches are done), or a run that was interrupted.
- `O` opens the newest HTML report.
- `D` (Doctor) checks that the tool, Posh-SSH, the configuration, the script integrity, the folder permissions and a recent run are all in order, and prints a fix for anything that is not.

### 4.7 Change where backups are saved (`P`)

`P` shows the folders that backups, reports and logs are saved in, and offers two choices:

1. **Each person's own folder.** Whoever is signed in gets a folder in their own profile (`%LOCALAPPDATA%\PSCatTools`). This is the standard setting.
2. **One folder that you type**, the same for everyone who uses this copy of the tool. Give a full path, for example `D:\CiscoBackups`.

Before it changes anything the menu saves a copy of `settings.json` (named `settings.json.pre-manage-<date>-<time>`), and afterwards it checks the result with the tool. It does not create, move or delete any folder: the backups taken so far stay where they are. To keep their history, copy the `Backups`, `Output` and `Logs` folders from the old place into the new one before the next backup. If you do not, every switch starts again with a first backup. Saved configurations contain passwords, so choose a folder that only you and administrators can read, and run `D` afterwards.

### 4.8 Check the saved configurations, find a text, ask the switches one thing (`C`, `F`, `X`)

`C` and `F` only read the files that the backups already saved. They do not connect to any switch and need no password.

- `C` checks the saved configurations and shows four lists. You can ask for one list or all of them.
  - **Backup age.** When each switch was last backed up successfully, and which ones are overdue (more than 2 days, unless the administrator changed it).
  - **Unsaved changes.** Switches whose running configuration differs from the configuration they will start with after a restart, with the lines that differ. Someone changed such a switch and did not save.
  - **Secrets.** Every line that holds a password, key or community string: what kind it is, how it is stored (plain text, the easily reversed "type 7", or a proper hash) and how serious that is. The secret itself is never shown: the line is printed with `<hidden>` in its place.
  - **Settings to check.** Common weak spots, such as Telnet being allowed, the unencrypted web page being switched on, or login lines that any address can reach.
- `F` asks for a text and lists every saved configuration line that contains it, with the switch name and line number. Secrets on those lines are hidden. Example: type `ip helper-address` to see where each one points.
- `X` asks for one `show` command and a switch name (or Enter for all switches), runs it, and prints what each switch answered. It logs in to the switches, so it asks for the vault password. Only `show` commands are accepted, and the same read-only guard as for backups checks the command before any switch is contacted. The answers are also saved under `Output\<switch>\AdHoc`. They are shown and saved exactly as the switch gives them, so a command such as `show running-config` puts passwords and keys on the screen: do not use `X` for that, the backup already saves the configuration.

These lists are a help, not a verdict. The rules know common Cisco syntax, not every feature, so an empty list does not prove that a switch is secure, and a listed line can be intended. The hiding of secrets is best effort for the same reason: a secret written in a form the rules do not know is not listed, and it can show up in the differing lines of "unsaved changes" or in a search result. Treat what `C` and `F` print as sensitive. The saved configuration files themselves still hold every secret in full, so the backup folder must stay restricted (section 9.6).

### 4.9 The vault: check the saved logins, or start new when its password is lost (`V`)

The device logins are kept in a password-protected vault on this PC. The vault belongs to your Windows account, not to one copy of the tool.

`V` first shows, without opening anything, which vault this copy uses and which saved logins the switches on the list need. Then it offers two things. Enter backs out.

- `1` **checks the vault.** It asks for the vault password and says for each login whether the vault holds it. It shows names only, never a user name or password, and changes nothing. A password the vault does not accept is asked again, three times in all.
- `2` **is for a vault password that is forgotten or lost.** Such a vault cannot be opened or repaired. The only way on is to erase it and to enter the logins again:
  1. The menu says what will be lost and asks whether to start. `n` or Enter stops here.
  2. The second part of the setup starts. It lists the vault and asks `u` or `d`. Answer `d`, then type `DELETE`. Until then nothing is erased; Enter at either question stops with nothing changed.
  3. **The vault is erased, with every login and secret your Windows account keeps in it. That includes the logins of other copies of this tool and of other scripts that use the same store. This cannot be undone.**
  4. You choose a new vault password. Record it in a password manager.
  5. You are asked for the login of one switch (unless the vault already holds it) and, back in the menu, for every other login the list needs. Two kinds are only named, not asked for: an enable secret, and a login that only switches without an address use.

  The backups and reports and the trusted switch keys are not touched, and no switch is contacted. The list of switches and the settings are changed only where a value was never filled in (on an empty list, the first switch you name is added); a copy of each file is saved first. If a nightly backup is set up (section 9.7), save the new vault password for it again, or the nightly backup fails.

If your Windows account has no vault under the name this copy uses (a new PC, or a second person on this PC), `2` reads `Create the vault for this account` and does that. If the account has a vault under another name, the setup asks `u` or `d` here too: `u` keeps what is in it, `d` erases it as described above.

## 5. Run a backup or a report

These commands run the tool directly. Each one asks for the vault password, logs in to the switches, reads from them and saves files on this PC.

```powershell
# Back up every enabled switch
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName 'Backup.Running'

# Back up one switch only (use the Name shown on the menu; one name per run)
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName 'Backup.Running' -DeviceFilter 'SW-ACCESS-01'

# Collect the MAC address table from every switch
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName 'Report.Mac'

# Backup and MAC table in one go
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName 'Backup.Running,Report.Mac'

# Every job in activities.json (leave the job name out)
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1

# One show command on every switch, without adding a job (one command per run)
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -Command 'show ip interface brief'
```

The jobs are the entries in `activities.json`. The pre-flight command below lists yours. The sample `activities.json` in the tool folder has these:

| Job name | What it does |
|---|---|
| `Backup.Running` | Saves the settings each switch is using now (its running configuration) and the settings it will use after a restart (its startup configuration), and records what changed. |
| `Report.Mac` | Saves the MAC address table. |
| `Report.ArpInterfaces` | Saves the ARP table and the list of interfaces. |
| `Report.Version` | Saves the software version and the hardware list with serial numbers. |
| `Report.Neighbors` | Saves the neighbouring devices each switch can see. |
| `CLI.Health` | Saves the clock, software version and hardware list (on a firewall: the clock and the system information). Only for devices in the `Access-Switches`, `Core-Switches` or `Firewalls` group. |
| `CLI.DeviceAuthDiscovery` | Saves how logins and permissions are set up on the switch. Mostly for the administrator. |

The "unsaved changes" list in section 4.8 needs the startup configuration. If your backup job does not save it, the administrator sets `"IncludeStartupConfig": true` for that job in `activities.json`.

**To check the settings without touching any switch**, run this. It makes no connection, asks for no password and saves nothing:

```powershell
pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName '*' -ValidateOnly
```

## 6. Where the results are

Everything is saved in the profile of whoever is signed in: `%LOCALAPPDATA%\PSCatTools`, which is `C:\Users\<your account>\AppData\Local\PSCatTools`. If a different folder was chosen with `P` in the menu, it is saved there instead. `P` shows the folders in use.

| Folder | What is in it |
|---|---|
| `Backups\<switch>\Current` | The latest saved configuration for that switch. |
| `Backups\<switch>\Archive` | A dated copy from the first backup and from each time the configuration changed. Each change also has a `.diff` file: a text file listing the lines that were added or removed. |
| `Output\<switch>\<job>` | Report and command output in dated files. A report job saves one file per item, so a job with several items saves several files per run. Answers to a one-off `show` command (`X` in the menu) are in `Output\<switch>\AdHoc`. |
| `Output\Reports` | One summary web page (`.html`) per run. Open it in a browser. Besides the results of that run it lists what is still failing from earlier runs, and for every switch: when it was last backed up successfully, whether it has unsaved changes, and who last changed it and when (as the switch states it). |
| `Logs` | A record of what happened in each run. Look here when something fails. |

The `<switch>` folder is named after the name the switch calls itself (its hostname, the text before the `#` in its prompt). That is not always the name on the menu. For example, a switch that is listed as `SW-ACCESS-02` and whose prompt reads `floor2-sw#` saves into `floor2-sw`. If a switch is renamed, it starts a new folder. The first backup under the new name is compared with the last one under the old name, so the change still shows; the old folder is kept and no longer updated. Each folder holds a small file named `owner.json` that records which switch on the list the folder belongs to. Leave it there.

Dates in the names of result files are in UTC, not in this PC's local time. The zip and the `.pre-manage-` safety copies use this PC's local time.

## 7. What the results mean

Each run ends with a table, then a summary line with the counts and the path of the `.html` report. The **Status** column tells you what happened:

| Status | Meaning |
|---|---|
| `FirstBackup` | The first copy for this switch was saved. |
| `Unchanged` | The configuration is the same as last time. Nothing new was saved. |
| `Changed` | The configuration is different. A new dated copy and a `.diff` were saved. |
| `Succeeded` | A report or command job finished. |
| `Failed` | Something went wrong for that switch. See section 8. |
| `BlockedByReadOnlyPolicy` | The tool refused to send a command that could change the switch. Tell the administrator. |

**If a switch shows `Changed` and nobody expected a change**, open the newest `.diff` file for that switch in Notepad to see what is different, find out who changed the switch, and report it if nobody did.

The tool also returns a number, called an **exit code**, that says whether the run worked. The menu shows it after `T` as `Tool exit code`. After a run from section 5, type `$LASTEXITCODE` and press Enter to see it.

| Code | Meaning |
|---|---|
| 0 | Everything worked. |
| 1 | At least one switch failed. |
| 2 | The tool refused a command, or a switch showed the prompt it uses for editing settings. Stop and tell the administrator. |
| 3 | The tool could not start or had nothing to do. Read the `FATAL:` line it printed. |

## 8. If something goes wrong

| What you see | What to do |
|---|---|
| A device failed with `PlatformNotApproved` | Its device type comes from a platform file of your own that is not approved, or that was changed after it was approved. The device was not contacted; all other devices ran. In the menu choose `W`, read what the file can send, and type its name to approve it (section 9.11). |
| A device failed with `PlatformInvalid` | Its platform file cannot be used as it is. In the menu choose `W` and the platform: the lines marked PROBLEM and REFUSED say why (section 9.11). |
| It asks for the vault password every time | That is normal. |
| `Host key trusted` shows `no` | Use `T` in the menu for that switch. |
| `HOST KEY MISMATCH` | Stop. Do not retry. Tell the administrator. |
| A switch shows `Failed` | Open the `.html` report named on the last line of the run. Under that switch is a line starting `Diagnostics:` followed by one word. Look that word up in the next table. |
| A switch is missing from the results | Check the menu: it may show `Enabled` as `False`, it may not be on the list, or the job may only cover another group. |
| The menu says the tool will not run with the new configuration and offers a restore | Type `y` to put the previous list back (Enter keeps the new one), then tell the administrator. |
| A red `ERROR:` line in the menu | Read the message. Most say nothing was written. If it names a `.pre-manage-...` file, the list may have been changed: do not carry on, and pass the message to the administrator. |
| A zip shows `RESULT: FAIL` | Do not rely on that zip. Delete it and make a new one. |

**The word after `Diagnostics:` in the report**

| Word | What to do |
|---|---|
| `HostKey` | The switch is not trusted yet, or its key has changed. Use `T` in the menu for that switch. If `T` says `HOST KEY MISMATCH`, stop and tell the administrator. |
| `Algorithm` | Use `T` in the menu for that switch, as for `HostKey`. If `T` says the key is already trusted and matches, the switch's encryption settings are too old for this tool: tell the administrator. |
| `Authentication` | The saved login is wrong, has expired or is not allowed to run the command. Try once more at most: repeated tries can lock the account on every switch. Then tell the administrator. |
| `Secret` (the `Message` column says `Vault lookup failed`) | The vault password was wrong or cancelled, or the saved login is missing. Run the command again and type the vault password carefully. `V` and then `1` in the menu shows whether the vault opens and which logins it holds. If it fails again, tell the administrator. If the vault password is lost, see section 4.9. |
| `Timeout` or `Network` | Check the switch is powered and reachable (ping it) and try again later. If it keeps happening, tell the administrator. |
| `Interrupted` | A run was stopped before this switch finished (window closed, PC restarted or a fatal error). Run the backup again. |
| `LoginSkipped` | The saved login was refused by other switches in the same run, so the tool did not try it on this one. That protects the account from being locked. Nothing is wrong with this switch: tell the administrator, and run the backup again once the saved login is fixed. |
| `FolderCollision` | The backup folder for the hostname this switch reports belongs to another switch on the list, so this switch is not backed up until that is sorted out. Tell the administrator (see section 9.5). |
| `Pattern` | A pattern in `settings.json` (`DiffIgnorePatterns`) took longer than 2 seconds on one line, so the new configuration was not compared and not stored. The earlier backup is untouched. Tell the administrator: the pattern has to be made simpler. |
| Anything else | Pass the whole `Diagnostics:` line to the administrator. |

A backup that **looks cut off** (an IOS or IOS-XE configuration that does not end with `end`, or a copy less than half the size of the stored one) is refused with a `Message` that says so. So is an IOS or IOS-XE configuration **without a `hostname` line**: a switch shows such a short text to a login that does not have full rights. The previous backup is left untouched. Run it again; if it repeats, tell the administrator.

If the run ends with a line that starts `NOTE:` and says that a command **took longer than** so many seconds, nothing has failed yet. Tell the administrator: a command that reaches its time limit ends the session, and the jobs of that device that come after it are skipped. The limit for the note is `Throttle.SlowCommandSeconds` in `settings.json` (20 when the key is absent, 0 switches the note off, range 0 to 3600); the log has a `SlowCommand` line for each such command and a `CommandTime` line for every command.

When you pass a problem on, include the name of the newest file in the `Logs` folder and the text in the `Message` column of the results table.

## 8a. Palo Alto Networks firewalls (PAN-OS)

Add a firewall like a switch: `A` in the menu, platform `4` (`PaloAlto.PANOS`). The menu offers the group `Firewalls` for it. A firewall usually has its own login: at the credential question type a new name (for example `PanOS-Cred`). The menu then opens the vault (it may ask for the vault password), asks for that user name and password and stores them, before it offers to trust the SSH key. Trusting the key after `A`, or right after the first-time setup, stores the key only: no login is tried and no backup is run. `T` trusts the key and takes the first backup of one device; `N` backs up whenever you want. `L` in the menu stores the login for a device later; it never replaces a login that is already in the vault.

If your list has no `Firewalls` group, type `Firewalls` at the group question to create it.

What the tool types on a firewall for a backup and the sample jobs (a job or one-off command of your own can add other `show` commands, never anything else):

1. `set cli pager off`. It switches paging off for that one CLI session; it is not a change to the firewall's configuration. It is the only command starting with `set` that the tool can send, and only to a device whose platform is `PaloAlto.PANOS`.
2. `show config running`, and for the report jobs `show system info`, `show arp all`, `show mac all`, `show interface all`, `show lldp neighbors all`, `show clock`, `show admins`.
3. `exit`.

Good to know:

- **The tool never types `configure`.** It stays at the operational prompt (`admin@firewall>`). If a prompt ending in `#` ever appears on a firewall, the tool treats it as configuration mode, sends nothing more and closes the session.
- **One file per firewall.** PAN-OS has no startup-config, so a backup saves `running-config.txt` only, and the "unsaved changes" check does not apply. Changes that were made but not committed are not in the file.
- **The format is the one `show config running` prints** (blocks in braces). It is a record for comparing and reading. To restore a firewall, use an exported configuration from the firewall itself or from Panorama; this file is not a tested restore source.
- **The file contains the firewall's secrets as the firewall prints them** (password hashes, encrypted keys). Protect the backup folder as you would protect the firewall. The `C` check (secrets and weak settings) knows Cisco syntax only; for a firewall it lists one line saying that the checks were not applied. In reports and alert mails, lines with `phash`, `authpwd`, `privpwd`, `password`, `key` or `secret` are masked; other secret fields of PAN-OS may not be.
- **The login.** The account must be able to run `show config running`. The firewall asks for the password in a keyboard-interactive prompt; the tool answers it with the saved login. An account that needs a second factor at the SSH prompt cannot be used.
- **Report commands are best effort.** `show arp all`, `show mac all`, `show lldp neighbors all` and `show clock` ran on one standalone firewall and on no other; if yours refuses one, that job reports the refusal and the backup is not affected. Change them per firewall with `ProfileOverrides` in `inventory.json`.
- **`Report.Version` says that `Inventory` is not defined.** The job asks for the version and for the hardware list. A firewall answers both with `show system info`, so the tool runs it once, as `Version`, and the message of the job ends with `Not defined for this profile: Inventory`. That is not an error.
- **Firewalls managed by Panorama:** `show config running` may hold the local configuration only, without the policy and templates Panorama pushes. This was not checked. Until it is, do not treat the file as the whole configuration of such a firewall.
- The numbers in the report summary (ARP entries, MAC entries, neighbors) are left blank for a firewall; the collected output itself is in the report files.
- **A cut-off backup is refused.** A capture that starts with `config {` has to end with the closing brace of that block; if it does not, nothing is stored and the earlier backup stays. Braces that do not pair up are noted in the log, not refused, because a multi-line text such as a login banner can cause that.
- **`C` checks the saved file of a firewall** for a cut-off end, pager markers, control characters and a prompt or echoed command left in the text, and says so in one line when the file is clean.
- **What was tried on real hardware:** one standalone firewall: the login, paging off and the configuration backup worked, and the saved file was complete; every sample job ran on it as well, the report jobs included (with the files of 1.0.0). Not tried: Panorama, a firewall managed by Panorama, and a firewall in an HA pair (the prompt with `(active)` or `(passive)` is handled in the unit tests only).

## 9. For administrators

### 9.1 First-time setup on a PC

The vault and the list of trusted switches belong to one Windows account on one PC, so every new PC and every new person needs these steps.

The tool folder comes with a sample `settings.json`, `inventory.json` and `activities.json`. They hold `<PLACEHOLDER>` values, three empty groups and no switch: the setup adds your first switch, and `A` in the menu adds the others. The tool refuses to contact anything while the placeholders in `settings.json` are unfilled.

> **Copying a newer `src` folder over a tool folder you already use replaces those three files.** Copy your own `settings.json`, `inventory.json` and `activities.json` somewhere safe first, and put them back afterwards.

1. Run Setup. It needs no parameters:

   ```powershell
   pwsh -NoProfile -File .\Setup-PSCatTools.ps1
   ```

   It welcomes you, says what it will do and asks `Do you want to proceed (y/N)`. Then it looks for the three PowerShell modules the tool needs.

   - All three are there: it says so and ends. Nothing was changed.
   - Some are missing: it lists them, checks that the PowerShell Gallery can supply them, and asks `Install the ... missing module(s) automatically now (y/N)`. On `y` it installs them for your Windows account and ends. On any other answer it installs nothing and shows the commands to install them yourself.

   The screen shows plain text about each step. The detail, including everything the install commands print, goes to a log file in the tool's folder: `Setup-PSCatTools-<date>-<time>.log`. Add `-WhatIf` to see what it would install without installing anything.

2. Start the menu:

   ```powershell
   pwsh -NoProfile -File .\Manage-PSCatToolsDevices.ps1
   ```

   On a copy that is not set up yet, the menu says so and asks `Finish the setup now?`. It asks the same when the settings files are already filled in but your Windows account has no vault yet: a second person on this PC, or your own files copied to a new PC. On `y` it starts the second part of the setup (`Initialize-PSCatTools.ps1`), which does this, in this order:

   1. **Checks.** The PC, the tool files, `settings.json` and `inventory.json`. If something is not usable it stops and says why.
   2. **Question: the platform of your first device.** `1` = `Cisco.IOS` (IOS 15.x), `2` = `Cisco.IOSXE` (IOS-XE 16.x or 17.x), `3` = `Cisco.NXOS` (Nexus), `4` = `PaloAlto.PANOS` (Palo Alto firewall). `show version` on a Cisco switch tells you.
   3. **Question: the name of your device.** For example its host name.
   4. **Question: the address of that device.** An IPv4 address or a host name.
   5. **Changes.** Only now does it change anything: it creates the data folders and the vault, asks for the device login and stores it in the vault, and writes `settings.json` and `inventory.json` after saving a copy of each.

   The switch is added to the list and to the first group of `inventory.json`. (If `inventory.json` already has entries, the setup lists them instead and asks which one is your first switch.)

   Then the menu opens. Pressing Enter at question 2, 3 or 4 stops the setup with nothing changed, and the menu opens as it is. Answering `n` to `Finish the setup now?` opens the menu without the setup; it asks again at the next start.

   Good to know:

   - **The login of a Cisco switch must have privilege level 15 (admin rights) on every switch it is used for.** On IOS and IOS-XE its prompt ends in `#` right after login; on Nexus the account needs a role that may read the whole configuration. With a lower level the switch answers `% Invalid input` to `show running-config` and the backup fails. The login of a PAN-OS firewall needs a role that may run `show config running`.
   - To see the plan of the setup first, start the menu with `-WhatIf`: the menu passes it on, the questions are asked, and nothing is changed.
   - **If your Windows account already has a vault** from an earlier setup (for example a second copy of the tool), the setup lists it and asks, before it changes anything: `u` to use it, or `d` to delete and start new. The vault password belongs to the account, not to one copy, so with `u` you enter the one chosen then; a password the vault does not accept stops the setup with the two settings files unchanged. **`d` erases every login and secret your account keeps in that store, also those of other scripts or other copies of this tool, resets the store's settings to their defaults, and cannot be undone.** It also removes every vault name that pointed to that store, so that `PSCatTools` is the only one afterwards; vaults of another kind (another vault module) are never touched. The logins of all your devices are gone with it (the setup asks for one again; enter the others with `L`), and so is a vault password saved for the nightly run: save it again with `Save-PSCatToolsVaultPassword.ps1 -Force`. It happens only after you also type `DELETE`; then you choose a new password and enter the switch login again. Use it when the old password is lost.
   - On a new vault you create the vault password. Record it in a password manager: if it is lost, the vault has to be reset and every saved login entered again (`V` in the menu, section 4.9).
   - The screen shows what was done. Every detail row goes to `Initialize-PSCatTools-<date>-<time>.log` in the tool's folder. No password or login is written to either log.
   - Nothing is asked between the last question and the changes, so check the address before you press Enter. The address question refuses `y`, `n`, `q` and similar words, a number that is not a complete IPv4 address, and a name with an empty part between two dots or a part that starts or ends with a hyphen.
   - In `settings.json` only values that still hold a `<PLACEHOLDER>` are filled in. On a list that already has entries, every other switch whose address is still a placeholder is switched off; an entry that is switched off is not switched on.
   - If the modules are missing when the menu starts, it tells you to run `Setup-PSCatTools.ps1` first and ends.
   - The menu makes the offer only when the settings files sit in the tool's folder, and, for the switch, only when the list is empty or an entry still has a `<DEVICE_ADDRESS>` placeholder.
   - Started in Windows PowerShell 5.1, `Setup-PSCatTools.ps1` says that PowerShell 7.6 is needed and how to start it.
   - `Get-PSCatToolsPrereqs.ps1` checks the whole PC at any time and changes nothing; it may ask for the vault password.

3. Open the menu (section 3). `T` trusts the switch and takes its first backup, `A` adds the other switches. `N` tells you, before it contacts anything, which switches have no trusted key yet.
4. Check where the results will go with `P` in the menu. When `settings.json` names the folders as `%LOCALAPPDATA%\PSCatTools\...` (option 1), each account gets its own folder and nothing needs correcting. When it names one fixed folder (option 2), every person who uses it needs permission to read and write there. Setup does not change paths that are already filled in.
5. Look at who can read the backup folders (section 9.6), then run `D` in the menu.

Two copies of the tool that run under one Windows account share the trusted-switch list and, when they keep the names the setup suggests, the vault, the nightly task and the data folders.

### 9.2 The list of switches and the saved login

**Changing the list of switches.** Use the menu. Before every change it saves a copy named `inventory.json.pre-manage-<date>-<time>` and checks the result with the tool. To undo a change, copy the safety copy made at the time of that change back over `inventory.json`. That also undoes every change made after it. If you ever edit a `.json` file by hand, run the `-ValidateOnly` command from section 5 afterwards. A misspelled key in any of the three files is rejected (keys starting with `_` or `$` are ignored as comments).

**The saved login.** With the settings the setup writes, one login, stored as `Cisco-IOS-Cred` in the vault named `PSCatTools`, is used for every switch. To see that it is there (this reads its name and type only, and asks for the vault password):

```powershell
Get-SecretInfo -Name 'Cisco-IOS-Cred' -Vault 'PSCatTools'
```

To replace it, run the command below. **This changes the vault and overwrites the old login.** Enter a user name and password when asked.

```powershell
# CHANGE ACTION — replaces the saved switch login 'Cisco-IOS-Cred' in the vault 'PSCatTools'
Set-Secret -Name 'Cisco-IOS-Cred' -Vault 'PSCatTools' -Secret (Get-Credential)
```

**Trusting switches.** Use `T` in the menu. It stores the fingerprint you confirmed and then connects only to a switch that shows that exact key. Do not use the tool's `-TrustNewHostKeys` option for this, even where the tool's report suggests it: it accepts whatever key the switch presents. The menu's `T` works for switches on SSH port 22 only.

**A changed or replaced switch.** The menu never replaces a stored key. After you have checked the new key, the old entry for that address has to be removed by hand from the trusted list in `%USERPROFILE%\.poshssh\hosts.json`, and the switch trusted again with `T`. That removal is not built into these scripts.

### 9.3 Running and retrying

- **Leaving the job name out runs every job.** `-Command` runs one-off `show` commands as a built-in job named `AdHoc` through the same read-only guard; such a run leaves `status.json` and the list of outstanding failures alone and sends no alert. Because nothing is remembered from it, each such run with a wrong saved login is refused by up to 2 switches again, so do not repeat it when it reports refused logins. Do not name a job `AdHoc`.
- **Only one run can use a `Backups` folder at a time.** A second run stops with exit 3 and changes nothing. If no other run is active and the message persists, delete `Backups\.pscattools.run.lock`.
- **If the vault cannot be read at all**, the run stops with exit 3 and a clear message before contacting any switch.
- **Exit codes** are 0 ok, 1 failed, 2 blocked, 3 fatal; 2 outranks 1. They do not count failures carried over from earlier runs: use `OutstandingFailures` in `status.json` for that.
- **Failures stay listed until that switch and job run again.** `status.json` keeps a failure from an earlier run when the same switch and job were not part of the latest run (`CarriedOver` is `true` and `RunId` names the run it came from). A one-switch run, a fatal stop, or a retry of a different job does not empty the list. A run that leaves any behind prints `NOTE: n failure(s) from earlier runs are still outstanding`, and `S` in the menu lists them. An entry goes away when that switch and job run again (a new failure replaces it) or when the switch or job is removed or disabled.
- **`-RetryFailed` works per switch and job.** It re-runs each outstanding pair whose cause was `Network`, `Timeout`, a cut-off capture, `Interrupted` or `LoginSkipped`, and only for the jobs named in `-ActivityName`: `pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ActivityName 'Backup.Running' -RetryFailed`. `-ActivityName '*' -RetryFailed` retries everything outstanding. If nothing matches, it stops with exit 3, says which other jobs still have retryable failures, and leaves the list as it was. It never retries a host-key problem, and a switch that is listed with a refused login (`Authentication`) is left alone for every job, even when a later run only skipped it, because another try could lock the account. Once its login is fixed, run the jobs it failed in again; a normal run of every job clears them all.
- **A dropped connection fails at once** with `Network` instead of waiting for the command timeout. A switch that closes the connection before the login starts is also `Network`, so `-RetryFailed` picks both up.

### 9.4 The lockout guard

All switches start together and only the login step is held back. A saved login that several switches share is tried by at most as many switches at a time as may still refuse it. The limit is `Security.AuthFailureLimit` in `settings.json`: it is 2 when the key is absent, 0 switches the guard off, and the allowed range is 0 to 50. One wrong saved password is therefore refused by at most 2 switches in a run, also when the first switches on the list do not answer; the other switches that use it are not tried and show `LoginSkipped`. As soon as one switch accepts the login, the rest log in at once.

The switches tried first are ones that have been backed up before and have no outstanding failure; a switch whose login was refused in an earlier run is tried last. So if two switches at the top of the list start refusing a good login, one run is lost for the whole list, and from the next run those two fail on their own while everything else is backed up. A switch that does not answer holds up the ones behind it only until its connection attempt ends.

Set the limit to 1 if the account locks after very few bad tries. One thing the guard cannot see: a switch can count one refusal for each sign-in method it offers, so 2 switches can mean 4 refused logins.

### 9.5 Files the tool keeps for you

- **`status.json`** in the `Logs` folder is written for monitoring (exit code, counts, failures). It has a `State`: `Running` from just before the first switch is contacted (with `ExitCode` -1 and the planned items), then `Finished` or `Fatal`. It names the process that wrote it (`Pid`, `Host`), and while a run is going, `UpdatedUtc`, `DevicesDone` and `DevicesTotal` are refreshed each time a switch finishes. If a run is killed, the file stays at `Running`; the next run says so, lists what did not finish as `Interrupted`, and `-RetryFailed` re-runs it. A fatal error part-way through a run is handled the same way: switches that had finished keep their results and the rest are listed as `Interrupted`. A monitor should treat a `Running` state older than your longest run as a failed run. `D` in the menu fails its last check while the state is `Running`. If `status.json` cannot be read at the start of a run, the tool keeps a copy as `status.unreadable-<date>-<time>.json` in `Logs`, warns, and starts a new list.
- **`Logs\partial\`** holds one small record per switch, written the moment that switch finishes. Files left there mean a run was interrupted; the next run reads them, reports what did not finish and removes them.
- **`last-backup.json`** in each switch folder records when that switch was last backed up successfully, changed or not. A folder without it (for example one copied in from elsewhere) gets it at its next backup; until then the report says "not recorded yet" and does not call the switch overdue.
- **`owner.json`** in each switch folder records the inventory name and address of the switch the folder belongs to. A second switch that reports the same hostname fails with `FolderCollision` on every run. When the owner later reports a different hostname, the old name is free: another switch that reports it takes the folder over, and the result says which backup it was compared with. If the owner is gone instead (removed, disabled or unreachable), delete that folder's `owner.json` to hand the folder to the new switch. Its first backup is then compared with the files already in the folder, so expect one large change. A folder without an owner file is claimed by the first switch that backs up into it. A hostname change is recognised when the name on the menu and the address both stay the same; changing only the address, or only the name on the menu, keeps the folder. If the address or the menu name changes together with the hostname, the tool does not see a rename: the new folder starts with a first backup, and the old folder keeps its owner until its `owner.json` is deleted.
- **Old copies.** For each switch the tool keeps the 30 newest dated copies and removes any copy older than 365 days. The newest copy is always kept. Running and startup copies are counted separately. Both numbers are in `settings.json`.
- **The zip from `B`** holds, besides the configurations, each switch folder's `owner.json` and `last-backup.json`, the three JSON files of the tool and their `.pre-manage-` safety copies.

### 9.6 Where the data is, and who can read it

- **The three `Paths` entries in `settings.json` may contain a Windows environment variable between percent signs.** The tool replaces it at every start, so `%LOCALAPPDATA%\PSCatTools\Backups` means a folder in the profile of whoever runs it. A variable that is not set for the account stops the run with exit 3 and a message that names the entry. Because of that, a folder whose own name contains a pair of percent signs cannot be used.
- **`P` in the menu** switches between that per-account form (choice 1) and one fixed folder for everyone (choice 2). It refuses the top of a drive, a folder inside the tool's own folder, and Windows device names. It rewrites `settings.json` only if that file is saved as UTF-8. The vault and the list of trusted switches still belong to each Windows account, whichever folder is used.
- `Initialize-PSCatTools.ps1` writes the `%LOCALAPPDATA%` form into `settings.json` unless `-DataRoot` is given, and creates no folders when `settings.json` already points at another folder.
- **Permissions.** Saved configurations hold passwords. Run `Get-PSCatToolsBackupRootAcl.ps1` to see who can read the backup folders (read only). `Protect-PSCatToolsBackupRoot.ps1` restricts them to you, SYSTEM and Administrators; it is a dry run unless you add `-Apply`, saves the old permissions first and asks you to type PROTECT. Before it asks, it refuses a folder that is the top of a drive or of a share, a profile or system folder, a path in an unusual spelling (a device path, an administrative share such as `C$`, a short 8.3 name, a `.` or `..` part), and a folder that is, or lies below, a symbolic link or a junction. Both check the folders of the account that runs them: the first says `NOTHING CHECKED` and exits with 2 when none of the folders exists for that account, which is what happens if an administrator runs it under a different account while the folders follow the profile. The tool also warns at the start of a run if Users, Everyone or Authenticated Users can read `Backups`.
- **The HTML report masks lines that look like secrets**, including plain-text HSRP, VRRP and GLBP passwords. The stored `.diff` and configuration files are raw.

### 9.7 A nightly backup with nobody at the keyboard

Sign in as the account that should run the backups (the vault, the trusted switch keys and the saved file below all belong to one Windows account), then do these three steps in order. Steps 1 and 3 change nothing.

1. Look: `pwsh -NoProfile -File .\Get-PSCatToolsNightlyTask.ps1`. Before the change it reports that the task and the password file do not exist yet.
2. Change, twice, in this order. Each script shows its plan with `-WhatIf` and changes nothing until you run it again without `-WhatIf`. The second script stops unless the file from the first one exists, so finish the first (with `-WhatIf`, then without) before you start the second.
   - `pwsh -NoProfile -File .\Save-PSCatToolsVaultPassword.ps1 -WhatIf` saves the vault password in a file that Windows encrypts for this account on this PC. The vault keeps its password. Anyone who can run programs as this account on this PC can then unlock the vault, so use an account that only you or the task use.
   - `pwsh -NoProfile -File .\Register-PSCatToolsNightlyTask.ps1 -At <REPLACE_START_TIME> -LogonType Password -WhatIf` creates the daily task. The start time (hours and minutes, 24-hour clock) is your choice; there is no default. `-LogonType Password` runs it even when nobody is signed in (Windows asks for the account's Windows password once and Task Scheduler keeps it); `-LogonType Interactive` stores no Windows password but runs only while the account is signed in. For more than one job, give the names in one string: `-ActivityName 'Backup.Running,Report.Mac'`. The task also runs on battery power; add `-WakeToRun` if the PC sleeps at night and should be woken for it.
3. Verify: `pwsh -NoProfile -File .\Get-PSCatToolsNightlyTask.ps1 -TestUnlock`. No line should say `CHECK`, and the last line should read `RESULT: every check is OK`. After the first night, "Last result" should be 0, or 1 if a switch failed.

### 9.8 Alerts

E-mail and webhook alerts (`Alerting` in `settings.json`) are switched off in the sample settings. Once filled in and switched on, an alert is sent when a configuration changed, a switch failed or a command was refused by the read-only guard (the sample trigger, `OnChangeOrError`), when failures from earlier runs are still outstanding, when a switch has not been backed up successfully for more than `Report.StaleBackupDays` days (2 when the key is absent; 0 switches it off), and when a run that was started with `-VaultPasswordFile` (the nightly task) stopped with a fatal error. That includes a nightly start that found another run still going. A fatal stop caused by the vault cannot send an alert that needs a secret from the vault, so also watch the task's last result (section 9.7, step 3) or the age of `Logs\status.json`.

### 9.9 Checking the scripts themselves

- **Integrity.** The tool compares the `.ps1` and `.psm1` files with `SHA256SUMS.txt` at every start and prints a warning on a mismatch. `-RequireIntegrity` makes it fatal (the nightly task uses it). This catches accidental change only, because anyone who can edit the scripts can edit the sums. Regenerate the sums after you change a script on purpose (the check script below prints the command).
- **`PSCatTools.Common.psm1` must sit next to the scripts.** Every script loads it.
- **The saved-config check can also be run directly**, for example `pwsh -NoProfile -File .\Get-PSCatToolsConfigAudit.ps1 -Show Secrets -MinimumLevel High`, `-Find 'ip helper-address'`, or with `-OutFile` to write the result to a new `.txt` or `.csv` file (it never overwrites a file). Its output names where the weak spots are, so treat such a file as sensitive.
- **Automatic checks.** In the repository, `tests/Invoke-PSCatToolsChecks.ps1` parses every script, runs PSScriptAnalyzer, compares the files with `SHA256SUMS.txt` and runs the unit tests. It changes nothing. GitHub runs it on every push, on a Windows and on a Linux runner (`.github/workflows/checks.yml`).

### 9.10 Other notes

**Pre-flight exit code 2.** `-ValidateOnly` ends with 2 when the read-only guard would refuse a command, and also when a device is on a platform file of your own that is not approved or not valid. Its last lines say which of the two it is.

**PowerShell policy.** If this PC enforces a policy that puts PowerShell in Constrained Language mode, these scripts will probably not work unless the policy allows them.

**More detail.** The [setup guide](setup-guide.md) explains how the tool keeps itself read-only, the design decisions and known limits, and how to restrict the switch login on the switches themselves. The [changelog](../CHANGELOG.md) says what was checked before each release, and what was not.

### 9.11 Platform files: device types, and adding one

What the tool knows about a device type is in one JSON file per type, its platform file: the prompt, the command that switches paging off, the commands for the backup and for each report item, how a complete configuration is recognised, and how the device says that it rejected a command. The four that come with the tool are in the folder `platforms` next to the scripts. A file holds data only; nothing in it is ever run, and the read-only guard still checks every line before it is sent.

**Nothing changes for the devices you already have.** `VendorProfile`, `Profiles`, `ProfileOverrides` and `CommandsByVendor` keep their names and meaning. The sample jobs `CLI.Health` and `CLI.DeviceAuthDiscovery` now name a command set (`"CommandSet": "Health"`); the lists themselves moved into the platform files. A copy of `activities.json` from an earlier release, with `Commands` and `CommandsByVendor`, works as before.

**A device type of your own** is one more file, in the folder `platforms.local` beside `settings.json`. [docs/platform-guide.md](platform-guide.md) says what a file can hold, and `docs/platform-template.json` is a commented start. In short:

1. Copy the template to `platforms.local\<Name>.json` and fill it in.
2. Check it without a device: `pwsh -NoProfile -File .\Test-PSCatToolsPlatform.ps1 -Path .\platforms.local\<Name>.json` (add `-SessionFile` to replay a saved session).
3. Approve it: menu, `W`, choose the platform. The menu shows every command the file can make the tool send, what else the file decides (for example which lines are ignored when two configurations are compared), and any broad permission it asks for. Type the name of the platform to approve it.
4. Add the device with `A` and choose the new platform.

**The approval** is the SHA-256 hash of the file, stored under `ApprovedPlatforms` in `settings.json`. If the file changes, the approval ends: devices of that platform fail with `PlatformNotApproved` and are not contacted, and all other devices still run, so one edited file cannot stop a nightly backup. Approve the file again with `W` after you have read what changed. The approval is kept in the same folder as the file, so it guards against an unread edit, not against someone who can write to that folder: keep write access to the settings folder to the administrators of the tool.

**What a file cannot do.** It cannot allow a command the guard blocks (`set`, `delete`, `configure`, `reload`, redirects, unsafe pipes), it cannot name a paging command other than the two the tool knows (`terminal length 0`, `set cli pager off`), it cannot switch the configuration-mode alarm off, and it cannot make the built-in secret rules hide less. For a file of your own, only the commands it lists can be sent unless it sets `AllowAnyShow` to `true`; the menu shows that as a broad permission before you approve. Commands that do not start with `show` (a file lists them as `ExtraReadOnlyCommands`) must start with `display`, `get` or `list`; any other first word is refused. The tool cannot know what such a command does on your device: read the list the menu shows before you type the name.

**Looking at the files without the menu** (offline; nothing is contacted or written): `pwsh -NoProfile -File .\Invoke-PSCatToolsReadOnly.ps1 -ListPlatforms`.

**The saved-config check** (`C`) now goes by the platform each backup recorded in `last-backup.json`. A folder whose last backup was taken with an earlier release is judged from its text, as before, until its next backup.
