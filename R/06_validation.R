# 06_validation.R
# ================
# Validates EEP LEAD 2024 estimates against:
#   1. 2022 DOE LEAD baseline (directional consistency)
#   2. ACS 2024 published state-level estimates (aggregate benchmarks)
#   3. EIA 861 calibration diagnostics (added after 04a_calibrate_electricity.R)
#
# Reads the national parquet produced by 04c_build_national_parquet.R (single
# load, then group_by passes) instead of 52 per-state CSV loops.
#
# Input:
#   ../../../Cleaned_Data/doe/lead_eep_2024/census_tract-lead-2024-national.parquet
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
library(arrow)

# --- Paths ---
lead_2024_dir    <- "../../../Cleaned_Data/doe/lead_eep_2024"
lead_2022_dir    <- "../../../Cleaned_Data/doe/lead"
eia_sales_path   <- "../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv"
national_parquet <- file.path(lead_2024_dir, "census_tract-lead-2024-national.parquet")
output_dir       <- "outputs"
plots_dir        <- "plots"

dir.create(output_dir, showWarnings = FALSE)
dir.create(plots_dir,  showWarnings = FALSE)

# --- Load national parquet (once; reused by all downstream sections) ---
cat("Loading national parquet...\n")
lead_2024 <- read_parquet(national_parquet) %>% clean_names()
cat(sprintf("  %s rows x %d columns loaded.\n",
            format(nrow(lead_2024), big.mark = ","), ncol(lead_2024)))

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

# --- Helper: compute state-level weighted averages from a 2022 DOE LEAD file ---
# Used only for the 2022 side — DOE LEAD 2022 is external input with no parquet.
summarise_state_lead <- function(file_path, state_abbr) {
  if (!file.exists(file_path)) return(NULL)

  data <- read.csv(file_path, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names()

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

# 2024: single group_by pass over parquet (replaces 52-iteration CSV loop)
summaries_2024 <- lead_2024 %>%
  group_by(state) %>%
  summarise(
    total_units          = sum(units, na.rm = TRUE),
    avg_income           = sum(hincp_x_units, na.rm = TRUE) /
                           sum(hincp_valid_units, na.rm = TRUE),
    avg_electricity_cost = sum(elep_x_units, na.rm = TRUE) /
                           sum(elep_valid_units, na.rm = TRUE),
    avg_gas_cost         = sum(gasp_x_units, na.rm = TRUE) /
                           sum(gasp_valid_units, na.rm = TRUE),
    avg_other_fuel_cost  = sum(fulp_x_units, na.rm = TRUE) /
                           sum(fulp_valid_units, na.rm = TRUE)
  ) %>%
  ungroup()

# 2022: still per-state CSVs (DOE LEAD 2022 is external — no parquet for it)
summaries_2022 <- map_dfr(states, function(state) {
  file_2022 <- file.path(lead_2022_dir,
                         paste0(state, "-census_tract-lead-2022.csv"))
  summarise_state_lead(file_2022, state)
})

# Join and compute % changes; inner_join drops states missing from either year
comparison <- summaries_2024 %>%
  inner_join(summaries_2022, by = "state", suffix = c("_2024", "_2022")) %>%
  rename(
    avg_elec_cost_2024  = avg_electricity_cost_2024,
    avg_elec_cost_2022  = avg_electricity_cost_2022,
    avg_other_fuel_2024 = avg_other_fuel_cost_2024,
    avg_other_fuel_2022 = avg_other_fuel_cost_2022
  ) %>%
  mutate(
    avg_income_pct_change     = (avg_income_2024 - avg_income_2022) /
                                  avg_income_2022 * 100,
    avg_elec_cost_pct_change  = (avg_elec_cost_2024 - avg_elec_cost_2022) /
                                  avg_elec_cost_2022 * 100,
    avg_gas_cost_pct_change   = (avg_gas_cost_2024 - avg_gas_cost_2022) /
                                  avg_gas_cost_2022 * 100,
    avg_other_fuel_pct_change = (avg_other_fuel_2024 - avg_other_fuel_2022) /
                                  avg_other_fuel_2022 * 100
  ) %>%
  select(
    state,
    total_units_2022, total_units_2024,
    avg_income_2022, avg_income_2024, avg_income_pct_change,
    avg_elec_cost_2022, avg_elec_cost_2024, avg_elec_cost_pct_change,
    avg_gas_cost_2022, avg_gas_cost_2024, avg_gas_cost_pct_change,
    avg_other_fuel_2022, avg_other_fuel_2024, avg_other_fuel_pct_change
  )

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

has_gas_calibration <- "gas_calibration_ratio" %in% names(lead_2024)

if (!has_gas_calibration) {
  cat("\n[Gas calibration diagnostics skipped — run 04b_calibrate_gas.R first]\n")
} else {
  cat("\n=== EIA 176 Gas Calibration Diagnostics ===\n")

  gas_calib_stats <- lead_2024 %>%
    group_by(state) %>%
    summarise(
      gas_calibration_source = first(gas_calibration_source),
      gas_calibration_ratio  = first(gas_calibration_ratio),
      eia_176_avg_bill       = if ("eia_176_avg_gas_cost" %in% names(lead_2024))
                                 first(eia_176_avg_gas_cost)
                               else NA_real_,
      avg_gas_uncalibrated   = if ("avg_gas_cost_uncalibrated" %in% names(lead_2024))
                                 sum(gasp_x_units_uncalibrated, na.rm = TRUE) /
                                   sum(gasp_valid_units, na.rm = TRUE)
                               else NA_real_,
      avg_gas_calibrated     = sum(gasp_x_units, na.rm = TRUE) /
                                 sum(gasp_valid_units, na.rm = TRUE)
    ) %>%
    ungroup()

  calibrated_states <- gas_calib_stats %>% filter(gas_calibration_source == "eia_176")
  excluded_states   <- gas_calib_stats %>% filter(gas_calibration_source == "excluded_deregulated")
  no_data_states    <- gas_calib_stats %>% filter(gas_calibration_source == "excluded_no_data")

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

has_calibration <- "calibration_ratio" %in% names(lead_2024)

if (!has_calibration) {
  cat("\n[Calibration diagnostics skipped — run 04a_calibrate_electricity.R first]\n")
} else {
  cat("\n=== EIA 861 Calibration Diagnostics ===\n")

  calib_stats <- lead_2024 %>%
    group_by(state) %>%
    summarise(
      n_tracts             = n(),
      n_polygon_calibrated = sum(calibration_source %in%
                                 c("hifld", "county_fill", "polygon"),
                                 na.rm = TRUE),
      n_state_fallback     = sum(calibration_source == "state_fallback",
                                 na.rm = TRUE),
      median_ratio         = median(calibration_ratio, na.rm = TRUE),
      p10_ratio            = quantile(calibration_ratio, 0.10, na.rm = TRUE),
      p90_ratio            = quantile(calibration_ratio, 0.90, na.rm = TRUE),
      avg_elec_uncalibrated = if ("avg_electricity_cost_uncalibrated" %in% names(lead_2024))
                                mean(avg_electricity_cost_uncalibrated, na.rm = TRUE)
                              else NA_real_,
      avg_elec_calibrated  = mean(avg_electricity_cost, na.rm = TRUE)
    ) %>%
    ungroup() %>%
    mutate(pct_polygon_calibrated = round(100 * n_polygon_calibrated / n_tracts, 1))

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

  calib_file <- file.path(
    output_dir,
    paste0(format(Sys.Date(), "%d-%m-%Y"), "-calibration-diagnostics.csv")
  )
  write.csv(calib_stats, calib_file, row.names = FALSE)
  cat(sprintf("\nCalibration diagnostics written to: %s\n", calib_file))

  # --- EIA revenue aggregate check ---
  eia_sales <- read.csv(eia_sales_path, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names() %>%
    filter(year == 2024,
           !is.na(residential_revenue_usd), residential_revenue_usd > 0) %>%
    mutate(state = tolower(state)) %>%
    group_by(state) %>%
    summarise(eia_total_revenue = sum(residential_revenue_usd)) %>%
    ungroup()

  revenue_check <- lead_2024 %>%
    group_by(state) %>%
    summarise(eep_total_revenue = sum(elep_x_units, na.rm = TRUE)) %>%
    ungroup() %>%
    left_join(eia_sales, by = "state") %>%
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
    all_ratios <- lead_2024 %>%
      select(state, ratio = calibration_ratio) %>%
      filter(!is.na(ratio))

    if (nrow(all_ratios) > 0) {
      p_hist <- all_ratios %>%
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
  mi <- lead_2024 %>%
    filter(state == "mi", sprintf("%011.0f", fip) == "26001000100")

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
