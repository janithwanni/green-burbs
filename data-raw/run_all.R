# Rebuild all data, in order. Run from the project root:
#   Rscript data-raw/run_all.R
# Sampling controls (and other [env] settings in R/config.R) can be set for the run, e.g.
#   GB_HOMES_PER_KM2=8 GB_MIN_HOMES=30 Rscript data-raw/run_all.R
for (s in c("01_suburbs.R", "02_osm.R", "03_tree_cover.R", "04_park_walk.R", "05_combine.R")) {
  message("\n==== ", s, " ====")
  status <- system2(file.path(R.home("bin"), "Rscript"), file.path("data-raw", s))
  if (status != 0) stop(s, " failed")
}
