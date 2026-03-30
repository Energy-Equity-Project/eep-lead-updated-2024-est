# 03a_collect_cbg_households.R
# =============================
# Downloads ACS 2024 B25001 (Total Housing Units) at census block group level
# with geometry for all 52 states. Output is used by 03b to spatially intersect
# block groups with utility territory polygons to build the tract-utility crosswalk.
#
# Why block groups and not tracts?
#   Block groups are the smallest geographic unit where ACS publishes housing
#   unit counts with geometry. Using CBGs (not tracts) improves assignment
#   accuracy where utility territory boundaries cut across tract interiors.
#   Households assigned by area-share within CBGs; aggregated to tract in 03b.
#
# Output:
#   ../../../Data/us_census/acs/2024/block_group/B25001_[state].gpkg
#   (via acs_collector.R — skips states already collected)
#
# Estimated runtime: ~10-15 min (Census API throttling is the bottleneck)
#
# Requirements:
#   - CENSUS_API_KEY environment variable must be set
#   - sf package installed (for .gpkg geometry output)

library(tidyverse)

# Source the ACS collector from eep-pipeline-core
source("../../../Internal/data-pipelines/eep-pipeline-core/collectors/acs_collector.R")

# --- Configuration ---
acs_year      <- 2024
acs_geography <- "block group"  # acs_collector.R creates dir as "block group" (with space)
acs_base_path <- "../../../Data/us_census/acs"

# B25001_001 = Total housing units (block group level)
# This is the denominator for area-weighted household allocation in 03b.
cbg_variables <- "B25001_001"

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
  "Collecting ACS %d 5-year block group B25001 for %d states (with geometry)...\n\n",
  acs_year, length(states)
))

success_count <- 0
error_states  <- character(0)

for (state in states) {
  cat(sprintf("--- %s ---\n", state))

  tryCatch({
    acs_collect(
      variables = cbg_variables,
      geography = acs_geography,
      year      = acs_year,
      state     = state,
      survey    = "acs5",
      geometry  = TRUE,   # .gpkg output with CBG polygon geometry
      force     = FALSE,  # skip if already collected
      base_path = acs_base_path
    )
    success_count <- success_count + 1
  }, error = function(e) {
    cat(sprintf("  ERROR collecting B25001 for %s: %s\n", state, e$message))
    error_states <<- c(error_states, state)
  })
}

# --- Summary ---
cat(sprintf("\n=== Collection Complete ===\n"))
cat(sprintf("States succeeded: %d / %d\n", success_count, length(states)))

if (length(error_states) > 0) {
  cat(sprintf(
    "States with errors (%d): %s\n",
    length(error_states),
    paste(error_states, collapse = ", ")
  ))
  cat("Re-run with force = TRUE for those states if needed.\n")
}

cat(sprintf("Files saved to: %s/%d/block_group/\n", acs_base_path, acs_year))
cat("Next step: run 03b_build_utility_tract_crosswalk.R\n")
