# Security

The short version:

- Ordinary users of the computer can't read the [token](glossary.md#token) or the config. Administrators can.
- Use an `https://` address if you can.
- Give the token only the access it needs. The one that InfluxDB makes [together with the config](getting-started.md#create-the-config-and-the-token) is right.
- **Whoever can change the config in InfluxDB controls every computer that uses it.**

To report a security problem in this project, see [SECURITY.md](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/blob/main/SECURITY.md).

## Who can read what

| What | Ordinary users | Administrators and SYSTEM |
|---|---|---|
| The token | No | Yes |
| The config files | No | Yes |
| The scripts and `telegraf.exe` | Read, not change | Yes |
| The address of the config, in `settings.json` | Read, not change | Yes |

An administrator can always read the token. That can't be prevented, because administrators control the whole computer. So if you don't trust the administrators of a computer, give that computer [its own token](#one-token-per-computer-or-a-shared-one).

The token is stored in the [registry](glossary.md#registry) settings of the Telegraf service. It is not a variable that all programs can see. It is never written to the event log, the screen, the scheduled task or `settings.json` by these scripts.

These protections are tested automatically on Windows Server 2022 and 2025, with a real standard user. It has not been tested whether Windows also protects a backup copy of its service settings, if it makes one at a restart.

### How the token can still leak

- **Through the config.** If the config uses `$INFLUX_TOKEN` under `[global_tags]`, Telegraf writes the token to the event log, where every user of the computer can read it. Only use it in the `token` line of an output.
- **Through an old variable.** If the installer warns that the machine-wide variable `INFLUX_TOKEN` is set, every user can read what is in it. If no other program needs it, delete it in a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator):

  ```powershell
  [Environment]::SetEnvironmentVariable('INFLUX_TOKEN', $null, 'Machine')
  ```

- **Through a token file** that you forgot to delete after an [unattended installation](unattended-install.md#the-token-file).
- **Through a network without encryption.** See the next section.

## http or https

With an `http://` address, the token and the metrics cross the network unencrypted. Someone who can listen in on that network can read them, and could also send the computer a config of their own. The installer accepts `http://`, but warns about it:

```text
WARNING: The config URL starts with http://, so the token crosses the network unencrypted. Use https:// if you can.
```

To use `https://`, [set up TLS on the InfluxDB server](https://docs.influxdata.com/influxdb/v2/admin/security/enable-tls/). Then change the address in two places: [the config URL](configuration.md#changing-settings-later) with the installer, and `urls` in the config.

## Certificates

With `https://`, the [certificate](glossary.md#certificate) of the server is always checked, and there is no option to turn that off. If your organization issues its own certificates, Windows must trust the issuer. Your administrator may already have arranged that for all computers.

To do it yourself, you need the file with the certificate of the issuer (the "root certificate"). In a PowerShell window as administrator, with the path of your file:

```powershell
Import-Certificate -FilePath 'C:\path\to\root-certificate.crt' -CertStoreLocation Cert:\LocalMachine\Root
```

Only do this with a file you got from someone you trust. The computer then trusts every certificate from that issuer.

## Who can change the config controls the computer

Telegraf runs as [SYSTEM](glossary.md#system), with full control of the computer, and a config can make it run any program. So anyone who can change the config in InfluxDB can control every computer that uses it. Therefore:

- Give access to the InfluxDB web page only to people who may control those computers.
- Give no other token write access to Telegraf configs, unless a program needs it.

The token that you install only reads the config, so someone who steals it can't use it to change the config.

## What the token may do

The token needs exactly this:

| Access | To |
|---|---|
| Read | The one Telegraf config |
| Write | The one bucket that the config sends to |

It doesn't have to read the metrics. If the config sends to several buckets, it needs write access to each of them.

InfluxDB makes such a token by itself when you create a config. **Setup Instructions**, next to the config, has a button **Generate New API Token** that makes another one. Use the manual way below if you changed the bucket in the config after you created it: that button may then not give access to the right bucket.

### Create a token by hand

1. In InfluxDB, go to **Load Data > API Tokens**.
2. Click **Generate API Token**, then **Custom API Token**.
3. Under **Description**, type what it is for, such as `Telegraf on PC01`.
4. Open **Buckets**. Under **Individual Bucket Names**, find your bucket, and tick **Write**. Leave **Read** empty.
5. Open **Telegrafs**. Under **Individual Telegraf Configuration Names**, find your config, and tick **Read**. Leave **Write** empty.
6. Click **Generate**.
7. Copy the token now. InfluxDB doesn't show it again.

**You should see** the new token in the list, with your description. What a token may do can't be changed later. If you made a mistake, delete it and create another one.

Don't use an "All Access API Token" for this. The `influx` command-line program can create tokens too, but it can't limit one to a single config, only to all of them.

## One token per computer, or a shared one

| | One per computer | One for all |
|---|---|---|
| Work | More: a token for each computer | Less |
| If one computer is stolen or broken into | Delete its token. The others go on. | Replace the token on every computer |

One token per computer is better. All of them can still use the same config and bucket.

## Replace the token

Do this if the token may have leaked, or as often as your organization wants. In this order, nothing is interrupted for long:

1. **Create a new token** for the same config and bucket: with **Generate New API Token** or [by hand](#create-a-token-by-hand).
2. **Give it to each computer** that uses the old one. In a PowerShell window as administrator, [in the folder of the installer](configuration.md#changing-settings-later):

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ChangeToken
   ```

   It asks for the new token, checks it by downloading the config, and restarts Telegraf. **You should see** a line that starts with `Done.` If the server doesn't accept the token, nothing changes, and the old one stays.

3. **[Check that new metrics arrive](getting-started.md#part-3-check-that-metrics-arrive)** from each computer.
4. **Switch the old token off:** in **Load Data > API Tokens**, click its name, set **Active** to **Inactive**, and click **Save**.
5. **After a day without problems, delete it** with the trash icon in its row, then **Confirm**.

If the token leaked, do step 4 first. Metrics then stop until you finish step 2. Telegraf keeps a limited number of unsent metrics in memory, and the restart in step 2 can lose them.

A token also stops working if the InfluxDB user who created it is deleted.

## Check your download

Each [release](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/releases) has a file `SHA256SUMS.txt`, with a checksum: a long number that is different if even one letter of the zip file is. In the folder with the download, run:

```powershell
(Get-FileHash .\Windows-Telegraf-Auto-Refresh-2.0.0.zip).Hash
```

**You should see** the same letters and digits as in `SHA256SUMS.txt`. Capital or small letters don't matter. If they differ, delete the file and download it again.

If you have the [GitHub CLI](https://cli.github.com), you can also check that GitHub built the file from the code of this project:

```powershell
gh attestation verify .\Windows-Telegraf-Auto-Refresh-2.0.0.zip --repo ageagainstthemachine/Windows-Telegraf-Auto-Refresh
```

The scripts themselves are not digitally signed.
