# Contributing

Thank you for helping. A few rules keep the tool safe to run against production switches.

## Before you open an issue or a pull request

- **Never include a real switch configuration, address, host name, login, key or log file.** Use made-up values and, in anything new, the documentation address ranges (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24). The simulated switch in `tests/fake-switch` gives you safe output to quote.
- **Do not run the tool inside your clone.** Its setup writes your addresses into `src/settings.json` and `src/inventory.json`, which are tracked. Work on a copy of `src`, look at `git status` before every commit, and never commit those two files with anything but the sample values.
- Say which version you run (the top entry of `CHANGELOG.md`, or the version shown in the HTML report) and which PowerShell (`$PSVersionTable.PSVersion`).

## Rules for changes

1. **The tool stays read-only.** A change must not make it possible to send a command that alters a switch. Changes to the command guard need tests for what is now allowed and what is still refused.
2. **No secret in a parameter, a file, a log or on the screen.**
3. **Scripts that change the PC say so** in their first line, support `-WhatIf`, and change nothing before the person has agreed.
4. **PowerShell 7.6 is the floor.** No `Get-WmiObject`. Files are written as UTF-8 without a byte order mark.
5. **Be honest about testing.** Every changelog entry says what was checked and what was not. Keep doing that.

## Run the checks

From the top of the repository, in PowerShell 7.6 or later:

```powershell
./tests/Invoke-PSCatToolsChecks.ps1
```

It needs the modules PSScriptAnalyzer and Pester, changes nothing and contacts no switch. It must end with `RESULT: all checks passed`. GitHub runs the same script on every push and pull request.

When you change a script on purpose, `src/SHA256SUMS.txt` has to be regenerated; the check script prints the command when a hash does not match. Script files keep Windows line endings (`.gitattributes` sees to that), so the hashes are the same in every checkout.

## Platform files

A device type is one JSON file in `src/platforms` (see `docs/platform-guide.md`). A pull request that adds or changes one of these files also regenerates `src/SHA256SUMS.txt`, which lists them as `platforms/<name>.json`, and says in the changelog on which device and software version the commands were tried, or that they were not. A platform file never needs a change to the command guard; a pull request that changes both is two pull requests.

## Recorded behaviour

`tests/PSCatTools.Recorded.Tests.ps1` compares what the tool does for the four platforms it ships with (the resolved profile, the answers of the read-only guard, and whole sessions against simulated devices inside the test) with copies recorded in `tests/data/golden`. A change that is not meant to alter behaviour must leave those files alone. When a change of behaviour is intended, record again and read the difference before you commit it:

```powershell
$env:PSCATTOOLS_RECORD = '1'; Invoke-Pester -Path ./tests/PSCatTools.Recorded.Tests.ps1; Remove-Item Env:PSCATTOOLS_RECORD
git diff -- tests/data/golden
```

The simulated devices of these tests answer with `tests/data/sim/answers.json`. That file is made from the simulator: after changing the canned answers in `tests/fake-switch/fakeios.py`, run `export_answers.py` in that folder and record again.

## Layout

- `src/`: the tool as it is run and released. Everything in it must work from one folder.
- `docs/`: the guides. Plain language first; the user guide is written for the people who run backups, not for developers.
- `tests/`: unit tests (`*.Tests.ps1`), the check script and the simulated switch.

## Versions

A version is a tag on `main` (for example `v1.0.0`), published as a GitHub release whose text is the changelog entry. Before tagging: set the version in `src/Invoke-PSCatToolsReadOnly.ps1` and `docs/setup-guide.md`, add the changelog entry with what was checked and what was not, regenerate the sums and run the checks. There is no separate download package; people take the `src` folder from the source zip of the release.
