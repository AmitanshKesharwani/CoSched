CLANG   ?= clang
BPFTOOL ?= bpftool
CC      ?= gcc

# Path to the sched_ext (scx) scheduler include directory.
# Override on the command line if your clone is elsewhere:
#   make SCX_PATH=/path/to/scx/scheds/include
SCX_PATH ?= $(HOME)/scx/scheds/include

BPF_FLAGS = \
	-g -O2 \
	-target bpf \
	-D__TARGET_ARCH_x86 \
	-Wall \
	-Wno-unused-value \
	-I$(CURDIR) \
	-I$(SCX_PATH) \
	-I/usr/include/bpf

CFLAGS = \
	-g -O2 \
	-Wall \
	-I$(CURDIR) \
	-I$(SCX_PATH) \
	-I$(SCX_PATH)/.. \
	-I/usr/include/bpf

# Libraries required by the userspace loader.
# -lzstd is needed on kernels that compress BTF sections with zstd.
LDLIBS = -lbpf -lelf -lz -lzstd

.PHONY: all clean bench

all: cosched

# ── vmlinux.h ────────────────────────────────────────────────────────────────
# Regenerate only when the running kernel's BTF changes (i.e. after a reboot
# into a new kernel).  Delete vmlinux.h manually to force regeneration.
vmlinux.h:
	$(BPFTOOL) btf dump file /sys/kernel/btf/vmlinux format c > $@

# ── BPF object ───────────────────────────────────────────────────────────────
cosched.bpf.o: cosched.bpf.c vmlinux.h cosched.h
	$(CLANG) $(BPF_FLAGS) -c $< -o $@

# ── BPF skeleton ─────────────────────────────────────────────────────────────
cosched.skel.h: cosched.bpf.o
	$(BPFTOOL) gen skeleton $< name cosched_bpf > $@

# ── Userspace loader ─────────────────────────────────────────────────────────
cosched: cosched.c cosched.skel.h cosched.h
	$(CC) $(CFLAGS) $< -o $@ $(LDLIBS)

# ── Benchmark helper ─────────────────────────────────────────────────────────
bench: benchmarks/shared_array
	@echo "Benchmark binary ready: benchmarks/shared_array"

benchmarks/shared_array: benchmarks/shared_array.c
	$(CC) -g -O2 -Wall -pthread $< -o $@

# ── Clean ─────────────────────────────────────────────────────────────────────
clean:
	rm -f cosched cosched.bpf.o cosched.skel.h vmlinux.h
	rm -f benchmarks/shared_array
