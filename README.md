# PowerToys Grab & Move + FancyZones patch

Unofficial patched build of `PowerToys.GrabAndMove.exe`, tracking
[microsoft/PowerToys#47268](https://github.com/microsoft/PowerToys/issues/47268).

## What it does

- Grab & Move emits the same move/size events as a normal title bar drag, so
  FancyZones shows its zones and snaps the window on release.
- The drag keeps going after you release the modifier key.
- The Grab & Move overlay and yellow border are removed.

Only `src/modules/GrabAndMove/GrabAndMove/main.cpp` is changed (`patches/gm-fancyzones.patch`).

## Install (Windows)

```powershell
irm https://raw.githubusercontent.com/bilalazeem1047/powertoys-grab-and-move-fancyzones-integration/main/scripts/update-gm.ps1 -OutFile update-gm.ps1; .\update-gm.ps1; .\update-gm.ps1 -Install
```

The first command swaps in the patched exe for your installed PowerToys version
and restarts PowerToys. `-Install` adds a scheduled task
("PowerToys GM Patch") that re-checks at logon and daily. If PowerShell blocks
the script, run it with `powershell -ExecutionPolicy Bypass -File .\update-gm.ps1`.

If PowerToys runs as administrator ("Always run as administrator" in its
settings), run these commands from an elevated PowerShell, otherwise the exe
cannot be replaced (the script stops with a message and changes nothing).
`-Install` always needs an elevated PowerShell: the scheduled task is
registered with highest privileges so it can restart PowerToys elevated.

## Restore the original

```powershell
.\update-gm.ps1 -Restore      # put the original exe back
.\update-gm.ps1 -Uninstall    # remove the scheduled task
```

The original is saved next to the exe as `PowerToys.GrabAndMove.exe.orig`.

## How updates work

GitHub Actions runs daily, finds the newest PowerToys release (previews
included), applies the patch to that tag, builds the exe on a Windows runner and
publishes it as a release here named after the PowerToys tag. A PowerToys update
overwrites the patched exe; the scheduled task then downloads the build that
matches your new version, verifies its SHA256, refreshes the backup and swaps it
in. If no build exists yet, the official exe is left alone. If the patch stops
applying to a new release, the workflow fails and no build is published until
the patch is updated.

Logs: `%LOCALAPPDATA%\PowerToys-gm-patch\update.log`. Use at your own risk.
