# BrainHUD

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25505502.svg)](https://doi.org/10.5281/zenodo.25505502)

**BrainHUD: Mental Battery Test** is an open-science, on-device iOS research and wellness application for within-person reaction-time and working-memory measurements. Its scientific core is a standalone Swift package, with reproducible tests and machine-readable raw measurements.

BrainHUD is not a medical device. The Mental Battery score is an experimental wellness measure. Psychometric validity and the relationship between performance and sleep remain research questions.

- Author: Anupam Bharti · [ORCID](https://orcid.org/0009-0001-8420-008X)
- **Preprint:** [Zenodo v2.0 (`10.5281/zenodo.25531279`)](https://doi.org/10.5281/zenodo.25531279) · [All versions (`10.5281/zenodo.25523167`)](https://doi.org/10.5281/zenodo.25523167)
- License: [MIT](LICENSE), 2026
- App: iOS 17+, Swift 5.9+ (Swift 5 language mode), SwiftUI, SwiftData
- Bundle ID: `com.technoforbes.BrainHUD`

## Architecture

```mermaid
flowchart TD
    User[Participant] --> App[SwiftUI + Observable view models]
    App --> Timing[Display link + touch capture]
    Timing --> Core[BrainHUDCore]
    Core --> Filter[Trial sanitization]
    Filter --> Analysis[Rolling baseline / CV / ex-Gaussian MLE / score]
    Analysis --> Store[(SwiftData protected local store)]
    Store --> Insights[Swift Charts]
    Store --> Export[CSV / JSON files]
    App --> Benchmark[10,000-interval hardware benchmark]
    Benchmark --> CSV[hardware_benchmark.csv]
    Health[(Apple Health sleep, optional)] --> Insights
    Analysis --> Briefing[Tier / streak / sector]
    Briefing --> AURA[Offline AURA briefing]
```

| Directory | Purpose |
| --- | --- |
| `Packages/BrainHUDCore` | Deterministic offline Swift psychometrics, timing, benchmark statistics, export, and XCTest |
| `App/BrainHUD` | Native iPhone app with a local package dependency and Xcode project |
| `Validation/python` | Pinned OpenNeuro and Monte Carlo validation pipeline |
| `Backend/cloud-run-aura-proxy` | Reserved for the optional future Cloud Run AURA integration |

## Build and test

Prerequisites: Xcode with an iOS Simulator runtime and Swift 5.9 or later.

```sh
cd Packages/BrainHUDCore
swift test
```

Open `App/BrainHUD/BrainHUD.xcodeproj` in Xcode and select the BrainHUD scheme. To build from the repository root:

```sh
xcodebuild -project App/BrainHUD/BrainHUD.xcodeproj \
  -scheme BrainHUD -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

The checked-in app project uses automatic signing for Anupam Bharti's Apple developer team. For another developer's physical device, select their development team and unique bundle identifier. The project can be regenerated from `App/BrainHUD/project.yml` using XcodeGen.

## Measurement and scoring protocol

- First-run calibration lasts 45 seconds. Subsequent psychomotor vigilance tasks run for a selectable 30–90 seconds. Random interstimulus delays are 2–10 seconds, or 4–10 seconds when the preceding response exceeds 450 ms or the latest score is below 50. Only trials whose complete response window fits are scheduled. The short 2-back task has two unscored warm-up letters.
- Stimulus state changes are synchronized to a CADisplayLink callback. The monotonic software onset and UIKit touch-down timestamp use `CACurrentMediaTime()`. The display link requests a 60 Hz cap or the 80–120 Hz ProMotion range, depending on screen capability. The session records the nominal 60/120 Hz class inferred from median target cadence.
- RT below 150 ms is anticipatory, and above 2,000 ms or absent at the deadline is a timeout. A press before onset retains its actual response timestamp with absent onset/RT. Interrupted pending trials record structural missingness. Raw RTs are never imputed. Scored sessions must complete without interruption and have at least 80% valid trials. Interrupted sessions are explicitly flagged and retained for research exports.
- Population standard deviation is used for session statistics, including CV = SD / mean. The baseline is the preceding seven 24-hour periods of the same participant's eligible vigilance and calibration sessions. Its current session is excluded. Z = (x − baseline mean) / baseline SD.
- The initial experimental Mental Battery operationalization uses latency, variability, and timeout fraction as three risk-oriented components. The weighted z-score is transformed to clamp(80 − 15 × (0.40zRT + 0.40zCV + 0.20zTimeout), 0, 100). SD floors (20 ms, 0.05 CV, 0.05 timeout fraction) prevent division by zero and unstable single-session baselines. The first eligible session receives the reference score of 80. Memory trials do not enter this composite. Score bands are Ready (80–100), Caution (50–<80), and Recovery (<50).
- Ex-Gaussian MLE is optimized using Nelder–Mead with method-of-moments initialization and positive log-scale parameters. Fits require at least eight valid RTs. Estimates are calculated from valid trial arrays during export. The seeded synthetic recovery test checks known parameters.

These initial scoring choices and dispersion floors are implementation assumptions for later empirical validation.

## Table 1 hardware benchmark

In the app, open **Settings & Research → Run Hardware Timing Benchmark**. Select 60 Hz Cap or 120 Hz ProMotion on a supported device, then start the benchmark. The runner collects 10,000 positive consecutive display intervals (10,001 callbacks), cancelling if the app leaves the foreground. Each completed run can be shared as `hardware_benchmark.csv`.

| CSV field | Definition |
| --- | --- |
| `target_interval_ms` | 1,000 / requested target Hz |
| `observed_mean_interval_ms`, `observed_sd_interval_ms` | Mean and population SD of successive display-link timestamp intervals |
| `dropped_frame_percent` | Estimated missing target frames, using rounded observed interval / target interval, divided by estimated total expected frames |
| `timer_jitter_sd_ms` | Population SD of successive callback-clock intervals minus successive display-clock intervals |
| `effective_latency_floor_ms` | Mean observed interval, representing one effective frame period |

### Automated physical-device run

Launch an installed, signed Release build on a paired physical ProMotion iPhone with the argument `--auto-benchmark`. For example:

```sh
xcrun devicectl device process launch --device <DEVICE_UDID> \
  --terminate-existing --console com.technoforbes.BrainHUD -- --auto-benchmark
```

The dedicated foreground screen runs 60 Hz Standard followed by 120 Hz ProMotion, with 10,000 measured intervals per mode. It disables idle sleep during measurement, restores the previous idle timer setting afterward, and aborts on interruption. Low Power Mode must be off. The automation rejects a simulator and a display reporting less than 120 Hz.

The app writes both completed rows to `Documents/hardware_benchmark.csv` and emits the identical CSV between `===CSV_START===` and `===CSV_END===` on stdout. The automatic export includes the physical device hardware identifier, iOS version, maximum display refresh rate, and Low Power Mode status. The Table 1 schema uses `device_display_mode`, `target_interval_ms`, `observed_interval_mean_ms`, `observed_interval_sd_ms`, `dropped_frame_rate_pct`, `software_timer_jitter_sd_ms`, and `effective_latency_floor_ms`, defined as above.

Retrieve a completed run with:

```sh
mkdir -p Validation/results
xcrun devicectl device copy from --device <DEVICE_UDID> \
  --domain-type appDataContainer \
  --domain-identifier com.technoforbes.BrainHUD \
  --source Documents/hardware_benchmark.csv \
  --destination Validation/results/hardware_benchmark.csv
```

The first physical-device run is preserved in [Validation/results/hardware_benchmark.csv](Validation/results/hardware_benchmark.csv). It was collected on an iPhone 17 Pro Max (iPhone18,2), iOS 27.3, on December 21, 2026, using the signed Release build with Low Power Mode disabled. Both modes completed 10,000 measured intervals. The app-container CSV was verified against the console export.

Adaptive refresh and system scheduling can affect the estimated missing target-frame percentage. Record device model, OS version, power mode, and thermal conditions alongside physical-device runs. A display link measures software/display scheduling cadence. Actual glass onset or physical touch-to-photon latency requires external instrumentation. Simulator measurements should be kept out of the paper's physical hardware table.

## Research export and privacy

Settings provides separate CSV and JSON exports, each containing `sessions` and `raw_trials` files. Session, trial, and participant identifiers are random UUIDv4 values. The data include timestamps, refresh class, trial status, interruption flags, validity gate, descriptive metrics, fitted distribution parameters where available, and computed scores. Absent RTs remain empty in CSV and absent in JSON.

Sessions are stored locally in SwiftData with complete file protection. Optional Apple Health access reads sleep analysis only, for on-device chart overlays, and the app works without Health access. The core and offline AURA provider have no network or LLM dependency. The future briefing interface receives only battery tier, streak, and sector. Deleting local data clears sessions and rotates the anonymous participant identifier.

## Validation

The Swift package tests cover filtering boundaries, structural missingness and the completion gate, seven-day baseline arithmetic and z-scores, Mental Battery bounds, seeded ex-Gaussian recovery, benchmark math, and anonymous exports.

### Reproduce Tables 2 and 3

Run the following commands from the repository root using Python 3.12.

```sh
cd Validation/python
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python validate_brainhud.py --replicates 100 --workers 10
```

The script uses pinned OpenNeuro versions, writes summaries under `Validation/results/`, and checks each CSV for empty fields and unexpected non-finite values. The raw snapshots and virtual environment are ignored by Git. The downloader selects only relevant PVT event tables, task/participant/session metadata, and the small mandatory BIDS documentation retrieved by openneuro-py. Imaging, EEG, derivatives, and sourcedata are excluded. Use `--skip-download` to reuse the pinned local cache.

### Table 3 — Secondary empirical analysis (audited)

Run only the empirical analysis against the cached pinned snapshots.

```sh
cd Validation/python
.venv/bin/python validate_brainhud.py --skip-download --empirical-only
```

- Stockholm Sleepy Brain, [ds000201 v1.0.3](https://doi.org/10.18112/openneuro.ds000201.v1.0.3). All 171 PVT inputs are `sub-*_ses-*_task-PVT_events.tsv` files under the behavioral directories. The event files alternate stimulus onset and response-time rows. The participant dictionary defines `Sl_cond=1` as deprivation before the first session and `Sl_cond=2` as deprivation before the second session (40 and 46 participants respectively). The original condition assignment was verified against that dictionary and both visit labels. There are 85 complete eligible pairs and one additional rested visit (sub-9095). Table 3 and paired tests use complete pairs. The complete filename/condition audit includes each source path, raw and sanitized mean RT, trial counts, and lapse rates.
- EPOC, [ds007605 v1.0.3](https://doi.org/10.18112/openneuro.ds007605.v1.0.3). The main block contains 50 `Trial start` and `BP` marker pairs per participant, following an initial practice block. All 97 available PVT recordings pass the eligibility gate. The median absolute difference between reconstructed raw mean RT and the participant table's published mean is 0.045 ms. The early and late quartiles are the first and last floor(50/4) = 12 scheduled trials (trials 1–12 and 39–50), selected before sanitization. All 97 participants have eligible paired quartiles.
- Multisensory Flicker, [ds006222 v1.0.1](https://doi.org/10.18112/openneuro.ds006222.v1.0.1), is excluded from Table 3. An earlier audit of its 70 EEG event files and 69 participants found 20,116 adjacent stimulus-on/off pairs with a median separation of 203.125 ms, consistent with the study's programmed 200 ms red-dot exposure. The separate PsychoPy reaction-key latencies required by the authors' behavioral analysis are absent from the released files. The evidence is the [published task protocol](https://doi.org/10.1162/IMAG.a.1229) and the [authors' behavioral data-loading code](https://github.com/singerlabgt/FlickerEEGAttention_HealthyAdults_Manuscript/blob/main/Behavior%20Analysis/dataframe_creation.py). EPOC provides the real early/late comparison.

All available RTs are converted to milliseconds when the median is below 10. Sessions and quartiles use the BrainHUD filter (150–2,000 ms inclusive), ≥80% validity threshold, population CV, and SciPy ex-Gaussian MLE (minimum eight valid trials). An observed lapse is any finite raw RT above 500 ms, including responses above 2,000 ms. Stockholm has observed raw responses as long as 3,932 ms. Lapse percentages use all original trial slots as the denominator. Missing responses count against accuracy and are recorded as timeouts. The table reports the mean and sample SD of individual lapse percentages along with the pooled trial lapse percentage. Descriptive KS D and nominal p-values are computed against the fitted distributions. Since each KS test reuses its fitting sample, interpret the p-values descriptively. Across-subject summaries use sample SD.

#### Revised Paper §4.4 Mental Battery

The original empirical scores used the initial Core 80-centered reference score, which made the rested and EPOC baseline rows constant. The revised empirical analysis implements the paper's specified formula.

```text
Z_session = (mean_valid_session_RT - baseline_mean_RT) / baseline_RT_SD
Acc_session = count(150 ms <= RT <= 500 ms) / original trial count

MB_score = clamp(
    100 - (0.40 * Z_session
           + 0.40 * ((CV_session - CV_baseline) / CV_baseline) * 50
           + 0.20 * (1 - Acc_session) * 100),
    0, 100
)
```

This definition penalizes both invalid trials and valid lapses through measured accuracy. For Stockholm, each participant's rested trial mean, population SD and CV form a retrospective within-person reference for both crossover visits. With one rested visit, the trial SD supplies the reference dispersion. The rested score still depends on the participant's measured accuracy. The unpaired session is scored and retained at subject level.

For EPOC, the reference is the arithmetic mean and population SD of the 97 eligible full-session mean RTs, plus the arithmetic mean of their session CVs. Full sessions and both quartiles use this common cohort reference (mean RT 328.542926 ms, SD 57.275511 ms, CV 0.165578). Each subject/segment row records its actual reference parameters, Z-score, accuracy and score.

Paired comparisons report Cohen's d_z (mean within-person difference divided by its sample SD), two-sided paired t-tests and Wilcoxon signed-rank tests for Gaussian μ, CV, Mental Battery, ex-Gaussian τ, and lapse rate in percentage points. The direction is sleep-deprived minus rested or late minus early. P-values are unadjusted exploratory statistics.

The outputs are [Table 3](Validation/results/table3_openneuro_validation.csv), [subject/session/segment metrics](Validation/results/openneuro_subject_metrics.csv), [paired comparisons](Validation/results/openneuro_paired_comparisons.csv), and [all Stockholm input filenames and crossover mappings](Validation/results/stockholm_pvt_file_audit.csv).

### Table 2 — Monte Carlo longitudinal validation

The fixed seed is 20261221. Each replicate generates all 168,000 scheduled trials (50 participants × 42 days × two sessions × 40 trials). The committed run uses 100 replicates per condition (50.4 million scheduled trials). The latent baseline is ex-Gaussian μ=260 ms, σ=35 ms, τ=40 ms. Participant-level Gaussian random shifts have SDs of 20 ms for μ and 10 ms for τ. Practice adds 25 exp(−day/7) ms to μ. The randomly assigned circadian nadir session adds 15 ms to μ and 8 ms to τ. Sleep debt occurs on 25% of participant-days, with a uniform 30–90 ms τ spike on those days. The same latent replicates are used for each condition with independent error/attrition draws.

The noisy conditions independently replace 5% of trials with uniform 50–149 ms anticipations and 3% with uniform 2,001–3,000 ms timeouts. Attrition is participant-level monotone dropout with probabilities 15% and 30%, with a uniform dropout day from day 7 to day 41 (zero-indexed). Thus the percentages refer to participants leaving, and the fraction of absent scheduled sessions is smaller. Absent sessions and invalid trials are excluded without RT imputation. Eligible sessions use the preceding fourteen half-day slots as the seven-day rolling baseline, with population SD floors and the original Core 80-centered Mental Battery operationalization described in the measurement and scoring protocol. This verified Table 2 run predates the revised empirical Paper §4.4 score.

The efficient per-session maximum-likelihood optimizer uses the same ex-Gaussian density as SciPy exponnorm, analytic gradients in standardized coordinates, method-of-moments initialization, and bounded positive scale parameters. Failed fits are retried with SciPy's MLE. Recovery compares estimated τ to the individual session's simulated true τ. Bias is averaged across replicates and RMSE is the square root of the mean replicate MSE.

Power is the percentage of replicates with a two-sided Wald p-value below 0.05 for the sleep-debt indicator in a maximum-likelihood random-intercept mixed-effects model (participant grouping), controlling for circadian nadir, practice, and an independent standard-normal null predictor. Separate models use estimated τ and raw mean RT as outcomes. The τ model's null-predictor rejection rate estimates empirical false positives. A failed or singular initial L-BFGS fit is retried with Powell optimization, and unresolved failures abort the pipeline. All completed replicates are retained. The simulated study design yields high power for both measures.

The output is [Table 2](Validation/results/table2_monte_carlo.csv). The preprint DOI remains pending.
