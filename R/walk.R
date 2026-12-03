# GraphHopper (ghroute) routing, used only to check the walks found on the walking
# network (data-raw/04_park_walk.R). Earlier builds routed every home with GraphHopper;
# docs/METHODS.md (section 4) explains why that changed.

# Route a 4-column matrix (lat1, lon1, lat2, lon2) in chunks of `chunk` routes.
# Returns dist (m) and time (s), NA for failed routes, and, if `paths`, one lat/lon matrix
# per row (NULL for failed routes).
#
# This calls the GHRouter Java object directly instead of ghroute::route(): route()
# collects all points with getAllPoints(), which throws as soon as any route in the
# batch fails ("Connection between locations not found"), losing the whole batch.
route_batch <- function(m, threads = 4, paths = FALSE, profile = "foot",
                        chunk = 50000) {
  router <- ghroute:::gh$router
  storage.mode(m) <- "double"
  n <- nrow(m)
  dist <- rep(NA_real_, n)
  time <- rep(NA_real_, n)
  pts <- if (paths) vector("list", n) else NULL
  for (rows in split(seq_len(n), ceiling(seq_len(n) / chunk))) {
    ok <- rJava::.jcall(router, "[Z", "routeMatrixParallel", m[rows, , drop = FALSE], profile,
                        TRUE, as.integer(threads))
    if (all(ok)) {
      # fast path: getDistances()/getTimes() only work when every route succeeded
      dist[rows] <- rJava::.jcall(router, "[D", "getDistances")
      time[rows] <- rJava::.jcall(router, "[D", "getTimes") / 1000
    } else {
      for (j in which(ok)) {
        rp <- rJava::.jcall(router, "Lcom/graphhopper/ResponsePath;", "getBestPath", as.integer(j - 1L))
        if (rJava::is.jnull(rp)) next
        dist[rows[j]] <- rJava::.jcall(rp, "D", "getDistance")
        time[rows[j]] <- rJava::.jcall(rp, "J", "getTime") / 1000 # ms -> s
      }
    }
    if (paths) for (j in which(ok)) {
      p <- rJava::.jcall(router, "[D", "getPoints", as.integer(j - 1L))
      pts[[rows[j]]] <- matrix(p, ncol = 2, dimnames = list(NULL, c("lat", "lon")))
    }
  }
  list(dist = dist, time = time, paths = pts)
}

# Metres between lon/lat pairs (equirectangular; fine for the short gaps measured here).
lonlat_dist <- function(lon1, lat1, lon2, lat2) {
  k <- cos((lat1 + lat2) / 2 * pi / 180)
  6371008.8 * pi / 180 * sqrt(((lon2 - lon1) * k)^2 + (lat2 - lat1)^2)
}
