#!/bin/bash
# Sourced by build_app.sh and test.sh.
# With Command Line Tools only (no Xcode), the macOS 27 SDK implements SwiftUI's @State as a compiler
# macro whose plugin ships only inside Xcode.app. In that case pick an installed SDK where @State is a
# regular property wrapper. With full Xcode selected this does nothing.
if ! xcode-select -p 2>/dev/null | grep -q "\.app/"; then
    SDKS_DIR="/Library/Developer/CommandLineTools/SDKs"
    for candidate in MacOSX26.sdk MacOSX26.5.sdk MacOSX15.sdk MacOSX15.5.sdk MacOSX14.sdk; do
        [[ -d "$SDKS_DIR/$candidate" ]] || continue
        iface=$(ls "$SDKS_DIR/$candidate/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/"*.swiftinterface 2>/dev/null | head -1 || true)
        if [[ -z "$iface" ]] || ! grep -q "public macro State()" "$iface"; then
            export SDKROOT="$SDKS_DIR/$candidate"
            break
        fi
    done
    echo "▸ Command Line Tools build, SDKROOT=${SDKROOT:-default}"
fi
