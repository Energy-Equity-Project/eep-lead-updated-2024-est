# 03b_build_utility_tract_crosswalk.R
# =====================================
# Builds a utility-to-census-tract crosswalk for EIA 861 calibration.
# Uses three layers of geographic data:
#
#   Layer 1 (HIFLD polygons): Sub-county utility territory polygons.
#             Covers 1,183 EIA utilities (~86% of residential revenue).
#
#   Layer 2 (PUDL county fill): Pre-built utility-to-county mappings from
#             PUDL (Catalyst Cooperative). Covers ~40 non-RPM utilities
#             absent from HIFLD. Downloaded from PUDL S3 bucket.
#             If PUDL download fails, falls back to local EIA 861 Service
#             Territory table (county name → FIPS matching).
#
#   Layer 3 (State fallback): Remaining tracts with no polygon coverage
#             (mostly Retail Power Marketers) assigned to state average.
#
# Method:
#   1. Spatial intersection of CBG polygons (from 03a) x utility territories
#   2. Area-weighted household allocation per CBG fragment
#   3. Aggregate to tract level: utility_share = utility_hh / tract_total_hh
#
# Output:
#   ../../../Cleaned_Data/doe/lead_eep_2024/utility_tract_crosswalk.csv
#   Columns: tract_geoid | utility_id | utility_share | territory_source
#
# Run after 03a_collect_cbg_households.R.
# Estimated runtime: ~30-60 min nationally (spatial intersections are slow).
#
# Requirements:
#   sf, tidyverse, janitor, arrow (for reading PUDL parquet), tidycensus

library(tidyverse)
library(janitor)
library(sf)
library(arrow)

# --- Paths ---
eia_sales_path    <- "../../../Cleaned_Data/eia/861/14-02-2026-eia-861-sales.csv"
hifld_shp_path    <- "../../../Data/gis/hflid_ornl/electric-retail-service-territories/electric-retail-service-territories-shapefile/Electric_Retail_Service_Territories.shp"
eia_svc_terr_path <- "../../../Data/eia/861/raw_unzipped/2024/Service_Territory_2024.xlsx"
cbg_data_dir      <- "../../../Data/us_census/acs/2024/block group"
pudl_data_dir     <- "../../../Data/pudl"
output_dir        <- "../../../Cleaned_Data/doe/lead_eep_2024"

# Equal-area CRS for area calculations (CONUS Albers; works for all 52 states)
EQUAL_AREA_CRS <- "ESRI:102003"

# --- State list (lowercase for CBG file matching) ---
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

# ============================================================
# Helper functions for Layer 2 (must be defined before use)
# ============================================================

.build_layer2_from_pudl <- function(pudl_path, gap_ids, target_crs) {
  pudl <- read_parquet(pudl_path) %>%
    as_tibble() %>%
    clean_names()

  # PUDL table has: utility_id_eia, report_date (date column), county_id_fips
  # Filter to 2024 data and gap utilities
  pudl_2024 <- pudl %>%
    filter(
      as.integer(format(as.Date(report_date), "%Y")) == 2024,
      utility_id_eia %in% gap_ids,
      !is.na(county_id_fips)
    ) %>%
    select(utility_id = utility_id_eia, county_fips = county_id_fips) %>%
    distinct()

  if (nrow(pudl_2024) == 0) {
    cat("  PUDL: no 2024 rows for gap utilities\n")
    return(NULL)
  }

  # Download county geometries from tigris
  if (!requireNamespace("tigris", quietly = TRUE)) {
    cat("  tigris not installed — cannot build county polygons for Layer 2\n")
    return(NULL)
  }

  counties_sf <- tigris::counties(cb = TRUE, year = 2024, class = "sf") %>%
    clean_names() %>%
    mutate(county_fips = paste0(statefp, countyfp)) %>%
    select(county_fips, geometry) %>%
    st_transform(target_crs)

  # Join PUDL county list to county geometries, dissolve to utility polygon
  layer2 <- pudl_2024 %>%
    inner_join(counties_sf, by = "county_fips") %>%
    st_as_sf() %>%
    group_by(utility_id) %>%
    summarise(geometry = st_union(geometry), .groups = "drop") %>%
    mutate(territory_source = "pudl_county")

  layer2
}

.build_layer2_from_eia_local <- function(svc_terr_path, gap_ids, target_crs) {
  if (!requireNamespace("readxl", quietly = TRUE)) {
    cat("  readxl not installed — cannot read EIA Service Territory xlsx\n")
    return(NULL)
  }
  if (!requireNamespace("tigris", quietly = TRUE)) {
    cat("  tigris not installed — cannot build county polygons\n")
    return(NULL)
  }

  svc <- readxl::read_excel(svc_terr_path, skip = 2) %>%
    clean_names() %>%
    filter(utility_number %in% gap_ids, !is.na(county))

  if (nrow(svc) == 0) return(NULL)

  # Load FIPS codes from tidycensus for county name matching
  fips_ref <- tidycensus::fips_codes %>%
    as_tibble() %>%
    mutate(
      stripped_name = toupper(county) %>%
        str_remove(" County$| Parish$| Borough$| Census Area$| Municipality$| city$"),
      key = paste(state, stripped_name)
    ) %>%
    select(key, state_code, county_code)

  # Build matching key from EIA service territory
  svc_keyed <- svc %>%
    mutate(
      stripped_county = toupper(county) %>%
        str_remove(" County$| Parish$| Borough$| Census Area$| Municipality$| city$"),
      key = paste(toupper(state), stripped_county)
    )

  # Exact match
  matched <- svc_keyed %>%
    inner_join(fips_ref, by = "key") %>%
    mutate(county_fips = paste0(state_code, county_code)) %>%
    select(utility_id = utility_number, county_fips)

  # Fuzzy match for unmatched rows
  unmatched <- svc_keyed %>%
    anti_join(fips_ref, by = "key")

  if (nrow(unmatched) > 0 && requireNamespace("stringdist", quietly = TRUE)) {
    all_fips_keys <- fips_ref$key
    fuzzy_matches <- unmatched %>%
      rowwise() %>%
      mutate(
        best_match  = all_fips_keys[which.min(stringdist::stringdist(key, all_fips_keys, method = "jw"))],
        best_dist   = min(stringdist::stringdist(key, all_fips_keys, method = "jw"))
      ) %>%
      ungroup() %>%
      filter(best_dist <= 0.1) %>%
      inner_join(fips_ref %>% rename(best_match = key), by = "best_match") %>%
      mutate(county_fips = paste0(state_code, county_code)) %>%
      select(utility_id = utility_number, county_fips)

    matched <- bind_rows(matched, fuzzy_matches)
  }

  if (nrow(matched) == 0) return(NULL)

  # Download county geometries and dissolve to utility
  counties_sf <- tigris::counties(cb = TRUE, year = 2024, class = "sf") %>%
    clean_names() %>%
    mutate(county_fips = paste0(statefp, countyfp)) %>%
    select(county_fips, geometry) %>%
    st_transform(target_crs)

  layer2 <- matched %>%
    distinct() %>%
    inner_join(counties_sf, by = "county_fips") %>%
    st_as_sf() %>%
    group_by(utility_id) %>%
    summarise(geometry = st_union(geometry), .groups = "drop") %>%
    mutate(territory_source = "eia_county")

  cat(sprintf(
    "  EIA local Layer 2: %d utilities matched from service territory table\n",
    n_distinct(layer2$utility_id)
  ))

  layer2
}

# ============================================================
# STEP 1: Load and prepare EIA 861 Sales (2024 only)
# ============================================================

cat("Loading EIA 861 Sales (2024)...\n")

eia_sales <- read.csv(eia_sales_path, stringsAsFactors = FALSE) %>%
  as_tibble() %>%
  clean_names() %>%
  filter(year == 2024, !is.na(residential_customers), residential_customers > 0)

# Retail Power Marketers: skip in polygon crosswalk (served within existing territories)
rpm_utility_ids <- eia_sales %>%
  filter(str_detect(ownership, regex("retail.*power.*market|wholesale.*power.*market",
                                     ignore_case = TRUE))) %>%
  pull(utility_number) %>%
  unique()

cat(sprintf(
  "  EIA 2024 utilities: %d total, %d RPMs excluded from polygon matching\n",
  n_distinct(eia_sales$utility_number),
  length(rpm_utility_ids)
))

eia_sales_non_rpm <- eia_sales %>%
  filter(!utility_number %in% rpm_utility_ids)

# ============================================================
# STEP 2: Load HIFLD polygons (Layer 1)
# ============================================================

cat("\nLoading HIFLD utility territory polygons...\n")

hifld_raw <- st_read(hifld_shp_path, quiet = TRUE) %>%
  clean_names()

# Match HIFLD utility ID to EIA utility_number (both are numeric)
# HIFLD field: ID (numeric EIA utility number)
hifld <- hifld_raw %>%
  filter(!is.na(id)) %>%
  mutate(utility_id = as.integer(id)) %>%
  filter(utility_id %in% eia_sales_non_rpm$utility_number) %>%
  select(utility_id, geometry) %>%
  st_transform(EQUAL_AREA_CRS) %>%
  st_make_valid()  # repair invalid geometries (self-intersections, ring errors)

cat(sprintf(
  "  HIFLD polygons matched to EIA 2024: %d utilities\n",
  n_distinct(hifld$utility_id)
))

# ============================================================
# STEP 3: Layer 2 — PUDL county fill for non-HIFLD utilities
# ============================================================

# Utilities in EIA 2024 but NOT in HIFLD (non-RPM only)
hifld_covered_ids <- unique(hifld$utility_id)
gap_utility_ids   <- setdiff(eia_sales_non_rpm$utility_number, hifld_covered_ids)

cat(sprintf("\nLayer 2: %d non-HIFLD, non-RPM utilities need county-level fill\n",
            length(gap_utility_ids)))

# --- Try PUDL first ---
pudl_path <- file.path(pudl_data_dir, "out_eia861__yearly_utility_service_territory.parquet")
layer2 <- NULL

if (file.exists(pudl_path)) {
  cat("  Using PUDL pre-built utility service territory (already downloaded)...\n")
  layer2 <- .build_layer2_from_pudl(pudl_path, gap_utility_ids, EQUAL_AREA_CRS)
} else {
  cat("  PUDL file not found locally — downloading from S3...\n")
  dir.create(pudl_data_dir, showWarnings = FALSE, recursive = TRUE)
  # Use aws CLI for reliable binary download (download.file can corrupt parquet files)
  download_ok <- tryCatch({
    exit_code <- system2(
      "aws",
      args  = c("s3", "cp",
                "s3://pudl.catalyst.coop/v2025.12.1/out_eia861__yearly_utility_service_territory.parquet",
                pudl_path,
                "--no-sign-request"),
      stdout = FALSE, stderr = FALSE
    )
    exit_code == 0
  }, error = function(e) {
    cat(sprintf("  PUDL download failed: %s\n", e$message))
    FALSE
  })

  if (download_ok) {
    cat("  PUDL downloaded. Building Layer 2...\n")
    layer2 <- .build_layer2_from_pudl(pudl_path, gap_utility_ids, EQUAL_AREA_CRS)
  } else {
    cat("  Falling back to local EIA Service Territory table...\n")
    layer2 <- .build_layer2_from_eia_local(eia_svc_terr_path, gap_utility_ids, EQUAL_AREA_CRS)
  }
}

if (!is.null(layer2) && nrow(layer2) > 0) {
  cat(sprintf("  Layer 2 coverage: %d utilities\n", n_distinct(layer2$utility_id)))
} else {
  cat("  Layer 2 produced no geometries — state fallback will cover all gap utilities\n")
  layer2 <- NULL
}

# ============================================================
# STEP 4: Assemble composite utility territory layer
# ============================================================

cat("\nAssembling composite utility territory layer...\n")

# Combine Layer 1 (HIFLD) and Layer 2 (county fill)
# HIFLD takes priority — county fill only fills gaps
hifld_tagged <- hifld %>%
  mutate(territory_source = "hifld")

if (!is.null(layer2) && nrow(layer2) > 0) {
  utility_territories <- bind_rows(hifld_tagged, layer2)
} else {
  utility_territories <- hifld_tagged
}

cat(sprintf(
  "  Composite layer: %d utility territories\n",
  n_distinct(utility_territories$utility_id)
))

# ============================================================
# STEP 5: Per-state spatial intersection + crosswalk
# ============================================================

cat("\nBuilding tract-utility crosswalk via CBG spatial intersection...\n")
cat("(Processing state by state — ~30-60 min nationally)\n\n")

crosswalk_parts <- list()
states_with_errors <- character(0)

for (state_abbr in states) {
  cbg_file <- file.path(cbg_data_dir, sprintf("B25001_%s.gpkg", tolower(state_abbr)))

  if (!file.exists(cbg_file)) {
    cat(sprintf("  [%s] CBG file not found — skipping (run 03a first)\n", toupper(state_abbr)))
    states_with_errors <- c(states_with_errors, state_abbr)
    next
  }

  tryCatch({
    # Load CBG polygons with housing unit counts
    # acs_collector.R stores data in long format: columns = GEOID, variable, estimate
    cbg <- st_read(cbg_file, quiet = TRUE) %>%
      clean_names() %>%
      filter(variable == "B25001_001") %>%
      rename(
        cbg_geoid         = geoid,
        cbg_housing_units = estimate
      ) %>%
      filter(!is.na(cbg_housing_units), cbg_housing_units > 0) %>%
      st_transform(EQUAL_AREA_CRS)

    # Extract tract GEOID from CBG GEOID (first 11 chars)
    cbg <- cbg %>%
      mutate(tract_geoid = substr(cbg_geoid, 1, 11))

    # Compute CBG area (use st_area on sf object — works regardless of geometry column name)
    cbg$cbg_area <- as.numeric(st_area(cbg))

    # Clip utility territories to this state's bounding box (performance)
    state_bbox   <- st_bbox(cbg) %>% st_as_sfc()
    utils_state  <- utility_territories %>%
      st_filter(state_bbox, .predicate = st_intersects)

    if (nrow(utils_state) == 0) {
      # No utility polygons for this state — all tracts go to state fallback
      state_fallback <- cbg %>%
        st_drop_geometry() %>%
        group_by(tract_geoid) %>%
        summarise(tract_housing_units = sum(cbg_housing_units), .groups = "drop") %>%
        mutate(
          utility_id       = NA_integer_,
          utility_share    = 1.0,
          territory_source = "state_fallback"
        )
      crosswalk_parts[[state_abbr]] <- state_fallback
      cat(sprintf("  [%s] No utility polygons — all tracts flagged for state fallback\n",
                  toupper(state_abbr)))
      next
    }

    # Repair any invalid CBG geometries before intersection
    cbg <- st_make_valid(cbg)

    # Spatial intersection: CBG fragments per utility territory
    fragments <- st_intersection(cbg, utils_state)
    fragments$fragment_area <- as.numeric(st_area(fragments))
    fragments <- st_drop_geometry(fragments)

    # Area-weighted household allocation
    fragments <- fragments %>%
      mutate(utility_hh = cbg_housing_units * (fragment_area / cbg_area))

    # Aggregate to tract level
    tract_utility <- fragments %>%
      group_by(tract_geoid, utility_id, territory_source) %>%
      summarise(tract_utility_hh = sum(utility_hh, na.rm = TRUE), .groups = "drop")

    # Compute utility share within each tract
    tract_utility <- tract_utility %>%
      group_by(tract_geoid) %>%
      mutate(
        tract_total_hh = sum(tract_utility_hh),
        utility_share  = tract_utility_hh / tract_total_hh
      ) %>%
      ungroup() %>%
      select(tract_geoid, utility_id, utility_share, territory_source)

    # Identify tracts not covered by any polygon → state fallback
    covered_tracts <- unique(tract_utility$tract_geoid)
    all_tracts <- cbg %>%
      st_drop_geometry() %>%
      distinct(tract_geoid)

    uncovered_tracts <- all_tracts %>%
      filter(!tract_geoid %in% covered_tracts) %>%
      mutate(
        utility_id       = NA_integer_,
        utility_share    = 1.0,
        territory_source = "state_fallback"
      )

    # Combine
    state_crosswalk <- bind_rows(tract_utility, uncovered_tracts)
    crosswalk_parts[[state_abbr]] <- state_crosswalk

    n_tracts    <- n_distinct(state_crosswalk$tract_geoid)
    n_fallback  <- nrow(uncovered_tracts)
    pct_covered <- round(100 * (n_tracts - n_fallback) / n_tracts, 1)

    cat(sprintf(
      "  [%s] %d tracts: %.1f%% polygon-covered, %d state-fallback\n",
      toupper(state_abbr), n_tracts, pct_covered, n_fallback
    ))

  }, error = function(e) {
    msg <- conditionMessage(e)
    if (is.null(msg) || msg == "") msg <- paste(class(e), collapse = "/")
    cat(sprintf("  [%s] ERROR: %s\n", toupper(state_abbr), msg))
    states_with_errors <<- c(states_with_errors, state_abbr)
  })
}

# ============================================================
# STEP 6: Assemble and write national crosswalk
# ============================================================

cat("\nAssembling national crosswalk...\n")

crosswalk <- bind_rows(crosswalk_parts)

# Coverage summary
n_total    <- n_distinct(crosswalk$tract_geoid)
n_hifld    <- crosswalk %>% filter(territory_source == "hifld") %>%
  pull(tract_geoid) %>% n_distinct()
n_county   <- crosswalk %>%
  filter(territory_source %in% c("pudl_county", "eia_county")) %>%
  pull(tract_geoid) %>% n_distinct()
n_fallback <- crosswalk %>% filter(territory_source == "state_fallback") %>%
  pull(tract_geoid) %>% n_distinct()

cat(sprintf("\n=== Crosswalk Coverage Summary ===\n"))
cat(sprintf("Total unique tracts:     %d\n", n_total))
cat(sprintf("  Layer 1 (HIFLD):       %d (%.1f%%)\n",
            n_hifld, 100 * n_hifld / n_total))
cat(sprintf("  Layer 2 (county fill): %d (%.1f%%)\n",
            n_county, 100 * n_county / n_total))
cat(sprintf("  Layer 3 (state fall.): %d (%.1f%%)\n",
            n_fallback, 100 * n_fallback / n_total))

if (length(states_with_errors) > 0) {
  cat(sprintf("\nStates with errors (%d): %s\n",
              length(states_with_errors),
              paste(toupper(states_with_errors), collapse = ", ")))
}

output_file <- file.path(output_dir, "utility_tract_crosswalk.csv")
write.csv(crosswalk, output_file, row.names = FALSE)
cat(sprintf("\nCrosswalk written to: %s\n", output_file))
cat(sprintf("Rows: %d | Columns: %s\n",
            nrow(crosswalk),
            paste(names(crosswalk), collapse = ", ")))
cat("Next step: run 04_pums_to_tract_allocation.R → 05_assemble_national_dataset.R → 04a_calibrate_electricity.R\n")
