// cosched.c — loads and attaches the CoSched BPF scheduler
//
// Build:  make
// Run:    sudo ./cosched
// Stop:   Ctrl-C  (restores CFS automatically)

#include <stdio.h>
#include <stdarg.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

/*
 * scx/common.h defines u8…u64, s8…s64 and SCX_BUG_ON.
 * It must come before any other scx header and before cosched.skel.h.
 */
#include <scx/common.h>

#include <bpf/libbpf.h>
#include <bpf/btf.h>

/*
 * compat.h  — __COMPAT_read_enum, __COMPAT_load_vmlinux_btf
 * enums.h   — SCX_ENUM_SET, SCX_ENUM_INIT
 *
 * SCX_ENUM_INIT(skel) reads every SCX enum value (SCX_DSQ_GLOBAL,
 * SCX_SLICE_DFL, …) from the running kernel's BTF and writes them
 * into the skeleton's rodata section before the BPF programs are
 * loaded.  Without this call those constants default to 0, which
 * causes "non-existent DSQ 0x0" runtime errors.
 */
#include <scx/compat.h>
#include <scx/enums.h>

#include "cosched.h"
#include "cosched.skel.h"

static volatile bool exiting = false;

static void handle_sigint(int sig)
{
	(void)sig;
	exiting = true;
}

/*
 * libbpf print callback — forward INFO/WARN messages to stderr.
 */
static int libbpf_print_fn(enum libbpf_print_level level,
			   const char *format, va_list args)
{
	if (level == LIBBPF_DEBUG)
		return 0;
	return vfprintf(stderr, format, args);
}

int main(int argc, char **argv)
{
	struct cosched_bpf *skel = NULL;
	int err = 0;

	(void)argc;
	(void)argv;

	libbpf_set_print(libbpf_print_fn);

	signal(SIGINT,  handle_sigint);
	signal(SIGTERM, handle_sigint);

	/* ── Step 1: open (allocates skeleton, does NOT load) ── */
	skel = cosched_bpf__open();
	if (!skel) {
		fprintf(stderr, "Failed to open BPF skeleton\n");
		return 1;
	}

	/*
	 * ── Step 2: populate SCX enum constants from kernel BTF ──
	 *
	 * Patches the skeleton's rodata with the real runtime values of
	 * SCX_DSQ_GLOBAL, SCX_SLICE_DFL, SCX_SLICE_INF, etc.
	 * Must happen after open() and before load().
	 */
	SCX_ENUM_INIT(skel);

	/*
	 * ── Step 3: set nr_cpus from the real CPU count ──
	 *
	 * The BPF program uses nr_cpus to bound its LLC-domain loops.
	 * sysconf(_SC_NPROCESSORS_CONF) returns the number of configured
	 * CPUs, matching the kernel's nr_cpu_ids.
	 */
	{
		long n = sysconf(_SC_NPROCESSORS_CONF);
		if (n > 0 && n <= MAX_CPUS)
			skel->data->nr_cpus = (u32)n;
	}

	/* ── Step 4: load and verify BPF programs ── */
	err = cosched_bpf__load(skel);
	if (err) {
		fprintf(stderr, "Failed to load BPF skeleton: %d\n", err);
		goto cleanup;
	}

	/* ── Step 5: attach — replaces CFS with CoSched ── */
	/*
	 * Do NOT use cosched_bpf__attach() — it tries to auto-attach all
	 * maps and fails with -EBUSY if a previous instance left a stale
	 * struct_ops link.  Attach the struct_ops map explicitly instead.
	 */
	{
		struct bpf_link *link;
		link = bpf_map__attach_struct_ops(skel->maps.cosched_ops);
		if (!link) {
			err = -errno;
			fprintf(stderr, "Failed to attach cosched_ops: %d (%s)\n",
				err, strerror(errno));
			goto cleanup;
		}
		/* link is kept alive until cosched_bpf__destroy() via the skeleton */
		skel->links.cosched_ops = link;
	}

	printf("CoSched v%d running. Press Ctrl-C to stop and restore CFS.\n",
	       COSCHED_VERSION);

	while (!exiting)
		sleep(1);

	printf("\nStopping CoSched, restoring CFS...\n");

cleanup:
	if (skel)
		cosched_bpf__destroy(skel);
	return err ? 1 : 0;
}
