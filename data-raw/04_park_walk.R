# Walking distance from each home to the nearest entrance of a public green space of at
# least 1 ha (the "300" in 3-30-300), routed with ghroute. See docs/METHODS.md.
options(java.parameters = "-Xmx6g")
source("data-raw/_setup.R")
library(ghroute)

points <- readRDS("data/points.rds")
parks <- readRDS("data/parks.rds")
entrances <- readRDS("data/entrances.rds")

router("cache/Melbourne.osm.pbf", "cache/gh-melbourne", profiles = "foot")

green_1ha <- parks[parks$is_1ha, ]
t0 <- Sys.time()
w <- walk_to_entrances(points, green_1ha, entrances)
message(sprintf("Routed %d home -> entrance pairs in %.1f min", nrow(w$cand),
                as.numeric(difftime(Sys.time(), t0, units = "mins"))))
walk <- w$homes
walk$suburb_id <- points$suburb_id
walk$park_name <- green_1ha$name[match(walk$park_id, green_1ha$park_id)]

choices <- walk_choices(w$cand)
choices$park_name <- green_1ha$name[match(choices$park_id, green_1ha$park_id)]
routes <- walk_paths(choices[choices$rank <= APP_ROUTES_PER_HOME, ], points, entrances)

# ---- Checks ---------------------------------------------------------------------------
chosen <- routes[routes$rank == 1, ]
walk$end_gap_m <- chosen$end_gap_m[match(walk$home_id, chosen$home_id)]
nearest_straight <- choices[order(choices$home_id, choices$straight_m), ]
nearest_straight <- nearest_straight[!duplicated(nearest_straight$home_id), ]
checks <- list(
  homes = nrow(walk),
  routed = sum(!is.na(walk$walk_m)),
  inside_park = sum(walk$inside_park),
  pairs_routed = nrow(w$cand),
  median_entrances_per_home = median(walk$n_entrances_routed[!walk$inside_park]),
  median_parks_per_home = median(walk$n_parks_routed[!walk$inside_park]),
  exact = mean(walk$exact[!is.na(walk$walk_m)]),
  by_radius = table(walk$search_radius_m),
  chosen_type = table(walk$entrance_type),
  end_gap_q = stats::quantile(walk$end_gap_m, c(.5, .9, .99, 1), na.rm = TRUE),
  end_gap_over_warn = sum(walk$end_gap_m > SNAP_WARN_M, na.rm = TRUE),
  home_snap_q = stats::quantile(walk$home_snap_m, c(.5, .9, .99, 1), na.rm = TRUE),
  # homes whose walk-nearest green space is not the straight-line nearest one
  routing_changed_park = mean(nearest_straight$park_id !=
                                walk$park_id[match(nearest_straight$home_id, walk$home_id)])
)
str(checks)
attr(walk, "settings") <- pipeline_settings()[c("PARK_M", "SEARCH_RADII_M", "SNAP_WARN_M")]
attr(walk, "checks") <- checks

saveRDS(walk, "data/walk_homes.rds")
saveRDS(choices, "data/walk_choices.rds")
saveRDS(routes, "data/walk_routes.rds")
saveRDS(w$cand, "cache/walk_candidates.rds") # every routed pair; large, so not kept in data/
