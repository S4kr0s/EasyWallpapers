# Changelog

## 0.2.0

- **Lower GPU, CPU & memory footprint**: Replaced `MTKView` with direct double-buffered `CAMetalLayer` rendering (`-33.5%` IOSurface / `-74 MB` active footprint), batched a single `MTLCommandBuffer` per frame tick, merged 8-layer instanced star draws (`1,080 -> 240` draw calls/sec), precomputed `BuiltinFrame` constants on CPU, and achieved `0.0%` paused CPU.
- **Event-driven & minimal disk I/O**: Switched battery monitoring to `IOPSNotificationCreateRunLoopSource`, deferred Sparkle and `SMAppService` startup, debounced slider/offset saves (`-99.8%` disk writes), and added an in-memory Studio thumbnail `NSCache`.
- **Hardened & leaner**: Eliminated all runtime traps/force-unwraps, added `NaN`/`Inf` & `Int32` clamps and an 8 MiB CLI stdin cap, streamlined non-test code by ~41%, and updated `EasyKit` to 1.0.1.

## 0.1.0

- Native macOS desktop wallpaper engine for Apple Silicon (macOS 15+) supporting Metal 3D scenes, static images, looping videos, custom `.metal` shaders and local HTML5/WebGL scenes.
- Built-in **Deep Space Probe 16K** OLED Metal 3D scene plus **OLED Void Starfield**, **Deep Cosmos Nebula** and **Dark Orbital Horizon** with live parameter tuning.
- Multi-monitor **Span**, **Clone** and **Per display** layouts with interactive drag-and-drop display position and bezel-gap offsets starting from macOS Display Settings.
- Per-display background motion policies (**When desktop is empty**, **When background is visible**, **Always animate**) with App Nap prevention and smooth multi-refresh frame pacing.
- Local Unix-socket IPC, `easywallpapers` CLI, built-in stdio MCP server and `easywallpapers://` URL scheme for AI clients and automation.
- English and German localization.
