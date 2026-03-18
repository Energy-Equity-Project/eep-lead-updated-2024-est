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

# ACS table codes and the variable used to pull the full table
# acs_collect() accepts variable codes (e.g., "B25003_001") and pulls all
# variables in the table automatically.
tables <- list(
  B25003 = "B25003_001",  # Tenure: total, owned, rented
  B25024 = "B25024_001",  # Units in structure
  B25040 = "B25040_001",  # House heating fuel
  B25034 = "B25034_001",  # Year structure built
  C17002 = "C17002_001"   # Ratio of income to poverty level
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
