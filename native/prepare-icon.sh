#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sips -z 1024 1024 ../apple-touch-icon.png --out MyAgenda/Assets.xcassets/AppIcon.appiconset/AppIcon.png
