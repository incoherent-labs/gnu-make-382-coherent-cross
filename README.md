# gnu-make382-coherent-cross
Set of patches for GNU Make 3.82 (20100727) enabling target support for Mark-Williams Coherent 4.2 (i386-pc-coherent) COFF executable files.  

Required dependencies for building under FreeBSD 13.x or 14.x:
* GNU Binutils 2.14 for Coherent
* GNU C Compiler 2.95.3 or 3.2.3 for Coherent
* Coherent r14f header tree (requires BIGGEST_ALIGNMENT, PATH_MAX, and wchar_t fixes not found in stock 4.2.14/r14)
* Coherent r14f libc.a (requires closedir and exit patches)
* GNU Make for FreeBSD (verified with 4.4.1)
* GNU Bash 2.x for Coherent (for advanced smoke tests)

### Header tree check
```sh
cat > /tmp/chk.c <<'EOF'
#include <sys/stat.h>
#include <limits.h>
#include <stddef.h>
char st_is_32[sizeof(struct stat) == 32 ? 1 : -1];
char wchar_is_2[sizeof(wchar_t) == 2 ? 1 : -1];
char path_max_ok[PATH_MAX >= 256 ? 1 : -1];
EOF
i386-pc-coherent-gcc -c /tmp/chk.c -o /tmp/chk.o && echo PREFLIGHT OK
```


### Patch and build
```sh
fetch https://ftp.gnu.org/gnu/make/make-3.82.tar.bz2    # or copy it in
md5 make-3.82.tar.bz2 | grep 1a11100f3c63fcf5753818e59d63088e && echo CORRECT SUM
tar -xjf make-3.82.tar.bz2
cd make-3.82
patch -p1 -E < /path/to/make-3.82.diff       # 4 files, all hunks succeed
cd ..
```


### Configure and build
```sh
export PREFIX=$HOME/opt                  # adjust to location of your cross-toolchain path
export PATH=$PATH:$PREFIX/bin
export AR=$PREFIX/bin/i386-pc-coherent-ar
export RANLIB=$PREFIX/bin/i386-pc-coherent-ranlib
export COHLOCAL=/usr/local

mkdir -p ~/build-make && cd ~/build-make
../make-3.82/configure --host=i386-pc-coherent --prefix=$COHLOCAL CC=i386-pc-coherent-gcc

gmake -C glob AR=$AR RANLIB=$RANLIB
gmake make    AR=$AR RANLIB=$RANLIB
```

> [!CAUTION]
> Build `glob` first, then `make`.  Do not attempt `all` as it will fail.


### Post-build checks
```sh
i386-pc-coherent-objdump -f make                  # coff-i386, start address 0x000000a8
i386-pc-coherent-size make
i386-pc-coherent-objdump -d make | grep -c 'call.*<alloca>'    # 57 default, 0 hardened
i386-pc-coherent-nm --print-armap glob/libglob.a | grep -c ' in '   # must not be 0
strings make | grep -c "$HOME"                    # 0: no host paths baked in
```


### Package binary on build machine
```sh
mkdir -p stage/usr/local/bin
i386-pc-coherent-strip -o stage/usr/local/bin/make make
chmod 511 stage/usr/local/bin/make                # Coherent's r-x--x--x convention
tar -C stage -cvzf coh_gmk1.tgz usr               # pass --format=ustar for newer versions of tar 
```


### Install binary on target machine (as root)
```sh
cd / && gzip -dc /path/to/coh_gmk1.tgz | tar xf -
```

> [!CAUTION]
> There is a name collision between the MWC and GNU versions of `make`.  Placing `/usr/local/bin` before `/bin`
> in your $PATH can cause adverse effects, so it is instead advisable to create a link (`ln`) or copy (`cp`)
> using the name `gmake` instead.  Coherent 4.2.x has **no symbolic link support**, so hard links are required.

### Target machine simple smoke test
```sh
/usr/local/bin/make --version
/usr/local/bin/make -f /dev/null              # "No targets.  Stop." and exit status 2, not a crash
printf 'all:\n\t@echo hi\n' > /tmp/M && /usr/local/bin/make -f /tmp/M        # prints: hi
/usr/local/bin/make -p -f /dev/null | grep 'Load='                           # database prints, numbers sane
```

### Target machine advanced smoke test
`gmk-smoke.sh` tests your `make` executable using 121 checks and 15 measurements under Coherent. It
uses a scratch directory in `$TMPDIR` (default`/tmp`) that is removed at the end.

```sh
bash gmk-smoke.sh                       # tests /usr/local/bin/make
bash gmk-smoke.sh /path/to/make         # tests that make instead
bash gmk-smoke.sh ./make.a ./make.b     # several at once; a bare name is looked up on PATH
QUICK=1 bash gmk-smoke.sh               # skips the slow sweeps
```

> [!IMPORTANT]
> * **Archive members (`lib.a(obj.o)`) work on Coherent-native `ar` archives only.**  Members
> in the GNU/SysV format (what GNU Binutils `ar` writes) fail the magic check (magic `0177535`) 
> and are rejected.
> * **14-character file names.** The Coherent file system silently truncates names to 14 characters.
> A source with a long name will not match and will trigger a `No rule to make target` error. Keep 
> source stems to 12 characters or less.
> * **MWC `/bin/make` chokes on the `MAKEFLAGS` that GNU `make` exports** (for
> example `MAKEFLAGS= -- DESTDIR=/x` makes it print its usage and exit 1). Any
> recipe that calls the native make should clear them: `MAKEFLAGS= MFLAGS= make ...`.
> * Recipes run under `/bin/sh`, MWC's shell, which has parser quirks (for example `$"`
> inside a double-quoted string opens a new string). Set `SHELL` to bash if a
> recipe trips one.
> * `getloadavg()` is `make`'s generic fallback (`HAVE_GETLOADAVG` undefined; no
> load-average source on Coherent), so `-l` cannot be enforced. By the source,
> `make` warns once and treats the load as 0.
