# Inner/middle-ring Melbourne suburbs and their sample points.
source("data-raw/_setup.R")

src <- "data-raw/localities.geojson"
if (!file.exists(src)) {
  file.copy("~/Documents/Web_projects/election-map/data/raw/localities.geojson", src)
}

suburbs <- read_suburbs(src, max_km = 25)
points <- sample_suburb_points(suburbs)

message(nrow(suburbs), " suburbs, ", nrow(points), " sample points")
saveRDS(suburbs, "data/suburbs.rds")
saveRDS(points, "data/points.rds")
