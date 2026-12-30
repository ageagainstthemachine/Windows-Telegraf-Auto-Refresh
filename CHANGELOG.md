# Changelog

All notable changes to this project are described here. Versions follow [Semantic Versioning](https://semver.org).

## [2.0.0]

New PowerShell scripts replace the batch scripts. They work with current versions of Telegraf, protect the token, and only restart Telegraf when the configuration has changed and works.

**Start here:** [Getting started](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v2.0.0/docs/getting-started.md) explains every step, also if you have never used InfluxDB or PowerShell.

**If you have the old batch scripts installed,** [remove them first](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v2.0.0/docs/uninstall.md#remove-the-old-scripts-first). Version 2 doesn't replace them by itself.

It is tested automatically on Windows Server 2022 and 2025, with Telegraf 1.32.0 and 1.41.0. It has not been tested on Windows 10 or Server 2016. Windows 8, 8.1 and Server 2012 need version 1.0.0.

### Added

- New PowerShell scripts for Windows 10, Server 2016 and newer, with Telegraf 1.32 and newer:
  - `Install-TelegrafAutoRefresh.ps1` takes its settings as parameters, and asks for the token without showing it, or reads it from a file.
    Run it again to change the address, token, interval or `telegraf.exe`, or without parameters to move to newer versions. If anything fails, everything is put back as it was.
  - `Update-TelegrafConfig.ps1` runs every hour, and restarts Telegraf only if the configuration has changed and is valid. It writes changes, rejected configurations and failures to the event log.
    If Telegraf doesn't keep running on a new configuration, it goes back to the previous one. It also starts a stopped Telegraf, and finishes an update that was interrupted.
  - `Uninstall-TelegrafAutoRefresh.ps1` removes everything the installer added, and nothing else. It doesn't matter if parts are already missing.
  - `Install.cmd` and `Uninstall.cmd` start these with a double-click.
- New documentation: a step-by-step guide for beginners, and pages about settings, unattended installation, security, troubleshooting and uninstalling. It is also in the zip file.

### Changed

- Only administrators and SYSTEM can read the token and the configuration. There is no machine-wide variable anymore.

### Removed

- The batch scripts. They stay available in version 1.0.0.

## [1.0.0]

First release. It is the original batch scripts with their serious bugs fixed, for Telegraf 1.27.x and older.

It is tested automatically on Windows Server 2022 and 2025. It has not been tested on Windows 8, 8.1 or Server 2012.

If you installed with the scripts from before this release, remove that installation with the **new** `uninstall_telegraf.cmd`, then install again. Do not run the old uninstaller: it can delete the folder it is run from.

### Fixed

- The uninstaller could delete the folder it was started from, with everything in it. It now deletes only the files the installer put in `C:\Program Files\Telegraf`, and removes that folder only if it is then empty.
- The installer and uninstaller could overwrite or remove a Telegraf that was installed in another way. They now stop without changing anything.
- The hourly scheduled task could not start the restart script, because of a missing pair of quotes.
- The hourly restart stopped Telegraf even when the configuration could not be downloaded or loaded. It now checks first, and leaves Telegraf running if the check fails.
- The installer carried on after a failed step, and accepted the example token and URL. It now stops with a message.
- Installing when the scheduled task already existed waited for an answer to a prompt.

### Changed

- The token and URL are set once, at the top of `install_telegraf.cmd`.
- `restart_telegraf.cmd` takes the configuration URL as its argument.
- All three scripts end with exit code 0 on success and 1 on failure.
