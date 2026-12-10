# Third-party notices

Toolbelt is released under the [MIT license](LICENSE). It includes or depends on the work below.

## Code adapted into this repository

### FinderHover

`Sources/Modules/FileWheel/Hit/FinderHitTester.swift` adapts the approach used by [FinderHover](https://github.com/KoukeNeko/FinderHover) to find the Finder item under the pointer through the Accessibility API.

```
MIT License

Copyright (c) 2025 koukeneko

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Swift packages fetched at build time

These are not stored in this repository. Swift Package Manager downloads them when you build, and each carries its own license file.

| Package | Used for | License |
|---|---|---|
| [SDWebImageWebPCoder](https://github.com/SDWebImage/SDWebImageWebPCoder) | WebP encoding | [MIT](https://github.com/SDWebImage/SDWebImageWebPCoder/blob/master/LICENSE) |
| [SDWebImage](https://github.com/SDWebImage/SDWebImage) | Image coder plumbing (dependency of the above) | [MIT](https://github.com/SDWebImage/SDWebImage/blob/master/LICENSE) |
| [libwebp-Xcode](https://github.com/SDWebImage/libwebp-Xcode) (Google's libwebp) | WebP codec | [BSD 3-Clause](https://github.com/webmproject/libwebp/blob/main/COPYING) |

## Services

- Weather data by [Open-Meteo](https://open-meteo.com) (CC BY 4.0).
- Exchange rates published by the European Central Bank, served by [Frankfurter](https://frankfurter.dev).

## Optional tools

`ffmpeg` is never bundled. If you install it yourself (for example with Homebrew), Toolbelt runs it as a separate program for a few extra formats.
