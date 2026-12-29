#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="${TMPDIR:-/tmp}/joycon-protocol-check"

swiftc \
  "$ROOT/JoyConColorStudio/Domain/RGBColor.swift" \
  "$ROOT/JoyConColorStudio/Domain/ControllerInfo.swift" \
  "$ROOT/JoyConColorStudio/Protocol/JoyCon2Protocol.swift" \
  "$ROOT/Scripts/protocol-self-check.swift" \
  -o "$OUTPUT"

"$OUTPUT"
