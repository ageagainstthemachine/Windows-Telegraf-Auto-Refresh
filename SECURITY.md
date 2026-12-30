# Reporting a security problem

**Please don't open an issue for it.** Issues are public.

Report it privately instead: go to the [Security tab](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/security), and choose **Report a vulnerability**. Only the maintainer sees the report. You need a GitHub account.

Please include:

- What someone could do with it, and what access they need first
- The steps to show it
- The versions of this project, Windows and Telegraf

Don't include a real token.

This is maintained by one person in their spare time, so an answer can take a while.

## Supported versions

| Version | Security fixes |
|---|---|
| Latest 2.x | Yes |
| 1.0.0 | Only for serious problems. It is for old versions of Windows and Telegraf that get no security fixes themselves. |

## What is not a problem in this project

- An administrator of the computer can read the token. This can't be prevented.
- Someone who can change the config in InfluxDB can run programs on the computers that use it. This is how Telegraf works.

Both are explained in [Security](docs/security.md), with what you can do about them.

Report problems in Telegraf or InfluxDB themselves to [InfluxData](https://www.influxdata.com/how-to-report-security-vulnerabilities/).
