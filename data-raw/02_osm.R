# OSM extract -> green spaces, their entrances, and the walking network.
source("data-raw/_setup.R")

pbf <- cache_path(basename(RG$osm_url))
if (!file.exists(pbf)) {
  options(timeout = 1800)
  download.file(RG$osm_url, pbf, mode = "wb")
}

# The extract must cover every suburb, or routes near the edge will fail.
suburbs <- readRDS(data_path("suburbs.rds"))
osm_bbox <- sf::st_bbox(sf::st_read(pbf, query = "SELECT osm_id FROM points", quiet = TRUE))
sub_bbox <- sf::st_bbox(sf::st_transform(suburbs, 4326))
covered <- sub_bbox[["xmin"]] >= osm_bbox[["xmin"]] && sub_bbox[["xmax"]] <= osm_bbox[["xmax"]] &&
  sub_bbox[["ymin"]] >= osm_bbox[["ymin"]] && sub_bbox[["ymax"]] <= osm_bbox[["ymax"]]
if (!covered) warning("OSM extract does not fully cover the suburbs: ",
                      paste(round(osm_bbox, 3), collapse = ", "))

parks <- read_osm_parks(pbf)
message(nrow(parks), " parks of at least ", MIN_PARK_M2, " m2 (", sum(parks$is_1ha), " of 1 ha or more)")
saveRDS(parks, data_path("parks.rds"))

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
saveRDS(entrances, data_path("entrances.rds"))

# The walking network: OSM ways people can walk on, split into straight segments
# (R/network.R). It extends NETWORK_BUFFER_M beyond the suburbs so walks can leave them.
area <- sf::st_buffer(sf::st_as_sfc(sf::st_bbox(suburbs)), NETWORK_BUFFER_M)
lines <- read_walk_lines(pbf, sf::st_bbox(area), ROUTE_HIGHWAYS)
net <- build_walk_network(lines)
message(sprintf("Walking network: %s ways, %s segments, %s nodes, %.0f km (dropped %s nodes in pieces under %d nodes)",
                format(nrow(lines), big.mark = ","), format(nrow(net$edges), big.mark = ","),
                format(nrow(net$nodes), big.mark = ","), sum(net$edges$len_m) / 1000,
                format(net$dropped_nodes, big.mark = ","), MIN_NETWORK_NODES))
saveRDS(list(net = net, lines = lines), cache_path("walk_network.rds"))
