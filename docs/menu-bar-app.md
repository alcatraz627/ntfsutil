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
| Drive with an exclamation mark | A drive needs attention: it has no rule yet, cannot be written to, has stopped answering, or an eject was refused |
| Drive with a check mark | Every drive that is plugged in has been ejected and is safe to unplug |
| Pause sign | Automatic mounting is off |

**Hover** over the icon for a moment to see a small card with each drive's
state, without clicking.

## The panel

**Click** the icon to open the panel. It hangs just under the icon and closes
when you press Esc or click anywhere else.

- **Top row:** the worst thing true of any drive, in its colour, and the
  *Auto-mount* switch. With Auto-mount off, no drive is mounted for writing
  until you choose it. A drive that is already open for writing stays open.
- **Setup notice:** shown when this Mac is not ready to write yet (for example,
  the helper is missing). Click it to open Setup.
- **One card per drive:** name, size and free space, its state, the reason when
  it is not writable, and the actions that apply now. *Eject* is the one press
  for taking a drive out. *Make read-only* closes it for writing and leaves it
  plugged in. A quick check says what it found under the drive. A drive with no
  rule asks once: always write, or keep read-only. *Force unmount* appears when a
  drive has stopped answering or an unmount was refused, and asks first.
- **With no drive in:** the drives this Mac knows and what each will do on its
  next connection. Click to change the rules.
- **Bottom row:** *Manager* opens the window. The icons on the right open the
  Activity log, Settings, and quit the app.

## The manager window

Open it from the panel. It has three tabs:

- **Drives:** every drive with all its details, every action, and its rule
  (ask once, read and write, read only, ignore).
- **Activity:** every mount, unmount and refusal, newest first, with the
  reason. Show warnings, errors or one drive alone. *Copy all* copies what is
  listed, and the button on a row copies that event.
- **Setup:** whether the helper, FUSE-T and the driver's self-test are in place,
  with the one thing to do about each. *Open in Terminal* shows the setup command
  there and runs it when you press Return.

## Settings

Cmd-, or the gear in the panel or the manager window.

| Page | What it holds |
|---|---|
| Mounting | The Auto-mount switch and the rule for drives never seen before, under a picture of what a new drive will do |
| Known drives | Every drive seen before. A new rule acts now on a drive that is plugged in, and on the next connection for one that is not. Forgetting a drive asks first |
| General | Whether the app shows in the Dock and app switchers while a window is open |
| Look | Theme and text size, also in the banner, over an example of the panel |
| About | What the app costs, what changed in each version, links, where its files are, and a check for updates |

With *Show in Dock and app switcher* on, the app shows in the Dock, in Cmd-Tab
and in app switchers such as AltTab while a window is open. When you close it,
the app goes back to the menu bar only.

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
