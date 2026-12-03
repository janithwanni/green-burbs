# The walking network for the "300" rule, built from the same OSM ways the park entrances
# are found on (read_walk_lines() in R/parks.R), and searched with igraph.
# docs/METHODS.md (section 4) explains why this replaced per-home GraphHopper routing.
#
# The network is the OSM ways split at every vertex into straight segments. Ways that
# share an OSM node share a network node; ways that only cross (bridges, tunnels) don't.
# Walking ignores one-way tags, as GraphHopper's foot profile does.

# Segments and nodes of the walking network.
#   lines: sf LINESTRINGs in METRIC_CRS (from read_walk_lines()).
# Returns list(nodes = data.frame(x, y), edges = data.frame(from, to, len_m, way)), where
# `way` is the row of `lines` each segment came from.
build_walk_network <- function(lines) {
  co <- sf::st_coordinates(lines)
  n <- nrow(co)
  same <- co[-1, "L1"] == co[-n, "L1"]
  a <- co[-n, , drop = FALSE][same, ]
  b <- co[-1, , drop = FALSE][same, ]
  # nodes: identical coordinates (to the millimetre) are one node
  key_a <- paste(round(a[, 1], 3), round(a[, 2], 3))
  key_b <- paste(round(b[, 1], 3), round(b[, 2], 3))
  keys <- unique(c(key_a, key_b))
  from <- match(key_a, keys)
  to <- match(key_b, keys)
  xy <- rbind(a[, 1:2], b[, 1:2])[match(keys, c(key_a, key_b)), ]
  len <- sqrt((b[, 1] - a[, 1])^2 + (b[, 2] - a[, 2])^2)
  e <- data.frame(from = from, to = to, len_m = len, way = as.integer(a[, "L1"]))
  e <- e[e$from != e$to, ]
  # Drop pieces of network with fewer than MIN_NETWORK_NODES nodes that connect to nothing
  # else (a footpath fragment inside a car park, say), as GraphHopper does, so nothing
  # snaps onto them.
  g <- igraph::make_graph(t(as.matrix(e[, c("from", "to")])), n = length(keys), directed = FALSE)
  cmp <- igraph::components(g)
  big <- cmp$csize[cmp$membership] >= MIN_NETWORK_NODES
  e <- e[big[e$from], ]
  keep <- sort(unique(c(e$from, e$to)))
  renum <- integer(length(keys)); renum[keep] <- seq_along(keep)
  e$from <- renum[e$from]; e$to <- renum[e$to]
  rownames(e) <- NULL
  list(nodes = data.frame(x = xy[keep, 1], y = xy[keep, 2]), edges = e,
       dropped_nodes = sum(!big), components = sum(cmp$csize >= MIN_NETWORK_NODES))
}

# Snap points to the nearest point on the network, as GraphHopper does: the nearest way
# first (GEOS), then the nearest segment of that way.
#   pts: sf POINTs in METRIC_CRS; net: from build_walk_network(); lines: the same lines.
# Returns, per point: the segment (row of net$edges), t (0 at its `from` node, 1 at `to`),
# the snapped x, y, and snap_m (straight-line distance from the point to the network).
snap_to_network <- function(pts, net, lines, chunk = 50000) {
  p <- sf::st_coordinates(pts)[, 1:2, drop = FALSE]
  e <- net$edges
  ways <- sort(unique(e$way))                      # ways left after dropping fragments
  way <- ways[sf::st_nearest_feature(pts, lines[ways, ])]
  seg_by_way <- split(seq_len(nrow(e)), e$way)
  out <- vector("list", ceiling(nrow(p) / chunk))
  for (k in seq_along(out)) {
    i <- ((k - 1) * chunk + 1):min(k * chunk, nrow(p))
    segs <- seg_by_way[as.character(way[i])]
    pi <- rep(i, lengths(segs))
    s <- unlist(segs, use.names = FALSE)
    ax <- net$nodes$x[e$from[s]]; ay <- net$nodes$y[e$from[s]]
    bx <- net$nodes$x[e$to[s]]; by <- net$nodes$y[e$to[s]]
    dx <- bx - ax; dy <- by - ay
    t <- pmin(pmax(((p[pi, 1] - ax) * dx + (p[pi, 2] - ay) * dy) / (dx^2 + dy^2), 0), 1)
    sx <- ax + t * dx; sy <- ay + t * dy
    d <- sqrt((p[pi, 1] - sx)^2 + (p[pi, 2] - sy)^2)
    o <- order(pi, d)
    first <- o[!duplicated(pi[o])]
    out[[k]] <- data.frame(seg = s[first], t = t[first], x = sx[first], y = sy[first], snap_m = d[first])
  }
  do.call(rbind, out)
}

# Directed igraph of the network (each segment both ways) plus a source node joined to
# every target. Distances from the source are then the walk to the nearest target, and the
# shortest-path tree says which target that is. The walk includes the target's own gap to
# the network (snap_m): 0 for gates and paths, at most FRONTAGE_M for street frontage, and
# the walk across open ground for edge points of parks no path reaches.
#   targets: snapped targets (from snap_to_network()).
# Node numbering: 1..n network nodes, n + j the j-th target, n + m + 1 the source.
target_graph <- function(net, targets) {
  n <- nrow(net$nodes); m <- nrow(targets)
  e <- net$edges
  te <- e[targets$seg, ]
  src <- n + m + 1
  el <- rbind(
    cbind(e$from, e$to, e$len_m), cbind(e$to, e$from, e$len_m),
    cbind(src, n + seq_len(m), 0),
    cbind(n + seq_len(m), te$from, targets$t * te$len_m + targets$snap_m),
    cbind(n + seq_len(m), te$to, (1 - targets$t) * te$len_m + targets$snap_m)
  )
  g <- igraph::make_graph(t(el[, 1:2]), n = src, directed = TRUE)
  igraph::E(g)$weight <- el[, 3]
  list(g = g, n = n, m = m, src = src)
}

# Predecessor of each vertex in the shortest-path tree, from the distances: an edge u -> v
# is on the tree when dist[u] + weight = dist[v]. (igraph::shortest_paths() can return
# predecessors, but stops its search early unless every vertex is a destination, and then
# builds every path.) NA for the source and for vertices it can't reach.
# Zero-length steps are only taken out of the source and target nodes (above n), so the
# tree can't loop.
shortest_path_tree <- function(g, dist, n, tol = 1e-6) {
  el <- igraph::as_edgelist(g, names = FALSE)
  w <- igraph::E(g)$weight
  on <- is.finite(dist[el[, 1]]) & abs(dist[el[, 1]] + w - dist[el[, 2]]) <= tol * pmax(1, dist[el[, 2]])
  on <- which(on & (dist[el[, 2]] > dist[el[, 1]] | el[, 1] > n))
  pred <- rep(NA_integer_, length(dist))
  v <- el[on, 2]
  first <- !duplicated(v)
  pred[v[first]] <- el[on, 1][first]
  pred
}

# Walk from every snapped home to its nearest target (park entrance), in one search.
#   homes, targets: from snap_to_network().
# Returns per home: walk_m (network metres from where the home joins the network to the
# target, plus the target's own gap to the network), target (row of
# targets) and via_node (the network node the walk leaves the home's segment from; NA when
# home and target share a segment and the walk stays on it).
nearest_target_walk <- function(net, homes, targets) {
  tg <- target_graph(net, targets)
  dist <- igraph::distances(tg$g, v = tg$src, mode = "out", algorithm = "dijkstra")[1, ]
  pred <- shortest_path_tree(tg$g, dist, tg$n)
  # which target each node's walk comes from: follow the tree back to a target node
  # (n + j), doubling the step each round
  pred[tg$n + seq_len(tg$m)] <- tg$n + seq_len(tg$m)
  pred[tg$src] <- tg$src
  repeat {
    nxt <- pred[pred]
    nxt[is.na(nxt)] <- NA_integer_
    if (identical(nxt, pred)) break
    pred <- nxt
  }
  root <- ifelse(!is.na(pred) & pred > tg$n & pred <= tg$n + tg$m, pred - tg$n, NA_integer_)

  e <- net$edges[homes$seg, ]
  da <- dist[e$from] + homes$t * e$len_m
  db <- dist[e$to] + (1 - homes$t) * e$len_m
  walk <- pmin(da, db)
  via <- ifelse(da <= db, e$from, e$to)
  target <- root[via]
  # a target on the home's own segment can be reached without leaving it
  same <- match(homes$seg, targets$seg)
  if (any(!is.na(same))) {
    by_seg <- split(seq_len(nrow(targets)), targets$seg)
    for (i in which(!is.na(same))) {
      cand <- by_seg[[as.character(homes$seg[i])]]
      d <- abs(targets$t[cand] - homes$t[i]) * e$len_m[i] + targets$snap_m[cand]
      j <- which.min(d)
      if (d[j] < walk[i]) { walk[i] <- d[j]; target[i] <- cand[j]; via[i] <- NA_integer_ }
    }
  }
  walk[!is.finite(walk)] <- NA_real_
  target[is.na(walk)] <- NA_integer_
  data.frame(walk_m = walk, target = target, via_node = via)
}
