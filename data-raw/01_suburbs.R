# Inner/middle-ring Melbourne suburbs and their sample homes.
# The number of homes is set by the sampling controls in R/config.R
# (HOMES_PER_KM2, MIN_HOMES, MAX_HOMES), which can be overridden with GB_* env vars.
source("data-raw/_setup.R")

src <- "data-raw/localities.geojson"
if (!file.exists(src)) {
  file.copy("~/Documents/Web_projects/election-map/data/raw/localities.geojson", src)
}

suburbs <- read_suburbs(src)
points <- sample_suburb_points(suburbs)
attr(points, "settings") <- pipeline_settings()[c("MAX_CBD_KM", "HOMES_PER_KM2", "MIN_HOMES",
                                                  "MAX_HOMES", "SAMPLE_SEED")]

n <- table(points$suburb_id)
message(sprintf("%d suburbs, %d sample homes (%g per km², %g to %g per suburb; median %d)",
                nrow(suburbs), nrow(points), HOMES_PER_KM2, MIN_HOMES, MAX_HOMES, as.integer(median(n))))
saveRDS(suburbs, "data/suburbs.rds")
saveRDS(points, "data/points.rds")
