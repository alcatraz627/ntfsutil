# NTFSUtil agent guide

Reader: an agent about to change this repo.

NTFSUtil mounts external NTFS drives read-write on macOS. It writes to a drive
only when the driver has proven itself and the drive is healthy. The owner's
primary backup drive is NTFS, so a mistake here can destroy irreplaceable data.

## Layout

| Part | Code | Job |
|---|---|---|
| CLI | `ntfsutil.sh`, `disklib.py`, `selftest.sh` | The commands people type: `rw`, `ro`, `off`, `selftest`, `scan` |
| Menu bar app | `app/Sources/` | Watches disks, decides, and shows the icon, panel and the one window (Drives, Activity, Setup, Settings, About) |
| Desktop widget | `app/Widget/`, `app/Vendor/ClaudeMacWidget` (the kit's half) | Reads the file `DesktopWidget.swift` writes. It has no buttons: a drive is unmounted where the app can say what is still open |
| Decisions | `app/Sources/Engine.swift` | Pure functions: what to do with a drive in each situation |
| Actions | `app/Sources/Coordinator.swift` | Runs the decisions through the helper and keeps state |
| Root helper | `root/ntfsutil-root` | The only code that runs as root, with a fixed list of verbs |
| Setup | `setup.sh` | `install-helper`: copies the helper and driver, writes one sudoers line |
| Driver | `vendor/` (not tracked) | ntfs-3g, built locally; see `docs/building-ntfs-3g.md` |

## Build, run, test

```bash
bash app/build.sh                      # build app/build/NTFSUtil.app
bash ntfsutil.sh app install           # build, install to ~/Applications, start at login
bash tests/helper.sh                   # the root helper, in dev mode on image files
bash tests/cli-parity.sh               # the CLI
bash tests/scenarios.sh                # scripted situations through the real coordinator
bash tests/widget-build.sh             # a widget that cannot be built leaves the app whole
bash tests/live-app.sh                 # the real app against real disk events (stop the app first)
python3 ~/.claude/scripts/suites/suites.py changed   # core, and what your files call for; `breaks` tests the tests (tests/suites.json)
app/build/NTFSUtil.app/Contents/MacOS/NTFSUtil --probe-engine     # the decision table, and what the window and widget say
app/build/NTFSUtil.app/Contents/MacOS/NTFSUtil --snapshot out.png --fixture <name> --view menu|hover|drives|activity|setup|settings-<page> [--light]
```

`--list-fixtures` lists every state a snapshot can draw, and `--help` every flag.
`--rehearse <dir> "steps" --view menu` uses the panel out of sight. `question` prints
what a confirmation says and `answer Cancel` presses its button. To stop the installed
app before `live-app.sh`, run
`launchctl bootout gui/$(id -u)/io.github.alcatraz627.ntfsutil`

## Before calling a change done

1. Run the suites the change touches. Run all of them for a change to the
   helper, the engine or the coordinator.
2. For a UI change, read snapshots in dark and light, then look at the real
   panel and window. A snapshot cannot show the translucent backdrop.
3. A change to anything that runs as root also needs `install-helper` run again
   and `sudo -n /Library/PrivilegedHelperTools/ntfsutil/ntfsutil-root version`
   to report `proven: true`.

## Release

Bump `VERSION`, add the `CHANGELOG.md` entry, run every suite, commit and push,
then `gh release create vX.Y.Z --notes-file <notes>`. There is no binary
download: the driver is GPLv2 and built on each machine.

## Constraints

- Never run a repair on a real drive: no `ntfsfix` without `-n`.
- Read-only is the default. A refusal is the safe answer when unsure.
- A real drive is always mounted by macOS first, and its block device is then busy. An image file never is.
  Test a change to the helper on an attached image: `tests/helper.sh` has to end without `NOT RUN`.
- Match mount points by their resolved path. `/var` and `/tmp` are links, and
  the mount table lists `/private/...`.
- The flair stays: the block map behind the app's name, and a drive's space as blocks, filled to the fullest drive's use.
  No other app uses it.
- The app follows the shared Mac app standard:
  `~/.claude/features/mac-apps/`.
- The app menu, Dock presence and translucent backdrop come from ClaudeMacKit,
  a copy in `app/Vendor/ClaudeMacKit/` that `build.sh` compiles. Never edit it:
  change the kit (`~/Code/Claude/claude-mac-kit`) and run its `scripts/kit-sync.sh`.
