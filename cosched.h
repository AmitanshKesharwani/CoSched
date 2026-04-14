#ifndef COSCHED_H
#define COSCHED_H

#define COSCHED_VERSION        1
#define MAX_CPUS               512

/*
 * Number of CPUs sharing an LLC domain.
 * Set to 2 to match a VMware setup where 2 CPUs are visible on NUMA node 0.
 * Adjust to 4, 8, etc. for physical machines with larger LLC domains.
 */
#define LLC_DOMAIN_SIZE        2

/*
 * Maximum vruntime lag (in nanoseconds) before a task is considered
 * significantly behind and gets priority placement.
 */
#define VRUNTIME_THRESHOLD_NS  5000000ULL

/*
 * SCX constants — hardcoded from kernel BTF (scx_public_consts and
 * scx_dsq_id_flags enums).  These bypass the broken ksym-based
 * const-volatile mechanism used by the scx build system, which
 * requires SCX_ENUM_INIT() and the full compat build infrastructure.
 *
 * Values verified against kernel 6.17 BTF:
 *   bpftool btf dump file /sys/kernel/btf/vmlinux | grep -A5 scx_public_consts
 *   bpftool btf dump file /sys/kernel/btf/vmlinux | grep -A10 scx_dsq_id_flags
 */
#define COSCHED_SCX_DSQ_GLOBAL   0x8000000000000001ULL
#define COSCHED_SCX_SLICE_DFL    20000000ULL   /* 20 ms in nanoseconds */

#endif /* COSCHED_H */
