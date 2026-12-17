# Security

Only the latest release receives security fixes. Report vulnerabilities privately to the repository owner.
Use GitHub’s private vulnerability reporting if available. Avoid public issues and redact local paths from diagnostics.

EasyWallpapers renders desktop wallpapers locally using Metal, AVFoundation and WebKit. It sends no
outbound telemetry. The app’s only built-in network requests are optional Sparkle update checks in
release builds. Web content may request remote resources, so use wallpapers from trusted sources.

The optional CLI and MCP interface uses a local-only Unix domain socket. Grant access only to trusted
local clients. Review the permissions and data handling of any AI client you connect.
