# Walking distance from each home to the nearest entrance of a public green space of at
# least 1 ha (the "300" in 3-30-300). One shortest-path search over the walking network,
# started from every entrance at once (R/network.R). See docs/METHODS.md (section 4).
source("data-raw/_setup.R")

points <- readRDS(cache_path("points.rds"))
parks <- readRDS(data_path("parks.rds"))
entrances <- readRDS(data_path("entrances.rds"))
nw <- readRDS(cache_path("walk_network.rds"))
net <- nw$net
lines <- nw$lines

green_1ha <- parks[parks$is_1ha, ]
t0 <- Sys.time()

# Where each home and entrance joins the network
es <- snap_to_network(entrances, net, lines)
hs <- snap_to_network(points, net, lines)
# One search from every entrance gives every home its nearest entrance
w <- nearest_target_walk(net, hs, es)

# A home inside a 1 ha+ green space is already there: 0 m.
inside_hit <- sf::st_intersects(points, green_1ha)
inside <- lengths(inside_hit) > 0
inside_park <- rep(NA_character_, nrow(points))
inside_park[inside] <- green_1ha$park_id[vapply(inside_hit[inside], `[`, integer(1), 1)]

ent_xy <- sf::st_coordinates(entrances)
pt_xy <- sf::st_coordinates(points)
walk <- data.frame(
  point_id = points$point_id,
  suburb_id = points$suburb_id,
  inside_park = inside,
  park_id = ifelse(inside, inside_park, entrances$park_id[w$target]),
  entrance_id = ifelse(inside, NA_character_, entrances$entrance_id[w$target]),
  entrance_type = ifelse(inside, "inside", entrances$type[w$target]),
  walk_m = ifelse(inside, 0, w$walk_m),
  straight_m = ifelse(inside, 0, sqrt((pt_xy[, 1] - ent_xy[w$target, 1])^2 + (pt_xy[, 2] - ent_xy[w$target, 2])^2)),
  home_snap_m = hs$snap_m,
  entrance_snap_m = ifelse(inside, NA_real_, es$snap_m[w$target]),
  seg = hs$seg, t = hs$t   # where the home joins the network; the app routes from here
)
walk$walk_s <- walk$walk_m / (WALK_KMH / 3.6)
walk$park_name <- green_1ha$name[match(walk$park_id, green_1ha$park_id)]
message(sprintf("Walks for %s home points in %.1f min", format(nrow(walk), big.mark = ","),
                as.numeric(difftime(Sys.time(), t0, units = "mins"))))

# ---- Checks ---------------------------------------------------------------------------
n_homes <- points$n_homes
wmean <- function(x) sum(x * n_homes, na.rm = TRUE) / sum(n_homes[!is.na(x)])
nearest_straight <- entrances$park_id[sf::st_nearest_feature(points, entrances)]
checks <- list(
  points = nrow(walk),
  homes = sum(n_homes),
  routed = sum(!is.na(walk$walk_m)),
  inside_park = sum(walk$inside_park),
  chosen_type = table(walk$entrance_type),
  home_snap_q = stats::quantile(walk$home_snap_m, c(.5, .9, .99, 1), na.rm = TRUE),
  home_snap_over_warn = sum(walk$home_snap_m > SNAP_WARN_M, na.rm = TRUE),
  entrance_snap_q = stats::quantile(walk$entrance_snap_m, c(.5, .9, .99, 1), na.rm = TRUE),
  entrance_snap_over_warn = sum(walk$entrance_snap_m > SNAP_WARN_M, na.rm = TRUE),
  # homes whose walk-nearest green space is not the one with the straight-line nearest entrance
  routing_changed_park = wmean(!walk$inside_park & walk$park_id != nearest_straight),
  homes_within_300 = wmean(walk$walk_m <= PARK_M),
  network = c(nodes = nrow(net$nodes), segments = nrow(net$edges), km = sum(net$edges$len_m) / 1000)
)

# Compare with GraphHopper (the routing engine of earlier builds) on a random sample: route
# each sampled home to the entrance chosen here. GraphHopper can only make the walk
# longer if this search found the true shortest path on the same network.
if (GH_CHECK_HOMES > 0 && requireNamespace("ghroute", quietly = TRUE)) {
  options(java.parameters = "-Xmx6g")
  ghroute::router(cache_path(basename(RG$osm_url)), cache_path("gh"), profiles = "foot") # builds the graph if missing
  set.seed(1)
  s <- sample(which(!walk$inside_park & !is.na(walk$walk_m)), min(GH_CHECK_HOMES, sum(!walk$inside_park)))
  h_ll <- sf::st_coordinates(sf::st_transform(points[s, ], 4326))
  e_ll <- sf::st_coordinates(sf::st_transform(entrances[w$target[s], ], 4326))
  gh <- route_batch(cbind(h_ll[, 2], h_ll[, 1], e_ll[, 2], e_ll[, 1]), threads = 4)
  # GraphHopper doesn't count the entrance's own gap to the network; add it for a fair comparison
  gh_m <- gh$dist + es$snap_m[w$target[s]]
  d <- walk$walk_m[s] - gh_m
  checks$graphhopper <- list(
    homes = length(s),
    routed = sum(!is.na(gh_m)),
    diff_q = stats::quantile(abs(d), c(.5, .9, .99), na.rm = TRUE),
    within_10m = mean(abs(d) <= 10, na.rm = TRUE),
    same_300_result = mean((walk$walk_m[s] <= PARK_M) == (gh_m <= PARK_M), na.rm = TRUE)
  )
}
str(checks)
attr(walk, "settings") <- pipeline_settings()[c("PARK_M", "ROUTE_HIGHWAYS", "MIN_NETWORK_NODES", "WALK_KMH", "SNAP_WARN_M")]
attr(walk, "checks") <- checks
saveRDS(walk, cache_path("walk_homes.rds"))

# Entrances with where they join the network, and the network itself, for the app: it
# routes a clicked home on demand (no Java needed).
entrances$seg <- es$seg
entrances$t <- es$t
entrances$snap_m <- es$snap_m
saveRDS(entrances, data_path("entrances.rds"))
saveRDS(app_network(net), data_path("walk_network.rds"), compress = "xz")
