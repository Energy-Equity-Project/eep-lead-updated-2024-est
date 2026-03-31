# 04_pums_to_tract_allocation.R
# ==============================
# Allocates PUMA-level cohort energy cost and income averages to census tracts
# using the 2020 Census tract-to-PUMA crosswalk and ACS published table marginals.
#
# Method: PUMA-level allocation with independence assumption
#   - Each tract is assigned to its PUMA via the Census crosswalk (1-to-1 mapping)
#   - Cohort-level output: one row per (tract, fpl150, ten, bld, hfl, ybl)
#   - Units allocated using independence assumption:
#       units(tract, cohort) = total_units(tract)
#                             * P(fpl150 | tract)   [from C17002]
#                             * P(hfl    | tract)   [from B25040]
#                             * P(ten, bld, ybl | PUMA) [from PUMS joint distribution]
#   - FPL 200%+/400%+ fix: C17002_008 (2.00+) is split into 200-400% and 400%+
#     using PUMA-level shares derived from PUMS microdata
#   - avg_* values come directly from the PUMA cohort matching on
#     (ten, bld, hfl, ybl, fpl150)
#
# Input:
#   ../../../Cleaned_Data/us_census/pums/[state]_puma_cohort_summary.csv
#   ../../../Data/us_census/geo/crosswalks/2020_Census_Tract_to_2020_PUMA.txt
#   ../../../Data/us_census/acs/2024/tract/B25003_[state].csv  (total units)
#   ../../../Data/us_census/acs/2024/tract/B25040_[state].csv  (heating fuel)
#   ../../../Data/us_census/acs/2024/tract/C17002_[state].csv  (income/poverty)
#
# Output (per-state intermediate file):
#   ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024-step4.csv
#   Columns: state, fip, puma, ten, bld, hfl, ybl, fpl150,
#            ten_hfl, ten_bld, ten_ybl6, units,
#            avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost

library(tidyverse)
library(janitor)

# --- Paths ---
pums_dir      <- "../../../Cleaned_Data/us_census/pums"
acs_dir       <- "../../../Data/us_census/acs/2024/tract"
crosswalk_path <- "../../../Data/us_census/geo/crosswalks/2020_Census_Tract_to_2020_PUMA.txt"
output_dir    <- "../../../Cleaned_Data/doe/lead_eep_2024"

dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)

# --- Load PUMA-to-tract crosswalk (national, 1-to-1 mapping) ---
cat("Loading PUMA-to-tract crosswalk...\n")
crosswalk_raw <- read.csv(
  crosswalk_path,
  colClasses = c(STATEFP = "character", COUNTYFP = "character",
                 TRACTCE = "character", PUMA5CE = "character"),
  fileEncoding = "UTF-8-BOM"  # file has BOM
) %>%
  as_tibble() %>%
  clean_names() %>%
  mutate(
    # Build 11-digit tract GEOID matching ACS format
    tract_geoid = paste0(statefp, countyfp, tractce),
    # Numeric PUMA code (drop leading zeros to match PUMS summary)
    puma_num = as.integer(puma5ce)
  )

cat(sprintf("  Crosswalk loaded: %d tracts\n\n", nrow(crosswalk_raw)))

# --- ACS variable mappings ---

# B25040: House Heating Fuel
# Variables: B25040_001=total, B25040_002=utility gas, B25040_003=bottled gas,
#            B25040_004=electricity, B25040_005=fuel oil, B25040_006=coal/coke,
#            B25040_007=wood, B25040_008=solar, B25040_009=other, B25040_010=no fuel
hfl_map <- tibble(
  variable = paste0("B25040_0", str_pad(2:10, 2, pad = "0")),
  hfl      = c("UTILITY GAS", "BOTTLED GAS", "ELECTRICITY",
               "FUEL OIL", "COAL", "WOOD", "SOLAR", "OTHER", "NONE")
)

# C17002: Ratio of Income to Poverty Level
# C17002_002=<0.50, _003=0.50-0.99 → "0-100%"
# C17002_004=1.00-1.24, _005=1.25-1.49 → "100-150%"
# C17002_006=1.50-1.84, _007=1.85-1.99 → "150-200%"
# C17002_008=2.00+ → split into "200-400%" and "400%+" using PUMA shares
fpl_map <- tibble(
  variable = paste0("C17002_00", 2:7),
  fpl150   = c("0-100%", "0-100%", "100-150%", "100-150%", "150-200%", "150-200%")
)

# --- State list (lowercase abbreviations for PUMS files) ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# State abbreviation → 2-digit FIPS lookup (for crosswalk filtering)
fips_lookup <- c(
  al="01", ak="02", az="04", ar="05", ca="06", co="08", ct="09", de="10",
  dc="11", fl="12", ga="13", hi="15", id="16", il="17", ia="19",
  ks="20", ky="21", la="22", me="23", md="24", ma="25", mi="26", mn="27",
  ms="28", mo="29", mt="30", ne="31", nv="32", nh="33", nj="34", nm="35",
  ny="36", nc="37", nd="38", oh="39", ok="40", or="41", pa="42", ri="44",
  sc="45", sd="46", tn="47", tx="48", ut="49", vt="50", va="51", wa="53",
  wv="54", wi="55", wy="56", pr="72"
)
fips_lookup["in"] <- "18"  # "in" is a reserved keyword — must assign separately

# --- Helper: load ACS table for a state ---
load_acs_table <- function(table_code, state_abbr) {
  path <- file.path(acs_dir, paste0(table_code, "_", tolower(state_abbr), ".csv"))
  if (!file.exists(path)) return(NULL)
  read.csv(path, stringsAsFactors = FALSE, colClasses = c(GEOID = "character")) %>%
    as_tibble() %>%
    clean_names() %>%
    filter(str_detect(variable, paste0("^", table_code)))
}

# --- Process one state ---
process_state <- function(state_abbr) {
  pums_file   <- file.path(pums_dir, paste0(state_abbr, "_puma_cohort_summary.csv"))
  output_file <- file.path(output_dir,
                            paste0(state_abbr, "-census_tract-lead-2024-step4.csv"))

  if (!file.exists(pums_file)) {
    cat(sprintf("  SKIP %-4s — PUMA summary not found\n", state_abbr))
    return(invisible(NULL))
  }

  cat(sprintf("  %-4s  Processing...", state_abbr))

  # ---- 1. Load PUMA cohort summary ----
  pums <- read.csv(pums_file, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    mutate(puma = as.integer(puma))

  # ---- 2. Load ACS tract marginals ----
  b25003 <- load_acs_table("B25003", state_abbr)  # total housing units
  b25040 <- load_acs_table("B25040", state_abbr)  # heating fuel
  c17002 <- load_acs_table("C17002", state_abbr)  # income/poverty

  if (is.null(b25003) || is.null(b25040) || is.null(c17002)) {
    cat(sprintf("  SKIP %-4s — ACS marginals missing (run 03 first)\n", state_abbr))
    return(invisible(NULL))
  }

  # ---- 3. Tract GEOID → PUMA mapping for this state ----
  state_fips <- fips_lookup[state_abbr]
  tract_puma <- crosswalk_raw %>%
    filter(statefp == state_fips) %>%
    select(tract_geoid, puma = puma_num)

  # ---- 4. PUMA-level shares ----

  # 4a. FPL 200%+ split: share of 200%+ units that are 400%+
  puma_fpl_split <- pums %>%
    group_by(puma) %>%
    summarise(
      n_200plus = sum(n_units[fpl150 %in% c("200-400%", "400%+")], na.rm = TRUE),
      n_400plus = sum(n_units[fpl150 == "400%+"], na.rm = TRUE)
    ) %>%
    mutate(
      share_400plus = case_when(
        n_200plus > 0 ~ n_400plus / n_200plus,
        TRUE          ~ 0.5  # fallback: 50/50 split if no PUMA data
      )
    ) %>%
    select(puma, share_400plus) %>%
    ungroup()

  # 4b. TEN × BLD × YBL joint distribution per PUMA
  #     (sum over fpl and hfl to get marginal joint on these three dimensions)
  puma_tby <- pums %>%
    group_by(puma, ten, bld, ybl) %>%
    summarise(n_tby = sum(n_units, na.rm = TRUE), .groups = "drop") %>%
    group_by(puma) %>%
    mutate(share_tby = n_tby / sum(n_tby, na.rm = TRUE)) %>%
    ungroup() %>%
    filter(share_tby > 0)

  # ---- 5. Tract-level total units ----
  tract_units <- b25003 %>%
    filter(variable == "B25003_001") %>%
    select(geoid, total_units = estimate)

  # ---- 6. Tract-level HFL shares (from B25040) ----
  tract_hfl <- b25040 %>%
    inner_join(hfl_map, by = "variable") %>%
    select(geoid, hfl, hfl_units = estimate) %>%
    group_by(geoid) %>%
    mutate(
      total_hfl = sum(hfl_units, na.rm = TRUE),
      hfl_share = case_when(
        total_hfl > 0 ~ hfl_units / total_hfl,
        TRUE          ~ 1 / n()  # uniform fallback for zero-unit tracts
      )
    ) %>%
    ungroup() %>%
    filter(hfl_share > 0)

  # ---- 7. Tract-level FPL shares (from C17002, with 200%+/400%+ split) ----

  # Base: C17002_002 through C17002_007 map directly to fpl brackets
  fpl_base <- c17002 %>%
    inner_join(fpl_map, by = "variable") %>%
    select(geoid, fpl150, fpl_units = estimate) %>%
    group_by(geoid, fpl150) %>%
    summarise(fpl_units = sum(fpl_units, na.rm = TRUE), .groups = "drop")

  # C17002_008 (2.00+) needs to be split using PUMA share_400plus
  c17002_200plus <- c17002 %>%
    filter(variable == "C17002_008") %>%
    select(geoid, units_200plus = estimate)

  # Get PUMA for each tract (needed to look up share_400plus)
  tract_200plus_split <- c17002_200plus %>%
    left_join(tract_puma, by = c("geoid" = "tract_geoid")) %>%
    left_join(puma_fpl_split, by = "puma") %>%
    mutate(
      share_400plus = replace_na(share_400plus, 0.5)
    ) %>%
    select(geoid, units_200plus, share_400plus)

  fpl_split <- tract_200plus_split %>%
    transmute(
      geoid,
      fpl150 = "200-400%",
      fpl_units = units_200plus * (1 - share_400plus)
    ) %>%
    bind_rows(
      tract_200plus_split %>%
        transmute(
          geoid,
          fpl150 = "400%+",
          fpl_units = units_200plus * share_400plus
        )
    )

  # Combine all FPL brackets
  tract_fpl_full <- bind_rows(fpl_base, fpl_split) %>%
    group_by(geoid) %>%
    mutate(
      total_fpl = sum(fpl_units, na.rm = TRUE),
      fpl_share = case_when(
        total_fpl > 0 ~ fpl_units / total_fpl,
        TRUE          ~ 1 / n()  # uniform fallback
      )
    ) %>%
    ungroup() %>%
    filter(fpl_share > 0)

  # ---- 8. Assign tracts to PUMAs; fall back to state average if PUMA missing ----
  all_tracts <- tract_units %>% select(geoid)

  tract_with_puma <- all_tracts %>%
    left_join(tract_puma, by = c("geoid" = "tract_geoid"))

  # Identify tracts with no PUMA match (shouldn't happen but handle defensively)
  n_missing_puma <- sum(is.na(tract_with_puma$puma))
  if (n_missing_puma > 0) {
    # Assign state-level fallback PUMA (most common PUMA in state by n_units)
    fallback_puma <- pums %>%
      group_by(puma) %>%
      summarise(total = sum(n_units, na.rm = TRUE)) %>%
      slice_max(total, n = 1) %>%
      pull(puma)
    tract_with_puma <- tract_with_puma %>%
      mutate(puma = case_when(is.na(puma) ~ fallback_puma, TRUE ~ puma),
             puma_flag = is.na(puma))
    cat(sprintf(" [%d tracts used state fallback PUMA]", n_missing_puma))
  }

  # ---- 9. Build cohort-level rows ----
  #
  # For each tract, expand to all (fpl, ten, bld, hfl, ybl) cohort combinations
  # from the PUMA's distribution, weighted by tract-level FPL and HFL shares.
  #
  # units(tract, cohort) = total_units(tract)
  #   * fpl_share(tract, fpl)
  #   * hfl_share(tract, hfl)
  #   * share_tby(puma, ten, bld, ybl)
  #
  # The avg_* values come from the PUMA cohort matching exactly on
  # (puma, ten, bld, hfl, ybl, fpl150).

  # Step 9a: Build (puma, ten, bld, hfl, ybl, fpl150) template with avg values
  puma_template <- pums %>%
    select(puma, ten, bld, hfl, ybl, fpl150, avg_income, avg_electricity_cost,
           avg_gas_cost, avg_other_fuel_cost, n_units) %>%
    filter(n_units > 0) %>%  # only include cohorts with observed PUMS units
    # Add TBY share for computing unit allocation
    left_join(puma_tby %>% select(puma, ten, bld, ybl, share_tby),
              by = c("puma", "ten", "bld", "ybl"))

  # Step 9b: Expand tracts to PUMA template
  # Join tracts to their PUMA, then join with PUMA cohort template
  tract_cohort_base <- tract_with_puma %>%
    select(geoid, puma) %>%
    left_join(tract_units, by = "geoid") %>%
    left_join(puma_template, by = "puma", relationship = "many-to-many") %>%
    filter(!is.na(ten))  # drop tracts with no PUMA template rows

  # Step 9c: Join tract-level FPL shares
  tract_cohort <- tract_cohort_base %>%
    left_join(
      tract_fpl_full %>% select(geoid, fpl150, fpl_share),
      by = c("geoid", "fpl150")
    ) %>%
    # Step 9d: Join tract-level HFL shares
    left_join(
      tract_hfl %>% select(geoid, hfl, hfl_share),
      by = c("geoid", "hfl")
    ) %>%
    # Step 9e: Compute cohort units
    mutate(
      fpl_share  = replace_na(fpl_share, 0),
      hfl_share  = replace_na(hfl_share, 0),
      share_tby  = replace_na(share_tby, 0),
      units = total_units * fpl_share * hfl_share * share_tby
    ) %>%
    filter(units > 0)

  # Step 9f: Build composite cohort labels (EEP format, matching DOE LEAD base labels)
  # ten_hfl, ten_bld, ten_ybl6 use "OWN"/"REN" prefix (converted to OWNER/RENTER in script 05)
  tract_cohort <- tract_cohort %>%
    mutate(
      ten_hfl  = paste(ten, hfl),
      ten_bld  = paste(ten, bld),
      ten_ybl6 = paste(ten, ybl)
    )

  # ---- 10. Assemble output ----
  out <- tract_cohort %>%
    select(
      state     = geoid,  # temporary: will rename fip below
      fip       = geoid,
      puma,
      ten, bld, hfl, ybl, fpl150,
      ten_hfl, ten_bld, ten_ybl6,
      units,
      avg_income, avg_electricity_cost, avg_gas_cost, avg_other_fuel_cost
    ) %>%
    # Overwrite state column with state abbreviation
    mutate(state = state_abbr) %>%
    # Convert fip (tract GEOID string) to the 11-digit numeric used by DOE LEAD
    mutate(fip = as.numeric(fip))

  write.csv(out, output_file, row.names = FALSE)

  n_tracts  <- n_distinct(out$fip)
  n_cohorts <- nrow(out)
  cat(sprintf(" %d tracts, %.0f rows/tract avg → %s\n",
              n_tracts, n_cohorts / n_tracts, basename(output_file)))
  invisible(output_file)
}

# --- Main ---
cat("Allocating PUMA cohort summaries to census tracts (cohort-level output)...\n\n")
walk(states, process_state)
cat(sprintf("\nStep 4 complete. Intermediate files at: %s\n", normalizePath(output_dir)))
cat("Run 05_assemble_national_dataset.R to reshape into DOE LEAD schema.\n")
