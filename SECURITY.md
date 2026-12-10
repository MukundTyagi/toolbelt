# Security policy

## Why this matters here

Toolbelt holds sensitive permissions (Accessibility, Input Monitoring) and stores clipboard history, notes and an API key on your Mac. Problems in those areas are taken seriously.

## Supported versions

Only the latest release and the `main` branch receive fixes.

## Reporting a vulnerability

Please **do not open a public issue**. Use GitHub's private reporting instead:

1. Go to the repository's **Security** tab.
2. Choose **Report a vulnerability**.
3. Describe the problem, the steps to reproduce it, and the macOS and Toolbelt versions.

Only the maintainer can read the report. You can expect a first reply within a week. Once a fix is released you will be credited in the changelog, unless you prefer not to be.

## In scope

- Anything that lets another app or a web page read Toolbelt's data (clipboard history, notes, chats, the API key).
- Anything that makes Toolbelt run a command or script the user did not ask for.
- The `toolbelt://` URL scheme doing something destructive without confirmation.
- Sync writing or reading outside its iCloud Drive folder.

## Out of scope

- Attacks that need an attacker who already has your user account or physical access to your unlocked Mac.
- Script commands and script widgets you installed yourself. They run with your permissions, by design.
