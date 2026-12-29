# Changelog

All notable changes to this project are described here. Versions follow [Semantic Versioning](https://semver.org).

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
