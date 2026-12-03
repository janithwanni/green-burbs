# Sourced by every data-raw script. Run scripts from the project root.
suppressPackageStartupMessages({
  library(sf)
  library(dplyr)
})
sf_use_s2(FALSE)
for (f in list.files("R", full.names = TRUE)) source(f)
dir.create(DATA_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(CACHE_DIR, recursive = TRUE, showWarnings = FALSE)
message("Region: ", RG$name, " (", REGION, ")")
