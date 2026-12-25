# Security

## Reporting a vulnerability

Please do not open a public issue for a security problem. Use GitHub's private reporting instead: on the repository page, open the **Security** tab and choose **Report a vulnerability**. Describe what you found and how to reproduce it. **Do not include a real switch configuration, address, host name, login or key**; use made-up values.

Fixes are made on the latest version only.

## What the tool does to protect your switches and their secrets

- **It only reads.** Every command is checked against a read-only allow list before it is sent, and anything else is refused. The [setup guide](docs/setup-guide.md) describes the guard and its limits.
- **The switch login is kept in a password-protected vault** (Microsoft's SecretStore) of one Windows account, not in a file of this tool.
- **A switch is contacted only after you confirmed its SSH host key**, and only while it presents that key.
- **The HTML report masks lines that look like secrets.** The saved configurations and diffs are raw.

## What you have to protect yourself

- **The backup folders and any zip made from them contain passwords, keys and community strings.** Treat them like a password list, and restrict who can read them (user guide, section 9.6).
- **`settings.json` and `inventory.json` hold your addresses after setup.** Run the tool from a copy of `src` outside any Git clone, so that they cannot end up in a commit.
- **The log files and reports name your switches.** Do not attach them to an issue. The same goes for a file written by the saved-config check (`-OutFile`): it lists where the weak spots are.
- `SHA256SUMS.txt` detects accidental change of the scripts only. Anyone who can edit the scripts can edit the sums.
