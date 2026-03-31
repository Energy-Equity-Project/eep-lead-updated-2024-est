# 04a_calibrate_electricity.R
# ============================
# Applies EIA 861 calibration to electricity costs in the assembled EEP LEAD
# 2024 state files. This corrects for systematic PUMS self-reporting bias
# (~+39% nationally vs. DOE LEAD 2022, which uses EIA-calibrated costs).
#
# Method:
#   1. Compute utility-level average annual bill from EIA 861 Sales:
#        utility_avg_bill = residential_revenue_usd / residential_customers
#   2. For each tract, compute weighted average EIA bill using the
#      utility-to-tract crosswalk (from 03b):
#        tract_eia_cost = sum(utility_share * utility_avg_bill)
#   3. Calibration ratio = tract_eia_cost / tract_uncalibrated_avg_electricity
#      Guardrails: cap at [0.3, 3.0] to suppress outliers
#   4. Apply ratio: rescale elep_x_units and avg_electricity_cost
#   5. State-level fallback for tracts with no utility polygon match
#
# Input:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   ../../../Cleaned_Data/doe/lead_eep_2024/utility_tract_crosswalk.csv
#   ../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv
#
# Output:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   (overwrites in place; adds columns: calibration_ratio, calibration_source,
#    eia_avg_cost — originals preserved as *_uncalibrated)
#
# Run AFTER 05_assemble_national_dataset.R.

library(tidyverse)
library(janitor)

# --- Paths ---
lead_2024_dir     <- "../../../Cleaned_Data/doe/lead_eep_2024"
eia_sales_path    <- "../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv"
crosswalk_path    <- file.path(lead_2024_dir, "utility_tract_crosswalk.csv")

# Calibration ratio guardrails
RATIO_MIN <- 0.3
RATIO_MAX <- 3.0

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
# STEP 1: Load inputs
# ============================================================

cat("Loading calibration inputs...\n")

# EIA 861 utility-level average bills (2024)
eia_sales <- read.csv(eia_sales_path, stringsAsFactors = FALSE) %>%
  as_tibble() %>%
  clean_names() %>%
  filter(
    year == 2024,
    !is.na(residential_customers),
    residential_customers > 0,
    !is.na(residential_revenue_usd),
    residential_revenue_usd > 0
  ) %>%
  mutate(
    utility_avg_bill = residential_revenue_usd / residential_customers
  ) %>%
  select(utility_id = utility_number, state, utility_avg_bill)

# For multi-state utilities, retain state-specific rows (EIA 861 reports by state)
# Each row is already utility x state — no aggregation needed.
cat(sprintf("  EIA 2024 utility-state rows: %d\n", nrow(eia_sales)))

# Crosswalk (tract-utility shares from 03b)
if (!file.exists(crosswalk_path)) {
  stop("Crosswalk not found: ", crosswalk_path, "\nRun 03b_build_utility_tract_crosswalk.R first.")
}

crosswalk <- read.csv(
  crosswalk_path,
  stringsAsFactors = FALSE,
  colClasses = c(tract_geoid = "character")  # preserve leading zeros
) %>%
  as_tibble() %>%
  mutate(utility_id = as.integer(utility_id))

cat(sprintf("  Crosswalk rows: %d | unique tracts: %d\n",
            nrow(crosswalk),
            n_distinct(crosswalk$tract_geoid)))

# ============================================================
# STEP 2: Compute tract-level EIA target costs
# ============================================================

cat("\nComputing tract-level EIA target electricity costs...\n")

# Join crosswalk to EIA bills
# Use state-specific bill where available; fall back to utility-level average
tract_eia <- crosswalk %>%
  filter(!is.na(utility_id)) %>%
  # Ensure tract_geoid is zero-padded character before extracting state FIPS
  mutate(
    tract_geoid = sprintf("%011s", tract_geoid),
    state_fips  = substr(tract_geoid, 1, 2)
  ) %>%
  left_join(
    # Map state FIPS to abbreviation for EIA join
    tidycensus::fips_codes %>%
      as_tibble() %>%
      select(state_fips = state_code, state_abbr = state) %>%
      distinct(),
    by = "state_fips"
  ) %>%
  # Try state-specific first, then utility-wide average
  left_join(
    eia_sales %>% rename(state_abbr = state, bill_state_specific = utility_avg_bill),
    by = c("utility_id", "state_abbr")
  ) %>%
  left_join(
    eia_sales %>%
      group_by(utility_id) %>%
      summarise(bill_utility_avg = mean(utility_avg_bill, na.rm = TRUE), .groups = "drop"),
    by = "utility_id"
  ) %>%
  mutate(
    utility_bill = case_when(
      !is.na(bill_state_specific) ~ bill_state_specific,
      !is.na(bill_utility_avg)    ~ bill_utility_avg,
      TRUE                        ~ NA_real_
    )
  ) %>%
  filter(!is.na(utility_bill)) %>%
  # Weighted average EIA bill per tract
  group_by(tract_geoid) %>%
  summarise(
    eia_avg_cost     = sum(utility_share * utility_bill, na.rm = TRUE),
    calibration_source = case_when(
      any(territory_source == "hifld")                             ~ "hifld",
      any(territory_source %in% c("pudl_county", "eia_county"))   ~ "county_fill",
      TRUE                                                         ~ "polygon"
    ),
    .groups = "drop"
  )

cat(sprintf("  Tracts with polygon-derived EIA cost: %d\n", nrow(tract_eia)))

# ============================================================
# STEP 3: State-level average bills (fallback)
# ============================================================

state_avg_bills <- eia_sales %>%
  group_by(state) %>%
  summarise(
    state_avg_bill     = sum(utility_avg_bill * 1) / n(),  # simple average across utilities
    .groups = "drop"
  ) %>%
  rename(state_abbr = state)

# More accurate: revenue-weighted state average
state_avg_bills_weighted <- read.csv(eia_sales_path, stringsAsFactors = FALSE) %>%
  as_tibble() %>%
  clean_names() %>%
  filter(
    year == 2024,
    !is.na(residential_customers), residential_customers > 0,
    !is.na(residential_revenue_usd), residential_revenue_usd > 0
  ) %>%
  group_by(state) %>%
  summarise(
    state_avg_bill = sum(residential_revenue_usd) / sum(residential_customers),
    .groups = "drop"
  ) %>%
  mutate(state = toupper(state))  # keep column named "state" to avoid loop variable clash

# ============================================================
# STEP 4: Apply calibration to each state file
# ============================================================

cat("\nApplying calibration to state files...\n")

n_calibrated   <- 0
n_fallback     <- 0
ratio_all      <- numeric(0)
states_errored <- character(0)

for (state_abbr in states) {

  lead_file <- file.path(lead_2024_dir,
                          sprintf("%s-census_tract-lead-2024.csv", state_abbr))

  if (!file.exists(lead_file)) {
    cat(sprintf("  [%s] File not found — skipping\n", toupper(state_abbr)))
    next
  }

  tryCatch({
    lead_raw <- read.csv(lead_file, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names()

    # If previously calibrated, restore uncalibrated electricity values first
    # so re-runs don't compound the calibration
    if ("avg_electricity_cost_uncalibrated" %in% names(lead_raw)) {
      lead_raw <- lead_raw %>%
        mutate(
          avg_electricity_cost = avg_electricity_cost_uncalibrated,
          elep_x_units         = elep_x_units_uncalibrated
        )
    }

    lead <- lead_raw %>%
      # Drop any existing calibration columns so join/mutate don't produce conflicts
      select(-any_of(c("eia_avg_cost", "calibration_source", "calibration_ratio",
                        "avg_electricity_cost_uncalibrated", "elep_x_units_uncalibrated")))

    # Build tract GEOID from numeric fip column (pad to 11 digits)
    lead <- lead %>%
      mutate(tract_geoid = sprintf("%011.0f", fip))

    # Get state average bill (revenue-weighted)
    state_bill <- state_avg_bills_weighted %>%
      filter(state == toupper(state_abbr)) %>%
      pull(state_avg_bill)
    state_bill <- if (length(state_bill) == 0) NA_real_ else state_bill[1]

    # Join EIA tract-level cost targets
    lead <- lead %>%
      left_join(tract_eia, by = "tract_geoid") %>%
      mutate(
        # Use polygon-derived EIA cost if available, else state average
        eia_avg_cost = case_when(
          !is.na(eia_avg_cost)    ~ eia_avg_cost,
          !is.na(state_bill)      ~ state_bill,
          TRUE                    ~ NA_real_
        ),
        calibration_source = case_when(
          !is.na(calibration_source)  ~ calibration_source,
          !is.na(state_bill)          ~ "state_fallback",
          TRUE                        ~ "none"
        )
      )

    # Compute calibration ratio using tract-level weighted average electricity cost.
    # With cohort-level output (multiple rows per tract), avg_electricity_cost varies
    # by cohort. The EIA target (eia_avg_cost) is a tract aggregate, so the ratio
    # must be computed against the tract-level weighted average — not per-cohort cost.
    # The same ratio is then applied uniformly to all cohort rows within a tract.
    tract_weighted_avg <- lead %>%
      group_by(tract_geoid) %>%
      summarise(
        tract_avg_elec = case_when(
          sum(units, na.rm = TRUE) > 0 ~
            sum(units * avg_electricity_cost, na.rm = TRUE) / sum(units, na.rm = TRUE),
          TRUE ~ mean(avg_electricity_cost, na.rm = TRUE)
        ),
        .groups = "drop"
      )

    lead <- lead %>%
      left_join(tract_weighted_avg, by = "tract_geoid") %>%
      mutate(
        calibration_ratio_raw = case_when(
          is.na(eia_avg_cost)    ~ NA_real_,
          tract_avg_elec <= 0   ~ NA_real_,
          TRUE                  ~ eia_avg_cost / tract_avg_elec
        ),
        # Apply guardrails
        calibration_ratio = case_when(
          is.na(calibration_ratio_raw)      ~ NA_real_,
          calibration_ratio_raw < RATIO_MIN ~ RATIO_MIN,
          calibration_ratio_raw > RATIO_MAX ~ RATIO_MAX,
          TRUE                              ~ calibration_ratio_raw
        )
      ) %>%
      select(-tract_avg_elec)

    # Preserve uncalibrated columns
    lead <- lead %>%
      mutate(
        avg_electricity_cost_uncalibrated = avg_electricity_cost,
        elep_x_units_uncalibrated         = elep_x_units
      )

    # Apply calibration
    lead <- lead %>%
      mutate(
        avg_electricity_cost = case_when(
          !is.na(calibration_ratio) ~ avg_electricity_cost * calibration_ratio,
          TRUE                      ~ avg_electricity_cost
        ),
        elep_x_units = case_when(
          !is.na(calibration_ratio) ~ elep_x_units * calibration_ratio,
          TRUE                      ~ elep_x_units
        )
      )

    # Track stats — collect before dropping tract_geoid (count distinct tracts, not cohort rows)
    tract_stats  <- lead %>%
      distinct(tract_geoid, calibration_source, calibration_ratio)

    # Drop helper columns
    lead <- lead %>%
      select(-tract_geoid, -calibration_ratio_raw)

    # Write back (overwrite in place)
    write.csv(lead, lead_file, row.names = FALSE)
    n_poly       <- sum(tract_stats$calibration_source %in% c("hifld", "county_fill", "polygon"), na.rm = TRUE)
    n_fall       <- sum(tract_stats$calibration_source == "state_fallback", na.rm = TRUE)
    ratios_state <- tract_stats$calibration_ratio[!is.na(tract_stats$calibration_ratio)]

    n_calibrated <- n_calibrated + n_poly
    n_fallback   <- n_fallback + n_fall
    ratio_all    <- c(ratio_all, ratios_state)

    cat(sprintf(
      "  [%s] %d tracts | polygon: %d, fallback: %d | median ratio: %.3f\n",
      toupper(state_abbr),
      nrow(tract_stats),
      n_poly,
      n_fall,
      if (length(ratios_state) > 0) median(ratios_state) else NA
    ))

  }, error = function(e) {
    cat(sprintf("  [%s] ERROR: %s\n", toupper(state_abbr), e$message))
    states_errored <<- c(states_errored, state_abbr)
  })
}

# ============================================================
# STEP 5: Summary
# ============================================================

cat(sprintf("\n=== Calibration Complete ===\n"))
cat(sprintf("Tracts calibrated (polygon):      %d\n", n_calibrated))
cat(sprintf("Tracts calibrated (state fallback): %d\n", n_fallback))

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

cat("\nNext step: run 06_validation.R to compare pre/post calibration vs. DOE LEAD 2022\n")
