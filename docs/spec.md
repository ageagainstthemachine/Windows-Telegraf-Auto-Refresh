# Specification

Status: **approved** (2026-12-29, R5 changed 2026-12-30)

## Summary

This project installs Telegraf as a Windows service and keeps its configuration in step with one stored in InfluxDB 2.

Today it does that by restarting the service every hour. Version 2 replaces the blind restart with a refresh that downloads the config, checks it, and restarts Telegraf only when there is a valid change.

The work ships as two releases:

| Release | Contents | For |
|---|---|---|
| **v1.0.0** | The existing batch scripts with their serious bugs fixed | Windows 8, 8.1 and Server 2012, which can't run current Telegraf |
| **v2.0.0** | New PowerShell scripts, which replace the batch scripts on `main` | Windows 10, Server 2016 and newer |

## Why this is still needed

Telegraf has its own option for this, `--config-url-watch-interval`, but it doesn't work with InfluxDB 2. In the Telegraf 1.41.0 source, it sends a `HEAD` request and compares the `Last-Modified` header, and gives up if the header is missing. The InfluxDB 2 source has no `HEAD` route for Telegraf configs and doesn't set that header.

## Goals

1. A config change in InfluxDB 2 reaches each machine without anyone touching it.
2. A bad config or an unreachable server never takes down a working Telegraf.
3. Telegraf restarts only when its config has changed.
4. Ordinary users on the machine can't read the InfluxDB token.
5. Installing works both by hand and unattended.
6. Every release is tested automatically and approved by a person.
7. Someone who has never used Telegraf or InfluxDB can install this by following the documentation.

## Non-goals

- A GUI or central management
- Downloading or updating Telegraf itself
- InfluxDB 1.x or 3.x
- Upgrading from the old batch scripts. Users uninstall them first.
- More than one Telegraf service per machine
- Code signing the scripts
- Running Telegraf as an account other than LocalSystem

## Requirements

### v1.0.0: fixes to the batch scripts

| ID | Requirement |
|---|---|
| L1 | The uninstaller deletes only the files the installer put in `C:\Program Files\Telegraf`, wherever it is run from. It never deletes the folder it was started from, or files it didn't install. |
| L2 | The scheduled task's command is quoted correctly for a path that contains spaces. |
| L3 | The hourly script checks that the config can be fetched and loaded before it stops Telegraf. If not, it leaves Telegraf running. |
| L4 | The installer stops with a clear message if a step fails, or if the example token or URL hasn't been replaced. |
| L5 | Creating and deleting the scheduled task never waits for an answer to a prompt. |

Nothing else in the batch scripts changes. They keep `--service install`, because Telegraf versions that run on Windows 8 have no replacement for it. They also keep the machine-wide token variable, and the README will say what that exposes.

### v2.0.0: install

| ID | Requirement |
|---|---|
| I1 | Takes the config URL, token, path to `telegraf.exe` and refresh interval as parameters. Nobody edits a script. |
| I2 | Accepts the token as a hidden prompt or from a file, never as plain text on the command line, where it could be logged. |
| I3 | Checks everything before changing anything: administrator rights, Windows and Telegraf versions, no older installation, and that the config downloads and is valid. |
| I4 | Installs the service with `telegraf.exe --config <file> service install --auto-restart`. |
| I5 | Creates a scheduled task that runs the refresh as SYSTEM. The default is hourly, with a random delay of up to 5 minutes. |
| I6 | Can be run again to change the token, URL or interval, or to replace `telegraf.exe`. |
| I7 | If it fails partway through a first install, it removes what it added. |
| I8 | Warns if the URL is `http://`, because the token is then sent unencrypted. |

### v2.0.0: refresh

| ID | Requirement |
|---|---|
| R1 | Downloads the config with the token, without following redirects, so the token only goes to the configured server. |
| R2 | If the config is unchanged, doesn't restart Telegraf. |
| R3 | Rejects a config that fails `telegraf config check`, or that has no inputs or no outputs. |
| R4 | Keeps the previous config. If Telegraf doesn't start and stay running on the new one, restores the previous config and starts Telegraf again. |
| R5 | Doesn't retry a rejected config until it changes on the server, or the refresh is run with `-Force`. It is also tried again after 24 hours, because the cause can be gone without a change on the server: the server that Telegraf sends to was down, or a file that the config names was missing on the machine. |
| R6 | If the download fails, leaves Telegraf and its config alone. |
| R7 | If Telegraf is stopped, starts it. If its service is disabled, leaves it alone. |
| R8 | Writes changes, rejections and failures to the Windows Application event log, never including the token or the config's contents. |
| R9 | Never runs twice at the same time. |

R3 needs its own check for inputs and outputs. In testing, `config check` in Telegraf 1.41.0 accepted an empty file, a config with no inputs and a config with no outputs, but its source shows that Telegraf refuses to run with them.

### v2.0.0: uninstall

| ID | Requirement |
|---|---|
| U1 | Removes the task, service, token, event log source and installed files. |
| U2 | Deletes only files the installer created, and removes the folder only if it is then empty. |
| U3 | Finishes cleanly if some parts are already missing. |

### Security

| ID | Requirement |
|---|---|
| S1 | The token is stored only for the Telegraf service, not as a machine-wide variable. |
| S2 | Only administrators and SYSTEM can read the token and the config files. |
| S3 | Only administrators and SYSTEM can change anything the scheduled task runs. |
| S4 | TLS certificates are always checked. There is no option to turn that off. |
| S5 | The docs recommend a separate token for each machine, with only the access it needs: read its Telegraf config, and write to its bucket. |

An administrator on the machine can still read the token. The docs will say so.

### Documentation

All documentation is rewritten for v2.0.0.

| ID | Requirement |
|---|---|
| D1 | A getting-started guide goes from nothing to metrics arriving, including creating the config and token in InfluxDB. It assumes no knowledge of Telegraf, InfluxDB or PowerShell. |
| D2 | Terms are explained where they first appear. |
| D3 | Each step says what the reader should see if it worked, and what to do if it didn't. |
| D4 | Separate pages cover how it works, all settings, unattended installs, security, troubleshooting and uninstalling. |
| D5 | Troubleshooting is organized by what the reader sees, and covers every event the refresh can log. |
| D6 | Every command in the documentation has been run as written. |
| D7 | Contributing, security reporting and releasing are documented for maintainers. |

## Architecture

```
InfluxDB 2                        Windows machine
+-----------------+   HTTPS   +-----------------------------------------+
| Telegraf config | <-------- | Scheduled task (SYSTEM, hourly)         |
+-----------------+   token   |   Update-TelegrafConfig.ps1             |
                              |     download > compare > check > swap   |
                              |        |                  |             |
                              |        v                  v restart     |
                              |   telegraf.conf ---> Telegraf service   |
+-----------------+           |                           |             |
| Bucket          | <---------------- metrics ------------+             |
+-----------------+           +-----------------------------------------+
```

Telegraf reads a local file, so it can start while InfluxDB is down.

### Scripts

| File | Purpose |
|---|---|
| `Install-TelegrafAutoRefresh.ps1` | Install, or change settings |
| `Update-TelegrafConfig.ps1` | One refresh. Run by the task, or by hand. |
| `Uninstall-TelegrafAutoRefresh.ps1` | Remove everything |
| `Install.cmd`, `Uninstall.cmd` | Double-click launchers that ask for administrator rights |

### What is stored on the machine

| Location | Contents | Who can read it |
|---|---|---|
| `C:\Program Files\Telegraf\` | `telegraf.exe`, the scripts and `settings.json` (URL and service name, no token) | Everyone |
| `C:\Program Files\Telegraf\config\` | Current, previous and last rejected config | Administrators, SYSTEM |
| `HKLM\SYSTEM\CurrentControlSet\Services\telegraf`, value `Environment` | `INFLUX_TOKEN=...` | Administrators, SYSTEM |

Windows passes the `Environment` value to that service only. Configs that use `$INFLUX_TOKEN` therefore keep working. By default, ordinary users can read service registry keys, so the installer must restrict this one.

**Tested on 2026-12-29** on Windows Server 2022 and 2025, with Telegraf 1.32.0 and 1.41.0, using a real service and a real standard user:

- Telegraf gets the token from this value, also after Windows restarts it following a crash.
- With the key restricted, a standard user can't read the value, change the key's permissions or read the memory of the Telegraf process. Before it was restricted, the same user could read the token.
- Starting, stopping, changing the start type and uninstalling still work, and none of them reset the permissions.
- **The order matters.** Restricting the key after the service is installed isn't enough. A standard user who opened the key before then can still read a token that is written later. The installer must create the key with its restricted permissions first, then install the service over it, then write the token.

Not tested: whether Windows keeps the permissions if it makes a backup copy of its service settings at a restart. This is checked in the manual test before v2.0.0.

## Supported versions

| | v1.0.0 | v2.0.0 |
|---|---|---|
| Windows | 8, 8.1, Server 2012 and 2012 R2 | 10, 11, Server 2016 and newer, 64-bit |
| Telegraf | Up to 1.27.x | 1.32 and newer |
| Shell | Batch | Windows PowerShell 5.1 |

Telegraf 1.28 moved to Go 1.21, which requires Windows 10 or Server 2016. `service install` arrived in Telegraf 1.31 and `config check` in 1.32.

## Testing

| Level | What it covers | Where |
|---|---|---|
| Lint | PSScriptAnalyzer | GitHub Actions |
| Unit | Decisions in the refresh, with downloads and services faked | GitHub Actions, Windows PowerShell 5.1 |
| End to end | Real install, refresh and uninstall, with real Telegraf and a small fake config server | GitHub Actions, Windows Server 2022 and 2025, with Telegraf 1.32 and a pinned current version |
| Manual | The release files against a real InfluxDB 2 server | The maintainer's Windows 11 machine, before v2.0.0 |

Nobody will have tested v1.0.0 on Windows 8, or v2.0.0 on Windows 10 or Server 2016, because no such machine is available. The README will say so.

## CI and releases

This follows the maintainer's other public repositories.

- **CI** runs on every pull request and on `main`. A single "CI passed" check is required before merging.
- **Release** is a button: **Actions > Release > Run workflow**. Nothing is released by merging.
- A **rehearsal** option goes through every step but publishes nothing.
- Before asking for approval, the workflow checks that it is running on `main`, CI passed on that commit, the version is new, the changelog has an entry for it, and the approval rule is switched on.
- It then builds the zip and shows the release notes. The zip can be downloaded and tried.
- **Nothing is published until the maintainer approves** the `release` environment. The files that were built before approval are the ones published.
- Each release has a zip, a SHA-256 checksum and a build provenance record. The zip doesn't include `telegraf.exe`.
- Actions are pinned to commit hashes, and workflows get only the permissions they need.

## Acceptance criteria

### v1.0.0

1. Running the uninstaller from a folder of unrelated files leaves that folder untouched.
2. The scheduled task starts the restart script, shown by the task's last result and a new Telegraf process.
3. With the config server stopped, the hourly script leaves Telegraf running.
4. The installer refuses to run with the example token or URL.

### v2.0.0

1. One command installs everything on a clean machine, and metrics arrive in InfluxDB.
2. After a config change on the server, the next refresh applies it.
3. With no change, a refresh leaves the Telegraf process ID the same.
4. Telegraf keeps running on its old config after each of these: server down, wrong token, web page instead of a config, invalid config, empty config, no inputs, no outputs.
5. A config that passes the checks but stops Telegraf from running is rolled back.
6. Telegraf starts after a reboot while the config server is down.
7. A standard user can't read the token or the config files, or change the scripts.
8. The token doesn't appear in the event log, script output, scheduled task or `settings.json`.
9. Uninstalling leaves nothing behind except files the installer didn't create.
10. A failed first install leaves no service, task or token.
11. The final manual test is done by following only the published documentation, and succeeds without outside help.

### Releases

1. A rehearsal reaches the approval step and publishes nothing.
2. A real run publishes only after approval, and the published checksum matches the zip.

## Assumptions

- The user has a config in InfluxDB 2 and a token that can read it.
- Machines can reach InfluxDB directly. Proxies aren't supported.
- An internal certificate authority is already trusted by Windows.
- Group Policy doesn't block unsigned PowerShell scripts.

## Decisions

- **License:** LGPL-2.1, the same as PSWinEventLogTool.
- **Branches:** the `development` branch, which is identical to `main`, is deleted. Changes use short-lived branches and pull requests.
