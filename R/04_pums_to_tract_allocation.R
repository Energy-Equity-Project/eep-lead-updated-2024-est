# 04_pums_to_tract_allocation.R
# ==============================
# Allocates PUMA-level cohort energy cost and income averages to census tracts
# using tract-level marginal distributions from ACS published tables.
#
# Method: Marginal weighting
#   For each tract, compute a weighted average of PUMA cohort values using
#   the tract's own ACS marginal distributions as weights. Each cost/income
#   variable uses the most informative dimension:
#     - avg_electricity_cost: weighted by heating fuel (HFL) distribution
#     - avg_gas_cost:         weighted by heating fuel (HFL) distribution
#     - avg_other_fuel_cost:  weighted by heating fuel (HFL) distribution
#     - avg_income:           weighted by FPL bracket (C17002) distribution
#     - units:                total housing units from B25003
#
# Input:
#   ../../../Cleaned_Data/us_census/pums/[state]_puma_cohort_summary.csv
#   ../../../Data/us_census/acs/2024/tract/B25003_[state].csv  (tenure)
#   ../../../Data/us_census/acs/2024/tract/B25040_[state].csv  (heating fuel)
#   ../../../Data/us_census/acs/2024/tract/C17002_[state].csv  (income/poverty)
#
# Output (per-state, appended into national file in script 05):
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024-step4.csv
#
# Note: Output of this step is intermediate; script 05 reshapes it to match
#       the full DOE LEAD schema.

library(tidyverse)
library(janitor)

# --- Paths ---
pums_dir   <- "../../../Cleaned_Data/us_census/pums"
acs_dir    <- "../../../Data/us_census/acs/2024/tract"
output_dir <- "../../../Cleaned_Data/doe/lead_eep_2024"

dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)

# --- ACS variable mappings ---
# Map ACS variable codes to LEAD cohort categories for each table.

# B25040: House Heating Fuel
# Variables: B25040_001=total, B25040_002=utility gas, B25040_003=bottled gas,
#            B25040_004=electricity, B25040_005=fuel oil, B25040_006=coal/coke,
#            B25040_007=wood, B25040_008=solar, B25040_009=other, B25040_010=no fuel
hfl_map <- tibble(
  variable = paste0("B25040_0", str_pad(2:10, 2, pad = "0")),
  hfl      = c("UTILITY GAS", "BOTTLED/TANK/LP GAS", "ELECTRICITY",
               "FUEL OIL/KEROSENE", "COAL/COKE", "WOOD", "SOLAR",
               "OTHER FUEL", "NO FUEL")
)

# C17002: Ratio of Income to Poverty Level (last 12 months)
# Variables: C17002_001=total, C17002_002=<0.50, C17002_003=0.50-0.99,
#            C17002_004=1.00-1.24, C17002_005=1.25-1.49, C17002_006=1.50-1.84,
#            C17002_007=1.85-1.99, C17002_008=2.00+
# Map to LEAD FPL brackets (0-100%, 100-150%, 150-200%, 200-400%, 400%+)
fpl_map <- tibble(
  variable = paste0("C17002_00", 2:8),
  fpl150   = c("0-100%", "0-100%",       # <0.50, 0.50-0.99
               "100-150%", "100-150%",   # 1.00-1.24, 1.25-1.49
               "150-200%", "150-200%",   # 1.50-1.84, 1.85-1.99
               "200-400%")               # 2.00+ (note: can't split 200-400 vs 400+ from C17002)
  # C17002 cannot distinguish 200-400% vs 400%+; use B17017 or income data for finer split if needed
)

# --- State list ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# --- Helper: load ACS table for a state ---
load_acs_table <- function(table_code, state_abbr, acs_dir) {
  path <- file.path(acs_dir, paste0(table_code, "_", tolower(state_abbr), ".csv"))
  if (!file.exists(path)) {
    return(NULL)
  }
  read.csv(path, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names() %>%
    filter(str_detect(variable, paste0("^", table_code)))
}

# --- Process one state ---
process_state <- function(state_abbr) {
  pums_file <- file.path(pums_dir, paste0(state_abbr, "_puma_cohort_summary.csv"))
  output_file <- file.path(output_dir,
                            paste0(state_abbr, "-census_tract-lead-2024-step4.csv"))

  if (!file.exists(pums_file)) {
    cat(sprintf("  SKIP %-4s — PUMA summary not found\n", state_abbr))
    return(invisible(NULL))
  }

  cat(sprintf("  %-4s  Allocating...", state_abbr))

  # Load PUMA cohort summaries
  pums <- read.csv(pums_file, stringsAsFactors = FALSE) %>% as_tibble()

  # Load ACS tract marginals
  b25003 <- load_acs_table("B25003", state_abbr, acs_dir)  # tenure (total units)
  b25040 <- load_acs_table("B25040", state_abbr, acs_dir)  # heating fuel
  c17002 <- load_acs_table("C17002", state_abbr, acs_dir)  # income/poverty

  if (is.null(b25003) || is.null(b25040) || is.null(c17002)) {
    cat(sprintf("  SKIP %-4s — ACS marginals not found (run 03_collect_acs_tract_marginals.R first)\n",
                state_abbr))
    return(invisible(NULL))
  }

  # Extract tract FIPS and total housing units from B25003
  tract_units <- b25003 %>%
    filter(variable == "B25003_001") %>%
    select(geoid, estimate) %>%
    rename(fip = geoid, total_units = estimate)

  # Extract PUMA code for each tract using the state FIPS prefix in GEOID
  # GEOID format for tracts: "1400000US[state FIPS 2-digit][county FIPS 3-digit][tract 6-digit]"
  # PUMA crosswalk would be ideal, but here we use the state-level PUMA-to-tract relationship
  # from the ACS data. The tract GEOID encodes the state+county+tract FIPS.
  # We join tracts to PUMAs via the PUMA crosswalk file from the Census Bureau.
  # For now, use a simplified approach: assign each tract the state-level PUMA average
  # (treating the whole state as one PUMA), then refine with crosswalk in a future version.
  #
  # TODO: Replace with Census PUMA-to-tract crosswalk for proper within-state allocation.
  # Crosswalk available at: https://www.census.gov/geographies/reference-files/time-series/geo/relationship-files.html
  # For now, compute state-level weighted averages as an approximation.

  # Collapse PUMA summaries to state level (weighted by n_units)
  # This is a temporary simplification; proper allocation requires PUMA-to-tract crosswalk
  state_hfl_avg <- pums %>%
    group_by(hfl) %>%
    summarise(
      avg_electricity_cost = sum(n_units * avg_electricity_cost, na.rm = TRUE) /
                             sum(n_units[!is.na(avg_electricity_cost)]),
      avg_gas_cost         = sum(n_units * avg_gas_cost, na.rm = TRUE) /
                             sum(n_units[!is.na(avg_gas_cost)]),
      avg_other_fuel_cost  = sum(n_units * avg_other_fuel_cost, na.rm = TRUE) /
                             sum(n_units[!is.na(avg_other_fuel_cost)])
    ) %>%
    ungroup()

  state_fpl_avg <- pums %>%
    group_by(fpl150) %>%
    summarise(
      avg_income = sum(n_units * avg_income, na.rm = TRUE) /
                   sum(n_units[!is.na(avg_income)])
    ) %>%
    ungroup()

  # Compute HFL distribution for each tract from B25040
  tract_hfl <- b25040 %>%
    inner_join(hfl_map, by = "variable") %>%
    select(geoid, hfl, estimate) %>%
    rename(fip = geoid, hfl_units = estimate) %>%
    group_by(fip) %>%
    mutate(total_hfl = sum(hfl_units, na.rm = TRUE),
           hfl_share = hfl_units / total_hfl) %>%
    ungroup()

  # Compute FPL distribution for each tract from C17002
  tract_fpl <- c17002 %>%
    inner_join(fpl_map, by = "variable") %>%
    select(geoid, fpl150, estimate) %>%
    rename(fip = geoid, fpl_units = estimate) %>%
    group_by(fip, fpl150) %>%
    summarise(fpl_units = sum(fpl_units, na.rm = TRUE)) %>%
    ungroup() %>%
    group_by(fip) %>%
    mutate(total_fpl = sum(fpl_units, na.rm = TRUE),
           fpl_share = fpl_units / total_fpl) %>%
    ungroup()

  # Allocate energy costs using HFL-weighted averages
  tract_energy <- tract_hfl %>%
    left_join(state_hfl_avg, by = "hfl") %>%
    group_by(fip) %>%
    summarise(
      avg_electricity_cost = sum(hfl_share * avg_electricity_cost, na.rm = TRUE),
      avg_gas_cost         = sum(hfl_share * avg_gas_cost,         na.rm = TRUE),
      avg_other_fuel_cost  = sum(hfl_share * avg_other_fuel_cost,  na.rm = TRUE)
    ) %>%
    ungroup()

  # Allocate income using FPL-weighted averages; also compute FPL cohort output
  tract_income <- tract_fpl %>%
    left_join(state_fpl_avg, by = "fpl150") %>%
    group_by(fip) %>%
    summarise(avg_income = sum(fpl_share * avg_income, na.rm = TRUE)) %>%
    ungroup()

  # Assemble final tract-level output
  tract_output <- tract_units %>%
    left_join(tract_energy, by = "fip") %>%
    left_join(tract_income, by = "fip") %>%
    mutate(state = state_abbr)

  write.csv(tract_output, output_file, row.names = FALSE)

  cat(sprintf(" %d tracts → %s\n", nrow(tract_output), basename(output_file)))
  invisible(output_file)
}

# --- Main ---
cat("Allocating PUMA cohort summaries to census tracts...\n\n")
walk(states, process_state)
cat(sprintf("\nStep 4 complete. Intermediate files at: %s\n", normalizePath(output_dir)))
cat("Run 05_assemble_national_dataset.R to reshape into DOE LEAD schema.\n")
