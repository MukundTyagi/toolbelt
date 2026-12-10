# Script commands and script widgets

You can extend the launcher with plain scripts. A **script command** shows up in search and runs when you press ↵. A **script widget** is a card in the widget row that a script fills in.

Scripts live in `~/Library/Application Support/Toolbelt/Script Commands`, plus any folders you add in Settings → Launcher. Any language works as long as the file has a shebang line. Toolbelt reads the comment block at the top of each file to learn what the script is.

*Create Script Command* in the launcher writes a starter file for bash, Python, Node or AppleScript.

## Script commands

```bash
#!/bin/bash

# @toolbelt.title Show Hidden Files
# @toolbelt.mode compact
# @toolbelt.icon eye
# @toolbelt.packageName Finder
# @toolbelt.needsConfirmation true

defaults write com.apple.finder AppleShowAllFiles -bool true
killall Finder
echo "Hidden files are showing"
```

The keys use the same names and meanings as Raycast's script commands, and `@raycast.` works as a prefix too, so scripts written for Raycast run unchanged.

| Key | Meaning |
|---|---|
| `title` | Name shown in search. **Required.** |
| `mode` | What happens to the output: `fullOutput` (shown in a page, the default), `compact` (last line in a toast), `silent` (a toast only if the script prints something), `inline` (first line shown in the search result itself, refreshed in the background) |
| `refreshTime` | For `inline` mode: how often to re-run, such as `30s`, `5m`, `1h`, `1d`. The minimum is 10 seconds and the default is 10 minutes. |
| `icon` | An [SF Symbol](https://developer.apple.com/sf-symbols/) name, or the path of an image next to the script |
| `packageName` | A group name shown beside the title |
| `description` | A longer explanation |
| `argument1` … `argument3` | Up to three inputs, each a JSON object (below) |
| `needsConfirmation` | `true` asks before running |
| `currentDirectoryPath` | Folder to run in |
| `author` | Your name |

### Arguments

```bash
# @toolbelt.argument1 { "type": "text", "placeholder": "Search term" }
# @toolbelt.argument2 { "type": "dropdown", "placeholder": "Site", "data": [{"title": "GitHub", "value": "github"}, {"title": "Stack Overflow", "value": "so"}] }
```

Arguments arrive as `$1`, `$2`, `$3`. Each one can also set `"optional": true`, `"percentEncoded": true` (for building URLs) and `"secure": true` (the field hides what you type).

### Good to know

- The metadata must be in the first 80 lines of the file.
- Scripts run with `/opt/homebrew/bin` and `/usr/local/bin` on the `PATH`.
- A script that isn't marked executable is run through its shebang, or through bash if it has none.
- A failed run (non-zero exit) shows the last line of its error output.

## Script widgets

Add `# @toolbelt.widget true` and print **one JSON object**. Toolbelt draws it with the same templates the built-in widgets use.

```bash
#!/bin/bash

# @toolbelt.title Disk Space
# @toolbelt.widget true
# @toolbelt.icon internaldrive
# @toolbelt.refreshTime 10m

used=$(df -h / | awk 'NR==2 {print $5}' | tr -d '%')
free=$(df -h / | awk 'NR==2 {print $4}')
fraction=$(awk "BEGIN {print $used / 100}")

cat <<JSON
{"template": "stats", "stats": [
  {"label": "Used", "value": "${used}%", "fraction": ${fraction}, "color": "#0A84FF"},
  {"label": "Free", "value": "${free}"}
]}
JSON
```

Save it, run *Manage Widgets* in the launcher, and add **Disk Space** to the row.

- `refreshTime` sets how often the script runs while the launcher is open. The default is 5 minutes.
- A run is stopped after 20 seconds.
- If the script exits with an error or prints something that isn't JSON, the card says so.
- ⌘K on the card offers **Refresh** and **Edit Script**.

### Templates

**`list`**: up to 12 rows.

```json
{"template": "list", "items": [
  {"title": "Review pull request", "subtitle": "toolbelt", "accessory": "2h", "symbol": "arrow.triangle.pull", "url": "https://github.com"},
  {"title": "Write release notes", "accessory": "today"}
]}
```

Each item takes `title`, and optionally `subtitle`, `accessory` (right-aligned text), `symbol`, `color`, `url` (opened with ⌘1–9) and `"header": true` for a section heading. Add `"tiles": true` at the top level to lay the items out as tiles.

**`stats`**: up to 4 numbers, each with an optional ring.

```json
{"template": "stats", "stats": [{"label": "CPU", "value": "42%", "fraction": 0.42, "color": "#34C759"}]}
```

`fraction` is 0 to 1 and draws the ring. Leave it out for a plain number.

**`status`**: one big value with a symbol.

```json
{"template": "status", "symbol": "cloud.sun", "headline": "21°", "title": "Lisbon", "subtitle": "Clear until evening"}
```

**`chart`**: a sparkline with up to 120 points.

```json
{"template": "chart", "title": "Visitors today", "value": "1,204", "points": [3, 5, 4, 8, 13, 9, 12], "color": "#BF5AF2"}
```

**`empty`**: a quiet state for when there is nothing to show.

```json
{"template": "empty", "symbol": "checkmark.circle", "message": "All done", "hint": "Nothing to review"}
```

### Shared keys

| Key | Meaning |
|---|---|
| `open` | A URL. When set, ↵ on the card opens it; otherwise ↵ refreshes the card. |
| `color` | `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb(…)` or `hsl(…)` |
| `symbol` | An SF Symbol name |

## Safety

Scripts run as you, with your permissions, and Toolbelt does not sandbox them. Only install scripts you have read.
