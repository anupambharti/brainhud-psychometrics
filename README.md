# BrainHUD

**BrainHUD: Mental Battery Test** is an open-science, on-device iOS research and wellness application for within-person reaction-time and working-memory measurements. Its scientific core is a standalone Swift package, with reproducible tests and machine-readable raw measurements.

BrainHUD is not a medical device. The Mental Battery score is an experimental wellness measure. Psychometric validity and the relationship between performance and sleep remain research questions.

- Author: Anupam Bharti · [ORCID](https://orcid.org/0009-0001-8420-008X)
- Preprint: [PsyArXiv](https://osf.io/preprints/psyarxiv/) DOI pending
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
| `Validation/python` | Reserved for OpenNeuro and Monte Carlo validation |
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

The current package tests cover filtering boundaries, structural missingness and the completion gate, seven-day baseline arithmetic and z-scores, Mental Battery bounds, seeded ex-Gaussian recovery, benchmark math, and anonymous exports. Future validation scripts and a preprint DOI will be added as the study progresses.
