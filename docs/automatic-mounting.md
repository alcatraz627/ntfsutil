# Automatic mounting

ntfsutil can watch for NTFS drives and mount them for writing by itself, with a
menu bar icon and a manager window showing what it is doing. This page says how
to turn that on, what it does in each situation, and what it will not do.

Everything here is optional. The commands in the README work without it.

## Turning it on

```bash
ntfsutil app install        # builds the app, installs it, starts it at login. No password.
ntfsutil install-helper     # one password, once. Lets drives mount without one afterwards.
ntfsutil doctor             # what is in place, what is not, and the fix for each
```

`install-helper` is the step that matters. A real NTFS drive can only be mounted
by root, so without the helper the app can show drives but cannot mount them. It
puts one script and a copy of the proven driver in a folder only root can change,
and adds one line to sudoers so your account can run that script, and only that
script, without a password. [The root helper](root-helper.md) says exactly what
that grants.

To remove it all: `ntfsutil uninstall-helper` and `ntfsutil app uninstall`.

## What you see

**The menu bar icon** has seven states: no drive, read-only, writable, working,
needs attention, safe to unplug, paused. Clicking it lists each NTFS drive with its state, the reason
when it is not writable, and the actions that apply.

**The manager window** has three tabs. *Drives* shows every drive with all its
actions and its rule. *Activity* is a log of every mount, unmount and refusal
with the reason. *Setup* shows whether the helper, the driver's self-test and
FUSE-T are in place, with the one thing to do about each.

[The menu bar app](menu-bar-app.md) describes every part of the icon, the
panel and the window.

## A rule for each drive

Each drive is remembered by its NTFS serial number and has one rule.

| Rule | When the drive is plugged in |
|---|---|
| Ask once | Left read-only until you choose. Your choice is remembered. This is the rule for a drive never seen before, so nothing new is written to until you say so. |
| Read and write | Mounted for writing, if every check passes. |
| Read only | Left on the macOS read-only mount. No third-party driver runs. |
| Ignore this drive | Not shown and not touched. Bring it back from Settings > Known drives. |

Switching Auto-mount off stops all automatic mounting for writing until you switch
it on. Drives already mounted are left alone, and a click still works.

## What has to be true before a drive is written to

The drive stays read-only, and the app says which of these failed and what fixes it:

- Setup is complete and the helper matches the app.
- The driver, its library and FUSE-T have passed the self-test since any of them last changed.
- The drive's last write session closed properly (see below).
- The drive is not write-protected.
- Windows is not hibernated on it. This includes Fast Startup. The fix is to boot Windows and choose Shut down.
- Windows has not flagged it as needing a check.
- The volume can be read at all.

The last four are enforced by the helper, so they apply to `ntfsutil rw` in a
terminal as well. ntfsutil never repairs a drive. A drive Windows wants to check
is checked on Windows.

## The record of an unfinished write

An NTFS volume carries no trace of having been pulled out mid-write. So before
any write mount, the helper writes a small root-owned record, and removes it only
after a clean unmount once the driver has exited. If that record is still there
with no driver running, the last session never closed: the drive was unplugged,
the power went, the Mac crashed, or the driver died.

Such a drive mounts read-only next time. The app offers a quick check and a
"Mount for writing anyway" button behind a confirmation. The quick check looks at
the volume without changing it and is not a full check. If the drive matters,
run `chkdsk` on Windows.

## Situations

| Situation | What happens |
|---|---|
| Plugged in, rule is read and write, all healthy | Mounted for writing at `~/ntfs-<label>`. |
| A drive never seen before | Read-only, and you are asked once. |
| Windows hibernated, or unreadable | Read-only, with the reason and the fix. |
| Windows asks for a check | Read-only until you decide. Mount for writing anyway is kept for that drive, and a quick check runs before every mount. |
| Last write session never closed | Read-only until you decide. |
| macOS is still using the drive (a Finder window, a preview) | Left as it was. "Mount for writing" tries again. |
| `~/ntfs-<label>` already holds files | Never mounted over. A second folder name is used and you are told. |
| Two drives | Each is handled by its own rule. |
| A drive and a sector-for-sector clone of it | Only one of the pair can be open for writing at a time. |
| Unmount or eject with files open | Refused, naming the apps holding them. Force unmount is a separate, confirmed action. |
| Eject | Unmounts, waits for the driver to finish, ejects, then says it is safe to unplug. |
| You choose Make read-only | It is closed for writing until plugged in again, even if the app restarts. |
| Pulled without ejecting | Recorded. Read-only next time until you decide. |
| The Mac sleeps | Writable drives are unmounted first and mounted again on wake. A drive with files open stays mounted, is flushed, and is flagged. |
| Shutdown, restart, logout, quit | Writable drives are unmounted first. |
| The app crashes | It is restarted, and finds existing mounts as they are. |
| Mounted or unmounted from a terminal | The app notices and shows it. It does not undo it. |
| The free space cannot be read | "Free space unavailable". The drive is called not responding only after it has been silent twice, 15 seconds in all. |
| The driver or FUSE-T is updated | Writing is off until the self-test is run again, which is one click in Setup. |

## What this does not do

- It does not repair, format, resize or relabel anything.
- It does not handle disk images, internal disks, or any format other than NTFS.
- It cannot make pulling a drive out safe. Ejecting first is still the rule. What
  it adds is that a pull is noticed and the drive is treated carefully afterwards.
- While the app is not running, nothing is unmounted before sleep.
- macOS writes small `._name` companion files beside files it creates on the
  drive. They are clutter on a Windows drive, not damage. `dot_clean` removes them.

## Checking it yourself

```bash
bash tests/cli-parity.sh     # the original commands still behave as documented
bash tests/helper.sh         # every answer the helper can give, on image files
bash tests/scenarios.sh      # whole situations: pull, power cut, sleep, crash
bash app/snapshots.sh        # a picture of every state of the menu and the window
```

None of these needs a password or a real drive. What they cannot cover is said
at the end of each one's output: the helper running as root on a real disk,
real sleep, and a real drive being pulled.
