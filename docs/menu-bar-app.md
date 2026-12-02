# The menu bar app

This page is for anyone using NTFSUtil.app day to day.

The app lives in the menu bar. It shows each connected NTFS drive, its state,
and the actions that apply.

What it does by itself when a drive is plugged in is covered in
[Automatic mounting](automatic-mounting.md).

## Installing and removing

```bash
ntfsutil app install      # build, install to ~/Applications, start at login. No password.
ntfsutil app status       # is it running, where is it installed, does it start at login
ntfsutil app uninstall    # stop it and remove it
```

Writing also needs the root helper: `ntfsutil install-helper`, one password.
Without it the app still shows drives, but it leaves every one read-only and
says why.

## The icon

| Icon | Meaning |
|---|---|
| Drive outline, dimmed | No NTFS drive connected |
| Drive outline | A drive is connected, read-only |
| Filled drive | A drive is open for writing |
| Circling arrows | Mounting or unmounting is in progress |
| Drive with an exclamation mark | A drive needs you: a new drive, or one that cannot be written to |
| Pause sign | Automatic mounting is off |

**Hover** over the icon for a moment to see a small card with each drive's
state, without clicking.

## The panel

**Click** the icon to open the panel. It hangs just under the icon and closes
when you press Esc or click anywhere else.

- **Top row:** the overall state in one line, and the *Auto-mount* switch. With
  Auto-mount off, every drive stays read-only until you choose otherwise.
- **Setup notice:** shown when this Mac is not ready to write yet (for example,
  the helper is missing). Click it to open Setup.
- **One card per drive:** name, size and free space, its state, the reason when
  it is not writable, and the actions that apply now (mount for writing, unmount,
  eject, show in Finder, quick check). A new drive asks once: always write, or
  keep read-only.
- **Bottom row:** *Manager* opens the window. The icons on the right open the
  Activity log, Setup, and quit the app.

## The manager window

Open it from the panel. It has three tabs:

- **Drives:** every drive with all its details, every action, and its rule
  (ask, read and write, read only, ignore).
- **Activity:** every mount, unmount and refusal, newest first, with the
  reason. *Copy all* puts the whole log on the clipboard.
- **Setup:** the settings and checks below.

| Setup section | What it holds |
|---|---|
| This Mac | Whether the helper, FUSE-T and the driver's self-test are in place, with the one thing to do about each |
| Automatic mounting | The Auto-mount switch, the rule for drives never seen before, and text size |
| Known drives | Every drive seen before. Its rule can be changed while it is unplugged |

While the window is open the app shows in the Dock, in Cmd-Tab and in app
switchers such as AltTab. When you close it, the app goes back to the menu bar
only.

## Quitting

Quitting with a drive open for writing asks first: unmount and quit, quit and
leave it mounted, or cancel. While the app is not running, nothing unmounts
drives before the Mac sleeps. When macOS shuts down, restarts or logs out, the
app unmounts first without asking.

## Look and feel

The panel, the hover card and the manager window use the system's translucent
materials, so they look like other macOS menus and windows in both light and
dark mode.

The app icon is drawn in `assets/icon.svg`. To rebuild it after editing:

1. Render the SVG to a 1024 px PNG. The command is at the top of `app/make-icon.sh`
2. Run `bash app/make-icon.sh <png>`
3. Run `ntfsutil app install`
