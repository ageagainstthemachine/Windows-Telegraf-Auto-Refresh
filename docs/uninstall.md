# Uninstall

- [Remove this version](#remove-this-version)
- [Remove the old scripts first](#remove-the-old-scripts-first), before you install version 2
- [Remove a Telegraf that was installed in another way](#remove-a-telegraf-that-was-installed-in-another-way)

## Remove this version

1. Open File Explorer, and go to `C:\Program Files\Telegraf`.
2. Double-click **Uninstall** (`Uninstall.cmd`), and choose **Yes** when Windows asks for permission.

**You should see** `Done. Telegraf was removed.` Close the window with any key.

Or, in a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\Telegraf\Uninstall-TelegrafAutoRefresh.ps1"
```

This asks no questions, so it also works [unattended](glossary.md#unattended). The [exit code](glossary.md#exit-code) is 0 on success and 1 on failure.

**If it didn't work,** it shows a line that starts with `ERROR:`. Look it up in [Messages from the uninstaller](troubleshooting.md#messages-from-the-uninstaller). You can run the uninstaller again. It doesn't matter if some parts are already gone.

If `C:\Program Files\Telegraf` no longer has an uninstaller, use the one in the [zip file](getting-started.md#get-the-files) you installed from.

### What it removes, and what stays

| Removed | Not removed |
|---|---|
| The scheduled task `Telegraf Auto Refresh` | Events that were already written to the event log |
| The service `telegraf`, with the token | Files that you put in `C:\Program Files\Telegraf` yourself. The folder then stays too. |
| All installed files, including the config files | The metrics, the config and the token **in InfluxDB** |

### Delete the token in InfluxDB

If no other computer uses the same token, delete it on the server:

1. In InfluxDB, go to **Load Data > API Tokens**.
2. Find the token. One that was made together with a config has a description such as `WRITE windows bucket / READ Windows computers telegraf config`.
3. Click the trash icon in its row, then **Confirm**.

## Remove the old scripts first

Version 2 can't replace the older batch scripts of this project. Remove them first, then install version 2.

> [!WARNING]
> **Don't run an `uninstall_telegraf.cmd` from before version 1.0.0.** It can delete the folder it is run from, with everything in it. Use the one from version 1.0.0, which also removes older installations.

1. Write down the address and the token you use now, if you want to keep using them. They are near the top of the `install_telegraf.cmd` you installed with. The token is also in the machine-wide variable `INFLUX_TOKEN`, which this command shows:

   ```powershell
   [Environment]::GetEnvironmentVariable('INFLUX_TOKEN', 'Machine')
   ```

   Every user of the computer could read that token, so [a new one](security.md#replace-the-token) is better.

2. Download `Windows-Telegraf-Auto-Refresh-1.0.0.zip` from the [page of version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases/tag/v1.0.0), and extract it into a new folder.
3. In that folder, double-click `uninstall_telegraf.cmd`, and choose **Yes**. It removes the task, the service, the token variable and the installed files.
4. Look in `C:\Program Files`. If there is still a folder `Telegraf`, it contains files that the scripts didn't install. Move what you want to keep, then delete the folder. Version 2 doesn't install while it exists.
5. Install version 2: [Getting started](getting-started.md).

More about version 1.0.0 is in [its own instructions](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md).

## Remove a Telegraf that was installed in another way

The installer and the uninstaller never touch a Telegraf that they didn't install. There can be only one service named `telegraf`, so remove the other one if you want to use this project:

1. Save its config if you still need it. It is often in `C:\Program Files\Telegraf\telegraf.conf` or `C:\Program Files\InfluxData\telegraf\telegraf.conf`.
2. In a PowerShell window as administrator, find out where it is installed:

   ```powershell
   (Get-CimInstance Win32_Service -Filter "Name='telegraf'").PathName
   ```

3. Remove it in the way it was installed. If it was installed by hand with `telegraf.exe`, version 1.31 or newer, stop and remove the service like this. Replace the path with the one from step 2, up to `telegraf.exe`:

   ```powershell
   Stop-Service telegraf
   & 'C:\Program Files\InfluxData\telegraf\telegraf.exe' service uninstall
   ```

4. If there is a folder `C:\Program Files\Telegraf`, rename or delete it.
