#!/bin/bash
# Checks localized UI strings, copyright and EasyKit language in a packaged app for de and en.
set -uo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/EasyWallpapers.app}; binary="$app/Contents/MacOS/EasyWallpapers"
[[ -x "$binary" ]] || { echo "no app at $app (run ./build.sh first)"; exit 1; }
failures=0
for lang in de en; do
  out=$(perl -e 'alarm shift; exec @ARGV' 15 "$binary" --localization -AppleLanguages "($lang)" 2>&1); status=$?
  if ((status != 0)); then echo "$lang: the app exited with status $status"; failures=$((failures + 1)); continue; fi
  python3 - "$lang" "$app" "$out" <<'PY' || failures=$((failures + 1))
import json, subprocess, sys
lang, app, out = sys.argv[1:]
table = lambda n, l: json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", f"{app}/Contents/Resources/{l}.lproj/{n}.strings"]))
got = dict(line.split("\t", 1) for line in out.splitlines() if "\t" in line)
strings, english = table("Localizable", lang), table("Localizable", "en")
keys = strings.keys() & got.keys()
if not keys: sys.exit(f"{lang}: no localized UI samples")
if lang == "de" and not any(strings[k] != english[k] for k in keys): sys.exit("de: no translated UI samples")
want = {"language": lang, "easykit": lang, "copyright": table("InfoPlist", lang)["NSHumanReadableCopyright"], **{k: strings[k] for k in keys}}
bad = [f"{k}: got {got.get(k)!r}, want {v!r}" for k, v in want.items() if got.get(k) != v]
for line in bad: print(f"{lang}: {line}")
print(f"{lang}: " + ("ok" if not bad else "wrong language") + f" ({len(want)} checks)")
sys.exit(1 if bad else 0)
PY
done
exit $((failures > 0))
