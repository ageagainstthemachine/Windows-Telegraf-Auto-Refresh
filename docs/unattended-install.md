# Unattended installation

How to install without anyone at the keyboard, on one computer or many. If you have never installed this before, do it [by hand](getting-started.md) on one computer first.

## The command

In a program or window with administrator rights, in the folder that contains the scripts **and** `telegraf.exe` ([Get the files](getting-started.md#get-the-files)):

```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ConfigUrl 'https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef' -TokenFile 'C:\TelegrafSetup\token.txt'
```

Replace the address and the path of the token file. [The token file](#the-token-file) shows how to make one. All parameters are in [Installer parameters](configuration.md#installer-parameters).

- `-ConfigUrl` and `-TokenFile` must both be there, or the first installation would have to ask.
- `-NonInteractive` makes it fail instead of waiting forever if it has to ask after all.
- `-ExecutionPolicy Bypass` allows this one run of an unsigned script. It doesn't change the settings of the computer. If [Group Policy](glossary.md#group-policy) only allows signed scripts, [this project doesn't work](troubleshooting.md#windows-does-not-let-the-script-run).
- Don't use `Install.cmd`. It opens another window and waits for a key.
- It takes more than a minute, because it watches Telegraf for 60 seconds. If your tool has a time limit, set it to 15 minutes or more.

**Running it again is safe.** With the same settings, it leaves a running Telegraf alone. It only replaces `telegraf.exe` if you say so: see [When telegraf.exe is replaced](configuration.md#when-telegrafexe-is-replaced).

## Exit codes

| [Exit code](glossary.md#exit-code) | Meaning |
|---|---|
| 0 | It worked |
| 1 | It failed. The last lines that it printed say why, and whether everything was put back. |
| Any other | The script didn't run at all. For example, `powershell` returns `-196608` if it can't find the script file. |

In PowerShell, the exit code is in `$LASTEXITCODE` right after the command. The text goes to the normal output of `powershell`, so your tool can save it. It never contains the token.

## The token file

The installer reads the [token](glossary.md#token) from a file, because commands can be logged. The file contains only the token. An empty line at the end does no harm.

**Anyone who can read the file has the token.** So put it in a folder that only administrators can read, before you write the token into it. And delete it afterwards.

Step by step on one computer, in a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator):

1. Create a folder that only administrators and SYSTEM can open. If Windows says that it already exists, use another name, here and in the next steps:

   ```powershell
   New-Item -ItemType Directory 'C:\TelegrafSetup'
   icacls 'C:\TelegrafSetup' /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
   ```

   The two long numbers are the SYSTEM account and the Administrators group, in every language. **You should see** `Successfully processed 1 files; Failed processing 0 files`.

2. Have the token ready: [What the token may do](security.md#what-the-token-may-do) shows how to create one. Then create the token file. Choose **Yes** if Notepad asks whether to create it. Paste the token, save, and close Notepad:

   ```powershell
   notepad 'C:\TelegrafSetup\token.txt'
   ```

3. Go to the folder with the scripts and `telegraf.exe`, and run [the command](#the-command) from the top of this page. **You should see** a line that starts with `Done.` near the end.
4. Delete the folder with the token:

   ```powershell
   Remove-Item 'C:\TelegrafSetup' -Recurse -Force
   ```

The installer doesn't delete the token file itself, but its last line reminds you:

```text
Delete C:\TelegrafSetup\token.txt now, or keep it somewhere safe. It is no longer needed here.
```

## Change settings without questions

On a computer where this is already installed, run the installer with only what you want to change. Everything else stays as it is. All the examples in [Changing settings later](configuration.md#changing-settings-later) work with `-NonInteractive` too, except `-ChangeToken`, which asks for the token.

**Replace the token:** [create the new one](security.md#replace-the-token), put it in [a token file](#the-token-file), and give that file. `-ChangeToken` isn't needed:

```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -TokenFile 'C:\TelegrafSetup\token.txt'
```

It downloads the config with the new token first. If the server doesn't accept it, the exit code is 1, and the old token stays. Delete the token file afterwards.

**Several settings at once**, for example a new address, a new token and a refresh every 15 minutes:

```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1 -ConfigUrl 'https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef' -TokenFile 'C:\TelegrafSetup\token.txt' -RefreshMinutes 15
```

This replaces the installed scripts with the ones in the installer's folder, as [every run of the installer](configuration.md#what-running-the-installer-again-does) does.

## One token or many

All computers can use the same config: Telegraf adds the name of each computer to its metrics, as `host`. For the token you can choose. One per computer is safer, a shared one is less work. See [One token per computer, or a shared one](security.md#one-token-per-computer-or-a-shared-one).

## Many computers, with PowerShell remoting

> [!NOTE]
> This is an **example** to adapt. Unlike the installer itself, it is not tested on real computers in this project. Try it on one computer first.

[PowerShell remoting](glossary.md#remoting) runs commands on other computers over the network. It must be switched on there. By default, it is on Windows Server. On Windows 10 and 11, an administrator has to run `Enable-PSRemoting` first. You need an account that is an administrator on all the computers.

[Where the token is during an installation](security.md#where-the-token-is-during-an-installation) says how the token gets to the other computers, and what protects it on the way.

1. On your own computer, make a folder with the extracted scripts and `telegraf.exe`, as in [Get the files](getting-started.md#get-the-files). Have the address of the config and the token ready.
2. Open a [PowerShell window as administrator](glossary.md#powershell-window-as-administrator).
3. Save this as `rollout.ps1`, change the first three values, and run it with `powershell -NoProfile -ExecutionPolicy Bypass -File .\rollout.ps1`. It asks for the token once:

```powershell
$computers = 'pc01', 'pc02'
$files = 'C:\Rollout\Windows-Telegraf-Auto-Refresh-2.0.0'
$configUrl = 'https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef'

$token = Read-Host 'InfluxDB token' -AsSecureString
$results = foreach ($computer in $computers)
{
    $folder = "C:\TelegrafSetup-$([guid]::NewGuid())"
    $session = $null
    try
    {
        $session = New-PSSession -ComputerName $computer -ErrorAction Stop

        # A folder that only administrators and SYSTEM can open
        Invoke-Command -Session $session -ErrorAction Stop -ArgumentList $folder -ScriptBlock {
            param ($folder)
            $null = New-Item -ItemType Directory -Path $folder -ErrorAction Stop
            $null = icacls $folder /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
            if ($LASTEXITCODE -ne 0) { throw "The access to $folder could not be restricted." }
        }
        Copy-Item -Path "$files\*" -Destination $folder -Recurse -ToSession $session -ErrorAction Stop

        $result = Invoke-Command -Session $session -ErrorAction Stop -ArgumentList $folder, $configUrl, $token -ScriptBlock {
            param ($folder, $configUrl, $token)
            $plain = (New-Object Management.Automation.PSCredential 'token', $token).GetNetworkCredential().Password
            [IO.File]::WriteAllText("$folder\token.txt", $plain)
            $output = powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$folder\Install-TelegrafAutoRefresh.ps1" -ConfigUrl $configUrl -TokenFile "$folder\token.txt"
            [pscustomobject] @{ ExitCode = $LASTEXITCODE; Output = $output -join "`n" }
        }
        [pscustomobject] @{ Computer = $computer; ExitCode = $result.ExitCode; Output = $result.Output }
    }
    catch { [pscustomobject] @{ Computer = $computer; ExitCode = 'not run'; Output = $_.Exception.Message } }
    finally
    {
        # Also deletes the token file. If this shows an error, delete the folder by hand.
        if ($session)
        {
            Invoke-Command -Session $session -ArgumentList $folder -ScriptBlock { param ($folder) Remove-Item $folder -Recurse -Force }
            Remove-PSSession $session
        }
    }
}
$results | Format-Table Computer, ExitCode
$results | Where-Object ExitCode -ne 0 | Format-List Computer, Output
```

**You should see** a table with each computer and exit code 0. For the others, the output of the installer follows, and [Troubleshooting](troubleshooting.md#messages-from-the-installer) explains the messages.

The same script also replaces the token on computers where this is already installed.

To use a separate token for each computer, move the `Read-Host` line into the `foreach` loop, so that it asks for each one.

## Other tools

Any tool that can copy files and run a command as administrator or SYSTEM should work. Two things to watch for:

- **Use the 64-bit PowerShell.** Some management tools are 32-bit programs and start the 32-bit one. The installer then stops with `This is the 32-bit version of PowerShell.` In such a tool, use this path instead of `powershell`:

  ```text
  C:\Windows\Sysnative\WindowsPowerShell\v1.0\powershell.exe
  ```

- **Delete the token file** also when the installation fails, and check that the tool doesn't keep a copy of it that others can read.

## Later

**Update on many computers:** copy the new folder, with the new `telegraf.exe` if you want that too, and run the installer without parameters:

```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-TelegrafAutoRefresh.ps1
```

**Replace the token or change settings:** see [Change settings without questions](#change-settings-without-questions).

**Watch many computers:** look for the [event IDs](troubleshooting.md#exit-codes-and-event-ids) 1001 to 1005 from the source `TelegrafAutoRefresh`. A rejected config is reported once, not every hour.

**Uninstall:** see [Uninstall](uninstall.md#remove-this-version). It asks no questions.
