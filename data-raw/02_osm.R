# OSM extract -> green spaces and their entrances, and the GraphHopper walking graph.
source("data-raw/_setup.R")

pbf <- "cache/Melbourne.osm.pbf"
if (!file.exists(pbf)) {
  options(timeout = 1800)
  download.file("https://download.bbbike.org/osm/bbbike/Melbourne/Melbourne.osm.pbf",
                pbf, mode = "wb")
}

# The extract must cover every suburb, or routes near the edge will fail.
suburbs <- readRDS("data/suburbs.rds")
osm_bbox <- sf::st_bbox(sf::st_read(pbf, query = "SELECT osm_id FROM points", quiet = TRUE))
sub_bbox <- sf::st_bbox(sf::st_transform(suburbs, 4326))
covered <- sub_bbox[["xmin"]] >= osm_bbox[["xmin"]] && sub_bbox[["xmax"]] <= osm_bbox[["xmax"]] &&
  sub_bbox[["ymin"]] >= osm_bbox[["ymin"]] && sub_bbox[["ymax"]] <= osm_bbox[["ymax"]]
if (!covered) warning("OSM extract does not fully cover the suburbs: ",
                      paste(round(osm_bbox, 3), collapse = ", "))

parks <- read_osm_parks(pbf)
message(nrow(parks), " parks of at least ", MIN_PARK_M2, " m2 (", sum(parks$is_1ha), " of 1 ha or more)")
saveRDS(parks, "data/parks.rds")

# Entrances of the 1 ha+ green spaces: the walks for the "300" rule end at these.
entrances <- park_entrances(parks[parks$is_1ha, ], pbf)
attr(entrances, "settings") <- pipeline_settings()[c(
  "MIN_PARK_M2", "GREEN_SPACE_M2", "PARK_MERGE_M", "ENTRANCE_NODE_M", "PATH_END_M",
  "FRONTAGE_M", "FRONTAGE_SPACING_M", "ENTRANCE_MERGE_M", "ALWAYS_USE_FRONTAGE")]
best_type <- tapply(match(entrances$type, c("gate", "path", "street", "edge")), entrances$park_id, min)
message(nrow(entrances), " entrances: ", paste(names(table(entrances$type)), table(entrances$type),
                                              sep = " ", collapse = ", "))
message("Parks by their best entrance type: ",
        paste(c("gate", "path", "street", "edge")[as.integer(names(table(best_type)))],
              table(best_type), collapse = ", "))
# Check: every entrance lies on (or within a few metres of) its park's outline
tol <- max(ENTRANCE_NODE_M, PATH_END_M)
if (any(entrances$dist_to_edge_m > tol + 0.01))
  warning(sum(entrances$dist_to_edge_m > tol + 0.01), " entrances are more than ", tol, " m from their park")
message(sprintf("Entrance distance to park edge: median %.1f m, max %.1f m",
                median(entrances$dist_to_edge_m), max(entrances$dist_to_edge_m)))
saveRDS(entrances, "data/entrances.rds")

# Build (or load) the routing graph once
options(java.parameters = "-Xmx6g")
library(ghroute)
router(pbf, "cache/gh-melbourne", profiles = "foot")
print(gh.profiles())
