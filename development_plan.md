# Plan: Fix EEP LEAD 2024 Pipeline + Add Geographic Diagnostics

## Context

The EEP LEAD 2024 pipeline (scripts 01-07) is fully written but has never been executed. Before running it, there are critical code fixes needed, and after running it, we need geographic hole detection and enhanced validation. This plan addresses all three categories of work.

---

## Phase 1: Critical Code Fixes (before running the pipeline)

### 1.1 Fix cohort labels in `R/02_process_pums_energy.R`

Script 02 produces labels that don't match the DOE LEAD schema. Confirmed DOE LEAD values:

**`recode_bld()` (lines 52-65) — fix labels:**
| Current | DOE LEAD target |
|---------|----------------|
| `bld %in% c(4, 5) ~ "2-4"` | Split: `bld == 4 ~ "2 UNIT"`, `bld == 5 ~ "3-4 UNIT"` |
| `bld == 6 ~ "5-9"` | `"5-9 UNIT"` |
| `bld == 7 ~ "10-19"` | `"10-19 UNIT"` |
| `bld == 8 ~ "20-49"` | `"20-49 UNIT"` |
| `bld == 9 ~ "50+"` | `"50+ UNIT"` |
| `bld == 1 ~ "MOBILE"` | `"MOBILE_TRAILER"` |
| `bld == 10 ~ "OTHER"` | `"BOAT_RV_VAN"` |

**`recode_hfl()` (lines 67-80) — fix labels:**
| Current | DOE LEAD target |
|---------|----------------|
| `"BOTTLED/TANK/LP GAS"` | `"BOTTLED GAS"` |
| `"FUEL OIL/KEROSENE"` | `"FUEL OIL"` |
| `"COAL/COKE"` | `"COAL"` |
| `"OTHER FUEL"` | `"OTHER"` |
| `"NO FUEL"` | `"NONE"` |

**`recode_ybl()` (lines 83-93) — fix labels and brackets:**
| Current | DOE LEAD target |
|---------|----------------|
| `ybl %in% c(1, 2) ~ "2010+"` | `ybl == 1 ~ "2020+"`, `ybl %in% c(2, 3) ~ "2000-19"` |
| `ybl == 3 ~ "2000-09"` | (merged into "2000-19" above) |
| `ybl == 7 ~ "<1940"` | `"BEFORE 1940"` |

**Add composite columns** after the `summarise()` block (~line 184):
```r
mutate(
  ten_hfl  = paste(ten, hfl),
  ten_bld  = paste(ten, bld),
  ten_ybl6 = paste(ten, ybl)
)
```

### 1.2 Download PUMA-to-tract crosswalk

**New file:** `../../../Data/us_census/geo/crosswalks/tab20_puma520_tract20_natl.txt`
- Source: `https://www2.census.gov/geo/docs/maps-data/data/rel2020/puma520/tab20_puma520_tract20_natl.txt`
- Add `SOURCE.md` in that directory

**New helper in script 04** to load and parse the crosswalk:
- Construct 11-digit tract GEOID from STATEFP + COUNTYFP + TRACTCE
- Construct PUMA key from STATEFP + PUMA5CE
- Extract population weight columns for multi-PUMA tracts

### 1.3 Rewrite `R/04_pums_to_tract_allocation.R`

This is the largest change. Replace the state-level collapse (lines 127-200) with PUMA-level allocation:

**a) Fix `hfl_map` labels (lines 45-50)** to match updated script 02 labels (same table as 1.1 HFL fixes)

**b) Add `fpl_map` fix for 400%+** (lines 57-63):
- Map `C17002_008` to a temporary label `"200%+"`
- After joining with tract data, use PUMS-derived PUMA-level shares to split `"200%+"` into `"200-400%"` and `"400%+"`:
  ```r
  puma_fpl_split <- pums %>%
    filter(fpl150 %in% c("200-400%", "400%+")) %>%
    group_by(puma) %>%
    summarise(share_400_plus = sum(n_units[fpl150 == "400%+"]) /
                               sum(n_units))
  ```

**c) Replace state-level collapse with PUMA-level join:**
- Load crosswalk, filter to state
- Join each tract to its PUMA(s) via crosswalk
- For each tract: look up PUMA-level cohort averages, weight by tract's ACS marginal distributions
- Handle multi-PUMA tracts using population weights from crosswalk
- Fall back to state-level averages for tracts whose PUMA has no PUMS data (flag these)

**d) Expand to full cohort-level output:**
- Instead of one row per tract, output one row per tract per cohort combination
- Add ACS table mappings for B25024 (building type by tenure) and B25034 (year built by tenure) — these are already collected by script 03 but not currently used
- Use independence assumption for unit allocation:
  `units(tract, cohort) = total_units(tract) * P(fpl|tract) * P(ten_ybl|tract) * P(ten_bld|tract) * P(ten_hfl|tract)`
- Energy costs and income come from PUMA-level cohort averages (not further allocated)
- Only emit rows where estimated units > 0 (sparse output, matching DOE LEAD convention)

### 1.4 Rewrite `R/05_assemble_national_dataset.R`

Adapt to handle cohort-level input from updated script 04:
- Read cohort-level step4 files (multiple rows per tract)
- Ensure composite columns (ten_hfl, ten_bld, ten_ybl6) are present
- Compute weighted product columns: `hincp_x_units = avg_income * units`, etc.
- Add `*_valid_units` columns (= `units` where avg is not NA, else NA)
- Add demographic columns (8 race/ethnicity + 4 education) as `NA` for v1
  - Comment noting these can be computed from PUMS in a future version
- Select and order all 33 columns to match DOE LEAD schema exactly:
  ```
  state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl, units, frequency,
  hincp_x_units, elep_x_units, gasp_x_units, fulp_x_units,
  hincp_valid_units, elep_valid_units, gasp_valid_units, fulp_valid_units,
  ten, [8 race/ethnicity NAs], [4 education NAs],
  avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost
  ```

---

## Phase 2: Geographic Diagnostics — New `R/06a_geographic_diagnostics.R`

Separate script (not appended to 06) because it serves a different purpose: data quality audit vs. directional validation.

### 2.1 Tract coverage comparison
- For each state: load EEP 2024 and DOE 2022 tract GEOIDs
- Compute: tracts only in DOE 2022 (gaps), tracts only in EEP 2024 (new from 2020 Census), overlap
- **Important caveat:** DOE 2022 uses 2010-vintage tracts; EEP 2024 uses 2020-vintage tracts. Mismatches are expected from boundary changes, not data gaps. Document this clearly.
- Output: `outputs/dd-mm-yyyy-tract-coverage-comparison.csv`

### 2.2 Within-state variation (CV analysis)
- For each state: compute coefficient of variation of `avg_electricity_cost` across tracts
- For DOE 2022: aggregate cohort rows to tract-level weighted averages first
- Compare CVs: if EEP CV < 0.5 * DOE CV, flag as `variation_lost`
- This is the key diagnostic confirming the crosswalk fix is working
- Output: `outputs/dd-mm-yyyy-within-state-cv-comparison.csv`
- Plot: scatter of DOE CV vs EEP CV by state

### 2.3 NA/zero audit
- For each state: count tracts with NA or zero for each cost variable
- Flag states where >10% of tracts have missing electricity or gas costs
- Output: `outputs/dd-mm-yyyy-na-zero-audit.csv`

### 2.4 Puerto Rico validation
- PR-specific tract count and completeness check
- PUMS sample size for PR (smaller than most states)
- Gas cost NA rate (many PR households don't use gas)
- Compare with DOE 2022 PR coverage

### 2.5 2020 survey year drop impact
- For a sample of states, load raw PUMS and count 2020-vintage records vs total
- Per PUMA: fraction of records from 2020 survey year
- Flag PUMAs where >40% of records are from 2020 (largest sample loss)
- Flag PUMAs with <30 remaining records after drop
- Output: `outputs/dd-mm-yyyy-puma-sample-impact.csv`

---

## Phase 3: Enhanced Validation — Edits to `R/06_validation.R` and `R/07_methodology_comparison.R`

### 3.1 Additions to `R/06_validation.R`

**Energy burden comparison** (new section after existing state-level comparison):
- Compute energy burden = (elec + gas + other fuel) / income per tract
- Compare burden distributions DOE 2022 vs EEP 2024
- State-level median burden comparison table
- Plot: burden distribution overlay for spotlight states

**Tract-level distribution comparisons** (spotlight states):
- For tracts that exist in both datasets (matched on GEOID where possible)
- Correlation of tract-level electricity costs
- Side-by-side density plots
- Quantile comparison table (10th, 25th, 50th, 75th, 90th percentile)

**Geographic concentration of large changes:**
- Per tract: compute % change in electricity cost (matched tracts only)
- Identify counties with the largest average changes
- Output: `outputs/dd-mm-yyyy-county-change-concentration.csv`

**Additional plots:**
- Gas cost scatter (same format as existing electricity scatter)
- Energy burden distribution histogram (DOE 2022 vs EEP 2024 overlay)
- Tract-level correlation plot for spotlight states

### 3.2 Additions to `R/07_methodology_comparison.R`

Add sections to the methodology document:
- Independence assumption: quantify error vs. full IPF using PUMA-level data as ground truth
- 2020 record drop: effective sample size reduction
- Tract boundary vintage differences (2010 vs 2020) and implications for comparison

---

## Implementation Sequence

| Step | Files | What | Blocked by |
|------|-------|------|------------|
| 1 | `R/02_process_pums_energy.R` | Fix all cohort labels (BLD, HFL, YBL), add composite cols | — |
| 2 | Download crosswalk file + `SOURCE.md` | PUMA-to-tract relationship file | — |
| 3 | `R/04_pums_to_tract_allocation.R` | Fix HFL map labels, FPL 400%+ split, PUMA crosswalk join, cohort-level output | Steps 1-2 |
| 4 | `R/05_assemble_national_dataset.R` | Rewrite for cohort-level input, 33-col DOE schema | Step 3 |
| 5 | Run pipeline 01 → 05 | Execute data collection and processing | Steps 1-4 |
| 6 | New `R/06a_geographic_diagnostics.R` | Tract coverage, CV analysis, NA audit, PR check, sample impact | Step 5 |
| 7 | `R/06_validation.R` | Add energy burden, tract distributions, geographic concentration, new plots | Step 5 |
| 8 | `R/07_methodology_comparison.R` | Add methodology sections | Step 7 |

Steps 1 and 2 can be done in parallel. Steps 6 and 7 can be done in parallel.

---

## New Files

| File | Purpose |
|------|---------|
| `../../../Data/us_census/geo/crosswalks/tab20_puma520_tract20_natl.txt` | Census 2020 PUMA-to-tract crosswalk |
| `../../../Data/us_census/geo/crosswalks/SOURCE.md` | Crosswalk documentation |
| `R/06a_geographic_diagnostics.R` | Geographic hole detection and data quality audit |

---

## Deferred to v2

- **Demographic columns** (race/ethnicity, education) from PUMS — requires expanding script 02 group_by, significant complexity
- **EIA 861 calibration** of electricity costs — intentionally not replicated (this is what makes DOE LEAD different)
- **2010-to-2020 tract crosswalk** for apples-to-apples validation at tract level

---

## Verification

After implementation:
1. Run scripts 01-05 sequentially
2. Spot-check MI output: confirm ~236 rows/tract avg, composite labels match DOE LEAD exactly
3. Confirm within-state CV of electricity costs is non-trivial (crosswalk working)
4. Run 06a — check tract coverage, CV comparison, NA audit
5. Run 06 — review validation report, plots, energy burden comparison
6. Run 07 — review methodology document with populated statistics
7. Compare a sample tract (e.g., 26001000100) side-by-side between DOE 2022 and EEP 2024 output
