# File Wheel

Hover a file in Finder or on the Desktop and **hold fn**. A radial menu opens around the pointer; point at a slice and let go to run it.

![The File Wheel open on an image, with Convert fanned out](images/file-wheel.png)

## Actions by file type

| File | Slices |
|---|---|
| Image | Convert ▸ (PNG, JPEG, HEIC, WebP, AVIF, TIFF, PDF, Icon) · Shrink ▸ (200 KB … 25%) · Resize ▸ · Strip Metadata · Edit Metadata… · Remove BG · Copy Text (OCR) · More ▸ (rotate, Base64, Copy To…, Move To…, Copy Path, Compress, AirDrop, SHA-256) |
| PDF | Convert ▸ (PNG/JPEG pages, text) · Shrink ▸ · Strip Metadata · Edit Metadata… · Split / Merge · Copy Text · More |
| Video | Convert ▸ (MP4, HEVC, MOV, GIF, WebM*) · Shrink ▸ (1080p/720p/540p, 10/25/100 MB*, 50%*) · Strip Metadata · Edit Metadata… · Extract Audio · Grab Frame · More |
| Audio | Convert ▸ (M4A, WAV, AIFF, FLAC, MP3*) · Shrink ▸ (AAC 192/128/64k) · Strip Metadata · Edit Metadata… · More |
| Document (md, txt, rtf, docx, html…) | To PDF · Copy Text · Copy To… · Move To… · Copy Path · Compress · AirDrop · SHA-256 |
| Folder | Copy To… · Move To… · Copy Path · Compress · Terminal · New ▸ (File, Folder) · AirDrop · SHA-256 |
| Anything else | Copy To… · Move To… · Copy Path · Compress · AirDrop · SHA-256 |
| Archive (zip, tar.gz, 7z, rar, xz, gz…) | Unzip · Unzip & Trash · Unzip To… · Copy File List · More. Password-protected zips ask for the password. |

\* needs `ffmpeg` (Homebrew). Everything else uses Apple frameworks only (ImageIO, PDFKit, AVFoundation, Vision).

- Selecting several files in Finder and holding fn over one of them acts on the whole selection, e.g. combining images into one PDF or merging PDFs.
- **Edits happen in place** (on by default): Strip, Shrink, Resize, Rotate and Edit Metadata change the file itself. If a shrink has to switch format (PNG → JPEG) the result takes the original's name with the new extension. Turn "Edit files in place" off to get copies like `photo (small).jpg` instead.
- **Conversions** always make a new file beside the original; "Remove the original after converting" puts the original aside.
- Every in-place change has an **Undo** button in the toast. Backups sit in `~/Library/Caches/Toolbelt/Undo` and are deleted after a day.
- Unzipping works like Archive Utility: one top-level item lands as-is, several go in a folder named after the archive, nothing is overwritten.
- Copy To… and Move To… use [Finder Tools](finder-tools.md)' Transfers window (pause, checked copies, unplugged drives), and Compress makes the same zip as Finder's.
- **Not over a file?** Holding fn anywhere else (an empty part of a Finder window, the desktop, any app) right-clicks at the pointer, so you get that spot's context menu. Turn it off in Settings → File Wheel → "Right-click when not over a file".
- Other triggers: tap fn, hold right ⌥, or ⌃⌥W (change it in Settings → Shortcuts, where you can also give "File Wheel for Finder Selection" and "Undo Last File Change" their own shortcuts). In the wheel, Esc cancels, 1–8 picks a slice, and Return runs the highlighted one.
- Needs **Accessibility** (to find the file under the pointer) and **Input Monitoring** (to see the fn key). The Settings → Permissions pane checks both.

## How it stays reliable

- **Key tap** runs on its own thread, so a busy main thread can't get it disabled. If macOS disables it anyway it is re-enabled at once, and the fn state is re-read from the system. A watchdog also catches any release that was missed. The tap is rebuilt after sleep/wake.
- **fn chords are left alone**: fn+arrow, fn+Delete or fn+F-keys cancel the gesture, even after the wheel opened. In hold mode the wheel never takes the keyboard, so the key still reaches the app in front.
- **Hit testing** starts the moment fn goes down, off the main thread, so the wheel opens as soon as the hold delay ends. Files are identified by the URL Finder attaches to each item, which works in list view (any column, expanded folders), icon view and column view. Names are never guessed in other folders. Every AX call times out after 0.25 s.
- **Letting go on a group** (Convert, Shrink…) keeps the wheel open with its options fanned out for a click; letting go in the centre cancels.
- **Batches** keep going past a bad file and report "2 of 3 done", and a running job can be cancelled from the toast.
- **Jobs on the same file queue up**, so two quick edits never overwrite each other.
- **Undo backups** are stored on the same disk as the file (instant clones) and cleared after a day.
