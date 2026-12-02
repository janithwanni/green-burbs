# Walking distance from each sample point to the nearest public green space of at least
# 1 ha (the "300" in 3-30-300), routed with ghroute.
options(java.parameters = "-Xmx6g")
source("data-raw/_setup.R")
library(ghroute)

suburbs <- readRDS("data/suburbs.rds")
points <- readRDS("data/points.rds")
parks <- readRDS("data/parks.rds")

router("cache/Melbourne.osm.pbf", "cache/gh-melbourne", profiles = "foot")

green_1ha <- parks[parks$is_1ha, ]
routes <- nearest_park_walk(points, green_1ha, threads = 4L)
routes$suburb_id <- points$suburb_id[routes$origin]
routes$pt <- points$pt[routes$origin]
message(nrow(routes), " of ", nrow(points), " points routed")

park_walk <- routes |>
  sf::st_drop_geometry() |>
  group_by(suburb_id) |>
  summarise(
    walk_median_m = median(walk_m),
    pct_within_300m = 100 * mean(walk_m <= PARK_M),
    nearest_park = park_name[which.min(walk_m)],
    n_routed = n()
  )

print(summary(park_walk$walk_median_m))
saveRDS(park_walk, "data/park_walk.rds")
saveRDS(routes[, c("suburb_id", "pt", "park_id", "park_name", "walk_m", "walk_s", "straight_m")],
        "data/park_routes.rds")
