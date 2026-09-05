# Building the ntfs-3g binaries

`vendor/` is not tracked, so a fresh clone cannot mount anything until you build
the driver. This is the procedure that works on Apple Silicon macOS, including
the three places it goes wrong.

Source is https://github.com/tuxera/ntfs-3g, built from a full clone. The
Homebrew formula is not an option: that tap now requires Linux.

## Prerequisites

- [FUSE-T](https://www.fuse-t.org), which provides `/usr/local/lib/libfuse-t.dylib`
- Xcode command line tools, `autoconf`, `automake`, `libtool`, `pkg-config`

## Build

```bash
git clone --depth 1 https://github.com/tuxera/ntfs-3g.git
cd ntfs-3g && ./autogen.sh
```

**Trap 1: ntfs-3g's configure hardcodes the pkg-config module name `fuse`.**
FUSE-T registers itself as `fuse-t`, so configure will not find it. Alias it:

```bash
mkdir -p /tmp/pkgconfig-alias
cat > /tmp/pkgconfig-alias/fuse.pc <<'EOF'
prefix=/usr/local
exec_prefix=${prefix}
libdir=${prefix}/lib
includedir=${prefix}/include/fuse
Name: fuse
Version: 2.9.9
Libs: -L${libdir} -Wl,-rpath,${libdir} -lfuse-t
Cflags: -I${includedir}
EOF

PKG_CONFIG_PATH=/tmp/pkgconfig-alias:/usr/local/lib/pkgconfig \
  ./configure --prefix=/usr/local --disable-ldconfig --without-uuid

make -j"$(sysctl -n hw.ncpu)"
```

**Trap 2: macOS's Clang hard-errors without `-D_FILE_OFFSET_BITS=64`.** Linux's
glibc defaults it on, so ntfs-3g's configure never learned to detect it on
Darwin:

```bash
cd src && make CFLAGS="-DHAVE_CONFIG_H -g -O2 -Wall -D_FILE_OFFSET_BITS=64"
```

## Install into vendor/

Copy the real binaries out of `.libs/`, **not** the files of the same name one
level up. Those are libtool wrapper shell scripts that hardcode the build-tree
path and stop working the moment they are moved.

```bash
VENDOR=/path/to/ntfsutil/vendor
mkdir -p "$VENDOR/bin" "$VENDOR/lib"

cp src/.libs/{ntfs-3g,lowntfs-3g} "$VENDOR/bin/"
cp ntfsprogs/.libs/{mkntfs,ntfsfix,ntfsresize,ntfsclone,ntfsinfo,ntfscat,ntfslabel} "$VENDOR/bin/"
cp libntfs-3g/.libs/libntfs-3g.90.dylib "$VENDOR/lib/"

install_name_tool -id "$VENDOR/lib/libntfs-3g.90.dylib" "$VENDOR/lib/libntfs-3g.90.dylib"
codesign -s - -f "$VENDOR/lib/libntfs-3g.90.dylib"
for b in "$VENDOR"/bin/*; do
  install_name_tool -change /usr/local/lib/libntfs-3g.90.dylib "$VENDOR/lib/libntfs-3g.90.dylib" "$b"
  codesign -s - -f "$b"
done
```

**Trap 3: on Apple Silicon, `codesign` must run after `install_name_tool`.**
Rewriting a load command invalidates the signature, and dyld then refuses to
load the binary. The error does not mention signing, so this one costs an hour
if you hit it blind.

## Prove it before you use it

```bash
ntfsutil selftest
```

Do this after every rebuild. It takes seconds, needs no password, and writes the
receipt that `ntfsutil rw` requires. The receipt is keyed to the driver binary's
hash, so a rebuild invalidates the old one automatically and a write mount stays
refused until the new build has earned its own.

## Why these binaries are not in the repo

They are GPLv2 builds, and redistributing them carries source obligations. They
are also machine-specific after `install_name_tool` and ad-hoc signing, so a
copy from someone else's machine would not load on yours anyway.
