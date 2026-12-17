# EasyWallpapers

SwiftPM menu bar app for Apple Silicon and macOS 15+. Metal, AVFoundation and WebKit render wallpapers.
EasyKit supplies shared UI and Sparkle updates.

## Build and test

- `./build.sh` builds and signs `build/EasyWallpapers.app`. `./build.sh --install` installs and launches it.
- `swift test` runs unit tests. Run `scripts/check-strings.sh` after UI changes and
  `scripts/check-localization.sh` after packaging to check English and German.
- `scripts/check-bundle-version.sh build/EasyWallpapers.app "$(git rev-list --count HEAD)"` checks
  the marketing version from `VERSION` and the build number from full Git history.
- `./build.sh --release` signs, notarizes and generates the Sparkle feed. See build.sh for credentials.
  Add `--no-notarize` for signing verification only.

## Runtime

- Run `build/EasyWallpapers.app/Contents/MacOS/EasyWallpapers --diagnose` for display diagnostics.
- Keep state in `~/Library/Application Support/EasyWallpapers/`.
- The `easywallpapers` CLI and MCP connector use a local Unix socket. SwiftPM builds
  `EasyWallpapersCLI` and packaging installs it at `Contents/Helpers/easywallpapers` to avoid case collisions.
