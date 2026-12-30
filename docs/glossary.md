# Glossary

The terms on these pages, in plain words.

### Administrator

A Windows user who may change the whole computer, such as install programs. Even then, Windows asks for permission first ("Do you want to allow this app to make changes to your device?").

### Bucket

A named place in InfluxDB where metrics are stored. You choose how long it keeps them.

### Certificate

A file with which a server proves who it is, for an `https://` address. Windows only accepts certificates from issuers that it trusts.

### Checksum

A long number calculated from a file. If even one letter of the file is different, so is the number. You use it to check that a download is complete and unchanged.

### Config

Short for configuration. The text that tells Telegraf what to measure and where to send it. InfluxDB calls it a "Telegraf configuration".

### Config URL

The address where InfluxDB offers the config, such as `https://influxdb.example.com:8086/api/v2/telegrafs/0123456789abcdef`. The last part is the ID of the config: 16 characters, only digits and the letters a to f.

### Event log

The place where Windows and other programs write down what happened. You read it with the program **Event Viewer**, or [with PowerShell](troubleshooting.md#see-what-the-refresh-did).

### Exit code

A number that a program returns when it ends. 0 means that it went well. The [exit codes of these scripts](troubleshooting.md#exit-codes-and-event-ids) say what happened.

### Firewall

A program or device that decides which network connections are allowed. It can keep a computer from reaching a server that works fine.

### Group Policy

Settings that an organization sets for all its Windows computers at once. You can't change them yourself.

### InfluxDB

A database for measurements over time, by the company InfluxData. This project needs version 2.

### Input and output

The two kinds of building blocks in a config. An input is something to measure, such as `[[inputs.cpu]]`. An output is a place to send the metrics, such as `[[outputs.influxdb_v2]]`. Together they are called plugins.

### localhost

A name that always means "this same computer". It never leads to another one.

### Metrics

Measurements, such as "the processor was 12% busy at 10:15".

### NTLM and Kerberos

Two methods with which Windows computers check who someone is over the network.

### Organization

A group of users, buckets and configs in InfluxDB. It got its name when the server was set up.

### Parameter

A setting that you type after the name of a script, such as `-RefreshMinutes 15`.

### Port

A number after the name of a server, which says which program on that server you want to reach. InfluxDB normally uses 8086.

### PowerShell

A window, and a language, for typing commands in Windows. These scripts need **Windows PowerShell 5.1**, which is part of Windows, and not PowerShell 7, which is a separate program.

### PowerShell window as administrator

To open one:

1. Click **Start**, and type `powershell`.
2. Right-click **Windows PowerShell** in the results. Don't choose the one with **(x86)**.
3. Choose **Run as administrator**, then **Yes**.

You should see `Administrator:` in the title of the window. To paste a command, right-click in the window.

### Proxy

A server in between, through which some organizations send all their network traffic. This project doesn't use it, but goes straight to InfluxDB.

### Refresh

One run of `Update-TelegrafConfig.ps1`: download the config, and use it if it has changed and is valid. See [What happens on each refresh](how-it-works.md#what-happens-on-each-refresh).

### Registry

The database in which Windows keeps its settings. Paths in it start with a name such as `HKLM`. You can look at it with the program **Registry Editor**.

### Remoting

Short for PowerShell remoting: a part of Windows with which an administrator runs commands on other computers over the network.

### Scheduled task

A command that Windows runs by itself at set times. You can see them in the program **Task Scheduler**.

### Script

A text file with commands that run one after the other. The ones here end in `.ps1` (PowerShell) and `.cmd` (Command Prompt).

### Service

A program that Windows runs in the background, also when nobody is signed in. You can see them in the program **Services**.

### SYSTEM

The account that Windows itself uses. It may do anything on the computer. Its other name is LocalSystem.

### Telegraf

A free program by InfluxData that measures things and sends the results somewhere.

### Token

A long password for programs. InfluxDB calls it an "API token". Each token has a list of what it may do.

### TOML

The format in which a config is written. `[[inputs.cpu]]` starts a section, `name = "value"` is a setting, and everything after `#` is a comment.

### Unattended

Without anyone at the keyboard to answer questions.

### Zip file

One file that contains other files and folders, to download them together. Extract it before you use what is in it: right-click it, and choose **Extract All...**.
