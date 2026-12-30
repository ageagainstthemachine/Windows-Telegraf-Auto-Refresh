# Releasing

Nothing is released by merging. A release is started by hand, and a person approves it before anything is published.

## Steps

1. In a pull request, prepare the version:
   - Set it in `VERSION`.
   - In `CHANGELOG.md`, rename `## [Unreleased]` to the version, such as `## [2.1.0]`. Remove any text that says it isn't released.
   - Change the version in the names of downloads and folders in `README.md` and `docs/`. Search for the old version number to find them. Version 1.0.0 stays where it is mentioned for old versions of Windows.
   - Remove the note at the top of `README.md` if it says that this version isn't released yet.
2. Merge the pull request, and wait for **CI** to pass on `main`.
3. Go to **Actions > Release > Run workflow**. Leave **Rehearsal** ticked, and run it.
4. The run stops before **Publish**. Its summary shows the release notes, and the **release** artifact holds the built zip to download and try.
5. Choose **Review deployments** to approve or reject. Approving a rehearsal publishes nothing.
6. Run the workflow again with **Rehearsal** unticked, check it the same way, and approve it.

After approval, the workflow creates the tag, such as `v2.1.0`, and the GitHub release with the zip, its SHA-256 checksum and a record of where the zip was built. The files that were built before approval are the ones published.

## What is checked before approval

The run fails, without asking for approval, unless all of these are true:

- It was started on `main`.
- **CI passed** succeeded on that commit.
- The version has not been released. A rehearsal is still allowed for a released version.
- `CHANGELOG.md` has a section for the version.
- The `release` environment requires approval.

## What is in the zip

The scripts, `README.md`, `CHANGELOG.md`, `LICENSE` and the pages for users in `docs/`. The list is in `build/Build-Release.ps1`. It doesn't include `telegraf.exe`. **CI** checks that the links between the pages also work in the zip.

## GitHub settings this relies on

- An environment named `release` that has a required reviewer and only accepts `main`.
- A rule for `main` that needs a pull request and the **CI passed** check.
- A rule that protects `v*` tags.
- Private vulnerability reporting, in the security settings of the repository. [SECURITY.md](../SECURITY.md) sends people there.

## Choosing a version number

| Change | Example | Version |
|---|---|---|
| Bug fix only | Wrong file name | 1.0.0 to 1.0.1 |
| New feature that keeps existing usage working | New parameter | 1.0.0 to 1.1.0 |
| Existing setups might break | Removed parameter, changed exit code | 1.0.0 to 2.0.0 |

## If something goes wrong

Published versions are never replaced. Fix the problem and release a new version. If a published version is harmful, mark its GitHub release as a pre-release and say why in the notes.
