"""Chart for slide 8: outcome for each engine against the three ground-truth flaws.

Each engine is scored on the same three items, and every bar sums to three:

  reported  - the engine produced a finding for the flaw
  observed  - its own traffic contained the evidence, but it never reported it
  missed    - it never reached the flaw at all

The split matters because "0 of 3" hides two different failures: an engine that
saw the evidence and discarded it (AI agent) and an engine that never got there.
Numbers come from tools/out/AI-AGENT-REPORT.md (5 requests, 0 reported, 1
confirmed from its own responses), tools/out/PENTEST-REPORT.md (3 findings) and
tools/out/shannon/ (analysis on all three, no consolidated report).
"""
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

BG = "#0B1220"
CYAN = "#38BDF8"
AMBER = "#FBBF24"
DIM = "#3A4A63"
MUTED = "#93A4BF"
TEXT = "#E8EEF7"

engines = ["Manual\nreview", "Scripted\nsuite\n12 checks", "AI agent\n5 requests", "Shannon\n42 min"]
reported = [3, 3, 0, 0]
observed = [0, 0, 1, 3]
missed = [0, 0, 2, 0]

x = np.arange(len(engines))
w = 0.52

fig, ax = plt.subplots(figsize=(6.2, 3.5), dpi=300)
fig.patch.set_facecolor(BG)
ax.set_facecolor(BG)

b1 = ax.bar(x, reported, w, label="Reported as a finding", color=CYAN, zorder=3)
b2 = ax.bar(x, observed, w, bottom=reported, label="Observed, never reported", color=AMBER, zorder=3)
b3 = ax.bar(x, missed, w, bottom=np.array(reported) + np.array(observed),
            label="Never reached", color=DIM, zorder=3)

# Label the segment that carries the story, and keep zero segments unlabelled so
# the chart does not imply an outcome that did not happen. bottoms tracks the
# stacking position for each bar as the series are drawn.
bottoms = np.zeros(len(engines))
for series in (reported, observed, missed):
    for i, value in enumerate(series):
        if value > 0:
            ax.text(x[i], bottoms[i] + value / 2, f"{int(value)}",
                    ha="center", va="center", fontsize=10.5, color=BG, fontweight="bold")
    bottoms = bottoms + np.array(series)

ax.set_ylabel("Ground-truth flaws (of 3)", fontsize=9, color=MUTED)
ax.set_xticks(x)
ax.set_xticklabels(engines, fontsize=8.2, color=TEXT)
ax.set_ylim(0, 3.25)
ax.set_yticks([0, 1, 2, 3])
ax.tick_params(axis="y", colors=MUTED, labelsize=8)
ax.tick_params(axis="x", length=0)

for spine in ("top", "right", "left"):
    ax.spines[spine].set_visible(False)
ax.spines["bottom"].set_color("#2A3F5F")

ax.grid(axis="y", color="#1E3050", linewidth=0.8, zorder=0)
ax.set_axisbelow(True)

leg = ax.legend(frameon=False, fontsize=7.6, loc="upper center",
                bbox_to_anchor=(0.5, -0.30), ncol=3, handlelength=1.1, columnspacing=1.0)
for t in leg.get_texts():
    t.set_color(MUTED)

ax.set_title("Every flaw was reachable. The agent saw one and reported none.",
             fontsize=9.5, color=TEXT, loc="left", pad=10)

fig.tight_layout(pad=0.35)
fig.savefig("fig-results.png", facecolor=BG, bbox_inches="tight")
print("written fig-results.png")
