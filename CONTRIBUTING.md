# Contributing

Thank you for helping. For a question or an idea, [open an issue](https://github.com/ageagainstthemachine/Windows-Telegraf-Auto-Refresh/issues) first, so that nobody does work that doesn't fit. Report security problems [privately](SECURITY.md), not in an issue.

## What is where

| Path | Contents |
|---|---|
| `Install-TelegrafAutoRefresh.ps1`, `Update-TelegrafConfig.ps1`, `Uninstall-TelegrafAutoRefresh.ps1` | The scripts that users run |
| `Install.cmd`, `Uninstall.cmd` | Start them with a double-click |
| `docs/` | The pages for users, and [spec.md](docs/spec.md) (what it must do), [plan.md](docs/plan.md) (how it was built) and [releasing.md](docs/releasing.md) |
| `tests/` | [Pester](https://pester.dev) tests |
| `build/` | Scripts for checks, tests and releases |

## Rules for changes

- The scripts must run in **Windows PowerShell 5.1**, without extra modules.
- Whatever fails, Telegraf must keep running on a config that works.
- The token must never be printed, logged or passed on a command line. Don't pass it to a cmdlet either, because Windows can log that.
- A change in behavior needs a test, a change in the documentation, and an entry in `CHANGELOG.md` under `## [Unreleased]`.
- Don't put real tokens, names of people or computers, or internal addresses in anything. Use `influxdb.example.com` and `0123456789abcdef`.

## Run the checks on your computer

Install the two modules once:

```powershell
Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser
Install-Module Pester -RequiredVersion 6.3.0 -SkipPublisherCheck -Scope CurrentUser
```

**Lint** looks for mistakes in the scripts:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build/Invoke-Lint.ps1
```

It must end with `PSScriptAnalyzer: no findings.`

**The link check** tests that links between the pages, and to headings in them, work:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build/Test-DocLinks.ps1
```

**The tests:**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build/Invoke-Tests.ps1
```

This can take several minutes, and downloads Telegraf the first time. To run only one file, add its name, such as `-Filter Install.Tests.ps1`.

**Don't run the tests as administrator.** They don't need it.

### Why some tests only run on GitHub

Tests tagged `Elevated` really install and remove a service, a scheduled task, registry keys and a user. They could damage a Telegraf that you use. So they only run with administrator rights **and** in GitHub Actions, and are skipped everywhere else. GitHub runs them on new Windows Server 2022 and 2025 machines, with Telegraf 1.32.0 and 1.41.0, for every pull request.

## Pull requests

1. Make a branch from `main`, and keep the change small.
2. Run lint, the link check and the tests.
3. Open a pull request. **CI passed** must be green before it can be merged.

## Documentation

- Write for someone who has never used Telegraf, InfluxDB or PowerShell. Use short sentences and one action per step, and say what the reader should see.
- Run each command before you write it down, and quote messages exactly.
- Explain a thing on one page, and link to it from others.
- The user pages are also in the release zip. A page there can only have relative links to files that are in the zip too. For other files, use the full GitHub address. The link check finds mistakes in both.
- A new page for users must be added to the list in `build/Build-Release.ps1`.
