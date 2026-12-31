# Startup page (v0.8): design

**Status:** Approved 2026-12-31

## Intent
Show what starts by itself on this Mac and which app it belongs to, and let the user turn items off and back on safely.

## Goals
- List third-party launchd items from `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, with state: running, waiting, off.
- Turn an item off or on with a switch, after a confirmation when turning off.
- List helpers found inside installed apps as approximate Login Items, with a link to System Settings.
- Mark items whose program no longer exists.

## Non-goals
- Deleting or editing plists, managing Apple's items, reading the Background Task Management database, a privileged helper (ADR 0006).

## Anti-goals
- Cutting someone off from a work network or security tool without a clear warning.
- Showing a state that Osin did not verify, or presenting Login Items as a complete list.

## Constraints
- Logic and tests in `OsinCore`, UI in the app (ADR 0007). English and Vietnamese strings. No new network calls.
- Admin rights are requested per action through the macOS prompt.
- Labels come from files anyone may write: validate them strictly before they reach a command, above all the admin one.

## Approaches
1. **`launchctl disable` / `enable` (chosen).** Persistent, reversible, leaves files alone.
2. Move the plist to the Trash. Apps recreate it, and restoring is harder.
3. Privileged helper daemon. No repeated prompts, but contradicts ADR 0006.

## Behaviour
- **Place:** a sidebar section after Apps (⌘4). Activity becomes ⌘5, System ⌘6.
- **Off:** disable, then stop the running job now. It stays off at the next login.
- **On:** enable, then load it again.
- **Domains:** agents use the user's login domain and should need no password, even those in `/Library/LaunchAgents` (to verify during the build). Daemons use the system domain and the admin prompt.
- **After every change** the state is read again; a failed or cancelled change is reported and the switch shows the real state.
- **Warnings:** VPN, security and device-management items get a stronger confirmation.
- **Unreadable plists** are listed by file name, without a switch.

## Left to the builder
Names, row layout within the existing design components, how owners are resolved, the list of sensitive vendors.
