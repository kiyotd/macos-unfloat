# Unfloat

A small macOS menu bar app that releases windows stuck in front of everything else.

## The problem

When an app is set to **Options > Assign To > All Desktops** in the Dock, its windows can get stuck in front. You click another window or switch to another app, the menu bar changes, but the window you picked stays behind the stuck one.

This has been reported since macOS Sonoma ([1](https://discussions.apple.com/thread/255238280), [2](https://forums.macrumors.com/threads/app-windows-stay-on-top-randomly.2407390/)). Unfloat works around it. It does not fix the cause, which is not known.

## What it does

Unfloat handles two forms of the problem, both observed on macOS 27.2.1.

| What is stuck | How Unfloat releases it | Automatic |
| --- | --- | --- |
| Some windows of an All Desktops app | Hides the app and shows it again | Yes |
| Every window on one particular Space. All Desktops windows belong to every Space, so they are stuck on all desktops | Switches to that Space and back, which takes about 1 second | No, use the menu |

The second form is never released automatically, because switching Spaces while you type would send your text to the wrong window. The menu bar icon changes to a warning triangle instead. Choose **Release Stuck Windows** when you are ready.

Automatic release runs only when you click a window or switch apps and the window you picked stays behind an All Desktops window. You can turn it off in the menu.

The menu is available in English and Japanese.

## Requirements

- macOS 14 or later. Tested only on macOS 27.2.1 (Apple silicon, two displays)
- Accessibility permission, used to find an app's main window and its sheets, raise it, notice Cmd-Tab, and press Mission Control thumbnails

Unfloat makes no network connections.

## Build

There are no prebuilt downloads yet. You need Xcode.

```sh
git clone https://github.com/kiyotd/macos-unfloat.git
cd macos-unfloat
./build-app.sh
cp -R build/Unfloat.app /Applications/
open /Applications/Unfloat.app
```

Then allow Unfloat in **System Settings > Privacy & Security > Accessibility**.

If you have no code signing identity, the script signs the app ad hoc, and macOS asks for the permission again after every rebuild.

Run the tests with `swift test`.

## How a bad Space is found

No API is known to report the bad state, so Unfloat tests for it with its own invisible windows. For each Space it creates a probe window that belongs to both the current Space and the tested one, plus a base window that belongs only to the current Space. It then brings the base window to the front. If the probe is still above it, the tested Space is bad.

## Limitations

- Unfloat uses private CoreGraphics calls (`CGSCopyManagedDisplaySpaces`, `CGSCopySpacesForWindows`, `CGSAddWindowsToSpaces`) and the accessibility tree of Mission Control. A macOS update can break it.
- The bad Space state can't be produced on demand. Going to the Space and back cleared it when done by hand. Unfloat's own trip has only been tested on healthy Spaces so far.
- The Space you are on can't be tested. If it was found bad earlier, the warning triangle stays until Unfloat tests it again from another Space. **Release Stuck Windows** does that.
- If a release does not work, automatic release pauses for 10 minutes. Turning it off and on again in the menu ends the pause.

## Troubleshooting

Unfloat logs what it finds:

```sh
/usr/bin/log show --last 10m --info --predicate 'subsystem == "com.torigoedesign.unfloat"'
```

## License

[MIT](LICENSE)
