# On-demand routing for the app: when a home is clicked, walk from it to every 1 ha+
# green space entrance nearby on the same walking network the pipeline used, to show
# which green spaces were compared and the walks to the closest ones.
#
# This file is sourced by app.R as well as the pipeline, so it uses only igraph and sf
# (no Java, no settings from R/config.R).

# The walking network in the compact form saved for the app: node coordinates (METRIC_CRS)
# in whole decimetres, segment lengths in whole centimetres, as integers.
app_network <- function(net, crs = METRIC_CRS) {
  list(x = as.integer(round(net$nodes$x * 10)), y = as.integer(round(net$nodes$y * 10)),
       from = net$edges$from, to = net$edges$to, len = as.integer(round(net$edges$len_m * 100)),
       crs = crs)
}

# Read it back in metres.
read_app_network <- function(path) {
  n <- readRDS(path)
  n$x <- n$x / 10; n$y <- n$y / 10; n$len <- n$len / 100
  n
}

# Undirected igraph of the network, weighted by segment length.
walk_graph <- function(anet) {
  g <- igraph::make_graph(as.vector(rbind(anet$from, anet$to)), n = length(anet$x), directed = FALSE)
  igraph::E(g)$weight <- anet$len
  g
}

# Point on segment `seg` at position t (0 at its `from` node).
seg_point <- function(anet, seg, t) {
  a <- anet$from[seg]; b <- anet$to[seg]
  cbind(anet$x[a] + t * (anet$x[b] - anet$x[a]), anet$y[a] + t * (anet$y[b] - anet$y[a]))
}

# Walks from one home to every entrance whose network point lies within `radius_m` (a
# square around the home), using only the network inside that square.
#   home: list(seg, t, x, y); ents: data.frame with entrance_id, park_id, type, seg, t,
#   snap_m, x, y (METRIC_CRS).
# Returns list(walks = one row per entrance reached, ordered by walk_m, and a function
# path(entrance_id) giving the walk as a coordinate matrix from the home's network point
# to the entrance's).
home_walks <- function(g, anet, home, ents, radius_m) {
  keep <- which(abs(anet$x - home$x) <= radius_m & abs(anet$y - home$y) <= radius_m)
  keep <- sort(unique(c(keep, anet$from[home$seg], anet$to[home$seg])))
  map <- integer(length(anet$x)); map[keep] <- seq_along(keep)
  sub <- igraph::induced_subgraph(g, keep, impl = "create_from_scratch")
  ok <- map[anet$from[ents$seg]] > 0 & map[anet$to[ents$seg]] > 0
  ents <- ents[ok, , drop = FALSE]
  n <- length(keep); m <- nrow(ents)
  hv <- n + 1; ev <- n + 1 + seq_len(m)
  hl <- anet$len[home$seg]; el <- anet$len[ents$seg]
  new <- rbind(
    cbind(hv, map[anet$from[home$seg]], home$t * hl),
    cbind(hv, map[anet$to[home$seg]], (1 - home$t) * hl),
    cbind(ev, map[anet$from[ents$seg]], ents$t * el + ents$snap_m),
    cbind(ev, map[anet$to[ents$seg]], (1 - ents$t) * el + ents$snap_m)
  )
  same <- which(ents$seg == home$seg)   # an entrance on the home's own segment
  if (length(same)) new <- rbind(new, cbind(hv, ev[same], abs(ents$t[same] - home$t) * hl + ents$snap_m[same]))
  sub <- igraph::add_vertices(sub, 1 + m)
  sub <- igraph::add_edges(sub, as.vector(t(new[, 1:2])), weight = new[, 3])
  d <- igraph::distances(sub, v = hv, to = ev, algorithm = "dijkstra")[1, ]
  walks <- ents
  walks$walk_m <- d
  walks$straight_m <- sqrt((ents$x - home$x)^2 + (ents$y - home$y)^2)
  walks <- walks[is.finite(walks$walk_m), , drop = FALSE]
  walks <- walks[order(walks$walk_m, walks$straight_m), , drop = FALSE]
  home_pt <- seg_point(anet, home$seg, home$t)
  path <- function(entrance_id) {
    j <- match(entrance_id, ents$entrance_id)
    vp <- as.integer(igraph::shortest_paths(sub, from = hv, to = ev[j], output = "vpath")$vpath[[1]])
    mid <- vp[vp <= n]
    rbind(home_pt, cbind(anet$x[keep[mid]], anet$y[keep[mid]]), seg_point(anet, ents$seg[j], ents$t[j]))
  }
  list(walks = walks, path = path, home_pt = home_pt)
}

# The choices behind a home's walk: the best entrance of each green space reached, ranked
# by walk, and the walks to the `n_routes` closest drawn as lines (EPSG:4326), with the
# off-network legs at each end.
home_choices <- function(g, anet, home, ents, radius_m, n_choices = 8, n_routes = 3) {
  hw <- home_walks(g, anet, home, ents, radius_m)
  w <- hw$walks
  n_ent <- table(w$park_id)
  best <- w[!duplicated(w$park_id), , drop = FALSE]
  best$n_park_entrances_routed <- as.integer(n_ent[best$park_id])
  best$rank <- seq_len(nrow(best))
  choices <- head(best, n_choices)
  r <- head(choices, n_routes)
  lines <- lapply(r$entrance_id, function(e) sf::st_linestring(hw$path(e)))
  conn <- lapply(seq_len(nrow(r)), function(i) {
    p <- hw$path(r$entrance_id[i])
    sf::st_multilinestring(list(rbind(c(home$x, home$y), p[1, ]),
                                rbind(p[nrow(p), ], c(r$x[i], r$y[i]))))
  })
  routes <- sf::st_sf(r, geometry = sf::st_sfc(lines, crs = anet$crs))
  routes$connectors <- sf::st_sfc(conn, crs = anet$crs)
  list(choices = choices, n_entrances = nrow(w), n_parks = nrow(best),
       routes = routes)
}
