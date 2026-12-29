#!/bin/bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:$PATH"
cd "$SRCROOT/PersonalSigning"
# Do not let Xcode's target settings leak into Cargo's host build scripts.
unset SDKROOT CFLAGS CXXFLAGS LDFLAGS MACOSX_DEPLOYMENT_TARGET
slices=()
for arch in $ARCHS; do
    case "$PLATFORM_NAME/$arch" in
        iphoneos/arm64) triple=aarch64-apple-ios ;;
        iphonesimulator/arm64) triple=aarch64-apple-ios-sim ;;
        iphonesimulator/x86_64) triple=x86_64-apple-ios ;;
        macosx/arm64) triple=aarch64-apple-ios-macabi ;;
        macosx/x86_64) triple=x86_64-apple-ios-macabi ;;
        *) echo "error: Unsupported platform $PLATFORM_NAME/$arch"; exit 1 ;;
    esac
    if command -v rustup >/dev/null 2>&1; then
        if ! rustup target list --installed | grep -Fxq "$triple"; then
            rustup target add "$triple"
        fi
        cargo build --locked --release --target "$triple"
    else
        RUSTC_BOOTSTRAP=1 cargo build -Z build-std=std,panic_abort --locked --release --target "$triple"
    fi
    slices+=("$PWD/target/$triple/release/libsignos_personal.a")
done
xcrun lipo -create "${slices[@]}" -output "$BUILT_PRODUCTS_DIR/libsignos_personal.a"
