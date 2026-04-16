# 04b_calibrate_gas.R
# ====================
# Applies EIA 176 state-level calibration to natural gas costs in the assembled
# EEP LEAD 2024 state files. This corrects for PUMS self-reporting bias and
# reflects post-Ukraine price normalization in 2024 data.
#
# Method:
#   1. Compute state-level weighted average gas cost from assembled LEAD files
#   2. Look up state average annual residential gas bill from EIA Form 176 (2024)
#   3. Calibration ratio = EIA_176_state_avg_bill / PUMS_state_weighted_avg_gas_cost
#      Guardrails: clamp to [0.3, 3.0]
#   4. Apply ratio uniformly to all tracts in each state
#
# Excluded states:
#   - GA, OH: deregulated gas markets — EIA 176 undercounts customers (~5-10x
#     inflated per-customer bills). Hard-coded override; flagged for future
#     investigation using PUC filings or AGA data.
#   - Data-driven check: also excludes states where
#     eia_customer_count / pums_gas_households < 0.30.
#
# Input:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   ../../../Cleaned_Data/eia/176/15-04-2026-eia-176-residential-natural-gas.csv
#
# Output:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   (overwrites in place; adds columns: gas_calibration_ratio, gas_calibration_source,
#    eia_176_avg_gas_cost — originals preserved as *_uncalibrated)
#   outputs/04b_gas_calibration_diagnostics.csv
#
# Run AFTER 04a_calibrate_electricity.R.

library(tidyverse)
library(janitor)

# --- Paths ---
lead_2024_dir <- "../../../Cleaned_Data/doe/lead_eep_2024"
eia_176_path  <- "../../../Cleaned_Data/eia/176/15-04-2026-eia-176-residential-natural-gas.csv"
output_dir    <- "outputs"

dir.create(output_dir, showWarnings = FALSE)

# --- Constants ---
RATIO_MIN                  <- 0.3
RATIO_MAX                  <- 3.0
CUSTOMER_COUNT_THRESHOLD   <- 0.30   # min EIA/PUMS customer ratio before exclusion

# Deregulated gas markets — EIA 176 underrepresents customers in these states
DEREGULATED_GAS_STATES <- c("ga", "oh")

# --- State list ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# ============================================================
# STEP 1: Load EIA 176 2024 state-level data
# ============================================================

cat("Loading EIA 176 2024 residential gas bills...\n")

# Build full-name to abbreviation lookup (includes DC; PR not in EIA 176)
state_name_to_abbr <- c(
  setNames(tolower(state.abb), tolower(state.name)),
  "district of columbia" = "dc"
)

eia_176 <- read.csv(eia_176_path, stringsAsFactors = FALSE) %>%
  as_tibble() %>%
  clean_names() %>%
  filter(year == 2024) %>%
  mutate(
    state_abbr = state_name_to_abbr[tolower(state)]
  ) %>%
  filter(!is.na(state_abbr)) %>%
  select(
    state_abbr,
    eia_avg_annual_bill   = avg_annual_residential_nat_gas_bill,
    eia_customer_count    = residential_nat_gas_customer_count
  )

cat(sprintf("  EIA 176 2024 state rows: %d\n", nrow(eia_176)))

# ============================================================
# STEP 2: Compute PUMS state-level weighted average gas cost
# ============================================================

cat("\nComputing PUMS state-level weighted average gas costs...\n")

pums_state_gas <- map_dfr(states, function(state_abbr) {
  lead_file <- file.path(lead_2024_dir,
                          sprintf("%s-census_tract-lead-2024.csv", state_abbr))
  if (!file.exists(lead_file)) return(NULL)

  d <- read.csv(lead_file, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names()

  # Idempotency: use uncalibrated values if a prior run already applied calibration
  gasp_x_col  <- if ("gasp_x_units_uncalibrated" %in% names(d)) "gasp_x_units_uncalibrated" else "gasp_x_units"
  gasp_vl_col <- "gasp_valid_units"

  if (!gasp_x_col %in% names(d) || !gasp_vl_col %in% names(d)) return(NULL)

  gasp_x       <- d[[gasp_x_col]]
  gasp_valid   <- d[[gasp_vl_col]]
  total_gasp   <- sum(gasp_x, na.rm = TRUE)
  total_valid  <- sum(gasp_valid, na.rm = TRUE)

  tibble(
    state_abbr            = state_abbr,
    pums_state_avg_gas    = if (total_valid > 0) total_gasp / total_valid else NA_real_,
    pums_gas_households   = total_valid
  )
})

cat(sprintf("  States with PUMS gas data: %d\n", sum(!is.na(pums_state_gas$pums_state_avg_gas))))

# ============================================================
# STEP 3: Compute calibration ratios
# ============================================================

cat("\nComputing calibration ratios...\n")

state_ratios <- pums_state_gas %>%
  left_join(eia_176, by = "state_abbr") %>%
  mutate(
    # Data-driven deregulation flag: EIA 176 customer count << PUMS gas households
    data_driven_exclusion = case_when(
      is.na(eia_customer_count) | is.na(pums_gas_households) ~ FALSE,
      pums_gas_households == 0                                ~ FALSE,
      eia_customer_count / pums_gas_households < CUSTOMER_COUNT_THRESHOLD ~ TRUE,
      TRUE ~ FALSE
    ),
    hard_coded_exclusion = state_abbr %in% DEREGULATED_GAS_STATES,
    excluded             = data_driven_exclusion | hard_coded_exclusion,

    # Raw calibration ratio
    ratio_raw = case_when(
      excluded                               ~ NA_real_,
      is.na(eia_avg_annual_bill)             ~ NA_real_,
      is.na(pums_state_avg_gas)              ~ NA_real_,
      pums_state_avg_gas <= 0               ~ NA_real_,
      TRUE                                   ~ eia_avg_annual_bill / pums_state_avg_gas
    ),

    # Guardrails
    gas_calibration_ratio = case_when(
      is.na(ratio_raw)          ~ NA_real_,
      ratio_raw < RATIO_MIN     ~ RATIO_MIN,
      ratio_raw > RATIO_MAX     ~ RATIO_MAX,
      TRUE                      ~ ratio_raw
    ),

    gas_calibration_source = case_when(
      hard_coded_exclusion | data_driven_exclusion ~ "excluded_deregulated",
      is.na(eia_avg_annual_bill)                   ~ "excluded_no_data",
      !is.na(gas_calibration_ratio)                ~ "eia_176",
      TRUE                                         ~ "none"
    )
  )

# Log deregulated exclusions
deregulated <- state_ratios %>% filter(excluded)
if (nrow(deregulated) > 0) {
  cat(sprintf("  Deregulated/excluded states (%d): %s\n",
              nrow(deregulated),
              paste(toupper(deregulated$state_abbr), collapse = ", ")))
}

no_data <- state_ratios %>% filter(gas_calibration_source == "excluded_no_data")
if (nrow(no_data) > 0) {
  cat(sprintf("  States with no EIA 176 data (%d): %s\n",
              nrow(no_data),
              paste(toupper(no_data$state_abbr), collapse = ", ")))
}

cat(sprintf("  States to calibrate: %d\n",
            sum(state_ratios$gas_calibration_source == "eia_176", na.rm = TRUE)))

# ============================================================
# STEP 4: Apply calibration to each state file
# ============================================================

cat("\nApplying gas calibration to state files...\n")

n_calibrated   <- 0
n_excluded     <- 0
n_no_data      <- 0
ratio_all      <- numeric(0)
states_errored <- character(0)

for (state_abbr in states) {
  lead_file <- file.path(lead_2024_dir,
                          sprintf("%s-census_tract-lead-2024.csv", state_abbr))

  if (!file.exists(lead_file)) {
    cat(sprintf("  [%s] File not found — skipping\n", toupper(state_abbr)))
    next
  }

  state_info <- state_ratios %>% filter(state_abbr == !!state_abbr)
  if (nrow(state_info) == 0) {
    cat(sprintf("  [%s] No calibration info — skipping\n", toupper(state_abbr)))
    next
  }

  ratio        <- state_info$gas_calibration_ratio[1]
  calib_source <- state_info$gas_calibration_source[1]
  eia_bill     <- state_info$eia_avg_annual_bill[1]

  tryCatch({
    lead_raw <- read.csv(lead_file, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names()

    # Idempotency: restore uncalibrated gas values before re-applying
    if ("gasp_x_units_uncalibrated" %in% names(lead_raw)) {
      lead_raw <- lead_raw %>%
        mutate(
          avg_gas_cost = avg_gas_cost_uncalibrated,
          gasp_x_units = gasp_x_units_uncalibrated
        )
    }

    # Drop any prior gas calibration columns
    lead <- lead_raw %>%
      select(-any_of(c(
        "avg_gas_cost_uncalibrated", "gasp_x_units_uncalibrated",
        "eia_176_avg_gas_cost", "gas_calibration_ratio", "gas_calibration_source"
      )))

    # Preserve uncalibrated columns
    lead <- lead %>%
      mutate(
        avg_gas_cost_uncalibrated  = avg_gas_cost,
        gasp_x_units_uncalibrated  = gasp_x_units,
        eia_176_avg_gas_cost       = eia_bill,
        gas_calibration_ratio      = ratio,
        gas_calibration_source     = calib_source
      )

    # Apply calibration (only where ratio is available)
    if (!is.na(ratio)) {
      lead <- lead %>%
        mutate(
          avg_gas_cost = avg_gas_cost * ratio,
          gasp_x_units = gasp_x_units * ratio
        )
      n_calibrated <- n_calibrated + 1
      ratio_all    <- c(ratio_all, ratio)
      cat(sprintf("  [%s] Calibrated | ratio: %.3f | source: %s\n",
                  toupper(state_abbr), ratio, calib_source))
    } else {
      if (calib_source %in% c("excluded_deregulated")) {
        n_excluded <- n_excluded + 1
      } else {
        n_no_data <- n_no_data + 1
      }
      cat(sprintf("  [%s] Skipped | source: %s\n", toupper(state_abbr), calib_source))
    }

    write.csv(lead, lead_file, row.names = FALSE)

  }, error = function(e) {
    cat(sprintf("  [%s] ERROR: %s\n", toupper(state_abbr), e$message))
    states_errored <<- c(states_errored, state_abbr)
  })
}

# ============================================================
# STEP 5: Summary + diagnostics CSV
# ============================================================

cat(sprintf("\n=== Gas Calibration Complete ===\n"))
cat(sprintf("States calibrated:              %d\n", n_calibrated))
cat(sprintf("States excluded (deregulated):  %d\n", n_excluded))
cat(sprintf("States excluded (no data):      %d\n", n_no_data))

if (length(ratio_all) > 0) {
  cat(sprintf("\nCalibration ratio distribution:\n"))
  cat(sprintf("  Min:    %.3f\n", min(ratio_all, na.rm = TRUE)))
  cat(sprintf("  P10:    %.3f\n", quantile(ratio_all, 0.10, na.rm = TRUE)))
  cat(sprintf("  Median: %.3f\n", median(ratio_all, na.rm = TRUE)))
  cat(sprintf("  P90:    %.3f\n", quantile(ratio_all, 0.90, na.rm = TRUE)))
  cat(sprintf("  Max:    %.3f\n", max(ratio_all, na.rm = TRUE)))
  cat(sprintf(
    "\n  Ratios at guardrail floor (%.1f): %d (%.1f%%)\n",
    RATIO_MIN,
    sum(ratio_all == RATIO_MIN, na.rm = TRUE),
    100 * mean(ratio_all == RATIO_MIN, na.rm = TRUE)
  ))
  cat(sprintf(
    "  Ratios at guardrail ceiling (%.1f): %d (%.1f%%)\n",
    RATIO_MAX,
    sum(ratio_all == RATIO_MAX, na.rm = TRUE),
    100 * mean(ratio_all == RATIO_MAX, na.rm = TRUE)
  ))
}

if (length(states_errored) > 0) {
  cat(sprintf("\nStates with errors (%d): %s\n",
              length(states_errored),
              paste(toupper(states_errored), collapse = ", ")))
}

# Write diagnostics CSV
diag_file <- file.path(
  output_dir,
  paste0(format(Sys.Date(), "%d-%m-%Y"), "-04b-gas-calibration-diagnostics.csv")
)

diag_out <- state_ratios %>%
  select(
    state_abbr,
    pums_state_avg_gas,
    pums_gas_households,
    eia_avg_annual_bill,
    eia_customer_count,
    ratio_raw,
    gas_calibration_ratio,
    gas_calibration_source,
    data_driven_exclusion,
    hard_coded_exclusion
  )

write.csv(diag_out, diag_file, row.names = FALSE)
cat(sprintf("\nDiagnostics written to: %s\n", diag_file))

cat("\nNext step: run 06_validation.R to compare pre/post calibration vs. DOE LEAD 2022\n")
