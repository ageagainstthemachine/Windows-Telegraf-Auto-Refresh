# How it works

[Telegraf](glossary.md#telegraf) runs as a Windows [service](glossary.md#service) and reads its [config](glossary.md#config) from a file on the computer. A [scheduled task](glossary.md#scheduled-task) keeps that file the same as the config in [InfluxDB](glossary.md#influxdb). Because the file is on the computer, Telegraf also starts when the server is down.

```mermaid
flowchart LR
    subgraph server["InfluxDB 2"]
        C[Telegraf config]
        B[Bucket]
    end
    subgraph computer["Windows computer"]
        T[Scheduled task] --> F[Config file]
        F --> S[Telegraf service]
    end
    C -->|every hour| T
    S -->|metrics| B
```

In words: every hour, the scheduled task downloads the config from InfluxDB and saves it in a file. The Telegraf service reads that file, and sends its metrics to a [bucket](glossary.md#bucket) in InfluxDB.

## What happens on each refresh

The task runs the script `Update-TelegrafConfig.ps1`. It does this, in this order:

1. **Look at Telegraf.** If the service is disabled, do nothing at all. If an earlier refresh was interrupted, finish it. If Telegraf is stopped, start it.
2. **Download the config**, with the [token](glossary.md#token). If that fails, stop here. Telegraf keeps the config it has.
3. **Compare it** with the config in use. If they are the same, stop here. Telegraf is not restarted.
4. **Skip it if it was rejected before.** See [Rejected configs](#rejected-configs).
5. **Check it.** Telegraf's own check, `telegraf config check`, must accept it, and it must have at least one input and one output. If not, reject it.
6. **Use it.** Keep the previous config, put the new one in place, and restart Telegraf.
7. **Watch Telegraf for a minute.** If it stops, put the previous config back, start Telegraf on it, and reject the new one.

```mermaid
flowchart TD
    D[Download] -->|fails| K[Keep the current config]
    D --> E{Changed?}
    E -->|no| K
    E -->|yes| V{Valid?}
    V -->|no| K
    V -->|yes| R[Restart Telegraf on it]
    R --> W{Still running after a minute?}
    W -->|yes| N[Keep the new config]
    W -->|no| P[Put the previous config back]
```

A minute of watching is needed because Telegraf starts before it tries all outputs. If one can't connect, it can take a while before Telegraf gives up and stops.

This does not mean that every problem is noticed. If Telegraf keeps running but can't deliver its metrics, for example because the bucket name is wrong, the new config stays. Look at the data in InfluxDB after you change a config.

## Rejected configs

When a config is rejected, Telegraf keeps running on the one it had. The refresh remembers the rejected config and skips it from then on, so that a bad config doesn't restart Telegraf every hour.

It is tried again:

- when the config in InfluxDB changes,
- after 24 hours, because the cause can be gone without a change, such as a server that was down or a file that was missing, or
- when you [run a refresh with `-Force`](troubleshooting.md#run-a-refresh-by-hand).

The rejected config is kept in `C:\Program Files\Telegraf\config\telegraf.rejected.conf`. [A config was rejected](troubleshooting.md#a-config-was-rejected) shows how to find out what is wrong with it.

## When it runs

- **The first time** is one interval after the installation, so after an hour by default. The installation itself already downloads the config.
- **After that** it runs every hour, or at the [interval you chose](configuration.md#installer-parameters). Windows adds a random delay of up to 5 minutes, so that many computers don't ask the server at the same moment.
- **If the computer was off or asleep** at that time, it runs as soon as possible afterwards.
- **On a laptop** it also runs on battery power.
- **Only one refresh runs at a time.** Another one waits up to 5 minutes for the first.

If Telegraf crashes, Windows restarts it by itself after 5 minutes. If that doesn't happen, the next refresh starts it.

## What is stored where

| What | Where | Who can read it |
|---|---|---|
| `telegraf.exe`, `Update-TelegrafConfig.ps1`, `Uninstall-TelegrafAutoRefresh.ps1`, `Uninstall.cmd` | `C:\Program Files\Telegraf` | Everyone |
| `settings.json`: the address of the config and the name of the service, but no token | `C:\Program Files\Telegraf` | Everyone |
| The config files, see below | `C:\Program Files\Telegraf\config` | Administrators and [SYSTEM](glossary.md#system) |
| The token | In the [registry](glossary.md#registry), in the value `Environment` of `HKLM\SYSTEM\CurrentControlSet\Services\telegraf` | Administrators and SYSTEM |
| The service | `telegraf`, shown as **Telegraf Data Collector Service** | |
| The scheduled task | `Telegraf Auto Refresh`, which runs as SYSTEM | |
| What the refresh did | The Application [event log](glossary.md#event-log), source `TelegrafAutoRefresh` | Users who may read that log |

Only administrators and SYSTEM can change any of these files. Windows gives the token to the Telegraf service when it starts, under the name `INFLUX_TOKEN`. That is why `$INFLUX_TOKEN` works in a config.

### Files in the config folder

| File | What it is |
|---|---|
| `telegraf.conf` | The config that Telegraf uses. Don't edit it: the next refresh replaces it with the one from InfluxDB. |
| `telegraf.previous.conf` | The one it used before |
| `telegraf.rejected.conf` | The last config that was rejected |
| `telegraf.rejected.json` | When and why it was rejected |
| `telegraf.unproven` | Only there while a new config is being tried |
| `telegraf.new.conf`, `telegraf.partial`, `telegraf.previous.exe`, `refresh.lock` | Temporary files. They are only there during a refresh or an installation. |

## Why Telegraf can't do this itself

Telegraf has an option for this, `--config-url-watch-interval`, but it doesn't work with InfluxDB 2. It looks for changes with a kind of request (`HEAD`) that InfluxDB 2 doesn't answer for Telegraf configs.
