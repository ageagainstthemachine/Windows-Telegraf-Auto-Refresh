# Troubleshooting

Find what you see:

| You see | Go to |
|---|---|
| The installer doesn't start, or closes at once | [Windows does not let the script run](#windows-does-not-let-the-script-run) |
| `ERROR:` while installing or changing settings | [Messages from the installer](#messages-from-the-installer) |
| `The server answered with status 401`, or another download error | [The config can't be downloaded](#the-config-cant-be-downloaded) |
| `The new config was rejected`, or `was skipped` | [A config was rejected](#a-config-was-rejected) |
| Telegraf stopped, or doesn't start | [Telegraf does not keep running](#telegraf-does-not-keep-running) |
| Everything seems fine, but there is no data in InfluxDB | [Telegraf is running, but no metrics arrive](#telegraf-is-running-but-no-metrics-arrive) |
| You changed the config, and nothing happens | [A changed config does not arrive](#a-changed-config-does-not-arrive) |
| An event from `TelegrafAutoRefresh`, or a **Last Run Result** of the task | [Exit codes and event IDs](#exit-codes-and-event-ids) |
| `ERROR:` while uninstalling | [Messages from the uninstaller](#messages-from-the-uninstaller) |

Some messages come from Windows and are then in the language of your Windows. The scripts' own messages are always in English.

## How to look

### Run a refresh by hand

This is the quickest way to see what is wrong, or to get a changed config at once. In a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\Telegraf\Update-TelegrafConfig.ps1"
```

It prints one of the [messages from the refresh](#messages-from-the-refresh). It takes a few seconds if nothing has changed, and a few minutes if it has to restart Telegraf. To see the [exit code](#exit-codes-and-event-ids), run this right after it:

```powershell
$LASTEXITCODE
```

To also try a config that was rejected before, add `-Force`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\Telegraf\Update-TelegrafConfig.ps1" -Force
```

### See what the refresh did

The refresh writes to the Application [event log](glossary.md#event-log) of Windows. In a PowerShell window, this shows the last 20 events:

```powershell
Get-EventLog -LogName Application -Source TelegrafAutoRefresh -Newest 20 | Format-List TimeGenerated, EntryType, EventID, Message
```

`No matches found` means that there are no events. That is normal if nothing has changed since the installation: a refresh that finds nothing to do writes no event.

Or with the mouse:

1. Click **Start**, type `Event Viewer`, and open it.
2. On the left, open **Windows Logs**, then click **Application**.
3. On the right, click **Filter Current Log...**.
4. Under **Event sources**, tick **TelegrafAutoRefresh**, and click **OK**.
5. Click an event to read it.

### See what Telegraf itself says

Telegraf writes to the same log, with the source `telegraf`:

```powershell
Get-EventLog -LogName Application -Source telegraf -Newest 20 | Format-List TimeGenerated, EntryType, Message
```

Look for entries with `Error` after `EntryType`. `Warning` and `Information` are usually harmless.

**If you only see that Telegraf starts and stops,** for example `Telegraf is running...`, the config doesn't tell it to write its other messages here. Add this line under `[agent]` in the config, [run a refresh by hand](#run-a-refresh-by-hand), wait a minute, and look again:

```toml
  logformat = "eventlog"
```

If a message starts with `The description for Event ID`, the real text is at its end, after `The following information is part of the event:`. This is normal after Telegraf has been removed, for example because an installation failed.

### See whether everything is there

```powershell
Get-Service telegraf
```

**You should see** `Running`. For the scheduled task, use a PowerShell window as administrator:

```powershell
Get-ScheduledTaskInfo -TaskName 'Telegraf Auto Refresh' | Format-List LastRunTime, LastTaskResult, NextRunTime
```

`LastTaskResult` is the exit code of the last refresh, from the table below. 267011 means that the task hasn't run yet, and 267009 that it is running now.

## Exit codes and event IDs

Each refresh ends with an exit code. The event ID is always 1000 more. Task Scheduler shows the exit code as **Last Run Result**, written as `0x0` to `0x5`.

| Exit code | Event ID | Event type | Meaning | What to do |
|---|---|---|---|---|
| 0 | 1000 | Information | The config was updated, a stopped Telegraf was started, or an interrupted update was finished. If there was nothing to do, the exit code is 0 too, but there is no event. | Nothing |
| 1 | 1001 | Error | The refresh failed in an unexpected way | See [Messages from the refresh](#messages-from-the-refresh) |
| 2 | 1002 | Warning | The config could not be downloaded | See [The config can't be downloaded](#the-config-cant-be-downloaded) |
| 3 | 1003 | Error | The new config is not valid | See [A config was rejected](#a-config-was-rejected) |
| 4 | 1004 | Error | Telegraf didn't keep running on the new config, so the previous one was put back | See [A config was rejected](#a-config-was-rejected) |
| 5 | 1005 | Error | Telegraf is not running | See [Telegraf does not keep running](#telegraf-does-not-keep-running) |

- With 2 and 3, Telegraf keeps its config and is not restarted. With 4, it runs on the previous config again.
- As long as InfluxDB still has a rejected config, each refresh ends with exit code 3 or 4 again, but normally without a new event.
- The installer and the uninstaller only use the exit codes 0 (it worked) and 1 (it failed), and write no events.

## Messages from the refresh

You see these when you run a refresh by hand, and in the event log. The first line says what happened, and the next lines say why.

| Message | Exit code | Meaning |
|---|---|---|
| `The config has not changed.` | 0 | Nothing to do |
| `The config was updated, and Telegraf was restarted.` | 0 | The new config is in use |
| `Telegraf was not running, and was started.` | Depends on the next line | Someone stopped it, or it crashed. If this happens often, [see what Telegraf says](#see-what-telegraf-itself-says). |
| `An interrupted update was finished, and Telegraf was restarted.` | Depends on the next line | The computer was switched off during an earlier refresh, for example. Nothing to do. |
| `The Telegraf service is disabled, so nothing was done.` | 0 | Someone disabled the service. To use it again, see [Pausing](configuration.md#pausing). |
| `The config could not be downloaded. Telegraf keeps the one it has.` | 2 | See [The config can't be downloaded](#the-config-cant-be-downloaded) |
| `The new config was rejected. Telegraf keeps the one it has.` | 3 | See [A config was rejected](#a-config-was-rejected) |
| `The server still has the config that was rejected before, so it was skipped. It is tried again when it changes, after 24 hours, or with -Force.` | 3 or 4 | See [A config was rejected](#a-config-was-rejected) |
| `Telegraf did not stay running on the new config, so the previous one was put back.` | 4 | See [A config was rejected](#a-config-was-rejected) |
| `Telegraf is not running as it should.` | 5 | See [Telegraf does not keep running](#telegraf-does-not-keep-running) |
| `Telegraf is not running, and could not be started.` | 5 | See [Telegraf does not keep running](#telegraf-does-not-keep-running) |
| `Run this in a PowerShell window that was opened with "Run as administrator".` | 1 | See [how to open one](glossary.md#powershell-window-as-administrator) |

These lines can follow, or come alone:

| Message | What to do |
|---|---|
| `The refresh failed.` | An unexpected error, exit code 1. The next line says which one. |
| `Another refresh or an installation is still running.` | Wait a few minutes, then try again |
| `The service telegraf is not installed.` | The service was removed. [Uninstall](uninstall.md), then install again. |
| `The service telegraf has no token.` | Enter it again: [change the token](configuration.md#changing-settings-later) |
| `telegraf.exe did not finish within 60 seconds.` | The computer is very busy, or a virus scanner holds up `telegraf.exe`. It is tried again at the next refresh. |
| `This could not be written to the event log:` | The rest of the refresh worked as it says above this line. If it keeps happening, uninstall and install again. |
| `A temporary file could not be removed:` | Nothing. The next refresh removes it. |

## Messages from the installer

The last line says what state the computer is in:

| Last line | Meaning |
|---|---|
| `Nothing was changed.` | Fix the problem, and run it again |
| `Nothing was installed.` | A first installation failed, and the computer is as it was before. Fix the problem, and run it again. The lines `Removing the installed files...` and `Done. Telegraf was removed.` further up are the installer cleaning up after the failed attempt. They don't mean that it worked, or that something else was removed. |
| `Everything was put back as it was.` | A change failed. The old settings are in use again. |
| `Not everything could be removed.` ... | Restart the computer, and run `Uninstall-TelegrafAutoRefresh.ps1` as in [Uninstall](uninstall.md#remove-this-version), from the folder you installed from. Then install again. |
| `Not everything could be put back.` ... | Run the installer again with the settings you want. If that fails, [uninstall](uninstall.md) and install again. |

`It was interrupted.` means that someone pressed Ctrl+C.

### Before it starts

| Message | What to do |
|---|---|
| `Administrator rights are needed.` ... | Double-click `Install.cmd`, or use a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator) |
| `This needs 64-bit Windows 10, Windows Server 2016 or newer.` | For Windows 8, 8.1, Server 2012 and 2012 R2, use [version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md). 32-bit Windows isn't supported. |
| `This is the 32-bit version of PowerShell. Run this in the normal, 64-bit one.` | Don't use **Windows PowerShell (x86)**. If a management tool starts it, see [Other tools](unattended-install.md#other-tools). |
| `Uninstall.cmd is missing. Extract the whole zip file, and run this from there.` (or another file) | You started it inside the zip file, or some files weren't copied. [Extract the zip file](getting-started.md#get-the-files) again. |
| `telegraf.exe was not found at` ... | Copy `telegraf.exe` into the folder of the installer: [Get the files](getting-started.md#get-the-files) |
| `This needs Telegraf 1.32.0 or newer, and` ... | [Download](getting-started.md#get-the-files) a newer Telegraf |
| ... `does not say which version of Telegraf it is.` | That file isn't Telegraf, or is damaged. Download it again. |
| `Cannot validate argument on parameter 'RefreshMinutes'.` ... | Use a number from 5 to 1440 |

### Something is already installed

| Message | What to do |
|---|---|
| `This computer already has a Telegraf service.` ... | [Remove that Telegraf](uninstall.md#remove-a-telegraf-that-was-installed-in-another-way) first |
| `Version 1 of these scripts is installed.` ... | [Remove the old scripts first](uninstall.md#remove-the-old-scripts-first) |
| `C:\Program Files\Telegraf already exists. Rename or delete it first.` | See [The folder already exists](#the-folder-already-exists) |
| `The scheduled task 'Telegraf Auto Refresh' already exists.` ... | Run the [uninstaller](uninstall.md#remove-this-version) from the folder you install from |
| `The installation in C:\Program Files\Telegraf is not complete.` ... | Files are missing. Run the [uninstaller](uninstall.md#remove-this-version) from the folder you install from, then install again. |
| `The registry still has the settings of a Telegraf service, in` ... | Restart the computer. If the message stays, see [Something is left in the registry](#something-is-left-in-the-registry). |
| `An earlier Telegraf left its event log registration behind, in` ... | See [Something is left in the registry](#something-is-left-in-the-registry) |

### The folder already exists

A first installation stops if there is a folder `C:\Program Files\Telegraf`, because its files could have been put there by anyone. If you don't know what it is, rename it rather than delete it. In a PowerShell window as administrator:

```powershell
Rename-Item 'C:\Program Files\Telegraf' 'Telegraf-old'
```

Then install again. If Windows says that the folder is in use, close all windows that show it, or restart the computer.

### Something is left in the registry

These commands delete what an earlier Telegraf left in the [registry](glossary.md#registry). Only use them if the installer named that key, and if you don't use another Telegraf on this computer. In a PowerShell window as administrator:

For the message about the **settings of a Telegraf service**:

```powershell
Remove-Item 'HKLM:\SYSTEM\CurrentControlSet\Services\telegraf' -Recurse
```

For the message about the **event log registration**:

```powershell
Remove-Item 'HKLM:\SYSTEM\CurrentControlSet\Services\EventLog\Application\telegraf' -Recurse
```

If it worked, there is no output. Then install again.

### The address, the token and the config

| Message | What to do |
|---|---|
| `The config URL must be a complete address that starts with https:// or http://.` | Use the whole address, such as `https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef` |
| `The config URL must not contain a user name or password.` | Remove the part before `@`. The token is all that is needed. |
| `The config URL must not contain a question mark or a number sign.` | Use the address from **Setup Instructions**, not the one in the address bar of your browser. See [The address of the config](configuration.md#the-address-of-the-config). |
| `The token is empty, or contains spaces, line breaks or other characters that a token never has.` | Copy the token again, without the words around it. Paste it with a right-click, not with Ctrl+V. With `-TokenFile`, the file must hold only the token. |
| `Cannot find path` ... `because it does not exist.` | The path after `-TokenFile` is wrong |
| `Windows PowerShell is in NonInteractive mode.` ... | It wanted to ask for something. Give both `-ConfigUrl` and `-TokenFile`. |
| `The server answered with` ..., or another network error | See [The config can't be downloaded](#the-config-cant-be-downloaded) |
| `The config has no inputs, so Telegraf would not run on it.` (or `no outputs`), `The config is not valid: it does not pass "telegraf config check".` | See [The installer rejects the config](#the-installer-rejects-the-config) |

Two warnings can appear. They don't stop the installation:

| Warning | Meaning |
|---|---|
| `The config URL starts with http://` ... | See [http or https](security.md#http-or-https) |
| `The machine-wide variable INFLUX_TOKEN is set` ... | See [How the token can still leak](security.md#how-the-token-can-still-leak) |

### While it installs or changes something

These start with `It failed while` and what it was doing.

| Message | What to do |
|---|---|
| `Telegraf stopped again` ... `seconds after it was started.` ..., `Telegraf could not be started:` ... | See [Telegraf does not keep running](#telegraf-does-not-keep-running) |
| `Telegraf could not be stopped:` ... | Telegraf may still be sending metrics to a server that doesn't answer. Wait a few minutes and try again, or restart the computer. |
| `Telegraf reported:` ... | Telegraf couldn't install its service. The rest of the line is its reason. Restart the computer and try again. |
| `Another refresh or an installation is still running.` | Wait a few minutes, and try again |
| `The installed config does not work with this telegraf.exe.` ... | The new Telegraf doesn't accept the config, for example because it no longer knows a setting. Correct the config in InfluxDB, then run the installer with both `-TelegrafPath` and `-ConfigUrl`. |
| `The service telegraf has no token. Add -ChangeToken to enter it again.` | Do that: [change the token](configuration.md#changing-settings-later) |
| `The Telegraf service is disabled, but still running. Stop it or enable it first.` | See [Pausing](configuration.md#pausing) |
| Access is denied, or a file is in use | A virus scanner or another program is in the way. Close other windows, and try again. |

### The installer rejects the config

A first installation keeps no copy of the config it rejected. To see what is wrong:

1. In InfluxDB, go to **Load Data > Telegraf**, and click the name of the config.
2. Look for these common mistakes:
   - The config has no line with `[[inputs.` or none with `[[outputs.`, or there is a `#` in front of them. This is so if you chose **Windows Performance Counters**.
   - It uses [a notation that isn't recognized](configuration.md#notations-that-are-not-recognized).
3. If you don't see it, [check the text with telegraf.exe](configuration.md#check-a-config-before-you-use-it).

If the config in InfluxDB looks right, the address may lead to a web page instead of the config. It must contain `/api/v2/telegrafs/`.

## Windows does not let the script run

| You see | What to do |
|---|---|
| `Windows protected your PC`, or a warning that the publisher could not be verified | The scripts aren't signed, so Windows can't tell who made them. If you downloaded them from [this project](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases), choose **More info**, then **Run anyway**, or **Run**. |
| `running scripts is disabled on this system` | Start the script with the full command, as on these pages: `powershell -NoProfile -ExecutionPolicy Bypass -File` and then the script. Or double-click the `.cmd` file. |
| `is not digitally signed`, although you used `-ExecutionPolicy Bypass` | [Group Policy](glossary.md#group-policy) of your organization only allows signed scripts. This project doesn't work then, and neither would its hourly refresh. Ask your administrator. |
| `The argument` ... `to the -File parameter does not exist.` | You started `Install.cmd` inside the zip file: [extract it](getting-started.md#get-the-files) first. Or PowerShell is in another folder: go to the right one with `cd`. |
| A message with `#requires` | You used PowerShell 7 or a very old version. Start the script with `powershell`, not `pwsh`. Windows 8 and older need [version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md). |
| You chose **No** when Windows asked for permission | The installer can't work without it. Start it again, and choose **Yes**. |

## The config can't be downloaded

Telegraf keeps running on the config it has. The next refresh tries again, and you don't have to do anything if the server was just down for a while. While it lasts, there is an event 1002 after every refresh.

### The server answered with a status number

| Status | Meaning | What to do |
|---|---|---|
| `400` | The ID at the end of the address is not valid | It must be 16 characters, only digits and the letters a to f. Compare it with [the address in InfluxDB](configuration.md#the-address-of-the-config). |
| `401` | The token is wrong, switched off or deleted, or it may not read this config | In InfluxDB, look under **Load Data > API Tokens** whether the token is there and active. To be sure, [create a new one and enter it](security.md#replace-the-token). |
| `403` | The InfluxDB user who created the token may be switched off | Create a new token with another user, and [enter it](security.md#replace-the-token) |
| `404` | There is no config with this ID | It may have been deleted. Compare the address with [the one in InfluxDB](configuration.md#the-address-of-the-config). |
| `500` and higher | The server has a problem | Look at the InfluxDB server, or ask the person who runs it |
| `The server answered with a redirect` ... | The server sends you to another address, for example from `http://` to `https://` | Find out the right address, and [change the config URL](configuration.md#changing-settings-later) |

### There was no answer

| The message contains | What to do |
|---|---|
| `The remote name could not be resolved` | The name of the server is misspelled, or this computer can't find it. |
| `actively refused it` | The computer was found, but nothing answers at that port. InfluxDB isn't running, or the port is wrong. If the address after it is `127.0.0.1` or `::1`, the address of the config contains `localhost`: use the real name of the server. |
| `The operation has timed out` | Nothing answered. A [firewall](glossary.md#firewall) may be in the way, or the server is off. |
| `The remote certificate is invalid` | This computer doesn't trust the certificate of the server, it has expired, or it is for another name. See [Certificates](security.md#certificates). |
| `The handshake failed due to an unexpected packet format.` | The address says `https://`, but the server only speaks `http://` |
| `The connection closed before the whole config had arrived.`, `The download took more than 60 seconds.` | The network is slow or unreliable. Try again. |
| `The server sent more than 5242880 bytes.` | That isn't a normal config. Check the address. |

To check from this computer whether the server can be reached, with the name and port of your server:

```powershell
Test-NetConnection influxdb.example.com -Port 8086
```

**You should see** `TcpTestSucceeded : True`. If it is `False`, the problem is the network, a firewall or the server, and not this project.

## A config was rejected

Telegraf is running on the config it had before. Nothing is broken, but your change isn't in use.

**What happens now:** the refresh skips this config, so that it doesn't fail again every hour. It is tried again when the config changes in InfluxDB, after 24 hours, or when you [run a refresh with `-Force`](#run-a-refresh-by-hand).

**Where it is:** a copy is in `C:\Program Files\Telegraf\config\telegraf.rejected.conf`. Only administrators can open that folder.

### Find the mistake

First look at the reason, in [the last event](#see-what-the-refresh-did) with the ID 1003 or 1004.

**`The config is not valid: it does not pass "telegraf config check".`** Let Telegraf say what is wrong. In a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator):

```powershell
& "C:\Program Files\Telegraf\telegraf.exe" config check --config "C:\Program Files\Telegraf\config\telegraf.rejected.conf"
```

The line with `E!` is the reason. Examples:

| It ends with | Meaning |
|---|---|
| `line 3: invalid TOML syntax` | A typing error on or just before that line, such as a missing quotation mark or bracket |
| `undefined but requested input: cpuu` | There is no input with that name |
| `configuration specified the fields ["percpuu"], but they were not used` ... | That input has no such setting. It can be misspelled, or your Telegraf is too old or too new for it. |

A warning (`W!`) about "Strict environment variable handling" is normal. If there is no line with `E!`, the cause is gone. Use `-Force`.

**`The config has no inputs, so Telegraf would not run on it.`** (or `no outputs`) There is no active section that starts with `[[inputs.` or `[[outputs.`. Look for a `#` in front of them, or [a notation that isn't recognized](configuration.md#notations-that-are-not-recognized).

**Event 1004,** `Telegraf did not stay running on the new config, so the previous one was put back.` The config is written correctly, but Telegraf stopped when it used it. Often an output can't connect, or an input needs a port that is already in use. [See what Telegraf itself says](#see-what-telegraf-itself-says) at the time of the event.

### Fix it

1. Correct the config in InfluxDB: **Load Data > Telegraf**, click its name, change the text, then **Save Changes** and **Save**.
2. [Run a refresh by hand](#run-a-refresh-by-hand), or wait for the next one.

**You should see** `The config was updated, and Telegraf was restarted.`

If you fixed something other than the config, such as the server that Telegraf sends to, run the refresh with `-Force`.

If you put the old config back in InfluxDB, you see `The config has not changed.` That is right: Telegraf was still using it.

## Telegraf does not keep running

You see one of these:

- `Telegraf stopped again` ... `seconds after it was started. The Application event log can have the reason, from the source telegraf.`
- `Telegraf could not be started:` ...
- `Telegraf is not running, and could not be started.`
- `Telegraf does not stay running on the new config, and not on the previous one either, which is in place again.`
- `Telegraf did not stay running on the new config, and there is no previous one to go back to.`

What to do:

1. [See what Telegraf itself says](#see-what-telegraf-itself-says). Look for an `Error` at the time it stopped.
2. Fix what it names. Common causes:

   | Cause | Fix |
   |---|---|
   | An output can't connect. The computer or program it sends to is off. | Start it, or remove that output from the config |
   | An input needs a port, a file or a program that is missing or in use | Correct that input in the config |
   | A virus scanner blocked or removed `telegraf.exe` | Allow it there, then [uninstall](uninstall.md) and install again |

3. If the installation failed, install again. Otherwise, [run a refresh by hand](#run-a-refresh-by-hand), with `-Force` if a config was rejected. It starts Telegraf.

`Telegraf could not be stopped:` ... means that it was still busy after two minutes, often because it tries to send metrics to a server that doesn't answer. The next refresh tries again.

## Telegraf is running, but no metrics arrive

1. In InfluxDB, check the bucket, and a time range that covers the last few minutes: [Check that metrics arrive](getting-started.md#part-3-check-that-metrics-arrive).
2. [See what Telegraf itself says](#see-what-telegraf-itself-says). Look for errors that contain `outputs.influxdb_v2`:

   | It contains | What to do |
   |---|---|
   | `actively refused it`, or a time limit | Telegraf can't reach the server. Look at `urls` in the config. If it says `localhost`, put in the real address of the server. |
   | `401` | The token may not write to this bucket. [Create a token](security.md#create-a-token-by-hand) for the bucket that the config names, and [enter it](security.md#replace-the-token). |
   | `404`, or `bucket "..." not found` | `bucket` or `organization` in the config is misspelled, or the bucket was deleted |
   | `certificate` | See [Certificates](security.md#certificates) |

3. If there are no errors, check the date and time of the computer. InfluxDB stores the metrics at the time the computer gives them.
4. Check that the `token` line in the config says exactly `token = "$INFLUX_TOKEN"`.

After you change the config, [run a refresh by hand](#run-a-refresh-by-hand).

## A changed config does not arrive

1. Did an hour pass, plus 5 minutes? The refresh runs every hour by default. To get it now, [run a refresh by hand](#run-a-refresh-by-hand), and read what it says.
2. `The config has not changed.` means that the computer already has what InfluxDB offers at the address it uses. Did you save the change, and is it the right config? This shows the address:

   ```powershell
   Get-Content 'C:\Program Files\Telegraf\settings.json'
   ```

   Compare the end of it with [the address in InfluxDB](configuration.md#the-address-of-the-config).

3. If it works by hand but not by itself, look at [the scheduled task](#see-whether-everything-is-there). If it doesn't exist, run the installer again, with the interval you want: [Changing settings later](configuration.md#changing-settings-later). If it is disabled, see [Pausing](configuration.md#pausing).

## Messages from the uninstaller

| Message | What to do |
|---|---|
| `Done. Telegraf was removed.` | It worked |
| `There is nothing to uninstall.` | It isn't installed, or was removed already |
| `C:\Program Files\Telegraf was kept, because it still contains something that the installer didn't put there.` | Look whether you still need those files. If not, delete the folder. |
| `C:\Program Files\Telegraf is empty, but could not be deleted:` ... | Close all windows that show the folder, then delete it |
| `Waiting for a refresh or an installation that is still running...` | Wait. It can take up to 10 minutes. |
| `Administrator rights are needed.` ... | Double-click `Uninstall.cmd`, or use a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator) |
| `This is the 32-bit version of PowerShell.` ... | Don't use **Windows PowerShell (x86)** |
| `The Telegraf on this computer was not installed with this version of the scripts. Nothing was changed.` | For the old scripts, see [Remove the old scripts first](uninstall.md#remove-the-old-scripts-first). Otherwise, see [Remove a Telegraf that was installed in another way](uninstall.md#remove-a-telegraf-that-was-installed-in-another-way). |
| `A refresh or an installation is still running.` ... | Wait until it is done, then run it again |
| `The scheduled task does not stop.` | Restart the computer, then run it again |
| ... `could not be deleted:` ... | A program is using the file. Close it, or restart the computer, then run it again. |
| `Windows has not removed the service yet, because a program such as Services or Task Manager has it open.` ... | Close those programs, or restart the computer. Then run it again. |
| `Windows could not delete the service:` ... | Restart the computer, then run it again |

## Still stuck?

[Open an issue](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/issues) with the exact message, your version of Windows and Telegraf, and what you did. **Remove tokens, and names or addresses that you want to keep private.**
