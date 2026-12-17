# EasyWallpapers CLI and AI connector

## Install and check the connection

With EasyWallpapers in Applications, run these commands in Terminal.

```sh
/Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers install-cli
export PATH="$HOME/.local/bin:$PATH"
easywallpapers --version
easywallpapers --help
easywallpapers --json status
```

Add the export line to `~/.zshrc` to keep it across sessions. Use
`install-cli --dir "$HOME/bin"` to choose another directory. The command replaces
an existing symlink and leaves regular files alone. It prefers the installed app
helper, otherwise it links the current executable. From a checkout, use
`swift run EasyWallpapersCLI --help` or `swift run EasyWallpapersCLI install-cli`.

Commands print formatted JSON by default. `--json` produces one compact line.
Failures exit nonzero and write to stderr. `-h` also prints help.

The helper connects to `~/Library/Application Support/EasyWallpapers/control.sock`.
If the socket is missing or refuses connections, the helper reads or writes
the local library and configuration. Launch the app to render those changes.
Timeouts, permission errors and rejected requests are reported directly.
An offline pause command can return the following result.

```json
{"ok":true,"running":false}
```

To test safely, isolate both the files and socket using a short directory path.
`--socket PATH` alone changes only the connection address and leaves the default
offline files in use.

```sh
sandbox=$(mktemp -d /tmp/ew.XXXXXX)
easywallpapers --support-dir "$sandbox" --socket "$sandbox/control.sock" status
```

## Inspect and select wallpapers

```sh
easywallpapers status
easywallpapers --json displays
easywallpapers --json list
easywallpapers set deep-space-probe-16k --display all --layout span
easywallpapers set void-starfield-oled --display main --layout per-display
easywallpapers set orbital-aurora-dark --display all --layout clone
```

Read `status.activeWallpaperID`, `status.perDisplayWallpaperIDs` and
`status.pauseReason` to diagnose playback. The top-level `running` flag indicates
whether the app replied. Offline status reports "app not running".

Each display includes an ID, name, pixel dimensions, backing scale, refresh rate
and frame. `canvas` and frames use `[[x,y],[width,height]]` in AppKit points,
origin at bottom left. Each slice gives a normalized top-left rectangle and
unified pixel dimensions. Use a display's literal ID in place of `main` to
target it. `per-display` and `perDisplay` are equivalent on the CLI.
The catalog includes scene parameters, tags and pixel dimensions when available.

### Span a panorama across three monitors

Arrange all three screens in macOS Displays settings. Check the canvas first.
Three side-by-side 3840 × 2160 screens at equal scale suit an 11520 × 2160 image.
Span uses every connected screen, including gaps in the arrangement.

```sh
easywallpapers displays
easywallpapers add-image "$HOME/Pictures/ridge.png" --name "Alpine ridge" \
  --id ridge --tags mountains,dawn --author "Studio" --fit fill --apply --span
easywallpapers set ridge --display all --layout span --fit fit
```

`fill` crops to cover, `fit` preserves the full image, `stretch` changes the
aspect ratio and `center` centers the original. Clone repeats the scene.
All four imports require `--name` and accept `--id`, `--author`, comma-separated
`--tags` and `--apply`. Omit the ID to generate one. Applying is a separate
selection after import. For images and videos, `--span` implies `--apply`.

```sh
easywallpapers add-video "$HOME/Movies/waves.mov" --name Waves --id waves --span
easywallpapers remove waves
```

Removal deletes an imported library copy. Built-ins are protected.

### Tune Deep Space Probe 16K

```sh
easywallpapers set deep-space-probe-16k --layout span --display all
easywallpapers params deep-space-probe-16k --set panSpeed=0.16 panAmplitude=0.35 \
  --set driftSpeed=0.12 starDensity=1.2 nebulaIntensity=0.4 oledBlackFloor=0.9 \
  brightness=0.85 colorTemperature=-0.1
easywallpapers params deep-space-probe-16k
easywallpapers params deep-space-probe-16k --reset
```

The core clamps panSpeed and driftSpeed to 0–2, panAmplitude, nebulaIntensity
and oledBlackFloor to 0–1, starDensity to 0.1–2, brightness to 0.2–2 and
colorTemperature to −1–1. Other numeric keys become case-sensitive custom
uniforms. Reset restores the scene's original controls before any new edits.

### Playback and snapshots

```sh
easywallpapers pause
easywallpapers resume
easywallpapers motion when-visible    # when-empty | when-visible | always
easywallpapers display-offset main --x 0 --y 120
easywallpapers display-offset all --reset
easywallpapers disable
easywallpapers enable
easywallpapers export-snapshot "$HOME/Desktop/probe.png" \
  --wallpaper deep-space-probe-16k --width 3840 --height 2160 --time 0
```

Pause and enable are independent settings. Export needs a running app.
Omitting the optional flags uses the active wallpaper at 3840 × 2160 and
time zero. For standalone rendering, use the app executable's
`--render-snapshot` mode.

## Write a Metal scene

Pass a UTF-8 Metal file or read from stdin with `-`. This example uses the
first custom uniform to animate a gradient across display boundaries.

```sh
easywallpapers add-shader - --name "Blue tide" --id blue-tide --params speed=0.4 --apply <<'METAL'
fragment float4 wallpaperFragment(WallpaperUniforms u [[buffer(0)]], float2 uv [[stage_in]]) {
    float2 p = wallpaperGlobalUV(u, uv);
    float wave = 0.5 + 0.5 * sin(p.x * 8.0 + u.time * u.custom0.x);
    return float4(float3(0.02, 0.06 + 0.2 * wave, 0.4 * p.y) * u.brightness, 1.0);
}
METAL
easywallpapers params blue-tide --set speed=0.2
```

The renderer supplies the vertex stage, Metal standard library, uniforms and
UV helper for this shorthand. Local UV runs from the top left to the bottom
right. Global UV equals `u.sliceRect.xy + uv * u.sliceRect.zw`. Use
`u.unifiedResolution` for canvas aspect correction and `u.resolution` for the
local drawable. The first 16 custom names in lexicographic order occupy
`custom0.x` through `custom3.w`. Adding a name can shift other slots.

A complete Metal source with its own vertex stage must define
`wallpaperVertex` and `wallpaperFragment` and supply its own declarations.
Buffer 0 has the following layout with standard Metal alignment and 144-byte stride.

```metal
struct WallpaperUniforms {
    float time;
    float2 resolution;
    float4 sliceRect;
    float2 unifiedResolution;
    uint sceneIndex;
    float panSpeed, panAmplitude, driftSpeed, starDensity;
    float nebulaIntensity, oledBlackFloor, brightness, colorTemperature;
    float4 custom0, custom1, custom2, custom3;
};
```

Offline imports require a Metal device and compile before installation.

## Write an HTML5 or WebGL scene

Import a self-contained HTML file or a directory with `index.html` at its root.
Use the directory form for local scripts, textures and other relative assets.
Only import trusted code. Save this example as `Tide/index.html`.

```html
<!doctype html>
<style>body { margin: 0; background: #001 } canvas { display: block }</style>
<canvas></canvas>
<script>
const canvas = document.querySelector("canvas");
const gl = canvas.getContext("webgl2");
const scene = window.easyWallpapers;
let brightness = scene.parameters.brightness;
window.onEasyWallpapersUpdate = p => { brightness = p.brightness; };
function draw(ms) {
  if (canvas.width !== innerWidth || canvas.height !== innerHeight) {
    canvas.width = innerWidth;
    canvas.height = innerHeight;
    gl.viewport(0, 0, canvas.width, canvas.height);
  }
  const blue = (0.18 + 0.08 * Math.sin(ms / 2000)) * brightness;
  gl.clearColor(0.01, 0.04, blue, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  requestAnimationFrame(draw);
}
requestAnimationFrame(draw);
</script>
```

```sh
easywallpapers add-web ./Tide --name "Tidal light" --id tidal-light --apply
easywallpapers params tidal-light --set brightness=0.7
```

At document start, `window.easyWallpapers` exposes `displayId`, `layoutMode`,
`unifiedWidth` and `unifiedHeight` in points, `sliceRect` with normalized
`x, y, width, height` and `parameters` including `customUniforms`.
For a spanning scene, map local top-left coordinates with
`x + localX * width` and `y + localY * height`. Flip WebGL's bottom-up Y first.
The renderer updates the object before calling `window.onEasyWallpapersUpdate(parameters)`.
It suspends animation frames and active document animations on pause.
Use `window.onEasyWallpapersPause = paused => { ... }` to suspend other work.

## Connect an MCP client

Run `easywallpapers mcp` as a local stdio process. Use the absolute helper path
so GUI clients do not depend on your shell PATH. Grant access only to clients
you trust with local files, scene imports, selection and deletion.

**Claude Desktop and Cursor** can use this entry in their MCP JSON configuration.
Merge the server entry with existing entries.

```json
{
  "mcpServers": {
    "easywallpapers": {
      "command": "/Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers",
      "args": ["mcp"]
    }
  }
}
```

**Codex** can use this entry in `~/.codex/config.toml`.

```toml
[mcp_servers.easywallpapers]
command = "/Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers"
args = ["mcp"]
```

**T3 Code** users can ask their agent to register this stdio MCP server
with the intended provider using the following settings.

```text
Name     easywallpapers
Command  /Applications/EasyWallpapers.app/Contents/Helpers/easywallpapers
Args     ["mcp"]
```

Reconnect the client and ask it to call `get_status`, then `list_displays`
and `list_wallpapers`. Use `tools/list` for the exact input schemas.
The other tools are `set_wallpaper`, `add_image_wallpaper`,
`add_video_wallpaper`, `add_shader_wallpaper`, `add_web_wallpaper`,
`update_scene_parameters`, `remove_wallpaper`, `set_playback` and `export_snapshot`.
Use `perDisplay` for the MCP layout. Supply tags as arrays and parameters as
numeric objects. For shader or web scenes choose exactly one of `path` and
the corresponding inline field (`metal_source` or `html_source`).

### Test the protocol

Send one JSON-RPC 2.0 message per line. This sequence changes playback settings.

```jsonl
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"example","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"set_playback","arguments":{"enabled":true,"is_paused":false,"target_fps":60,"pause_on_fullscreen":true,"pause_on_battery":true,"video_muted":true,"video_volume":0}}}
{"jsonrpc":"2.0","id":4,"method":"resources/read","params":{"uri":"easywallpapers://displays"}}
```

Playback accepts 30, 60 or 120 FPS and volume from 0 to 1. Omitted settings
remain unchanged. Check `result.isError` and parse `result.content[0].text`
as JSON. Protocol errors use the JSON-RPC `error` object. Notifications are silent.

### URL scheme and MCP resources

The app registers the `easywallpapers://` scheme with macOS. Inside MCP, use
`resources/list` and `resources/read` with these exact read-only URIs.

| URI | Content |
| --- | --- |
| `easywallpapers://status` | Connection, selection and playback JSON |
| `easywallpapers://displays` | Display and canvas JSON |
| `easywallpapers://wallpapers` | Library catalog JSON |
| `easywallpapers://shader-guide` | Plain-text Metal and HTML reference |

These resource reads go through the stdio server. Use CLI commands or MCP tools
for changes and for operations that need a machine-readable response.
