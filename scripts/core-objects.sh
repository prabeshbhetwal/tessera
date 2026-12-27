#!/usr/bin/env bash
# Sourced by the native verifiers. build_core <scratch> [swift build options] builds TesseraCore once and sets:
#   MODULES       directory to pass to swiftc -I
#   PRODUCTS      SwiftPM's product directory
#   CORE_OBJECTS  the object files of TesseraIPC and TesseraCore to link
# The verifiers share one scratch directory by default, so running them all compiles the core once.
CORE_SCRATCH="$HOME/Library/Caches/tessera-build/core-verify"

build_core() {
  local scratch="$1" package=Packages/TesseraCore module anchor directory source name
  shift
  mkdir -p "$scratch"
  scratch="$(cd "$scratch" && pwd -P)"
  xcrun swift build --target TesseraCore --package-path "$package" --scratch-path "$scratch" "$@"
  PRODUCTS="$(xcrun swift build --show-bin-path --package-path "$package" --scratch-path "$scratch")"
  MODULES="$PRODUCTS"
  if [[ -d "$PRODUCTS/Modules" ]]; then MODULES="$PRODUCTS/Modules"; fi
  CORE_OBJECTS=()
  for module in TesseraIPC:SocketLine TesseraCore:RingFeedback; do
    anchor="${module#*:}" module="${module%:*}"
    directory="$(find "$scratch" -type f \( -name "$anchor.swift.o" -o -name "$anchor.o" \) -print -quit)"
    [[ -n "$directory" ]] || { echo "$module objects not found under $scratch; did the build succeed?" >&2; return 1; }
    directory="$(dirname "$directory")"
    # Take one object per current source: a reused scratch directory can still hold objects of moved or deleted files.
    while IFS= read -r source; do
      name="$(basename "$source" .swift)"
      if [[ -f "$directory/$name.swift.o" ]]; then CORE_OBJECTS+=("$directory/$name.swift.o")
      elif [[ -f "$directory/$name.o" ]]; then CORE_OBJECTS+=("$directory/$name.o")
      else echo "No object for $source in $directory" >&2; return 1; fi
    done < <(find "$package/Sources/$module" -name '*.swift')
  done
}
