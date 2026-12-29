#!/usr/bin/env bash
# Linux host. The three pinned checkouts use NekoTunnel's sibling layout.
set -euo pipefail
case "$1" in
  arm64-v8a) target=aarch64-linux-android ;;
  x86_64) target=x86_64-linux-android ;;
  *) echo "Unsupported ABI: $1" >&2; exit 2 ;;
esac
api=26
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION"
bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
test -x "$bin/$target$api-clang"
rustup target add "$target"
cd .deps/nekotunnel

# Reuse the release's pinned sodium source and checksum. Its Make invocation
# expects sh.exe and its MSVC archive name has an extra "lib" prefix.
shim=$(mktemp -d)
ln -s /bin/sh "$shim/sh.exe"
PATH="$shim:$bin:$PATH" sh deploy/build-android-sodium.sh "$target" "$api"
export SODIUM_LIB_DIR="$PWD/target/android-deps/$target/api-$api/lib"
ln -sf liblibsodium.a "$SODIUM_LIB_DIR/libsodium.a"

name=${target//-/_}
export "BINDGEN_EXTRA_CLANG_ARGS_$name=--sysroot=$bin/../sysroot -I$bin/../lib/clang/19/include -I$bin/../sysroot/usr/include/$target"
export "CARGO_TARGET_${name^^}_LINKER=$bin/$target$api-clang"
export "CC_$name=$bin/clang" "CFLAGS_$name=--target=$target$api"
export "AR_$name=$bin/llvm-ar" "RANLIB_$name=$bin/llvm-ranlib"
PATH="$bin:$PATH" cargo build --locked --release --lib --target "$target"
install -Dm644 "target/$target/release/libnekotunnel.so" "../../jni/$1/libnekotunnel.so"
