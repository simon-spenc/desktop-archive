# Desktop Archive

A small macOS menu bar app that keeps your Desktop clear. Once a day it moves loose files off the Desktop into:

```
~/Documents/Desktop Archive/<YYYY-MM>/<Category>/
```

`YYYY-MM` is the month the file was created. The categories are Screenshots, Images, Video, Audio, Documents, Installers & Archives, and Other.

- Folders on the Desktop are left alone, and so are files that are still downloading.
- Nothing is ever overwritten: if two files have the same name, the second one gets ` (2)`, ` (3)` and so on.
- Every move is logged to `archive.log` in the archive folder.

## Install

You need macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/simon-spenc/desktop-archive.git
cd desktop-archive
./install.sh
```

The app is built from source on your machine, so Gatekeeper won't flag a downloaded binary. A tray icon appears in the menu bar. The default sweep time is 4:00 PM daily.

To upgrade, `git pull && ./install.sh`. Your settings are kept.

## Menu bar and Settings

The menu bar menu shows the next and last sweep, and has **Run Now**, **Pause / Resume Schedule**, **Open Archive Folder** and **Settings…**.

**Settings…** has three sections:

- **Schedule**: turn automatic sweeps on or off, and pick the daily time.
- **Archive**: change the archive location (you can also move the existing archive there), and turn the "Moved N files" notification on or off.
- **Activity**: the last sweep and how many files it moved, with **Open Archive**, **Show Log** and **Run Now**.

## How scheduling works

launchd runs `DesktopArchive --tick` every 5 minutes. Each tick checks whether the chosen time has passed since the last scheduled sweep, using the Mac's *current* time zone. This means:

- The sweep stays at your chosen local time when you travel. launchd's own calendar schedule doesn't adjust when the time zone changes.
- If the Mac was asleep or off at the sweep time, the sweep runs shortly after it wakes.

## Uninstall

```sh
./uninstall.sh                    # removes the app and launch agents; archived files stay
./uninstall.sh --forget-settings  # also clears the saved time and location
```

## Files

| File | What it is |
|---|---|
| `main.swift` | The menu bar app, plus the `--tick` and `--sweep` modes |
| `desktop-archive.sh` | The sweep itself, bundled into the app |
| `install.sh` / `uninstall.sh` | Build and install, or remove, for the current user |

To test the sweep without touching your real Desktop:

```sh
DESKTOP_ARCHIVE_SRC=/tmp/fake-desktop DESKTOP_ARCHIVE_DEST=/tmp/fake-archive ./desktop-archive.sh
```

To check the Settings layout without the menu bar, run `"/Applications/Desktop Archive.app/Contents/MacOS/DesktopArchive" --snapshot-settings /tmp/settings.png [--dark]`.

Logs are written to `~/Library/Logs/desktop-archive.log` and `~/Library/Logs/desktop-archive-menu.log`.
