# OSM extract -> parks, and the GraphHopper walking graph.
source("data-raw/_setup.R")

pbf <- "cache/Melbourne.osm.pbf"
if (!file.exists(pbf)) {
  options(timeout = 1800)
  download.file("https://download.bbbike.org/osm/bbbike/Melbourne/Melbourne.osm.pbf",
                pbf, mode = "wb")
}

# The extract must cover every suburb, or routes near the edge will fail.
suburbs <- readRDS("data/suburbs.rds")
osm_bbox <- sf::st_bbox(sf::st_read(pbf, layer = "points", quiet = TRUE,
                                    query = "SELECT osm_id FROM points"))
sub_bbox <- sf::st_bbox(sf::st_transform(suburbs, 4326))
covered <- sub_bbox[["xmin"]] >= osm_bbox[["xmin"]] && sub_bbox[["xmax"]] <= osm_bbox[["xmax"]] &&
  sub_bbox[["ymin"]] >= osm_bbox[["ymin"]] && sub_bbox[["ymax"]] <= osm_bbox[["ymax"]]
if (!covered) warning("OSM extract does not fully cover the suburbs: ",
                      paste(round(osm_bbox, 3), collapse = ", "))

parks <- read_osm_parks(pbf)
message(nrow(parks), " parks of at least ", MIN_PARK_M2, " m2")
saveRDS(parks, "data/parks.rds")

# Build (or load) the routing graph once
options(java.parameters = "-Xmx6g")
library(ghroute)
router(pbf, "cache/gh-melbourne", profiles = "foot")
print(gh.profiles())
