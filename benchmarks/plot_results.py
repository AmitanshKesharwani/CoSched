#!/usr/bin/env python3
"""
plot_results.py — analysis and figures for the CoSched paper.

Reads baseline_results.csv and cosched_results.csv from the same
directory and produces four figures plus a printed summary table.

Metrics available in our CSVs:
  ctx_switches   — context switches during the 30-s run
  cpu_migrations — cross-CPU task migrations during the run
  page_faults    — page faults during the run

Usage:
    python3 plot_results.py
Output:
    figures/fig_ctx_switches.png
    figures/fig_cpu_migrations.png
    figures/fig_page_faults.png
    figures/fig_migration_reduction.png
    (summary table printed to stdout)
"""

import csv
import os
import sys
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

# ── Paths ─────────────────────────────────────────────────────────────────────
SCRIPT_DIR  = os.path.dirname(os.path.abspath(__file__))
BASE_CSV    = os.path.join(SCRIPT_DIR, 'baseline_results.csv')
COSCHED_CSV = os.path.join(SCRIPT_DIR, 'cosched_results.csv')
FIG_DIR     = os.path.join(SCRIPT_DIR, 'figures')
os.makedirs(FIG_DIR, exist_ok=True)

THREADS_LIST = [2, 4, 8, 16]
CFS_COLOR    = '#4A6FA5'
SCX_COLOR    = '#27AE60'

# ── Data loader ───────────────────────────────────────────────────────────────
def load_csv(path):
    """
    Returns a dict:  metric -> { threads -> [values] }
    Metrics: ctx_switches, cpu_migrations, page_faults
    """
    if not os.path.exists(path):
        print(f'ERROR: file not found: {path}')
        sys.exit(1)

    data = {m: {} for m in ('ctx_switches', 'cpu_migrations', 'page_faults')}
    with open(path) as f:
        for row in csv.DictReader(f):
            t = int(row['threads'])
            for m in data:
                data[m].setdefault(t, []).append(float(row[m]))

    # Validate completeness
    for m in data:
        for t in THREADS_LIST:
            if t not in data[m] or len(data[m][t]) == 0:
                print(f'ERROR: {path} missing data for threads={t}, metric={m}')
                sys.exit(1)
    return data

base = load_csv(BASE_CSV)
cs   = load_csv(COSCHED_CSV)

# ── Helpers ───────────────────────────────────────────────────────────────────
def means_stds(data, metric):
    m = [np.mean(data[metric][t]) for t in THREADS_LIST]
    s = [np.std( data[metric][t]) for t in THREADS_LIST]
    return np.array(m), np.array(s)

def grouped_bar(ax, bm, be, cm, ce, ylabel, title):
    x = np.arange(len(THREADS_LIST))
    w = 0.35
    ax.bar(x - w/2, bm, w, yerr=be, label='CFS (baseline)',
           capsize=4, color=CFS_COLOR, alpha=0.9)
    ax.bar(x + w/2, cm, w, yerr=ce, label='CoSched',
           capsize=4, color=SCX_COLOR, alpha=0.9)
    ax.set_xlabel('Number of threads', fontsize=12)
    ax.set_ylabel(ylabel, fontsize=12)
    ax.set_title(title, fontsize=13, fontweight='bold')
    ax.set_xticks(x)
    ax.set_xticklabels([str(t) for t in THREADS_LIST])
    ax.legend(fontsize=11)
    ax.grid(axis='y', alpha=0.3)

    # Annotate reduction % on each CoSched bar
    for i in range(len(THREADS_LIST)):
        if bm[i] > 0:
            pct = (bm[i] - cm[i]) / bm[i] * 100
            sign = '-' if pct >= 0 else '+'
            ax.text(x[i] + w/2, cm[i] + be[i] * 0.5 + max(bm) * 0.01,
                    f'{sign}{abs(pct):.0f}%',
                    ha='center', va='bottom', fontsize=8, color='#1a5c38')

# ── Figure 1: Context switches ────────────────────────────────────────────────
bm, be = means_stds(base, 'ctx_switches')
cm, ce = means_stds(cs,   'ctx_switches')

fig, ax = plt.subplots(figsize=(8, 5))
grouped_bar(ax, bm, be, cm, ce,
            'Context switches (30 s run)',
            'Context Switches: CFS vs CoSched')
plt.tight_layout()
out = os.path.join(FIG_DIR, 'fig_ctx_switches.png')
plt.savefig(out, dpi=150)
print(f'Saved: {out}')
plt.close()

# ── Figure 2: CPU migrations ──────────────────────────────────────────────────
bm2, be2 = means_stds(base, 'cpu_migrations')
cm2, ce2 = means_stds(cs,   'cpu_migrations')

fig, ax = plt.subplots(figsize=(8, 5))
grouped_bar(ax, bm2, be2, cm2, ce2,
            'CPU migrations (30 s run)',
            'CPU Migrations: CFS vs CoSched')
plt.tight_layout()
out = os.path.join(FIG_DIR, 'fig_cpu_migrations.png')
plt.savefig(out, dpi=150)
print(f'Saved: {out}')
plt.close()

# ── Figure 3: Page faults ─────────────────────────────────────────────────────
bm3, be3 = means_stds(base, 'page_faults')
cm3, ce3 = means_stds(cs,   'page_faults')

fig, ax = plt.subplots(figsize=(8, 5))
grouped_bar(ax, bm3, be3, cm3, ce3,
            'Page faults (30 s run)',
            'Page Faults: CFS vs CoSched')
plt.tight_layout()
out = os.path.join(FIG_DIR, 'fig_page_faults.png')
plt.savefig(out, dpi=150)
print(f'Saved: {out}')
plt.close()

# ── Figure 4: Migration reduction scalability ─────────────────────────────────
# Shows how much CoSched reduces CPU migrations vs CFS as thread count grows.
# Negative = CoSched has MORE migrations (worse); positive = fewer (better).
reduction_pct = [(bm2[i] - cm2[i]) / bm2[i] * 100
                 for i in range(len(THREADS_LIST))]

fig, ax = plt.subplots(figsize=(8, 5))
x_labels = [str(t) for t in THREADS_LIST]
bars = ax.bar(x_labels, reduction_pct, color=[
    SCX_COLOR if v >= 0 else '#E74C3C' for v in reduction_pct
], alpha=0.9, edgecolor='white')
ax.axhline(0, color='gray', linestyle='--', linewidth=1)
for bar, val in zip(bars, reduction_pct):
    ax.text(bar.get_x() + bar.get_width() / 2,
            val + (1 if val >= 0 else -3),
            f'{val:.1f}%', ha='center', va='bottom', fontsize=10,
            fontweight='bold')
ax.set_xlabel('Number of threads', fontsize=12)
ax.set_ylabel('CPU migration reduction vs CFS (%)', fontsize=12)
ax.set_title('CoSched: CPU Migration Reduction Scalability', fontsize=13,
             fontweight='bold')
ax.grid(axis='y', alpha=0.3)
plt.tight_layout()
out = os.path.join(FIG_DIR, 'fig_migration_reduction.png')
plt.savefig(out, dpi=150)
print(f'Saved: {out}')
plt.close()

# ── Figure 5: Context switch reduction scalability ────────────────────────────
ctx_reduction_pct = [(bm[i] - cm[i]) / bm[i] * 100
                     for i in range(len(THREADS_LIST))]

fig, ax = plt.subplots(figsize=(8, 5))
ax.plot(x_labels, ctx_reduction_pct, 'o-',
        color=SCX_COLOR, linewidth=2.5, markersize=9, label='CoSched improvement')
ax.axhline(0, color='gray', linestyle='--', linewidth=1)
ax.fill_between(x_labels, ctx_reduction_pct, 0,
                alpha=0.15, color=SCX_COLOR)
for i, val in enumerate(ctx_reduction_pct):
    ax.annotate(f'{val:.1f}%', (x_labels[i], val),
                textcoords='offset points', xytext=(0, 8),
                ha='center', fontsize=10, fontweight='bold')
ax.set_xlabel('Number of threads', fontsize=12)
ax.set_ylabel('Context switch reduction vs CFS (%)', fontsize=12)
ax.set_title('CoSched: Context Switch Reduction Scalability', fontsize=13,
             fontweight='bold')
ax.legend(fontsize=11)
ax.grid(alpha=0.3)
plt.tight_layout()
out = os.path.join(FIG_DIR, 'fig_ctx_reduction.png')
plt.savefig(out, dpi=150)
print(f'Saved: {out}')
plt.close()

# ── Summary table ─────────────────────────────────────────────────────────────
print()
print('=' * 85)
print(f'{"Threads":>8} | {"CFS ctx_sw":>12} | {"SCX ctx_sw":>12} | '
      f'{"ctx_sw↓%":>9} | {"CFS migr":>10} | {"SCX migr":>10} | {"migr↓%":>8}')
print('-' * 85)
for i, t in enumerate(THREADS_LIST):
    ctx_r = (bm[i]  - cm[i])  / bm[i]  * 100 if bm[i]  > 0 else 0
    mig_r = (bm2[i] - cm2[i]) / bm2[i] * 100 if bm2[i] > 0 else 0
    print(f'{t:>8} | {bm[i]:>12.0f} | {cm[i]:>12.0f} | '
          f'{ctx_r:>8.1f}% | {bm2[i]:>10.0f} | {cm2[i]:>10.0f} | {mig_r:>7.1f}%')
print('=' * 85)
print()
print('Key findings:')
avg_ctx = np.mean([(bm[i] - cm[i]) / bm[i] * 100 for i in range(len(THREADS_LIST))])
avg_mig = np.mean([(bm2[i] - cm2[i]) / bm2[i] * 100 for i in range(len(THREADS_LIST))])
print(f'  Average context switch reduction : {avg_ctx:+.1f}%')
print(f'  Average CPU migration reduction  : {avg_mig:+.1f}%')
print(f'  Page faults (CFS avg)            : {np.mean([np.mean(base["page_faults"][t]) for t in THREADS_LIST]):.0f}')
print(f'  Page faults (CoSched avg)        : {np.mean([np.mean(cs["page_faults"][t])   for t in THREADS_LIST]):.0f}')
print()
print(f'Figures saved to: {FIG_DIR}/')
