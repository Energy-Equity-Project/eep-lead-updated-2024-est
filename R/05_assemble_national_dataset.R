# 05_assemble_national_dataset.R
# ================================
# Reads state-level step-4 cohort files and reshapes them to match the
# DOE LEAD output schema exactly (33 columns), writing the final EEP LEAD 2024 files.
#
# Input:  ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024-step4.csv
#         (multiple rows per tract: one per cohort combination)
#
# Output: ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#
# Output schema (33 columns, matching DOE LEAD exactly):
#   state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl,
#   units, frequency,
#   hincp_x_units, elep_x_units, gasp_x_units, fulp_x_units,
#   hincp_valid_units, elep_valid_units, gasp_valid_units, fulp_valid_units,
#   ten,
#   white_alone_hispanic_or_latino, white_alone_not_hispanic_or_latino,
#   black_or_african_american_alone, american_indian_and_alaska_native_alone,
#   asian_alone, native_hawaiian_and_other_pacific_islander_alone,
#   some_other_race_alone, two_or_more_races,
#   less_than_high_school, high_school, associates_or_some_college, bachelors_or_higher,
#   avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost
#
# Demographic columns (8 race/ethnicity + 4 education) are set to NA in this version.
# They will be computed from PUMS microdata in v2.
#
# Composite label translation (from EEP format → DOE LEAD format):
#   ten_hfl:  "OWN UTILITY GAS"  → "OWNER UTILITY GAS"
#             "REN ELECTRICITY"  → "RENTER ELECTRICITY"
#   ten_bld:  "OWN 1 DETACHED"  → "OWNER 1 DETACHED"
#             "REN MOBILE_TRAILER" → "RENTER MOBILE_TRAILER"
#   ten_ybl6: "OWN 1940-59"     → "OWNER 1940-59"
#             "REN 2000-19"     → "RENTER 2000-19"
#   ten:      "OWN" / "REN" kept as-is (DOE LEAD uses same values)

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

# --- Helper: convert EEP composite label prefix to DOE LEAD format ---
# EEP uses "OWN " and "REN "; DOE LEAD uses "OWNER " and "RENTER "
convert_ten_label <- function(x) {
  x %>%
    str_replace("^OWN ", "OWNER ") %>%
    str_replace("^REN ",  "RENTER ")
}

# --- Process one state ---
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

  # Translate composite labels to DOE LEAD format (OWNER/RENTER prefix)
  step4 <- step4 %>%
    mutate(
      ten_hfl  = convert_ten_label(ten_hfl),
      ten_bld  = convert_ten_label(ten_bld),
      ten_ybl6 = convert_ten_label(ten_ybl6)
    )

  # Compute weighted product columns and valid units
  # DOE LEAD stores [cost] * [units] and [valid_units] so users can reaggregate
  lead_schema <- step4 %>%
    mutate(
      frequency          = 1,
      # Weighted products: avg × units (NA when avg is NA)
      hincp_x_units      = avg_income           * units,
      elep_x_units       = avg_electricity_cost * units,
      gasp_x_units       = avg_gas_cost         * units,
      fulp_x_units       = avg_other_fuel_cost  * units,
      # Valid units = units when estimate is available, NA otherwise
      hincp_valid_units  = if_else(!is.na(avg_income),           units, NA_real_),
      elep_valid_units   = if_else(!is.na(avg_electricity_cost), units, NA_real_),
      gasp_valid_units   = if_else(!is.na(avg_gas_cost),         units, NA_real_),
      fulp_valid_units   = if_else(!is.na(avg_other_fuel_cost),  units, NA_real_),
      # Demographic columns: NA in v1 (v2 will compute from PUMS)
      white_alone_hispanic_or_latino                     = NA_real_,
      white_alone_not_hispanic_or_latino                 = NA_real_,
      black_or_african_american_alone                    = NA_real_,
      american_indian_and_alaska_native_alone            = NA_real_,
      asian_alone                                        = NA_real_,
      native_hawaiian_and_other_pacific_islander_alone   = NA_real_,
      some_other_race_alone                              = NA_real_,
      two_or_more_races                                  = NA_real_,
      less_than_high_school                              = NA_real_,
      high_school                                        = NA_real_,
      associates_or_some_college                         = NA_real_,
      bachelors_or_higher                                = NA_real_
    ) %>%
    select(
      state, fip, fpl150, ten_ybl6, ten_bld, ten_hfl,
      units, frequency,
      hincp_x_units, elep_x_units, gasp_x_units, fulp_x_units,
      hincp_valid_units, elep_valid_units, gasp_valid_units, fulp_valid_units,
      ten,
      white_alone_hispanic_or_latino, white_alone_not_hispanic_or_latino,
      black_or_african_american_alone, american_indian_and_alaska_native_alone,
      asian_alone, native_hawaiian_and_other_pacific_islander_alone,
      some_other_race_alone, two_or_more_races,
      less_than_high_school, high_school, associates_or_some_college, bachelors_or_higher,
      avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost
    )

  write.csv(lead_schema, output_file, row.names = FALSE)

  # Remove step-4 intermediate file after successful assembly
  file.remove(step4_file)

  n_tracts  <- n_distinct(lead_schema$fip)
  n_rows    <- nrow(lead_schema)
  cat(sprintf(" %d tracts, %.0f rows/tract avg → %s\n",
              n_tracts, n_rows / n_tracts, basename(output_file)))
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

cat("\nRun 04a_calibrate_electricity.R, then 04b_calibrate_gas.R, then 06_validation.R.\n")
