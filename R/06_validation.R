# 06_validation.R
# ================
# Validates EEP LEAD 2024 estimates against:
#   1. 2022 DOE LEAD baseline (directional consistency)
#   2. ACS 2024 published state-level estimates (aggregate benchmarks)
#   3. EIA 861 calibration diagnostics (added after 04a_calibrate_electricity.R)
#
# Spot-check states: Michigan, Georgia, Kentucky, Colorado
#
# Input:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   ../../../Cleaned_Data/doe/lead/[state]-census_tract-lead-2022.csv
#   ../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv (calibration check)
#
# Output:
#   outputs/06_validation_report.csv         — state-level comparison table
#   outputs/06_calibration_diagnostics.csv   — calibration ratio stats by state
#   plots/06_state_change_scatter.png        — scatter: 2022 vs. 2024 avg costs
#   plots/06_pct_change_maps.png             — maps of % change by state
#   plots/06_calibration_ratio_histogram.png — distribution of calibration ratios

library(tidyverse)
library(janitor)

# --- Paths ---
lead_2024_dir  <- "../../../Cleaned_Data/doe/lead_eep_2024"
lead_2022_dir  <- "../../../Cleaned_Data/doe/lead"
eia_sales_path <- "../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv"
output_dir     <- "outputs"
plots_dir      <- "plots"

dir.create(output_dir, showWarnings = FALSE)
dir.create(plots_dir,  showWarnings = FALSE)

# --- State list ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# Spot-check states for detailed validation
spotlight_states <- c("mi", "ga", "ky", "co")

# --- Helper: compute state-level weighted averages from a LEAD file ---
summarise_state_lead <- function(file_path, state_abbr) {
  if (!file.exists(file_path)) return(NULL)

  data <- read.csv(file_path, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names()

  # Compute state-level totals and weighted averages
  data %>%
    summarise(
      state                = state_abbr,
      total_units          = sum(units, na.rm = TRUE),
      avg_income           = sum(hincp_x_units, na.rm = TRUE) /
                             sum(hincp_valid_units, na.rm = TRUE),
      avg_electricity_cost = sum(elep_x_units, na.rm = TRUE) /
                             sum(elep_valid_units, na.rm = TRUE),
      avg_gas_cost         = sum(gasp_x_units, na.rm = TRUE) /
                             sum(gasp_valid_units, na.rm = TRUE),
      avg_other_fuel_cost  = sum(fulp_x_units, na.rm = TRUE) /
                             sum(fulp_valid_units, na.rm = TRUE)
    )
}

# --- Load and summarise both datasets by state ---
cat("Computing state-level summaries...\n")

comparison <- map_dfr(states, function(state) {
  file_2024 <- file.path(lead_2024_dir,
                          paste0(state, "-census_tract-lead-2024.csv"))
  file_2022 <- file.path(lead_2022_dir,
                          paste0(state, "-census_tract-lead-2022.csv"))

  s2024 <- summarise_state_lead(file_2024, state)
  s2022 <- summarise_state_lead(file_2022, state)

  if (is.null(s2024) || is.null(s2022)) return(NULL)

  # Compute changes
  tibble(
    state                      = state,
    total_units_2022           = s2022$total_units,
    total_units_2024           = s2024$total_units,
    avg_income_2022            = s2022$avg_income,
    avg_income_2024            = s2024$avg_income,
    avg_income_pct_change      = (s2024$avg_income - s2022$avg_income) /
                                  s2022$avg_income * 100,
    avg_elec_cost_2022         = s2022$avg_electricity_cost,
    avg_elec_cost_2024         = s2024$avg_electricity_cost,
    avg_elec_cost_pct_change   = (s2024$avg_electricity_cost - s2022$avg_electricity_cost) /
                                  s2022$avg_electricity_cost * 100,
    avg_gas_cost_2022          = s2022$avg_gas_cost,
    avg_gas_cost_2024          = s2024$avg_gas_cost,
    avg_gas_cost_pct_change    = (s2024$avg_gas_cost - s2022$avg_gas_cost) /
                                  s2022$avg_gas_cost * 100,
    avg_other_fuel_2022        = s2022$avg_other_fuel_cost,
    avg_other_fuel_2024        = s2024$avg_other_fuel_cost,
    avg_other_fuel_pct_change  = (s2024$avg_other_fuel_cost - s2022$avg_other_fuel_cost) /
                                  s2022$avg_other_fuel_cost * 100
  )
})

# --- Write validation report ---
report_file <- file.path(
  output_dir,
  paste0(format(Sys.Date(), "%d-%m-%Y"), "-validation-report.csv")
)
write.csv(comparison, report_file, row.names = FALSE)

cat(sprintf("Validation report written to: %s\n\n", report_file))

# --- Print summary statistics ---
cat("=== National Summary ===\n")
cat(sprintf("States validated: %d\n", nrow(comparison)))

if (nrow(comparison) > 0) {
  cat(sprintf(
    "\n  Average income change:            %+.1f%%\n",
    mean(comparison$avg_income_pct_change, na.rm = TRUE)
  ))
  cat(sprintf(
    "  Average electricity cost change:  %+.1f%%\n",
    mean(comparison$avg_elec_cost_pct_change, na.rm = TRUE)
  ))
  cat(sprintf(
    "  Average gas cost change:          %+.1f%%\n",
    mean(comparison$avg_gas_cost_pct_change, na.rm = TRUE)
  ))
  cat(sprintf(
    "  Average other fuel cost change:   %+.1f%%\n\n",
    mean(comparison$avg_other_fuel_pct_change, na.rm = TRUE)
  ))
}

# --- Spotlight state detail ---
if (nrow(comparison) > 0) {
  cat("=== Spotlight States ===\n")
  spotlight <- comparison %>%
    filter(state %in% spotlight_states) %>%
    select(state, avg_income_pct_change, avg_elec_cost_pct_change,
           avg_gas_cost_pct_change, avg_other_fuel_pct_change)

  print(spotlight, n = Inf)
}

# --- Scatter plot: 2022 vs 2024 electricity costs ---
if (nrow(comparison) > 0 && require("ggplot2", quietly = TRUE)) {
  p_scatter <- comparison %>%
    ggplot(aes(x = avg_elec_cost_2022, y = avg_elec_cost_2024, label = toupper(state))) +
    geom_abline(slope = 1, intercept = 0, linetype = "dashed", color = "gray50") +
    geom_point(color = "#2166ac", alpha = 0.7, size = 2) +
    geom_text(size = 2.5, hjust = -0.2, vjust = 0) +
    labs(
      title    = "Average Electricity Cost: EEP LEAD 2024 vs. DOE LEAD 2022",
      subtitle = "Points above diagonal = cost increase; below = decrease",
      x        = "DOE LEAD 2022 — Avg Annual Electricity Cost ($/unit)",
      y        = "EEP LEAD 2024 — Avg Annual Electricity Cost ($/unit)",
      caption  = "EEP LEAD 2024 uses PUMS self-reported costs; DOE LEAD 2022 uses EIA 861-calibrated costs."
    ) +
    theme_minimal(base_size = 11)

  ggsave(file.path(plots_dir, "06_electricity_cost_scatter.png"),
         p_scatter, width = 8, height = 6, dpi = 150)

  # Bar chart: % change by state
  p_bar <- comparison %>%
    arrange(avg_elec_cost_pct_change) %>%
    mutate(state = factor(toupper(state), levels = toupper(state))) %>%
    ggplot(aes(x = state, y = avg_elec_cost_pct_change,
               fill = avg_elec_cost_pct_change > 0)) +
    geom_col(show.legend = FALSE) +
    scale_fill_manual(values = c("#d6604d", "#4393c3")) +
    labs(
      title    = "% Change in Average Electricity Cost: EEP LEAD 2024 vs. DOE LEAD 2022",
      x        = NULL,
      y        = "% Change",
      caption  = "Blue = increase; Red = decrease"
    ) +
    theme_minimal(base_size = 9) +
    theme(axis.text.x = element_text(angle = 90, hjust = 1, size = 7))

  ggsave(file.path(plots_dir, "06_electricity_cost_pct_change.png"),
         p_bar, width = 12, height = 5, dpi = 150)

  cat("\nPlots saved to plots/ directory.\n")
}

cat("\nValidation complete.\n")

# ============================================================
# GAS CALIBRATION DIAGNOSTICS (runs if 04b has been applied)
# ============================================================

sample_file_gas  <- file.path(lead_2024_dir, "mi-census_tract-lead-2024.csv")
has_gas_calibration <- FALSE

if (file.exists(sample_file_gas)) {
  sample_cols <- names(read.csv(sample_file_gas, nrows = 1))
  has_gas_calibration <- "gas_calibration_ratio" %in% sample_cols
}

if (!has_gas_calibration) {
  cat("\n[Gas calibration diagnostics skipped — run 04b_calibrate_gas.R first]\n")
} else {
  cat("\n=== EIA 176 Gas Calibration Diagnostics ===\n")

  gas_calib_stats <- map_dfr(states, function(state) {
    f <- file.path(lead_2024_dir, paste0(state, "-census_tract-lead-2024.csv"))
    if (!file.exists(f)) return(NULL)

    d <- read.csv(f, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names()

    if (!"gas_calibration_ratio" %in% names(d)) return(NULL)

    # Use first row for state-level ratio (uniform within state)
    ratio_val  <- d$gas_calibration_ratio[1]
    source_val <- d$gas_calibration_source[1]
    eia_bill   <- if ("eia_176_avg_gas_cost" %in% names(d)) d$eia_176_avg_gas_cost[1] else NA_real_

    avg_gas_uncalibrated <- if ("avg_gas_cost_uncalibrated" %in% names(d))
      sum(d$gasp_x_units_uncalibrated, na.rm = TRUE) /
        sum(d$gasp_valid_units, na.rm = TRUE)
    else NA_real_

    avg_gas_calibrated <- sum(d$gasp_x_units, na.rm = TRUE) /
      sum(d$gasp_valid_units, na.rm = TRUE)

    tibble(
      state                  = state,
      gas_calibration_source = source_val,
      gas_calibration_ratio  = ratio_val,
      eia_176_avg_bill       = eia_bill,
      avg_gas_uncalibrated   = avg_gas_uncalibrated,
      avg_gas_calibrated     = avg_gas_calibrated
    )
  })

  calibrated_states  <- gas_calib_stats %>% filter(gas_calibration_source == "eia_176")
  excluded_states    <- gas_calib_stats %>% filter(gas_calibration_source == "excluded_deregulated")
  no_data_states     <- gas_calib_stats %>% filter(gas_calibration_source == "excluded_no_data")

  cat(sprintf("States calibrated (EIA 176): %d\n", nrow(calibrated_states)))
  cat(sprintf("States excluded (deregulated): %d — %s\n",
              nrow(excluded_states),
              paste(toupper(excluded_states$state), collapse = ", ")))
  cat(sprintf("States excluded (no data): %d — %s\n",
              nrow(no_data_states),
              paste(toupper(no_data_states$state), collapse = ", ")))

  if (nrow(calibrated_states) > 0) {
    ratios <- calibrated_states$gas_calibration_ratio
    cat(sprintf("\nGas calibration ratio distribution:\n"))
    cat(sprintf("  Min:    %.3f\n", min(ratios, na.rm = TRUE)))
    cat(sprintf("  P10:    %.3f\n", quantile(ratios, 0.10, na.rm = TRUE)))
    cat(sprintf("  Median: %.3f\n", median(ratios, na.rm = TRUE)))
    cat(sprintf("  P90:    %.3f\n", quantile(ratios, 0.90, na.rm = TRUE)))
    cat(sprintf("  Max:    %.3f\n", max(ratios, na.rm = TRUE)))
  }

  # Pre/post gas cost comparison (calibrated states only)
  if (nrow(calibrated_states) > 0 &&
      !all(is.na(calibrated_states$avg_gas_uncalibrated))) {
    cat(sprintf("\nPre/post gas cost comparison (calibrated states):\n"))
    cat(sprintf("  Mean uncalibrated avg gas:  $%.2f\n",
                mean(calibrated_states$avg_gas_uncalibrated, na.rm = TRUE)))
    cat(sprintf("  Mean calibrated avg gas:    $%.2f\n",
                mean(calibrated_states$avg_gas_calibrated, na.rm = TRUE)))
    cat(sprintf("  Mean EIA 176 avg bill:      $%.2f\n",
                mean(calibrated_states$eia_176_avg_bill, na.rm = TRUE)))
  }

  # Write gas calibration diagnostics
  gas_diag_file <- file.path(
    output_dir,
    paste0(format(Sys.Date(), "%d-%m-%Y"), "-gas-calibration-diagnostics.csv")
  )
  write.csv(gas_calib_stats, gas_diag_file, row.names = FALSE)
  cat(sprintf("\nGas calibration diagnostics written to: %s\n", gas_diag_file))
}

# ============================================================
# CALIBRATION DIAGNOSTICS (runs if 04a has been applied)
# ============================================================

# Check whether calibration columns are present in at least one state file
sample_file <- file.path(lead_2024_dir, "mi-census_tract-lead-2024.csv")
has_calibration <- FALSE

if (file.exists(sample_file)) {
  sample_cols <- names(read.csv(sample_file, nrows = 1))
  has_calibration <- "calibration_ratio" %in% sample_cols
}

if (!has_calibration) {
  cat("\n[Calibration diagnostics skipped — run 04a_calibrate_electricity.R first]\n")
} else {
  cat("\n=== EIA 861 Calibration Diagnostics ===\n")

  # --- Load calibration ratio stats by state ---
  calib_stats <- map_dfr(states, function(state) {
    f <- file.path(lead_2024_dir, paste0(state, "-census_tract-lead-2024.csv"))
    if (!file.exists(f)) return(NULL)

    d <- read.csv(f, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names()

    if (!"calibration_ratio" %in% names(d)) return(NULL)

    tibble(
      state                          = state,
      n_tracts                       = nrow(d),
      n_polygon_calibrated           = sum(d$calibration_source %in%
                                           c("hifld", "county_fill", "polygon"),
                                           na.rm = TRUE),
      n_state_fallback               = sum(d$calibration_source == "state_fallback",
                                           na.rm = TRUE),
      pct_polygon_calibrated         = round(100 * n_polygon_calibrated / n_tracts, 1),
      median_ratio                   = median(d$calibration_ratio, na.rm = TRUE),
      p10_ratio                      = quantile(d$calibration_ratio, 0.10, na.rm = TRUE),
      p90_ratio                      = quantile(d$calibration_ratio, 0.90, na.rm = TRUE),
      # Pre/post divergence vs DOE 2022 (requires uncalibrated columns)
      avg_elec_uncalibrated          = if ("avg_electricity_cost_uncalibrated" %in% names(d))
                                         mean(d$avg_electricity_cost_uncalibrated, na.rm = TRUE)
                                       else NA_real_,
      avg_elec_calibrated            = mean(d$avg_electricity_cost, na.rm = TRUE)
    )
  })

  # National calibration summary
  cat(sprintf(
    "\nNational polygon coverage: %.1f%% of tracts (median across states)\n",
    median(calib_stats$pct_polygon_calibrated, na.rm = TRUE)
  ))
  cat(sprintf(
    "National median calibration ratio: %.3f\n",
    median(calib_stats$median_ratio, na.rm = TRUE)
  ))

  # Layer coverage breakdown (from crosswalk file)
  crosswalk_path <- file.path(lead_2024_dir, "utility_tract_crosswalk.csv")
  if (file.exists(crosswalk_path)) {
    cw <- read.csv(crosswalk_path, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      distinct(tract_geoid, territory_source)

    n_total   <- nrow(cw)
    layer_cts <- cw %>%
      count(territory_source) %>%
      mutate(pct = round(100 * n / n_total, 1))

    cat("\nCrosswalk layer coverage:\n")
    print(layer_cts, n = Inf)
  }

  # Write calibration diagnostics CSV
  calib_file <- file.path(
    output_dir,
    paste0(format(Sys.Date(), "%d-%m-%Y"), "-calibration-diagnostics.csv")
  )
  write.csv(calib_stats, calib_file, row.names = FALSE)
  cat(sprintf("\nCalibration diagnostics written to: %s\n", calib_file))

  # --- EIA revenue aggregate check ---
  # Compare sum(calibrated_cost * units) against EIA state revenue
  eia_sales <- read.csv(eia_sales_path, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names() %>%
    filter(year == 2024,
           !is.na(residential_revenue_usd), residential_revenue_usd > 0) %>%
    mutate(state = tolower(state)) %>%
    group_by(state) %>%
    summarise(eia_total_revenue = sum(residential_revenue_usd)) %>%
    ungroup()

  revenue_check <- map_dfr(states, function(state) {
    f <- file.path(lead_2024_dir, paste0(state, "-census_tract-lead-2024.csv"))
    if (!file.exists(f)) return(NULL)

    d <- read.csv(f, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names()

    if (!"elep_x_units" %in% names(d)) return(NULL)

    tibble(
      state            = state,
      eep_total_revenue = sum(d$elep_x_units, na.rm = TRUE)
    )
  }) %>%
    left_join(eia_sales, by = c("state" = "state")) %>%
    mutate(
      revenue_ratio = eep_total_revenue / eia_total_revenue,
      pct_diff      = round(100 * (eep_total_revenue - eia_total_revenue) /
                              eia_total_revenue, 1)
    )

  cat("\n=== State Revenue Aggregate Check (EEP vs. EIA 861) ===\n")
  cat(sprintf("Median EEP/EIA revenue ratio: %.3f\n",
              median(revenue_check$revenue_ratio, na.rm = TRUE)))
  cat(sprintf("States within ±10%% of EIA revenue: %d / %d\n",
              sum(abs(revenue_check$pct_diff) <= 10, na.rm = TRUE),
              sum(!is.na(revenue_check$pct_diff))))

  # --- Calibration ratio histogram ---
  if (require("ggplot2", quietly = TRUE)) {
    all_ratios <- map_dfr(states, function(state) {
      f <- file.path(lead_2024_dir, paste0(state, "-census_tract-lead-2024.csv"))
      if (!file.exists(f)) return(NULL)
      d <- read.csv(f, stringsAsFactors = FALSE) %>%
        as_tibble() %>%
        clean_names()
      if (!"calibration_ratio" %in% names(d)) return(NULL)
      tibble(state = state, ratio = d$calibration_ratio)
    })

    if (nrow(all_ratios) > 0) {
      p_hist <- all_ratios %>%
        filter(!is.na(ratio)) %>%
        ggplot(aes(x = ratio)) +
        geom_histogram(bins = 80, fill = "#2166ac", color = "white", linewidth = 0.2) +
        geom_vline(xintercept = 1.0, linetype = "dashed", color = "gray40") +
        scale_x_continuous(limits = c(0, 3), breaks = seq(0, 3, 0.5)) +
        labs(
          title    = "EIA 861 Calibration Ratio Distribution",
          subtitle = "Ratio = EIA avg annual bill / PUMS avg electricity cost (by tract)",
          x        = "Calibration Ratio",
          y        = "Number of tracts",
          caption  = "Dashed line = ratio of 1.0 (no adjustment). Guardrails: [0.3, 3.0]."
        ) +
        theme_minimal(base_size = 11)

      ggsave(file.path(plots_dir, "06_calibration_ratio_histogram.png"),
             p_hist, width = 8, height = 5, dpi = 150)
      cat("Calibration ratio histogram saved to plots/\n")
    }
  }

  # --- Spotlight state: MI tract 26001000100 side-by-side ---
  mi_file <- file.path(lead_2024_dir, "mi-census_tract-lead-2024.csv")
  if (file.exists(mi_file)) {
    mi <- read.csv(mi_file, stringsAsFactors = FALSE) %>%
      as_tibble() %>%
      clean_names() %>%
      filter(sprintf("%011.0f", fip) == "26001000100")

    if (nrow(mi) > 0) {
      cat("\n=== Spotlight: MI tract 26001000100 ===\n")
      if ("avg_electricity_cost_uncalibrated" %in% names(mi)) {
        cat(sprintf("  Uncalibrated avg electricity cost: $%.2f\n",
                    mi$avg_electricity_cost_uncalibrated[1]))
      }
      cat(sprintf("  Calibrated avg electricity cost:   $%.2f\n",
                  mi$avg_electricity_cost[1]))
      if ("calibration_ratio" %in% names(mi)) {
        cat(sprintf("  Calibration ratio:                  %.3f\n",
                    mi$calibration_ratio[1]))
      }
      if ("calibration_source" %in% names(mi)) {
        cat(sprintf("  Calibration source:                 %s\n",
                    mi$calibration_source[1]))
      }
    }
  }
}
