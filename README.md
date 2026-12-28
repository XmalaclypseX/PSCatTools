# PSCatTools

[![PSCatTools checks](https://github.com/XMalaclypseX/PSCatTools/actions/workflows/checks.yml/badge.svg)](https://github.com/XMalaclypseX/PSCatTools/actions/workflows/checks.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Read-only configuration backups for Cisco IOS, IOS-XE and NX-OS switches and Palo Alto Networks (PAN-OS) firewalls, in PowerShell.

> **Status: early release.** The tool was developed and tested on Linux against simulated devices. On Windows (PowerShell 7.7) its author ran release 1.0.0: the setup, the menu, and backups and every sample job on three Cisco switches that use the `Cisco.IOS` profile and one standalone PAN-OS firewall. **Of the later releases, 1.1.1 was run there on the same four devices with every sample job (settings carried over from 1.1.0, not a new setup), 1.1.0 in part (the setup, the menu and a backup of the firewall), and 1.0.1 against simulated devices only.** **Not tried on real hardware in any release: IOS-XE, NX-OS, Panorama-managed firewalls and HA pairs.** The [changelog](CHANGELOG.md) says exactly what was checked and what was not. Try it on a non-critical device first.

Not affiliated with or endorsed by Cisco, or by the makers of any other configuration backup product.

## What this is

PSCatTools keeps a copy of the configuration of your Cisco switches on a Windows PC.

Each time it runs, it logs in to every switch on your list, saves the configuration to a file, and compares it with the copy from last time. You get a report that shows which switches changed and exactly which lines. If a switch fails, or someone changes one by mistake, you have the last good configuration to look at and to restore by hand.

It works with Cisco IOS, IOS-XE and NX-OS switches and with Palo Alto Networks firewalls (PAN-OS), over SSH. This guide says "switch" for all of them.

**What it does**

- Saves the running and the startup configuration of each switch, and keeps older copies.
- Shows what changed since the last backup, in a report you open in a browser.
- Collects reports on request: the MAC address table, ARP, neighbors, interface status, hardware inventory.
- Checks the saved configurations, without contacting a switch, for unsaved changes, weak settings and passwords stored in a readable form.
- Can run every night by itself, once the administrator has set that up.

**What it never does**

- **It never changes a switch.** It sends read-only commands (`show ...`, plus the few needed to open and close a session) and refuses to send anything else. It does not push a configuration back.
- It does not keep the device login in a file. The login sits in a password-protected vault on the PC.
- It does not log in to a switch whose SSH key you have not confirmed. You confirm each switch's key once.

**What you need**

- A Windows PC with PowerShell 7.6 or later. This is not the blue "Windows PowerShell" that comes with Windows; it is a separate, free download from Microsoft.
- Three PowerShell modules: Posh-SSH 4.0.0, Microsoft.PowerShell.SecretManagement 1.1.2 and Microsoft.PowerShell.SecretStore 1.0.6, or later. The setup offers to install them.
- A login on each device. On a Cisco switch it must be able to run `show running-config` and `show startup-config`; on a PAN-OS firewall, `show config running`.
- Network access from the PC to the switches over SSH, and, for the setup only, to the PowerShell Gallery (www.powershellgallery.com).

## Quick start

Seven steps to the first backup. The two setup steps say what they are about to do and ask before they change anything.

1. **Get the files.** Open **Releases** on this page, download **Source code (zip)** of the latest release and unzip it. Copy the `src` folder out of it to a place of its own, for example `C:\scripts\PSCatTools`. That copy is the tool folder: everything below happens in it, and all its files stay together.

   Do not run the tool inside a Git clone of this repository. The setup writes your switch addresses into `settings.json` and `inventory.json`, which Git tracks, and they could end up in a commit.

2. **Open PowerShell 7** and go to the tool folder. The window title says "PowerShell 7"; the command is `pwsh`.

3. **Unblock the files.** Windows marks files that came from the internet and may refuse to run them. This removes that mark from the files in this folder:

   ```powershell
   Get-ChildItem -LiteralPath . -Recurse -File | Unblock-File
   ```

4. **Run the setup.** It checks for three add-on modules the tool needs and offers to install the missing ones:

   ```powershell
   .\Setup-PSCatTools.ps1
   ```

   Answer `y` to go on, and `y` again if it offers to install.

5. **Start the menu:**

   ```powershell
   .\Manage-PSCatToolsDevices.ps1
   ```

   The first time, it says the tool is not set up yet and offers to finish. Answer `y`. It then asks:

   - **The platform** of your first switch: `1` = `Cisco.IOS` for IOS 15.x (for example a Catalyst 2960-X), `2` = `Cisco.IOSXE` for IOS-XE 16.x or 17.x (Catalyst 9000), `3` = `Cisco.NXOS` for Nexus, `4` = `PaloAlto.PANOS` for a Palo Alto firewall.
   - **The name** of your switch, for example its host name.
   - **The address** of that switch.
   - **A new vault password.** You make this up now. Write it down in a password manager: you are asked for it at every backup.
   - **The device login:** the user name and password the tool uses on the device. **On a Cisco switch that account must have privilege level 15 (admin rights)**; with less, the switch refuses `show running-config` and the backup fails. On a firewall the account must be allowed to show the configuration.

   The list of switches starts empty; the setup adds this first one.

6. **Take the first backup.** In the menu:

   - press `T`, choose the switch, and compare the SSH key it shows with the switch's own. When you confirm, the tool trusts that switch and backs it up.

7. **Look at the result.** Press `O` to open the report, or `S` for a short summary in plain words.

After that: `A` adds more switches, `N` runs a backup whenever you want one, and `R` removes one.

If something does not work, press `D` in the menu. It checks the PC step by step and gives a hint for each problem. Section 8 of the [user guide](docs/user-guide.md) lists the common messages.

## Documentation

| Document | What is in it |
|---|---|
| [User guide](docs/user-guide.md) | The menu, everyday tasks, where the results are and what they mean, what to do when something goes wrong, and the administrator's chapter (setup in detail, nightly run, folder permissions, alerts). |
| [Setup guide](docs/setup-guide.md) | Technical background: how the tool keeps itself read-only, design decisions, known limits, and how to restrict the switch login on the switches. |
| [Platform files](docs/platform-guide.md) | How to add a device type with one JSON file: what a file can hold, what it can never do, how to test it without a device, and how it is approved. [Template](docs/platform-template.json). |
| [Simulated switch](docs/simulated-switch.md) | A small SSH simulator for trying the tool without a real switch. |
| [Changelog](CHANGELOG.md) | What changed in each version, what was checked before release, and what was not. |

## Repository layout

| Folder | Contents |
|---|---|
| `src/` | The tool as you run it: the scripts, the shared module, the folder `platforms` (one JSON file per device type), the sample `settings.json`, `inventory.json` and `activities.json`, and `SHA256SUMS.txt`. |
| `docs/` | The guides listed above. |
| `tests/` | Pester unit tests, the check script and the simulated switch. |
| `.github/` | The workflow that runs the checks on every push, and the issue and pull request templates. |

## Testing

`tests/Invoke-PSCatToolsChecks.ps1` parses every script, runs PSScriptAnalyzer, compares the scripts with `src/SHA256SUMS.txt` and runs the unit tests. It changes nothing and contacts no switch. GitHub runs it on every push and pull request, on Windows and on Linux.

**What has and has not been tested is stated in the [changelog](CHANGELOG.md) for every version.** Read the entry of the version you use before you rely on it.

## Contributing

Bug reports and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. **Never paste a real switch configuration, address, host name or login into an issue or a pull request.**

## Security

Saved configurations contain passwords and other secrets. See [SECURITY.md](SECURITY.md) for how the tool treats them and how to report a vulnerability privately.

## License

[MIT](LICENSE)
