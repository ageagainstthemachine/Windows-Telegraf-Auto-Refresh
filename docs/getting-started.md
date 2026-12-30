# Getting started

This guide takes you from nothing to seeing numbers from a Windows computer in InfluxDB. You don't need to know Telegraf, InfluxDB or PowerShell.

**What you are building:** a program named **Telegraf** runs on the Windows computer. It measures things such as processor load and free disk space, and sends the numbers (called **metrics**) to a database named **InfluxDB**. What Telegraf measures is written in a text called its **config**, short for configuration. The config is stored in InfluxDB too, and the Windows computer downloads it from there every hour.

Other terms are explained where they first appear, and in the [glossary](glossary.md).

| Part | Where you do it |
|---|---|
| [1. Prepare InfluxDB](#part-1-prepare-influxdb) | In a web browser, on any computer |
| [2. Install on the Windows computer](#part-2-install-on-the-windows-computer) | On the Windows computer |
| [3. Check that metrics arrive](#part-3-check-that-metrics-arrive) | In the web browser |
| [4. Try a change](#part-4-try-a-change) | Both |

## Before you start

You need:

- **A Windows computer** with 64-bit Windows 10, 11, Server 2016 or newer. (Windows 10 and Server 2016 [have not been tested](../README.md#is-this-for-you).)
- **Administrator rights** on it, which means that you may install programs.
- **An InfluxDB 2 server** that is already running, and a user name and password to sign in to its web page. If you don't have a server, [install InfluxDB 2](https://docs.influxdata.com/influxdb/v2/install/) first, or ask the person who runs yours.
- **The address of that server.** It looks like `https://influxdb.example.com:8086`. The number at the end is the port, which is nearly always `8086` for InfluxDB.

Check the address now, because most problems start there:

1. **On the Windows computer**, open a web browser.
2. Go to the address of your server, with `/health` at the end, such as `https://influxdb.example.com:8086/health`.

**You should see** a short text that contains `"status":"pass"` and `"version":` with a number that starts with `2` or `v2`.

**If you don't:**

| You see | What to do |
|---|---|
| The page can't be reached | Check the address for typing errors. Try `http://` instead of `https://`. If that works, you can use it, but the token is then [not encrypted](security.md#http-or-https) on its way through the network. If it still fails, a [firewall](glossary.md#firewall) may be in the way, or the server is off. Ask the person who runs it. |
| A warning about a certificate or a connection that isn't private | The server uses a certificate that this computer doesn't trust, so the installation would fail too. See [Certificates](security.md#certificates). |
| A version that starts with `1` or `3`, or another kind of page | This project only works with InfluxDB 2. |

Don't use an address with `localhost` in it. `localhost` always means "this same computer", so on another computer it doesn't lead to your server.

**Write down the address that worked.** The next parts call it *your server address*.

If this computer may already have Telegraf, or the older scripts of this project, [find out which](uninstall.md#which-one-do-you-have), and remove them first. If you never installed either, go on.

## Part 1: prepare InfluxDB

You will create three things: a place to store the metrics, a config, and a token. At the end you have an address and a token to use in part 2.

The names of buttons below are from InfluxDB 2.10. Other 2.x versions can look a little different. InfluxDB shows some names in capital letters, such as **CREATE BUCKET**.

### Create a bucket

A **bucket** is a named place in InfluxDB where metrics are stored.

1. In a web browser, open your server address and sign in.
2. Look at the menu on the left. If it shows only icons, click the button at the very bottom of it. Now you see the names too.
3. In that menu, choose **Load Data**, then **Buckets**.
4. Click **Create Bucket**.
5. Under **Name**, type `windows`.
6. Under **Delete Data**, choose **Never**, or choose **Older Than** and a time if old metrics should be deleted.
7. Click **Create**.

**You should see** `windows` in the list of buckets.

**If you can't create a bucket,** your InfluxDB account may not be allowed to. Ask the person who runs the server. If you already have a bucket you want to use, use it, and read its name wherever this guide says `windows`.

### Create the config and the token

A **token** is a long password for programs. InfluxDB makes one for you together with the config. That token can do only two things: read this one config, and write to this one bucket. That is exactly what you need.

1. Open Notepad, or another place to keep two texts for a few minutes.
2. In InfluxDB, choose **Load Data**, then **Telegraf**.
3. Click **Create Configuration**. (It can't be clicked if there is no bucket yet.)
4. As the **Bucket**, choose `windows`.
5. In the **Filter sources...** box, type `cpu`, and click the card named **CPU**.

   Choose this card even if you want to measure other things. You will change the config in a moment. In particular, don't choose **Windows Performance Counters**: that example is switched off line by line, so Telegraf would have nothing to measure and would refuse to run.

6. Click **Continue Configuring**.
7. Under **Configuration Name**, type a name, such as `Windows computers`. Leave the large text as it is.
8. Click **Save and Test**.

   **You should see** a page with instructions that contains a line with `export INFLUX_TOKEN=` and a line with `telegraf --config`. **Don't run these commands.** They are for another way of installing. You only need two pieces of them.

9. **Copy the token.** It is everything after `export INFLUX_TOKEN=`, up to the end of that line, including any `=` signs at the end. Paste it into Notepad.

   **InfluxDB shows the token only now.** If you lose it, see below.

10. **Copy the address of the config.** It is everything after `telegraf --config`, and looks like this:

    ```text
    http://localhost:8086/api/v2/telegrafs/0123456789abcdef
    ```

    Paste it into Notepad on a new line.

11. **Compare the start of that address** with your server address, which you wrote down [before you started](#before-you-start). If they differ, for example because it says `localhost`, change the part before `/api` in Notepad. Example: `https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef`.
12. Click **Finish**. Don't use **Listen for Data**: nothing is installed yet, so it would find nothing.

**You should now have** two lines in Notepad: a token, and an address that ends in `/api/v2/telegrafs/` and the ID of the config. The ID is 16 characters, only digits and the letters a to f. **Keep both** until the end of part 2. In InfluxDB, `Windows computers` is in the list on the **Telegraf** page.

**If you closed the page too early,** click **Setup Instructions** next to the config in that list. It shows the address again. For the token, click **Generate New API Token** there, which makes a new one with the same access.

### Say what to measure

The config you have only measures the processor. This adds memory and disks, and makes sure that the metrics are sent to the right address.

1. On the **Telegraf** page, click the name of your config, `Windows computers`. A window named **Edit Telegraf Configuration** opens with the text of the config.
2. Find the lines that start with `urls`, `organization` and `bucket`. Copy these three lines to Notepad.
3. Delete all of the text in the window, and paste this instead:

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

4. Change these three values. Keep the quotation marks and brackets around them:

   | Line | Put this in it |
   |---|---|
   | `urls` | Your server address, such as `https://influxdb.example.com:8086`. Nothing after the port. Not `localhost`, even if the line you copied says so. |
   | `organization` | The value from the `organization` line you copied to Notepad |
   | `bucket` | The value from the `bucket` line you copied to Notepad |

5. **Leave the `token` line exactly as it is.** `$INFLUX_TOKEN` is a placeholder. Telegraf fills in the real token on the Windows computer, so it isn't stored in the config.
6. Click **Save Changes**, then **Save**.

**You should see** your text again when you click the name of the config once more.

**What it means:** Telegraf measures every 10 seconds (`interval`), and sends every 10 seconds (`flush_interval`). It writes its messages to the [event log](glossary.md#event-log) of Windows (`logformat`), so that you can find out what is wrong if no metrics arrive. Each `inputs` part is something to measure, and each `outputs` part is a place to send it. More about this is in [What the config must look like](configuration.md#what-the-config-must-look-like).

## Part 2: install on the Windows computer

Do this part on the Windows computer. Bring the token and the address from Notepad with you, in a way that other people can't read.

### Get the files

1. Open the [releases page](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases) of this project. Find version 2.0.0, and click **Windows-Telegraf-Auto-Refresh-2.0.0.zip** under **Assets** to download it. If there is no list under **Assets**, click that word first.
2. Download Telegraf for Windows: [telegraf-1.41.0_windows_amd64.zip](https://dl.influxdata.com/telegraf/releases/telegraf-1.41.0_windows_amd64.zip). It is a separate program by InfluxData, so it isn't in the first zip file.
3. Open File Explorer, and go to your **Downloads** folder. **You should see** both zip files.

   They are [zip files](glossary.md#zip-file): many files packed into one. Windows may hide the last part of file names, such as `.zip`, `.cmd` or `.exe`. This is normal.

4. Right-click the zip file **Windows-Telegraf-Auto-Refresh-2.0.0**, and choose **Properties**. If there is a box **Unblock** at the bottom, tick it. Click **OK**.

   Windows marks files from the internet. This removes the mark, so that Windows doesn't stop the scripts later. If there is no such box, there is no mark, and you can go on.

5. Right-click the same file, choose **Extract All...**, and click **Extract**. A new window opens.
6. In that window, open the folder **Windows-Telegraf-Auto-Refresh-2.0.0**. **You should see** files named **Install** and **Uninstall**, a folder **docs**, and others. Leave this window open.

7. Go back to the **Downloads** folder, and double-click the zip file **telegraf-1.41.0_windows_amd64**. In it, open the folder **telegraf-1.41.0**. **You should see** two files named **telegraf**: the program itself (`telegraf.exe`), and an example config (`telegraf.conf`). You only need the program, because your config comes from InfluxDB.
8. Click the one whose type is **Application** (`telegraf.exe`, by far the larger one), and press Ctrl+C to copy it.
9. Go back to the window from step 6, click an empty place in it, and press Ctrl+V to paste. This can take a few seconds.

**You should now have** one folder that contains both **Install** and **telegraf** (`telegraf.exe`).

Keep this folder on a drive of the computer itself, not on a network drive.

### Run the installer

1. Double-click **Install**. If you see two files with a name that starts with Install, choose the one whose type is **Windows Command Script** (`Install.cmd`).
2. Windows asks whether you want to allow this app to make changes. Choose **Yes**. If it asks for a user name and password, enter those of an administrator.

   **You should see** a window with a dark background and this line:

   ```text
   Address of the config, such as https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef:
   ```

3. Copy the address from Notepad. Then right-click inside the dark window to paste it. If a menu opens, choose **Paste**. Press Enter.
4. It asks for the token:

   ```text
   InfluxDB token (it stays hidden while you type or paste it):
   ```

   Copy the token from Notepad, right-click inside the window to paste it, and press Enter. You see only asterisks (`*`), or nothing.

   If the address starts with `http://`, a yellow warning appears before this question. It says that the token isn't encrypted on its way to the server. You can go on, but read [http or https](security.md#http-or-https) later.

5. Wait. The installer checks the config, installs Telegraf, and then watches it for a minute.

**You should see** this at the end:

```text
Downloading and checking the config...
Installing in C:\Program Files\Telegraf...
Starting Telegraf, and watching it for a minute...
Done. Telegraf is running, and its config is refreshed every 60 minutes.
Press any key to continue . . .
```

Press any key to close the window.

**If it didn't work,** there is a red line that starts with `ERROR:`. The line after it says what happened to your computer, such as `Nothing was changed.` or `Nothing was installed.` In both cases you can fix the problem and start again at step 1. The most common ones:

| The message contains | What to do |
|---|---|
| `status 401` | The token is wrong. Copy it again, with everything after `INFLUX_TOKEN=`. |
| `status 400` or `status 404` | The address of the config is wrong. It must end in the ID of the config: 16 characters, only digits and the letters a to f. Copy it again. |
| `The config has no inputs`, `The config has no outputs` or `The config is not valid` | The text of the config is wrong. Do [Say what to measure](#say-what-to-measure) again. |
| `could not be resolved`, `actively refused it` or `timed out` | The first part of the address is wrong, or the server can't be reached. Do the check in [Before you start](#before-you-start) again. |
| `The token is empty, or contains spaces` | Pasting went wrong. Use a right-click to paste, not Ctrl+V. |
| `telegraf.exe was not found` | Do steps 7 to 9 of [Get the files](#get-the-files) again. |
| `already exists. Rename or delete it first.` | There is an older `C:\Program Files\Telegraf` folder. See [The folder already exists](troubleshooting.md#the-folder-already-exists). |

All other messages are in [Troubleshooting](troubleshooting.md#messages-from-the-installer).

## Part 3: check that metrics arrive

1. In a web browser, open InfluxDB and sign in.
2. In the menu on the left, choose **Data Explorer**.
3. Under **From**, click `windows`, your bucket.
4. In the **Filter** box next to it, which says `_measurement`, tick `cpu`.
5. Click **Submit**.

**You should see** a graph with lines. Under **Filter**, `disk` and `mem` are in the list too. Each metric also has a `host`, which is the name of the computer it came from.

**If you see nothing:**

- Wait a minute, then click **Submit** again.
- Check that the time range next to **Submit** covers the last few minutes, such as **Past 1h**.
- If it stays empty, see [Telegraf is running, but no metrics arrive](troubleshooting.md#telegraf-is-running-but-no-metrics-arrive).

## Part 4: try a change

This shows that a change in InfluxDB really reaches the computer.

1. In InfluxDB, go to **Load Data**, then **Telegraf**, and click the name of your config.
2. At the end of the text, add this on a new line. It also measures how long the computer has been running:

   ```toml
   [[inputs.system]]
   ```

3. Click **Save Changes**, then **Save**.

The computer picks this up by itself within a little over an hour. To see it now:

4. On the Windows computer, click **Start**, and type `powershell`.
5. Right-click **Windows PowerShell** in the results, not the one with **(x86)**, choose **Run as administrator**, and then **Yes**. PowerShell is a window in which you type commands. **You should see** `Administrator:` in its title.
6. Copy this command, paste it into the window with a right-click, and press Enter:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\Telegraf\Update-TelegrafConfig.ps1"
   ```

**You should see** this after about a minute:

```text
The config was updated, and Telegraf was restarted.
```

In the **Data Explorer**, `system` is now in the list under **Filter**. It can take a minute, and you may have to reload the page.

**If you see something else:**

| Message | Meaning |
|---|---|
| `The config has not changed.` | The change wasn't saved in InfluxDB, or the computer picked it up already. Look at the config in InfluxDB again. |
| `The new config was rejected. Telegraf keeps the one it has.` | There is a typing error in the config. Telegraf goes on working with the old one. See [A config was rejected](troubleshooting.md#a-config-was-rejected). |
| Anything else | See [Messages from the refresh](troubleshooting.md#messages-from-the-refresh). |

## Clean up

1. Delete the token from Notepad, and any file you saved it in. You don't have to keep it. The computer has its own protected copy, and you can always make a new token.
2. You can delete the two zip files and the extracted folder. If you want to change a setting later, you need them again. You can also download them again then.

## What next?

- Add more to measure: see [What the config must look like](configuration.md#what-the-config-must-look-like).
- Install on more computers: repeat part 2 there. In InfluxDB, **Setup Instructions** next to the config shows the address again, and **Generate New API Token** makes a new token. Or use the [unattended installation](unattended-install.md). Read [One token per computer, or a shared one](security.md#one-token-per-computer-or-a-shared-one) first.
- Read who can control the computer through the config: [Security](security.md#who-can-change-the-config-controls-the-computer).
