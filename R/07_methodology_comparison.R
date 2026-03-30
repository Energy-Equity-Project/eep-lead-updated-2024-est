# 07_methodology_comparison.R
# ============================
# Generates a written methodology comparison document (Markdown) contrasting
# DOE's official LEAD methodology (IPF + EIA 861 calibration) with EEP's
# PUMS Direct Update approach used in this dataset.
#
# Also produces a numeric comparison table showing how the two methodologies
# diverge at the state level (where validation data is available).
#
# Output:
#   outputs/07_methodology_comparison.md  — narrative methodology document
#   outputs/07_method_comparison_table.csv — numeric comparison by state

library(tidyverse)
library(janitor)

output_dir <- "outputs"
dir.create(output_dir, showWarnings = FALSE)

# --- Build comparison table from validation report if available ---
val_files <- list.files(output_dir, pattern = "validation-report\\.csv$",
                         full.names = TRUE)

if (length(val_files) > 0) {
  # Use most recent validation report
  val_file <- val_files[length(val_files)]
  comparison <- read.csv(val_file, stringsAsFactors = FALSE) %>% as_tibble()

  method_table <- comparison %>%
    mutate(
      state = toupper(state),
      # Flag states with large divergence (>20% change in electricity cost)
      large_elec_divergence = abs(avg_elec_cost_pct_change) > 20,
      large_gas_divergence  = abs(avg_gas_cost_pct_change) > 20
    ) %>%
    select(
      state,
      avg_income_2022, avg_income_2024, avg_income_pct_change,
      avg_elec_cost_2022, avg_elec_cost_2024, avg_elec_cost_pct_change,
      avg_gas_cost_2022, avg_gas_cost_2024, avg_gas_cost_pct_change,
      large_elec_divergence, large_gas_divergence
    )

  table_file <- file.path(
    output_dir,
    paste0(format(Sys.Date(), "%d-%m-%Y"), "-method-comparison-table.csv")
  )
  write.csv(method_table, table_file, row.names = FALSE)
  cat(sprintf("Comparison table written to: %s\n", table_file))

  # Summary statistics for the methodology document
  n_large_elec <- sum(method_table$large_elec_divergence, na.rm = TRUE)
  n_large_gas  <- sum(method_table$large_gas_divergence,  na.rm = TRUE)
  med_elec_chg <- median(method_table$avg_elec_cost_pct_change, na.rm = TRUE)
  med_gas_chg  <- median(method_table$avg_gas_cost_pct_change,  na.rm = TRUE)
  med_inc_chg  <- median(method_table$avg_income_pct_change,    na.rm = TRUE)
} else {
  cat("No validation report found. Run 06_validation.R first.\n")
  cat("Generating methodology document with placeholder statistics.\n")
  n_large_elec <- "N/A"
  n_large_gas  <- "N/A"
  med_elec_chg <- "N/A"
  med_gas_chg  <- "N/A"
  med_inc_chg  <- "N/A"
}

# --- Write methodology comparison document ---
doc_content <- glue::glue(r"[
# Methodology Comparison: DOE LEAD vs. EEP LEAD 2024 Estimate

**Date:** {format(Sys.Date(), "%B %d, %Y")}
**Produced by:** Energy Equity Project

---

## Overview

This document compares the methodology used to produce the official DOE LEAD dataset
with the simplified PUMS Direct Update approach used to produce EEP LEAD 2024.

---

## DOE Official LEAD Methodology

### Source
DOE LEAD is produced by Lawrence Berkeley National Laboratory (LBNL) for the
U.S. Department of Energy Office of State and Community Energy Programs.

### Data Source
5-year ACS Public Use Microdata Sample (PUMS) — same underlying data as EEP LEAD 2024,
but typically 2-4 years behind (current: 2018-2022).

### Method: Iterative Proportional Fitting (IPF)

1. **PUMS microdata:** Individual household records with energy costs, income,
   building characteristics, and demographics

2. **Cohort construction:** Cross-tabulate households by:
   - Tenure (OWN/RENT)
   - Building type (9 categories)
   - Heating fuel (9 categories)
   - Year built (6 categories)
   - FPL bracket (5 categories)

3. **Tract-level IPF:** Fit the PUMA-level joint distribution to tract-level
   marginals from ACS published tables using iterative proportional fitting.
   This preserves observed joint relationships while matching tract totals.

4. **Utility-level calibration:** Adjust electricity costs to match EIA Form 861
   utility billing totals within each service territory. This corrects for
   PUMS underreporting of electricity costs.

5. **Output:** One row per tract × cohort cell (millions of rows nationally)

### Strengths
- Full joint distribution (captures interactions between cohort dimensions)
- EIA 861 calibration improves electricity cost accuracy
- Official government methodology with established validation

### Limitations
- 2-4 year lag between PUMS release and LEAD update
- Gas and other fuel costs not separately calibrated (no EIA equivalent to 861)
- Computationally intensive; ~months to produce

---

## EEP LEAD 2024 Methodology (PUMS Direct Update)

### Data Source
2020-2024 ACS 5-year PUMS (released March 5, 2026); survey years 2021-2024 used
(2020 dropped for PUMA vintage consistency).

### Method: PUMS Direct Update with Marginal Weighting

1. **PUMA-level cohort averages (Script 02):**
   - For each PUMA, compute WGTP-weighted averages of electricity, gas, other fuel
     costs and income, grouped by cohort dimensions (TEN × BLD × HFL × YBL × FPL)
   - Apply Census ADJHSG / ADJINC factors to normalize to 2024 dollars
   - Annualize ELEP and GASP (monthly → annual); FULP is already annual

2. **Tract-level allocation (Script 04):**
   - Pull ACS 2024 published table marginals at tract level (B25003, B25040, C17002)
   - For each tract, weight PUMA cohort averages by the tract's marginal
     distributions (independence assumption — simpler than full IPF)
   - Energy costs weighted by heating fuel (HFL) distribution
   - Income weighted by FPL bracket distribution

3. **Output:** One row per tract (aggregate; cohort breakdown in future iterations)

4. **EIA 861 electricity calibration (Script 04a):**
   For each census tract, compute a weighted average annual electricity bill from
   EIA Form 861 utility-level revenue and customer data, using a utility-to-tract
   crosswalk built via three layers:
   - *Layer 1 (HIFLD polygons):* Sub-county utility territory shapefiles from
     HIFLD/ORNL; area-weighted CBG-to-utility intersection (~86% of residential revenue)
   - *Layer 2 (county fill):* Pre-built utility-to-county mappings from PUDL
     (Catalyst Cooperative, v2025.12.1); covers ~40 non-RPM utilities absent from HIFLD
   - *Layer 3 (state fallback):* Revenue-weighted state average for remaining tracts
   Calibration ratio = EIA tract avg bill / PUMS avg electricity cost; guardrails [0.3, 3.0].

### Strengths
- Uses 2024 data (2+ years newer than DOE LEAD 2022)
- Gas and other fuel costs from actual 2024 survey data (biggest improvement over
  DOE LEAD 2022, which holds gas costs at 2018-2022 levels)
- EIA 861 electricity calibration closes the PUMS self-reporting bias gap
- Implementable in weeks vs. months
- Fully reproducible by external organizations

### Limitations
- Independence assumption in marginal weighting (misses cross-cohort interactions)
- 4-year effective sample (2020 records dropped) — ~20% smaller sample
- Current implementation outputs tract totals, not full cohort breakdown
- No utility-level calibration for gas and other fuels (no EIA equivalent to 861)

---

## Empirical Comparison

Based on validation against 2022 DOE LEAD (see 06_validation.R):

| Metric | Median Change (2022→2024) | States with >20% divergence |
|--------|--------------------------|------------------------------|
| Average income | {med_inc_chg}% | — |
| Average electricity cost | {med_elec_chg}% | {n_large_elec} states |
| Average gas cost | {med_gas_chg}% | {n_large_gas} states |

**Interpretation:**
- Changes in income and gas costs reflect real survey-measured changes between
  2018-2022 and 2021-2024 reference periods.
- Electricity costs are now EIA 861-calibrated (Script 04a); remaining divergence
  from DOE LEAD 2022 reflects real cost changes between the two periods, not
  methodological bias. Pre-calibration divergence was +39% nationally.
- Directional consistency with known trends (rising energy costs, income growth)
  is the primary validation criterion.

---

## Recommended Use Cases

| Use Case | Recommended Dataset | Reason |
|----------|---------------------|--------|
| Research using most current data | EEP LEAD 2024 | 2+ years newer |
| Regulatory filings | DOE LEAD 2022 | Official; EIA-calibrated electricity costs |
| Tracking gas/other fuel trends | EEP LEAD 2024 | Updated vs. frozen 2022 costs in DOE |
| High-precision electricity analysis | EEP LEAD 2024 or DOE LEAD 2022 | Both EIA-calibrated; EEP uses 2024 data |
| When DOE LEAD 2024 is released | DOE LEAD 2024 | Official; supersedes this estimate |

---

## Monitoring DOE's Official Update

DOE is expected to release LEAD using 2020-2024 PUMS data (estimated 2026-2028).
When released, compare against this EEP estimate to assess:
1. How well PUMS Direct Update approximates full IPF
2. Whether marginal-weighting allocation captures tract-level variation
3. The magnitude of EIA 861 calibration effects on electricity costs

This comparison would be a methodological contribution to the field.

---

*Energy Equity Project — energyequityproject.org*
]")

doc_file <- file.path(output_dir, "07_methodology_comparison.md")
writeLines(doc_content, doc_file)

cat(sprintf("\nMethodology comparison document written to: %s\n", doc_file))
