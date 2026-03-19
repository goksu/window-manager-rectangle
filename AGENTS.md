# AGENTS

This file describes how future coding agents should approach this fork.

## Purpose

- This is a personal fork of Rectangle.
- Prioritize practical local behavior over upstream parity.
- Keep changes small, explicit, and easy to maintain across future macOS devices.

## Fork Invariants (Do Not Regress)

- App identity:
  - App name: `WMR`
  - Main bundle id: `com.knollsoft.WMR`
  - Launcher bundle id: `com.knollsoft.WMRLauncher`
- Signing behavior for local builds:
  - Keep stable designated requirement by identifier for local debug builds.
  - This avoids re-triggering Accessibility permission on every rebuild.
- Menu UX:
  - Quick menu should only expose the half actions:
    - Left Half, Right Half, Center Half, Top Half, Bottom Half
  - Keep `Check for Updates` removed from the quick menu.
- Layout memory:
  - Remember window layouts per display setup is part of this fork.
  - Keep toggle/reset support available from the menu.

## Build, Run, Install

Use these commands from repo root:

```bash
xcodebuild -project "Rectangle.xcodeproj" -scheme "Rectangle" -configuration Debug -derivedDataPath "./build" CODE_SIGN_IDENTITY="-" build
ditto "./build/Build/Products/Debug/WMR.app" "/Applications/WMR.app"
open "/Applications/WMR.app"
```

## Update Existing Install

After rebuilding, refresh the installed app with:

```bash
osascript -e 'tell application "WMR" to quit'
ditto "./build/Build/Products/Debug/WMR.app" "/Applications/WMR.app"
open "/Applications/WMR.app"
```

## Build Transfer DMG (No Xcode on Target Mac)

Build and package a DMG from this machine:

```bash
xcodebuild -project "Rectangle.xcodeproj" -scheme "Rectangle" -configuration Debug -derivedDataPath "./build" CODE_SIGN_IDENTITY="-" build
rm -rf "./build/dmg-staging" "./build/WMR.dmg"
mkdir -p "./build/dmg-staging"
ditto "./build/Build/Products/Debug/WMR.app" "./build/dmg-staging/WMR.app"
ln -s "/Applications" "./build/dmg-staging/Applications"
hdiutil create -volname "WMR" -srcfolder "./build/dmg-staging" -ov -format UDZO "./build/WMR.dmg"
```

Then copy `./build/WMR.dmg` to the other Mac and drag `WMR.app` to
`/Applications`.

## Accessibility / TCC Notes

- WMR needs Accessibility permission to move/resize windows.
- On a new install or if permissions look stale:

```bash
tccutil reset Accessibility com.knollsoft.WMR
```

- Then re-enable `/Applications/WMR.app` in System Settings -> Privacy & Security -> Accessibility.

## New Device Setup (Future Machines)

1. Clone this fork.
2. Build with the command above.
3. Copy `WMR.app` to `/Applications`.
4. Launch `WMR.app`.
5. Grant Accessibility permission.
6. If stock Rectangle is installed, quit/disable it to avoid overlap.
7. Validate:
   - Half-action quick menu is visible and minimal.
   - Window layout memory restores on monitor plug/unplug.
   - No repeating authorization loop.

## Agent Working Style

- Default to minimal, focused diffs.
- Do not rename bundle ids/app name unless explicitly requested.
- Do not re-expand README into upstream docs.
- Update this file when fork behavior changes materially.

## Commit Message Conventions

- Prefix commit titles with `WMR:`.
- Keep the title short and descriptive.
- In the body, prefer individual bullet list items for distinct changes.
- Keep body lines within normal git commit message width (about 72 chars).
- For agent-authored commits, include this trailer line:
  `Co-authored-by: {agent}`
