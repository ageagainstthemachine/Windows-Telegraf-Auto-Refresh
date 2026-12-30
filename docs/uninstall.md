# Uninstall

## Which one do you have?

In File Explorer, open `C:\Program Files\Telegraf`, and look at the files. Windows may hide the last part of the names, such as `.cmd`.

| You find | It is | Go to |
|---|---|---|
| `settings.json` and `Update-TelegrafConfig.ps1` | This version | [Remove this version](#remove-this-version) |
| `restart_telegraf.cmd` | The old scripts of this project | [Remove the old scripts first](#remove-the-old-scripts-first) |
| Neither, or there is no such folder | Look in the program **Services** for **Telegraf Data Collector Service**. If it is there, Telegraf was installed in another way. | [Remove a Telegraf that was installed in another way](#remove-a-telegraf-that-was-installed-in-another-way) |

The old scripts also have a scheduled task named `Restart_Telegraf`, in the folder `Misc` of **Task Scheduler**. If you only find that task, treat it as the old scripts too.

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

### Remove everything in InfluxDB too

This is optional. Do it after the uninstallation, and only for things that no other computer uses.

**The token.** Delete it if only this computer used it: [Switch a token off, or delete it](security.md#switch-a-token-off-or-delete-it). One that InfluxDB made together with a config has a description such as `WRITE windows bucket / READ Windows computers telegraf config`.

**The config.** Other computers that use it can no longer download it after this. They keep running on the copy they have.

1. Go to **Load Data > Telegraf**.
2. Click the trash icon of the config, then **Confirm**.

**The bucket.**

> [!WARNING]
> Deleting a bucket deletes all metrics in it, from all computers. This can't be undone.

1. Check first which computers use it: in the **Data Explorer**, choose the bucket under **From**, set a long time range, and look at the names under `host` in a filter. Other programs can write to the bucket too, without a `host`.
2. Go to **Load Data > Buckets**.
3. Click the trash icon of the bucket, then **Confirm**.

**On the Windows computer,** you can delete the downloaded zip files and the folders you extracted them to.

## Remove the old scripts first

Version 2 can't replace the older batch scripts of this project. Remove them first, then install version 2.

> [!WARNING]
> **Don't run an `uninstall_telegraf.cmd` from before version 1.0.0.** It can delete the folder it is run from, with everything in it. Use the one from version 1.0.0. It is right for all versions of the old scripts, so you don't have to know which one you have.

Follow these steps in this order:

1. In InfluxDB, get what version 2 will need, and keep it in Notepad:
   - **A new token.** Every user of the computer could read the old one. [Create it by hand](security.md#create-a-token-by-hand), with a description that you recognize, such as `Telegraf version 2`. Don't delete the old token yet.
   - **The address of the config.** It is under **Load Data > Telegraf > Setup Instructions** next to the config, in the line that starts with `telegraf --config`. If it contains `localhost`, [change that part](configuration.md#the-address-of-the-config).
2. Download `Windows-Telegraf-Auto-Refresh-1.0.0.zip` from the [page of version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases/tag/v1.0.0), and extract it into a new folder.
3. In that folder, double-click `uninstall_telegraf.cmd`, and choose **Yes**. It removes the task, the service, the token variable and the installed files. **You should see** `Complete!` If you see `ERROR:`, do what the message says.
4. Look in `C:\Program Files`. If there is still a folder `Telegraf`, it contains files that the scripts didn't install, or it was open somewhere. Move what you want to keep, then delete the folder. Version 2 doesn't install while it exists.
5. Install version 2 with the new token: [Getting started, part 2](getting-started.md#part-2-install-on-the-windows-computer). You already have a config, so you don't need part 1.
6. [Check that metrics arrive](getting-started.md#part-3-check-that-metrics-arrive).
7. If other computers still use the old token, give them new ones first. Then [delete the old token](security.md#switch-a-token-off-or-delete-it) in InfluxDB.

More about version 1.0.0 is in [its own instructions](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md).

## Remove a Telegraf that was installed in another way

The installer and the uninstaller never touch a Telegraf that they didn't install. There can be only one service named `telegraf`, so remove the other one if you want to use this project:

1. Save its config if you still need it. It is often in `C:\Program Files\Telegraf\telegraf.conf` or `C:\Program Files\InfluxData\telegraf\telegraf.conf`.
2. In a PowerShell window as administrator, find out where it is installed:

   ```powershell
   (Get-CimInstance Win32_Service -Filter "Name='telegraf'").PathName
   ```

3. Remove it in the way it was installed. If it was installed by hand with `telegraf.exe`, this stops and removes the service. It works if the Telegraf that is installed now is version 1.31 or newer. Replace the path with the one from step 2, up to `telegraf.exe`:

   ```powershell
   Stop-Service telegraf
   & 'C:\Program Files\InfluxData\telegraf\telegraf.exe' service uninstall
   ```

   To see the version of the installed Telegraf, run the same `telegraf.exe` with `--version`. For an older one, use `--service uninstall` instead of `service uninstall`.

4. If there is a folder `C:\Program Files\Telegraf`, rename or delete it.
