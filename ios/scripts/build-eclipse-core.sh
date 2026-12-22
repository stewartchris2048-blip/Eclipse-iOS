#!/bin/bash
set -euo pipefail
export VCPKG_ROOT="$RUNNER_TEMP/eclipse-vcpkg"
export VCPKG_DEFAULT_BINARY_CACHE="$HOME/.cache/eclipse-vcpkg"
mkdir -p "$VCPKG_DEFAULT_BINARY_CACHE"
rev=d0ea64a3e4df914ed4c7338015edfee54def1a87
git init -q "$VCPKG_ROOT"
git -C "$VCPKG_ROOT" fetch --depth=1 https://github.com/microsoft/vcpkg.git "$rev"
git -C "$VCPKG_ROOT" checkout -q --detach FETCH_HEAD
"$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics
# The stock libepoxy port incorrectly selects X11 for iOS.
mkdir -p "$RUNNER_TEMP/ports"
cp -R "$VCPKG_ROOT/ports/libepoxy" "$RUNNER_TEMP/ports/"
sed -i '' 's/OR VCPKG_TARGET_IS_OSX)/OR VCPKG_TARGET_IS_OSX OR VCPKG_TARGET_IS_IOS)/' "$RUNNER_TEMP/ports/libepoxy/portfile.cmake"
# gettext tools can run on the host as well as link into iOS libraries.
# Preserve each pinned triplet's platform flags and pass a single driver
# argument through CMake, Meson and configure-based dependency builds.
triplets="$RUNNER_TEMP/eclipse-triplets"
mkdir -p "$triplets"
case "$(uname -m)" in
  arm64) host=arm64-osx ;;
  x86_64) host=x64-osx ;;
  *) echo "Unsupported macOS runner architecture" >&2; exit 1 ;;
esac
for name in arm64-ios "$host"; do
  base="$VCPKG_ROOT/triplets/$name.cmake"
  if [[ ! -f "$base" ]]; then base="$VCPKG_ROOT/triplets/community/$name.cmake"; fi
  cp "$base" "$triplets/$name.cmake"
  printf '\n%s\n' 'string(APPEND VCPKG_LINKER_FLAGS " -Wl,-framework,CoreFoundation")' \
    'set(VCPKG_BUILD_TYPE release)' >> "$triplets/$name.cmake"
done
"$VCPKG_ROOT/vcpkg" install --triplet arm64-ios --host-triplet "$host" \
  --overlay-triplets="$triplets" --overlay-ports="$RUNNER_TEMP/ports" \
  glib zlib pixman libepoxy libpcap libsamplerate sdl3 vulkan-headers libpng xxhash
export MOLTENVK_ROOT="$VCPKG_ROOT/installed/arm64-ios"
export XEMU_IOS_NINJA_TARGETS=libxemu-ios-core.dylib
export XEMU_IOS_CONFIGURE_ARGS="-Doptimization=3 -Ddebug=false --disable-gtk --disable-vnc --enable-download"
export CMAKE_POLICY_VERSION_MINIMUM=3.5
export CMAKE_OSX_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
bash ios/scripts/build-core-ios.sh
core=build-ios-arm64/libxemu-ios-core.dylib
slirp=build-ios-arm64/subprojects/slirp/libslirp.0.dylib
for lib in "$core" "$slirp"; do
  lipo "$lib" -verify_arch arm64
  xcrun vtool -show-build "$lib" | grep -E 'platform +IOS'
  otool -L "$lib"
done
nm -gjU "$core" > "$RUNNER_TEMP/core-symbols"
grep -Fx _xemu_ios_main "$RUNNER_TEMP/core-symbols"
grep -Fx _xemu_ios_copy_display_stats "$RUNNER_TEMP/core-symbols"
