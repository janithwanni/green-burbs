# Rebuild all data, in order. Run from the project root:
#   Rscript data-raw/run_all.R
# [env] settings in R/config.R can be set for the run, e.g.
#   GB_ALWAYS_USE_FRONTAGE=1 Rscript data-raw/run_all.R
for (s in c("01_homes.R", "02_osm.R", "03_tree_cover.R", "04_park_walk.R", "05_combine.R")) {
  message("\n==== ", s, " ====")
  status <- system2(file.path(R.home("bin"), "Rscript"), file.path("data-raw", s))
  if (status != 0) stop(s, " failed")
}
