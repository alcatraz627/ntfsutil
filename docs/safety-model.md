# The safety model

The problem this tool exists to solve is not "how do I mount NTFS read-write".
That part is a one-line `ntfs-3g` invocation. The problem is that the driver
doing the writing is a binary you compiled yourself, that Apple never reviewed,
running as root against a disk holding data you care about. Everything below is
about making that acceptable rather than making it feel acceptable.

## A warning is not a gate

The first version of this tool printed three warnings before a write mount and
then refused unless you passed `-f`. It read as cautious. It was not, for a
reason worth stating plainly:

**At the moment of use, the user has no new information.** They cannot evaluate
"this driver might corrupt your data" while standing at the prompt. So a warning
there has exactly two possible outcomes: click past it, or give up. Neither is a
safety decision. The warning only converts a risk into a keystroke.

Worse, the refusal was unconditional. One of the three warnings ("runs as root
via sudo") was true of every invocation, so a hand-typed mount was refused
*every single time*, and the only way through was `-f`, which skipped all the
checks at once. The design taught its user that the way to use the tool was to
disable its safety.

## Move the evidence earlier

The fix is to gather the evidence in advance, somewhere failure is free, and let
the moment of use be silent.

`ntfsutil selftest` builds a 64 MB NTFS image, writes 8 MB of random data
through this exact driver binary, unmounts, runs a consistency check, remounts,
and compares checksums. If the driver mangles writes, it mangles a temp file.
On a clean pass it writes a receipt to `state/driver-proof.json`.

`ntfsutil rw` reads that receipt. Proven driver, healthy disk, nothing else
wrong: it mounts without asking, because the question was already answered.
Unproven driver: it refuses, and names the one command that fixes it. There is
no flag to skip this. `-f` does not override it.

The receipt is keyed to `sha256(vendor/bin/ntfs-3g)`, so it maintains itself.
Rebuild the driver and the receipt lapses on its own. A self-test that fails
deletes any receipt from an earlier pass, so a driver that breaks later cannot
coast on old evidence.

## What each phase actually proves

| Phase | Password | Proves | Feeds the receipt |
|---|---|---|---|
| A (default) | no | this build does not corrupt what it writes | yes |
| B (`--full`) | yes | sudo, diskutil, and the state file on a real block device | no |

Phase A needs no password because ntfs-3g only demands root for a real block
device. Its check is `if (getuid() && ctx->blkdev)` in `src/ntfs-3g.c`, and a
plain file is not a block device, so the whole write-and-verify cycle runs as
you.

The split is deliberate. Silent corruption is the failure worth fearing, and
phase A is what rules it out. Phase B's failures are loud and harmless: the
mount does not happen, and you find out immediately. So cancelling the password
prompt on `--full` reports a phase B failure without withdrawing the proof phase
A earned.

**Neither phase proves anything about your particular drive.** A self-test can
show the driver is sound. It cannot know what is on your disk.

## The two tiers of refusal

**Hard refusals have no override, and `-f` does not touch them.**

- The target is an internal disk. This applies to unmount as well as mount.
- The filesystem is not NTFS.
- The driver binary is missing.
- The media is write-protected and `--rw` was asked for.
- Something already holds this device (see below).
- `--rw` on real media with no valid receipt.

**Everything else prints what it found and asks.** A warning informs your
answer rather than replacing it. If nothing was found worth weighing, there is
no question, because the command you typed was the intent. `-f` answers yes
ahead of time, and with no tty the answer is no, so scripts and agents need it.

## Ask the running process, not the bookkeeping

`state/mounts.json` records mounts this tool made. It is bookkeeping, and
bookkeeping can be wrong: a run that mounts successfully and then dies before
recording it leaves a real mount with no state entry.

That gap was not hypothetical. It let the "already mounted" refusal pass while a
live ntfs-3g was still writing to the device, which would have started a second
driver on the same disk. So every question of the form "does something already
hold this device" is answered by `pgrep` against the driver process, with the
state file only as a fallback. The process is the fact; the file is a note about
the fact.

The same reasoning governs the rollback. If a mount attempt fails after the
macOS mount was torn down, the tool restores it, so a failed attempt costs
nothing. But it checks for a live ntfs-3g first, because a mount reported failed
while actually succeeding is precisely how you would end up with two drivers on
one device, which is the thing the hard refusals exist to prevent.

## Why read-only is the default

`ntfsutil mount` without a mode gives you read-only. The write path is opt-in
because the read path cannot lose data, and most of the time reading is what you
came for. `ntfsutil rw` exists as one command for when it is not.
