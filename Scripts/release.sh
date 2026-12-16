#!/bin/bash
# Keep development, notarization and publishing separate. No arguments makes a local preview.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 Scripts/release.py "${@}"
