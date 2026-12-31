#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

swift build -j 4 --product papertool

bridge_src="scripts/parity/TangoParityRandom.cpp"
bridge_header="scripts/parity/TangoParityRandom.h"
bridge_obj=".build/parity/TangoParityRandom.o"
mkdir -p "$(dirname "$bridge_obj")"
if [ ! -f "$bridge_obj" ] || [ "$bridge_src" -nt "$bridge_obj" ] || [ "$bridge_header" -nt "$bridge_obj" ]; then
  xcrun clang++ -std=c++20 -O0 -ffp-contract=off \
    -target arm64-apple-macosx27.0 \
    -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
    -c "$bridge_src" -o "$bridge_obj"
fi

swiftc -parse-as-library -package-name tango -target arm64-apple-macosx27.0 \
  -I .build/debug -F .build/debug -framework Lottie \
  -import-bridging-header "$bridge_header" \
  -Xlinker -rpath -Xlinker @executable_path \
  scripts/parity/TangoCapture.swift scripts/parity/TangoCompositor.swift \
  "$bridge_obj" \
  .build/debug/{PaperModel,PaperEngine,PaperLink,PaperGallery,PaperRender,PaperHost,PaperEditor}.o \
  -lc++ \
  -o .build/debug/tango-capture
