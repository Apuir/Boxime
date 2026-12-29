#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
target=aarch64-linux-android
out_dir="$root/app/android/app/src/main/jniLibs/arm64-v8a"
assets_dir="$root/app/android/app/src/main/assets"

# Resolve Android NDK automatically if ANDROID_NDK_HOME is unset.
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  for candidate in \
    "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk/28.2.13676358" \
    "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk/"*; do
    if [[ -d "$candidate/toolchains/llvm/prebuilt" ]]; then
      ANDROID_NDK_HOME="$candidate"
      break
    fi
  done
fi

if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" ]]; then
  printf 'Boxime: Set ANDROID_NDK_HOME to your Android SDK ndk/<version> directory.\n' >&2
  exit 1
fi

mkdir -p "$out_dir" "$assets_dir"

# 16 KB ELF page alignment for Android 15+/17 arm64-v8a compatibility.
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"

if command -v cargo-ndk >/dev/null && command -v rustup >/dev/null && rustup target list --installed | grep -Fxq "$target"; then
  cd "$root/rust"
  export CARGO_NDK_PLATFORM=26
  cargo ndk -t arm64-v8a -o "$root/app/android/app/src/main/jniLibs" build --release -p boxime-ffi
else
  toolchain_bin=""
  for dir in "$HOME/.rustup/toolchains/"*; do
    if [[ -d "$dir/lib/rustlib/$target" && -x "$dir/bin/cargo" ]]; then
      toolchain_bin="$dir/bin"
      break
    fi
  done
  if [[ -z "$toolchain_bin" ]]; then
    printf 'Boxime: Missing Rust %s stdlib. Install rustup + target %s.\n' "$target" "$target" >&2
    exit 1
  fi
  llvm_bin="$(echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)"
  clang="$llvm_bin/aarch64-linux-android26-clang"
  ar="$llvm_bin/llvm-ar"
  cd "$root/rust"
  RUSTC="$toolchain_bin/rustc" \
  CC_aarch64_linux_android="$clang" \
  AR_aarch64_linux_android="$ar" \
  CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$clang" \
  "$toolchain_bin/cargo" build --offline --release --target "$target" -p boxime-ffi
  cp "$root/rust/target/$target/release/libboxime_ffi.so" "$out_dir/libboxime_ffi.so"
fi

if [[ -f "$root/bench/work/wanxiang.bxlex" ]]; then
  cp -u "$root/bench/work/wanxiang.bxlex" "$assets_dir/wanxiang.bxlex"
fi

printf 'Boxime: staged %s (%s)\n' "$out_dir/libboxime_ffi.so" "$(du -h "$out_dir/libboxime_ffi.so" | cut -f1)"
