# ADR 0011 — Startup items: turned off through launchctl, never by touching files

**Status:** Accepted

## Context
Users want to know what starts by itself and stop what they do not need. Launch agents and daemons are plists in three folders, one in home and two owned by root. Labels inside them are written by any app, and some belong to VPN, security or device management tools.

## Decision
- Osin turns an item off with `launchctl disable` and `bootout`, and on with `enable` and `bootstrap`. It never writes, moves or deletes a plist, so everything can be turned back on. Moving plists to the Trash was rejected: apps put them back, and restoring is harder.
- Agents, including those in `/Library/LaunchAgents`, are changed in the user's own login session and need no password. Daemons need an administrator: one macOS prompt per change, no helper (ADR 0006).
- A label is used only if it is made of ASCII letters, digits, `.`, `_`, `@` and `-`. Labels and paths reach AppleScript as arguments and the shell through `quoted form of`. Other items, and files Osin cannot read, are listed without a switch.
- Success is judged by what launchd reports afterwards, not by exit codes.
- Items labelled `com.apple.*` are not listed. Known makers of VPN, security and management tools get a stronger warning.
- Login Items are approximate: macOS keeps the real list where only an administrator can read it, so Osin shows helpers found inside apps and links to System Settings.

## Consequences
Turning an item off for "every user" affects only the current account. launchd remembers a setting for each label Osin changes, even after the app is gone. The list of sensitive makers is short and will miss some. An app may turn its own item back on. Items that apps register through ServiceManagement have no plist in these folders and are not listed; neither is third-party software that labels itself `com.apple.*`. The page says so.
