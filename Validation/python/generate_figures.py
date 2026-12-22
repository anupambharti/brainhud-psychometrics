"""Generate the four BrainHUD manuscript figures from verified result CSVs.

Run with .venv/bin/python generate_figures.py from Validation/python.
The conceptual architecture labels follow manuscript §5.1. Cloud Run is a
planned optional extension of the current offline AuraBriefingProvider.
"""
from __future__ import annotations

import math
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.patches import FancyArrowPatch, FancyBboxPatch, Patch
from matplotlib.text import Text
import numpy as np
import pandas as pd
from scipy import stats

RESULTS = Path(__file__).resolve().parents[1] / "results"
FIGURES = RESULTS.parent / "figures"
DPI = 300
JITTER_SEED = 20261221

# Documented acquisition/simulation design constants. The summary CSVs carry
# measurements and replicate counts, but not the protocol trial/frame counts.
FRAME_INTERVALS_PER_MODE = 10_000
SUBJECTS_PER_REPLICATE = 50
DAYS_PER_REPLICATE = 42
SESSIONS_PER_DAY = 2
TRIALS_PER_SESSION = 40
ANTICIPATION_RATE = 0.05
TIMEOUT_RATE = 0.03
NOMINAL_ALPHA_PCT = 5.0

WHITE = "#FFFFFF"
INK = "#263243"
NAVY = "#1B365D"
BLUE = "#0072B2"
VERMILION = "#D55E00"
AMBER = "#E69F00"
SLATE = "#64748B"
PALE_BLUE = "#EDF5FA"
PALE_AMBER = "#FFF7E6"
LIGHT_RULE = "#D7E0E9"

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "font.size": 9,
    "font.weight": "normal",
    "mathtext.fontset": "dejavusans",
    "mathtext.default": "regular",
    "text.color": INK,
    "axes.labelcolor": INK,
    "axes.edgecolor": SLATE,
    "axes.linewidth": 0.8,
    "axes.labelsize": 9.5,
    "axes.titlesize": 10.5,
    "axes.spines.top": False,
    "axes.spines.right": False,
    "axes.axisbelow": True,
    "axes.facecolor": WHITE,
    "xtick.color": INK,
    "ytick.color": INK,
    "xtick.labelsize": 8.5,
    "ytick.labelsize": 8.5,
    "xtick.major.size": 3,
    "ytick.major.size": 3,
    "grid.color": SLATE,
    "grid.linestyle": "--",
    "grid.linewidth": 0.6,
    "grid.alpha": 0.25,
    "legend.fontsize": 8.5,
    "legend.frameon": False,
    "figure.facecolor": WHITE,
    "figure.dpi": DPI,
    "savefig.dpi": DPI,
    "savefig.facecolor": WHITE,
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
})


def read_results(name: str, required: list[str]) -> pd.DataFrame:
    frame = pd.read_csv(RESULTS / name)
    missing = set(required) - set(frame.columns)
    if missing or frame.empty or frame[required].isna().any().any():
        raise ValueError(f"Invalid {name}; missing columns={sorted(missing)} or empty values")
    numeric = frame[required].select_dtypes(include=np.number)
    if not np.isfinite(numeric.to_numpy()).all():
        raise ValueError(f"Non-finite measurements in {name}")
    return frame


def style_axis(ax, ylabel: str) -> None:
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.grid(axis="y", linestyle="--", alpha=0.25)
    ax.set_ylabel(ylabel)
    ax.tick_params(axis="x", length=0, pad=7)
    ax.tick_params(axis="y", pad=4)


def heading(fig, title: str, subtitle: str | None = None) -> None:
    fig.text(0.035, 0.965, title, ha="left", va="top",
             fontsize=13.5, fontweight="bold", color=NAVY)
    if subtitle:
        fig.text(0.035, 0.912, subtitle, ha="left", va="top",
                 fontsize=9, color=SLATE)


def panel_header(ax, letter: str, title: str, y: float = 1.065) -> None:
    ax.text(0, y, letter, transform=ax.transAxes, ha="left",
            va="bottom", fontsize=13, fontweight="bold", color=NAVY)
    ax.text(0.075, y + 0.008, title, transform=ax.transAxes, ha="left",
            va="bottom", fontsize=10.5, fontweight="bold")


def save_figure(fig, stem: str, *, pad_inches: float = 0) -> None:
    """Write a 300-dpi PNG and matching vector PDF with optional outer padding.

    Include the white canvas in the tight bounding box to retain the requested
    physical dimensions and the intentionally laid-out margins.
    """
    fig.canvas.draw()
    renderer = fig.canvas.get_renderer()
    canvas = fig.bbox
    for artist in fig.findobj(match=Text):
        if artist.get_visible() and artist.get_text():
            box = artist.get_window_extent(renderer)
            if (box.x0 < -1 or box.y0 < -1 or box.x1 > canvas.x1 + 1
                    or box.y1 > canvas.y1 + 1):
                raise RuntimeError(f"{stem}: text outside the figure: {artist.get_text()!r}")
    options = dict(dpi=DPI, facecolor=WHITE, bbox_inches="tight",
                   bbox_extra_artists=[fig.patch], pad_inches=pad_inches)
    fig.savefig(FIGURES / f"{stem}.png", **options,
                metadata={"Software": "BrainHUD generate_figures.py"})
    # Remove clock-dependent metadata so repeat exports are byte-reproducible.
    fig.savefig(FIGURES / f"{stem}.pdf", **options,
                metadata={"Creator": "BrainHUD generate_figures.py",
                          "CreationDate": None, "ModDate": None})
    plt.close(fig)
    print(f"Created {stem}.png and {stem}.pdf", flush=True)


def rounded_box(ax, x: float, y: float, width: float, height: float,
                color: str = NAVY, fill: str = WHITE,
                linestyle: str = "-", linewidth: float = 0.9) -> FancyBboxPatch:
    patch = FancyBboxPatch((x, y), width, height,
                           boxstyle="round,pad=0.002,rounding_size=0.009",
                           linewidth=linewidth, edgecolor=color, facecolor=fill,
                           linestyle=linestyle)
    ax.add_patch(patch)
    return patch


def arrow(ax, beginning: tuple[float, float], end: tuple[float, float],
          *, color: str = SLATE, style: str = "-|>", linestyle: str = "-") -> None:
    ax.add_patch(FancyArrowPatch(beginning, end, arrowstyle=style,
                                 color=color, linewidth=1.0, mutation_scale=10,
                                 linestyle=linestyle, shrinkA=0, shrinkB=0))


def layer(ax, y: float, height: float, title: str, detail: str,
          components: list[tuple[str, str]]) -> None:
    """Draw one of the manuscript's four native MVVM layers."""
    left, width = 0.035, 0.565
    rounded_box(ax, left, y, width, height, color=NAVY)
    ax.text(left + 0.014, y + height - 0.027, title, color=NAVY,
            fontsize=11.2, fontweight="bold", ha="left", va="top")
    ax.text(left + width - 0.014, y + height - 0.026, detail,
            color=SLATE, fontsize=8.8, ha="right", va="top")
    # Component sub-boxes visually distinguish responsibilities while remaining
    # within the local, deterministic boundary.
    inset = 0.013
    gap = 0.010
    component_width = (width - 2 * inset - 2 * gap) / 3
    component_height = height - 0.079
    for index, (name, description) in enumerate(components):
        x = left + inset + index * (component_width + gap)
        rounded_box(ax, x, y + 0.013, component_width, component_height,
                    color=LIGHT_RULE, fill=PALE_BLUE, linewidth=0.7)
        if description:
            ax.text(x + component_width / 2, y + 0.013 + component_height * 0.72,
                    name, ha="center", va="center", fontsize=9.2,
                    fontweight="bold", color=NAVY)
            ax.text(x + component_width / 2, y + 0.013 + component_height * 0.32,
                    description, ha="center", va="center", fontsize=8.5,
                    linespacing=1.25)
        else:
            ax.text(x + component_width / 2, y + 0.013 + component_height / 2,
                    name, ha="center", va="center", fontsize=9.2,
                    fontweight="bold", color=NAVY)


def figure_architecture() -> None:
    fig = plt.figure(figsize=(12, 6.8))
    ax = fig.add_axes([0, 0, 1, 1], xlim=(0, 1), ylim=(0, 1))
    ax.set_axis_off()
    heading(fig, "BrainHUD layered system architecture",
            "Archived native Swift component roles and planned narrative integration")
    ax.text(0.035, 0.852, "NATIVE iOS  |  DETERMINISTIC OFFLINE CORE",
            fontsize=10, color=NAVY, fontweight="bold", va="center")

    layers = [
        (0.681, 0.145, "View layer", "SwiftUI · adaptive 60–120 Hz ProMotion", [
            ("TaskArenaView", ""),
            ("BatteryGauge", ""),
            ("InsightsView", ""),
        ]),
        (0.502, 0.145, "ViewModel layer", "@Observable", [
            ("TaskArenaModel", ""),
            ("ResearchStore", ""),
            ("SleepMonitor", ""),
        ]),
        (0.278, 0.190, "Service / engine layer", "Native Swift · offline processing", [
            ("TimingEngine", "Swift Actor\nCACurrentMediaTime()"),
            ("AnalyticsEngine", "Rolling baseline\nZ-score, CV, score"),
            ("ExGaussianMLE", "Offline distribution fitting"),
        ]),
        (0.060, 0.184, "Model layer", "Local protected persistence", [
            ("SessionRecord", "SwiftData; Session and Trial"),
            ("Class A encrypted\nlocal store", "NSFileProtectionComplete"),
            ("ResearchExport", "CSV / JSON"),
        ]),
    ]
    for y, h, title, detail, components in layers:
        layer(ax, y, h, title, detail, components)
    for i in range(len(layers) - 1):
        upper_y = layers[i][0]
        lower_y = layers[i + 1][0] + layers[i + 1][1]
        arrow(ax, (0.3175, upper_y - 0.005), (0.3175, lower_y + 0.005),
              style="<->")

    # The boundary admits only coarse briefing inputs from the narrative role.
    firewall_x = 0.660
    ax.plot([firewall_x, firewall_x], [0.06, 0.826],
            color=SLATE, linewidth=1.3, linestyle=(0, (5, 4)), zorder=1)
    ax.text(firewall_x - 0.013, 0.312, "Scientific Isolation Firewall",
            rotation=90, ha="center", va="center", color=SLATE,
            fontsize=10, fontweight="bold",
            bbox={"facecolor": WHITE, "edgecolor": "none", "pad": 2})

    cloud_x, cloud_w = 0.723, 0.242
    rounded_box(ax, cloud_x, 0.135, cloud_w, 0.692,
                color=AMBER, fill=WHITE, linestyle="--", linewidth=1.2)
    ax.text(cloud_x + cloud_w / 2, 0.791, "Optional AURA narrative layer",
            ha="center", va="top", fontsize=10.6, fontweight="bold", color=NAVY)
    ax.text(cloud_x + cloud_w / 2, 0.745, "Planned cloud extension",
            ha="center", va="top", fontsize=8.9, color=SLATE)
    proxy_x, proxy_w = cloud_x + 0.014, cloud_w - 0.028
    rounded_box(ax, proxy_x, 0.541, proxy_w, 0.139, color=AMBER, fill=PALE_AMBER)
    ax.text(proxy_x + proxy_w / 2, 0.625, "GCP Cloud Run Proxy",
            fontsize=10, fontweight="bold", color=NAVY, ha="center", va="center")
    ax.text(proxy_x + proxy_w / 2, 0.580, "+ Secret Manager",
            fontsize=9, ha="center", va="center")
    arrow(ax, (proxy_x + proxy_w / 2, 0.535), (proxy_x + proxy_w / 2, 0.482),
          color=SLATE)
    rounded_box(ax, proxy_x, 0.390, proxy_w, 0.086, color=AMBER, fill=PALE_AMBER)
    ax.text(proxy_x + proxy_w / 2, 0.433, "Gemini API",
            fontsize=10, fontweight="bold", color=NAVY, ha="center", va="center")
    ax.text(cloud_x + cloud_w / 2, 0.331,
            "Coarse anonymized tiers only\n"
            "Zero raw RT, HealthKit, or PII\n"
            "100% offline fallback",
            ha="center", va="top", fontsize=9.0, color=INK, linespacing=1.65)
    ax.text(cloud_x + cloud_w / 2, 0.175, "Local OfflineAura remains available",
            ha="center", va="center", fontsize=8.2, color=SLATE)

    arrow(ax, (0.601, 0.568), (proxy_x - 0.003, 0.568),
          color=SLATE, linestyle="--")
    ax.text(0.660, 0.593, "Tier, streak,\nsector",
            ha="center", va="bottom", fontsize=8.4, color=SLATE,
            bbox={"facecolor": WHITE, "edgecolor": "none", "pad": 1.4})
    arrow(ax, (proxy_x - 0.003, 0.542), (0.601, 0.542),
          color=SLATE, linestyle=":")
    ax.text(0.660, 0.518, "Narrative", ha="center", va="top",
            fontsize=8.3, color=SLATE,
            bbox={"facecolor": WHITE, "edgecolor": "none", "pad": 1.4})
    save_figure(fig, "fig1_architecture")


def hardware_figure(hardware: pd.DataFrame) -> None:
    modes = ["60 Hz Standard", "120 Hz ProMotion"]
    hardware = hardware.set_index("device_display_mode")
    if not hardware.index.is_unique:
        raise ValueError("Duplicate hardware display modes")
    hardware = hardware.loc[modes]
    floors = hardware.effective_latency_floor_ms.to_numpy(dtype=float)
    nominal = hardware.target_interval_ms.to_numpy(dtype=float)
    jitter_us = hardware.software_timer_jitter_sd_ms.to_numpy(dtype=float) * 1000
    dropped = hardware.dropped_frame_rate_pct.to_numpy(dtype=float)
    reduction = 100 * (floors[1] - floors[0]) / floors[0]
    n_frames = FRAME_INTERVALS_PER_MODE * len(hardware)
    colors = [NAVY, BLUE]
    x = np.arange(len(modes))

    fig, (ax_a, ax_b) = plt.subplots(1, 2, figsize=(10, 4.2))
    fig.subplots_adjust(left=0.085, right=0.973, bottom=0.235, top=0.775, wspace=0.32)
    model = hardware.device_model.iloc[0]
    model_name = "iPhone 17 Pro Max" if model == "iPhone18,2" else model
    low_power = bool(hardware.low_power_mode_enabled.iloc[0])
    heading(fig, f"{model_name} hardware chronometry",
            f"Physical device ({model}) · iOS {hardware.ios_version.iloc[0]} · "
            f"{FRAME_INTERVALS_PER_MODE:,} intervals per mode · Low Power Mode "
            f"{'on' if low_power else 'off'}")

    panel_header(ax_a, "A", "Display refresh quantization floor", y=1.065)
    style_axis(ax_a, "Effective frame interval (ms)")
    ax_a.bar(x, floors, width=0.56, color=colors, edgecolor=INK, linewidth=0.55)
    ax_a.set_xticks(x, [f"{m}\nTarget {t:.2f} ms" for m, t in zip(modes, nominal)])
    ax_a.set_ylim(0, 23)
    ax_a.set_yticks([0, 5, 10, 15, 20])
    ax_a.set_xlim(-0.6, 1.6)
    for position, value, target in zip(x, floors, nominal):
        # Nominal and observed intervals nearly coincide, so the contrasting
        # dashed marker spans the measured bar and the tick supplies its value.
        ax_a.hlines(target, position - 0.33, position + 0.33,
                    linewidth=1.0, linestyles="--", color=VERMILION, zorder=4)
        ax_a.text(position, value + 0.58, f"{value:.3f}",
                  ha="center", va="bottom", fontsize=9.8, fontweight="bold")
    bracket_y = 19.3
    ax_a.plot([x[0], x[0], x[1], x[1]],
              [bracket_y - 0.45, bracket_y, bracket_y, bracket_y - 0.45],
              color=SLATE, linewidth=1.0)
    ax_a.text(0.5, bracket_y + 0.35, f"{reduction:.1f}% quantization floor",
              ha="center", va="bottom", fontsize=9.2, fontweight="bold", color=NAVY)
    drop_label = (f"{dropped[0]:.3f}% dropped frames"
                  if np.allclose(dropped, dropped[0]) else
                  f"Dropped frames {dropped[0]:.3f}% / {dropped[1]:.3f}%")
    ax_a.text(0.5, 22.0, f"{drop_label} ({n_frames:,} frames)",
              ha="center", va="center", fontsize=8.5, color=SLATE)

    panel_header(ax_b, "B", "Mach absolute time callback jitter", y=1.065)
    style_axis(ax_b, "Software timer jitter SD (μs)")
    ax_b.bar(x, jitter_us, width=0.56, color=colors, edgecolor=INK, linewidth=0.55)
    ax_b.set_xticks(x, modes)
    ax_b.set_ylim(0, 64)
    ax_b.set_yticks([0, 10, 20, 30, 40, 50, 60])
    ax_b.set_xlim(-0.6, 1.6)
    ax_b.axhline(50, color=VERMILION, linestyle="--", linewidth=1.0, zorder=2)
    for pos, value in zip(x, jitter_us):
        ax_b.text(pos, value + 1.8, f"{value:.1f}", ha="center", va="bottom",
                  fontsize=9.8, fontweight="bold",
                  bbox={"facecolor": WHITE, "edgecolor": "none", "pad": 0.8})
    threshold_text = ("Both modes <50 μs (0.05 ms)" if (jitter_us < 50).all()
                      else "Reference 50 μs (0.05 ms)")
    ax_b.text(0.5, 59, threshold_text, color=NAVY, ha="center", va="center",
              fontsize=9.2, fontweight="bold")
    fig.text(0.035, 0.045, "Dashed vermilion markers indicate the nominal frame interval (A) and 50 μs reference (B).",
             ha="left", va="bottom", color=SLATE, fontsize=8.0)
    save_figure(fig, "fig2_hardware_chronometry", pad_inches=0.18)


def monte_carlo_figure(simulation: pd.DataFrame) -> None:
    conditions = [
        "0% Attrition (Ideal)", "15% Attrition + Mobile Noise", "30% Attrition + Mobile Noise"
    ]
    simulation = simulation.set_index("simulated_condition")
    if not simulation.index.is_unique:
        raise ValueError("Duplicate Monte Carlo conditions")
    simulation = simulation.loc[conditions]
    rmse = simulation.tau_recovery_rmse_ms.to_numpy(dtype=float)
    absolute_bias = simulation.tau_recovery_bias_ms.abs().to_numpy(dtype=float)
    power_tau = simulation.lmm_power_tau_pct.to_numpy(dtype=float)
    power_rt = simulation.lmm_power_raw_rt_pct.to_numpy(dtype=float)
    false_positive = simulation.empirical_false_positive_rate_pct.to_numpy(dtype=float)
    total_trials = (simulation.replicates.sum() * SUBJECTS_PER_REPLICATE * DAYS_PER_REPLICATE *
                    SESSIONS_PER_DAY * TRIALS_PER_SESSION)
    outlier_pct = 100 * (ANTICIPATION_RATE + TIMEOUT_RATE)
    drift = rmse[-1] - rmse[0]
    condition_labels = [label.replace(" (", "\n(").replace(" + Mobile Noise", "\n+ mobile noise")
                        for label in conditions]
    x = np.arange(len(conditions))

    fig, (ax_a, ax_b) = plt.subplots(1, 2, figsize=(10.5, 4.4))
    fig.subplots_adjust(left=0.078, right=0.977, bottom=0.23, top=0.755, wspace=0.30)
    replicates = simulation.replicates.unique()
    replicate_label = (f"{int(replicates[0])} replicates/condition" if len(replicates) == 1
                       else f"{simulation.replicates.sum():,} total replicates")
    heading(fig, "Monte Carlo longitudinal parameter recovery and LMM power",
            f"{replicate_label} · {SUBJECTS_PER_REPLICATE} participants × "
            f"{DAYS_PER_REPLICATE} days × {SESSIONS_PER_DAY} sessions × "
            f"{TRIALS_PER_SESSION} trials/session")

    panel_header(ax_a, "A", "Ex-Gaussian τ recovery across attrition", y=1.13)
    style_axis(ax_a, "τ recovery error (ms)")
    ax_a.set_xticks(x, condition_labels)
    ax_a.set_ylim(0, max(30, math.ceil(rmse.max() + 7)))
    ax_a.set_xlim(-0.55, 2.55)
    width = 0.32
    b1 = ax_a.bar(x - width / 2, rmse, width, color=NAVY,
                  edgecolor=INK, linewidth=0.5, label="RMSE")
    b2 = ax_a.bar(x + width / 2, absolute_bias, width, color=BLUE,
                  edgecolor=INK, linewidth=0.5, hatch="//", label="|Bias|")
    ax_a.bar_label(b1, fmt="%.2f", padding=3, fontsize=8.4)
    ax_a.bar_label(b2, fmt="%.2f", padding=3, fontsize=8.4)
    ax_a.text(0.5, 0.965,
              f"{drift:+.2f} ms RMSE drift under 30% attrition + {outlier_pct:.0f}% outliers\n"
              f"({total_trials / 1_000_000:.1f}M scheduled trials)",
              transform=ax_a.transAxes, ha="center", va="top",
              fontsize=9, color=NAVY, linespacing=1.25)
    ax_a.legend(loc="upper center", bbox_to_anchor=(0.5, -0.24), ncol=2,
                borderaxespad=0, handlelength=1.6)

    panel_header(ax_b, "B", "LMM power and Type I error", y=1.13)
    style_axis(ax_b, "Percentage of replicates (%)")
    ax_b.set_xticks(x, condition_labels)
    ax_b.set_ylim(0, 114)
    ax_b.set_yticks([0, 20, 40, 60, 80, 100])
    ax_b.set_xlim(-0.55, 2.55)
    width = 0.215
    spacing = 0.285
    series = [
        (power_tau, NAVY, "", "τ power"),
        (power_rt, BLUE, "//", "Raw RT power"),
        (false_positive, AMBER, "", "False-positive rate"),
    ]
    handles = []
    for i, (values, color, hatch, label) in enumerate(series):
        bars = ax_b.bar(x + (i - 1) * spacing, values, width,
                        color=color, edgecolor=INK, linewidth=0.45,
                        hatch=hatch, label=label)
        handles.append(bars)
        ax_b.bar_label(bars, fmt="%.1f", padding=3 if i < 2 else 5,
                       fontsize=7.7)
    alpha_line = ax_b.axhline(NOMINAL_ALPHA_PCT, color=VERMILION,
                              linestyle="--", linewidth=1.0,
                              label=f"Nominal α = {NOMINAL_ALPHA_PCT:.1f}%")
    ax_b.legend(handles=handles + [alpha_line], loc="upper center",
                bbox_to_anchor=(0.5, -0.24), ncol=2, borderaxespad=0,
                fontsize=8.2, columnspacing=1.2, handlelength=1.6)
    save_figure(fig, "fig3_monte_carlo_recovery")


def paired_values(subjects: pd.DataFrame, summary: pd.DataFrame, dataset: str,
                  conditions: tuple[str, str], metric: str) -> pd.DataFrame:
    """Select complete pairs and cross-check the published sample summaries."""
    selected = subjects[(subjects.dataset == dataset) & subjects.paired_included
                        & subjects.condition.isin(conditions)]
    values = selected.pivot(index="participant_id", columns="condition", values=metric)
    values = values.loc[:, list(conditions)].sort_index()
    if values.empty or values.isna().any().any():
        raise ValueError(f"Incomplete subject-level pairs for {dataset} {metric}")
    for condition in conditions:
        row = summary.loc[f"{dataset} ({condition})"]
        if (len(values) != int(row.n) or
            not np.isclose(values[condition].mean(), row[f"mean_{metric}"],
                           rtol=2e-7, atol=1e-7) or
            not np.isclose(values[condition].std(ddof=1), row[f"sd_{metric}"],
                           rtol=2e-7, atol=1e-7)):
            raise ValueError(f"Table 3 and subject values disagree for {dataset} {condition} {metric}")
    return values


def paired_annotation(pairs: pd.DataFrame, values: pd.DataFrame, dataset: str,
                      outcome: str) -> tuple[float, float, float]:
    """Use the verified paired CSV and verify against the plotted subject data."""
    selected = pairs[(pairs.dataset == dataset) & (pairs.outcome == outcome)]
    if len(selected) != 1:
        raise ValueError(f"Missing or ambiguous paired statistics for {dataset} {outcome}")
    row = selected.iloc[0]
    difference = values.iloc[:, 1] - values.iloc[:, 0]
    calculated = [difference.mean(), difference.mean() / difference.std(ddof=1),
                  stats.ttest_rel(values.iloc[:, 1], values.iloc[:, 0]).pvalue]
    reported = [row.mean_paired_difference, row.cohens_dz, row.paired_t_p]
    if len(difference) != row.n_pairs or not np.allclose(calculated, reported, rtol=1e-5, atol=1e-8):
        raise ValueError(f"Paired effects disagree with subject data for {dataset} {outcome}")
    return tuple(float(value) for value in reported)


def p_text(p_value: float) -> str:
    if p_value < 0.0001:
        exp = int(math.floor(math.log10(p_value)))
        return rf"$p = {p_value / 10**exp:.2f}\times10^{{{exp}}}$"
    return rf"$p = {p_value:.4f}$"


def subject_panel(ax, values: pd.DataFrame, ylabel: str, rng: np.random.Generator) -> None:
    """One box and jittered observed points per condition with a mean±SD diamond."""
    style_axis(ax, ylabel)
    colors = [BLUE, VERMILION]
    positions = np.arange(values.shape[1])
    box = ax.boxplot([values.iloc[:, i].to_numpy() for i in positions],
                     positions=positions, widths=0.37, patch_artist=True,
                     showfliers=False, manage_ticks=False,
                     medianprops={"color": INK, "linewidth": 1.15},
                     whiskerprops={"color": SLATE, "linewidth": 0.8},
                     capprops={"color": SLATE, "linewidth": 0.8})
    for index, (position, color) in enumerate(zip(positions, colors)):
        box["boxes"][index].set(facecolor=WHITE, edgecolor=color, linewidth=1.1, zorder=3)
        observation = values.iloc[:, index].to_numpy()
        jitter = rng.uniform(-0.15, 0.15, len(observation))
        ax.scatter(position + jitter, observation, s=13, color=color,
                   alpha=0.55, linewidths=0, zorder=4)
        ax.errorbar(position + 0.27, observation.mean(), yerr=observation.std(ddof=1),
                    fmt="D", color=INK, ecolor=INK, markerfacecolor=WHITE,
                    markeredgewidth=1.05, markersize=4.4, capsize=3,
                    linewidth=1.05, zorder=5)
    ax.set_xlim(-0.48, 1.52)


def openneuro_header(ax, letter: str, title: str, description: str, effect: str) -> None:
    panel_header(ax, letter, title, y=1.23)
    ax.text(0, 1.135, description, transform=ax.transAxes, ha="left", va="bottom",
            fontsize=8.8, color=SLATE)
    ax.text(0, 1.035, effect, transform=ax.transAxes, ha="left", va="bottom",
            fontsize=9.0, color=NAVY, fontweight="bold")


def tau_inset(ax, tau: pd.DataFrame, tau_p: float, trials_per_bin: int) -> None:
    """Show the descriptive SD widening, labeling the separate mean-shift test."""
    # Place the inset in the empty upper-left of the lapse axis. It does not
    # hide the late high-lapse observations on the right.
    frame = FancyBboxPatch((0.025, 0.44), 0.55, 0.52, transform=ax.transAxes,
                           boxstyle="round,pad=0.004,rounding_size=0.012",
                           facecolor=WHITE, edgecolor=LIGHT_RULE,
                           linewidth=0.8, zorder=6)
    ax.add_patch(frame)
    ax.text(0.045, 0.940, "12-trial τ SD (ms)", transform=ax.transAxes,
            fontsize=8.1, fontweight="bold", color=NAVY,
            ha="left", va="top", zorder=7)
    inset = ax.inset_axes([0.12, 0.635, 0.388, 0.218], zorder=7)
    spread = tau.std(ddof=1).to_numpy()
    bars = inset.bar([0, 1], spread, color=[BLUE, VERMILION], width=0.50,
                     edgecolor=INK, linewidth=0.45)
    inset.bar_label(bars, fmt="%.2f", padding=1.5, fontsize=7.4)
    inset.set_ylim(0, max(50, math.ceil(spread.max() + 11)))
    inset.set_xticks([0, 1], ["Early", "Late"])
    inset.set_yticks([0, 25, 50])
    inset.tick_params(axis="both", labelsize=7.1, length=2, pad=2)
    inset.tick_params(axis="x", length=0)
    inset.grid(axis="y", linestyle="--", alpha=0.25)
    inset.spines["top"].set_visible(False)
    inset.spines["right"].set_visible(False)
    ax.text(0.045, 0.567, f"Paired τ mean {p_text(tau_p)} (n.s.)",
            transform=ax.transAxes, fontsize=7.4, ha="left", va="top", zorder=7)
    ax.text(0.045, 0.49, f"{trials_per_bin}/bin · target ≥30–40 trials",
            transform=ax.transAxes, fontsize=7.4, ha="left", va="top",
            color=SLATE, zorder=7)


def openneuro_figure(subjects: pd.DataFrame, summary: pd.DataFrame,
                    pairs: pd.DataFrame) -> None:
    summary = summary.set_index("dataset_condition")
    if not summary.index.is_unique:
        raise ValueError("Duplicate Table 3 conditions")
    epoc_conditions = ("Early Quartile", "Late Quartile")
    stockholm_conditions = ("Rested", "Sleep-Deprived")
    mu = paired_values(subjects, summary, "ds007605", epoc_conditions, "mu_ms")
    lapse = paired_values(subjects, summary, "ds007605", epoc_conditions,
                          "lapse_rate_pct")
    tau = paired_values(subjects, summary, "ds007605", epoc_conditions, "tau_ms")
    battery = paired_values(subjects, summary, "ds000201", stockholm_conditions,
                            "mental_battery")
    mu_delta, mu_dz, mu_p = paired_annotation(pairs, mu, "ds007605", "mu_ms")
    lapse_delta, _, lapse_p = paired_annotation(pairs, lapse, "ds007605", "lapse_rate_pct")
    _, _, tau_p = paired_annotation(pairs, tau, "ds007605", "tau_ms")
    battery_delta, battery_dz, battery_p = paired_annotation(
        pairs, battery, "ds000201", "mental_battery")
    epoc = subjects[(subjects.dataset == "ds007605") & subjects.paired_included]
    tick_labels = []
    bins = []
    for condition in epoc_conditions:
        ranges = epoc.loc[epoc.condition == condition, ["first_trial", "last_trial"]].drop_duplicates()
        if len(ranges) != 1:
            raise ValueError(f"Unexpected trial bin for {condition}")
        first, last = ranges.iloc[0].astype(int)
        bins.append(last - first + 1)
        tick_labels.append(f"{condition}\nTrials {first}–{last}")
    if len(set(bins)) != 1:
        raise ValueError("Early and late quartiles must have the same trial count")

    rng = np.random.default_rng(JITTER_SEED)
    fig, (ax_a, ax_b, ax_c) = plt.subplots(1, 3, figsize=(13.5, 4.4))
    fig.subplots_adjust(left=0.060, right=0.980, bottom=0.225, top=0.705, wspace=0.39)
    fig.text(0.035, 0.940, "OpenNeuro human PVT secondary empirical validation",
             ha="left", va="top", fontsize=13.5, fontweight="bold", color=NAVY)

    subject_panel(ax_a, mu, "Gaussian μ (ms)", rng)
    ax_a.set_xticks([0, 1], tick_labels)
    ax_a.set_ylim(min(190, mu.min().min() - 15), max(605, mu.max().max() + 22))
    openneuro_header(ax_a, "A", "Time-on-task Gaussian μ shift",
                     f"ds007605 · N = {len(mu)} pairs",
                     f"{mu_delta:+.2f} ms, $d_z = {mu_dz:.3f}$, {p_text(mu_p)}")

    subject_panel(ax_b, lapse, "Lapse rate (>500 ms, %)", rng)
    ax_b.set_xticks([0, 1], tick_labels)
    lower_sd = (lapse.mean() - lapse.std(ddof=1)).min()
    ax_b.set_ylim(min(-12, lower_sd - 2), max(107, lapse.max().max() + 7))
    ax_b.set_yticks([0, 25, 50, 75, 100])
    openneuro_header(ax_b, "B", "Attentional lapses and τ dispersion",
                     f"ds007605 · N = {len(lapse)} pairs",
                     f"{lapse.iloc[:, 0].mean():.2f}% → {lapse.iloc[:, 1].mean():.2f}% "
                     f"({lapse_delta:+.2f} pp), {p_text(lapse_p)}")
    tau_inset(ax_b, tau, tau_p, bins[0])

    subject_panel(ax_c, battery, "Mental Battery (points)", rng)
    ax_c.set_xticks([0, 1],
                    [f"{name}\n{battery[name].mean():.2f} ± {battery[name].std(ddof=1):.2f}"
                     for name in stockholm_conditions])
    upper_sd = (battery.mean() + battery.std(ddof=1)).max()
    ax_c.set_ylim(min(48, battery.min().min() - 5), max(107, upper_sd + 2))
    ax_c.set_yticks([50, 60, 70, 80, 90, 100])
    ax_c.axhline(100, color=SLATE, linewidth=0.8, linestyle=":", zorder=2)
    openneuro_header(ax_c, "C", "Rested-anchor Mental Battery",
                     f"ds000201 · N = {len(battery)} pairs",
                     f"{battery_delta:+.2f} pts, $d_z = {battery_dz:.3f}$, {p_text(battery_p)}")
    ceiling_count = np.isclose(battery["Rested"], 100, rtol=0, atol=1e-8).sum()
    ax_c.annotate(f"{ceiling_count}/{len(battery)} rested\n at 100-point ceiling",
                  xy=(-0.08, 99.8), xytext=(-0.37, 86),
                  fontsize=8.0, color=SLATE, ha="left", va="center",
                  arrowprops={"arrowstyle": "->", "color": SLATE, "linewidth": 0.8})

    legend = [
        Patch(facecolor=WHITE, edgecolor=SLATE, label="Median and IQR (1.5× IQR whiskers)"),
        Line2D([0], [0], linestyle="none", marker="o", color=BLUE,
               markersize=4, alpha=0.55, label="Individual participant"),
        Line2D([0], [0], color=INK, marker="D", markerfacecolor=WHITE,
               markersize=4.4, label="Mean ± SD"),
    ]
    fig.legend(handles=legend, loc="lower center", bbox_to_anchor=(0.5, 0.030),
               ncol=3, fontsize=8.5, handlelength=1.4, columnspacing=2.0)
    save_figure(fig, "fig4_openneuro_validation", pad_inches=0.18)


def main() -> None:
    hardware = read_results("hardware_benchmark.csv", [
        "device_model", "ios_version", "low_power_mode_enabled", "device_display_mode",
        "target_interval_ms", "effective_latency_floor_ms", "dropped_frame_rate_pct",
        "software_timer_jitter_sd_ms",
    ])
    simulation = read_results("table2_monte_carlo.csv", [
        "simulated_condition", "replicates", "tau_recovery_bias_ms", "tau_recovery_rmse_ms",
        "lmm_power_tau_pct", "lmm_power_raw_rt_pct", "empirical_false_positive_rate_pct",
    ])
    summary = read_results("table3_openneuro_validation.csv", [
        "dataset_condition", "n", "mean_mu_ms", "sd_mu_ms", "mean_lapse_rate_pct",
        "sd_lapse_rate_pct", "mean_tau_ms", "sd_tau_ms",
        "mean_mental_battery", "sd_mental_battery",
    ])
    subjects = read_results("openneuro_subject_metrics.csv", [
        "dataset", "participant_id", "condition", "paired_included", "first_trial", "last_trial",
        "mu_ms", "lapse_rate_pct", "tau_ms", "mental_battery",
    ])
    pairs = read_results("openneuro_paired_comparisons.csv", [
        "dataset", "outcome", "n_pairs", "mean_paired_difference", "cohens_dz", "paired_t_p",
    ])
    FIGURES.mkdir(parents=True, exist_ok=True)
    figure_architecture()
    hardware_figure(hardware)
    monte_carlo_figure(simulation)
    openneuro_figure(subjects, summary, pairs)


if __name__ == "__main__":
    main()
