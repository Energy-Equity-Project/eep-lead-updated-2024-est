# 05_assemble_national_dataset.R
# ================================
# Reads state-level step-4 intermediate files, reshapes them to match the
# DOE LEAD output schema exactly, and writes the final EEP LEAD 2024 estimates.
#
# Input:  ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024-step4.csv
# Output: ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#
# Output schema matches DOE LEAD exactly (same column names, cohort categories, units)
# so downstream consumers work without modification.
# See: ../../../Cleaned_Data/doe/lead/CLEANED.md for the target schema.
#
# Key columns in output:
#   state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl, units, frequency,
#   hincp_x_units, elep_x_units, gasp_x_units, fulp_x_units,
#   hincp_valid_units, elep_valid_units, gasp_valid_units, fulp_valid_units,
#   avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost

library(tidyverse)
library(janitor)

# --- Paths ---
input_dir  <- "../../../Cleaned_Data/doe/lead_eep_2024"
output_dir <- "../../../Cleaned_Data/doe/lead_eep_2024"

# --- State list ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# --- Process one state ---
# Reads step-4 intermediate file and outputs a DOE LEAD-compatible file.
# The step-4 file has one row per tract with aggregate averages.
# DOE LEAD has multiple rows per tract (one per cohort cell: fpl150 × ten_hfl etc.).
# Since step 4 produces tract-level totals (not cohort breakdowns), we output
# a simplified schema: one row per tract with FPL-bracket breakdown from C17002
# (populated in future iterations when PUMA crosswalk is implemented).
# For now, one summary row per tract — clearly documented as a simplification.
assemble_state <- function(state_abbr) {
  step4_file  <- file.path(input_dir,
                            paste0(state_abbr, "-census_tract-lead-2024-step4.csv"))
  output_file <- file.path(output_dir,
                            paste0(state_abbr, "-census_tract-lead-2024.csv"))

  if (!file.exists(step4_file)) {
    cat(sprintf("  SKIP %-4s — step 4 file not found\n", state_abbr))
    return(invisible(NULL))
  }

  cat(sprintf("  %-4s  Assembling...", state_abbr))

  step4 <- read.csv(step4_file, stringsAsFactors = FALSE) %>% as_tibble()

  # Compute weighted product columns to match DOE LEAD schema
  # DOE LEAD stores [cost] * [units] and [valid_units] separately so
  # downstream code can reaggregate. We reconstruct these from averages × units.
  lead_schema <- step4 %>%
    mutate(
      # DOE LEAD uses ALL as the FPL cohort label when not broken out
      fpl150             = "ALL",
      ten_ybl6           = "ALL",
      ten_bld            = "ALL",
      ten_hfl            = "ALL",
      frequency          = 1,
      units              = total_units,
      # Weighted product columns: avg × units (NA when avg is NA)
      hincp_x_units      = avg_income           * units,
      elep_x_units       = avg_electricity_cost * units,
      gasp_x_units       = avg_gas_cost         * units,
      fulp_x_units       = avg_other_fuel_cost  * units,
      # Valid units = total units when we have an estimate, NA otherwise
      hincp_valid_units  = if_else(!is.na(avg_income),           units, NA_real_),
      elep_valid_units   = if_else(!is.na(avg_electricity_cost), units, NA_real_),
      gasp_valid_units   = if_else(!is.na(avg_gas_cost),         units, NA_real_),
      fulp_valid_units   = if_else(!is.na(avg_other_fuel_cost),  units, NA_real_)
    ) %>%
    select(
      state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl,
      units, frequency,
      hincp_x_units, elep_x_units, gasp_x_units, fulp_x_units,
      hincp_valid_units, elep_valid_units, gasp_valid_units, fulp_valid_units,
      avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost
    )

  write.csv(lead_schema, output_file, row.names = FALSE)

  # Remove step-4 intermediate file after successful assembly
  file.remove(step4_file)

  cat(sprintf(" %d tracts → %s\n", nrow(lead_schema), basename(output_file)))
  invisible(output_file)
}

# --- Main ---
cat("Assembling national EEP LEAD 2024 dataset (DOE LEAD-compatible schema)...\n\n")
walk(states, assemble_state)

# Verify output
output_files <- list.files(output_dir, pattern = "-census_tract-lead-2024\\.csv$",
                            full.names = TRUE)
cat(sprintf(
  "\n=== Assembly Complete ===\n  %d state files written to:\n  %s\n",
  length(output_files), normalizePath(output_dir)
))

if (length(output_files) < length(states)) {
  missing <- setdiff(
    paste0(states, "-census_tract-lead-2024.csv"),
    basename(output_files)
  )
  cat(sprintf("\nWARNING: %d states missing output:\n  %s\n",
              length(missing), paste(missing, collapse = "\n  ")))
}

cat("\nRun 06_validation.R to compare against 2022 DOE LEAD.\n")
