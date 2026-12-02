# Sourced by every data-raw script. Run scripts from the project root.
suppressPackageStartupMessages({
  library(sf)
  library(dplyr)
})
sf_use_s2(FALSE)
for (f in list.files("R", full.names = TRUE)) source(f)
dir.create("data", showWarnings = FALSE)
dir.create("cache", showWarnings = FALSE)
