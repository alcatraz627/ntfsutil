# Changelog

Newest first. Versions match `VERSION` and the GitHub release tags.

## 1.8.2 (2026-12-26)

Run `ntfsutil install-helper` once after updating. The part that runs as root changed.

### Fixed
- "Mount for writing anyway" works on a drive that also carries Windows' ordinary notes, such as "a routine scan is due". It was refused however often it was pressed, with the same words as before.
- A drive on which Windows only wrote down a setting, as it does on most drives of the last ten years, is no longer said to need a check.

### Changed
- A drive with work Windows began and did not finish says so, and what to do. It no longer offers a button that cannot work.

## 1.8.1 (2026-12-26)

### Fixed
- A large drive is mounted for writing as it is plugged in. NTFSUtil looked while macOS was still mounting it, and said "The drive could not be read". It now waits for macOS to finish.

## 1.8.0 (2026-12-26)

Run `ntfsutil install-helper` once after updating. The part that runs as root changed.

### Fixed
- A drive that macOS has mounted can be read and mounted for writing. macOS mounts every NTFS drive as it is plugged in, and that kept NTFSUtil out, so no plugged-in drive ever worked. It said the drive could not be examined and blamed the cable.
- Quick check works on a drive macOS has mounted.
- A refused mount gives the drive back to macOS.
- A drive that could not be read says what macOS answered, in Activity.

### Added
- A drive Windows marked for a check can be mounted for writing anyway, after a question. The choice is kept for that drive. A quick check runs before every such mount, and damage is still refused.

## 1.7.1 (2026-12-25)

### Changed
- The desktop widget says whose it is: the app's icon in its top right corner, the app's colour behind it, and its name in the last line.
- A long drive name on the widget takes two lines before it is cut.

## 1.7.0 (2026-12-24)

### Fixed
- The line at the top says the worst thing true of any drive, in its colour, and names the drive. A drive that has stopped answering, or an eject that was refused, no longer sits under a green "writable". The icon, the lights and the widget follow it.
- An ejected drive counts as safe to unplug, not as read-only.
- A drive whose free space cannot be read says so. It is called not responding only after two silences in a row.
- A drive mounted read-only from a terminal is no longer blamed on Windows.
- A drive that cannot be read is no longer asked a question whose answer could not be kept. It has Try again and Eject.
- A rule chosen in Settings acts at once on a drive that is plugged in, as it does in Drives.
- The button in a question asked from the panel works. The click used to close the panel first.
- A quick check that fails keeps its reason in Activity.
- Failing to go back to read-only is reported.
- An unknown flag, and `--help`, print the flags and no longer start the app.

### Changed
- "Unmount" is now "Make read-only", which is what it does. Eject takes a drive out.
- "Ask each time" is now "Ask once", which is what it did.
- The result of a quick check, and Force unmount, are in the panel too.
- A drive with no rule yet can be ejected without choosing one.
- Forgetting a drive asks first and says which rule it gets next.
- Auto-mount off says how many drives are still open for writing.
- Activity shows warnings, errors or one drive alone, and copies a single event.
- Setup opens its command in Terminal, ready for Return, and looks again when you come back.
- With no drive in, the panel lists the drives this Mac knows and what each will do.
- The example in Settings > Look is the panel itself.

## 1.6.1 (2026-12-23)

### Fixed
- The widget says "Safe to unplug" for 20 seconds and then "Ejected", with the time. The old word could stay after the drive came back.
- Pausing, or a new reason under the same word, redraws the widget. A small volume shows its free space in MB.
- A new default rule reaches connected and known drives at once.
- The picture in Settings promises writing only when setup is done.
- An ignored drive is not named when no drive is connected.
- Pointing at the space blocks of a drive that reports no size no longer ends the app.
- A copy from before 1.6 counts as running, so two cannot mount the same drive.

## 1.6.0 (2026-12-23)

### Added
- Search in Settings: ⌘F, then the arrows or Return. The setting found is lit.
- Five text sizes in place of three, also with ⌘+, ⌘− and ⌘0.

### Changed
- The app is signed with a certificate, so its permissions stay after an update.
- With Reduce Motion on in macOS, nothing in the app slides or fades.

## 1.5.1 (2026-12-23)

### Fixed
- A click in the app's own window closes the panel too. Before, only a click in another app did.
- The panel opens with no ring round its first button.

## 1.5.0 (2026-12-23)

### Added
- A desktop widget: every NTFS drive that is plugged in, whether it can be written to,
  how full it is, and whether it is safe to unplug.
- A drive's space is a row of blocks. Point at it to see what is used and what is free.
- With no drive connected, the window shows the drives this Mac knows and the rule each
  one gets when it comes back.
- What the app costs the Mac, in the banner and on About, when sys-monitor is there to measure it.

### Changed
- One window. Settings and About are tabs of it, next to Drives, Activity and Setup, and
  the second window is gone. Cmd-, opens Settings on the page that was open last.
- The banner with the block map, the theme and the text size is at the top of every tab.

## 1.4.0 (2026-12-22)

### Added
- A Settings window (Cmd-, or the gear in the panel and the manager window) with
  pages for mounting, known drives, general, look and about. The Mounting page
  shows what a new drive will do with the settings as they are.
- Theme (System, Light, Dark), beside the text size at the foot of the sidebar.
- The header in Settings is a live block map: as many blocks are lit as the fullest
  drive is full, a read head passes over them, and the pointer lights those it crosses.
- An About page: what the app costs, what changed in each version, links, where
  its files are, and a check for updates that runs only when pressed.

### Changed
- The mounting switches, the rules for known drives, the text size and the Dock
  switch moved from the manager's Setup tab to Settings. Setup keeps whether this
  Mac is ready to write.

### Fixed
- The hover card on the menu bar icon opens. It never had, in any version.
- Clicking the icon while the panel is open closes it, and no longer opens it again at once.

## 1.3.0 (2026-12-03)

### Added
- A standard menu bar while the manager window is open: Cmd-Q quits, Cmd-W
  closes the window, Cmd-H hides, Cmd-, opens Setup, and copy and paste work in
  text fields.
- Clicking the Dock icon with the window closed opens it again.
- `AGENTS.md`, the setup guide for working on the repo.
- Setup > "Show in Dock and app switcher", which takes effect at once.

### Fixed
- Setup's switches and the text size picker now carry their names for
  VoiceOver.

## 1.2.0 (2026-12-03)

### Added
- The menu bar app: an icon with the drives' state, a hover card, a panel of
  everyday actions, and a manager window with Drives, Activity and Setup.
- Automatic mounting with a rule per drive: ask, read and write, read only, or
  ignore.
- The root helper (`ntfsutil install-helper`): one password at setup, none after.
- A record of unfinished writes, so a drive pulled out mid-write stays read-only
  until you decide.
- App icon, animated README banner, and docs for the app and the helper.

### Fixed
- The self-test failed every time it ran as root. It looked for its mount under
  `/var`, which the mount table lists as `/private/var`.

## Earlier

The command line tool: `ntfsutil rw`, `ro`, `off`, `selftest`, and the receipt
that lets a proven driver mount without a warning.
