# Public green space and its entrances, from the OpenStreetMap extract (GDAL's OSM driver).
# Thresholds are in R/config.R.

read_osm_parks <- function(pbf) {
  q <- "SELECT osm_id, osm_way_id, name, leisure FROM multipolygons
        WHERE leisure IN ('park', 'garden', 'nature_reserve')"
  p <- sf::st_read(pbf, layer = "multipolygons", query = q, quiet = TRUE)
  p <- sf::st_transform(p, METRIC_CRS) |> sf::st_make_valid()
  p <- p[!sf::st_is_empty(p), ]
  p <- sf::st_collection_extract(p, "POLYGON")
  p$area_m2 <- as.numeric(sf::st_area(p))
  p$name[is.na(p$name) | p$name == ""] <- NA

  # OSM often maps one park as several touching polygons (e.g. sports fields within a
  # reserve). Merge pieces that touch or nearly touch so size is judged on the whole space.
  h <- PARK_MERGE_M / 2
  merged <- sf::st_union(sf::st_buffer(p, h)) |> sf::st_cast("POLYGON") |> sf::st_buffer(-h)
  merged <- sf::st_sf(geometry = merged) |> sf::st_make_valid()
  merged <- sf::st_collection_extract(merged, "POLYGON")
  merged$area_m2 <- as.numeric(sf::st_area(merged))
  merged <- merged[merged$area_m2 >= MIN_PARK_M2, ]

  # Name each merged space after its largest named piece
  hit <- sf::st_intersects(merged, p[!is.na(p$name), ])
  named <- p[!is.na(p$name), ]
  merged$name <- vapply(hit, function(ix) {
    if (!length(ix)) return("Unnamed park")
    named$name[ix][which.max(named$area_m2[ix])]
  }, character(1))
  merged$park_id <- sprintf("g%05d", seq_len(nrow(merged)))
  merged$is_1ha <- merged$area_m2 >= GREEN_SPACE_M2
  merged[, c("park_id", "name", "area_m2", "is_1ha")]
}

# ---- Entrances ----------------------------------------------------------------------

# Walkable OSM ways (`highways`, by default WALK_HIGHWAYS) inside `bbox`, without ways closed to people on foot.
read_walk_lines <- function(pbf, bbox, highways = WALK_HIGHWAYS) {
  hw <- paste0("'", highways, "'", collapse = ", ")
  q <- sprintf("SELECT osm_id, highway, other_tags FROM lines WHERE highway IN (%s)", hw)
  wkt <- sf::st_as_text(sf::st_as_sfc(sf::st_bbox(sf::st_transform(sf::st_as_sfc(bbox), 4326))))
  l <- sf::st_read(pbf, query = q, wkt_filter = wkt, quiet = TRUE)
  tag <- function(k) {
    m <- regmatches(l$other_tags, regexec(sprintf('"%s"=>"([^"]*)"', k), l$other_tags))
    vapply(m, function(x) if (length(x) == 2) x[2] else NA_character_, character(1))
  }
  foot <- tag("foot")
  access <- tag("access")
  closed <- foot %in% c("no", "private") |
    (access %in% c("no", "private") & !foot %in% c("yes", "designated", "permissive"))
  l <- l[!closed, c("osm_id", "highway")]
  sf::st_transform(l, METRIC_CRS)
}

# OSM gate and entrance nodes (ENTRANCE_BARRIERS, or entrance=* other than ENTRANCE_TAG_EXCLUDE).
read_entrance_nodes <- function(pbf, bbox) {
  q <- "SELECT osm_id, barrier, other_tags FROM points
        WHERE barrier IS NOT NULL OR other_tags LIKE '%\"entrance\"=>%'"
  wkt <- sf::st_as_text(sf::st_as_sfc(sf::st_bbox(sf::st_transform(sf::st_as_sfc(bbox), 4326))))
  p <- sf::st_read(pbf, query = q, wkt_filter = wkt, quiet = TRUE)
  ent <- regmatches(p$other_tags, regexec('"entrance"=>"([^"]*)"', p$other_tags))
  ent <- vapply(ent, function(x) if (length(x) == 2) x[2] else NA_character_, character(1))
  access <- regmatches(p$other_tags, regexec('"access"=>"([^"]*)"', p$other_tags))
  access <- vapply(access, function(x) if (length(x) == 2) x[2] else NA_character_, character(1))
  keep <- (p$barrier %in% ENTRANCE_BARRIERS | (!is.na(ent) & !ent %in% ENTRANCE_TAG_EXCLUDE)) &
    !access %in% c("no", "private")
  p <- p[keep, ]
  p$label <- ifelse(!is.na(p$barrier), p$barrier, paste0("entrance=", ent[keep]))
  sf::st_transform(p[, c("osm_id", "label")], METRIC_CRS)
}

# Outer ring of each park as a LINESTRING. Holes are left out, since a hole (a building,
# a pond) is not a way into the park.
park_outlines <- function(parks) {
  rings <- lapply(sf::st_geometry(parks), function(g) {
    if (inherits(g, "POLYGON")) return(sf::st_linestring(g[[1]]))
    sf::st_multilinestring(lapply(g, `[[`, 1)) # MULTIPOLYGON: outer ring of each part
  })
  sf::st_sf(park_id = parks$park_id, geometry = sf::st_sfc(rings, crs = sf::st_crs(parks)))
}

# Outlines cut into short pieces of at most `n` vertices. Long park outlines have huge
# bounding boxes, which makes spatial joins against 400,000 ways very slow; short pieces
# keep the spatial index effective.
outline_pieces <- function(outlines, n = 8) {
  out <- lapply(seq_len(nrow(outlines)), function(i) {
    g <- sf::st_geometry(outlines)[[i]]
    rings <- if (inherits(g, "LINESTRING")) list(unclass(g)) else unclass(g)
    pieces <- unlist(lapply(rings, function(xy) {
      starts <- seq(1, nrow(xy) - 1, by = n)
      lapply(starts, function(s0) sf::st_linestring(xy[s0:min(s0 + n, nrow(xy)), 1:2, drop = FALSE]))
    }), recursive = FALSE)
    data.frame(park_id = rep(outlines$park_id[i], length(pieces)), geometry = I(pieces))
  })
  out <- do.call(rbind, out)
  sf::st_sf(park_id = out$park_id, geometry = sf::st_sfc(out$geometry, crs = sf::st_crs(outlines)))
}

# Like sf::st_is_within_distance(x, y, d), but through st_intersects() with buffers, which
# uses a spatial index (st_is_within_distance compares every pair, far too slow here).
# Buffers the smaller of the two layers.
within_dist <- function(x, y, d) {
  if (nrow(x) <= nrow(y)) return(sf::st_intersects(sf::st_buffer(x, d, nQuadSegs = 4), y))
  t_hit <- sf::st_intersects(sf::st_buffer(y, d, nQuadSegs = 4), x)
  # transpose the sparse index back to "for each x"
  ix <- unlist(t_hit)
  iy <- rep(seq_along(t_hit), lengths(t_hit))
  out <- split(iy, factor(ix, levels = seq_len(nrow(x))))
  unname(lapply(out, as.integer))
}

# Points every `spacing` m along each outline.
outline_points <- function(outlines, spacing) {
  outlines <- suppressWarnings(sf::st_cast(sf::st_cast(outlines, "MULTILINESTRING"), "LINESTRING"))
  pts <- lapply(seq_len(nrow(outlines)), function(i) {
    g <- sf::st_geometry(outlines)[i]
    n <- max(4, ceiling(as.numeric(sf::st_length(g)) / spacing))
    p <- sf::st_cast(sf::st_line_sample(g, n = n), "POINT")
    sf::st_sf(park_id = outlines$park_id[i], geometry = p)
  })
  do.call(rbind, pts)
}

# Entrances of each park, as points on (or within a few metres of) its outline.
# Returns sf with entrance_id, park_id, type (gate / path / street / edge), detail.
park_entrances <- function(parks, pbf) {
  t0 <- Sys.time()
  step <- function(what) message(sprintf("  [%5.0f s] %s", as.numeric(difftime(Sys.time(), t0, units = "secs")), what))
  bbox <- sf::st_bbox(sf::st_buffer(sf::st_as_sfc(sf::st_bbox(parks)), 500))
  outlines <- park_outlines(parks)
  pieces <- outline_pieces(outlines)
  walk <- read_walk_lines(pbf, bbox)
  nodes <- read_entrance_nodes(pbf, bbox)
  message(nrow(walk), " walkable ways, ", nrow(nodes), " gate / entrance nodes")

  step("read ways and nodes")
  # gate: OSM gate / entrance nodes on the outline
  near <- within_dist(nodes, pieces, ENTRANCE_NODE_M)
  gate <- unique(data.frame(node = rep(seq_along(near), lengths(near)),
                            park_id = pieces$park_id[unlist(near)]))
  gate <- sf::st_sf(park_id = gate$park_id, type = rep("gate", nrow(gate)),
                    detail = nodes$label[gate$node],
                    geometry = sf::st_geometry(nodes)[gate$node])

  step("gates")
  # path: walkable ways crossing the outline ...
  # only ways that come near a park take part in what follows
  walk <- walk[lengths(within_dist(walk, pieces, FRONTAGE_M)) > 0, ]
  step(paste("ways near parks:", nrow(walk)))
  x <- sf::st_intersection(sf::st_geometry(walk), sf::st_geometry(pieces))
  pairs <- as.data.frame(attr(x, "idx"))
  names(pairs) <- c("w", "o")
  # a way lying along the outline gives a line, not a point: use the ends of that stretch
  crossing_xy <- function(g) {
    if (sf::st_is_empty(g)) return(matrix(numeric(), 0, 2))
    if (inherits(g, "POINT")) return(matrix(unclass(g)[1:2], 1))
    if (inherits(g, "MULTIPOINT")) return(unclass(g)[, 1:2, drop = FALSE])
    if (inherits(g, "LINESTRING")) return(unclass(g)[c(1, nrow(g)), 1:2, drop = FALSE])
    if (inherits(g, "MULTILINESTRING")) return(do.call(rbind, lapply(g, \(l) l[c(1, nrow(l)), 1:2, drop = FALSE])))
    if (inherits(g, "GEOMETRYCOLLECTION")) return(do.call(rbind, lapply(g, crossing_xy)))
    matrix(numeric(), 0, 2)
  }
  x <- lapply(x, \(g) unique(crossing_xy(g)))
  nx <- vapply(x, nrow, integer(1))
  xy <- do.call(rbind, x)
  cross <- sf::st_sf(park_id = pieces$park_id[rep(pairs$o, nx)], type = rep("path", sum(nx)),
                     detail = paste(walk$highway[rep(pairs$w, nx)], "meets the edge"),
                     geometry = sf::st_sfc(lapply(seq_len(nrow(xy)), function(i) sf::st_point(xy[i, ])),
                                           crs = METRIC_CRS))
  step("crossings")
  # ... or ending just short of it (a path that stops at the park's edge)
  ends <- sf::st_cast(sf::st_line_sample(sf::st_geometry(walk), sample = c(0, 1)), "POINT")
  end_way <- rep(seq_len(nrow(walk)), each = 2)
  near <- within_dist(sf::st_sf(geometry = ends), pieces, PATH_END_M)
  e <- unique(data.frame(pt = rep(seq_along(near), lengths(near)), park_id = pieces$park_id[unlist(near)]))
  path_end <- sf::st_sf(park_id = e$park_id, type = rep("path", nrow(e)),
                        detail = paste(walk$highway[end_way[e$pt]], "ends at the edge"),
                        geometry = ends[e$pt])

  step("path ends")
  found <- rbind(gate, cross, path_end)
  has_entrance <- outlines$park_id %in% found$park_id

  # street: open frontage. Used for parks with no gate or path, or for every park when
  # ALWAYS_USE_FRONTAGE is set.
  frontage_for <- if (ALWAYS_USE_FRONTAGE) rep(TRUE, nrow(outlines)) else !has_entrance
  op <- outline_points(outlines[frontage_for, ], FRONTAGE_SPACING_M)
  op_near <- lengths(within_dist(op, walk, FRONTAGE_M)) > 0
  street <- op[op_near, ]
  street$type <- "street"
  street$detail <- sprintf("edge within %d m of a street or path", FRONTAGE_M)

  step("street frontage")
  # edge: last resort for parks that no walkable way reaches
  no_access <- !outlines$park_id %in% c(found$park_id, street$park_id)
  edge <- op[op$park_id %in% outlines$park_id[no_access], ]
  edge$type <- "edge"
  edge$detail <- "no path or street reaches this park; point on its edge"

  all <- rbind(found, street[, names(found)], edge[, names(found)])
  step("edge points")
  all <- merge_entrances(all)
  step("merged")
  all$dist_to_edge_m <- as.numeric(sf::st_distance(
    all, outlines[match(all$park_id, outlines$park_id), ], by_element = TRUE))
  all$entrance_id <- sprintf("%s-%03d", all$park_id, stats::ave(seq_len(nrow(all)), all$park_id, FUN = seq_along))
  all[, c("entrance_id", "park_id", "type", "detail", "dist_to_edge_m")]
}

# Within each park, collapse entrances closer than ENTRANCE_MERGE_M, keeping the most
# specific type (gate > path > street > edge).
merge_entrances <- function(e) {
  rank <- match(e$type, c("gate", "path", "street", "edge"))
  e <- e[order(e$park_id, rank), ]
  xy <- sf::st_coordinates(e)
  keep <- rep(TRUE, nrow(e))
  for (idx in split(seq_len(nrow(e)), e$park_id)) {
    if (length(idx) < 2) next
    for (i in idx) if (keep[i]) {
      d <- sqrt((xy[idx, 1] - xy[i, 1])^2 + (xy[idx, 2] - xy[i, 2])^2)
      drop <- idx[d < ENTRANCE_MERGE_M & idx > i]
      keep[drop] <- FALSE
    }
  }
  e[keep, ]
}
