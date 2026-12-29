# Plan

Status: **approved** (2026-12-29). Implements [spec.md](spec.md).

| Milestone | Result | Release |
|---|---|---|
| **1. Safe batch scripts** | The old scripts are fixed, tested and released through the approval step | v1.0.0 |
| **2. New scripts, basic path** | Install, refresh and uninstall work from start to finish on a real Windows machine | None |
| **3. Failure handling** | Every failure in the spec is handled and tested | None |
| **4. Documentation and release** | Complete new documentation, tested by following it | v2.0.0 |

Milestones 1 and 2 are detailed here. Milestones 3 and 4 are outlined, and get detailed when milestone 2 is done.

## Milestone 1: safe batch scripts (v1.0.0)

This is first because the uninstaller bug can delete people's files, and because it proves the tests and release process on something small.

### 1.1 Repository basics

- **Goal:** add the license and changelog, and remove the unused branch.
- **Files:** `LICENSE`, `CHANGELOG.md`, `VERSION`, `.gitattributes`, `.gitignore`
- **Depends on:** nothing
- **Interface:** `VERSION` holds one line, such as `1.0.0`. Each changelog section starts with `## [1.0.0]`.
- **Accepted when:** GitHub shows the license as LGPL-2.1, `.cmd` files always check out with Windows line endings, and `development` is gone.
- **Parallel:** no, do first

### 1.2 Fix the batch scripts

- **Goal:** requirements L1 to L5.
- **Files:** `install_telegraf.cmd`, `restart_telegraf.cmd`, `uninstall_telegraf.cmd`
- **Depends on:** 1.1
- **Interface:** the token and URL are set once, at the top of the installer. The scheduled task passes the URL to `restart_telegraf.cmd` as its only argument. All three scripts exit with 0 on success and 1 on failure.
- **Accepted when:** the four v1.0.0 acceptance criteria pass in 1.3.
- **Parallel:** yes, with 1.3 and 1.4
- **Watch for:** batch quoting, and whether the service and task see a newly set machine-wide variable without a reboot. The check in L3 uses `telegraf --test`, which briefly collects metrics once, because older versions have no `config check`.

### 1.3 Tests and CI

- **Goal:** automated tests on real Windows, which milestone 2 can reuse.
- **Files:** `.github/workflows/ci.yml`, `.github/dependabot.yml`, `PSScriptAnalyzerSettings.psd1`, `build/Invoke-Lint.ps1`, `build/Invoke-Tests.ps1`, `build/Get-Telegraf.ps1`, `tests/support/FakeConfigServer.ps1`, `tests/Batch.Tests.ps1`
- **Depends on:** 1.1, and 1.2 before the tests can pass
- **Interface:**
  - `Get-Telegraf.ps1 -Version <x.y.z>` downloads Telegraf, checks it against a hash stored in the repository, and returns the path to `telegraf.exe`.
  - `FakeConfigServer.ps1 -Port -Token -ConfigPath` returns the file's current contents, or 401 if the token is wrong. Like InfluxDB 2, it doesn't support `HEAD`.
  - CI ends in a single job named `CI passed`.
- **Accepted when:** the tests fail against today's scripts and pass against the fixed ones, using Telegraf 1.27.4.
- **Parallel:** yes, with 1.2 and 1.4

### 1.4 Release workflow

- **Goal:** the release button, rehearsal and approval step in the spec.
- **Files:** `.github/workflows/release.yml`, `build/Build-Release.ps1`, `docs/releasing.md`
- **Depends on:** 1.1, and the `CI passed` job name from 1.3
- **Interface:** `Build-Release.ps1` reads `VERSION` and `CHANGELOG.md`, and writes the zip, `SHA256SUMS.txt`, `notes.md` and `version.txt` to `dist/`. Tags look like `v1.0.0`.
- **Accepted when:** the build script produces a correct zip locally, and fails if the changelog section is missing.
- **Parallel:** yes, with 1.2 and 1.3

### 1.5 README corrections

- **Goal:** make the current README correct for v1.0.0. The full rewrite is in milestone 4.
- **Files:** `README.md`
- **Depends on:** 1.2
- **Accepted when:** it covers supported versions, what the machine-wide token exposes, what hasn't been tested, and how to uninstall. The `development` section is gone.
- **Parallel:** no

### 1.6 Review, GitHub settings and release

- **Goal:** publish v1.0.0.
- **Files:** none, apart from fixes the review calls for
- **Depends on:** 1.1 to 1.5
- **Steps:**
  1. Review the changes and fix what is found.
  2. Open a pull request, and merge it once CI passes.
  3. Set up GitHub like PSWinEventLogTool: a `release` environment that needs the maintainer's approval and only accepts `main`, a rule that `main` needs a pull request and `CI passed`, and protected `v*` tags.
  4. Run a rehearsal.
  5. Start the real release and stop. **The maintainer approves it.**
- **Accepted when:** both release acceptance criteria pass.
- **Parallel:** no

## Milestone 2: new scripts, basic path

One machine can install, pick up a config change, ignore an unchanged config, survive the server being down, and uninstall.

### 2.1 Test the token storage

- **Goal:** settle the main technical risk before building on it.
- **Files:** a temporary workflow on a branch that is never merged, and a short result added to `docs/spec.md`
- **Depends on:** milestone 1
- **Accepted when:** these are answered on a real Windows runner:
  - Does Telegraf get `INFLUX_TOKEN` from the service's own registry key?
  - With that key restricted, is a standard user unable to read it?
  - With that key restricted, do start, stop, status and uninstall still work?
- **If it fails:** use the fallback in the spec, and tell the maintainer before continuing.
- **Parallel:** no, it decides how 2.2 and 2.3 work

### 2.2 Refresh script

- **Goal:** requirements R1, R2, R3, R6, R8 and R9.
- **Files:** `Update-TelegrafConfig.ps1`, `tests/Update.Tests.ps1`
- **Depends on:** 2.1
- **Interface:**
  - `Update-TelegrafConfig.ps1 [-Force]`
  - Reads `settings.json`: `{ "configUrl": "...", "serviceName": "telegraf" }`
  - Exit codes: 0 up to date or updated, 1 unexpected error, 2 download failed, 3 config rejected, 4 rolled back, 5 Telegraf not running
  - Event source `TelegrafAutoRefresh`, with a fixed event ID for each outcome
- **Accepted when:** unit tests cover each decision without administrator rights.
- **Parallel:** possible with 2.3 once this interface is fixed, but one implementer is simpler

### 2.3 Installer and uninstaller

- **Goal:** requirements I1 to I5, I8, U1, U2 and S1 to S4.
- **Files:** `Install-TelegrafAutoRefresh.ps1`, `Uninstall-TelegrafAutoRefresh.ps1`, `Install.cmd`, `Uninstall.cmd`, and removal of the batch scripts, which stay available in v1.0.0
- **Depends on:** 2.1, 2.2
- **Interface:**
  - `Install-TelegrafAutoRefresh.ps1 -ConfigUrl <url> [-TokenFile <path>] [-TelegrafPath <path>] [-RefreshMinutes 60]`. It asks for the token if there is no `-TokenFile`, and looks for `telegraf.exe` beside the script by default.
  - `Uninstall-TelegrafAutoRefresh.ps1` has no required parameters.
  - Scheduled task name: `Telegraf Auto Refresh`
- **Accepted when:** 2.4 passes.
- **Parallel:** no

### 2.4 End-to-end tests

- **Goal:** prove the basic path with real Telegraf and a real service.
- **Files:** `tests/EndToEnd.Tests.ps1`, `.github/workflows/ci.yml`, and removal of `tests/Batch.Tests.ps1`
- **Depends on:** 2.2, 2.3
- **Accepted when:** v2.0.0 acceptance criteria 2, 3, 7, 8 and 9 pass, and so does the "server down" case of criterion 4. This is on Windows Server 2022 and 2025, with Telegraf 1.32.0 and 1.41.0.
- **Parallel:** no

### 2.5 Review

- **Goal:** find correctness and security problems before more is built on this, especially in file deletion, permissions, token handling and anything run as SYSTEM.
- **Files:** none, apart from fixes
- **Depends on:** 2.1 to 2.4
- **Accepted when:** no serious findings are open, and CI passes.
- **Parallel:** no

Until v2.0.0 is out, the README on `main` says the new scripts are unfinished and points to v1.0.0.

## Milestone 3: failure handling (outline)

- Roll back when Telegraf doesn't stay running on a new config, and don't retry a rejected config (R4, R5)
- Start Telegraf if it is stopped, unless it is disabled (R7)
- Clean up after a failed first install (I7), and support running the installer again (I6)
- Finish an uninstall when parts are missing (U3)
- Test every remaining failure in v2.0.0 acceptance criteria 4, 5 and 10

## Milestone 4: documentation and v2.0.0 (outline)

Documentation comes after the behavior is settled, so it describes what the scripts really do.

| Page | Contents |
|---|---|
| `README.md` | What this is, who it's for, a short install, and links to everything else |
| `docs/getting-started.md` | From nothing to metrics arriving, including every step in InfluxDB |
| `docs/how-it-works.md` | What happens on each refresh, with a diagram, and what is stored where |
| `docs/configuration.md` | Every setting, and changing them later |
| `docs/unattended-install.md` | Installing on many machines without prompts |
| `docs/security.md` | Who can read the token, limiting what it can do, and replacing it |
| `docs/troubleshooting.md` | Organized by symptom, with every event ID and exit code |
| `docs/uninstall.md` | Removing v2, and removing the old scripts before installing v2 |
| `docs/glossary.md` | Plain explanations of the terms used |
| `CONTRIBUTING.md`, `SECURITY.md`, `docs/releasing.md`, issue and pull request templates | For contributors and maintainers |

Steps:

1. Check the InfluxDB and Telegraf steps against their current official documentation.
2. Write the pages, and run every command in them.
3. Have a reviewer who sees only the documentation, not the code, try to follow it and report every point where they had to guess.
4. The maintainer follows the getting-started guide on their Windows 11 machine with their InfluxDB 2 server. This also covers a reboot with the server unreachable, which CI can't test.
5. Rehearse, then release v2.0.0 after the maintainer approves.

## Delegation

One implementer works at a time. The parallel tasks are small and closely linked, so splitting them would cost more in coordination than it saves.

| Role | Tasks | Built-in agent | Model | Effort |
|---|---|---|---|---|
| Implementer | 1.1 to 1.5 | general-purpose | Sonnet 5.6 | High |
| Reviewer | 1.6 | general-purpose, told not to edit | Opus 5.6 | High |
| Implementer | 2.1 to 2.4 | general-purpose | Opus 5.6 | High |
| Reviewer | 2.5 | general-purpose, told not to edit | Opus 5.6 | High |
| Implementer | Milestone 3 | general-purpose | Opus 5.6 | High |
| Reviewer | Milestone 3 | general-purpose, told not to edit | Opus 5.6 | High |
| Researcher | Milestone 4, step 1 | general-purpose | Sonnet 5.6 | Medium |
| Implementer | Milestone 4, step 2 | general-purpose | Opus 5.6 | Medium |
| Reviewer | Milestone 4, step 3 | general-purpose, given only the documentation | Haiku 5.5 | Medium |

- **Model choice:** milestone 1 mostly adapts files that already work in PSWinEventLogTool, so it gets the cheaper model. Milestones 2 and 3 handle tokens, permissions and code run as SYSTEM, so they get the stronger one. A smaller model suits the documentation test because it is less likely to fill gaps from its own knowledge.
- **Reviewers** start without the implementer's reasoning, so they judge the work itself.
- **No researcher until milestone 4**, because the research for milestones 1 to 3 is already in the spec.
- **No new agent types** are needed.

The main session gives out tasks, checks the results, and does everything on GitHub: commits, pushes, pull requests, merges and settings. Agents don't commit or push.

### Where work stops for the maintainer

1. Now, to approve this plan
2. To approve the v1.0.0 release
3. If the token storage test (2.1) fails
4. After milestone 2, to approve the details of milestones 3 and 4
5. To test on their own machine, then approve the v2.0.0 release
