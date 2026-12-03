#!/usr/bin/env bash
set -eo pipefail

if [[ $# != 3 ]]; then
    echo "Usage: $0 GNUSTEP_PREFIX CAIRO_GL_PREFIX OPAL_BACKEND_BUNDLE" >&2
    exit 2
fi

probe=$(cd -- "$(dirname -- "$0")" && pwd -P)
source_dir=$(cd -- "$probe/../../Source" && pwd -P)
prefix=$(cd -- "$1" && pwd -P)
cairo=$(cd -- "$2" && pwd -P)
backend=$(cd -- "$3" && pwd -P)

if [[ ! -r "$prefix/include/QuartzCore/CAOffscreenContext.h" ]]; then
    echo "The GNUstep prefix needs the Linux QuartzCore build with CAOffscreenContext." >&2
    exit 2
fi
if [[ ! -r "$cairo/include/cairo/cairo-gl.h" ]]; then
    echo "The Cairo prefix needs the legacy Cairo OpenGL and EGL backends." >&2
    exit 2
fi

build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
mkdir "$build/defaults"
awk -v defaults="$build/defaults" '
    /^GNUSTEP_USER_DEFAULTS_DIR=/ { print "GNUSTEP_USER_DEFAULTS_DIR=" defaults; next }
    { print }
' "$prefix/etc/GNUstep/GNUstep.conf" > "$build/GNUstep.conf"
chmod 600 "$build/GNUstep.conf"

export GNUSTEP_MAKEFILES="$prefix/share/GNUstep/Makefiles"
export GNUSTEP_CONFIG_FILE="$build/GNUstep.conf"
export GNUSTEP_USER_CONFIG_FILE=/dev/null
unset LIBRARY_COMBO
source "$GNUSTEP_MAKEFILES/GNUstep.sh"
export LD_LIBRARY_PATH="$cairo/lib:$prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export PATH="$prefix/bin:$PATH"

# The private headers include GLU, which the probe itself does not use.
for header in CABackingStore.h GLHelpers/CAGLTexture.h; do
    sed '/#import <GL\/glu.h>/d' "$source_dir/$header" > "$build/${header##*/}"
done

cd -- "$build"
read -r -a objc_flags <<< "$(gnustep-config --objc-flags)"
read -r -a gui_libraries <<< "$(gnustep-config --gui-libs)"

clang "${objc_flags[@]}" -I"$build" -I"$cairo/include/cairo" "$probe/TextureLayerProbe.m" \
    -fuse-ld=lld -L"$cairo/lib" -L"$prefix/lib" \
    -lQuartzCore -lopal -lcairo -lEGL -lGL "${gui_libraries[@]}" -o TextureLayerProbe
clang -shared -fPIC -Wall -Wextra "$probe/trace-gl.c" -ldl -lGL -o trace-gl.so
CAIRO_GL_COMPOSITOR=msaa LD_PRELOAD="$build/trace-gl.so" ./TextureLayerProbe "$backend"
