# Walking distance from sample points to the nearest park, routed with ghroute (GraphHopper).

N_CANDIDATES <- 5    # parks routed per origin (nearest by straight line)
SEARCH_M <- 2500     # only parks within this straight-line distance are candidates

# For each origin, pick candidate parks and the destination point on each park's edge.
park_candidates <- function(origins, parks) {
  idx <- sf::st_is_within_distance(origins, parks, dist = SEARCH_M)
  rows <- lapply(seq_len(nrow(origins)), function(i) {
    cand <- idx[[i]]
    if (!length(cand)) cand <- sf::st_nearest_feature(origins[i, ], parks)
    d <- as.numeric(sf::st_distance(origins[i, ], parks[cand, ]))
    keep <- cand[order(d)][seq_len(min(N_CANDIDATES, length(cand)))]
    d <- sort(d)[seq_len(length(keep))]
    # nearest point on each park (the origin itself if it is inside the park)
    seg <- sf::st_nearest_points(sf::st_geometry(origins)[i], sf::st_geometry(parks)[keep])
    dest <- sf::st_cast(seg, "POINT")[c(FALSE, TRUE)]
    data.frame(origin = i, park_row = keep, straight_m = d,
               dest_x = sf::st_coordinates(dest)[, 1], dest_y = sf::st_coordinates(dest)[, 2])
  })
  do.call(rbind, rows)
}

# Route every origin -> candidate pair; return the best route per origin as sf (EPSG:4326).
nearest_park_walk <- function(origins, parks, threads = 4L) {
  cand <- park_candidates(origins, parks)
  o_ll <- sf::st_coordinates(sf::st_transform(origins, 4326))
  d_ll <- sf::st_coordinates(sf::st_transform(
    sf::st_as_sf(cand, coords = c("dest_x", "dest_y"), crs = METRIC_CRS), 4326))
  m <- cbind(o_ll[cand$origin, 2], o_ll[cand$origin, 1], d_ll[, 2], d_ll[, 1])
  cand$dest_lon <- d_ll[, 1]
  cand$dest_lat <- d_ll[, 2]

  r <- route_batch(m, threads)
  cand$walk_m <- r$dist
  cand$walk_s <- r$time
  # a point already inside a park walks 0 m
  inside <- cand$straight_m == 0
  cand$walk_m[inside] <- 0
  cand$walk_s[inside] <- 0

  ok <- !is.na(cand$walk_m)
  cand <- cand[ok, ]
  paths <- r$paths[ok]
  ord <- order(cand$origin, cand$walk_m)
  best_i <- ord[!duplicated(cand$origin[ord])]
  best <- cand[best_i, ]
  # GraphHopper's path starts and ends where the points snap onto the path network, so
  # add short connectors from the sample point and to the park edge for display.
  geoms <- lapply(best_i, function(j) {
    o <- unname(o_ll[cand$origin[j], 1:2])
    p <- paths[[j]]
    if (is.null(p) || nrow(p) < 2 || cand$straight_m[j] == 0) {
      sf::st_linestring(rbind(o, o))
    } else {
      sf::st_linestring(rbind(o, unname(p[, c("lon", "lat")]), c(cand$dest_lon[j], cand$dest_lat[j])))
    }
  })
  sf::st_sf(
    origin = best$origin,
    park_id = parks$park_id[best$park_row],
    park_name = parks$name[best$park_row],
    straight_m = best$straight_m,
    walk_m = best$walk_m,
    walk_s = best$walk_s,
    geometry = sf::st_sfc(geoms, crs = 4326)
  )
}

# Route a 4-column matrix (lat1, lon1, lat2, lon2). Returns dist (m), time (s) and one
# lat/lon path matrix per row; failed routes get NA and NULL.
#
# This calls the GHRouter Java object directly instead of ghroute::route(): route()
# collects all points with getAllPoints(), which throws as soon as any route in the
# batch fails ("Connection between locations not found"), losing the whole batch.
route_batch <- function(m, threads = 4L, profile = "foot") {
  router <- ghroute:::gh$router
  storage.mode(m) <- "double"
  ok <- rJava::.jcall(router, "[Z", "routeMatrixParallel", m, profile, TRUE, as.integer(threads))
  # getDistances()/getTimes() also throw on failed routes, so read each successful one
  dist <- rep(NA_real_, nrow(m))
  time <- rep(NA_real_, nrow(m))
  paths <- vector("list", nrow(m))
  for (i in which(ok)) {
    rp <- rJava::.jcall(router, "Lcom/graphhopper/ResponsePath;", "getBestPath", as.integer(i - 1L))
    if (rJava::is.jnull(rp)) next
    dist[i] <- rJava::.jcall(rp, "D", "getDistance")
    time[i] <- rJava::.jcall(rp, "J", "getTime") / 1000 # ms -> s
    p <- rJava::.jcall(router, "[D", "getPoints", as.integer(i - 1L))
    paths[[i]] <- matrix(p, ncol = 2, dimnames = list(NULL, c("lat", "lon")))
  }
  list(dist = dist, time = time, paths = paths)
}
