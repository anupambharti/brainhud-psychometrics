"""Reproduce BrainHUD Tables 2 and 3 from pinned public data and seeded simulations."""
from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor, as_completed
import json
import math
import os
from pathlib import Path
import time
import warnings

# Each replicate runs in its own process. Avoid oversubscribing BLAS threads.
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["VECLIB_MAXIMUM_THREADS"] = "1"
os.environ["OMP_NUM_THREADS"] = "1"

import numpy as np
import openneuro
import pandas as pd
from scipy import optimize, special, stats
import statsmodels.formula.api as smf

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
RESULTS = HERE.parent / "results"
SEED = 20261221
N_SUBJECTS = 50
DAYS = 42
SESSIONS_PER_DAY = 2
TRIALS_PER_SESSION = 40
MIN_RT = 150.0
MAX_RT = 2000.0
LAPSE_RT = 500.0
VALID_THRESHOLD = 0.8
FLOORS = np.array([20.0, 0.05, 0.05])
WEIGHTS = np.array([0.4, 0.4, 0.2])

DATASETS = {
    "ds000201": ("1.0.3", ["**/*task-PVT_events.tsv", "**/*_sessions.tsv", "/task-PVT_beh.json"]),
    "ds007605": ("1.0.3", ["**/*task-pvt_events.tsv", "/task-pvt_events.json"]),
}
EXCLUDE = [
    "**/*.nii", "**/*.nii.gz", "**/*.eeg", "**/*.bdf", "**/*.edf", "**/*.set",
    "**/*.fdt", "**/*.vhdr", "**/*.vmrk", "**/*.fif", "**/*.mat",
    "/derivatives", "/derivatives/**", "/sourcedata", "/sourcedata/**",
]
CONDITIONS = [
    ("0% Attrition (Ideal)", 0.0, False),
    ("15% Attrition + Mobile Noise", 0.15, True),
    ("30% Attrition + Mobile Noise", 0.30, True),
]
TABLE3_CONDITIONS = [
    "ds000201 (Rested)", "ds000201 (Sleep-Deprived)", "ds007605 (EPOC Baseline)",
    "ds007605 (Early Quartile)", "ds007605 (Late Quartile)",
]


# ds006222 v1.0.1 is excluded from the empirical analysis because its EEG
# marker tables lack the PsychoPy reaction-key RT logs. The 2→22 triggers
# measure the approximately 200 ms stimulus duration. EPOC supplies real RTs.
FLICKER_EXCLUSION = (
    "Excluded ds006222 v1.0.1: reaction-key timestamps are unavailable in the public release. "
    "Time-on-task quartiles use the ds007605 main PVT block."
)


def dataset_root(accession: str) -> Path:
    return DATA / accession / DATASETS[accession][0]


def pvt_event_files(accession: str) -> list[Path]:
    expected_counts = {"ds000201": 171, "ds007605": 97}
    pattern = "*task-pvt_events.tsv" if accession == "ds007605" else "*task-PVT_events.tsv"
    files = sorted(dataset_root(accession).rglob(pattern))
    if len(files) != expected_counts[accession]:
        raise RuntimeError(f"{accession}: found {len(files)} PVT files, expected {expected_counts[accession]}")
    return files


def download_inputs() -> None:
    for accession, (tag, patterns) in DATASETS.items():
        root = dataset_root(accession)
        openneuro.download(
            dataset=accession, tag=tag, target_dir=root,
            include=patterns + ["/participants.tsv", "/participants.json", "/dataset_description.json"],
            exclude=EXCLUDE, source="openneuro", max_concurrent_downloads=12,
            metadata_timeout=60,
        )
        # openneuro-py also retrieves mandatory small BIDS README/CHANGES files.
        for path in root.rglob("*"):
            if path.is_file() and (
                path.suffix.lower() not in {".tsv", ".json", ".md"}
                and path.name not in {"README", "CHANGES", ".bidsignore"}
            ):
                raise RuntimeError(f"Unexpected non-behavioral input: {path}")
            if path.is_file() and {"derivatives", "sourcedata"} & set(path.relative_to(root).parts):
                raise RuntimeError(f"Unexpected excluded input: {path}")


def to_milliseconds(values: np.ndarray) -> np.ndarray:
    values = np.asarray(values, dtype=float)
    finite = values[np.isfinite(values)]
    if finite.size and np.median(finite) < 10:
        return values * 1000
    return values


def valid_mask(rt_ms: np.ndarray) -> np.ndarray:
    return np.isfinite(rt_ms) & (rt_ms >= MIN_RT) & (rt_ms <= MAX_RT)


def compute_mental_battery(z_session: float, cv_session: float, cv_baseline: float,
                           acc_session: float) -> float:
    """Paper §4.4, using the observed valid, non-lapse fraction as accuracy."""
    if not np.isfinite([z_session, cv_session, cv_baseline, acc_session]).all():
        raise ValueError("Mental Battery inputs must be finite")
    if cv_baseline <= 0 or cv_session < 0 or not 0 <= acc_session <= 1:
        raise ValueError("Mental Battery requires a positive baseline CV and accuracy in [0, 1]")
    penalty = (0.40 * z_session +
               0.40 * ((cv_session - cv_baseline) / cv_baseline) * 50 +
               0.20 * (1 - acc_session) * 100)
    return float(np.clip(100 - penalty, 0, 100))


def empirical_metrics(rt_ms: np.ndarray) -> dict | None:
    """Fit eligible RTs, counting lapses and accuracy over the original trials."""
    rt_ms = np.asarray(rt_ms, dtype=float)
    anticipation = rt_ms < MIN_RT
    timeout = np.isnan(rt_ms) | (rt_ms > MAX_RT)
    mask = valid_mask(rt_ms)
    count = int(mask.sum())
    if not len(rt_ms) or count / len(rt_ms) < VALID_THRESHOLD or count < 8:
        return None
    values = rt_ms[mask]
    mean = float(values.mean())
    sd = float(values.std(ddof=0))
    shape, mu, sigma = stats.exponnorm.fit(values)
    tau = shape * sigma
    if not np.isfinite([mu, sigma, tau]).all() or sigma <= 0 or tau <= 0:
        raise RuntimeError("Non-finite or nonpositive ex-Gaussian MLE")
    # The nominal KS p-value is descriptive (parameters estimated on these observations).
    ks = stats.kstest(values, "exponnorm", args=(shape, mu, sigma))
    timeout_count = int(timeout.sum())
    # Retain observed lapses even when a response exceeds the 2-second MLE cutoff.
    lapses = int((np.isfinite(rt_ms) & (rt_ms > LAPSE_RT)).sum())
    non_lapses = int((mask & (rt_ms <= LAPSE_RT)).sum())
    return {
        "planned_trials": len(rt_ms), "valid_trials": count, "valid_fraction": count / len(rt_ms),
        "anticipatory_trials": int(anticipation.sum()), "timeout_trials": timeout_count,
        "timeout_fraction": timeout_count / len(rt_ms), "lapse_trials": lapses,
        "lapse_rate_pct": 100 * lapses / len(rt_ms),
        "valid_non_lapse_trials": non_lapses, "acc_session": non_lapses / len(rt_ms),
        "mean_rt_ms": mean, "sd_rt_ms": sd,
        "cv": sd / mean, "mu_ms": float(mu), "sigma_ms": float(sigma), "tau_ms": float(tau),
        "ks_D": float(ks.statistic), "ks_p": float(ks.pvalue),
    }


def stockholm_trials(events: pd.DataFrame) -> np.ndarray:
    """Each stimulus-onset row is followed by a separate response_time row."""
    if set(events.columns) != {"onset", "duration", "response_time"}:
        raise ValueError(f"Unexpected Stockholm headers: {list(events.columns)}")
    results = []
    pending = False
    for row in events.itertuples(index=False):
        if pd.notna(row.onset):
            if pending:
                results.append(np.nan)
            pending = True
        if pd.notna(row.response_time):
            if not pending:
                raise ValueError("Response row has no preceding stimulus onset")
            results.append(float(row.response_time))
            pending = False
    if pending:
        results.append(np.nan)
    if len(results) != events.onset.notna().sum():
        raise ValueError("Stockholm stimulus/response count mismatch")
    return to_milliseconds(np.array(results))


def epoc_trials(events: pd.DataFrame) -> np.ndarray:
    """Discard the practice block, then pair each trial start with its first BP."""
    if not {"onset", "value", "type", "sample", "duration"}.issubset(events.columns):
        raise ValueError(f"Unexpected EPOC headers: {list(events.columns)}")
    markers = events.index[events.value == "Experiment start"]
    if not len(markers):
        raise ValueError("Missing main-experiment marker")
    main = events.loc[markers[-1]:].sort_values("onset", kind="stable")
    times = []
    onset = None
    for row in main.itertuples(index=False):
        if row.value == "Trial start":
            if onset is not None:
                times.append(np.nan)
            onset = float(row.onset)
        elif row.value == "BP" and onset is not None:
            times.append(float(row.onset) - onset)
            onset = None
    if onset is not None:
        times.append(np.nan)
    if len(times) != 50:
        raise ValueError(f"EPOC main block contains {len(times)} trials, expected 50.")
    return to_milliseconds(np.array(times))


def cohort_reference(sessions: pd.DataFrame) -> tuple[float, float, float]:
    """Mean of eligible session means, their population SD, and mean session CV."""
    if len(sessions) < 2:
        raise ValueError("A cohort reference requires at least two eligible sessions")
    return (float(sessions.mean_rt_ms.mean()), float(sessions.mean_rt_ms.std(ddof=0)),
            float(sessions.cv.mean()))


def assign_battery_scores(df: pd.DataFrame, indices: pd.Index, reference: tuple[float, float, float],
                          label: str) -> None:
    mean_rt, sd_rt, cv = reference
    if not np.isfinite(reference).all() or sd_rt <= 0 or cv <= 0:
        raise ValueError(f"Degenerate Mental Battery reference: {label}")
    df.loc[indices, "baseline_reference"] = label
    df.loc[indices, "baseline_mean_rt_ms"] = mean_rt
    df.loc[indices, "baseline_sd_rt_ms"] = sd_rt
    df.loc[indices, "baseline_cv"] = cv
    for i in indices:
        z = (float(df.at[i, "mean_rt_ms"]) - mean_rt) / sd_rt
        df.loc[i, "z_session"] = z
        df.loc[i, "mental_battery"] = compute_mental_battery(
            z, float(df.at[i, "cv"]), cv, float(df.at[i, "acc_session"])
        )


def print_stockholm_audit(audit: pd.DataFrame, metadata: dict) -> None:
    print(f"Stockholm Sl_cond definition: {metadata['Sl_cond']['Description']}", flush=True)
    print(f"Parsed {len(audit)} exact Stockholm PVT source filenames:", flush=True)
    for path in audit.source_file:
        print(path, flush=True)
    samples = []
    complete = audit[audit.paired_included]
    for participant, group in list(complete.groupby("participant_id", sort=True))[:5]:
        first = group[group.session_id == "ses-1"].iloc[0]
        second = group[group.session_id == "ses-2"].iloc[0]
        samples.append({
            "subject": participant, "Sl_cond": first.Sl_cond,
            "ses-1 label": first.condition, "ses-2 label": second.condition,
            "raw mean RT ses-1 (ms)": first.raw_mean_rt_ms,
            "raw mean RT ses-2 (ms)": second.raw_mean_rt_ms,
            "valid mean RT ses-1 (ms)": first.valid_mean_rt_ms,
            "valid mean RT ses-2 (ms)": second.valid_mean_rt_ms,
        })
    print("Five complete crossover mappings:", flush=True)
    print(pd.DataFrame(samples).to_string(index=False), flush=True)


def subject_metrics() -> tuple[pd.DataFrame, pd.DataFrame]:
    records = []
    stockholm_audit = []
    exclusions = Counter()
    root = dataset_root("ds000201")
    participants = pd.read_csv(root / "participants.tsv", sep="\t").set_index("participant_id")
    metadata = json.loads((root / "participants.json").read_text())
    description = metadata["Sl_cond"]["Description"]
    if ("1 = sleep deprivation before first session" not in description or
            "2 = sleep deprivation before second session" not in description):
        raise ValueError("Stockholm randomization data dictionary changed")
    if len(participants) != 86 or not participants.Sl_cond.isin([1, 2]).all():
        raise ValueError("Stockholm participant metadata or Sl_cond values changed")
    print(f"Stockholm Sl_cond counts: {participants.Sl_cond.value_counts().sort_index().to_dict()}", flush=True)
    sessions_without_extra_metadata = 0
    for path in pvt_event_files("ds000201"):
        participant, session, *_ = path.stem.split("_")
        if (path.name != f"{participant}_{session}_task-PVT_events.tsv" or
                path.parent.name != "beh" or path.parent.parent.name != session or
                path.parent.parent.parent.name != participant):
            raise ValueError(f"Unexpected Stockholm PVT path: {path}")
        visit_metadata = pd.read_csv(root / participant / f"{participant}_sessions.tsv", sep="\t")
        if session not in set(visit_metadata.session_id):
            sessions_without_extra_metadata += 1
        randomized_deprived_session = int(participants.loc[participant, "Sl_cond"])
        visit = int(session.removeprefix("ses-"))
        if visit not in (1, 2):
            raise ValueError(f"Unexpected Stockholm session label {session}")
        condition = "Sleep-Deprived" if visit == randomized_deprived_session else "Rested"
        times = stockholm_trials(pd.read_csv(path, sep="\t"))
        finite_times = times[np.isfinite(times)]
        valid_times = times[valid_mask(times)]
        if not len(finite_times) or not len(valid_times):
            raise ValueError(f"Unexpected empty Stockholm reaction-time series: {path}")
        source_file = path.relative_to(HERE.parent.parent).as_posix()
        metrics = empirical_metrics(times)
        lapses = int((finite_times > LAPSE_RT).sum())
        stockholm_audit.append({
            "participant_id": participant, "Sl_cond": randomized_deprived_session,
            "session_id": session, "condition": condition, "source_file": source_file,
            "planned_trials": len(times), "raw_response_count": len(finite_times),
            "raw_mean_rt_ms": float(finite_times.mean()), "valid_mean_rt_ms": float(valid_times.mean()),
            "lapse_trials": lapses, "lapse_rate_pct": 100 * lapses / len(times),
            "eligible": metrics is not None,
        })
        if metrics is None:
            exclusions[f"ds000201 {condition}"] += 1
            continue
        records.append({
            "dataset": "ds000201", "tag": "1.0.3", "participant_id": participant,
            "session_id": session, "condition": condition, "source_file": source_file,
            "first_trial": 1, "last_trial": len(times), **metrics,
        })

    print(f"Stockholm PVT files without matching extra session-metadata rows: {sessions_without_extra_metadata}. "
          "Conditions use documented participant randomization and session labels.", flush=True)

    root = dataset_root("ds007605")
    participants = pd.read_csv(root / "participants.tsv", sep="\t").set_index("participant_id")
    epoc_metadata = json.loads((root / "participants.json").read_text())
    if epoc_metadata["pvt_reaction_time"]["Unit"] != "seconds":
        raise ValueError("EPOC participant reaction-time unit changed")
    if len(participants) != 98:
        raise ValueError("EPOC participant metadata count changed")
    discrepancies = []
    for path in pvt_event_files("ds007605"):
        participant = path.stem.split("_")[0]
        times = epoc_trials(pd.read_csv(path, sep="\t"))
        listed = participants.loc[participant, "pvt_reaction_time"]
        if pd.notna(listed):
            discrepancies.append(abs(float(np.nanmean(times)) - 1000 * float(listed)))
        quartile = len(times) // 4
        # These slices use scheduled trial order before sanitization, preserving
        # invalid or missed trial slots in the appropriate time-on-task segment.
        segments = (("EPOC Baseline", 0, len(times)),
                    ("Early Quartile", 0, quartile),
                    ("Late Quartile", len(times) - quartile, len(times)))
        for condition, start, end in segments:
            metrics = empirical_metrics(times[start:end])
            if metrics is None:
                exclusions[f"ds007605 {condition}"] += 1
                continue
            records.append({
                "dataset": "ds007605", "tag": "1.0.3", "participant_id": participant,
                "session_id": "main", "condition": condition,
                "source_file": path.relative_to(HERE.parent.parent).as_posix(),
                "first_trial": start + 1, "last_trial": end, **metrics,
            })
    if len(discrepancies) == 0 or np.median(discrepancies) > 2:
        raise ValueError("EPOC reconstructed button-press times do not match participant summary metadata")
    print(f"EPOC median absolute difference versus published mean RT: {np.median(discrepancies):.3f} ms",
          flush=True)
    print(FLICKER_EXCLUSION, flush=True)

    if not records:
        raise RuntimeError("No eligible empirical records")
    df = pd.DataFrame(records)
    df["baseline_reference"] = ""
    df["paired_included"] = False
    for column in ("baseline_mean_rt_ms", "baseline_sd_rt_ms", "baseline_cv", "z_session", "mental_battery"):
        df[column] = np.nan

    stockholm = df[df.dataset == "ds000201"]
    rested_cohort = cohort_reference(stockholm[stockholm.condition == "Rested"])
    for participant, group in stockholm.groupby("participant_id", sort=True):
        rested = group[group.condition == "Rested"]
        deprived = group[group.condition == "Sleep-Deprived"]
        if len(rested) == 1:
            reference = rested.iloc[0]
            # One rested visit provides the within-person reference distribution.
            assign_battery_scores(df, group.index,
                                  (reference.mean_rt_ms, reference.sd_rt_ms, reference.cv),
                                  "individual rested trial distribution")
        else:
            assign_battery_scores(df, group.index, rested_cohort, "rested cohort (no individual rested visit)")
        if len(rested) == 1 and len(deprived) == 1:
            df.loc[group.index, "paired_included"] = True

    epoc = df[df.dataset == "ds007605"]
    # All three EPOC summaries share a reference estimated from the eligible,
    # full-session cohort. Both quartiles therefore have the same reference.
    epoc_reference = cohort_reference(epoc[epoc.condition == "EPOC Baseline"])
    assign_battery_scores(df, epoc.index, epoc_reference, "EPOC full-session cohort")
    for participant, group in epoc.groupby("participant_id", sort=True):
        early = group[group.condition == "Early Quartile"]
        late = group[group.condition == "Late Quartile"]
        if len(early) == 1 and len(late) == 1:
            df.loc[early.index.union(late.index), "paired_included"] = True

    audit = pd.DataFrame(stockholm_audit)
    paired_ids = set(df.loc[(df.dataset == "ds000201") & df.paired_included, "participant_id"])
    audit["paired_included"] = audit.participant_id.isin(paired_ids)
    print_stockholm_audit(audit, metadata)
    print(f"EPOC full-session reference: mean RT={epoc_reference[0]:.6f} ms, "
          f"SD={epoc_reference[1]:.6f} ms, CV={epoc_reference[2]:.6f}", flush=True)
    print(f"Eligible subject/session/segment rows: {len(df)}; exclusions: {dict(exclusions)}.",
          flush=True)
    return df, audit


def paired_statistics(df: pd.DataFrame) -> pd.DataFrame:
    outcomes = ["mu_ms", "cv", "mental_battery", "tau_ms", "lapse_rate_pct"]
    rows = []
    for accession, reference_name, followup_name in (
        ("ds000201", "Rested", "Sleep-Deprived"),
        ("ds007605", "Early Quartile", "Late Quartile"),
    ):
        source = df[(df.dataset == accession) & df.paired_included]
        if source.empty:
            raise RuntimeError(f"No eligible pairs for {accession}")
        for outcome in outcomes:
            paired = source.pivot(index="participant_id", columns="condition", values=outcome)
            if paired.isna().any().any() or len(paired) < 2:
                raise RuntimeError(f"Incomplete paired sample for {accession} {outcome}")
            reference = paired[reference_name].to_numpy()
            comparison = paired[followup_name].to_numpy()
            difference = comparison - reference
            sd = difference.std(ddof=1)
            if sd <= 0:
                raise RuntimeError(f"Paired effect size is undefined for {accession} {outcome}")
            rows.append({
                "dataset": accession, "comparison": f"{followup_name} minus {reference_name}",
                "outcome": outcome, "n_pairs": len(paired), "mean_paired_difference": difference.mean(),
                "cohens_dz": difference.mean() / sd,
                "paired_t_p": stats.ttest_rel(comparison, reference).pvalue,
                "wilcoxon_p": stats.wilcoxon(comparison, reference, alternative="two-sided").pvalue,
            })
    return pd.DataFrame(rows)


def table3(df: pd.DataFrame, pairs: pd.DataFrame) -> pd.DataFrame:
    variables = ["mu_ms", "sigma_ms", "tau_ms", "cv", "mental_battery", "lapse_rate_pct"]
    rows = []
    for name in TABLE3_CONDITIONS:
        accession, condition = name.split(" (")
        condition = condition.removesuffix(")")
        sample = df[(df.dataset == accession) & (df.condition == condition)]
        if condition != "EPOC Baseline":
            sample = sample[sample.paired_included]
        if len(sample) < 2:
            raise RuntimeError(f"Insufficient data for {name}")
        row = {"dataset_condition": name, "n": len(sample)}
        for variable in variables:
            row[f"mean_{variable}"] = sample[variable].mean()
            row[f"sd_{variable}"] = sample[variable].std(ddof=1)
        row["pooled_lapse_rate_pct"] = 100 * sample.lapse_trials.sum() / sample.planned_trials.sum()
        if not np.isfinite([row[f"{stat}_{variable}"] for variable in variables
                            for stat in ("mean", "sd")]).all():
            raise RuntimeError(f"Invalid Table 3 numeric summary for {name}")
        if condition in {"Sleep-Deprived", "Late Quartile"}:
            tau = pairs[(pairs.dataset == accession) & (pairs.outcome == "tau_ms")].iloc[0]
            row["effect_size_or_ks_fit"] = f"paired tau dz={tau.cohens_dz:.6f}; t p={tau.paired_t_p:.6g}; Wilcoxon p={tau.wilcoxon_p:.6g}"
        else:
            row["effect_size_or_ks_fit"] = (
                f"mean KS D={sample.ks_D.mean():.6f}; median nominal KS p={sample.ks_p.median():.6f}"
            )
        rows.append(row)
    return pd.DataFrame(rows)


def exgaussian_mle(values: np.ndarray) -> tuple[float, bool]:
    """Efficient standardized ex-Gaussian MLE with the analytic score.

    The density is scipy.stats.exponnorm with loc=mu, scale=sigma,
    K=tau/sigma. Analytic gradients permit hundreds of thousands of fits.
    A failed bounded optimizer is retried with SciPy's general MLE.
    """
    center, scale = float(values.mean()), float(values.std(ddof=0))
    if scale <= 0:
        raise RuntimeError("Degenerate simulated RT sample")
    x = (values - center) / scale
    skewness = np.mean(x ** 3)
    tau0 = np.clip(np.cbrt(max(0.0, skewness) / 2), 0.1, 0.95)
    initial = [-tau0, np.log(np.sqrt(max(0.05, 1 - tau0 ** 2))), np.log(tau0)]

    def objective(params: np.ndarray) -> tuple[float, np.ndarray]:
        mu, log_sigma, log_tau = params
        sigma, tau = np.exp(log_sigma), np.exp(log_tau)
        r = (x - mu) / sigma
        q = sigma / tau
        v = r - q
        log_cdf = special.log_ndtr(v)
        mills = np.exp(-0.5 * v * v - 0.5 * math.log(2 * math.pi) - log_cdf)
        log_pdf = -log_tau + 0.5 * q * q - q * r + log_cdf
        gradient = np.array([
            np.sum(1 / tau - mills / sigma),
            np.sum(q * q - mills * (r + q)),
            np.sum(-1 + q * r - q * q + mills * q),
        ])
        return -float(log_pdf.sum()), -gradient

    result = optimize.minimize(
        objective, initial, method="L-BFGS-B", jac=True,
        bounds=[(-8, 3), (-5, 2), (-5, 2)],
        options={"maxiter": 200, "ftol": 1e-9, "gtol": 1e-6},
    )
    if result.success and np.isfinite(result.x).all():
        return float(np.exp(result.x[2]) * scale), False
    shape, _, sigma = stats.exponnorm.fit(values)
    tau = shape * sigma
    if not np.isfinite(tau) or tau <= 0:
        raise RuntimeError(f"Ex-Gaussian MLE failed after retry: {result.message}")
    return float(tau), True


def rolling_battery(features: np.ndarray, eligible: np.ndarray) -> np.ndarray:
    """Original Table 2 scoring operationalization retained for reproducibility."""
    # Table 2 used the original Core 80-centered rolling score. The revised
    # empirical Paper §4.4 score is implemented separately above.
    scores = np.full(eligible.shape, np.nan)
    for slot in range(eligible.shape[1]):
        active = eligible[:, slot]
        prior = eligible[:, max(0, slot - 14):slot]
        history = features[:, max(0, slot - 14):slot, :]
        counts = prior.sum(axis=1)
        values = np.where(prior[:, :, None], history, 0)
        denominator = np.maximum(counts, 1)[:, None]
        mean = values.sum(axis=1) / denominator
        variance = (values ** 2).sum(axis=1) / denominator - mean ** 2
        sd = np.sqrt(np.maximum(variance, 0))
        z = (features[:, slot, :] - mean) / np.maximum(sd, FLOORS)
        score = np.clip(80 - 15 * (z @ WEIGHTS), 0, 100)
        scores[active, slot] = np.where(counts[active] > 0, score[active], 80.0)
    return scores


def fit_mixed_model(frame: pd.DataFrame, outcome: str) -> tuple[float, float, int]:
    formula = f"{outcome} ~ sleep_debt + circadian_nadir + practice + null_predictor"
    model = smf.mixedlm(formula, frame, groups=frame["participant"])
    issues = []
    for method in ("lbfgs", "powell"):
        try:
            with warnings.catch_warnings(record=True) as caught:
                warnings.simplefilter("always")
                fit = model.fit(reml=False, method=method, maxiter=300, disp=False)
            p = fit.pvalues[["sleep_debt", "null_predictor"]].to_numpy()
            covariance = float(fit.cov_re.iloc[0, 0])
            problematic = any("singular" in str(w.message).lower() for w in caught)
            if fit.converged and np.isfinite(p).all() and (method == "powell" or not problematic) and covariance >= 0:
                return float(p[0]), float(p[1]), int(method != "lbfgs")
            issues.append(f"{method}: converged={fit.converged}, covariance={covariance}, warnings={[str(w.message) for w in caught]}")
        except (np.linalg.LinAlgError, ValueError, RuntimeError) as error:
            issues.append(f"{method}: {error}")
    raise RuntimeError(f"MixedLM convergence failed for {outcome}: {'; '.join(issues)}")


def simulate_replicate(condition_index: int, replicate: int) -> dict:
    """Generate all 168,000 scheduled RTs before applying dropout and trial noise."""
    condition, attrition, noisy = CONDITIONS[condition_index]
    base_rng = np.random.default_rng(np.random.SeedSequence([SEED, replicate]))
    noise_rng = np.random.default_rng(np.random.SeedSequence([SEED, replicate, condition_index, 1]))
    slots = DAYS * SESSIONS_PER_DAY
    day = np.arange(slots) // SESSIONS_PER_DAY
    period = np.arange(slots) % SESSIONS_PER_DAY
    practice = 25 * np.exp(-day / 7)
    nadir_period = base_rng.integers(0, 2, size=(N_SUBJECTS, 1))
    circadian = (period[None, :] == nadir_period).astype(float)
    debt_daily = base_rng.random((N_SUBJECTS, DAYS)) < 0.25
    debt = np.repeat(debt_daily, SESSIONS_PER_DAY, axis=1)
    spikes = np.repeat(base_rng.uniform(30, 90, (N_SUBJECTS, DAYS)) * debt_daily,
                       SESSIONS_PER_DAY, axis=1)
    mu = 260 + base_rng.normal(0, 20, (N_SUBJECTS, 1)) + practice[None, :] + 15 * circadian
    true_tau = np.maximum(5, 40 + base_rng.normal(0, 10, (N_SUBJECTS, 1)) + 8 * circadian + spikes)
    shape = (N_SUBJECTS, slots, TRIALS_PER_SESSION)
    trials = base_rng.normal(mu[:, :, None], 35, shape) + base_rng.exponential(true_tau[:, :, None], shape)
    null_predictor = base_rng.normal(size=(N_SUBJECTS, slots))
    if noisy:
        errors = noise_rng.random(shape)
        trials = np.where(errors < 0.05, noise_rng.uniform(50, 149, shape), trials)
        trials = np.where((errors >= 0.05) & (errors < 0.08), noise_rng.uniform(2001, 3000, shape), trials)
    # Participant-level monotone attrition after the initial seven-day baseline.
    dropout = noise_rng.random(N_SUBJECTS) < attrition
    dropout_day = np.where(dropout, noise_rng.integers(7, DAYS, N_SUBJECTS), DAYS)
    observed = day[None, :] < dropout_day[:, None]
    mask = valid_mask(trials)
    counts = mask.sum(axis=2)
    eligible = observed & (counts / TRIALS_PER_SESSION >= VALID_THRESHOLD)
    n = np.maximum(counts, 1)
    mean = np.where(mask, trials, 0).sum(axis=2) / n
    sd = np.sqrt(np.maximum(0, np.where(mask, (trials - mean[:, :, None]) ** 2, 0).sum(axis=2) / n))
    cv = np.divide(sd, mean, out=np.zeros_like(sd), where=mean > 0)
    timeout = (trials > MAX_RT).mean(axis=2)
    features = np.stack([mean, cv, timeout], axis=-1)
    scores = rolling_battery(features, eligible)
    if not np.isfinite(scores[eligible]).all():
        raise RuntimeError("Missing mental battery scores for eligible simulation sessions")

    participant, slot = np.nonzero(eligible)
    tau_hat = np.empty(len(participant))
    fallbacks = 0
    for i, (p, s) in enumerate(zip(participant, slot)):
        tau_hat[i], fallback = exgaussian_mle(trials[p, s, mask[p, s]])
        fallbacks += int(fallback)
    if not np.isfinite(tau_hat).all():
        raise RuntimeError("Non-finite simulated tau estimates")
    recovery_error = tau_hat - true_tau[participant, slot]
    frame = pd.DataFrame({
        "participant": participant, "tau": tau_hat, "raw_rt": mean[participant, slot],
        "sleep_debt": debt[participant, slot].astype(float),
        "circadian_nadir": circadian[participant, slot], "practice": practice[slot],
        "null_predictor": null_predictor[participant, slot],
        "mental_battery": scores[participant, slot],
    })
    tau_p, null_p, tau_retry = fit_mixed_model(frame, "tau")
    raw_p, _, raw_retry = fit_mixed_model(frame, "raw_rt")
    return {
        "condition_index": condition_index, "replicate": replicate, "condition": condition,
        "tau_recovery_bias_ms": recovery_error.mean(),
        "tau_recovery_rmse_ms": np.sqrt(np.mean(recovery_error ** 2)),
        "tau_detected": tau_p < 0.05, "raw_detected": raw_p < 0.05, "null_detected": null_p < 0.05,
        "eligible_sessions": len(participant), "observed_sessions": int(observed.sum()),
        "retired_participants": int(dropout.sum()), "mle_retries": fallbacks, "lmm_retries": tau_retry + raw_retry,
    }


def monte_carlo(replicates: int, workers: int) -> pd.DataFrame:
    start = time.monotonic()
    completed = []
    with ProcessPoolExecutor(max_workers=workers) as executor:
        jobs = [executor.submit(simulate_replicate, condition, replicate)
                for condition in range(len(CONDITIONS)) for replicate in range(replicates)]
        for job in as_completed(jobs):
            completed.append(job.result())
            if len(completed) % 10 == 0 or len(completed) == len(jobs):
                print(f"Monte Carlo: {len(completed)}/{len(jobs)} replicates, {time.monotonic() - start:.1f}s",
                      flush=True)
    detail = pd.DataFrame(completed).sort_values(["condition_index", "replicate"])
    rows = []
    for condition, group in detail.groupby("condition_index", sort=True):
        if len(group) != replicates or group.replicate.nunique() != replicates:
            raise RuntimeError("Missing or duplicated Monte Carlo replicates")
        rows.append({
            "simulated_condition": CONDITIONS[condition][0], "replicates": len(group),
            "tau_recovery_bias_ms": group.tau_recovery_bias_ms.mean(),
            "tau_recovery_rmse_ms": np.sqrt(np.mean(group.tau_recovery_rmse_ms ** 2)),
            "lmm_power_tau_pct": 100 * group.tau_detected.mean(),
            "lmm_power_raw_rt_pct": 100 * group.raw_detected.mean(),
            "empirical_false_positive_rate_pct": 100 * group.null_detected.mean(),
        })
        print(f"{CONDITIONS[condition][0]}: mean eligible {group.eligible_sessions.mean():.1f}, "
              f"mean observed {group.observed_sessions.mean():.1f}, mean dropout {group.retired_participants.mean():.2f}, "
              f"MLE retries={group.mle_retries.sum()}, MixedLM retries={group.lmm_retries.sum()}", flush=True)
    return pd.DataFrame(rows)


def write_csv(frame: pd.DataFrame, name: str) -> None:
    if frame.empty or frame.isna().any().any():
        raise RuntimeError(f"{name} has empty data or unexpected NaNs")
    for column in frame.select_dtypes(include=np.number):
        if not np.isfinite(frame[column]).all():
            raise RuntimeError(f"{name}: non-finite values in {column}")
    if frame.astype(str).eq("").any().any():
        raise RuntimeError(f"{name} contains empty fields")
    RESULTS.mkdir(parents=True, exist_ok=True)
    destination = RESULTS / name
    temporary = destination.with_suffix(".tmp")
    frame.to_csv(temporary, index=False, float_format="%.9g")
    temporary.replace(destination)
    print(f"Wrote {destination.relative_to(HERE.parent.parent)} ({len(frame)} rows)", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replicates", type=int, default=100, help="Monte Carlo replicates per condition")
    parser.add_argument("--workers", type=int, default=min(10, os.cpu_count() or 1))
    parser.add_argument("--skip-download", action="store_true", help="Reuse previously downloaded pinned snapshots")
    parser.add_argument("--empirical-only", action="store_true", help="Run Table 3 and paired statistics only")
    parser.add_argument("--simulation-only", action="store_true", help="Run Table 2 only")
    args = parser.parse_args()
    if args.replicates < 1 or args.workers < 1 or (args.empirical_only and args.simulation_only):
        parser.error("Use positive replicates/workers and select at most one analysis mode.")
    if not args.simulation_only:
        if not args.skip_download:
            download_inputs()
        subjects, audit = subject_metrics()
        comparisons = paired_statistics(subjects)
        empirical = table3(subjects, comparisons)
        write_csv(subjects, "openneuro_subject_metrics.csv")
        write_csv(audit, "stockholm_pvt_file_audit.csv")
        write_csv(comparisons, "openneuro_paired_comparisons.csv")
        write_csv(empirical, "table3_openneuro_validation.csv")
        print(comparisons.to_string(index=False), flush=True)
        print(empirical.to_string(index=False), flush=True)
    if not args.empirical_only:
        result = monte_carlo(args.replicates, args.workers)
        write_csv(result, "table2_monte_carlo.csv")
        print(result.to_string(index=False), flush=True)


if __name__ == "__main__":
    main()
