---
reader: someone deciding whether to run `ntfsutil install-helper`, or debugging one of its answers
---

# The root helper

`ntfsutil-root` is the one part of ntfsutil that runs as root. This page says
what installing it grants, how it protects a drive, and what each of its answers
means. Read it before running `ntfsutil install-helper`.

## What you are granting

`ntfsutil install-helper` adds one line to `/etc/sudoers.d/ntfsutil`:

```
<you> ALL=(root) NOPASSWD: /Library/PrivilegedHelperTools/ntfsutil/ntfsutil-root
```

After that, any program running as you can do three things without a password:

- mount an external NTFS volume
- unmount one
- examine one, read-only

That is the whole grant, and it is a real one.

It cannot be used to:

- touch an internal disk or another filesystem
- choose a mount point or a driver option
- run anything else

The helper takes only a disk identifier and a serial number, and works out the
rest itself.

One risk was already there and stays: an NTFS volume is read by a driver running
as root. A deliberately malformed drive is a risk whichever way you mount it.

## Why the helper trusts nothing

Root loading a file someone else can change is how a helper becomes a way to
take over the machine. So the helper:

- lives, with its own copy of the driver, in a folder owned by root;
- checks on every call that the driver, its library, FUSE-T and the folders
  holding them are owned by root and not writable by anyone else, and refuses
  to run them otherwise;
- sets its own `PATH` and uses only tools that ship with macOS;
- creates the mount folder as you, not as root, and refuses a folder that is a
  link, belongs to someone else, or already holds files.

## The rules it enforces

These are checked in the helper so that no caller, app or terminal, can skip one.

| Rule | Why |
|---|---|
| Internal disks and non-NTFS volumes are refused. | They are never the target. |
| The serial number given must match the disk. | A disk identifier is reused when drives are swapped, so a late request could otherwise hit a different drive. |
| A second driver on a device already mounted is refused. | Two drivers on one device is how corruption happens. |
| One mount or unmount at a time per drive. | Two callers checking at the same moment would both see no driver and both start one. Each takes a lock first, and the second is told the drive is busy. |
| Writing needs a receipt for the exact driver, library and FUSE-T file installed. | Changing any of them lapses the proof until `prove` passes again. |
| A hibernated volume is refused for writing. | Windows expects to resume it. Writing would lose what Windows cached. |
| A volume flagged dirty is refused for writing unless `--accept-dirty` is given. | The driver would mount it read-write regardless, so the helper has to refuse first. Accepting covers the plain flag only, and the structure check has to pass first. |
| A volume that cannot be read is refused for writing. | An unknown state is treated as an unsafe one. |
| A volume whose last write session never closed is refused for writing unless `--accept-risk` is given. | See below. |
| Nothing is ever repaired. | `ntfsfix` is run only with `-n`, which writes nothing. |

## The session record

The record is one small file per volume, in `/var/db/ntfsutil/sessions/`, named
for the volume's serial number.

1. The helper writes it before starting a read-write driver. A helper that is
   killed after that point still leaves the record behind.
2. The helper removes it after unmounting that write mount, and only when the
   device is still attached and the driver process has gone.

A record with no live driver behind it means the last session never closed.

The folder belongs to root. Nothing running as you can delete a record to get
around the refusal.

## Verbs and codes

Every verb prints one line of JSON and exits with the number in its `code` field.

| Verb | Use |
|---|---|
| `version` | Helper version, driver hash, whether the receipt is valid, FUSE-T version. |
| `facts <disk>` | Everything about one disk: serial, label, whether a driver holds it, whether a session is open. |
| `probe <disk> <serial>` | Dirty flag, the flag's own value, and hibernation. Writes nothing. |
| `mount <disk> <serial> rw\|ro [--accept-risk] [--accept-dirty] [--allow-image]` | Mount. Reports the mode it actually got. |
| `unmount <disk> <serial> [--force] [--wait <seconds>]` | Unmount and wait for the driver to exit. |
| `check <disk> <serial>` | Dirty flag and a no-write structure check, as two separate answers. |
| `prove` | The write, unmount, verify, remount cycle on a temporary image. Writes the receipt. |
| `sessions` | Write sessions that never closed. |

| Code | Meaning |
|---|---|
| 0 | Done. |
| 2 | Bad arguments, or not run as root. |
| 10 | Internal disk. |
| 11 | Not NTFS. |
| 12 | Driver missing, or not proven since it, its library or FUSE-T changed. |
| 13 | A driver already holds this device. |
| 14 | macOS would not let go of the drive. |
| 15 | Write-protected. |
| 16 | The mount failed. The message carries the driver's own words. |
| 17 | The disk is gone, or is now a different volume. |
| 18 | A file root would load can be changed by another account. |
| 19 | No usable folder to mount at. |
| 20 | Unmount refused: files are open. `holders` names them. |
| 21 | Unmounted, but the driver has not exited. Not yet safe to unplug. |
| 22 | The last write session never closed. |
| 23 | The volume could not be read. `read_error` has macOS's words, `read_why` one of `denied`, `busy`, `io`, `other`. |
| 24 | Flagged dirty. |
| 25 | Windows is hibernated on it. |
| 26 | A disk image, without the test flag. |
| 27 | A drive with the same serial number is open for writing. |
| 28 | Another mount or unmount of this drive is in progress. |
| 30 | The structure check found problems. |
| 31 | The self-test failed. The receipt is removed. |

## The macOS mount

macOS mounts an NTFS drive read-only as soon as it is plugged in. While it is
mounted, opening `/dev/diskN` fails with "Resource busy".

- The boot sector is read from `/dev/rdiskN`, which stays readable.
- `mount`, `probe` and `check` need the block device, so they unmount the macOS
  mount first. `probe`, `check` and every refused mount put it back.
- A file open on the drive stops the unmount, and the answer is 14.

## Testing it without root

The helper has a development mode for tests. Set `NTFSUTIL_DEVMODE_DIR` to a
folder and run the helper as an ordinary user. It then treats image files in that
folder as disks, and uses the driver in the repo. Root ignores the variable.

`tests/helper.sh` uses this mode to induce every code it can.

An empty file named `<disk>.attached` in the `disks` folder makes the helper use
the real disk of that name, and only if it is an attached disk image. That is how
the macOS mount is tested.

The driver opens a real disk only as root, so the end of `tests/helper.sh` runs
the installed helper on a throwaway image. It says `NOT RUN` when the installed
copy is not the one in the repo. Install, then run it again.

The ownership checks on the installed files are not covered.
