# ADR 0012 — Tidy: the one thing that may move files on the Desktop

**Status:** Accepted

## Context
Downloads and the Desktop fill up with loose files. The problem is mostly clutter, not space, so moving files to the Trash (which Smart Scan already offers for old downloads) is not enough: people want them sorted. The Desktop is on the Never list, and that promise is worth keeping for everything automatic.

## Decision
- A separate type, `Tidier`, does the moving. `ProtectedPaths` and `Cleaner` are unchanged, so Smart Scan, chores, Space Lens and Clean with AI still refuse the Desktop. Chores and the AI have no way to call Tidy.
- Tidy only takes regular files lying directly in `~/Downloads` or `~/Desktop` that the user ticked and confirmed. Folders, app bundles, hidden files, links, aliases and unfinished downloads are left out.
- Files are sorted inside the same folder (`Downloads/Images`). Moving them to Documents or Pictures was rejected: it would open two more protected places and make files harder to find again.
- Each file is checked again right before it moves: same file, not edited since it was listed, no links on the way. The move uses the system's exclusive rename, which cannot overwrite; a taken name gets a number.
- Nothing is deleted. The Trash is never chosen for the user except as the suggested place for installers, which start unticked.
- Moves are logged as `move` and can be undone at once or one by one from History, only back into the folder they came from.

## Consequences
The Desktop promise now has one exception, stated in the README. Kind folders have English names in every language, so files stay findable. A file that was just put back counts as new, because its age is the later of its last change and when it was added. Once sorted, a kind folder is an ordinary folder: Smart Scan's "Old downloads" review group may list it as a whole after 30 days, unticked.
