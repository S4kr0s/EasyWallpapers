# EasyWallpapers

Live, OLED-friendly 3D Metal, image, video, shader and web wallpapers across one or more displays on macOS 15+ (Apple Silicon).

EasyWallpapers lives in the menu bar for quick switching and playback control, and opens a Studio window to browse your library, tune live scenes, align multi-monitor layouts and connect AI tools via CLI or MCP.

## Multi-monitor desktop engine

- **Span** treats two, three or more displays as one continuous canvas with a shared frame clock, supporting mixed Retina scales and physical display offsets.
- **Display alignment** starts from macOS Display Settings and lets you drag displays or fine-tune X/Y offsets in **Studio → Displays** to match real-life monitor heights and bezel gaps without affecting mouse movement.
- **Clone** repeats the same wallpaper synchronously across every display. **Per display** assigns a different wallpaper to each monitor.
- **Per-display background motion** lets you choose when each display animates:
  - **When desktop is empty** — animates only displays with no open windows.
  - **When background is visible** *(default)* — keeps animating on desktop spaces (including behind normal and Liquid Glass windows) and pauses only displays in native fullscreen.
  - **Always animate** — full motion on every display at all times.
- Target frame rates of 30, 60 or 120 fps, plus optional pause on battery and automatic pause on display sleep or screen lock.

## Built-in 3D Metal scenes and custom media

- **Deep Space Probe 16K** — OLED-friendly pitch-black 3D starfield voyage rendered natively in Metal with slow sinusoidal probe panning, forward parallax drift, subtle cosmic dust and live controls for pan speed, pan range, travel speed, star density, nebula glow, OLED black floor, brightness and color temperature.
- **OLED Void Starfield**, **Deep Cosmos Nebula** and **Dark Orbital Horizon** — additional built-in procedural Metal scenes.
- **Custom wallpapers** — drag images (including ultra-wide multi-monitor panoramas), videos (`.mp4`, `.mov`, `.m4v`), custom `.metal` shaders, standalone `.html` files or HTML5/WebGL folders with an `index.html` into the library. Imports are stored locally in `~/Library/Application Support/EasyWallpapers/`. Only import shaders and web content you trust.

## Build and install

Requires an Apple Silicon Mac running macOS 15 or later and Xcode.

```sh
./build.sh --install
```

This builds and signs `EasyWallpapers.app`, copies it to `/Applications` and launches it. Use `./build.sh` for a local bundle in `build/`, or `swift build` and `swift test` during development.

## AI Connector (CLI and MCP)

Open **Studio → AI Connector** to inspect the local Unix socket, install the `easywallpapers` CLI into `~/.local/bin`, or copy the MCP server configuration.

```sh
easywallpapers displays
easywallpapers list
easywallpapers set deep-space-probe-16k --layout span
easywallpapers motion when-visible
easywallpapers display-offset main --x 0 --y 120
easywallpapers params deep-space-probe-16k --set panSpeed=0.4 nebulaIntensity=0.3
easywallpapers export-snapshot ~/Desktop/space.png --width 3840 --height 2160
```

Run `easywallpapers mcp` to expose EasyWallpapers over standard input/output as a Model Context Protocol (MCP) server, or trigger quick actions via the URL scheme (`easywallpapers://set?...`, `easywallpapers://pause`, `easywallpapers://resume`, `easywallpapers://open`).

See the [AI Connector guide](docs/AI_CONNECTOR.md) for all commands, custom shader and HTML5/WebGL contracts, and MCP client setup.

## License

[GNU General Public License v3.0](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for bundled dependencies and [SECURITY.md](SECURITY.md) for security reporting.
