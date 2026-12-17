# Contributing

Thanks for helping. Bug reports, monitor compatibility notes and pull requests are welcome.

## Reporting a bug

Open an issue. Include your macOS version, the app version (Settings → About), your
Mac model, the monitor model and how it is connected (USB-C, HDMI, a dock or adapter). For display problems, run

```sh
/Applications/EasyWallpapers.app/Contents/MacOS/EasyWallpapers --diagnose
```

and review the output for private file paths before sharing it. Include the wallpaper type and display layout.

## Building

You need an Apple Silicon Mac with macOS 15 or later and Xcode 16 or later.

```sh
./build.sh            # builds build/EasyWallpapers.app
swift test            # unit tests
scripts/check-strings.sh   # every visible string has an English and a German entry
```

## Pull requests

- Keep each pull request to one change, and describe how you tested it (which monitors and connections).
- Every new user-visible string goes through `String(localized:)` or a SwiftUI string literal, with a German entry
  in `Resources/de.lproj/Localizable.strings`.
- By contributing you agree that your contribution is licensed under the GPL-3.0, like the rest of the project.
