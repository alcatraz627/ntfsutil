<p align="center">
  <img src="assets/banner.svg" alt="NTFSUtil: read-write NTFS drives on macOS, written to only when the checks pass" width="100%">
</p>

<p align="center">
  Mount external NTFS drives read-write on macOS, from the menu bar or one command, without clicking past a warning.
</p>

<p align="center">
  <img src="https://img.shields.io/github/v/release/alcatraz627/ntfsutil" alt="Latest release">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey" alt="Platform: macOS 14 or later">
  <img src="https://img.shields.io/badge/shell-bash-4EAA25" alt="Shell: bash">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT">
  <img src="https://img.shields.io/badge/shellcheck-clean-brightgreen" alt="shellcheck: clean">
</p>

---

## About

macOS mounts NTFS read-only. Writing to an NTFS drive means running `ntfs-3g`,
which means building it yourself, running it as root, and trusting a binary
Apple never reviewed with a disk full of data you care about.

Most wrappers around that handle the trust problem by printing a warning and
making you pass `--force`. That is not a safety mechanism. At the moment you see
the warning you have no new information, so your only options are to click past
it or give up, and a tool that refuses every time until you pass `-f` teaches
you that the way to use it is to disable its checks.

ntfsutil moves the evidence earlier instead. `ntfsutil selftest` writes 8 MB
through your exact driver binary onto a throwaway image, unmounts, checks the
volume, remounts, and compares checksums. It needs no password, because
ntfs-3g only demands root for a real block device. On a clean pass it leaves a
receipt keyed to the driver's hash. After that, `ntfsutil rw` just mounts,
silently, because the question was already answered. Rebuild the driver and the
receipt lapses on its own.

## The menu bar app

<img src="assets/icon.svg" alt="" width="64" align="right">

NTFSUtil.app sits in the menu bar. When you plug in a drive, it mounts it for
writing. Before the Mac sleeps, it unmounts the drive, and it tells you when the
drive is safe to unplug.

- **Hover** over the icon to see each drive's state.
- **Click** for a panel with each drive, the reason when it is not writable, the
  actions that apply, and an Auto-mount switch.
- **Manager window:** every drive, every action, a log of what happened and why,
  and setup.

```bash
ntfsutil app install        # build and install the app. No password.
ntfsutil install-helper     # one password, once. Lets drives mount without one.
ntfsutil doctor             # what is in place, what is not, and the fix for each
```

A drive is written to only when its checks pass:

- the driver is proven
- Windows is not hibernated on it
- Windows has not flagged it
- its last write session closed properly

Otherwise it stays read-only and the app says why. A drive pulled out mid-write
stays read-only next time until you decide. [The menu bar app](docs/menu-bar-app.md)
walks through every part.

If the repo folder has moved and nothing runs, `bash relink.sh` repairs the
driver's library path.

## Quick start (command line)

```bash
git clone https://github.com/alcatraz627/ntfsutil.git
cd ntfsutil

# Build the ntfs-3g binaries into vendor/ (they are not tracked; see docs)
# → docs/building-ntfs-3g.md

ln -s "$PWD/ntfsutil.sh" ~/.local/bin/ntfsutil   # or anywhere on your PATH

ntfsutil selftest   # prove the driver once, no password, a few seconds
ntfsutil rw         # mount the connected NTFS drive read-write
```

## Everyday use

```bash
ntfsutil            # what is connected, what state it is in, what to type next
ntfsutil rw         # mount read-write
ntfsutil ro         # mount read-only
ntfsutil off        # unmount
ntfsutil selftest   # prove the driver (again, after any rebuild)
```

None of these take a disk identifier. With one NTFS drive connected they resolve
it; with several they ask which. The only prompt left on a healthy mount is
sudo's, which no wrapper can remove.

The longer forms are still there when you want them:

```bash
ntfsutil scan                     # list connected NTFS partitions
ntfsutil status disk4s1           # is it mounted, by what, where
ntfsutil mount disk4s1 --rw -n    # dry run: every check, nothing changed
ntfsutil mount disk4s1 ~/win --rw # mount at a path you choose
ntfsutil unmount --all -f         # unmount everything ntfsutil can see
```

`-n` is worth knowing about. It runs every check for real and changes nothing,
which makes it the honest rehearsal before a first mount on a drive that
matters.

## Requirements

| | |
|---|---|
| [FUSE-T](https://www.fuse-t.org) | provides `/usr/local/lib/libfuse-t.dylib`, installed separately |
| `ntfs-3g` | built locally into `vendor/`, see [docs/building-ntfs-3g.md](docs/building-ntfs-3g.md) |
| `jq`, `python3` | reading disk facts as JSON rather than scraping `diskutil` output |
| `coreutils` | optional, only for human-readable sizes; without it sizes print as bytes |

## Develop and test

```bash
bash app/build.sh             # build the app
bash tests/helper.sh          # the root helper, on image files
bash tests/scenarios.sh       # scripted situations through the real app logic
```

[AGENTS.md](AGENTS.md) lists every suite, the snapshot command and the release
steps. Changes are in [CHANGELOG.md](CHANGELOG.md).

## Documentation

| Document | What it covers |
|---|---|
| [The menu bar app](docs/menu-bar-app.md) | The icon, the hover card, the panel, the manager window, and quitting with a drive open |
| [Automatic mounting](docs/automatic-mounting.md) | The app, the rule for each drive, what has to be true before a write, and what happens in each situation |
| [The root helper](docs/root-helper.md) | What `install-helper` grants, the rules the helper enforces, and what each of its answers means |
| [Safety model](docs/safety-model.md) | Why a warning is not a gate, what the receipt proves, the two tiers of refusal, and why the running process is trusted over the state file |
| [Architecture](docs/architecture.md) | How the pieces fit, what a mount actually does step by step, where the three sources of truth disagree |
| [Building ntfs-3g](docs/building-ntfs-3g.md) | The build that works on Apple Silicon, including the three traps that each cost an hour |
| [Troubleshooting](docs/troubleshooting.md) | Every failure here is one that actually happened |

## Safety in one paragraph

Hard refusals have no override and `-f` does not touch them: internal disks,
non-NTFS filesystems, a missing driver, write-protected media, a device
something already holds, and `--rw` on real media with no valid receipt.
Everything else prints what it found and asks. If nothing was found worth
weighing there is no question, because the command you typed was the intent.
With no tty the answer is no, so scripts and agents need `-f`.

Read-only is the default. `ntfsutil rw` exists so that choosing to write is one
command rather than a flag you learn to always pass.

## What this cannot promise

The self-test proves the *driver* does not corrupt what it writes. It cannot
prove anything about your particular disk, and no test on a temp image ever
will. `ntfs-3g` is third-party software running as root on a filesystem Apple
does not support for writing. Keep backups of anything you would miss.

## License

MIT, for the scripts in this repository. See [LICENSE](LICENSE), which also
covers the GPLv2 status of `ntfs-3g` and why its binaries are not distributed
here.
