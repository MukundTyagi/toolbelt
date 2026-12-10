# Contributing to Toolbelt

Thanks for taking the time. Bug reports, ideas and pull requests are all welcome.

## Reporting a bug or asking for a feature

Open an [issue](https://github.com/MukundTyagi/toolbelt/issues/new/choose) and pick a template. For bugs, the most useful details are your macOS version, the exact steps, and what you expected to happen.

Security problems are different: please report them privately. See [SECURITY.md](SECURITY.md).

## Building

You need macOS 14 or later, Xcode 26 and XcodeGen.

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
Scripts/install.sh
```

[docs/development.md](docs/development.md) has the details: code signing (so macOS keeps your permission grants between builds), the code layout, and the `toolbelt://` debug URLs that make the app scriptable.

## Sending a change

1. For anything larger than a small fix, open an issue first so we can agree on the approach before you write it.
2. Fork the repository and make a branch from `main`.
3. Keep the change focused: one fix or feature per pull request.
4. Add or update tests where the code is testable (calculator, parsers, layout rules, stores).
5. Run the tests:

   ```bash
   xcodebuild test -scheme Toolbelt -derivedDataPath .build ENABLE_DEBUG_DYLIB=NO
   ```

6. Open the pull request and fill in the template. Screenshots help a lot for anything visual.

## Conventions

- **Swift 5 language mode**, SwiftUI for views, AppKit where SwiftUI can't do the job (panels, event taps, text views).
- **No new dependencies** unless there is no reasonable way to do it with Apple's frameworks. Say why in the pull request.
- **Nothing leaves the Mac by default.** A feature that talks to the network needs to be optional, and the README's privacy table needs a new row.
- **Words in the interface** are plain and in sentence case. A button says what it does ("Copy Answer", not "OK").
- **Test data** goes in under a name starting with "Toolbelt Test" and is deleted when the test ends. The launcher tests use the real database.
- **Entitlements and Info.plist keys** are set in `project.yml`, because XcodeGen regenerates those files.
- Run `xcodegen generate` after adding, moving or deleting files. `Toolbelt.xcodeproj` is not checked in.

## Good first contributions

- A new [script widget](docs/scripts.md#script-widgets) example for the docs.
- More cities in the time-zone table (`Sources/Modules/Launcher/Calculator/TimeZones.swift`).
- Units or functions the calculator doesn't know yet, with tests.
- A new file type or action for the File Wheel.

## Code of conduct

This project follows a [code of conduct](CODE_OF_CONDUCT.md). By taking part, you agree to keep to it.

## License

By contributing, you agree that your work is released under the project's [MIT license](LICENSE).
