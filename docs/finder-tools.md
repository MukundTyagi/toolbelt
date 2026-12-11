# Finder Tools

Finder Tools adds a **Toolbelt** submenu to Finder's right-click menu and a **Toolbelt** button you can put in Finder's toolbar.

| Item | What it does |
|---|---|
| Copy To… / Move To… | Asks for a folder, then copies or moves the selection there. Name clashes get Finder's choices: Keep Both, Replace (the old item goes to the Trash), Skip or Stop. |
| Copy Path | Puts the full path of each selected item on the clipboard, one per line. |
| Compress | Makes the same zip as Finder's Compress: `Name.zip` for one item, `Archive.zip` for several. |
| New File / New Folder | Makes `untitled.txt` (the name is set in Settings) or `untitled folder` and selects it so you can type a name. |
| Open in Terminal / Open Terminal Here | Opens the folder in your terminal app: Terminal, iTerm, Ghostty, Warp, kitty, Alacritty or WezTerm. |
| Show Transfers | Opens the Transfers window (toolbar button only). |

The same actions are on the File Wheel: on the top ring for folders and other files, and under More for images, PDFs, video and audio.

## Turning it on

macOS keeps Finder extensions off until you allow them. Open **Settings → Finder Tools → Turn On…** and switch on Toolbelt under Finder extensions. To add the toolbar button, right-click Finder's toolbar, choose **Customize Toolbar…** and drag Toolbelt in.

macOS doesn't show extension menus in hidden system folders such as `/private`.

## Transfers

Copies, moves and zips run in the background and show in the Transfers window once they take more than a moment. Each row shows how much is done, the speed and the time left, with Pause and Stop buttons.

- **Same drive:** copies are APFS clones and moves are renames, so they finish at once.
- **Different drives:** files are copied in 8 MB chunks and flushed to the drive every 64 MB. Jobs on different drives run side by side; jobs on the same drive wait their turn.
- **Checking copies** (on by default): every copied file is read back from the destination, bypassing the cache, and its SHA-256 is compared with the original's. A mismatch copies that file again once; a second mismatch stops the transfer, because the drive or cable is likely at fault. The bar shows copied in blue and checked in green.
- **Unplugged drives:** if a drive goes away mid-copy, the transfer says it's waiting for it. Plug it back in and it carries on from the last flush, even if macOS mounts it under a new name (the volume is matched by UUID).
- **Moves between drives** copy (and check) everything first, then delete the originals.
- **Stopping** keeps the items already finished and deletes the half-copied file. Half-copied files are hidden (`.toolbelt-partial-…`) and cleaned up the next time Toolbelt starts if it quit mid-copy.
- File dates (including creation date), permissions, tags and extended attributes are copied, as Finder does.

## How it's built

The extension (`Extensions/FinderSync`) is sandboxed and does no file work: each menu item opens `toolbelt://finder?action=…&path=…&dir=…`, and the app does the rest. Copy Path is the exception, since it only needs the clipboard. In the Mac App Store build, the app asks for folder access the first time it works in a folder (Settings → Permissions → Files). The folder you pick in Copy To… or Move To… is allowed for that transfer automatically.

The engine is `CopyOperation` (copy and move), `CompressOperation` (ditto) and `TransferQueue`. `FinderToolsTests` covers clones, cross-drive copies on a disk image, checksums, name clashes, pause and stop, and ejecting the disk image mid-copy.
