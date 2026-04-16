# EEP LEAD Updated 2024 Estimate

## Purpose
Produces an updated "LEAD 2024 (EEP Estimate)" dataset using 2020-2024 ACS 5-year PUMS microdata — the same source DOE uses to build LEAD. This fills the 2+ year gap between DOE LEAD releases (latest: 2022 vintage) by applying a PUMS Direct Update methodology that captures real changes in energy costs (electricity, gas, and other fuels), income, and housing stock from actual survey data rather than projections.

The key improvement over EEP's current projection approach: gas and other fuel costs (GASP, FULP) come directly from 2024 PUMS self-reports, not held constant at 2022 levels.

## Type
Research (consumes data — reads from Data/ and Cleaned_Data/)

## Status
Active — initial implementation

## Data Dependencies

| Data | Path | Notes |
|------|------|-------|
| 2020-2024 PUMS household files | `../../../Data/us_census/pums/2024_5yr/` | ~5-10 GB; download via 01_collect_pums.R |
| PUMA cohort summaries (Step 2 output) | `../../../Cleaned_Data/us_census/pums/` | Written by 02_process_pums_energy.R |
| ACS tract marginals (Step 3 output) | `../../../Data/us_census/acs/2024/tract/` | Collected via acs_collector.R in 03_collect_acs_tract_marginals.R |
| DOE LEAD 2022 (validation baseline) | `../../../Cleaned_Data/doe/lead/` | Official DOE data for comparison |
| Final EEP LEAD 2024 output | `../../../Cleaned_Data/doe/lead_eep_2024/` | Written by 05_assemble_national_dataset.R |

**ACS tables needed (tract level, 2024):**
- B25003 — Tenure
- B25024 — Units in structure by tenure
- B25040 — House heating fuel
- B25034 — Year structure built
- C17002 — Ratio of income to poverty level

## Key Files

| Script | Purpose |
|--------|---------|
| `R/01_collect_pums.R` | Download 2020-2024 PUMS household files from Census FTP |
| `R/02_process_pums_energy.R` | Compute PUMA-level cohort energy cost / income summaries |
| `R/03_collect_acs_tract_marginals.R` | Pull ACS published tables at tract level for all states |
| `R/04_pums_to_tract_allocation.R` | Allocate PUMA summaries to census tracts using ACS marginals |
| `R/04a_calibrate_electricity.R` | Apply EIA 861 utility-level calibration to electricity costs |
| `R/04b_calibrate_gas.R` | Apply EIA 176 state-level calibration to gas costs |
| `R/04c_build_national_parquet.R` | Consolidate all per-state CSVs into a single national Parquet |
| `R/05_assemble_national_dataset.R` | Combine state files into national dataset matching DOE LEAD schema |
| `R/06_validation.R` | Compare against 2022 DOE LEAD and ACS aggregate benchmarks |
| `R/07_methodology_comparison.R` | DOE IPF vs. EEP PUMS Direct comparison document |

Run scripts in numbered order (01 → 07), with 04a, 04b, and 04c run after 05: 05 → 04a → 04b → 04c → 06. Scripts 01 and 02 are duplicates of the pipeline-core versions (same logic, same paths) — maintained here for public reproducibility.

## Outputs

| File | Description |
|------|-------------|
| `../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv` | EEP LEAD 2024 estimates, one file per state (DOE LEAD-compatible schema) |
| `../../../Cleaned_Data/doe/lead_eep_2024/census_tract-lead-2024-national.parquet` | Consolidated national Parquet (all states; Snappy-compressed; produced by 04c) |
| `outputs/06_validation_report.csv` | State-level comparison of EEP LEAD 2024 vs. DOE LEAD 2022 |
| `outputs/07_methodology_comparison.md` | Narrative comparison of IPF vs. PUMS Direct approaches |
| `plots/` | State-level change maps and distribution comparisons |

## Methodology Overview

**Option chosen: PUMS Direct Update (Option C)**
- Computes PUMA-level weighted averages by DOE LEAD cohort (TEN × BLD × HFL × YBL × FPL)
- Allocates to census tracts via ACS published table marginals (marginal weighting)
- Better than EEP's current projection approach (captures real gas/other fuel changes)
- Simpler than full DOE IPF (no utility-level calibration; independence assumption for cross-cohort tract allocation)

See `outputs/07_methodology_comparison.md` for detailed trade-off analysis.

## External Repo
GitHub: `Energy-Equity-Project/eep-lead-updated-2024-est`

This repo is designed to be self-contained and publicly reproducible. Scripts 01-07 cover the full workflow from raw data collection to final estimates. External users can reproduce the methodology without access to EEP's internal pipeline.

## Related Pipeline Components
The collectors and processors for PUMS data also live in `eep-pipeline-core`:
- `../data-pipelines/eep-pipeline-core/collectors/pums_collector.R`
- `../data-pipelines/eep-pipeline-core/processors/pums-energy_processor.R`

Scripts 01 and 02 in this repo are duplicates maintained for public reproducibility.
