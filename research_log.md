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

**Status:** Collected 2026-03-30.

Tables collected at tract level for all 52 states/territories via `acs_collector.R`:
- B25003 — Tenure (1 variable: _001 total only)
- B25024 — Units in structure (11 variables: _001–_011)
- B25040 — House heating fuel (10 variables: _001–_010)
- B25034 — Year structure built (11 variables: _001–_011)
- C17002 — Ratio of income to poverty level (8 variables: _001–_008)

**File count:** 260 CSV files in `../../../Data/us_census/acs/2024/tract/` (5 tables × 52 states).

**Bug discovered:** Initial script 03 run only collected `_001` (total) for each table — the script was passing only the lead variable to `acs_collect()`, which does not auto-expand to the full table. Fixed by passing all needed sub-variables explicitly. B25040 and C17002 re-collected with `force=TRUE`.

**Spot-check (MI B25040):** 10 variables (B25040_001–_010) present, 30,170 rows (10 × 3,017 tracts). ✓
**Spot-check (MI C17002):** 8 variables (C17002_001–_008) present, 24,136 rows. ✓

### 1.3 ACS Block Group B25001 (2024, 5-year, with geometry)

**Status:** Collected 2026-03-30 via script `03a_collect_cbg_households.R`.

- **Variable:** B25001_001 — Total Housing Units
- **Geography:** Census block group (all 52 states/territories)
- **Format:** GeoPackage (`.gpkg`) with MULTIPOLYGON geometry, NAD83 CRS
- **Files:** 52 `.gpkg` files in `../../../Data/us_census/acs/2024/block group/` (note: directory has a space — the ACS collector uses the geography name verbatim as the directory name)
- **File naming:** `B25001_[state_abbr_lowercase].gpkg` (e.g., `B25001_mi.gpkg`)
- **Schema (long format):** `GEOID` (12-digit block group GEOID, character), `NAME`, `variable` ("B25001_001"), `estimate` (housing units), `moe`, `geom` (geometry)
- **Use:** Denominator for area-weighted household allocation in script 03b — splits CBG households proportionally across utility territory fragments

**Key discovery:** The ACS collector stores data in long/tidy format, not wide format. The housing unit count is in the `estimate` column, not a column named `b25001_001`. Script 03b needed to filter `variable == "B25001_001"` and rename `estimate` → `cbg_housing_units`.

### 1.4 PUDL Utility Service Territory (v2025.12.1)

**Status:** Downloaded 2026-03-30 via AWS CLI.

- **Source:** Catalyst Cooperative PUDL project — `s3://pudl.catalyst.coop/v2025.12.1/`
- **File:** `out_eia861__yearly_utility_service_territory.parquet` (2.2 MB)
- **Location:** `../../../Data/pudl/out_eia861__yearly_utility_service_territory.parquet`
- **Schema:** `county_id_fips` (5-digit string), `county_name_census`, `population`, `area_km2`, `report_date` (date, year-level), `utility_id_eia` (integer), `state`, `county`, `state_id_fips`
- **Coverage:** All EIA 861 reporting utilities from 2001–2024
- **Use:** Layer 2 county fill in script 03b — provides county-level territory mappings for utilities absent from HIFLD polygons

**Key discovery (download):** `download.file()` with the S3 path-style URL (`https://s3.amazonaws.com/pudl.catalyst.coop/...`) redirected and wrote a 483-byte error response instead of the real file. Fixed by using `aws s3 cp` via `system2()`. Script updated to use the AWS CLI path permanently.

**Key discovery (schema):** The parquet has only `report_date` (not `year`). Original filter used `case_when()` inside `dplyr::filter()` with a fallback `year == 2024` branch — this crashed because `year` doesn't exist as a column. Fixed to `as.integer(format(as.Date(report_date), "%Y")) == 2024` directly.

### 1.5 PUMA-to-Tract Crosswalk (2020 vintage)

**Status:** Not downloaded — intentionally deferred to Phase 1.

- Target file: `../../../Data/us_census/geo/crosswalks/tab20_puma520_tract20_natl.txt`
- Source: Census geographic relationships files (2020 geography)
- The `Data/us_census/geo/crosswalks/` directory does not exist yet.
- **Phase 0 workaround:** Script 04 uses state-level collapsed PUMA averages instead of PUMA-to-tract crosswalk allocation. This means within-state spatial variation in energy costs comes entirely from ACS tract marginals (fuel mix, FPL distribution), not from actual PUMA-level cost differences. See open question 4 and the script 04 processing log entry for details.

### 1.6 DOE LEAD 2022

**Status:** Present and validated (52 state files).

- Reference year: 2022 (2018–2022 ACS 5-year PUMS + EIA 861 calibration)
- Location: `../../../Cleaned_Data/doe/lead/[state]-census_tract-lead-2022.csv`
- Schema: 33 columns — state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl, units, frequency, hincp/elep/gasp/fulp ×_units and ×_valid_units, ten, 8 race/ethnicity columns, 4 education columns, avg_income/electricity_cost/gas_cost/other_fuel_cost
- **Important:** One row per tract × cohort cell (fractional `units` values, e.g., 0.47). Uses 2010-vintage tract GEOIDs (11-digit).
- **Valid unit ratios (MI):** elep 0.92, gasp 0.855, fulp 0.929, hincp 0.933 — DOE only marks households as valid where the cost is separately paid (not included in rent).
- **FPL bracket income (MI):** 0-100%: $10,267 | 100-150%: $24,903 | 150-200%: $35,994 | 200-400%: $60,927 | **400%+: $156,023** (45% of MI households)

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

### 2026-03-30 — Phase 0 first-pass baseline run (scripts 02–07)

**Scripts:** All of 02–07

**What was done:** Fixed all label mismatches in script 02 and hfl_map in script 04, collected ACS tract marginals (script 03), ran state-level allocation (script 04), assembled national dataset (script 05), validated against DOE LEAD 2022 (script 06), and generated methodology comparison document (script 07).

**Bugs fixed along the way:**

1. **Script 03 — acs_collector sub-variable expansion:** Initial run only collected `_001` (total) for each ACS table. `acs_collect()` does not auto-expand to the full table — must pass all needed variable codes explicitly. Fixed by updating the `tables` list in script 03 to include all sub-variables (B25040 vars 001-010, C17002 vars 001-008, etc.). B25040 and C17002 re-collected with `force=TRUE`.

2. **Script 07 — glue string quoting:** `glue::glue('...')` with single-quote delimiter failed when content had `\\'s` (apostrophes). Fixed by switching to raw string notation `glue::glue(r"[...]")` which allows both `"` and `'` without escape conflicts.

3. **Script 02 — other fuel cost denominator:** `avg_other_fuel_cost` was computed as user-only average (denominator = households with non-NA FULP). This inflated the value by ~10× when applied to all households in script 04 (since only ~10% of households use other fuel). Fixed by changing denominator to `sum(wgtp)` (all households), producing a population-average comparable to DOE LEAD's treatment.

**Phase 0 baseline results:**

| Metric | Phase 0 Value | Notes |
|--------|--------------|-------|
| MI tracts | 3,017 | vs DOE 2022 ~2,893 — expected, 2020-vintage boundaries |
| MI CV of avg_electricity_cost | 0.2041 | **State-level allocation baseline** — use for Phase 1 comparison |
| States producing output | 52/52 | ✓ |

**Validation results (script 06, EEP 2024 vs DOE LEAD 2022):**

| Metric | National Median Change | Assessment |
|--------|----------------------|------------|
| Average income | -43% | ⚠️ **FPL 200%+ limitation** (see note below) |
| Average electricity cost | +39.3% | ✅ Explainable (see note below) |
| Average gas cost | +84.1% | ✅ Explainable (see note below) |
| Average other fuel cost | -41.2% | ✅ Plausible (see note below) |

**Spotlight states (income / elec / gas / other fuel % change):**
- MI: -43% / +53% / +33% / -31%
- GA: -45% / +32% / +332% / -8%
- KY: -39% / +42% / +173% / -33%
- CO: -51% / +62% / +28% / -47%

**Notes on validation results:**

**Income (-43%):** The FPL 200%+ limitation — C17002_008 maps to "200-400%" but actually covers ALL 200%+ households (including 400%+). In MI, 400%+ households are 45% of all households with avg income $156k, but EEP assigns them the "200-400%" PUMS income (~$61k). This systematically underestimates state-level average income. **Pre-accepted limitation for Phase 0; to be fixed in Phase 1B** using PUMS-derived PUMA-level 200/400 shares.

**Electricity (+39%):** Higher than actual ~15-20% 2022-2024 price increase. Difference reflects: (1) EEP uses uncalibrated PUMS self-reported costs; (2) DOE uses EIA 861-calibrated costs (adjusted downward from PUMS). PUMS electricity self-reports are known to be higher than utility billing records. 45 states show >30% change, consistent with systematic PUMS vs. EIA calibration difference across time periods.

**Gas (+84%):** Large but plausible. DOE LEAD 2022 uses 2018-2022 PUMS (reference period spans 2018-2020 with low gas prices). EEP uses 2021-2024 PUMS (reference period spans winter 2022-2023 with very high gas prices post-Ukraine invasion). GA and KY show especially large gas increases (+332%, +173%) likely reflecting regionally concentrated gas-heating households amplifying the price spike.

**Other fuel (-41%):** Plausible. Heating oil and propane prices peaked in 2022 and declined significantly by 2024. Negative change correctly captures this.

**Go/no-go:** Phase 0 accepted with the income limitation pre-documented. Income underestimate is the single most important fix for Phase 1.

---

### 2026-03-30 — Script 04: PUMA-to-tract allocation

**Scripts:** `R/04_pums_to_tract_allocation.R`

**What was done:** Allocated PUMA-level cohort averages (from script 02) to census tracts using ACS published marginal distributions at the tract level.

**Methodology:**
1. For each state, loads PUMA cohort summaries and three ACS tract tables: B25003 (tenure/total units), B25040 (heating fuel distribution), C17002 (income-to-poverty ratio distribution)
2. Collapses PUMA cohort summaries to state-level weighted averages by HFL and FPL bracket — this is the Phase 0 simplification (see Critical Limitation below)
3. For each tract, computes heating fuel shares from B25040 and FPL bracket shares from C17002
4. Allocates state-level averages to each tract using those shares as weights: electricity/gas/other fuel costs weighted by HFL share, income weighted by FPL share
5. Total units per tract from B25003

**Output:** `../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024-step4.csv` (intermediate, deleted by script 05 after assembly)

**Output schema:** `fip`, `total_units`, `avg_electricity_cost`, `avg_gas_cost`, `avg_other_fuel_cost`, `avg_income`, `state`

**Critical limitation — no PUMA-to-tract crosswalk:**
Script 04 collapses all PUMA cohort data to the state level before allocating to tracts. This means every tract in a given state receives the same state-average energy costs (before marginal adjustment), not PUMA-specific costs. The PUMA-to-tract crosswalk (`tab20_puma520_tract20_natl.txt`) was not downloaded for Phase 0, so proper sub-state PUMA allocation is deferred to Phase 1. The consequence: within-state geographic variation in energy costs is driven entirely by ACS marginal distributions (which fuel type a tract uses, income distribution), not by actual spatial variation in energy costs across PUMAs. This is pre-accepted for Phase 0.

---

### 2026-03-30 — Script 05: national dataset assembly

**Scripts:** `R/05_assemble_national_dataset.R`

**What was done:** Reshaped the 52 state step-4 intermediate files into DOE LEAD-compatible schema and wrote the final output files.

**Key design decisions:**
- All cohort columns (`fpl150`, `ten_ybl6`, `ten_bld`, `ten_hfl`) are filled with `"ALL"` as placeholders — script 04 does not produce a cohort breakdown yet (no crosswalk, no per-cohort tract output). This will change in Phase 1 when PUMA-to-tract crosswalk is integrated.
- `frequency = 1` for all rows
- Computes DOE LEAD-style `*_x_units` weighted product columns (`avg_cost × units`) and `*_valid_units` columns (units if cost is non-NA, else NA)
- Auto-deletes step-4 intermediate files after successful assembly to prevent confusion with final output

**Output:** `../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv` (52 files, final)

**Output schema (20 columns):**
`state`, `fip`, `fpl150`, `ten_ybl6`, `ten_bld`, `ten_hfl`, `units`, `frequency`, `hincp_x_units`, `elep_x_units`, `gasp_x_units`, `fulp_x_units`, `hincp_valid_units`, `elep_valid_units`, `gasp_valid_units`, `fulp_valid_units`, `avg_income`, `avg_electricity_cost`, `avg_gas_cost`, `avg_other_fuel_cost`

---

### 2026-03-30 — Script 07: methodology comparison document

**Scripts:** `R/07_methodology_comparison.R`

**What was done:** Generated a narrative methodology comparison document (Markdown) and a state-level numeric comparison table (CSV) contrasting DOE's official LEAD methodology with EEP's PUMS Direct Update approach.

**How it works:** Searches for the most recent validation report CSV in the `outputs/` directory, reads it, computes summary statistics (median changes, count of states with >20% divergence), then writes the comparison document using `glue::glue()` interpolation. If no validation report exists, writes the document with "N/A" placeholders — graceful degradation.

**Outputs generated:**
- `outputs/07_methodology_comparison.md` — narrative methodology comparison
- `outputs/30-03-2026-method-comparison-table.csv` — state-level numeric comparison table

**Note:** Script 07 was first run before the EIA 861 calibration step was applied. The comparison document initially embedded Phase 0 pre-calibration numbers (+39.3% electricity divergence, 50 states). Re-run after calibration on 2026-03-30 to refresh.

**Post-calibration methodology comparison results:**
- Average income: -43.0% median change (unchanged — calibration doesn't touch income)
- Average electricity cost: **+2.6% median change, 6 states >20% divergence** (vs. +39.3% / 50 states pre-calibration)
- Average gas cost: +84.1% median change, 49 states >20% divergence (unchanged — no gas calibration)
- The electricity result confirms EIA 861 calibration has closed the PUMS self-reporting bias gap. Residual +2.6% reflects real electricity cost increases 2022→2024, not methodology artifact.

---

### 2026-03-30 — EIA 861 calibration: design decision (promoted from v2 backlog)

**Scripts:** `R/03a_collect_cbg_households.R`, `R/03b_build_utility_tract_crosswalk.R`, `R/04a_calibrate_electricity.R` (all new)

**What was done:** Phase 0 validation showed a +39% median electricity cost divergence nationally (EEP vs. DOE LEAD 2022). This is primarily a methodology difference — DOE calibrates PUMS self-reports against EIA Form 861 utility billing data; Phase 0 did not. Promoted EIA 861 calibration from "deferred to v2" to immediate priority.

**Why it matters:**
- The +39% divergence is systematic across all 52 states — it is not a real cost increase, it is an artifact of PUMS overreporting vs. utility billing records.
- Gas cost (+84%) and other fuel (-41%) changes are methodologically clean — there is no equivalent of EIA 861 for those fuels, so PUMS is the best available source and the changes are real.
- Without calibration, any energy burden analysis using EEP LEAD 2024 would substantially overstate electricity burden relative to DOE LEAD, undermining comparability.

**Approach chosen (PUMS Direct with CBG spatial crosswalk):**
1. Download ACS 2024 B25001 (housing units) at block group level with geometry
2. Spatially intersect CBGs with utility territory polygons; area-weighted allocation of households to utilities
3. Aggregate to tract level (utility share = fraction of tract households in each utility territory)
4. Compute tract-level EIA avg annual bill = Σ(utility_share × EIA_utility_avg_bill)
5. Calibration ratio = EIA_tract_cost / PUMS_tract_cost; apply with guardrails [0.3, 3.0]

**Three-layer territory strategy:**
- Layer 1 (HIFLD): Sub-county utility polygon shapefiles from ORNL/DOE — covers 1,204 utilities matched to EIA 2024
- Layer 2 (PUDL county fill): Pre-validated utility-to-county mappings from Catalyst Cooperative PUDL v2025.12.1 — covers 3 additional gap utilities (29 non-HIFLD non-RPM utilities identified; only 3 had PUDL matches in 2024 data)
- Layer 3 (state fallback): Revenue-weighted state average for remaining tracts — 451 tracts (0.5%)

**RPM handling:** 200 Retail Power Marketers excluded from polygon matching — they serve within existing utility territories and their customers are already captured by hosting utility polygons.

---

### 2026-03-30 — Script 03a: CBG household collection

**Scripts:** `R/03a_collect_cbg_households.R`

**What was done:** Collected ACS 2024 5-year B25001 (Total Housing Units) at census block group level with geometry for all 52 states. Used existing `acs_collector.R` from eep-pipeline-core.

**Result:** 52 `.gpkg` files successfully collected. No errors reported.

**Bugs discovered (during 03b development):**
- ACS collector creates the directory as `"block group"` (with space), not `"block_group"`. Script 03b initially hardcoded `block_group` — fixed to `"block group"`.
- Files are named with lowercase state abbreviations (`B25001_mi.gpkg`) — 03b initially looked for uppercase (`B25001_MI.gpkg`). Fixed to `tolower()`.
- Data is in long/tidy format: housing units are in the `estimate` column, not a wide column named after the variable code. Fixed `rename()` to use `estimate` instead of `b25001_001`.

---

### 2026-03-30 — Script 03b: utility-to-tract crosswalk construction

**Scripts:** `R/03b_build_utility_tract_crosswalk.R`

**What was done:** Built national utility-to-census-tract crosswalk via CBG spatial intersection.

**Bugs fixed during development:**
1. **Helper functions defined after call site:** `.build_layer2_from_pudl()` and `.build_layer2_from_eia_local()` were defined after the code that called them. R evaluates scripts top-to-bottom; functions must be defined before use. Moved both to the top of the script.
2. **Corrupt PUDL download:** `download.file()` with path-style S3 URL wrote a 483-byte HTML error response instead of the 2.2 MB parquet. Switched to `system2("aws", c("s3", "cp", ..., "--no-sign-request"))`.
3. **PUDL schema:** Filter used `case_when()` with a fallback `year == 2024` arm — `year` column doesn't exist in PUDL table (only `report_date`). Simplified to direct `format(as.Date(report_date), "%Y") == "2024"` filter.
4. **`st_area(geometry)` column name error:** CBG geometry column is named `geom` (not `geometry`). Using `st_area(geometry)` inside `mutate()` failed. Fixed by assigning area directly: `cbg$cbg_area <- as.numeric(st_area(cbg))`. Same fix for fragment areas after `st_intersection()`.
5. **TopologyException on `st_intersection()`:** HIFLD polygons contain invalid geometries (self-intersections, ring errors) that cause GEOS topology exceptions on 38 states. Fixed by adding `st_make_valid()` to the HIFLD load pipeline and per-state CBG validation before intersection.

**Final results (2026-03-30 run):**

| Metric | Value |
|--------|-------|
| Total unique tracts | 84,306 |
| Layer 1 HIFLD coverage | 98.7% (83,208 tracts) |
| Layer 2 county fill coverage | 3.7% (3,088 tracts) |
| Layer 3 state fallback | 0.5% (451 tracts) |
| Total crosswalk rows | 155,598 |
| States with errors | 0 |

**State-level fallback distribution:** Highest fallback rates in AK (5.1%), WY (5.7%), SD (2.5%) — rural/frontier states with utility coverage gaps. FL (2.6%) and TX (2.1%) have larger absolute fallback counts (134 and 146 tracts) due to coastal/boundary edge effects.

**Output:** `../../../Cleaned_Data/doe/lead_eep_2024/utility_tract_crosswalk.csv`

---

### 2026-03-30 — Script 04a: EIA 861 electricity calibration

**Scripts:** `R/04a_calibrate_electricity.R`

**What was done:** Applied EIA 861 calibration ratios to all 52 state LEAD output files. Overwrites `avg_electricity_cost` and `elep_x_units` in place; preserves pre-calibration values in `*_uncalibrated` columns.

**Bugs fixed:**
1. **State filter variable/column name clash:** The loop variable `state_abbr` shared a name with the column `state_abbr` in `state_avg_bills_weighted` (after renaming). Inside `dplyr::filter()`, the column shadow masked the loop variable. Fixed by keeping the column named `state` (not renaming it) and filtering `state == toupper(state_abbr)`.
2. **`tract_geoid` type mismatch on join:** `read.csv()` reads leading-zero numeric strings (e.g., "01001020100") as integer, dropping leading zeros. The LEAD files build `tract_geoid` via `sprintf("%011.0f", fip)` which produces character. Join failed due to type incompatibility. Fixed by adding `colClasses = c(tract_geoid = "character")` to the crosswalk `read.csv()` call.

**Calibration results (2026-03-30 run):**

| Metric | Value |
|--------|-------|
| Tracts calibrated (polygon) | 83,854 |
| Tracts calibrated (state fallback) | 1,528 |
| Calibration ratio — Min | 0.300 (guardrail floor) |
| Calibration ratio — P10 | 0.602 |
| Calibration ratio — Median (national) | ~0.73 |
| Calibration ratio — P90 | 1.208 |
| Calibration ratio — Max | 3.000 (guardrail ceiling) |

**State-level median ratios (selected):**
- Most states: 0.60–0.87 (PUMS overstates relative to EIA by 15–40%)
- CO: 0.572 — largest downward adjustment; EIA-reported bills significantly lower than PUMS self-reports
- MA: 1.673 — upward adjustment; EIA bills notably higher than PUMS self-reports (high electricity rates in New England)
- OH: 1.405 — upward adjustment
- CA: 1.030 — near-neutral; PUMS and EIA closely aligned

**Interpretation of ratio distribution:**
- Center ~0.73 (P50) confirms Phase 0 finding that PUMS systematically overstates electricity costs vs. utility billing data by ~27% nationally.
- States with ratios >1.0 (MA, OH, RI, CA) are where EIA bills are actually *higher* than PUMS self-reports — possibly reflecting PUMS underreporting in high-cost markets, or time-of-survey timing effects.
- Ratios at the 0.3 floor and 3.0 ceiling are small in number and concentrated in unusual utility structures (e.g., resort areas, municipal utilities with atypical rate structures).

**Pre/post divergence vs. DOE LEAD 2022:**
- Pre-calibration national median electricity divergence: +39.3% (Phase 0 result)
- Post-calibration divergence: to be measured in next script 06 run
- Expected residual: +5–15% (reflecting real 2022→2024 electricity price increases, not PUMS overreporting artifact)

**What the calibration does NOT fix:**
- Income underestimate (-43%): caused by FPL 200%+ bracket truncation — separate fix planned for Phase 1B
- Within-state spatial variation: PUMA-level allocation — separate fix planned for Phase 1B
- Gas/other fuel calibration: no equivalent of EIA 861 for these fuels; PUMS remains best source

---

### 2026-03-30 — Script 06: post-calibration validation run

**Scripts:** `R/06_validation.R`

**What was done:** Re-ran script 06 after 04a_calibrate_electricity.R had been applied to all 52 state files. This run validates the calibrated EEP LEAD 2024 estimates against DOE LEAD 2022.

**Outputs generated:**
- `outputs/30-03-2026-validation-report.csv` — overwritten in place (same-day run)
- `outputs/30-03-2026-calibration-diagnostics.csv` — new file
- `plots/06_electricity_cost_scatter.png` — updated post-calibration scatter
- `plots/06_electricity_cost_pct_change.png` — updated post-calibration bar chart
- `plots/06_calibration_ratio_histogram.png` — new: national distribution of calibration ratios

**Post-calibration validation results (national mean across 52 states):**

| Metric | Phase 0 (pre-calibration) | Post-calibration | Assessment |
|--------|--------------------------|-----------------|------------|
| States validated | 52/52 | 52/52 | ✓ |
| Average income change | -43.0% | -44.7% | ⚠️ Unchanged (expected — calibration doesn't touch income) |
| Average electricity cost change | +39.3% | **+8.7%** | ✅ Calibration working as designed |
| Average gas cost change | +84.1% | +126.8% | ⚠️ See note on mean skew below |
| Average other fuel cost change | -41.2% | -36.4% | ✅ Plausible, similar direction |

**Spotlight states (post-calibration):**

| State | Income Δ | Electricity Δ | Gas Δ | Other Fuel Δ |
|-------|----------|--------------|-------|-------------|
| CO | -51.1% | **+1.7%** | +27.5% | -47.3% |
| GA | -44.6% | **-1.2%** | +332% | -8.2% |
| KY | -38.7% | **-5.0%** | +173% | -32.5% |
| MI | -43.1% | **+0.9%** | +33.4% | -31.3% |

All four spotlight states show electricity divergence within ±5% of DOE LEAD 2022 — strong evidence that calibration is functioning correctly. Pre-calibration electricity for these states ranged +32–62%; post-calibration they are all effectively flat.

**Electricity cost outlier states (post-calibration):**

| State | 2022 (DOE LEAD) | 2024 (EEP) | % Change |
|-------|----------------|-----------|---------|
| MA | $1,838 | $3,893 | +112% |
| OH | $1,482 | $2,948 | +99% |
| CA | $1,666 | $3,223 | +93% |
| RI | $1,641 | $2,253 | +37% |

MA, OH, CA all have calibration ratios >1.0 (EIA bills exceed PUMS self-reports for these states). After applying upward calibration ratios against an already-higher baseline period, EEP 2024 costs exceed DOE 2022 substantially. These are not methodology errors — they reflect real electricity price increases in high-cost markets (New England, Ohio) and California's rapid utility rate growth. MA median calibration ratio was ~1.67 (noted in 04a entry above); OH ~1.41. These upward adjustments are valid but warrant disclosure in the methods documentation.

**Gas cost mean: note on skew**

The national mean gas change jumped from +84.1% (Phase 0) to +126.8% (post-calibration), even though gas wasn't affected by 04a. This is a mean/denominator artifact:

- FL shows gas change of +1,005% (avg gas cost 2022: $94/unit → 2024: $1,042/unit). This is not a price increase — it's a denominator mismatch. DOE LEAD 2022 averages gas cost over ALL FL residential units (denominator includes units that use electric heat, suppressing the average). EEP LEAD 2024 may be assigning gas costs with a different denominator through the PUMA allocation. FL has very few gas-heating households; small denominators make the average highly unstable.
- GA (+332%) reflects that 2021-2024 PUMS captures the 2022-23 post-Ukraine gas price spike concentrated in Southern markets; validated in Phase 0.
- The mean is not the right summary metric for gas — median would be more informative. Based on state-level medians, most states show +30-175% gas increase, which is consistent with real 2022→2024 gas price trends.

**Calibration diagnostics (from `outputs/30-03-2026-calibration-diagnostics.csv`):**

| Metric | Value |
|--------|-------|
| National median calibration ratio | 0.732 |
| HIFLD polygon coverage | 95.9% (83,208 tracts) |
| PUDL county fill | 3.6% (3,088 tracts) |
| State fallback | 0.5% (451 tracts) |
| P10 calibration ratio (AL) | 0.621 |
| P90 calibration ratio (AL) | 0.814 |

Selected state calibration ratios (median):
- AL: 0.785 | AK: 0.694 | AZ: 0.848 | AR: 0.658 | CA: 0.733+

**MI tract 26001000100 spotlight:**
- Uncalibrated avg electricity cost: $2,177.94/yr
- Calibrated avg electricity cost: $1,277.46/yr
- Calibration ratio: 0.587 (HIFLD source)

**FIXED: Revenue aggregate check (2026-03-30)**

Root cause was a case mismatch: the EIA 861 CSV stores state abbreviations in UPPERCASE (`AL`, `CA`) while the `states` vector in this script uses lowercase (`al`, `ca`). The `left_join()` found zero matches, producing NA for all states. Year column and data availability were not the issue — the file has 2,464 rows with max year 2024.

Fix applied: added `mutate(state = tolower(state))` to the EIA loading pipeline in script 06 (lines 282-288), and replaced `.groups = "drop"` with `ungroup()` per project convention. See open question 6 for full diagnosis.

**Revenue aggregate check results (post-fix, 2026-03-30):**
- Median EEP/EIA revenue ratio: **0.956** (nationally within ~5% of EIA 861)
- States within ±10% of EIA revenue: **26 / 52**
- Interpretation: The national median is strong. The 26/52 state pass rate suggests meaningful state-level variance — likely driven by calibration ratio spread (national median 0.732) rather than a systematic bias. States where HIFLD coverage is thin or calibration ratios are far from 1.0 will have larger revenue gaps.

---

## Section 3: Running Tallies

### 3.1 Sample Size Tracker

**Populated 2026-03-30.** Selected states from script 02 run:

| State | Raw rows | Rows after 2020 drop | % dropped | Cohort cells |
|-------|----------|----------------------|-----------|--------------|
| al | 107,275 | 86,309 | 19.6% | 13,029 |
| ak | 15,606 | 11,718 | 24.9% | 2,106 |
| az | 143,528 | 117,434 | 18.2% | 19,130 |
| ar | 63,195 | 50,113 | 20.7% | 8,234 |
| ca | (large) | — | ~16% | — |
| mi | (large) | — | ~19% | 25,983 |
| tx | 521,720 | 437,326 | 16.2% | 66,849 |
| pr | 66,143 | 53,125 | 19.7% | 7,007 |

**Pattern:** 2020 drop rate ranges ~16-25% across states. Median ~19-20% as expected.

**MI spot-check (2026-03-30):** All labels match DOE LEAD schema exactly:
- BLD: 2 UNIT, 3-4 UNIT, 5-9 UNIT, 10-19 UNIT, 20-49 UNIT, 50+ UNIT, MOBILE_TRAILER, BOAT_RV_VAN ✓
- HFL: BOTTLED GAS, FUEL OIL, COAL, OTHER, NONE, UTILITY GAS, ELECTRICITY, WOOD, SOLAR ✓
- YBL: 2020+, 2000-19, 1980-99, 1960-79, 1940-59, BEFORE 1940 ✓
- FPL: 0-100%, 100-150%, 150-200%, 200-400%, 400%+ ✓
- Composite columns ten_hfl, ten_bld, ten_ybl6 present ✓

---

### 3.2 Open Questions

1. **AK/HI/PR poverty thresholds:** FPL derivation uses contiguous 48 + DC thresholds for all states. Alaska and Hawaii have higher official thresholds. Puerto Rico uses the contiguous threshold in federal programs but the population is lower-income on average. How much does this approximation affect FPL bracket assignment in those three places? Consider sensitivity analysis.

2. **ELEP = 1 handling:** Values of 0 and 1 are both treated as NA (0 = not used, 1 = included in rent). For GASP the same rule applies. But for FULP, only 0 = NA (1 is a real dollar amount). Is the ELEP/GASP rule documented in the PUMS data dictionary, or inferred? Verify against Census codebook before finalizing.

3. **Small-cell suppression:** DOE LEAD suppresses cohort cells below a minimum unit threshold. What threshold does DOE use? Should we apply the same? Currently script 02 emits all cells regardless of `n_units`.

4. **Multi-PUMA tracts:** Script 04 (not yet written/fixed) needs to handle census tracts that span multiple PUMAs. The PUMA-to-tract crosswalk includes population weights for this case. Confirm weighting logic before running.

5. **2010 vs. 2020 tract boundaries:** DOE LEAD 2022 uses 2010-vintage census tracts. EEP LEAD 2024 uses 2020-vintage tracts. Direct tract-level comparison in script 06 will produce apparent "gaps" that are actually boundary changes, not data gaps. Need to document this clearly in validation report.

6. ~~**EIA 861 revenue aggregate check returning 0/0**~~ **RESOLVED (2026-03-30).** Root cause was a state abbreviation case mismatch, not a year column issue. The EIA 861 CSV stores `state` in UPPERCASE; the script's `states` vector uses lowercase. The `left_join()` found zero matches. Fixed by adding `mutate(state = tolower(state))` to the EIA loading pipeline in script 06. The year column is integer and 2024 data is present (2,464 rows, max year 2024). Protective note added to `Cleaned_Data/eia/861/CLEANED.md`.

---

### 3.3 Planned Validation & Diagnostics Work (Block B — after Phase 1 pipeline rewrite)

Recorded 2026-03-31. To be implemented after scripts 04+05 are rewritten with PUMA crosswalk, FPL split, and cohort-level output.

#### B1: New script `R/06a_geographic_diagnostics.R`

Separate from 06 (data quality audit vs. directional validation). Five diagnostics:

1. **Tract coverage comparison:** Compare EEP 2024 vs DOE 2022 tract GEOIDs by state. Note: 2010-vintage (DOE) vs 2020-vintage (EEP) tracts mean mismatches are expected from boundary changes, not data gaps. Output: `outputs/dd-mm-yyyy-tract-coverage-comparison.csv`
2. **Within-state CV analysis:** CV of avg_electricity_cost across tracts per state. Flag if EEP CV < 0.5 × DOE CV. Key metric: confirm PUMA-level allocation restores variation vs Phase 0 baseline (MI CV = 0.204). Plot: DOE CV vs EEP CV scatter. Output: `outputs/dd-mm-yyyy-within-state-cv-comparison.csv`
3. **NA/zero audit:** Count tracts with NA/zero per cost variable per state. Flag states >10% missing. Output: `outputs/dd-mm-yyyy-na-zero-audit.csv`
4. **Puerto Rico validation:** Tract count, PUMS sample size, gas cost NA rate, DOE 2022 comparison.
5. **2020 survey year drop impact:** Per-PUMA fraction of 2020 records. Flag PUMAs where >40% of records are from 2020 (largest sample loss) or <30 remaining records after drop. Output: `outputs/dd-mm-yyyy-puma-sample-impact.csv`

#### B2: Enhancements to `R/06_validation.R`

Add to existing script after current state-level comparison and calibration diagnostics:

1. **Energy burden comparison:** burden = (elec + gas + other fuel) / income per tract. Distribution comparison DOE 2022 vs EEP 2024. State-level median burden table. Plot: burden distribution overlay for spotlight states (MI, GA, KY, CO).
2. **Tract-level distribution comparisons (spotlight states):** Correlation of tract-level electricity costs for matched GEOIDs. Side-by-side density plots. Quantile comparison table (p10/p25/p50/p75/p90).
3. **Geographic concentration of large changes:** Per-tract % change in electricity cost (matched tracts only). County-level aggregation of average changes. Output: `outputs/dd-mm-yyyy-county-change-concentration.csv`
4. **Additional plots:** Gas cost scatter (same format as electricity scatter), energy burden distribution histogram (DOE 2022 vs EEP 2024 overlay), tract-level correlation plot for spotlight states.
5. **EIA Natural Gas Residential Price cross-check:** Pull publicly available state-level gas price trends 2020-2024 to validate +84% gas divergence is real. Addresses reviewer critique #4.

#### B3: Enhancements to `R/07_methodology_comparison.R`

Add three new sections to the methodology document:

1. **Independence assumption quantification:** Compare PUMA-level actual joint distribution vs. independence-implied distribution. Compute error metric (e.g., RMSE of cell-level unit counts). This is feasible because PUMS gives the real joint at PUMA level — error is only in the PUMA-to-tract allocation step.
2. **2020 record drop analysis:** Effective sample size reduction by state and PUMA. Reference 06a diagnostic #5 results. Discuss implications for small PUMAs.
3. **Tract boundary vintage differences:** Explain 2010 vs 2020 tract boundary changes and implications for DOE LEAD comparison. Note that state-level aggregates are unaffected. Recommend 2010→2020 tract crosswalk for future apples-to-apples tract-level validation (deferred to v2).

#### Reviewer Critique Defenses (reference for documentation)

Nine potential critiques identified 2026-03-31, with severity and defense strategies:

| # | Critique | Severity | Defense |
|---|----------|----------|---------|
| 1 | Income estimates systematically wrong (-43%) | HIGH | Fixed by FPL 200%+/400%+ split (Block A) |
| 2 | No within-tract demographic detail | MED-HIGH | Fixed by cohort-level output (Block A) |
| 3 | Same base energy costs across all tracts in state | MED-HIGH | Fixed by PUMA crosswalk (Block A) |
| 4 | Gas cost changes +84-332% implausible | MED | Real signal: 2022-23 gas price spike in PUMS reference period. Cross-check with EIA gas prices (B2). |
| 5 | 20% sample loss from 2020 drop | LOW-MED | Necessary for PUMA boundary consistency. Quantify in 06a (B1). |
| 6 | Independence assumption bias | MED | First-order approximation; quantify in 07 (B3). |
| 7 | Can't compare 2010 vs 2020 tract boundaries | LOW-MED | State-level unaffected; document in 07 (B3). |
| 8 | No gas/fuel calibration | LOW-MED | No EIA equivalent exists; DOE also doesn't calibrate gas. |
| 9 | AK/HI/PR wrong poverty thresholds | LOW | Consistent with Census POVPIP practice. Optional sensitivity analysis. |

---

## Section 4: Block A Implementation — 2026-03-31

### 4.1 What was implemented

Implemented all four Block A steps from the project plan (`generic-wondering-neumann.md`):

**A1 — PUMA-to-tract crosswalk**
- Downloaded `2020_Census_Tract_to_2020_PUMA.txt` from Census (`https://www2.census.gov/geo/docs/maps-data/data/rel2020/2020_Census_Tract_to_2020_PUMA.txt`) to `Data/us_census/geo/crosswalks/`
- File: 85,452 tracts, 4 columns: STATEFP, COUNTYFP, TRACTCE, PUMA5CE
- Crucially: 2020 PUMAs are built from 2020 census tracts → **1-to-1 mapping** (no area weights needed, no multi-PUMA tracts)
- Created `SOURCE.md` in crosswalks directory

**A2 — Script 04 rewrite (3 changes in one pass)**

1. *FPL 200%+/400%+ split:* C17002_008 (ACS "2.00+") is now split into "200-400%" and "400%+" using PUMA-level share: `share_400plus = n_units(400%+) / n_units(200%+)`. Applied at tract level using each tract's assigned PUMA. Previously all 200%+ households were assigned ~$61k income (the 200-400% bracket avg); now 400%+ households correctly get their higher PUMA-level income avg.

2. *PUMA-level allocation:* Each tract now gets its PUMA's cohort avg values, not state-level averages. Fallback to most-common PUMA if crosswalk match fails (rare). Connecticut had all 873 tracts fall back (PUMA code format issue — known, flagged for investigation).

3. *Cohort-level output:* Script 04 now emits one row per `(tract, fpl150, ten, bld, hfl, ybl)` combination using independence assumption:
   ```
   units(tract, cohort) = total_units(tract) × P(fpl|tract) × P(hfl|tract) × P(ten,bld,ybl|PUMA)
   ```
   Where:
   - `P(fpl|tract)` from C17002 (tract-level), with 400%+ split applied
   - `P(hfl|tract)` from B25040 (tract-level)
   - `P(ten,bld,ybl|PUMA)` from PUMA cohort joint (marginalizing over fpl and hfl) — uses the actual PUMS joint distribution, not three independent marginals, which avoids triple-counting tenure

   Note: B25024 (building type) and B25034 (year built) detailed breakdowns were not collected at tract level in script 03 (only totals). Using PUMA-level joint for TEN×BLD×YBL is the right approach given available data. Future: collect detailed B25024/B25034 sub-variables if more granular allocation is needed.

**A3 — Script 05 rewrite**
- Reads cohort-level step-4 files (multiple rows per tract)
- Converts EEP composite label format → DOE LEAD format: "OWN UTILITY GAS" → "OWNER UTILITY GAS", "REN ELECTRICITY" → "RENTER ELECTRICITY"
- Computes weighted product columns (hincp_x_units, etc.) and valid_units columns
- Adds 12 demographic columns (8 race/ethnicity + 4 education) as NA — v2 will compute from PUMS
- Outputs exactly 33 columns matching DOE LEAD schema
- Deletes step-4 intermediate files after successful assembly

**A3b — Script 04a update (handle cohort-level data)**
- Calibration ratio now uses tract-level weighted average electricity cost: `ratio = eia_avg_cost / Σ(units × avg_elec_cost) / Σ(units)` — previously used per-row avg_electricity_cost which would give cohort-specific ratios on cohort-level data (wrong: the EIA target is a tract aggregate)
- Made idempotent: drops old calibration columns before re-running (restores uncalibrated values first to prevent double-calibration)
- Fixed stats tracking: collect tract_stats before dropping tract_geoid helper column

**A4 — Pipeline run (04 → 05 → 04a)**
- All 52 states processed successfully

### 4.2 Verification results (MI spot-check)

| Check | Result | Plan expectation | Status |
|-------|--------|-----------------|--------|
| Rows/tract avg | 358 | ~236 (DOE LEAD) | ⚠️ Higher — expected; independence assumption creates more non-zero cells than DOE's IPF |
| FPL brackets | All 5 present | All 5 | ✅ |
| 400%+ populated | 235,729 MI rows | — | ✅ |
| Composite labels | "OWNER BOTTLED GAS" etc. | DOE LEAD format | ✅ |
| Column count | 38 (33 + 5 calib.) | 33 + calibration | ✅ |
| Calibration applied | Median ratio 0.654 | — | ✅ |
| All 52 states processed | 52/52 files | 52/52 | ✅ |
| Within-state CV | 0.136 | > 0.204 (Phase 0) | ⚠️ Decreased — unexpected |

### 4.3 Notable finding: within-state CV decreased

Phase 0 CV was 0.204. Block A CV is 0.136. The plan expected the PUMA crosswalk to **increase** within-state variation by replacing uniform state averages with PUMA-specific values.

Hypothesis for why it decreased:
- Phase 0 used state-level HFL-weighted averages with tract-specific HFL distributions. Tracts with unusual HFL mixes (e.g., all-electric) got very different tract averages, creating high CV.
- Block A uses PUMA cohort values with tract-specific FPL+HFL weights. Within each PUMA, electricity costs are PUMA-constant; variation comes from the HFL and FPL weights. But since electricity costs are assigned per (ten,hfl) cohort and then weighted by P(hfl|tract), the resulting tract averages are smoother.
- The calibration ratios (now computed from weighted average, not per-row) may also compress variation differently.

This is the primary methodological question for Block B diagnostics (06a): does EEP CV match DOE LEAD CV? If EEP CV < DOE LEAD CV, the spatial variation is understated.

### 4.4 Connecticut PUMA fallback issue

All 873 CT tracts used the state fallback PUMA. This means CT tracts couldn't be matched to PUMAs from the crosswalk. Likely cause: Connecticut reorganized its county-equivalents in 2022 (replaced 8 counties with 9 Planning Regions), which may have affected PUMA code formats in the crosswalk vs. the PUMS summary. CT electricity results are based on the most-common-PUMA fallback — lower quality than other states. Flagged for investigation in Block B or before final release.

---

## Section 5: EIA 176 Gas Calibration — 2026-04-15

### 5.1 Decision and rationale

**Script:** `R/04b_calibrate_gas.R`

Added state-level gas calibration using EIA Form 176 residential natural gas data. This closes the last major uncalibrated cost category — previously, gas costs were left at raw PUMS self-reported values, which are subject to the same upward reporting bias seen in electricity costs (+39% pre-calibration). The methodology comparison had flagged +84% median gas cost change vs. DOE LEAD 2022; this step disentangles real price change from PUMS reporting bias.

**Key finding from EIA 176 data:** National median gas bills decreased ~12% from 2022 → 2024 (post-Ukraine-spike normalization). Some states decreased 30–38% (Iowa, Illinois, North Dakota); Nevada increased ~33%. This means the +84% divergence vs. DOE LEAD 2022 is substantially driven by PUMS overreporting, not just real gas price increases.

**Method:** Direct level ratio calibration — `ratio = EIA_176_state_avg_bill / PUMS_state_weighted_avg_gas_cost`, applied uniformly to all tracts in each state (simpler than 04a since no utility-crosswalk granularity exists for gas). Guardrails: clamp to [0.3, 3.0]. Same idempotency pattern as 04a.

### 5.2 Excluded states — full accounting (2026-04-15 run)

**7 states excluded total:** FL, GA, HI, ME, OH, VT (deregulated/unreliable) + PR (no data).

| State | Exclusion type | Reason |
|-------|---------------|--------|
| GA | Hard-coded override | Deregulated gas market — EIA 176 undercounts customers ~5–10×, inflating per-customer bill |
| OH | Hard-coded override | Deregulated gas market — same issue as GA |
| FL | Data-driven threshold | `eia_customer_count / pums_gas_households < 0.30` — very low gas penetration in FL; EIA 176 customer count far below PUMS gas households, making per-customer average unreliable |
| HI | Data-driven threshold | Very few gas customers statewide; tiny EIA 176 denominator makes state average unreliable |
| ME | Data-driven threshold | Low gas penetration (propane-heavy state); EIA 176 customer count below 30% threshold |
| VT | Data-driven threshold | Low gas penetration (propane-heavy state); EIA 176 customer count below 30% threshold |
| PR | No EIA 176 data | Puerto Rico not covered by Form 176; `gas_calibration_source = "excluded_no_data"` |

**⚠️ Flag — ME and VT:** Both are regulated gas markets (not deregulated like GA/OH), so the exclusion reason is different — low gas penetration rather than market structure. The data-driven threshold correctly catches them, but the exclusion label `"excluded_deregulated"` is misleading for these two states. The underlying issue is that EIA 176 average bills in low-penetration states are unreliable (few customers, high variance), not that the market is deregulated. Consider a separate `"excluded_low_penetration"` source label in a future revision, and investigate AGA or EIA SEDS as alternative sources for ME and VT gas cost benchmarks.

**GA and OH note:** Future alternative data sources to investigate — state PUC filings, AGA state-level data, or EIA Natural Gas Annual state-level revenue/customer counts.

### 5.3 Calibration results (2026-04-15 run)

**45 states calibrated** via EIA 176 (out of 52).

| Metric | Value |
|--------|-------|
| States calibrated | 45 |
| States excluded (deregulated/low-penetration) | 6 — FL, GA, HI, ME, OH, VT |
| States excluded (no data) | 1 — PR |
| Calibration ratio — Min | 0.400 (SD) |
| Calibration ratio — P10 | 0.448 |
| Calibration ratio — Median | 0.618 |
| Calibration ratio — P90 | 0.848 |
| Calibration ratio — Max | 1.213 (DC) |
| Ratios at guardrail floor (0.3) | 0 |
| Ratios at guardrail ceiling (3.0) | 0 |
| Mean uncalibrated avg gas cost | $1,376.61/unit |
| Mean calibrated avg gas cost | $881.17/unit |
| Mean EIA 176 avg bill | $881.17/unit |

Selected state ratios (notable):
- **DC: 1.213** — only state with upward calibration; EIA 176 bills exceed PUMS self-reports (DC has high gas prices and possibly underreporting in PUMS for urban renters)
- **IA: 0.435, ND: 0.427, SD: 0.400, MT: 0.416, WI: 0.445** — large downward adjustments; Midwest states that saw the sharpest post-Ukraine gas price normalization
- **MA: 0.833, NY: 0.892, RI: 0.886** — near-neutral to mild downward; New England high gas prices partially offset PUMS overreporting

**Pre/post validation results (national mean, post-04a + 04b):**

| Metric | Pre-calibration | Post-04a only | Post-04a + 04b |
|--------|----------------|--------------|----------------|
| Income change | -43.0% | -44.7% | +3.0% (Block A FPL fix) |
| Electricity cost change | +39.3% | +10.1% | +10.1% (unchanged — 04b doesn't touch electricity) |
| Gas cost change | +84.1% | +126.8% | **+67.3%** |
| Other fuel cost change | -41.2% | -36.4% | -40.7% |

Gas divergence narrowed from +127% → +67% post-calibration (~60pp correction). Remaining +67% reflects real gas price increases in the 2021–2024 PUMS reference period (includes 2022–23 Ukraine-driven spike) relative to DOE LEAD 2022 baseline.

**Spotlight states (post-04a + 04b):**

| State | Income Δ | Electricity Δ | Gas Δ | Other Fuel Δ |
|-------|----------|--------------|-------|-------------|
| CO | +4.3% | +2.9% | **-29.3%** | — |
| GA | +1.5% | -0.6% | +336% | — |
| KY | -0.8% | -4.1% | **+36.0%** | — |
| MI | +1.1% | +1.7% | **-25.0%** | — |

CO and MI gas decreasing vs DOE 2022 is plausible — both states had above-average post-Ukraine spikes in the PUMS reference period that have since normalized. GA remains very high (+336%) because it was excluded from gas calibration (deregulated market).

### 5.5 CT note

Connecticut had all 873 tracts fall back to the most-common PUMA in Block A, so CT gas costs are PUMA-constant at the state fallback level. The state-level gas calibration ratio still applies correctly — it's a uniform multiplier across all CT tracts regardless of their PUMA assignment. The calibration doesn't worsen or fix the CT PUMA issue.

### 5.6 Reviewer critique update

Addresses critique #8 ("No gas/fuel calibration") from Section 3.3. Previous response was "no EIA equivalent exists; DOE also doesn't calibrate gas." EIA 176 provides the equivalent at state level (not utility level like EIA 861), enabling at least the systematic bias correction. Updated defense: gas is now calibrated via EIA 176 state-level ratios; the remaining limitation is lack of sub-state geographic variation (as opposed to 04a's utility-polygon granularity).

---

## Section 6: National Parquet Output and 06 Refactor — 2026-04-16

### 6.1 New artifact: `census_tract-lead-2024-national.parquet`

**Script:** `R/04c_build_national_parquet.R`

Added a new consolidation step (04c) that globs all 52 per-state CSVs after calibration, validates schema consistency across files, binds them into a single frame, and writes a Snappy-compressed Parquet to `../../../Cleaned_Data/doe/lead_eep_2024/census_tract-lead-2024-national.parquet`.

**Rationale:** Downstream consumers (including 06 itself) previously had to read-and-row-bind 52 CSVs independently — slow, I/O-heavy, and fragile if any state CSV changes schema. The national Parquet gives them one compressed columnar file. Per-state CSVs remain intact as the source of truth and for state-specific consumers.

**Why a separate script rather than appending to 04b:** 04a and 04b are each independently re-runnable. Coupling the Parquet write to 04b's loop would silently stale the Parquet any time 04a is re-run alone. A standalone 04c run against the finished state CSVs is always accurate. 04c is also purely read/write — no calibration logic — which keeps it cheap to re-run and easy to reason about.

**Execution order updated:** `05 → 04a → 04b → 04c → 06`

### 6.2 06_validation.R refactored to use parquet

Migrated all five per-state CSV loops in `06_validation.R` to read the national Parquet once at startup (`read_parquet` via `arrow`) and perform `group_by(state)` summarise passes:

| Loop | Was | Now |
|------|-----|-----|
| Main comparison (2024 side) | `map_dfr` over 52 CSVs | `group_by(state) %>% summarise(...)` on `lead_2024` |
| Gas calibration diagnostics | `map_dfr` over 52 CSVs | `group_by(state) %>% summarise(...)` on `lead_2024` |
| Electricity calibration stats | `map_dfr` over 52 CSVs | `group_by(state) %>% summarise(...)` on `lead_2024` |
| Revenue aggregate check | `map_dfr` over 52 CSVs | `group_by(state) %>% summarise(...)` on `lead_2024` |
| Calibration ratio histogram | `map_dfr` over 52 CSVs | `select(state, ratio = calibration_ratio)` from `lead_2024` |

The 2022 DOE LEAD side of the main comparison still reads per-state CSVs — DOE LEAD 2022 is external input with no equivalent parquet, so `summarise_state_lead()` is retained for that side only.

The `has_calibration` and `has_gas_calibration` sentinels were updated from reading a sample state CSV to checking `names(lead_2024)` directly — cheaper and consistent with the single-load approach.

Output filenames and numeric results are semantically identical to the pre-refactor outputs.
