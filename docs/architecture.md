# How it fits together

## The pieces

```
  ntfsutil.sh          the CLI: commands, gates, confirms, state
    │
    ├── disklib.py     reads diskutil -plist, prints JSON. Read-only, always.
    │
    ├── vendor/bin/    ntfs-3g, mkntfs, ntfsfix and friends, built locally
    ├── vendor/lib/    libntfs-3g.90.dylib, relinked to this path and re-signed
    │
    ├── state/
    │     mounts.json        mounts this tool made
    │     driver-proof.json  receipt: this driver passed its selftest here
    │
    └── selftest.sh    proves the driver on a throwaway image, writes the receipt

  FUSE-T (/usr/local/lib/libfuse-t.dylib)   installed separately, not vendored
```

`disklib.py` exists because `diskutil`'s human-readable table shifts between
macOS versions, and parsing it is how you get a tool that breaks on upgrade. It
reads `diskutil -plist` and emits JSON, so the shell never scrapes columns. It
has one other property worth keeping: it never mounts, unmounts, or writes
anything, so any question the CLI needs answered can be answered safely.

## The optional pieces

Automatic mounting adds three things on top of the CLI. None of them is needed
for the commands above.

```
  app/                 NTFSUtil.app: menu bar icon, manager window
    Sources/
      Watchers.swift     disk and sleep events from macOS
      Engine.swift       the decisions, with no I/O, as a table of cases
      Coordinator.swift  acts on the decisions, re-checks what is really mounted
      Views.swift        the menu panel and the three tabs
      Sim.swift          plays scripted situations for tests/scenarios.sh

  root/ntfsutil-root   the helper that runs as root, installed outside the repo
  setup.sh             install-helper, uninstall-helper, app, doctor
  relink.sh            repairs the driver's library path after the repo moves
```

The app never mounts anything itself. It asks the helper, and the helper applies
the rules that protect a drive, so they hold for the terminal too. What happens
in each situation is in [automatic-mounting.md](automatic-mounting.md), and what
the helper grants and refuses is in [root-helper.md](root-helper.md).

## Why a self-built ntfs-3g

macOS ships a read-only NTFS driver. Writing needs ntfs-3g, and ntfs-3g needs
FUSE. Since the kext-based options went away, FUSE-T provides a userspace
alternative that speaks NFS instead of loading a kernel extension.

The Homebrew formula for ntfs-3g now requires Linux, so the binaries here are
built from a full clone with two macOS-specific workarounds, both documented in
[building-ntfs-3g.md](building-ntfs-3g.md). They are not tracked in git: see the
comments in `.gitignore` for why.

## What a mount actually does

```
  ntfsutil rw
    │
    ├─ resolve the single NTFS partition            (no identifier to type)
    ├─ read its facts via disklib.py
    │
    ├─ HARD refusals: internal disk · not NTFS · driver missing
    │                 write-protected · already held · unproven driver
    │
    ├─ warnings, if any → print → ask y/N           (silent when none)
    │
    ├─ diskutil umount        tear down the macOS read-only mount
    ├─ sudo ntfs-3g /dev/…    the write mount, root required
    ├─ poll up to 30s         the driver daemonises before the mount appears
    │     └─ on failure: restore the macOS mount, unless ntfs-3g holds the device
    │
    └─ record it in state/mounts.json
```

Two steps in that sequence are less obvious than they look.

**The teardown comes first and is not optional.** Two drivers on one block
device is the corruption case, so the macOS mount has to go before ntfs-3g
takes over. That is also what creates the failure mode the rollback exists for:
between the teardown and a successful mount, the drive is mounted nowhere.

**The poll is not a fixed sleep.** ntfs-3g daemonises and returns 0 before the
mount is visible, measured at roughly 0.1s on a small image. A 1.9 TiB external
drive takes longer, and a cold or spun-down one longer still, so the tool polls
rather than guessing a duration.

## Where the truth lives

Three sources can answer "is this drive mounted, and by what", and they
disagree in ways that matter:

| Source | Knows about | Fails when |
|---|---|---|
| `pgrep` for the ntfs-3g process | any ntfs-3g mount, recorded or not | the mount point contains a space |
| `state/mounts.json` | mounts this tool recorded | a run died between mounting and recording |
| `diskutil` / `mount` | the macOS mount | it says nothing about ntfs-3g |

The process is asked first everywhere, because it is the only one that reflects
reality rather than bookkeeping. This is why generated mount points never
contain a space: the mount point is read back out of the process argv, where a
space is indistinguishable from an argument boundary.

## Mount point naming, and a trap in it

A volume named `Elements` mounts at `~/ntfs-Elements`. FUSE-T then registers it
in the mount table **lowercased**, as `~/ntfs-elements`. Both paths work for you
because the home directory is on a case-insensitive filesystem, but a
case-sensitive string match against the mount table will not find it.

That cost a real bug: the post-mount check reported a live mount as missing,
which fired the rollback against a mount that had actually succeeded, leaving
two drivers on the device. `is_live_mount` matches case-insensitively for this
reason, which is safe here precisely because the filesystem is case-insensitive
and two mount points differing only in case cannot both exist.

## Dependencies

- **FUSE-T**, installed separately at `/usr/local/lib/libfuse-t.dylib`
- **jq** and **python3** for the JSON path
- **coreutils** for `numfmt`, used only to print human-readable sizes. Without
  it, sizes print as raw bytes and nothing else changes.
- Optionally, a `colors.sh` and `pick.sh` from the author's shell library for a
  nicer confirm prompt. Absent everywhere else, and the tool degrades to plain
  output and a `/dev/tty` read. `NTFSUTIL_TUI_DIR` overrides where it looks.
