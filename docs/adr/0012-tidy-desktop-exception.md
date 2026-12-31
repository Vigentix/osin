# ADR 0012 — Tidy: the one thing that may move files on the Desktop

**Status:** Accepted

## Context
Downloads and the Desktop fill up with loose files. The problem is mostly clutter, not space, so moving files to the Trash (which Smart Scan already offers for old downloads) is not enough: people want them sorted. The Desktop is on the Never list, and that promise is worth keeping for everything automatic.

## Decision
- A separate type, `Tidier`, does the moving. `ProtectedPaths` and `Cleaner` are unchanged, so Smart Scan, chores, Space Lens and Clean with AI still refuse the Desktop. Chores and the AI have no way to call Tidy.
- Tidy only takes regular files lying directly in `~/Downloads` or `~/Desktop` that the user ticked and confirmed. Folders, app bundles, hidden files, links, aliases and unfinished downloads are left out.
- Files are sorted inside the same folder (`Downloads/Images`). Moving them to Documents or Pictures was rejected: it would open two more protected places and make files harder to find again.
- Each file is checked again right before it moves: same file, not edited since it was listed, no links on the way. The move uses the system's exclusive rename, which cannot overwrite; a taken name gets a number.
- Nothing is deleted. The Trash is never chosen for the user except as the suggested place for installers, which start unticked. Choosing the Trash for a kind unticks it, files that show up later are never ticked for the Trash, and switching folder starts from the defaults.
- Moves are logged as `move` with the run they belong to. A run can be undone from the page or later from History, whole or file by file, only back into the folder it came from, for as long as the log keeps it. Folders the run made go away again once empty.
- History counts Tidy's entries apart, so sorting many files does not push other cleanups off the list.

## Consequences
The Desktop promise now has one exception, stated in the README. Kind folders have English names in every language, so files stay findable. A sorted file that was edited by an app that saves by replacing the file is left where it is, with the reason. A file that was just put back counts as new, because its age is the later of its last change and when it was added. Once sorted, a kind folder is an ordinary folder: Smart Scan's "Old downloads" review group may list it as a whole after 30 days, unticked.
