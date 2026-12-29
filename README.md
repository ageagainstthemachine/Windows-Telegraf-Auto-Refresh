# Windows-Telegraf-Auto-Refresh

Installs [Telegraf](https://github.com/influxdata/telegraf), the metrics collector, as a Windows service that takes its configuration from an InfluxDB 2 server, and restarts it every hour so that changes to that configuration reach the machine.

> [!IMPORTANT]
> **The scripts on this page are unfinished.** They are the start of version 2, for Windows 10, Server 2016 and newer. Don't use them yet.
>
> **Use [version 1.0.0](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases/tag/v1.0.0) instead.** Everything below describes that version. Its scripts, such as `install_telegraf.cmd`, are in the zip file of the release, and no longer in the list of files above.

## Which version to use

These instructions are for **version 1.0.0**: three batch scripts for **Windows 8, 8.1, Server 2012 and Server 2012 R2** with **Telegraf 1.27.x or older**. Version 2, for Windows 10, Server 2016 and newer, is being developed.

What has and hasn't been tested:

- Tested automatically on Windows Server 2022 and 2025 with Telegraf 1.27.4.
- **Not tested on Windows 8, 8.1 or Server 2012**, because no such machine is available. Please report what you find.

Telegraf 1.27 and these versions of Windows no longer receive security fixes. Only use them on machines that can't be upgraded.

## Before you start

You need:

1. A Windows computer where you have administrator rights.
2. An InfluxDB 2 server that this computer can reach.
3. A Telegraf configuration on that server. In the InfluxDB web page, go to **Load Data > Telegraf**, and create one.
4. Two values that belong to that configuration:
   - Its **URL**, which looks like `http://your-server:8086/api/v2/telegrafs/0123456789abcdef`. InfluxDB shows it under **Setup Instructions** for the configuration.
   - An **API token** (a long password for programs) that may read the configuration and write to its bucket.

## Install

1. Download `Windows-Telegraf-Auto-Refresh-1.0.0.zip` from the [releases page](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases), and extract it to a folder on a local drive. Network drives don't work.
2. Download Telegraf 1.27.4 from InfluxData: [64-bit](https://dl.influxdata.com/telegraf/releases/telegraf-1.27.4_windows_amd64.zip) or [32-bit](https://dl.influxdata.com/telegraf/releases/telegraf-1.27.4_windows_i386.zip). Extract it, and copy `telegraf.exe` into the folder from step 1.
3. Right-click `install_telegraf.cmd` and choose **Edit**. Near the top, put your token and URL between the quotes, replacing the examples, then save:

   ```bat
   set "INFLUX_TOKEN=your-token"
   set "CONFIG_URL=http://your-server:8086/api/v2/telegrafs/your-id"
   ```

4. Double-click `install_telegraf.cmd`, and answer **Yes** when Windows asks for permission. Windows may first warn that the file came from the internet.

**If it worked**, the window ends with `Complete!`. Open **Services** and you will see **Telegraf Data Collector Service** running. Within a few minutes, data from this computer appears in InfluxDB. If it doesn't, restart the computer once: older versions of Windows may only then give Telegraf its token.

**If it didn't**, the window says why. Where it says nothing was changed, fix the problem and run it again. Otherwise run `uninstall_telegraf.cmd` first.

**Afterwards, delete the edited `install_telegraf.cmd`** or keep it somewhere safe, because it contains your token.

### Installing without anyone at the keyboard

Run it from a program that already has administrator rights, with its input taken from `nul` so that it doesn't wait for a key press:

```bat
install_telegraf.cmd <nul
```

The exit code is 0 on success and 1 on failure. Without administrator rights, the script asks for them in a new window, and the exit code then says nothing about the result.

## What gets installed

| What | Where |
|---|---|
| `telegraf.exe`, `restart_telegraf.cmd`, `uninstall_telegraf.cmd` | `C:\Program Files\Telegraf` |
| Windows service | `telegraf` (Telegraf Data Collector Service) |
| Scheduled task, run as SYSTEM | `Misc\Restart_Telegraf` |
| Token | Machine-wide variable `INFLUX_TOKEN` |

## The hourly refresh

Every hour the scheduled task runs `restart_telegraf.cmd`. It first checks that Telegraf can download and load the configuration. If it can, it restarts the service, even when nothing has changed. If it can't, it leaves the running Telegraf alone and tries again an hour later.

The check does not catch everything. In these cases Telegraf collects nothing, while Windows still shows it as running:

- The configuration has no outputs.
- Telegraf can't connect to an output when it starts.
- An input that waits for incoming data can't open its network port.
- The server goes down in the moment between the check and the restart.

A later refresh recovers once the cause is gone. Check the data in InfluxDB after changing a configuration.

On a laptop, Windows doesn't run the task while it is on battery power.

## Changing settings

- **Configuration:** change it in InfluxDB. It reaches the computer within an hour.
- **Token:** in a Command Prompt run as administrator, run `setx /M INFLUX_TOKEN "new-token"`. The next refresh uses it. If data stops arriving after that, restart the computer.
- **URL:** uninstall, edit `install_telegraf.cmd`, and install again.

## Security

Be aware of these before you use this:

- **The token is stored in plain text, and ordinary users and programs on the computer can read it**, in the `INFLUX_TOKEN` variable. Give each computer its own token that can only read its configuration and write to its bucket, so that you can delete one without affecting the others.
- With an `http://` address, the token crosses the network unencrypted. Use `https://` if you can.
- Telegraf runs with full control of the computer, and a configuration can make it run programs. Anyone who can change the configuration on the server can therefore control the computer.

## Uninstall

Double-click `uninstall_telegraf.cmd`, either the one you downloaded or the one in `C:\Program Files\Telegraf`, and answer **Yes**. It removes the task, the service, the token variable and the three installed files. It removes `C:\Program Files\Telegraf` only if the folder is then empty, so files you added yourself stay. If Telegraf was installed in another way, the uninstaller stops without changing anything.

**If you installed with the scripts from before version 1.0.0**, use the new `uninstall_telegraf.cmd`. **Do not run the old one**: it can delete the folder it is run from.

## Troubleshooting

To see why Telegraf can't download or load the configuration, open a Command Prompt as administrator, and run:

```bat
"C:\Program Files\Telegraf\telegraf.exe" --console --config "your-config-url" --test
```

It uses the token in the `INFLUX_TOKEN` variable, collects once, and sends nothing. Lines containing `E!` are errors. If Telegraf isn't installed yet, run it with the `telegraf.exe` in your folder, after `set "INFLUX_TOKEN=your-token"`.

| You see | What it usually means |
|---|---|
| `401 Unauthorized` | The token is wrong, or may not read this configuration |
| `actively refused it` or a timeout | Wrong address or port, the server is down, or a firewall is in the way |
| The task's **Last Run Result** is `0x1` | The last refresh failed. Run the command above. |

## Feedback

If you see something I have missed, something I should do differently or could do better, or something that could be added, please let me know.

## License

[LGPL-2.1](LICENSE). These scripts come with no warranty. Run them at your own risk.
