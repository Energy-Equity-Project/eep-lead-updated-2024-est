# 04c_build_national_parquet.R
# ============================
# Consolidates all per-state EEP LEAD 2024 CSVs into a single national Parquet.
# Run after 04a and 04b (once calibration is complete and per-state CSVs are final).
# Per-state CSVs remain untouched — the parquet is a derived convenience artifact.
#
# Input:  ../../../Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv
# Output: ../../../Cleaned_Data/doe/lead_eep_2024/census_tract-lead-2024-national.parquet

library(tidyverse)
library(janitor)
library(arrow)

lead_2024_dir <- "../../../Cleaned_Data/doe/lead_eep_2024"
out_path      <- file.path(lead_2024_dir, "census_tract-lead-2024-national.parquet")

# --- Discover state CSV files ---
csv_files <- Sys.glob(file.path(lead_2024_dir, "*-census_tract-lead-2024.csv"))

if (length(csv_files) == 0) {
  stop("No state CSV files found in: ", lead_2024_dir,
       "\nRun 04a and 04b before running 04c.")
}

cat(sprintf("Found %d state CSV files.\n", length(csv_files)))

# --- Read all files ---
state_dfs <- map(csv_files, function(f) {
  read.csv(f, stringsAsFactors = FALSE) %>%
    as_tibble() %>%
    clean_names()
})

# --- Validate schema consistency ---
col_sets      <- map(state_dfs, names)
reference_cols <- col_sets[[1]]
ref_file      <- basename(csv_files[[1]])

mismatches <- map2(col_sets, csv_files, function(cols, f) {
  if (!identical(cols, reference_cols)) {
    tibble(
      file    = basename(f),
      extra   = paste(setdiff(cols, reference_cols), collapse = ", "),
      missing = paste(setdiff(reference_cols, cols), collapse = ", ")
    )
  } else {
    NULL
  }
})

mismatch_df <- bind_rows(compact(mismatches))

if (nrow(mismatch_df) > 0) {
  cat("ERROR: Column set mismatch vs. reference file:", ref_file, "\n\n")
  print(mismatch_df, n = Inf)
  stop("Aborting — all state CSVs must have identical columns before consolidation.")
}

cat(sprintf("Schema validated: all %d files share %d columns.\n",
            length(csv_files), length(reference_cols)))

# --- Bind into national frame ---
cat("Binding rows...\n")
lead_national <- bind_rows(state_dfs)

# --- Per-state row count log ---
row_counts <- lead_national %>%
  count(state, name = "n_rows") %>%
  arrange(state)

cat("\nPer-state row counts:\n")
print(row_counts, n = Inf)

# --- Write parquet ---
cat(sprintf("\nWriting parquet: %s\n", out_path))
write_parquet(lead_national, out_path, compression = "snappy")

file_size_mb <- file.info(out_path)$size / 1024^2

cat(sprintf(
  "\nParquet written successfully.\n  Rows:    %s\n  Columns: %d\n  Size:    %.1f MB\n",
  format(nrow(lead_national), big.mark = ","),
  ncol(lead_national),
  file_size_mb
))
