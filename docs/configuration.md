# Configuration

There are two kinds of settings:

| What | Where you set it |
|---|---|
| **How this project works**: the address of the config, the token, the interval | With the installer. See [Installer parameters](#installer-parameters). |
| **What Telegraf does**: what it measures and where it sends it | In the config in InfluxDB. See [What the config must look like](#what-the-config-must-look-like). |

## Installer parameters

A parameter is a setting that you type after the name of a script. The installer is `Install-TelegrafAutoRefresh.ps1`. You can also double-click `Install.cmd`, which runs it without parameters.

| Parameter | Meaning | First installation, if left out | Later, if left out |
|---|---|---|---|
| `-ConfigUrl` | The [address of the config](#the-address-of-the-config) | It asks | Stays as it is |
| `-TokenFile` | A file that contains only the [token](glossary.md#token). There is no parameter for the token itself, because commands can be logged. **On an existing installation, this replaces the token**, without `-ChangeToken`. | It asks for the token | The token stays as it is |
| `-ChangeToken` | Ask for a new token, and replace the old one. Has no value. Not needed with `-TokenFile`. | Not needed | The token stays as it is |
| `-TelegrafPath` | The `telegraf.exe` to install | The one in the same folder as the installer | See [When telegraf.exe is replaced](#when-telegrafexe-is-replaced) |
| `-RefreshMinutes` | Minutes between two refreshes, from 5 to 1440 (a day) | 60 | Stays as it is |

The other scripts:

| Script | Parameters |
|---|---|
| `Update-TelegrafConfig.ps1` | `-Force` tries a config again that was [rejected](how-it-works.md#rejected-configs) before |
| `Uninstall-TelegrafAutoRefresh.ps1` | None |

These can't be changed: the folder `C:\Program Files\Telegraf`, the name of the service, and the account it runs as (SYSTEM). There can be only one Telegraf service on a computer.

### The address of the config

It looks like `https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef`. In InfluxDB, find it under **Load Data > Telegraf > Setup Instructions** next to your config, in the line that starts with `telegraf --config`. InfluxDB puts in the address that *your browser* used, so replace `localhost` with a name that the Windows computer can reach.

- It ends in the ID of the config: 16 characters, only digits and the letters a to f.
- It must start with `https://` or `http://`. With `http://`, [the token isn't encrypted](security.md#http-or-https).
- It can't contain a user name or password, `?` or `#`. Every user of the computer can read the address, so it must not hold anything secret.
- The server must answer at exactly this address. Redirects to another address are not followed, and [proxies](glossary.md#proxy) are not used.
- The config can be at most 5 MB, and must arrive within 60 seconds.

## Changing settings later

Run the installer again, with only the settings you want to change. Everything else stays as it is, including the token.

1. Open the folder with the installer that you [extracted from the zip file](getting-started.md#get-the-files). If you deleted it, download and extract it again. If you get a newer version, this also [updates the scripts](#what-running-the-installer-again-does). You don't need `telegraf.exe` for this.
2. Open a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator).
3. Go to that folder. Replace the path with yours:

   ```powershell
   cd 'C:\path\to\Windows-Telegraf-Auto-Refresh-2.0.0'
   ```

4. Run one of the commands below.

**Refresh every 15 minutes:**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -RefreshMinutes 15
```

**Use another config.** Replace the address with yours:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ConfigUrl 'https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef'
```

The installed token must be allowed to read the new config, and to write to the bucket in it. If it isn't, create a new token first, and add `-ChangeToken`.

**Change the token.** [Create the new one](security.md#replace-the-token) first. Then this asks for it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ChangeToken
```

**You should see** a line that starts with `Done. The config is refreshed every`. If Telegraf didn't need a restart, the next line is `Telegraf did not have to be restarted.`

**If you see `ERROR:`**, look up the message in [Messages from the installer](troubleshooting.md#messages-from-the-installer). If something fails, the installer puts everything back as it was, and the last line says so.

You can combine parameters in one command. To do this without questions, see [Change settings without questions](unattended-install.md#change-settings-without-questions).

### What running the installer again does

| You run it | Scripts | `telegraf.exe` | Settings and token |
|---|---|---|---|
| Without parameters, or by double-clicking `Install.cmd` | Replaced | Replaced if there is one in the installer's folder | Kept |
| With `-TelegrafPath` | Replaced | Replaced with that one | Kept, except what you give |
| With any other parameters | Replaced | Kept | Kept, except what you give |

**The scripts are always replaced** with the ones in the installer's folder. So use the folder of the version you want. An old folder would bring back old scripts.

Telegraf is restarted only if `telegraf.exe`, the token or the config is different. The config is downloaded only if you give `-ConfigUrl`, `-TokenFile` or `-ChangeToken`. So changing only the interval also works while the server is down.

### When telegraf.exe is replaced

Only in two cases: you give `-TelegrafPath`, or you give no parameters at all and there is a `telegraf.exe` next to the installer. In all other cases the installed one stays, so that changing the interval can't bring back an old Telegraf by accident.

If the new `telegraf.exe` doesn't accept the installed config, or doesn't keep running on it, the old one is put back.

## Updating

This works for a newer Telegraf, a newer version of this project, or both.

1. Download and extract the version of this project that you want, as in steps 1 to 6 of [Get the files](getting-started.md#get-the-files).
2. To keep the installed Telegraf, make sure that there is no `telegraf.exe` in that folder, and go on with step 3. To update Telegraf too:
   1. Open the [releases page of Telegraf](https://github.com/influxdata/telegraf/releases), and find the version you want.
   2. Click the file whose name ends in `_windows_amd64.zip` to download it, such as `telegraf-1.41.0_windows_amd64.zip`. Next to it is its SHA256, a [checksum](glossary.md#checksum).
   3. Check the download. In a PowerShell window, with the name of your file:

      ```powershell
      (Get-FileHash "$HOME\Downloads\telegraf-1.41.0_windows_amd64.zip").Hash
      ```

      **You should see** the same letters and digits as on the releases page. Capital or small letters don't matter. If they differ, delete the file and download it again.
   4. Open the zip file. It contains a folder, such as `telegraf-1.41.0`, with `telegraf.exe` in it. Copy only `telegraf.exe` into the folder from step 1, next to `Install.cmd`.
3. Double-click `Install.cmd`, and choose **Yes**.

**You should see** a line that starts with `Done. The config is refreshed every`. It doesn't ask for the address or the token. If it does ask, there is no installation on this computer yet: press Ctrl+C to stop.

Read the [changelog](../CHANGELOG.md) before you move to a newer version of this project. Telegraf has [its own](https://github.com/influxdata/telegraf/blob/master/CHANGELOG.md).

To see which Telegraf is installed:

```powershell
& "C:\Program Files\Telegraf\telegraf.exe" --version
```

## Pausing

Run these in a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator).

**Stop refreshing, but keep Telegraf running:**

```powershell
Disable-ScheduledTask -TaskName 'Telegraf Auto Refresh'
```

To start refreshing again:

```powershell
Enable-ScheduledTask -TaskName 'Telegraf Auto Refresh'
```

**Stop Telegraf itself.** Just stopping it isn't enough, because the next refresh starts it again. Disable the service too:

```powershell
Set-Service telegraf -StartupType Disabled
Stop-Service telegraf
```

To start it again:

```powershell
Set-Service telegraf -StartupType Automatic
Start-Service telegraf
```

While the service is disabled, a refresh does nothing. The installer keeps both of these as they are when you change other settings.

## What the config must look like

The config is a text in a format named [TOML](glossary.md#toml). This is a complete one:

```toml
[agent]
  interval = "10s"
  flush_interval = "10s"
  logformat = "eventlog"

# Where to send the metrics
[[outputs.influxdb_v2]]
  urls = ["https://influxdb.example.com:8086"]
  token = "$INFLUX_TOKEN"
  organization = "example-org"
  bucket = "windows"

# What to measure
[[inputs.cpu]]
  percpu = true
  totalcpu = true

[[inputs.mem]]

[[inputs.disk]]
```

To edit it in InfluxDB, go to **Load Data > Telegraf**, click the name of the config, change the text, and click **Save Changes**, then **Save**.

- It needs **at least one input** (something to measure) and **at least one output** (a place to send it). Lines that start with `#` are comments, and don't count.
- **`urls`** must be an address that the Windows computer can reach. InfluxDB fills in the address your browser used. If that is `localhost`, change it.
- **`token`** must stay `"$INFLUX_TOKEN"`, with the quotation marks. Telegraf replaces it with the token you gave the installer.
- **`logformat = "eventlog"`** makes Telegraf write its messages to the [event log](glossary.md#event-log). Without it, a Telegraf service only reports there that it starts and stops, and errors that keep it from starting. You then can't see why metrics don't arrive. While the server can't be reached, this adds an error every few seconds.
- **Never use `$INFLUX_TOKEN` under `[global_tags]`.** Telegraf writes those tags to its messages, and so to the event log, where every user of the computer can read them.

Many computers can use the same config. Telegraf adds the name of the computer to all metrics, as `host`.

### What you can measure

InfluxData has a [list of all inputs](https://docs.influxdata.com/telegraf/v1/plugins/). Useful ones on Windows:

| Input | What it measures |
|---|---|
| `[[inputs.cpu]]` | Processor load |
| `[[inputs.mem]]` | Memory |
| `[[inputs.disk]]` | Free and used disk space |
| `[[inputs.system]]` | How long the computer has been running |
| `[[inputs.win_services]]` | The state of Windows services |
| `[[inputs.win_perf_counters]]` | Anything that Windows Performance Monitor can show |

**Watch out with Windows Performance Counters.** The example that InfluxDB offers for it is switched off completely: each line starts with `#`. Telegraf doesn't run on it as it is. This is a small one that works:

```toml
[[inputs.win_perf_counters]]
  [[inputs.win_perf_counters.object]]
    Measurement = "win_cpu"
    ObjectName = "Processor"
    Instances = ["*"]
    Counters = ["% Processor Time"]
```

### Notations that are not recognized

The refresh looks for section headers such as `[[inputs.cpu]]`. TOML allows other ways to write the same thing, and a few of them are not recognized, for example:

```toml
inputs = { cpu = {} }
```

Such a config is rejected with `The config has no inputs, so Telegraf would not run on it.` Write it with section headers instead. The same goes for outputs.

### Check a config before you use it

`telegraf.exe` can check a config without sending anything.

1. Save the text of the config in a file, such as `C:\Temp\test.conf`.
2. In a PowerShell window, run:

   ```powershell
   & "C:\Program Files\Telegraf\telegraf.exe" config check --config C:\Temp\test.conf
   ```

   If Telegraf isn't installed yet, use the path of the `telegraf.exe` you downloaded.

Telegraf marks each line: `E!` is an error, `W!` a warning, and `I!` just information.

**If the config is good,** there is no line with `E!`. A warning (`W!`) about "Strict environment variable handling" is normal.

**If it isn't,** a line with `E!` says what is wrong, often with the number of the line.

This check accepts a config without inputs or outputs, although Telegraf doesn't run on one. To see what a config measures, use `--test`. It measures once, prints the result, and sends nothing:

```powershell
& "C:\Program Files\Telegraf\telegraf.exe" --config C:\Temp\test.conf --test
```
