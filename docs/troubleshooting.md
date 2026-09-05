# Troubleshooting

Every entry here is a failure that actually happened, not a hypothetical.

## `ntfsutil rw` refuses: "driver has never been proven on this machine"

Working as designed. Run `ntfsutil selftest`. It takes seconds, needs no
password, and touches nothing but a temp file. See
[safety-model.md](safety-model.md) for why this is a refusal rather than a
warning.

## `ntfsutil rw` refuses: "the driver binary has changed since it was last proven"

You rebuilt ntfs-3g. The receipt is keyed to the binary's hash, so it lapsed on
purpose. Run `ntfsutil selftest` again.

## "The mount command returned, but ... is not live after 30s"

Check `mount` before doing anything else. There are two very different causes.

**The mount actually worked.** FUSE-T registers the mount point lowercased, so
a mount at `~/ntfs-Elements` appears in the mount table as `~/ntfs-elements`. A
case-sensitive match misses it. This is fixed, but if you see the message,
`mount` will tell you which case you are in.

**The mount genuinely failed.** The tool will have restored the macOS read-only
mount, so the drive is back where it started and nothing is lost. Read the
ntfs-3g output above the message for the real reason.

## Two mounts on one device

`ntfsutil` warns about this explicitly:

```
! Also mounted read-only by macOS at /Volumes/Elements. Two drivers hold this
  device, so read and write through /Users/alcatraz627/ntfs-Elements only.
```

Only one of the two writes, so the filesystem is not at risk. The hazard is
reading: the macOS mount is a read-only view with its own cache, of a volume
being rewritten underneath it, so it can show stale or half-written results and
make a healthy copy look broken. Use the ntfs-3g mount point for everything.

To clean up, unmount the writable one first so its writes flush, then the
stale read-only one:

```bash
sync
sudo umount ~/ntfs-elements
diskutil umount /Volumes/Elements
```

## `sudo: a terminal is required to read the password`

Mounting a real block device needs root. This is ntfs-3g's own rule, not
something the wrapper added: `if (getuid() && ctx->blkdev)` in `src/ntfs-3g.c`.
A file-backed mount is exempt, which is why `ntfsutil selftest` needs no
password and a real drive always does.

There is no way around it from a non-interactive context. Run the command from a
real terminal.

## `ntfsutil off` unmounts the wrong thing

Fixed, but worth knowing what it was: if a run mounted the drive and then died
before recording it in `state/mounts.json`, `off` fell back to the disk
identifier, which resolved to the **macOS** mount point. It would unmount that,
report success, and leave the read-write mount live. It now asks the driver
process first.

## Unmount fails with "Resource busy"

Something has a file open under the mount point. `ntfsutil` checks with `lsof`
and tells you the count. Close it, or pass `-f`.

Note that `lsof` on a large mount can take longer than the 5s budget. A timeout
is reported as "handle status unknown", which is not the same claim as "no open
handles", and the tool says so rather than pretending the check passed.

## Sizes print as raw bytes

`numfmt` is missing. It comes from GNU coreutils and is not on stock macOS:
`brew install coreutils`. Nothing else depends on it.

## A fresh clone cannot mount anything

`vendor/` is not tracked. See [building-ntfs-3g.md](building-ntfs-3g.md).
