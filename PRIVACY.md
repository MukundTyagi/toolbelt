# Privacy Policy

The current, complete policy is at **https://toolbelt.pulse-grid.app/privacy**. This file is a short summary.

_Last updated: 11 December 2026_

Toolbelt is a Mac utility. It has no account, no analytics, no ads and no
tracking, and its developer collects no data about you or how you use it.

## What stays on your Mac

Everything Toolbelt keeps is stored on your Mac, in Toolbelt's own folder:
clipboard history, snippets, quicklinks, notes, AI chats, calculator history,
launcher settings and the text it reads from your screenshots (with Apple's
Vision framework, on your Mac). Files you change with the File Wheel are edited
on your Mac; Toolbelt keeps a private backup for a day so you can undo.

You can clear clipboard history and other items from Toolbelt's Settings. To
remove everything, quit Toolbelt and delete it together with its data folder
(`~/Library/Containers/com.mukund.toolbelt` for the Mac App Store version,
`~/Library/Application Support/Toolbelt` for the GitHub version).

## What leaves your Mac, and only when you use it

- **AI features.** When you ask the AI something, your question, and any text,
  files or screenshot you attach, go straight from your Mac to the provider you
  chose: Anthropic (with your own API key) or an Ollama server you run. Their
  privacy policies apply. Toolbelt's developer never sees it.
- **Weather widget.** Your approximate location, or the city you typed, is sent
  to Open-Meteo to get the forecast.
- **Currency conversion.** The calculator fetches exchange rates from the
  Frankfurter API. Nothing about you is sent.
- **Quicklinks.** To show a quicklink's icon, Toolbelt downloads it from that
  website.
- **iCloud sync (optional).** If you turn it on, snippets, quicklinks, notes,
  AI commands and launcher settings are stored in your iCloud account so your
  other Macs can use them. Apple's iCloud terms apply.

## Permissions

macOS asks before Toolbelt can use Accessibility, Input Monitoring, your
calendars, your location, the microphone (dictation), or folders you choose.
Each is used only for the feature that asks for it, and you can turn any of
them off in System Settings → Privacy & Security.

## Contact

Questions: email mukund@pulse-grid.app or open an issue at https://github.com/MukundTyagi/toolbelt/issues.
