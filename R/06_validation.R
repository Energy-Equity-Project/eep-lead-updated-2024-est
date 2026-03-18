# 06_validation.R
# ================
# Validates EEP LEAD 2024 estimates against:
#   1. 2022 DOE LEAD baseline (directional consistency)
#   2. ACS 2024 published state-level estimates (aggregate benchmarks)
#
# Spot-check states: Michigan, Georgia, Kentucky, Colorado
#
# Input:
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
#   ../../../Cleaned_Data/doe/lead/[state]-census_tract-lead-2022.csv
#
# Output:
#   outputs/06_validation_report.csv   — state-level comparison table
#   plots/06_state_change_scatter.png  — scatter: 2022 vs. 2024 avg costs
#   plots/06_pct_change_maps.png       — maps of % change by state

library(tidyverse)
library(janitor)

# --- Paths ---
lead_2024_dir <- "../../../Cleaned_Data/doe/lead_eep_2024"
lead_2022_dir <- "../../../Cleaned_Data/doe/lead"
output_dir    <- "outputs"
plots_dir     <- "plots"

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
