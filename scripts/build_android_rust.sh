#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
target=aarch64-linux-android
missing=0
require() {
  printf 'Boxime: %s\n' "$1" >&2
  missing=1
}

command -v cargo >/dev/null || require 'Install Cargo with the Rust toolchain.'
if command -v rustup >/dev/null; then
  if ! rustup target list --installed | grep -Fxq "$target"; then
    require "Run rustup target add $target"
  fi
else
  require "Install rustup and run rustup target add $target"
fi
command -v cargo-ndk >/dev/null || require 'Run cargo install cargo-ndk'
if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" ]]; then
  require 'Set ANDROID_NDK_HOME to your Android SDK ndk/<version> directory.'
fi
if ((missing)); then exit 1; fi

cd "$root/rust"
export CARGO_NDK_PLATFORM=26
cargo ndk -t arm64-v8a -o "$root/app/android/app/src/main/jniLibs" build --release -p boxime-ffi
