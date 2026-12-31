#!/bin/bash
# Build the native macOS Origami reference capture CLI from a pinned Origami
# source tree into an existing ORIGAMI_OUT dependency/DerivedData tree.
#
#   scripts/parity/build-origami.sh <full-pinned-origami-source-root>
#
# ORIGAMI_OUT must be set (or passed as the second argument). It is the output
# directory of the upstream build (containing .deps, .tools, Generated and
# build/DerivedData). This script does not fetch anything and does not modify
# the existing generated project at ORIGAMI_OUT. Keep a separate project at
# a stable path so Xcode can reuse header maps and incremental builds.
set -euo pipefail

SRC_ROOT="${1:-${ORIGAMI_SRC_ROOT:-}}"
OUT="${2:-${ORIGAMI_OUT:-}}"

if [ -z "$SRC_ROOT" ] || [ -z "$OUT" ]; then
  echo "usage: $0 <origami-source-root> [ORIGAMI_OUT]" >&2
  echo "  or set ORIGAMI_OUT in the environment" >&2
  exit 2
fi

if [ ! -d "$SRC_ROOT" ]; then
  echo "error: source root does not exist: $SRC_ROOT" >&2
  exit 1
fi
SRC_ROOT="$(cd "$SRC_ROOT" && pwd)"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

for required in \
  "$SRC_ROOT/scripts/gen_project.py" \
  "$SRC_ROOT/scripts/codegen.py" \
  "$SRC_ROOT/scripts/targets.json" \
  "$SRC_ROOT/Apps/Diamond/Renderer/Renderer/ViewBased/DRViewRenderer.mm" \
  "$SRC_ROOT/Apps/Diamond/EngineBridge/EngineBridge/DEEngineBridge.mm"
do
  if [ ! -f "$required" ]; then
    echo "error: not an Origami source root (missing $required)" >&2
    exit 1
  fi
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CAPTURE_SRC="$SCRIPT_DIR/OrigamiCapture.mm"
if [ ! -f "$CAPTURE_SRC" ]; then
  echo "error: missing $CAPTURE_SRC" >&2
  exit 1
fi

PY=/usr/bin/python3
CONFIG="${ORIGAMI_CONFIG:-Debug}"
JOBS="${JOBS:-8}"

# Absolute dependency/tool trees from the upstream build. No fetching here.
ORIGAMI_DEPS_DIR="${ORIGAMI_DEPS_DIR:-$OUT/.deps}"
ORIGAMI_TOOLS_DIR="${ORIGAMI_TOOLS_DIR:-$OUT/.tools}"
if [ ! -d "$ORIGAMI_DEPS_DIR" ]; then
  echo "error: dependencies directory not found: $ORIGAMI_DEPS_DIR" >&2
  exit 1
fi
ORIGAMI_DEPS_DIR="$(cd "$ORIGAMI_DEPS_DIR" && pwd)"
if [ ! -f "$ORIGAMI_DEPS_DIR/install/deps.json" ]; then
  echo "error: missing $ORIGAMI_DEPS_DIR/install/deps.json (run the upstream dependency build first)" >&2
  exit 1
fi
if [ -d "$ORIGAMI_TOOLS_DIR" ]; then
  ORIGAMI_TOOLS_DIR="$(cd "$ORIGAMI_TOOLS_DIR" && pwd)"
fi
export ORIGAMI_DEPS_DIR ORIGAMI_TOOLS_DIR

export PATH="$ORIGAMI_TOOLS_DIR/bin:$PATH"
if ! command -v xcodegen >/dev/null; then
  echo "error: xcodegen not found in $ORIGAMI_TOOLS_DIR/bin or PATH" >&2
  exit 1
fi

DERIVED_DATA="${ORIGAMI_DERIVED_DATA:-$OUT/build/DerivedData}"
BUILD_DIR="$OUT/parity-capture"
mkdir -p "$BUILD_DIR"

echo "==> Generating codegen inputs in $BUILD_DIR/Generated" >&2
"$PY" "$SRC_ROOT/scripts/codegen.py" --root "$SRC_ROOT" --gen "$BUILD_DIR/Generated" >&2

echo "==> Writing parity RandomPatch source in $BUILD_DIR/Generated/Parity" >&2
PARITY_RANDOM_SRC="$BUILD_DIR/Generated/Parity/RandomPatch.cpp"
"$PY" - "$SRC_ROOT/xplat/diamond/Engine/Engine/builtins/RandomPatch.cpp" "$PARITY_RANDOM_SRC" <<'PY' >&2
import os
import sys

src, dst = sys.argv[1:3]
with open(src, encoding="utf-8") as f:
    text = f.read()

includes_old = "#include <random>\n"
includes_new = (
    "#include <random>\n"
    "\n"
    "#include <cstdint>\n"
    "#include <cstdio>\n"
    "#include <cstdlib>\n"
    "#include <charconv>\n"
    "#include <cstring>\n"
)
if text.count(includes_old) != 1:
    raise SystemExit("error: unexpected includes in pinned RandomPatch.cpp")
text = text.replace(includes_old, includes_new, 1)

ctor_old = """RandomPatch::RandomPatch(void) {
  std::random_device rd;
  generator_ = std::mt19937(rd());
}
"""
ctor_new = r"""RandomPatch::RandomPatch(void) {
  const char *paritySeed = std::getenv("TANGO_PARITY_SEED");
  if (paritySeed != nullptr) {
    std::uint32_t seed = 0;
    const char *end = paritySeed + std::strlen(paritySeed);
    auto result = std::from_chars(paritySeed, end, seed);
    if (result.ec != std::errc{} || result.ptr != end) {
      std::fprintf(
          stderr,
          "TANGO_PARITY_SEED must be an unsigned decimal 0..4294967295\n");
      std::abort();
    }
    generator_ = std::mt19937(seed);
  } else {
    std::random_device rd;
    generator_ = std::mt19937(rd());
  }
}
"""
if text.count(ctor_old) != 1:
    raise SystemExit("error: unexpected RandomPatch constructor in pinned source")
text = text.replace(ctor_old, ctor_new, 1)

if os.path.exists(dst):
    with open(dst, encoding="utf-8") as f:
        if f.read() == text:
            sys.exit(0)
os.makedirs(os.path.dirname(dst), exist_ok=True)
with open(dst, "w", encoding="utf-8") as f:
    f.write(text)
PY

echo "==> Writing custom target spec" >&2
SPEC="$BUILD_DIR/targets.capture.json"
"$PY" - "$SRC_ROOT/scripts/targets.json" "$SPEC" "$CAPTURE_SRC" "$SRC_ROOT" <<'PY' >&2
import json
import os
import sys

src_spec, dst_spec, capture_src, src_root = sys.argv[1:5]
with open(src_spec) as f:
    spec = json.load(f)

engine = spec["targets"]["xplat_Engine"]
upstream_random = "xplat/diamond/Engine/Engine/builtins/RandomPatch.cpp"
replacement_random = "$(GEN)/Parity/RandomPatch.cpp"
if engine["srcs"].count(upstream_random) != 1:
    raise SystemExit("error: expected one RandomPatch.cpp in xplat_Engine")
engine["srcs"] = [
    replacement_random if source == upstream_random else source
    for source in engine["srcs"]
]
header_dir = os.path.join(src_root, "xplat/diamond/Engine/Engine/builtins")
if " " in header_dir:
    include_flag = '-I"%s"' % header_dir
else:
    include_flag = "-I%s" % header_dir
engine.setdefault("file_flags", {})[replacement_random] = include_flag

spec["targets"]["OrigamiCapture"] = {
    "type": "tool",
    "cflags": [
        "-Wno-global-constructors",
        "-Wno-nullable-to-nonnull-conversion",
    ],
    "deps": [
        "Common",
        "DEDevice",
        "Log",
        "Model",
        "Renderer",
        "RendererBase",
        "EngineBridge",
        "EngineTypeAdapter",
        "Utils",
        "DiamondPreferences",
        "xplat_Engine",
        "xplat_EngineAPI",
        "xplat_foundation",
        "xplat_DeviceClient",
        "xplat_dispatch",
        "xplat_analytics",
    ],
    "frameworks": [
        "AVFoundation",
        "Cocoa",
        "CoreGraphics",
        "CoreMedia",
        "CoreText",
        "Foundation",
        "ImageIO",
        "QuartzCore",
    ],
    "srcs": [capture_src],
}

with open(dst_spec, "w") as f:
    json.dump(spec, f)
PY

echo "==> Generating fresh Xcode project in $BUILD_DIR" >&2
# --no-adopt keeps the pinned RandomPatch.cpp from being adopted back into
# xplat_Engine now that the generated parity TU replaces it.
"$PY" "$SRC_ROOT/scripts/gen_project.py" \
  --root "$SRC_ROOT" \
  --out "$BUILD_DIR" \
  --spec "$SPEC" \
  --targets OrigamiCapture \
  --no-adopt >&2

echo "==> Building OrigamiCapture ($CONFIG)" >&2
mkdir -p "$DERIVED_DATA"
xcodebuild \
  -project "$BUILD_DIR/Origami.xcodeproj" \
  -target OrigamiCapture \
  -configuration "$CONFIG" \
  -quiet \
  SYMROOT="$DERIVED_DATA/Build/Products" \
  OBJROOT="$DERIVED_DATA/Build/Intermediates.noindex" \
  SHARED_PRECOMPS_DIR="$DERIVED_DATA/Build/Intermediates.noindex/PrecompiledHeaders" \
  CLANG_MODULE_CACHE_PATH="$DERIVED_DATA/ModuleCache.noindex" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
  -jobs "$JOBS" \
  build >&2

BIN="$DERIVED_DATA/Build/Products/$CONFIG/OrigamiCapture"
if [ ! -x "$BIN" ]; then
  echo "error: build finished but $BIN is missing" >&2
  exit 1
fi
echo "$BIN"
