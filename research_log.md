# Research Log — EEP LEAD 2024 Estimate

**Purpose:** Working record of what was done, what was found, and why decisions were made.
This is an internal document — raw notes, not polished prose.

**Related docs:**
- [README.md](README.md) — Public: "What is this and how do I use it?"
- [development_plan.md](development_plan.md) — Developer: "What code changes need to happen?"

---

## Section 1: Data Source Notes

### 1.1 PUMS 2020–2024 5-Year (ACS)

- **Source:** U.S. Census Bureau FTP — `https://www2.census.gov/programs-surveys/acs/data/pums/2024/5-Year/`
- **File naming quirk:** Zip files are named `csv_h[state_abbr].zip` (e.g., `csv_hmi.zip`) but extract to `psam_h[fips].csv` (e.g., `psam_h26.csv`). Script 01 handles this via a state-abbreviation → FIPS crosswalk hardcoded in both `01_collect_pums.R` and `02_process_pums_energy.R`.
- **Total files:** 52 (50 states + DC + Puerto Rico)
- **Approximate size:** ~8 GB raw
- **14 columns used:**

  | Column | Description |
  |--------|-------------|
  | SERIALNO | Housing unit serial number (used for 2020-drop filter) |
  | PUMA | PUMA identifier |
  | WGTP | Housing unit weight |
  | ADJHSG | Housing cost adjustment factor (divide by 1,000,000) |
  | ADJINC | Income adjustment factor (divide by 1,000,000) |
  | TEN | Tenure (1-2=OWN, 3-4=RENT) |
  | BLD | Building type (1-10 categorical) |
  | HFL | Heating fuel type (1-9 categorical) |
  | YRBLT | Year structure built (continuous year, e.g. 1985) |
  | NP | Number of persons in household (for FPL calculation) |
  | ELEP | Electricity cost (monthly, dollars) |
  | GASP | Gas cost (monthly, dollars) |
  | FULP | Other fuel cost (annual, dollars) |
  | HINCP | Household income (annual, dollars) |

- **Adjustment factors:** `ADJHSG` normalizes housing costs (ELEP, GASP, FULP) to 2024 dollars. `ADJINC` normalizes income (HINCP) to 2024 dollars. Both are stored as integers; divide by 1,000,000 to get the multiplier.
- **Cost variable encoding:**
  - `ELEP` and `GASP`: monthly values — multiply by 12 to annualize. Values of 0 (not used) and 1 (included in rent) are treated as NA.
  - `FULP`: already annual. Value of 0 (not used) is treated as NA. Note: unlike ELEP/GASP, value of 1 is a real dollar amount (not a coding flag), so only 0 → NA for FULP.
- **Survey year 2020 records:** Dropped by filtering `SERIALNO` values with prefix `"2020"`. Approximately 20% of records per state. Reason: 2020 PUMA boundaries don't match 2020 Census PUMA vintage used in 2021–2024 survey years, so 2020 records would map to a different PUMA geography than the rest. This effectively makes the dataset a 4-year (2021–2024) rather than 5-year pool.
- **Schema change from 2022 vintage:** The 2022 PUMS used `YBL` (categorical, codes 1–7). The 2024 PUMS replaced it with `YRBLT` (continuous year, e.g., 1978). Script 02 uses `YRBLT` with continuous year brackets. See Section 2.2 for full discovery context.

### 1.2 ACS Tract Marginal Tables (2024, 5-year)

_Placeholder — not yet collected (script 03 not run)._

Tables needed (tract level, 2024 5-year ACS):
- B25003 — Tenure
- B25024 — Units in structure by tenure
- B25040 — House heating fuel
- B25034 — Year structure built
- C17002 — Ratio of income to poverty level

### 1.3 PUMA-to-Tract Crosswalk (2020 vintage)

_Placeholder — not yet downloaded._

- Target file: `../../../Data/us_census/geo/crosswalks/tab20_puma520_tract20_natl.txt`
- Source: Census geographic relationships files (2020 geography)

### 1.4 DOE LEAD 2022

_Placeholder — validation baseline, not yet downloaded._

- Reference year: 2022 (2018–2022 ACS 5-year PUMS)
- Expected location: `../../../Cleaned_Data/doe/lead/`
- Schema: see `outputs/07_methodology_comparison.md` (once written)

---

## Section 2: Processing Log

### 2026-03-25 — Methodology selection and initial pipeline design

**Scripts:** All (design phase)

**What was done:** Evaluated three approaches for updating LEAD to 2024:
- Option A: Full IPF Rebuild (replicate DOE exactly)
- Option B: Enhanced Projection (add EIA 176 gas projections to existing approach)
- Option C: PUMS Direct Update (compute PUMA-level cohort averages from 2024 PUMS, allocate to tracts via ACS marginals)

**Decision:** Chose Option C. Key reasons:
1. Captures real gas and other fuel cost changes from 2024 respondents — this is the biggest gap in EEP's current projection approach.
2. Feasible in 4-6 weeks; Option A requires 3-6 months and DOE will likely release official 2024 LEAD by 2026-2028 anyway.
3. Inherently captures structural changes (fuel mix shifts, housing stock changes) that projection multipliers miss.

**Limitation accepted:** No EIA 861 calibration of electricity costs. This is what makes DOE LEAD different from a raw PUMS average. Documented in README and methodology comparison.

---

### 2026-03-25 — PUMS data collection (script 01)

**Scripts:** `R/01_collect_pums.R`

**What was done:** Downloaded 2020–2024 ACS 5-year PUMS household files from Census FTP for all 52 states/territories (50 states + DC + Puerto Rico).

**Observations:**
- Zip files use state abbreviations (`csv_hmi.zip`) but extract to FIPS-coded CSVs (`psam_h26.csv`). This required a state-abbreviation → FIPS lookup table embedded in the script — not documented anywhere by Census, discovered empirically.
- Total download: 52 files, approximately 8 GB.
- Puerto Rico is included (FIPS = 72) and treated as a 52nd state throughout the pipeline.

**Output:** Raw CSV files in `../../../Data/us_census/pums/2024_5yr/`

---

### 2026-03-25 — PUMS processing: schema changes discovered (script 02)

**Scripts:** `R/02_process_pums_energy.R`

**What was done:** Processed raw PUMS files into PUMA-level cohort summaries by DOE LEAD dimensions (TEN × BLD × HFL × YBL × FPL bracket).

**Schema change discoveries — two bugs fixed:**

**Bug 1: `YBL` → `YRBLT`**
- 2022 PUMS: `YBL` was a categorical variable (codes 1–7 mapping to decade ranges like "2010 or later", "2000-2009", etc.)
- 2024 PUMS: replaced by `YRBLT`, a continuous four-digit year (e.g., `1978`, `2003`)
- Fix: `recode_ybl()` now takes a continuous year and applies numeric comparisons (`yrblt >= 2010 ~ "2010+"`, etc.)
- Note: current labels (`"2010+"`, `"2000-09"`, `"<1940"`) don't match DOE LEAD schema exactly. See "Known label mismatches" entry below and `development_plan.md` section 1.1 for fix specifics.

**Bug 2: `POVPIP` absent from household file**
- DOE LEAD uses `POVPIP` (ratio of income to poverty, pre-computed by Census) to assign FPL brackets.
- `POVPIP` is on the person file, not the household file. Household file only has `HINCP` (household income) and `NP` (number of persons).
- Fix: Derived FPL ratio manually using 2024 HHS poverty guidelines — base threshold $15,060 for 1 person, +$5,380 per additional person. `fpl_ratio = (HINCP × ADJINC/1e6) / threshold × 100`.
- Caveat: Uses contiguous 48 + DC thresholds for all states including AK, HI, and PR, which have different official thresholds. This is a known approximation. Flagged as an open question (see Section 3.2).

**2020 survey year drop:**
- Records with `SERIALNO` prefix `"2020"` dropped to maintain PUMA vintage consistency.
- Approximately 20% of records per state excluded. See sample size tracker (Section 3.1) for state-by-state counts once pipeline is run.

**Output schema** (per-row = one PUMA × cohort cell):

| Column | Description |
|--------|-------------|
| state | State abbreviation |
| puma | PUMA identifier (character) |
| ten | Tenure: OWN / RENT |
| bld | Building type (see recode_bld()) |
| hfl | Heating fuel (see recode_hfl()) |
| ybl | Year built bracket |
| fpl150 | FPL bracket: 0-100%, 100-150%, 150-200%, 200-400%, 400%+ |
| avg_income | WGTP-weighted average household income (2024 $) |
| avg_electricity_cost | WGTP-weighted average annual electricity cost (2024 $) |
| avg_gas_cost | WGTP-weighted average annual gas cost (2024 $) |
| avg_other_fuel_cost | WGTP-weighted average annual other fuel cost (2024 $) |
| n_units | Sum of WGTP (estimated housing units in cell) |

**Output:** `../../../Cleaned_Data/us_census/pums/[state]_puma_cohort_summary.csv` (52 files)

_Note: Pipeline has not yet been run. Sample size table will be populated on first successful run._

---

### 2026-03-25 — Known label mismatches (pending fix)

**Scripts:** `R/02_process_pums_energy.R` (fix needed before running pipeline)

**What was found:** Three cohort dimension labels don't match DOE LEAD schema. Discovered during code review against DOE LEAD documentation.

**BLD labels** — current vs. DOE LEAD target:
- `"2-4"` should be split: `bld == 4 ~ "2 UNIT"`, `bld == 5 ~ "3-4 UNIT"`
- `"5-9"` → `"5-9 UNIT"`, `"10-19"` → `"10-19 UNIT"`, etc.
- `"MOBILE"` → `"MOBILE_TRAILER"`, `"OTHER"` → `"BOAT_RV_VAN"`

**HFL labels** — current vs. DOE LEAD target:
- `"BOTTLED/TANK/LP GAS"` → `"BOTTLED GAS"`
- `"FUEL OIL/KEROSENE"` → `"FUEL OIL"`
- `"COAL/COKE"` → `"COAL"`, `"OTHER FUEL"` → `"OTHER"`, `"NO FUEL"` → `"NONE"`

**YBL labels** — current vs. DOE LEAD target:
- `"2010+"` → `"2020+"` (split: `yrblt == 1 ~ "2020+"`, `yrblt %in% c(2, 3) ~ "2000-19"`)
- `"2000-09"` merged into `"2000-19"` (DOE uses wider bracket)
- `"<1940"` → `"BEFORE 1940"`

**Status:** Fixes documented in `development_plan.md` section 1.1. Must be applied before pipeline is run (these labels propagate through scripts 04 and 05).

---

## Section 3: Running Tallies

### 3.1 Sample Size Tracker

_Will be populated on first successful run of script 02. Table structure:_

| State | Raw rows | Rows after 2020 drop | % dropped | Cohort cells |
|-------|----------|----------------------|-----------|--------------|
| al | — | — | — | — |
| ak | — | — | — | — |
| az | — | — | — | — |
| ... | | | | |
| pr | — | — | — | — |

**Expected pattern:** ~20% drop rate across most states. Puerto Rico expected to have smaller sample and higher fraction of NA gas costs (many PR households use no natural gas).

---

### 3.2 Open Questions

1. **AK/HI/PR poverty thresholds:** FPL derivation uses contiguous 48 + DC thresholds for all states. Alaska and Hawaii have higher official thresholds. Puerto Rico uses the contiguous threshold in federal programs but the population is lower-income on average. How much does this approximation affect FPL bracket assignment in those three places? Consider sensitivity analysis.

2. **ELEP = 1 handling:** Values of 0 and 1 are both treated as NA (0 = not used, 1 = included in rent). For GASP the same rule applies. But for FULP, only 0 = NA (1 is a real dollar amount). Is the ELEP/GASP rule documented in the PUMS data dictionary, or inferred? Verify against Census codebook before finalizing.

3. **Small-cell suppression:** DOE LEAD suppresses cohort cells below a minimum unit threshold. What threshold does DOE use? Should we apply the same? Currently script 02 emits all cells regardless of `n_units`.

4. **Multi-PUMA tracts:** Script 04 (not yet written/fixed) needs to handle census tracts that span multiple PUMAs. The PUMA-to-tract crosswalk includes population weights for this case. Confirm weighting logic before running.

5. **2010 vs. 2020 tract boundaries:** DOE LEAD 2022 uses 2010-vintage census tracts. EEP LEAD 2024 uses 2020-vintage tracts. Direct tract-level comparison in script 06 will produce apparent "gaps" that are actually boundary changes, not data gaps. Need to document this clearly in validation report.
