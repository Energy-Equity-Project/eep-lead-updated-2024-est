# 01_collect_pums.R
# =================
# Downloads 2020-2024 ACS 5-year PUMS household files from the Census FTP.
# Saves state-level household CSV files to Data/us_census/pums/2024_5yr/.
#
# This script is a duplicate of:
#   eep-pipeline-core/collectors/pums_collector.R
# Maintained here so the public research repo is self-contained.
#
# Output: ../../../Data/us_census/pums/2024_5yr/psam_h[state].csv (52 files)
#
# Requirements:
#   - curl must be available (standard on macOS/Linux)
#   - ~5-10 GB disk space
#
# External users: update output_dir to match your local setup.

library(tidyverse)

# --- Configuration ---
output_dir <- "../../../Data/us_census/pums/2024_5yr"
ftp_base   <- "https://www2.census.gov/programs-surveys/acs/data/pums/2024/5-Year"

# 50 states + DC + PR
states <- c(
  "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl",
  "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me",
  "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh",
  "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri",
  "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi",
  "wy", "pr"
)

dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)

# Download and unzip one state's household PUMS file
pums_download_state <- function(state_abbr, output_dir, ftp_base) {
  zip_name <- paste0("csv_h", state_abbr, ".zip")
  csv_name <- paste0("psam_h", state_abbr, ".csv")
  dest_zip <- file.path(output_dir, zip_name)
  dest_csv <- file.path(output_dir, csv_name)

  if (file.exists(dest_csv)) {
    cat(sprintf("  SKIP %-4s — %s already exists\n", state_abbr, csv_name))
    return(invisible(dest_csv))
  }

  url <- paste0(ftp_base, "/", zip_name)
  cat(sprintf("  %-4s  Downloading %s ...", state_abbr, zip_name))

  result <- tryCatch({
    download.file(url, dest_zip, quiet = TRUE, method = "curl")
    unzip(dest_zip, exdir = output_dir, overwrite = TRUE)
    file.remove(dest_zip)
    file_size_mb <- round(file.size(dest_csv) / 1e6, 1)
    cat(sprintf(" done (%.1f MB)\n", file_size_mb))
    "success"
  }, error = function(e) {
    cat(sprintf(" FAILED: %s\n", e$message))
    if (file.exists(dest_zip)) file.remove(dest_zip)
    "failed"
  })

  invisible(result)
}

cat(sprintf(
  "Downloading 2020-2024 ACS 5-year PUMS household files (%d states)...\n",
  length(states)
))
cat(sprintf("Output: %s\n\n", output_dir))

results <- map_chr(states, ~ pums_download_state(.x, output_dir, ftp_base))

n_failed <- sum(results == "failed")
cat(sprintf("\n=== Download Complete ===\n  Downloaded: %d  |  Failed: %d\n",
            sum(results == "success"), n_failed))

if (n_failed > 0) {
  cat(sprintf("WARNING: %d states failed. Re-run to retry.\n", n_failed))
}
