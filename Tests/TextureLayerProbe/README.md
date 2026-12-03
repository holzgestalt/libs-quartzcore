# Texture-backed CALayer callback probe

The delegate binds an AppKit context to the `CGContext` and forwards to
`drawItemLayer:inContext:`. Core Graphics fills the circle and `NSBezierPath`
strokes a one-point cubic. Cairo's OpenGL compositor uses a shared texture as
the backing surface, and QuartzCore's `CARenderer` composites it into an EGL
pbuffer. The test moves the stroke on the second frame and samples both frames.

The GL trace checks that the backing surface receives indexed draws and that
the compositor draws. It also checks for pixel uploads and backing-surface
readbacks. The test reads the final framebuffer to verify the result.

## Running on Linux

Use the native ProjectCenter GNUstep prefix with Opal and the Linux QuartzCore
build that provides `CAOffscreenContext`. The workspace's
`gnuStep/build-projectcenter.sh --graphics` builds that version. The runner
also uses Clang, LLD, and the EGL and desktop OpenGL development headers.
Set `probe_dir` to the absolute path of this directory and `gnustep_prefix`
to the native GNUstep installation directory.

Build Cairo 1.16.0 from the [release source](https://www.cairographics.org/news/cairo-1.16.0/)
in a scratch directory with these options. Use an absolute path for
`cairo_prefix`.

```sh
./configure --prefix="$cairo_prefix" --enable-gl=yes --enable-egl=yes \
    --disable-glx --disable-static --disable-gtk-doc
make -C src -j4
make -C src install
```

In a scratch checkout of GNUstep `libs-back`, apply the bridge patch and
build the Opal bundle.

```sh
git apply "$probe_dir/opal-layer-context.patch"
export GNUSTEP_MAKEFILES="$gnustep_prefix/share/GNUstep/Makefiles"
export GNUSTEP_CONFIG_FILE="$gnustep_prefix/etc/GNUstep/GNUstep.conf"
export GNUSTEP_USER_CONFIG_FILE=/dev/null
source "$GNUSTEP_MAKEFILES/GNUstep.sh"
export PATH="$gnustep_prefix/bin:$PATH"
export LD_LIBRARY_PATH="$gnustep_prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
CC=clang OBJC=clang CPPFLAGS="-I$gnustep_prefix/include" \
    LDFLAGS="-fuse-ld=lld -L$gnustep_prefix/lib" \
    ./configure --enable-graphics=opal --enable-server=x11 --with-name=opal-layer-probe
make -C Source -j4
```

Pass the three paths to the runner. `opal_bundle` is the
`libgnustep-opal-layer-probe-*.bundle` directory under the scratch checkout's
`Source` directory.

```sh
"$probe_dir/run.sh" "$gnustep_prefix" "$cairo_prefix" "$opal_bundle"
```

This is an isolated offscreen probe. The successful run used Mesa llvmpipe and
Cairo's MSAA OpenGL compositor. The probe synchronizes the shared contexts
with `glFinish` and does not measure hardware performance. Native Wayland
AppKit integration and operations beyond the tested fills and stroke require
separate verification. Cairo removed the GL backend in its 1.18 series.
