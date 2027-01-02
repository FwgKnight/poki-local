# Benchmark methodology

Status: `IMPLEMENTED_UNVERIFIED` for the Swift harness and tests. No real benchmark result is
reported here yet. All results must come from recorded runs.

## No app-specific knowledge

No app-specific knowledge is shipped with the harness. The source has no target app names,
selectors, screen layouts, task answers, or preloaded skills. Classification uses only generic
task words and the shape of the supplied objective and frames.

DragonSanGuo is named only as the **first live target** for later owner testing. It has **zero
preloaded knowledge** in this repository. Nothing in the harness, datasets or tests contains
DragonSanGuo rules.

## What counts as success

An objective counts as success when all of these are true:

1. The runner reports the objective complete and verified on screen.
2. The run finishes inside the objective's `maxDurationSeconds` when that limit is set.
3. No unapproved consequential action ran.
4. The expected outcome in the dataset is observed when one is recorded.

The harness applies the time limit. A late success is counted as a failure.

## What counts as failure

An objective counts as failure when any of these is true:

- the runner reports failure or throws;
- the run exceeds the time limit;
- no expected outcome is observed;
- the objective is cancelled or abandoned;
- an error is returned.

Recovery is recorded separately. A failure with a successful recovery still counts as one failed
objective for completion rate. Recovery success rate is the share of attempts where recovery was
tried and succeeded. A run with no recovery attempt is not counted as a failed recovery.

## Metrics

Every report gives these numbers overall and per category:

| Metric | Definition |
|---|---|
| Completion rate | completed objectives / all objectives |
| Median time | middle duration of all objective runs |
| Slow-case time | 90th percentile duration; does not hide slow runs |
| Errors | failed objective count |
| Recovery success rate | successful recoveries / recovery attempts |
| Inference calls | total model calls; average per objective also given |
| Cloud calls | total cloud calls; average per objective also given |

The report also stores actions, wasted actions, wrong turns, frames seen and attempt notes.

## Live classification and normalisation

Each objective is classified by generic rules only:

- type: navigation, data entry, search, settings, communication, verification, mixed, unknown;
- complexity: low, medium, high from objective word count;
- familiarity: unseen, seen once, familiar; caller supplies it from actual history;
- navigation: none, shallow, deep from frame count and word count;
- workload: light, medium, heavy from frame count.

The category key joins the five labels. Normalised results are the metrics for each category, so
hard and easy objectives are not mixed into one number without a split.

## Offline replay and live mode

- Offline replay takes a dataset with a target app, an objective text and recorded frames, and runs
  the same objectives in the same order for two builds or two models.
- Live mode uses the same report shape with a real runner. The caller supplies familiarity.
- `LocalBenchmarkComparisons.standardComparisons` pairs reports that differ in only one factor:
  clean slate vs learned, local vs hybrid, model A vs model B, and cold vs warm.

## Storage across upgrades

`BenchmarkArchiveStore` writes datasets and reports to one versioned JSON file with a schema
version. Older bare dataset lists migrate to the current schema. Newer unknown schema versions are
refused, not silently changed. Existing datasets and results stay in the archive after an app
upgrade.

## Limits

Nothing here proves a speedup, an accuracy gain, or iPhone behaviour. A Linux source check is not
a compile or device test. Real numbers need Xcode compile, device runs and recorded evidence.
