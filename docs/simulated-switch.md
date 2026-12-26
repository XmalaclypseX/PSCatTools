# The simulated switch

`fakeios.py` pretends to be Cisco IOS, IOS-XE and NX-OS switches, and a PAN-OS firewall (`"platform": "panos"`: keyboard-interactive login, `user@host>` prompt, operational commands only), over SSH, so the tool can be run end to end on a test machine without touching a real switch. The unit tests do not need it; it is for end-to-end runs.

It is not a real switch. The answers are canned text shaped like the real thing. It listens on loopback addresses (127.x) only and refuses any other address.

## Start it

The files are in the `tests/fake-switch` folder of the repository. Run the commands below from that folder.

It needs Python 3 and the `paramiko` package.

```
python -m venv venv
venv/bin/pip install paramiko          (Windows: venv\Scripts\pip install paramiko)
venv/bin/python fakeios.py lab.sample.json
```

Before the last line, set the environment variable `FAKE_SWITCH_PASSWORD` to any made-up text (in PowerShell: `$env:FAKE_SWITCH_PASSWORD = 'any-made-up-text'`; in a Unix shell: `export FAKE_SWITCH_PASSWORD='any-made-up-text'`), or give each switch a `password` in the lab file. Without one, the simulator stops and says so.

`lab.sample.json` lists three switches and one firewall on ports 2211 to 2214. Each entry: `name` (used for its log and state files), `bind` (a loopback address, 127.x.x.x; anything else is refused and the simulator does not start), `port`, `hostname`, `platform` (`ios`, `iosxe`, `nxos` or `panos`), and optionally `user` (default `backupuser`), `password` and `faults`.

The login password is whatever you put in `FAKE_SWITCH_PASSWORD` (or per switch in the lab file). Use a made-up one and store the same text in a test vault as the tool's saved login. Never use a real password here.

## Point the tool at it

Use a separate copy of `settings.json`, `inventory.json` and `activities.json` in a test folder (`-ConfigPath`), with a test vault and test data folders. In that `inventory.json`, give each test switch the `Address` and `Port` from the lab file. The menu's `T` works for SSH port 22 only, so it cannot trust the simulator on its ports 2211 to 2213. For the simulator, and only for it, let the first run trust the keys itself: add `-TrustNewHostKeys` to the tool's command line together with `-ConfigPath <your test folder>`. Never use that switch for a real device.

## What it records

`logs/<name>.cmdlog` lists every connection, every login attempt (accepted or `REJECTED`) and every line the tool typed. That is how a test proves that the tool sent only what it should.

## Faults

Put a JSON file in `state/<name>.json` to make that switch misbehave from its next connection on. Delete the file to make it healthy again. Examples: `{"auth_reject": true}` refuses the login, `{"tcp_silent": true}` accepts the connection and says nothing, `{"pager": true}` leaves the pager on, `{"drop_in": "show running-config"}` drops the connection during that command, `{"change": "real"}` changes the running configuration, `{"config_mode_after": "show version"}` answers that command with a configuration-mode prompt (the tool must stop there), `{"prompt_newline": true}` sends an empty line after every prompt, `{"echo_redraw": 6}` puts six lines with the prompt and the command again, a prompt on its own and an empty line in front of every answer (a command line that is redrawn while the command arrives), `{"near_empty": true}` answers `show running-config` with a few lines and `end` and no `hostname` line (what a login without full rights is shown), `{"slow_command": {"show clock": 3}}` waits three seconds before that answer. The rest are the `self.f.get(...)` and `f.get(...)` lookups in `fakeios.py`.

## A made-up device type

`"platform": "exampleos"` is a device type that no script of the tool knows: its prompt is `<hostname>>`, a prompt that ends in `#` is its configuration mode, and it answers `terminal length 0`, `show running-config`, `show version`, `show inventory`, `show arp`, `show mac table`, `show interfaces`, `show lldp neighbors`, `show clock` and `show users`; everything else gets `% Invalid input`. It exists to show that a platform file is all a new device type needs: copy `docs/platform-template.json` to `platforms.local\Example.OS.json` beside your test `settings.json`, add the report commands above, approve the file in the menu (option W), and give a device in `inventory.json` the platform `Example.OS`.
