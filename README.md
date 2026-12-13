# Reposlet

[日本語](README.ja.md)

Reposlet is a read-only macOS viewer for discovering local Git repositories and browsing their status, history, and diffs. It also keeps the Finder “Git” tag in sync on a schedule.

Select the "Git" tag in the Finder sidebar to see every repository on your Mac.

## How it works

- Searches your home folder for folders that contain `.git` (a directory or a file) and adds the "Git" tag to them.
- Removes the tag from tagged folders that no longer contain `.git`.
- Never searches, tags or untags inside the excluded folders or inside folders whose names start with `.` (tools keep many internal repositories there, such as editor or AI tool history and `~/.nvm`).
- Everything runs inside the app: it walks the folders with the same OS mechanism as `find` (`fts`), reads and writes Finder tags through the macOS API, and asks Spotlight for tagged folders through its API (`MDQuery`). A sync takes about half a second without `~/Library`. The schedule is registered with `launchctl`. The repository browser reads data with the Git provided by the Command Line Tools (`/usr/bin/git`).

## Requirements

- macOS 14 or later
- Command Line Tools (`swiftc`; `xcode-select --install`)
- Xcode, only if you edit the icon

## Install

```bash
git clone https://github.com/zerollpaper/git-tag-sync.git
cd git-tag-sync
zsh install.sh                       # sync every day at 10:00 (first install)
zsh install.sh --hour 9 --minute 30  # or every day at the time you choose
```

`install.sh`:

1. builds `~/Applications/Reposlet.app`,
2. (re)creates the launchd job `local.git-tag-sync` (`~/Library/LaunchAgents/local.git-tag-sync.plist`),
3. moves `excludes.txt` from this folder to the app's data folder if you used version 0.3.0 or earlier.

Then open System Settings > Privacy & Security > **Full Disk Access** and add `~/Applications/Reposlet.app` with the "+" button. Without it, folders such as Documents, Desktop and Downloads cannot be searched.

If you already use Git Tag Sync, run the same `zsh install.sh` to upgrade. It replaces the old app with Reposlet and retains the exclusions, sync schedule, log, and last sync result.

### Why an app

A shell script started directly by launchd has nothing to grant Full Disk Access to, so it cannot read protected folders. The scheduled job starts Reposlet.app itself (with `--run`), and the app reads the folders with the permission you gave it.

### Code signing

macOS records Full Disk Access against the app's code signature.

- **If your keychain has a code signing certificate** (named "Local Code Signing" by default; set `GIT_TAG_SYNC_SIGN_ID` to use another), the app is signed with it. macOS then identifies the app by its identifier and certificate, so the permission survives reinstalls.
- **Otherwise the app is signed ad hoc.** macOS then identifies it by a hash of its contents, so after every reinstall you have to remove the app from the Full Disk Access list with "−" and add it again with "+" (an entry that is still switched on belongs to the old signature).

To create a self-signed certificate (valid for 10 years):

```bash
D=$(mktemp -d) && cd "$D"
printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=Local Code Signing\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > cert.cnf
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config cert.cnf -keyout key.pem -out cert.pem
PW=$(openssl rand -hex 16)
openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -inkey key.pem -in cert.pem -name "Local Code Signing" -out id.p12 -passout "pass:$PW"
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P "$PW" -T /usr/bin/codesign
cd / && rm -rf "$D"
```

The legacy `-certpbe`/`-keypbe`/`-macalg` options are needed because the keychain cannot import the default format of OpenSSL 3 and later. `security find-identity -p codesigning` lists the certificate with `CSSMERR_TP_NOT_TRUSTED`; that does not matter for signing or for Full Disk Access.

## Usage

The sidebar opens to your repositories. Expand a folder or search by name or path. Selecting a repository opens the commit graph and diff panes on the right. Click a remote name in the repository header to open its project page in your browser. The branch menu above the graph filters the history. The sidebar uses the same discovery and exclusions as tag sync and flags working-tree changes, local-only commits, and repositories without a remote or fetched refs.

Use the external-link button beside a branch, commit, or selected file to open it in your browser. On supported hosts, a local branch links to its fetched upstream. Commit and file links use a commit ID reachable from fetched remote branches, so they identify a specific revision.

The toolbar shows the selected repository’s name and path. Toggle the sidebar with the button on the left of the toolbar. Drag the handle between history and diffs to resize them.

The history graph uses color to help trace branches. Hover over a line or commit dot to highlight that path and see its branch labels.

Use the filter button beside repository search to select Uncommitted, Local-only, or both. Selecting both shows repositories that match either condition. Choose All repositories to clear the filters. The filter works with name and path searches and keeps the matching repositories in their folder hierarchy.

Press ⌘K to search repositories, ⌘F to filter changed files by name or path, and ⌘R to refresh repositories. In either search field, use ↑ or ↓ to highlight a match, then press Return to open it. Return opens a single match directly, and Escape clears the filter.

The **Finder Tags** section of the sidebar opens the tag management pages:

- **Last Run**: status, time, counts (unchanged, tagged, untagged), the folders that changed, warnings and the log of that run. If some folders could not be read, it points you to Full Disk Access.
- **Tagged Folders**: every folder that currently has the "Git" tag (found with Spotlight). Show it in Finder or exclude it.

Open **Reposlet → Settings…** (⌘,) or click the sidebar gear without leaving the current repository. Choose the language in **General** and the schedule in **Finder Tag Sync**.

**Search & Exclusions** shows the search scope and excluded folders shared by the repository browser and tag sync. Add folders with "Add Folder…" and remove them with "−". **Excluding a folder removes the "Git" tag from it and from everything inside it.** After you stop excluding it, the repositories inside are tagged at the next sync.

The local-only count includes each commit reachable from any local branch that is absent from the locally fetched remote refs. It includes branches without an upstream and branches checked out elsewhere. A pushed branch can have zero local-only commits while still awaiting a merge into `main`. Use the refresh button to reread the local state. The browser uses the remote refs already on disk and does not fetch or change repositories.

Select a commit or a branch comparison to see the changed files in a folder tree. Each folder shows its change count and can be expanded or collapsed. Select a file to open its patch beside the list. Commit changes are relative to the first parent, and branch comparison shows the changes from the common ancestor to the target branch. **Working tree** groups files by staging status.

The **Last Run** header shows the next scheduled run, "Change…" (change the schedule), "Open Full Log" (open the log in Console) and "Sync Now" (syncs right in the app and writes to the same log).

### Schedule

Open Settings → Finder Tag Sync or click "Change…" next to the next run. Choose a schedule and click Save.

- **Every day** at a time,
- **Every few hours**: every 1, 2, 3, 4, 6, 8 or 12 hours from a start time,
- **Never**: only when you click "Sync Now".

You can also turn on **Also sync at login**. If the Mac was asleep at a scheduled time, the sync runs when it wakes up. "Every N hours" is registered as a list of times (`StartCalendarInterval`) for that reason. The setting lives in the launchd plist; running `install.sh` again keeps it unless you pass `--hour`/`--minute`.

### Excluded folders

They are saved in `~/Library/Application Support/Git Tag Sync/excludes.txt` (created from `excludes.example.txt` the first time). One folder per line (`~` is allowed); blank lines and lines starting with `#` are ignored. You can also edit the file by hand; tags inside a folder you add by hand are not removed, so add it in the app if you want that.

`~/Library` contains a very large number of folders and takes most of the search time. Keep it excluded unless you keep repositories there.

### Log

Each sync is appended to `~/Library/Logs/git-tag-sync.log`: a start line, the folders that were tagged (`ADD`) or untagged (`REMOVE`), warnings, a `SUMMARY` line and a finish line with the exit code. The last result is also saved to `~/Library/Application Support/Git Tag Sync/last-run.json`, which the app shows.

### Language

The app and its log are in English or Japanese. By default they follow your macOS language. To choose one for this app only, use Settings → General → Language ("System Setting", "English" or "日本語"); the window switches at once, and the scheduled sync writes its log in the same language. `install.sh` and `uninstall.sh` follow `LANG` (or your macOS language if `LANG` is not set).

## Uninstall

```bash
zsh uninstall.sh                 # keep the "Git" tags
zsh uninstall.sh --remove-tags   # remove every "Git" tag in your home folder first
```

This removes the launchd job, the app and the saved result. It keeps the excluded folders list and the log. Remove the app from the Full Disk Access list with "−".

## Files

| File | Purpose |
|---|---|
| `Sources/main.swift` | The app. With `--run` it syncs without a window and saves the result (the scheduled job uses this); with `--untag <folder>` it removes the tag from that folder and everything inside (`uninstall.sh --remove-tags` uses this); opened normally it shows the window |
| `excludes.example.txt` | The default excluded folders, bundled into the app |
| `install.sh` / `uninstall.sh` | Install and uninstall |
| `VERSION` / `CHANGELOG.md` | The version (shown in the app) and the changes |
| `GitTagSync.icon` | The icon (Icon Composer format), with dark, clear and tinted variants |
| `Resources/` | The compiled icon (run `tools/build-icon.sh`, which needs Xcode, after editing `GitTagSync.icon`) and the translations (`*.lproj/Localizable.strings`; English is the source, so `en.lproj` is empty). Run `tools/check-strings.py` to find missing translations |

## Checks

Run `zsh tools/check-repositories.sh` to check discovery, working-tree states, commit counts, graph layout and diffs using temporary Git repositories.

## License

MIT. The repository browser includes components from RepoDeck v1.11.0, copyright © 2026 Sergio Farfan. The app bundles [the RepoDeck MIT license](Resources/LICENSE-RepoDeck).
