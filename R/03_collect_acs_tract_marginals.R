# 03_collect_acs_tract_marginals.R
# =================================
# Pulls ACS 2020-2024 5-year published table estimates at census tract level
# for all states. These marginal distributions are used in script 04 to allocate
# PUMA-level cohort averages to individual census tracts.
#
# Tables collected:
#   B25003 — Tenure (own/rent)
#   B25024 — Units in structure (building type)
#   B25040 — House heating fuel
#   B25034 — Year structure built
#   C17002 — Ratio of income to poverty level (FPL brackets)
#
# Output: ../../../Data/us_census/acs/2024/tract/[TABLE]_[state].csv
#         (via acs_collector.R registry — skips tables already collected)
#
# Requirements:
#   - CENSUS_API_KEY environment variable must be set
#   - acs_collector.R available at relative path below

library(tidyverse)

# Source the ACS collector from eep-pipeline-core
source("../../../Internal/data-pipelines/eep-pipeline-core/collectors/acs_collector.R")

# --- Configuration ---
acs_year       <- 2024
acs_geography  <- "tract"
acs_base_path  <- "../../../Data/us_census/acs"

# ACS table codes and all variables to collect.
# acs_collect() requests exactly the variables listed; it does NOT auto-expand
# to the full table. Include every sub-variable needed for allocation.
#
# B25003: only total housing units needed (script 04 uses B25003_001 only)
# B25024: all 11 unit-type categories (for future PUMA-level allocation)
# B25040: all 10 heating-fuel categories (required by script 04 hfl_map)
# B25034: all 11 year-built categories (for future PUMA-level allocation)
# C17002: all 8 income-to-poverty-ratio brackets (required by script 04 fpl_map)
tables <- list(
  B25003 = "B25003_001",
  B25024 = paste0("B25024_0", str_pad(1:11, 2, pad = "0")),
  B25040 = paste0("B25040_0", str_pad(1:10, 2, pad = "0")),
  B25034 = paste0("B25034_0", str_pad(1:11, 2, pad = "0")),
  C17002 = paste0("C17002_00", 1:8)
)

# --- State list ---
states <- c(
  "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL",
  "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME",
  "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH",
  "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI",
  "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI",
  "WY", "PR"
)

# --- Collection loop ---
cat(sprintf(
  "Collecting ACS %d 5-year tract marginals for %d states...\n\n",
  acs_year, length(states)
))

for (state in states) {
  cat(sprintf("--- %s ---\n", state))

  for (table_name in names(tables)) {
    lead_var <- tables[[table_name]]

    tryCatch({
      acs_collect(
        variables  = lead_var,
        geography  = acs_geography,
        year       = acs_year,
        state      = state,
        survey     = "acs5",
        geometry   = FALSE,
        force      = FALSE,
        base_path  = acs_base_path
      )
    }, error = function(e) {
      cat(sprintf("  ERROR collecting %s for %s: %s\n", table_name, state, e$message))
    })
  }
}

cat("\nCollection complete.\n")
cat(sprintf("Files saved to: %s/2024/tract/\n", acs_base_path))
