# Windows-Telegraf-Auto-Refresh

> [!IMPORTANT]
> **Version 2.0.0, which this page describes, is not released yet.** Until it is, use [version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md).

[Telegraf](https://github.com/influxdata/telegraf) is a free program that measures a computer, such as its processor load and free disk space, and sends the numbers to a database. [InfluxDB 2](https://docs.influxdata.com/influxdb/v2/) is such a database. It can also store the configuration of Telegraf: the text that says what to measure and where to send it.

This project connects the two on Windows:

- It installs Telegraf as a Windows service, which is a program that runs in the background, also when nobody is signed in.
- Every hour, it downloads the configuration from InfluxDB. If it has changed and is valid, Telegraf is restarted with it.
- If the server is down or the new configuration is bad, Telegraf keeps running on the one it has.

You change the configuration once, in InfluxDB, and every computer that uses it follows.

## Is this for you?

| You need | Details |
|---|---|
| Windows | 64-bit Windows 10, 11, Server 2016 or newer, and administrator rights on it |
| Telegraf | 1.32.0 or newer. You download it separately. |
| InfluxDB | An InfluxDB 2 server that the computer can reach directly. Versions 1 and 3 don't work with this, and [proxies](docs/glossary.md#proxy) aren't supported. |

**What is tested:** installing, refreshing and uninstalling are tested automatically on Windows Server 2022 and 2025, with Telegraf 1.32.0 and 1.41.0.

**What is not tested:** Windows 10 and Server 2016, because no such machine is available. Please [report](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/issues) what you find.

**Windows 8, 8.1, Server 2012 or 2012 R2?** Current Telegraf doesn't run on these. Use [version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/v1.0.0/README.md), which has its own instructions.

## Install

**New to this?** Follow [Getting started](docs/getting-started.md). It explains every step, including the ones in InfluxDB.

**In a hurry?** You need the address of your Telegraf configuration and a token (a password for programs) that may read it and write to its bucket. [Getting started, part 1](docs/getting-started.md#part-1-prepare-influxdb) shows where both come from.

1. Open Windows PowerShell [as administrator](docs/glossary.md#powershell-window-as-administrator).
2. Download and extract this project and Telegraf:

   ```powershell
   cd "$HOME\Downloads"
   $ProgressPreference = 'SilentlyContinue'
   [Net.ServicePointManager]::SecurityProtocol = 'Tls12'
   Invoke-WebRequest -UseBasicParsing -OutFile project.zip -Uri 'https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases/download/v2.0.0/Windows-Telegraf-Auto-Refresh-2.0.0.zip'
   Invoke-WebRequest -UseBasicParsing -OutFile telegraf.zip -Uri 'https://dl.influxdata.com/telegraf/releases/telegraf-1.41.0_windows_amd64.zip'
   (Get-FileHash telegraf.zip).Hash -eq '600528319d754731998e665ffa2ba51d4e17a82e2f4824c3686dee3533ca0c32'
   ```

   The last line must print `True`. If it prints `False`, the download of Telegraf is damaged: delete `telegraf.zip` and download it again.

3. Extract both, and put `telegraf.exe` next to the scripts:

   ```powershell
   Expand-Archive project.zip -DestinationPath .
   Expand-Archive telegraf.zip -DestinationPath .
   Copy-Item telegraf-1.41.0\telegraf.exe Windows-Telegraf-Auto-Refresh-2.0.0
   cd Windows-Telegraf-Auto-Refresh-2.0.0
   ```

4. Install. Replace the address with yours:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ConfigUrl 'https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef'
   ```

5. Paste the token when it asks for it, and press Enter.

After about a minute, it must end with `Done. Telegraf is running, and its config is refreshed every 60 minutes.` If it shows `ERROR:` instead, look up the message in [Troubleshooting](docs/troubleshooting.md).

## Common tasks

| You want to | Go to |
|---|---|
| Change the address, the token or how often it refreshes | [Changing settings later](docs/configuration.md#changing-settings-later) |
| Move to a newer Telegraf, or a newer version of this project | [Updating](docs/configuration.md#updating) |
| Apply a changed configuration now, without waiting | [Run a refresh by hand](docs/troubleshooting.md#run-a-refresh-by-hand) |
| Install on many computers | [Unattended installation](docs/unattended-install.md) |
| Remove it | [Uninstall](docs/uninstall.md) |

## All pages

| Page | What it covers |
|---|---|
| [Getting started](docs/getting-started.md) | From nothing to numbers arriving, step by step |
| [How it works](docs/how-it-works.md) | What happens on each refresh, and what is stored where |
| [Configuration](docs/configuration.md) | Every setting, and what the Telegraf configuration must look like |
| [Unattended installation](docs/unattended-install.md) | Installing without questions, on one or many computers |
| [Security](docs/security.md) | Who can read the token, and how to limit and replace it |
| [Troubleshooting](docs/troubleshooting.md) | What to do about each message, event and exit code |
| [Uninstall](docs/uninstall.md) | Removing this version, or the old scripts |
| [Glossary](docs/glossary.md) | The terms, in plain words |
| [Changelog](CHANGELOG.md) | What changed in each version |

## Help and contributing

- Something doesn't work, or could be better: [open an issue](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/issues). Never put a token in it.
- You found a security problem: [report it privately](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/main/SECURITY.md).
- You want to change something: [CONTRIBUTING.md](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/main/CONTRIBUTING.md).

## License

[LGPL-2.1](LICENSE). These scripts come with no warranty. Run them at your own risk.
