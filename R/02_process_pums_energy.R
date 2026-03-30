# 02_process_pums_energy.R
# ========================
# Reads 2020-2024 ACS 5-year PUMS household files and computes PUMA-level
# weighted average energy costs and income by DOE LEAD cohort dimensions.
#
# This script is a duplicate of:
#   eep-pipeline-core/processors/pums-energy_processor.R
# Maintained here so the public research repo is self-contained.
#
# Input:  ../../../Data/us_census/pums/2024_5yr/psam_h[state].csv
# Output: ../../../Cleaned_Data/us_census/pums/[state]_puma_cohort_summary.csv
#
# Key design decisions:
# - Survey year 2020 records dropped (SERIALNO prefix "2020") — PUMA vintage mismatch
# - ADJHSG / ADJINC applied to normalize to 2024 dollars
# - ELEP and GASP are monthly; multiplied by 12 to annualize
# - FULP is already annual
# - ELEP/GASP/FULP == 0 (not used) and == 1 (included in rent) are treated as NA
# - YRBLT is a continuous year in 2024 PUMS (not the old 1-7 category codes)
# - FPL bracket derived from HINCP / HHS 2024 poverty threshold(NP); no POVPIP on HH file

library(tidyverse)
library(janitor)

# --- Paths ---
raw_dir    <- "../../../Data/us_census/pums/2024_5yr"
output_dir <- "../../../Cleaned_Data/us_census/pums"

dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)

# --- State list and FIPS crosswalk ---
# Census FTP zips are named csv_h[abbr].zip but extract to psam_h[fips].csv
state_fips <- c(
  al = "01", ak = "02", az = "04", ar = "05", ca = "06", co = "08",
  ct = "09", de = "10", dc = "11", fl = "12", ga = "13", hi = "15",
  id = "16", il = "17", `in` = "18", ia = "19", ks = "20", ky = "21",
  la = "22", me = "23", md = "24", ma = "25", mi = "26", mn = "27",
  ms = "28", mo = "29", mt = "30", ne = "31", nv = "32", nh = "33",
  nj = "34", nm = "35", ny = "36", nc = "37", nd = "38", oh = "39",
  ok = "40", or = "41", pa = "42", ri = "44", sc = "45", sd = "46",
  tn = "47", tx = "48", ut = "49", vt = "50", va = "51", wa = "53",
  wv = "54", wi = "55", wy = "56", pr = "72"
)

states <- names(state_fips)

# --- Cohort recoding ---

recode_tenure <- function(ten) {
  case_when(
    ten %in% c(1, 2) ~ "OWN",
    ten %in% c(3, 4) ~ "RENT",
    TRUE             ~ NA_character_
  )
}

# PUMS BLD: 01=mobile, 02=1 detached, 03=1 attached, 04=2, 05=3-4,
#           06=5-9, 07=10-19, 08=20-49, 09=50+, 10=boat/RV/van
recode_bld <- function(bld) {
  case_when(
    bld == 2  ~ "1 DETACHED",
    bld == 3  ~ "1 ATTACHED",
    bld == 4  ~ "2 UNIT",
    bld == 5  ~ "3-4 UNIT",
    bld == 6  ~ "5-9 UNIT",
    bld == 7  ~ "10-19 UNIT",
    bld == 8  ~ "20-49 UNIT",
    bld == 9  ~ "50+ UNIT",
    bld == 1  ~ "MOBILE_TRAILER",
    bld == 10 ~ "BOAT_RV_VAN",
    TRUE      ~ NA_character_
  )
}

recode_hfl <- function(hfl) {
  case_when(
    hfl == 1 ~ "UTILITY GAS",
    hfl == 2 ~ "BOTTLED GAS",
    hfl == 3 ~ "ELECTRICITY",
    hfl == 4 ~ "FUEL OIL",
    hfl == 5 ~ "COAL",
    hfl == 6 ~ "WOOD",
    hfl == 7 ~ "SOLAR",
    hfl == 8 ~ "OTHER",
    hfl == 9 ~ "NONE",
    TRUE     ~ NA_character_
  )
}

# YRBLT is a continuous year value in 2024 PUMS (e.g., 1985, 2003)
recode_ybl <- function(yrblt) {
  case_when(
    yrblt >= 2020              ~ "2020+",
    yrblt >= 2000 & yrblt < 2020 ~ "2000-19",
    yrblt >= 1980 & yrblt < 2000 ~ "1980-99",
    yrblt >= 1960 & yrblt < 1980 ~ "1960-79",
    yrblt >= 1940 & yrblt < 1960 ~ "1940-59",
    yrblt < 1940               ~ "BEFORE 1940",
    TRUE                       ~ NA_character_
  )
}

# FPL bracket derived from HINCP (adj) and NP using 2024 HHS poverty guidelines
# (contiguous 48 + DC thresholds used for all states including AK, HI, PR)
# Base: $15,060 for 1 person; +$5,380 per additional person
recode_fpl <- function(hincp_adj, np) {
  fpl_threshold <- 15060 + pmax(0L, as.integer(np) - 1L) * 5380
  fpl_ratio     <- (hincp_adj / fpl_threshold) * 100
  case_when(
    fpl_ratio <= 100                 ~ "0-100%",
    fpl_ratio > 100 & fpl_ratio <= 150 ~ "100-150%",
    fpl_ratio > 150 & fpl_ratio <= 200 ~ "150-200%",
    fpl_ratio > 200 & fpl_ratio <= 400 ~ "200-400%",
    fpl_ratio > 400                  ~ "400%+",
    TRUE                             ~ NA_character_
  )
}

# --- Process one state ---
process_state <- function(state_abbr) {
  fips        <- state_fips[[state_abbr]]
  input_file  <- file.path(raw_dir, paste0("psam_h", fips, ".csv"))
  output_file <- file.path(output_dir, paste0(state_abbr, "_puma_cohort_summary.csv"))

  if (!file.exists(input_file)) {
    cat(sprintf("  SKIP %-4s — input file not found\n", state_abbr))
    return(invisible(NULL))
  }

  cat(sprintf("  %-4s  Reading...", state_abbr))

  needed_cols <- c("SERIALNO", "PUMA", "WGTP", "ADJHSG", "ADJINC",
                   "TEN", "BLD", "HFL", "YRBLT", "NP",
                   "ELEP", "GASP", "FULP", "HINCP")

  raw <- read.csv(input_file, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names() %>%
    select(any_of(tolower(needed_cols)))

  n_raw <- nrow(raw)

  # Drop 2020 survey year records for PUMA vintage consistency
  raw <- raw %>%
    filter(!str_starts(as.character(serialno), "2020"))

  n_filtered <- nrow(raw)
  cat(sprintf(" %d rows (dropped %d from 2020)...", n_filtered, n_raw - n_filtered))

  raw <- raw %>%
    mutate(across(-serialno, as.numeric))

  # Adjust to 2024 dollars and annualize costs
  raw <- raw %>%
    mutate(
      adj_hsg = adjhsg / 1e6,
      adj_inc = adjinc / 1e6,
      elep_annual = case_when(
        elep <= 1 ~ NA_real_,
        TRUE      ~ elep * 12 * adj_hsg
      ),
      gasp_annual = case_when(
        gasp <= 1 ~ NA_real_,
        TRUE      ~ gasp * 12 * adj_hsg
      ),
      fulp_annual = case_when(
        fulp == 0 ~ NA_real_,
        TRUE      ~ fulp * adj_hsg
      ),
      hincp_adj = hincp * adj_inc
    )

  # Recode and filter to complete cohort records
  cohort <- raw %>%
    mutate(
      ten    = recode_tenure(ten),
      bld    = recode_bld(bld),
      hfl    = recode_hfl(hfl),
      ybl    = recode_ybl(yrblt),
      fpl150 = recode_fpl(hincp_adj, np),
      puma   = as.character(puma)
    ) %>%
    filter(!is.na(ten), !is.na(bld), !is.na(hfl), !is.na(ybl), !is.na(fpl150))

  # WGTP-weighted averages by cohort cell
  summary <- cohort %>%
    group_by(puma, ten, bld, hfl, ybl, fpl150) %>%
    summarise(
      avg_income           = sum(wgtp * hincp_adj,   na.rm = TRUE) / sum(wgtp[!is.na(hincp_adj)]),
      avg_electricity_cost = sum(wgtp * elep_annual, na.rm = TRUE) / sum(wgtp[!is.na(elep_annual)]),
      avg_gas_cost         = sum(wgtp * gasp_annual, na.rm = TRUE) / sum(wgtp[!is.na(gasp_annual)]),
      # Population-average (not user-only): divide by all units so non-users count as $0.
      # DOE LEAD treats other fuel similarly (fulp_valid_units ≈ total_units).
      # Using user-only denominator would inflate avg by ~10× (fuel penetration rate ~10%).
      avg_other_fuel_cost  = sum(wgtp * fulp_annual, na.rm = TRUE) / sum(wgtp),
      n_units              = sum(wgtp)
    ) %>%
    ungroup() %>%
    mutate(
      state    = state_abbr,
      ten_hfl  = paste(ten, hfl),
      ten_bld  = paste(ten, bld),
      ten_ybl6 = paste(ten, ybl)
    ) %>%
    select(state, puma, ten, bld, hfl, ybl, fpl150,
           ten_hfl, ten_bld, ten_ybl6,
           avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost, n_units)

  write.csv(summary, output_file, row.names = FALSE)

  cat(sprintf(" %d cohort cells → %s\n", nrow(summary), basename(output_file)))
  invisible(output_file)
}

# --- Main ---
cat("Processing PUMS energy costs by LEAD cohort...\n\n")
walk(states, process_state)
cat(sprintf("\nDone. Output: %s\n", normalizePath(output_dir)))
