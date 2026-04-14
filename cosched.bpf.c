// cosched.bpf.c — Cache-collocated BPF scheduler using sched_ext
//
// Strategy: prefer placing a task on a CPU in the same LLC domain as its
// previous CPU, and further prefer CPUs already running the same mm_struct
// (i.e. threads of the same process) to maximise LLC reuse.
//
// NOTE: We do NOT use the scx ksym-based enum constants (SCX_DSQ_GLOBAL,
// SCX_SLICE_DFL, etc.) because those rely on the full scx compat build
// system (SCX_ENUM_INIT) to patch them from kernel BTF at load time.
// In a standalone build they default to 0, causing runtime errors.
// Instead we use the hardcoded values from cosched.h, verified against
// the running kernel's BTF.

#include "vmlinux.h"
#include <scx/common.bpf.h>
#include "cosched.h"

char _license[] SEC("license") = "GPL";

/*
 * nr_cpus: number of CPUs on this system.
 * Written by the userspace loader via skel->data->nr_cpus before attach.
 * Plain (non-const) volatile → goes to .data section, not .ksyms.
 */
volatile u32 nr_cpus = MAX_CPUS;

/*
 * Per-CPU map: stores the mm_struct pointer of the task currently running
 * on each CPU.  Key is always 0 (single-entry per-CPU array).
 */
struct {
	__uint(type, BPF_MAP_TYPE_PERCPU_ARRAY);
	__uint(max_entries, 1);
	__type(key, u32);
	__type(value, u64);
} running_mm SEC(".maps");

/*
 * Return the first CPU of the LLC domain that contains @cpu.
 * With LLC_DOMAIN_SIZE == 2: domains are {0,1}, {2,3}, {4,5}, …
 * With LLC_DOMAIN_SIZE == 4: domains are {0-3}, {4-7}, …
 */
static __always_inline int get_llc_domain_start(int cpu)
{
	return (cpu / LLC_DOMAIN_SIZE) * LLC_DOMAIN_SIZE;
}

/*
 * select_cpu — choose the best CPU for task @p to wake up on.
 *
 * Priority order:
 *   1. Idle CPU in the same LLC domain as prev_cpu.
 *   2. Busy CPU in the same LLC domain already running a thread with the
 *      same mm_struct (cache-warm for shared data).
 *   3. Any idle CPU allowed by the task's cpumask.
 *   4. Kernel default selection.
 */
s32 BPF_STRUCT_OPS(cosched_select_cpu,
		   struct task_struct *p, s32 prev_cpu, u64 wake_flags)
{
	u64 p_mm = (u64)p->mm;
	u32 key = 0;
	int cpu, llc_start;
	bool found = false;

	llc_start = get_llc_domain_start(prev_cpu);

	/* Pass 1: prefer an idle CPU in the same LLC domain. */
	bpf_for(cpu, llc_start, llc_start + LLC_DOMAIN_SIZE) {
		if (cpu >= (int)nr_cpus)
			break;
		if (scx_bpf_test_and_clear_cpu_idle(cpu))
			return cpu;
	}

	/*
	 * Pass 2: prefer a CPU in the same LLC domain already running a
	 * sibling thread (same mm).  Skip kernel threads (mm == NULL).
	 */
	if (p_mm != 0) {
		bpf_for(cpu, llc_start, llc_start + LLC_DOMAIN_SIZE) {
			u64 *mm_ptr;

			if (cpu >= (int)nr_cpus)
				break;
			mm_ptr = bpf_map_lookup_percpu_elem(&running_mm,
							    &key, cpu);
			if (mm_ptr && *mm_ptr == p_mm)
				return cpu;
		}
	}

	/* Pass 3: any idle CPU the task is allowed to run on. */
	cpu = scx_bpf_pick_idle_cpu(p->cpus_ptr, 0);
	if (cpu >= 0)
		return cpu;

	/* Pass 4: fall back to the kernel's default selection. */
	return scx_bpf_select_cpu_dfl(p, prev_cpu, wake_flags, &found);
}

/*
 * enqueue — insert the task into the global DSQ with the default time slice.
 *
 * We use COSCHED_SCX_DSQ_GLOBAL and COSCHED_SCX_SLICE_DFL (hardcoded in
 * cosched.h) instead of the ksym-based SCX_DSQ_GLOBAL / SCX_SLICE_DFL
 * macros to avoid the zero-default problem in standalone builds.
 */
void BPF_STRUCT_OPS(cosched_enqueue, struct task_struct *p, u64 enq_flags)
{
	scx_bpf_dsq_insert(p, COSCHED_SCX_DSQ_GLOBAL,
			   COSCHED_SCX_SLICE_DFL, enq_flags);
}

/*
 * running — record the mm_struct of the task now executing on this CPU.
 */
void BPF_STRUCT_OPS(cosched_running, struct task_struct *p)
{
	u32 key = 0;
	u64 mm = (u64)p->mm;

	bpf_map_update_elem(&running_mm, &key, &mm, BPF_ANY);
}

/*
 * stopping — clear the per-CPU mm record when a task stops running.
 * Called for both preemption (runnable=true) and sleep (runnable=false).
 * We clear in both cases to prevent stale mm pointers causing false matches.
 */
void BPF_STRUCT_OPS(cosched_stopping, struct task_struct *p, bool runnable)
{
	u32 key = 0;
	u64 zero = 0;

	bpf_map_update_elem(&running_mm, &key, &zero, BPF_ANY);
}

/*
 * init — scheduler initialisation (sleepable context, may allocate).
 */
s32 BPF_STRUCT_OPS_SLEEPABLE(cosched_init)
{
	return 0;
}

/*
 * exit — log the exit reason to the kernel trace buffer so unexpected
 * exits are visible via `sudo cat /sys/kernel/debug/tracing/trace_pipe`.
 */
void BPF_STRUCT_OPS(cosched_exit, struct scx_exit_info *ei)
{
	bpf_printk("cosched: exit kind=%d reason=%s\n",
		   ei->kind, ei->reason);
}

/*
 * Scheduler operations table.
 *
 * SEC(".struct_ops.link") is the correct section for a standalone BPF
 * scheduler that doesn't use the SCX_OPS_DEFINE macro from compat.bpf.h.
 *
 * SCX_OPS_KEEP_BUILTIN_IDLE: preserve the kernel's built-in idle-CPU
 * tracking so scx_bpf_test_and_clear_cpu_idle() and
 * scx_bpf_pick_idle_cpu() work correctly.
 */
SEC(".struct_ops.link")
struct sched_ext_ops cosched_ops = {
	.select_cpu	= (void *)cosched_select_cpu,
	.enqueue	= (void *)cosched_enqueue,
	.running	= (void *)cosched_running,
	.stopping	= (void *)cosched_stopping,
	.init		= (void *)cosched_init,
	.exit		= (void *)cosched_exit,
	.flags		= SCX_OPS_KEEP_BUILTIN_IDLE,
	.name		= "cosched",
};
