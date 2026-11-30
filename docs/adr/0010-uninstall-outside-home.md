# ADR 0010 — Uninstalling apps: the one thing moved from outside home

**Status:** Accepted

## Context
Rules only reach the home folder (ADR 0004, 0006). Uninstalling an app means moving its bundle out of `/Applications`, and users expect its leftovers to go with it.

## Decision
- Only an app the user picks on the Apps page can leave an app folder: an `.app` directly in `/Applications` or `~/Applications` (or one folder down), reached without links, not Apple's (`com.apple.*`) and not Osin. At the moment of moving, Osin checks again that it is the same bundle (bundle ID and file identity) and that it is not running.
- It goes to the Trash and is logged under `apps.uninstall`; restoring from History may only write back into an app folder.
- Leftovers are matched by exact bundle ID (or exact app name, unticked) in `~/Library`, never fuzzily. Containers are read only with Full Disk Access or when the user asks. `/Library` items are listed, not removed.
- When macOS refuses (App Management, root-owned apps), Osin explains and can ask Finder to move the app, which handles the password itself.
- Smart Scan's "Leftovers of removed apps" group is a Review group, matched by bundle ID against installed apps and Launch Services, untouched for 30 days.

## Consequences
Osin needs App Management permission to move most apps; with ad-hoc signing macOS may ask again after updates, which a Developer ID would fix. Finder moves are not in Osin's History; the leftovers that Osin moves are.
