# Reposlet

[日本語](README.ja.md)

Reposlet finds Git repositories on your Mac and shows their status, history, and diffs. It includes a terminal for running Git commands and can keep the Finder “Git” tag in sync.

![Reposlet showing a repository folder tree, commit graph, and file diff](docs/screenshot-en.jpg)

## Requirements

- macOS 14 or later
- Swift 6.2 or later to build the app (Xcode or Command Line Tools)
- A network connection on the first build so SwiftPM can fetch dependencies
- Xcode, only if you edit the icon

## Install

```bash
git clone https://github.com/zerollpaper/reposlet.git
cd reposlet
zsh install.sh                       # sync every day at 10:00 (first install)
zsh install.sh --hour 9 --minute 30  # or every day at the time you choose
```

`install.sh`:

1. builds `~/Applications/Reposlet.app`,
2. (re)creates the launchd job `local.reposlet` (`~/Library/LaunchAgents/local.reposlet.plist`),
3. moves `excludes.txt` from this folder to the app's data folder if you used version 0.3.0 or earlier.

Open System Settings → Privacy & Security → **Full Disk Access** and add `~/Applications/Reposlet.app` to include protected folders such as Documents and Desktop in discovery.

If you already use Git Tag Sync, run the same `zsh install.sh` to upgrade. The installer replaces the old launchd job, keeps the sync schedule, and moves the exclusions, log, and last sync result to the Reposlet paths below. If a destination already contains a file, both copies are kept. The app keeps the `local.git-tag-sync` bundle identifier for macOS permissions.

If you already have a clone, run `git remote set-url origin https://github.com/zerollpaper/reposlet.git` from that folder to use the new repository address.

Use `zsh install.sh --build-only /path/to/output` to build `Reposlet.app` for testing without installing or registering the job.

### Why an app

A shell script started directly by launchd has nothing to grant Full Disk Access to, so it cannot read protected folders. The scheduled job starts Reposlet.app itself (with `--run`), and the app reads the folders with the permission you gave it.

### Code signing

macOS records Full Disk Access against the app's code signature.

- **If your keychain has a code signing certificate** (named "Local Code Signing" by default; set `REPOSLET_SIGN_ID` to use another), the app is signed with it. macOS then identifies the app by its identifier and certificate, so the permission survives reinstalls.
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

## Browse repositories

Reposlet searches the configured folders for Git repositories, including linked worktrees. It starts with your home folder (`~`). Expand folders in the sidebar or search by repository name or path.

- **Check status.** Repository rows show icons and counts for uncommitted changes and unpushed commits. Separate icons identify repositories without remotes and those without fetched remote refs. Hover over an icon for details.
- **Filter the list.** Above search, icons show how many repositories match each status within the current search results. Hover over an icon to see its status, or click it to toggle that filter. Active filters have an outline and a checkmark in the menu next to search. With multiple statuses selected, any of them can match. **All repositories** clears the status filter. You can combine it with name or path search and keep the matching folder hierarchy.
- **Read history.** Choose a branch above the commit graph or show all branches. Hover over a graph line or dot to highlight the path and see its branch labels. Drag the handle between history and diffs to resize the panes.
- **Inspect a diff.** The file tree has folder counts and per-file patches. **Commit** shows changes relative to the first parent. **Working tree** groups staged, unstaged, untracked, and conflicted files. **Branch comparison** shows changes from the common ancestor to the selected target branch.

When fetched remote refs are available, the unpushed count includes commits reachable from any local branch and absent from every fetched remote ref, counted once. This includes branches without an upstream and branches you haven't checked out. Refresh uses the Git data already on disk.

Click the Reposlet icon in the macOS menu bar to bring an existing repository window to the front. If the window is already in front or is closed, the icon opens a menu showing how many repositories have uncommitted changes, unpushed commits, or no remote across all configured search folders. The menu shows the previous counts while refreshing, then updates the numbers. While the menu is open, it checks repositories whose files or Git state change. Choose a repository from a status submenu to open its details, or choose **Open Matching Repositories** to open the filtered list. Closing the windows keeps Reposlet in the menu bar and removes its running icon from the Dock. The menu also opens Settings and About Reposlet. Use **Check for Updates…** to compare your version with the latest GitHub release, or **Quit Reposlet** to quit the app.

### Open a terminal

Select a repository and use the terminal button in the toolbar to open a shell in that folder. Use **+** in the terminal header to add another shell for the same repository and the session menu to switch between shells. While the pane is open, selecting another repository shows its last-used session or offers to open one.

Shells stay open as you switch repositories. Each new shell starts at the selected repository's root. Reposlet updates status, history, and diffs for repositories with open sessions when their files change. Use **×** to end the displayed session. Closing the last session for that repository also closes the pane.

### Open in a browser

The remote name or menu in the toolbar opens the repository or project page. On supported hosts, use the external-link button beside the branch picker, commit ID, or selected file to open that item. Local branches use their fetched upstream. Commit and file links use a specific commit reachable from a fetched remote branch. Overleaf links to the project editor.

### Keyboard shortcuts

- **⌘K** focuses repository search. **⌘F** focuses changed-file search when there are files to search.
- **⌘R** refreshes repository discovery and status.
- In either search field, **↑** and **↓** highlight a result. **Return** opens it or the single matching result. **Esc** clears the text search.
- **⌘,** opens Settings. **⌃⌘S** toggles the sidebar.

## Finder tags and sync

Reposlet can tag discovered repositories with **Git** and remove that tag from folders that are no longer repositories. You can use the tag in Finder to browse tagged folders. The repository viewer and tag sync use the same discovery and exclusions.

- **Last Run** shows the last result, changes, warnings, and next scheduled run. Use **Sync Now** to run it, or **Open Full Log** to view the log in Console.
- **Tagged Folders** lists folders currently found by Spotlight with that tag. You can reveal a folder in Finder or exclude it.
- **Settings → Search & Exclusions** manages the search folders and exclusions used by the repository list and tag sync.

### Schedule

Open Settings → Finder Tag Sync or click "Change…" next to the next run. Choose a schedule and click Save.

- **Every day** runs at the chosen time.
- **Every few hours** runs every 1, 2, 3, 4, 6, 8 or 12 hours from a start time.
- **Never** disables scheduled times. You can still sync manually or at login if enabled.

You can also turn on **Also sync at login**. If the Mac was asleep at a scheduled time, the sync runs when it wakes up. "Every N hours" is registered as a list of times (`StartCalendarInterval`) for that reason. The setting lives in the launchd plist; running `install.sh` again keeps it unless you pass `--hour`/`--minute`.

### Search folders and exclusions

Add or remove folders under **Search Folders**. For example, add `~/Projects` and remove `~` to search only `~/Projects`. An empty list leaves no folders eligible for discovery or tag sync. Removing a search folder leaves existing tags in place. Search folders are stored in `~/Library/Application Support/Reposlet/search-folders.json`.

**Exclude folders whose names start with “.”** is on by default. Turn it off to include those folders in discovery and tag sync. Explicitly excluded folders and Git metadata directories are still skipped.

Adding an **Excluded Folder** removes the Git tag from it and its descendants. Removing an exclusion makes repositories within the search scope eligible at the next sync.

Exclusions are saved in `~/Library/Application Support/Reposlet/excludes.txt` (created from `excludes.example.txt` the first time). One folder per line (`~` is allowed); blank lines and lines starting with `#` are ignored. You can also edit the file by hand; tags inside a folder you add by hand are not removed, so add it in the app if you want that.

`~/Library` contains a very large number of folders and takes most of the search time. Keep it excluded unless you keep repositories there.

### Log

Each sync is appended to `~/Library/Logs/reposlet.log`: a start line, the folders that were tagged (`ADD`) or untagged (`REMOVE`), warnings, a `SUMMARY` line and a finish line with the exit code. The last result is also saved to `~/Library/Application Support/Reposlet/last-run.json`, which the app shows.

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
| `Sources/Repository*.swift` | Repository discovery, Git reads, and the repository workspace |
| `excludes.example.txt` | The default excluded folders, bundled into the app |
| `install.sh` / `uninstall.sh` | Install and uninstall |
| `VERSION` / `CHANGELOG.md` | The version (shown in the app) and the changes |
| `Reposlet.icon` | The icon (Icon Composer format), with dark, clear and tinted variants |
| `Resources/` | The compiled icon (run `tools/build-icon.sh`, which needs Xcode, after editing `Reposlet.icon`) and the translations (`*.lproj/Localizable.strings`; English is the source, so `en.lproj` is empty). Run `tools/check-strings.py` to find missing translations |

## Checks

Run `zsh tools/check-repositories.sh` to check discovery, status filters, local-only counts, graph layout, diffs, and remote links with temporary Git repositories. Run `python3 tools/check-strings.py` to check localization.

## License

MIT. The repository browser includes components from RepoDeck v1.11.0, copyright © 2026 Sergio Farfan. The app bundles [the RepoDeck MIT license](Resources/LICENSE-RepoDeck).
