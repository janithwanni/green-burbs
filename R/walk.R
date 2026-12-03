# Walking distance from each home to the nearest entrance of a 1 ha+ green space, routed
# with ghroute (GraphHopper, foot profile). Settings are in R/config.R; the method is
# described in docs/METHODS.md.
#
# Every home is routed to every entrance within the search radius, and the shortest walk
# wins. No straight-line shortcut chooses the park before routing.

# Route a 4-column matrix (lat1, lon1, lat2, lon2) in chunks of ROUTE_CHUNK.
# Returns dist (m) and time (s), NA for failed routes, and, if `paths`, one lat/lon matrix
# per row (NULL for failed routes).
#
# This calls the GHRouter Java object directly instead of ghroute::route(): route()
# collects all points with getAllPoints(), which throws as soon as any route in the
# batch fails ("Connection between locations not found"), losing the whole batch.
route_batch <- function(m, threads = ROUTE_THREADS, paths = FALSE, profile = "foot",
                        chunk = ROUTE_CHUNK) {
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

# Walk from every home to every 1 ha+ green space entrance within the search radius.
#   homes, parks, entrances: sf in METRIC_CRS. entrances need entrance_id, park_id, type.
# Returns a list:
#   homes: one row per home with the chosen walk and how it was chosen
#   cand:  every routed home -> entrance pair
walk_to_entrances <- function(homes, parks, entrances, threads = ROUTE_THREADS) {
  h_xy <- sf::st_coordinates(homes)[, 1:2]
  e_xy <- sf::st_coordinates(entrances)[, 1:2]
  h_ll <- sf::st_coordinates(sf::st_transform(homes, 4326))[, 1:2]
  e_ll <- sf::st_coordinates(sf::st_transform(entrances, 4326))[, 1:2]
  n <- nrow(homes)

  # A home inside a 1 ha+ green space is already there: 0 m, nothing to route.
  inside_hit <- sf::st_intersects(homes, parks)
  inside <- lengths(inside_hit) > 0
  inside_park <- rep(NA_character_, n)
  inside_park[inside] <- parks$park_id[vapply(inside_hit[inside], `[`, integer(1), 1)]

  # Where each home joins the walking network. GraphHopper starts every walk from this
  # snapped point, so the gap feeds the search-radius check below. Found by routing each
  # home to its nearest entrance.
  nn <- sf::st_nearest_feature(homes, entrances)
  snap <- route_batch(cbind(h_ll[, 2], h_ll[, 1], e_ll[nn, 2], e_ll[nn, 1]), threads, paths = TRUE)
  home_snap_m <- vapply(seq_len(n), function(i) {
    p <- snap$paths[[i]]
    if (is.null(p)) NA_real_ else lonlat_dist(h_ll[i, 1], h_ll[i, 2], p[1, "lon"], p[1, "lat"])
  }, numeric(1))
  gap <- ifelse(is.na(home_snap_m), 0, home_snap_m)

  cand <- list()
  best_walk <- rep(Inf, n)
  radius <- rep(NA_real_, n)
  settled <- inside
  r_prev <- 0
  for (r in SEARCH_RADII_M) {
    todo <- which(!settled)
    if (!length(todo)) break
    near <- within_dist(homes[todo, ], entrances, r) # defined in R/parks.R
    pr <- data.frame(home = rep(todo, lengths(near)), ent = unlist(near))
    pr$straight_m <- sqrt((h_xy[pr$home, 1] - e_xy[pr$ent, 1])^2 + (h_xy[pr$home, 2] - e_xy[pr$ent, 2])^2)
    pr <- pr[pr$straight_m > r_prev, ] # only the ring not routed in an earlier round
    message(sprintf("  radius %d m: %d homes, %d routes", r, length(todo), nrow(pr)))
    if (nrow(pr)) {
      rt <- route_batch(cbind(h_ll[pr$home, 2], h_ll[pr$home, 1], e_ll[pr$ent, 2], e_ll[pr$ent, 1]),
                        threads)
      pr$walk_m <- rt$dist
      pr$walk_s <- rt$time
      pr$radius_m <- r
      cand[[length(cand) + 1]] <- pr
      b <- tapply(pr$walk_m, pr$home, min, na.rm = TRUE)
      hb <- as.integer(names(b))
      best_walk[hb] <- pmin(best_walk[hb], suppressWarnings(as.numeric(b)), na.rm = TRUE)
    }
    radius[todo] <- r
    # A walk is never shorter than the straight line between its two snapped ends, so an
    # entrance further than r cannot beat a walk of r - (home's gap to the network) -
    # (the largest entrance gap, at most FRONTAGE_M).
    settled[todo] <- best_walk[todo] + gap[todo] + FRONTAGE_M <= r
    r_prev <- r
  }
  cand <- do.call(rbind, cand)
  cand <- cand[!is.na(cand$walk_m), ]

  # best entrance per home
  ord <- order(cand$home, cand$walk_m, cand$straight_m)
  best <- cand[ord[!duplicated(cand$home[ord])], ]
  bi <- match(seq_len(n), best$home)
  per_home <- function(f) tapply(f, factor(cand$home, levels = seq_len(n)), function(v) length(unique(v)))

  out <- data.frame(
    home_id = homes$home_id,
    inside_park = inside,
    park_id = ifelse(inside, inside_park, entrances$park_id[best$ent[bi]]),
    entrance_id = ifelse(inside, NA_character_, entrances$entrance_id[best$ent[bi]]),
    entrance_type = ifelse(inside, "inside", entrances$type[best$ent[bi]]),
    walk_m = ifelse(inside, 0, best$walk_m[bi]),
    walk_s = ifelse(inside, 0, best$walk_s[bi]),
    straight_m = ifelse(inside, 0, best$straight_m[bi]),
    n_entrances_routed = ifelse(inside, 0L, as.integer(per_home(cand$ent))),
    n_parks_routed = ifelse(inside, 0L, as.integer(per_home(entrances$park_id[cand$ent]))),
    search_radius_m = ifelse(inside, 0, radius),
    exact = settled,
    home_snap_m = home_snap_m
  )
  out$n_entrances_routed[is.na(out$n_entrances_routed)] <- 0L
  out$n_parks_routed[is.na(out$n_parks_routed)] <- 0L
  cand$home_id <- homes$home_id[cand$home]
  cand$entrance_id <- entrances$entrance_id[cand$ent]
  cand$park_id <- entrances$park_id[cand$ent]
  cand$entrance_type <- entrances$type[cand$ent]
  list(homes = out, cand = cand[, c("home_id", "park_id", "entrance_id", "entrance_type",
                                    "straight_m", "walk_m", "walk_s", "radius_m")])
}

# The choices made for each home: the best entrance of each green space routed, ranked by
# walk. Rank 1 is the walk that counts.
walk_choices <- function(cand, max_rank = APP_CHOICES_PER_HOME) {
  cand <- cand[order(cand$home_id, cand$park_id, cand$walk_m), ]
  n_ent <- stats::ave(cand$walk_m, cand$home_id, cand$park_id, FUN = length)
  cand$n_park_entrances_routed <- as.integer(n_ent)
  per_park <- cand[!duplicated(cand[, c("home_id", "park_id")]), ]
  per_park <- per_park[order(per_park$home_id, per_park$walk_m, per_park$straight_m), ]
  per_park$rank <- as.integer(stats::ave(per_park$walk_m, per_park$home_id, FUN = seq_along))
  per_park <- per_park[per_park$rank <= max_rank, ]
  # rank by straight line too, to show where routing changed the answer
  per_park$straight_rank <- as.integer(stats::ave(per_park$straight_m, per_park$home_id,
                                                  FUN = function(v) rank(v, ties.method = "first")))
  rownames(per_park) <- NULL
  per_park[, c("home_id", "rank", "park_id", "entrance_id", "entrance_type", "walk_m", "walk_s",
               "straight_m", "n_park_entrances_routed")]
}

# Route home -> chosen entrance again, this time keeping the path, for the walks drawn on
# the map. Returns sf (EPSG:4326) with the GraphHopper path, plus where each end snapped
# onto the network and how far that is from the home / entrance.
walk_paths <- function(choices, homes, entrances, threads = ROUTE_THREADS) {
  h <- match(choices$home_id, homes$home_id)
  e <- match(choices$entrance_id, entrances$entrance_id)
  h_ll <- sf::st_coordinates(sf::st_transform(homes, 4326))[h, 1:2, drop = FALSE]
  e_ll <- sf::st_coordinates(sf::st_transform(entrances, 4326))[e, 1:2, drop = FALSE]
  rt <- route_batch(cbind(h_ll[, 2], h_ll[, 1], e_ll[, 2], e_ll[, 1]), threads, paths = TRUE)
  geoms <- vector("list", nrow(choices))
  conn <- vector("list", nrow(choices))
  start_gap <- end_gap <- rep(NA_real_, nrow(choices))
  for (i in seq_along(geoms)) {
    p <- rt$paths[[i]]
    if (is.null(p) || nrow(p) < 2) {
      geoms[[i]] <- sf::st_linestring(rbind(h_ll[i, ], e_ll[i, ]))
      conn[[i]] <- sf::st_multilinestring()
      next
    }
    ll <- unname(p[, c("lon", "lat")])
    geoms[[i]] <- sf::st_linestring(ll)
    start_gap[i] <- lonlat_dist(h_ll[i, 1], h_ll[i, 2], ll[1, 1], ll[1, 2])
    end_gap[i] <- lonlat_dist(e_ll[i, 1], e_ll[i, 2], ll[nrow(ll), 1], ll[nrow(ll), 2])
    # off-network legs: home -> where it joins the network, network -> entrance
    conn[[i]] <- sf::st_multilinestring(list(rbind(unname(h_ll[i, ]), ll[1, ]),
                                             rbind(ll[nrow(ll), ], unname(e_ll[i, ]))))
  }
  out <- choices
  out$start_gap_m <- start_gap
  out$end_gap_m <- end_gap
  out$connectors <- sf::st_sfc(conn, crs = 4326)
  sf::st_sf(out, geometry = sf::st_sfc(geoms, crs = 4326))
}
