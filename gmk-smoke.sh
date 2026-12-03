#!/bin/sh
# gmk-smoke.sh -- GNU make 3.82 smoke test for Coherent 4.2 (i386-pc-coherent).
#
#   bash gmk-smoke.sh                      tests /usr/local/bin/make
#   bash gmk-smoke.sh /path/to/make        tests that make instead
#   bash gmk-smoke.sh ./make.a ./make.b    more than one is fine; a name with no slash is looked up on PATH
#
#   QUICK=1 bash gmk-smoke.sh ...          skips the slow sweeps (stack depth, heap, long lines, -j with sub-makes)
#   MWCMAKE=/bin/make                      the native MWC make that the MAKEFLAGS check calls (default /bin/make)
#   TMPDIR=/some/dir                       where the scratch directory goes (default /tmp)
#
# Exit status: 0 = every check passed, 1 = at least one FAIL, 2 = a make named on the command line is not there.
#
# Nothing is installed.  Everything happens inside $TMPDIR/gmk.PID (default /tmp) and is removed at the end.  A make that
# hangs is killed by a watchdog (every make runs under a timer), so the console is never left wedged.
# Each line is PASS, FAIL or PROBE.  A FAIL is followed by what make wrote.  A PROBE is a measurement (no right answer is
# assumed); it is never counted as a failure.  Keep the whole output when you report a problem.
#
# What the tests are FOR (each group says which defect it would catch):
#   A  the binary starts and reports itself
#   B  startup: the CURDIR/stat() path that crashed every 2.95.3 build before the BIGGEST_ALIGNMENT fix (struct stat 30 vs 32)
#   C  timestamps and rebuild decisions (stat() mtimes), -t -q -n -s -W -o -B -i -k, error codes, .DELETE_ON_ERROR
#   D  rules, variables, functions, recursion (-C, -w "Entering directory", the %u that used to print empty), -j, stdin makefile,
#      the built-in rule search that overflowed the stack in make 3.70/3.79 (alloca in pattern_search)
#   E  stack and heap stress.  The stack sweep MEASURES how many words $(filter) survives: libc's alloca costs 16 bytes more
#      than __builtin_alloca per call, so a make built with one should stop at a different point than one built with the other.
#   F  directories: $(wildcard), many opendir/closedir, VPATH, and the 14-character file-name clipping
#   G  archive members, lib.a(member): make's arscan.c patch reads MWC-format archives only
#   H  environment, re-exec of a remade makefile, SIGTERM, the MAKEFLAGS trap with MWC /bin/make, load limits
#
# Written for MWC sh/bash and the V7-style tools on Coherent: backquotes not $(), expr not $((), no printf, grep only with
# -c -i -n -v, no head/tail/awk, file names 14 characters or less.  A TAB for makefiles is made with tr; recipe lines in the
# here-documents start with ">" and mf turns that into a TAB.

HERE=`pwd`
T=${TMPDIR:-/tmp}/gmk.$$
unset MAKEFLAGS MFLAGS MAKELEVEL MAKEFILES MAKE_RESTARTS MAKEOVERRIDES
LANG=C
LC_ALL=C
export LANG LC_ALL

TAB=`echo x | tr x '\011'`
QUICK=${QUICK:-0}
MWCMAKE=${MWCMAKE:-/bin/make}

# ---- which make(s) to test: the command-line arguments, else /usr/local/bin/make
usage() {
    echo "usage: bash gmk-smoke.sh [make ...]      (default: /usr/local/bin/make)"
    echo "       QUICK=1 skips the slow sweeps; the comments at the top of this file say more"
}
case "$1" in
-h|-help|--help) usage; exit 0 ;;
esac
if [ $# -gt 0 ]; then MAKES="$*"; else MAKES=/usr/local/bin/make; fi

# resolve NAME   -- the full path of a make: as given if it has a slash (relative to the current directory), else found on PATH
resolve() {
    case $1 in
    /*) echo $1 ;;
    */*) echo $HERE/$1 ;;
    *)
        rfound=
        IFS=:
        for rd in $PATH; do
            if [ -n "$rd" ] && [ -f "$rd/$1" ] && [ -x "$rd/$1" ]; then rfound=$rd/$1; break; fi
        done
        IFS=" ${TAB}
"
        if [ -n "$rfound" ]; then echo $rfound; else echo $HERE/$1; fi
        ;;
    esac
}

TP=0
TF=0

ok()    { PASS=`expr $PASS + 1`; echo "PASS  [$TAG] $1"; }
bad()   { FAIL=`expr $FAIL + 1`; echo "FAIL  [$TAG] $1"; }
note()  { echo "          $1"; }
probe() { NPROBE=`expr $NPROBE + 1`; echo "PROBE [$TAG] $1"; }
showerr() { if [ -s e ]; then sed 3q e | sed 's/^/          stderr: /'; fi; }
showout() { if [ -s o ]; then sed 3q o | sed 's/^/          stdout: /'; fi; }

# mf FILE < text    -- a makefile from a here-document; a leading ">" becomes a TAB
mf() { sed "s/^>/$TAB/" > "$1"; }

# w NAME            -- a fresh working directory for one test
w() { W=$B/$1; mkdir $W || exit 1; cd $W || exit 1; }

# watch PID SECS    -- kill PID if it is still running after SECS seconds (TERM, then KILL); never leaves a process behind for long
watch() {
    (   wn=0
        while [ $wn -lt $2 ]; do
            sleep 1
            if [ -f $T/fin.$1 ]; then exit 0; fi
            wn=`expr $wn + 1`
        done
        echo hung > $T/hung.$1
        kill $1
        sleep 3
        kill -9 $1
    ) > /dev/null 2>&1 &
}

# run SECS command args...   -- RC = exit status, HUNG = 1 if the watchdog had to kill it; stdout in ./o, stderr in ./e, stdin /dev/null
run() {
    rsecs=$1
    shift
    "$@" < /dev/null > o 2> e &
    rpid=$!
    watch $rpid $rsecs
    wait $rpid
    RC=$?
    : > $T/fin.$rpid
    HUNG=0
    if [ -f $T/hung.$rpid ]; then HUNG=1; fi
    rm -f core
}
mk()  { run 60 $MK "$@"; }
mkt() { rtm=$1; shift; run $rtm $MK "$@"; }

# rc LABEL WANT     -- the last run must have exited with status WANT and not hung
rc() {
    if [ $HUNG = 1 ]; then
        bad "$1 (HUNG, killed by the watchdog)"; showerr
    elif [ $RC = $2 ]; then
        ok "$1"
    else
        bad "$1 (exit status $RC, wanted $2)"
        if [ $RC -ge 128 ]; then note "status $RC = killed by signal `expr $RC - 128` (core dumped or crashed)"; fi
        showerr; showout
    fi
}
# same LABEL GOT WANT
same() {
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; note "got  [$2]"; note "want [$3]"; fi
}
# has LABEL FILE PATTERN        (basic regular expression, grep with no options)
has() {
    if grep "$3" "$2" > /dev/null 2>&1; then ok "$1"; else bad "$1"; note "no line matching [$3] in $2:"; sed 3q "$2" 2> /dev/null | sed 's/^/          | /'; fi
}
# hasnt LABEL FILE PATTERN
hasnt() {
    if grep "$3" "$2" > /dev/null 2>&1; then bad "$1"; note "found a line matching [$3] in $2:"; sed 3q "$2" | sed 's/^/          | /'; else ok "$1"; fi
}
# same-file LABEL FILE1 FILE2
samefile() {
    if cmp $2 $3 > /dev/null 2>&1; then ok "$1"; else bad "$1"; note "$2 and $3 differ (or one is missing)"; fi
}
# lines FILE   -- number of lines (0 if the file is missing)
lines() {
    if [ -f "$1" ]; then ln=`wc -l < "$1"`; expr $ln + 0; else echo 0; fi
}
# length STRING
length() { expr "$1" : '.*'; }

# first existing executable among the arguments
firstexe() { for fe in "$@"; do if [ -x "$fe" ]; then echo $fe; return; fi; done; }

suite() {
    B=$T/b$N
    mkdir $B || exit 1
    PASS=0; FAIL=0; NPROBE=0
    PROG=`basename $MK`
    MKDIR=`dirname $MK`
    echo
    echo "=================================================================="
    echo "== [$TAG] $MK"
    ls -l $MK
    if [ ! -x $MK ]; then bad "make is not there or not executable"; return; fi

    # ------------------------------------------------------------------ A
    echo "== A. the binary"
    w a-basic
    mk --version
    rc "--version exits 0" 0
    has "--version says GNU Make 3.82" o 'GNU Make 3\.82'
    bn=`sed 1d o | sed 1q`
    probe "banner line 2: $bn"
    mk -f /dev/null
    rc "-f /dev/null: exit status 2 (nothing to do), not a crash" 2
    has "-f /dev/null says No targets" e 'No targets'
    mf Makefile <<'EOF'
all:
>@echo hi
EOF
    mk
    rc "a one-line recipe runs" 0
    same "and prints hi" "`cat o`" "hi"

    # ------------------------------------------------------------------ B
    echo "== B. startup: CURDIR, stat(), include search (the BIGGEST_ALIGNMENT canary)"
    w b-curdir
    mf Makefile <<'EOF'
all:
>@echo "$(CURDIR)"
EOF
    mk
    rc "CURDIR is defined at startup" 0
    same "CURDIR is the real current directory" "`cat o`" "`pwd`"
    w b-include
    mkdir inc
    mf inc/x.mk <<'EOF'
FROMINC = yes
EOF
    mf Makefile <<'EOF'
include x.mk
all:
>@echo $(FROMINC)
EOF
    mk -I inc
    rc "-I dir: include file found in the directory" 0
    same "and its variable is set" "`cat o`" "yes"
    mk
    rc "missing include file is fatal" 2
    has "and the message names the file" e 'x\.mk'
    probe "missing-include message: `sed 1q e`"
    w b-optinc
    mf Makefile <<'EOF'
-include nonesuch.mk
all:
>@echo fine
EOF
    mk
    rc "-include of a missing file is not an error" 0
    same "and the build goes on" "`cat o`" "fine"

    # ------------------------------------------------------------------ C
    echo "== C. timestamps and rebuild decisions"
    w c-time
    echo 1 > p
    mf Makefile <<'EOF'
t: p
>cp p t
>echo built >> log
EOF
    mk
    rc "first build" 0
    same "built once" "`lines log`" "1"
    mk
    rc "second run" 0
    has "second run says up to date" o 'is up to date'
    same "and ran nothing" "`lines log`" "1"
    sleep 2
    touch p
    mk
    rc "after touching the prerequisite" 0
    same "the target was rebuilt" "`lines log`" "2"
    sleep 2
    touch t
    mk
    same "a target newer than its prerequisite is left alone" "`lines log`" "2"
    mk -B
    same "-B rebuilds regardless" "`lines log`" "3"
    mk -W p
    same "-W p (pretend p changed) rebuilds" "`lines log`" "4"
    sleep 2
    touch p
    mk -o p
    same "-o p (pretend p is old) does not rebuild" "`lines log`" "4"
    mk -q
    rc "-q: out of date is exit status 1" 1
    same "and -q ran nothing" "`lines log`" "4"
    mk -n
    rc "-n exits 0" 0
    has "-n prints the command it would run" o 'cp p t'
    same "-n ran nothing" "`lines log`" "4"
    mk
    mk -q
    rc "-q: up to date is exit status 0" 0

    w c-touch
    echo 1 > p
    mf Makefile <<'EOF'
t: p
>echo ran > ran
>cp p t
EOF
    mk -t
    rc "-t" 0
    if [ -f t ] && [ ! -f ran ]; then ok "-t made t without running the recipe"; else bad "-t made t without running the recipe"; fi

    w c-silent
    mf Makefile <<'EOF'
all:
>echo xx
EOF
    mk
    same "a recipe line is echoed before it runs" "`lines o`" "2"
    mk -s
    same "-s: only the command's own output" "`cat o`" "xx"

    w c-errors
    mf Makefile <<'EOF'
all:
>@exit 3
EOF
    mk
    rc "a failing recipe: exit status 2" 2
    has "the message gives the command's status" e 'Error 3'
    mk -i
    rc "-i ignores the failure" 0
    has "and says so" e 'ignored'
    mf Makefile <<'EOF'
all:
>-exit 1
>@echo after
EOF
    mk
    rc "a leading - ignores that line's failure" 0
    same "and the next line runs" "`sed -n '$p' o`" "after"
    mf Makefile <<'EOF'
all: a b
a:
>@echo a-ran >> log; exit 1
b:
>@echo b-ran >> log
EOF
    mk
    rc "without -k: stops at the first failure" 2
    hasnt "and does not build the second target" log 'b-ran'
    rm -f log
    mk -k
    rc "-k: keeps going, still exit status 2" 2
    has "and builds the second target" log 'b-ran'

    w c-delerr
    mf M1 <<'EOF'
.DELETE_ON_ERROR:
t1:
>@echo partial > t1; exit 1
EOF
    mf M2 <<'EOF'
t2:
>@echo partial > t2; exit 1
EOF
    mk -f M1
    if [ ! -f t1 ]; then ok ".DELETE_ON_ERROR removes the half-made target"; else bad ".DELETE_ON_ERROR removes the half-made target"; fi
    mk -f M2
    if [ -f t2 ]; then ok "without it the file stays"; else bad "without it the file stays"; fi

    w c-orderonly
    echo 1 > p
    : > o1
    mf Makefile <<'EOF'
t: p | o1
>cp p t
>echo built >> log
EOF
    mk
    sleep 2
    touch o1
    mk
    same "a newer order-only prerequisite does not rebuild" "`lines log`" "1"

    # ------------------------------------------------------------------ D
    echo "== D. rules, variables, functions, recursion, -j"
    w d-pattern
    echo seed > x.in
    mf Makefile <<'EOF'
%.out: %.in
>@echo "$@ $< $* $(@F)" > $@
EOF
    mk x.out
    rc "pattern rule" 0
    same "automatic variables (\$@ \$< \$* \$(@F))" "`cat x.out`" "x.out x.in x x.out"
    w d-suffix
    echo seed > y.in
    mf Makefile <<'EOF'
.SUFFIXES: .in .o2
.in.o2:
>@cp $< $@
EOF
    mk y.o2
    rc "suffix rule" 0
    samefile "suffix rule copied the file" y.in y.o2
    w d-static
    echo a > a.in; echo b > b.in
    mf Makefile <<'EOF'
OBJS = a.out b.out
all: $(OBJS)
$(OBJS): %.out: %.in
>@cp $< $@
EOF
    mk
    rc "static pattern rule" 0
    if [ -f a.out ] && [ -f b.out ]; then ok "both targets built"; else bad "both targets built"; fi
    w d-dcolon
    mf Makefile <<'EOF'
all:: ; @echo one
all:: ; @echo two
EOF
    mk
    same "double-colon rules both run, in order" "`cat o`" "one
two"
    w d-phony
    : > clean
    mf Makefile <<'EOF'
.PHONY: clean
clean:
>@echo cleaned
EOF
    mk clean
    same ".PHONY runs even though a file of that name exists" "`cat o`" "cleaned"

    w d-norule
    mk nosuch.o
    rc "no rule for nosuch.o (searches every built-in rule): exit status 2, no crash" 2
    has "and says No rule" e 'No rule to make target'
    mk -r nosuch.o
    rc "same with -r" 2

    w d-chain
    echo seed > x.s0
    i=1
    while [ $i -le 12 ]; do
        p=`expr $i - 1`
        echo "%.s$i: %.s$p"
        echo ">@cp \$< \$@"
        i=`expr $i + 1`
    done | mf Makefile
    mk x.s12
    rc "a chain of 12 pattern rules x.s0 -> x.s12" 0
    samefile "the end of the chain has the seed's content" x.s0 x.s12
    if [ ! -f x.s5 ]; then ok "intermediate files were removed"; else bad "intermediate files were removed"; fi

    w d-funcs
    mf Makefile <<'EOF'
W := b a c a b
rev = $(2) $(1)
$(info subst=$(subst a,x,banana))
$(info patsubst=$(patsubst %.c,%.o,a.c b.c c.h))
$(info strip=[$(strip   a   b   )])
$(info findstring=$(findstring b,abc)|$(findstring z,abc)|)
$(info filter=$(filter %.c %.s,a.c b.o c.s))
$(info filter-out=$(filter-out %.c,a.c b.o c.s))
$(info sort=$(sort b a c a))
$(info word=$(word 2,x y z) words=$(words x y z) first=$(firstword x y z) last=$(lastword x y z))
$(info wordlist=$(wordlist 2,3,a b c d))
$(info dir=$(dir src/a.c b.c) notdir=$(notdir src/a.c b.c))
$(info suffix=$(suffix a.c b d.h.x) basename=$(basename a.c b d.h.x))
$(info addsuffix=$(addsuffix .o,a b) addprefix=$(addprefix x/,a b))
$(info join=$(join a b,1 2))
$(info if=$(if x,yes,no)/$(if ,yes,no) or=$(or ,b,c) and=$(and a,b))
$(info foreach=$(foreach v,1 2 3,<$(v)>))
$(info call=$(call rev,a,b))
$(info origin=$(origin W) $(origin nonesuch) $(origin CC))
$(info flavor=$(flavor W) $(flavor rev))
$(info subst-ref=$(W:a=Z) pat-ref=$(W:%a=%Q))
$(info shell=$(shell echo hi there))
all: ; @:
EOF
    cat > want <<'EOF'
subst=bxnxnx
patsubst=a.o b.o c.h
strip=[a b]
findstring=b||
filter=a.c c.s
filter-out=b.o c.s
sort=a b c
word=y words=3 first=x last=z
wordlist=b c
dir=src/ ./ notdir=a.c b.c
suffix=.c .x basename=a b d.h
addsuffix=a.o b.o addprefix=x/a x/b
join=a1 b2
if=yes/no or=b and=b
foreach=<1> <2> <3>
call=b a
origin=file undefined default
flavor=simple recursive
subst-ref=b Z c Z b pat-ref=b Q c Q b
shell=hi there
EOF
    mk
    rc "a battery of text functions" 0
    samefile "and every result is right" o want
    if [ ! -f o ] || ! cmp o want > /dev/null 2>&1; then diff o want 2> /dev/null | sed 6q | sed 's/^/          | /'; fi

    w d-vars
    mf Makefile <<'EOF'
define TWICE
$(1)$(1)
endef
$(eval X := $(call TWICE,ab))
Y ?= first
Y ?= second
Z := 1
Z += 2
override V = o
export EXP = exported
ifeq ($(X),abab)
EQ = ifeq-ok
else
EQ = ifeq-BAD
endif
ifdef NOPE
EQ = ifdef-BAD
endif
all: FOO = tsv
all:
>@echo "$(X) $(Y) $(Z) $(V) $$EXP $(EQ) $(FOO)"
EOF
    mk
    same "define/eval/?=/+=/override/export/ifeq/target-specific" "`cat o`" "abab first 1 2 o exported ifeq-ok tsv"
    mk Y=cl V=cl
    same "command line beats ?=, not override" "`cat o`" "abab cl 1 2 o exported ifeq-ok tsv"

    w d-oneshell
    mf Makefile <<'EOF'
.ONESHELL:
all:
>@x=5
>echo $$x > r
EOF
    mk
    same ".ONESHELL (new in 3.82): one shell for the whole recipe" "`cat r`" "5"
    mf Makefile <<'EOF'
.RECIPEPREFIX = +
all:
+@echo rp
EOF
    mk
    same ".RECIPEPREFIX (new in 3.82)" "`cat o`" "rp"

    w d-shell
    mf Makefile <<'EOF'
N := 1 2 3 4 5 6 7 8 9 10
S := $(foreach a,$(N),$(foreach b,$(N),$(shell echo $(a)$(b))))
$(info shells=$(words $(S)))
all: ; @:
EOF
    mk
    rc "100 \$(shell) calls (pipe, fork, exec, wait each)" 0
    same "all 100 answered" "`cat o`" "shells=100"

    w d-stdin
    mf stdin.mk <<'EOF'
all:
>@echo from-stdin
EOF
    run 60 sh -c "cat stdin.mk | $MK -f -"
    rc "makefile on standard input (-f -)" 0
    same "and it ran" "`cat o`" "from-stdin"

    w d-dirs
    mkdir sub
    mf sub/Makefile <<'EOF'
all:
>@echo level=$(MAKELEVEL)
EOF
    mf Makefile <<'EOF'
all:
>@$(MAKE) -C sub
>@echo top=$(MAKELEVEL)
EOF
    mk
    rc "recursive make with -C" 0
    echo "$PROG[1]: Entering directory \`$W/sub'" > want
    echo "level=1" >> want
    echo "$PROG[1]: Leaving directory \`$W/sub'" >> want
    echo "top=0" >> want
    samefile "Entering/Leaving directory lines have the level and the path (the old %u garble printed them empty)" o want
    if ! cmp o want > /dev/null 2>&1; then
        sed 5q o | sed 's/^/          got:  /'
        sed 5q want | sed 's/^/          want: /'
    fi
    w d-flags
    mkdir sub
    mf sub/Makefile <<'EOF'
all:
>@echo "X=$(X) k=$(findstring k,$(firstword $(MAKEFLAGS)))"
EOF
    mf Makefile <<'EOF'
all:
>@$(MAKE) -C sub
EOF
    mk -k X=1
    rc "command-line variables and flags reach a sub-make" 0
    has "the sub-make saw X=1 and -k" o 'X=1 k=k'

    w d-par
    mf Makefile <<'EOF'
T = ta tb tc td te tf
all: $(T)
$(T):
>@sleep 1; echo $@ > $@.done
EOF
    mkt 90 -j3
    rc "-j3 over six targets" 0
    same "all six were built" "`ls | grep -c '\.done'`" "6"
    rm -f *.done
    mf Makefile <<'EOF'
T = ta tb tc td te tf
all: $(T)
$(T):
>@sleep 1; test $@ != tb && echo $@ > $@.done
EOF
    mkt 90 -j3 -k
    rc "-j3 -k with one failing target: exit status 2" 2
    same "the other five were built" "`ls | grep -c '\.done'`" "5"

    # ------------------------------------------------------------------ E
    echo "== E. stack and heap"
    w e-heap
    {
        echo "W := a b"
        i=0
        while [ $i -lt 14 ]; do echo 'W := $(W) $(W)'; i=`expr $i + 1`; done
        echo '$(info words=$(words $(W)))'
        echo 'all: ; @:'
    } > Makefile
    mk
    rc "a variable of 32768 words (heap)" 0
    same "and make counts them all" "`cat o`" "words=32768"
    w e-many
    {
        i=1
        t=
        while [ $i -le 2000 ]; do t="$t t$i"; i=`expr $i + 1`; done
        echo "T =$t"
        echo 'all: $(T)'
        echo '$(T): ;'
        echo '$(info targets=$(words $(T)))'
    } > Makefile
    mk
    rc "2000 targets with no recipes (the file hash table)" 0
    same "all counted" "`sed 1q o`" "targets=2000"
    w e-long
    s=0123456789
    i=0
    while [ $i -lt 5 ]; do s=$s$s; i=`expr $i + 1`; done   # 320 characters
    mf Makefile <<EOF
all:
>@echo $s
EOF
    mk
    rc "a recipe line of 320 characters" 0
    co=`cat o`
    cl=`length "$co"`
    same "and the output is 320 characters" "$cl" "320"

    if [ $QUICK = 1 ]; then
        echo "== (QUICK=1: the sweeps are skipped)"
    else
        # --- stack: how many words can $(filter) take?  (struct a_word is alloca'd once per word)
        w e-stack
        {
            echo "W := a b"
            i=0
            while [ $i -lt 17 ]; do echo 'W := $(W) $(W)'; i=`expr $i + 1`; done
        } > base.mk
        lastok=0; firstbad=0
        for n in 250 500 1000 2000 3000 4000 6000 8000 12000 16000 24000 32000 48000 64000 96000 128000; do
            { cat base.mk; echo "T := \$(wordlist 1,$n,\$(W))"; echo '$(info n=$(words $(filter a,$(T))))'; echo 'all: ; @:'; } > sw.mk
            mkt 120 -f sw.mk
            half=`expr $n / 2`
            if [ $HUNG = 0 ] && [ $RC = 0 ] && [ "`cat o`" = "n=$half" ]; then
                lastok=$n
            else
                firstbad=$n
                bstat="exit status $RC"
                if [ $HUNG = 1 ]; then bstat="hung"; fi
                break
            fi
        done
        if [ $lastok -ge 500 ]; then ok "\$(filter) over 500 words"; else bad "\$(filter) over 500 words (stack too small for that?)"; showerr; fi
        if [ $firstbad = 0 ]; then
            probe "stack: \$(filter) handled 128000 words (alloca of 128000 x struct a_word; no limit reached)"
        else
            probe "stack: \$(filter) handled $lastok words, failed at $firstbad ($bstat).  Stack used is about 36 (libc alloca) or 20 (builtin) bytes per word"
        fi

        # --- stack: how deep a chain of pattern rules?
        lastok=0; firstbad=0
        for n in 30 60 120 240 480; do
            w d-ch$n
            echo seed > x.s0
            i=1
            while [ $i -le $n ]; do
                p=`expr $i - 1`
                echo "%.s$i: %.s$p"
                echo ">@cp \$< \$@"
                i=`expr $i + 1`
            done | mf Makefile
            mkt 120 x.s$n
            if [ $HUNG = 0 ] && [ $RC = 0 ] && cmp x.s0 x.s$n > /dev/null 2>&1; then
                lastok=$n
            else
                firstbad=$n
                bstat="exit status $RC"
                if [ $HUNG = 1 ]; then bstat="hung"; fi
                break
            fi
        done
        if [ $lastok -ge 30 ]; then ok "a chain of 30 pattern rules"; else bad "a chain of 30 pattern rules"; showerr; fi
        if [ $firstbad = 0 ]; then
            probe "stack: pattern-rule chain of 480 built (no limit reached)"
        else
            probe "stack: pattern-rule chain of $lastok built, failed at $firstbad ($bstat)"
        fi

        # --- heap: a variable of 262144 words
        w e-heap2
        {
            echo "W := a b"
            i=0
            while [ $i -lt 17 ]; do echo 'W := $(W) $(W)'; i=`expr $i + 1`; done
            echo '$(info words=$(words $(W)))'
            echo 'all: ; @:'
        } > Makefile
        mkt 120
        if [ $HUNG = 0 ] && [ $RC = 0 ] && [ "`cat o`" = "words=262144" ]; then
            probe "heap: a variable of 262144 words (about 0.5 MB, doubled 17 times): ok"
        else
            probe "heap: a variable of 262144 words FAILED (exit status $RC, hung=$HUNG): `sed 1q e`"
        fi

        # --- long recipe lines
        w e-longl
        lastok=0
        longbad=0
        s=0123456789
        len=10
        for k in 1 2 3 4 5 6 7 8; do
            s=$s$s
            len=`expr $len + $len`
            mf Makefile <<EOF
all:
>@echo $s
EOF
            mkt 60
            co=`cat o`
            cl=`length "$co"`
            if [ $HUNG = 0 ] && [ $RC = 0 ] && [ "$cl" = "$len" ]; then lastok=$len; else longbad=$len; break; fi
        done
        if [ $longbad = 0 ]; then
            probe "long recipe lines: every length up to $lastok characters worked"
        else
            probe "long recipe lines: $lastok characters worked, $longbad did not (exit status $RC; `sed 1q e`)"
        fi
    fi

    # ------------------------------------------------------------------ F
    echo "== F. directories, wildcards, VPATH, 14-character names"
    w f-glob
    i=1
    while [ $i -le 40 ]; do
        if [ $i -lt 10 ]; then : > f0$i; else : > f$i; fi
        i=`expr $i + 1`
    done
    mf Makefile <<'EOF'
$(info all=$(words $(wildcard f*)) f1x=$(words $(wildcard f1*)) f0q=$(words $(wildcard f0?)) none=$(words $(wildcard nomatch*)) hit=$(wildcard f40))
all: ; @:
EOF
    mk
    rc "\$(wildcard)" 0
    same "40 files, 10 start f1, 9 match f0?, none match nomatch*" "`cat o`" "all=40 f1x=10 f0q=9 none=0 hit=f40"
    w f-manydirs
    i=101
    while [ $i -le 220 ]; do mkdir d$i; : > d$i/x; i=`expr $i + 1`; done
    mf Makefile <<'EOF'
$(info dirs=$(words $(wildcard d*)) files=$(words $(wildcard d*/x)))
all: ; @:
EOF
    mk
    rc "120 directories read with \$(wildcard) (opendir/readdir/closedir x 120)" 0
    same "all found, no 'Too many open files'" "`cat o`" "dirs=120 files=120"
    hasnt "no fd exhaustion message" e 'Too many open files'
    w f-vpath
    mkdir src
    echo data > src/a.in
    mf Makefile <<'EOF'
vpath %.in src
a.out: a.in
>cp $< $@
EOF
    mk
    rc "vpath" 0
    has "the prerequisite was found in src/" o 'src/a\.in'
    samefile "and was copied" src/a.in a.out
    rm -f a.out
    mf Makefile <<'EOF'
VPATH = src
a.out: a.in
>cp $< $@
EOF
    mk
    rc "VPATH" 0
    samefile "VPATH finds it too" src/a.in a.out
    w f-names
    : > abcdefghij.in
    mf Makefile <<'EOF'
%.out: %.in
>cp $< $@
EOF
    mk abcdefghij.out
    rc "a 10-character stem (names 13 and 14 characters) is fine" 0
    if [ -f abcdefghij.out ]; then ok "and the 14-character target exists"; else bad "and the 14-character target exists"; fi
    : > abcdefghijklmnopqrstuvwxyz0123
    nm=`ls | sed -n '/^abcdefghijklm/p'`
    nl=`length "$nm"`
    probe "file system: a 30-character name is kept to $nl characters ($nm)"
    : > longstemname_xyz.c
    mf Makefile <<'EOF'
.SUFFIXES: .c .o
.c.o:
>cp $< $@
EOF
    mk longstemname_xyz.o
    if [ $HUNG = 1 ]; then ob="HUNG"
    elif [ $RC = 0 ] && grep 'Nothing to be done' o > /dev/null 2>&1; then ob="SILENT SKIP (exit 0, 'Nothing to be done', no object built)"
    elif [ $RC = 0 ]; then ob="BUILT (exit 0)"
    else ob="LOUD (exit $RC: `sed 1q e`)"; fi
    probe "16-character stem, .c to .o by suffix rule: $ob   (README: LOUD on a 14-character file system)"

    # ------------------------------------------------------------------ G
    echo "== G. archive members: lib.a(member)"
    ng=0
    prevar=
    for arp in /bin/ar /usr/bin/ar /usr/gnu/bin/ar /usr/local/bin/ar; do
        if [ ! -x $arp ]; then continue; fi
        if [ -n "$prevar" ] && cmp $arp $prevar > /dev/null 2>&1; then continue; fi
        prevar=$arp
        ng=`expr $ng + 1`
        w g-ar$ng
        echo one > f1.o
        echo two > f2.o
        mf Makefile <<'EOF'
lib.a: lib.a(f1.o) lib.a(f2.o)
lib.a(f1.o): f1.o
>$(AR) rc lib.a f1.o
>echo ran >> log
lib.a(f2.o): f2.o
>$(AR) rc lib.a f2.o
>echo ran >> log
EOF
        mk AR=$arp
        if [ $RC = 0 ] && [ -f lib.a ]; then
            magic=`od -b lib.a | sed 1q | sed 's/^[0-9]* *//'`
            case "$magic" in
            135\ 377*) fmt=mwc ;;
            041\ 074*) fmt=gnu ;;
            *)         fmt=other ;;
            esac
            ok "$arp: make + ar built lib.a (format: $fmt)"
            runs1=`lines log`
            sleep 1
            mk AR=$arp
            runs2=`lines log`
            if [ "$runs2" = "$runs1" ]; then again=yes; else again=no; fi
            case $fmt in
            mwc)
                same "$arp (MWC format): the second run finds both members up to date" "$again" "yes"
                ;;
            *)
                probe "$arp (format $fmt): second run up to date? $again   (by arscan.c this make reads MWC-format archives only, so 'no' is expected for a gnu-format archive)"
                ;;
            esac
        else
            bad "$arp: make + ar did not build lib.a (exit status $RC)"
            showerr
        fi
    done
    if [ $ng = 0 ]; then probe "no ar found (looked for /bin/ar /usr/bin/ar /usr/gnu/bin/ar /usr/local/bin/ar)"; fi

    # ------------------------------------------------------------------ H
    echo "== H. environment, re-exec, signals, MAKEFLAGS, load"
    w h-env
    mf Makefile <<'EOF'
all:
>@echo "$(FOO)/$$FOO/$$EXP/$$NOEXP"
export EXP = yes
NOEXP = no
unexport NOEXP
EOF
    run 60 sh -c "FOO=envval; export FOO; NOEXP=fromenv; export NOEXP; exec $MK"
    rc "environment variables" 0
    same "an environment variable is seen as a make variable and passed on; unexport hides it" "`cat o`" "envval/envval/yes/"
    mf Makefile <<'EOF'
FOO = mk
all:
>@echo "$(FOO)/$$FOO"
EOF
    run 60 sh -c "FOO=envval; export FOO; exec $MK"
    same "the makefile overrides the environment" "`cat o`" "mk/mk"
    run 60 sh -c "FOO=envval; export FOO; exec $MK -e"
    same "-e lets the environment win" "`cat o`" "envval/envval"

    w h-restart
    mf Makefile <<'EOF'
all:
>@echo "GEN=$(GEN) restarts=$(MAKE_RESTARTS)"
include gen.mk
gen.mk:
>echo 'GEN = 1' > gen.mk
EOF
    mk
    rc "a makefile that has to be remade (make re-executes itself)" 0
    has "restarted once and read the new file" o 'GEN=1 restarts=1'
    rm -f gen.mk
    run 60 sh -c "PATH=$MKDIR:\$PATH; exec $PROG"
    rc "the same, started by bare name through PATH (re-exec via the PATH search)" 0
    has "restarted once" o 'GEN=1 restarts=1'

    w h-term
    mf Makefile <<'EOF'
t:
>@echo partial > t; sleep 20
EOF
    "$MK" < /dev/null > o 2> e &
    tp=$!
    watch $tp 45
    n=0
    while [ ! -f t ] && [ $n -lt 15 ]; do sleep 1; n=`expr $n + 1`; done
    sleep 1
    kill -TERM $tp
    wait $tp
    RC=$?
    : > $T/fin.$tp
    HUNG=0
    if [ -f $T/hung.$tp ]; then HUNG=1; fi
    if [ $HUNG = 1 ]; then bad "SIGTERM ends make (it did not; the watchdog killed it)"
    elif [ ! -f t ]; then ok "SIGTERM: make stops and deletes the target it was building"
    else bad "SIGTERM: make stops and deletes the target it was building (t is still there)"; showerr; fi
    probe "SIGTERM: make's exit status was $RC (143 = killed by the signal after cleaning up)"

    w h-db
    mf Makefile <<'EOF'
all: ; @:
EOF
    mk -p
    rc "-p prints the database" 0
    has "the database header" o '^# GNU Make 3'
    has "hash statistics have real numbers (%.0f)" o 'Load=[0-9][0-9]*/[0-9][0-9]*=[0-9][0-9]*%'
    has "CURDIR is in the database" o 'CURDIR := '
    mk -d
    rc "-d prints debug output" 0
    has "-d shows it reading the makefile" o 'Reading makefile'

    bashx=`firstexe /usr/local/bin/bash /usr/gnu/bin/bash /bin/bash`
    if [ -n "$bashx" ]; then
        w h-bash
        mf Makefile <<'EOF'
all:
>@echo "shell=$$BASH_VERSION"
EOF
        mk SHELL=$bashx
        rc "SHELL=$bashx" 0
        hasnt "recipes ran under bash" o 'shell=$'
    else
        probe "no bash found for the SHELL= test"
    fi

    w h-mwc
    if [ -x $MWCMAKE ]; then
        mf Makefile <<'EOF'
all:
>@$(MWCMAKE) -f sub.mk
EOF
        mf sub.mk <<'EOF'
all:
>@echo mwc-ran
EOF
        mk X=1 MWCMAKE=$MWCMAKE
        if [ $HUNG = 1 ]; then r1="HUNG"; else r1="exit $RC: `sed 1q o`${TAB}`sed 1q e`"; fi
        probe "MWC make ($MWCMAKE) called from a recipe with a command-line variable (MAKEFLAGS=' -- X=1' is exported): $r1   (README: usage message, exit 1)"
        mf Makefile <<'EOF'
all:
>@MAKEFLAGS= MFLAGS= $(MWCMAKE) -f sub.mk
EOF
        mk X=1 MWCMAKE=$MWCMAKE
        if [ $HUNG = 0 ] && [ $RC = 0 ] && [ "`cat o`" = "mwc-ran" ]; then ok "MWC make works from a recipe once MAKEFLAGS= MFLAGS= are cleared"; else bad "MWC make works from a recipe once MAKEFLAGS= MFLAGS= are cleared (exit $RC)"; showout; showerr; fi
    else
        probe "no MWC make at $MWCMAKE; the MAKEFLAGS trap was not tested"
    fi

    w h-load
    mf Makefile <<'EOF'
all: a b
a b:
>@echo $@ > $@.done
EOF
    mkt 60 -j2 -l 1
    if [ $HUNG = 1 ]; then ld="HUNG"; else ld="exit $RC; stderr: `sed 1q e`"; fi
    probe "-l 1 (load limit; make has no load-average source on Coherent): $ld"

    if [ $QUICK != 1 ]; then
        w h-jobsrv
        mkdir s1 s2 s3
        mf sub.mk <<'EOF'
all: p q
p q:
>@sleep 1; echo $@ > $@.done
EOF
        mf Makefile <<'EOF'
.PHONY: s1 s2 s3
all: s1 s2 s3
s1 s2 s3:
>@$(MAKE) -C $@ -f ../sub.mk
EOF
        mkt 90 -j3
        if [ $HUNG = 1 ]; then jb="HUNG (killed after 90 s)"; else jb="exit $RC, `ls s1 s2 s3 | grep -c '\.done'` of 6 files built; first stderr line: `sed 1q e`"; fi
        probe "-j3 with three sub-makes (the jobserver pipe): $jb"
    fi
}

# ---------------------------------------------------------------------- main
LIST=
for a in $MAKES; do
    r=`resolve $a`
    if [ ! -f $r ] || [ ! -x $r ]; then
        echo "gmk-smoke.sh: $r is not an executable file."
        echo "Name the make to test:   bash gmk-smoke.sh /path/to/make"
        exit 2
    fi
    LIST="$LIST $r"
done

mkdir $T || exit 1
trap 'cd /; rm -rf $T' 0 2 15
cd $T || exit 1

echo "gmk-smoke.sh: `date`"
echo "makes to test:$LIST"
N=0
for MK in $LIST; do
    N=`expr $N + 1`
    TAG=$MK
    suite
    echo "== [$TAG] $PASS passed, $FAIL failed ($NPROBE probes)"
    TP=`expr $TP + $PASS`
    TF=`expr $TF + $FAIL`
    cd $T
done
echo
echo "== all: $TP passed, $TF failed"
cd /
if [ $TF -gt 0 ]; then exit 1; fi
exit 0
