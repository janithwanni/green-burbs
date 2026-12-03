# Tree canopy from wedge-api /tiff/trees (Meta canopy height map v2, about 1 m pixels).
# Thresholds are in R/config.R; docs/METHODS.md (section 5) explains the method.
#
# The canopy is fetched once as a seamless mosaic of Web Mercator tiles at zoom
# CANOPY_TILE_ZOOM, instead of one small square per home. The mosaic tiles nest inside
# Meta's own source tiles, so no request crosses a source-tile border (wedge-api fills
# only the first source tile of a request that does).

wedge_url <- function() {
  u <- Sys.getenv("WEDGE_API_URL", "")
  if (nzchar(u) && u != "...") u else NA_character_
}

# ---- Tile grid ------------------------------------------------------------------------
WEB_MERC_HALF <- 20037508.342789244     # half the Web Mercator world width, m
tile_size_3857 <- function(z = CANOPY_TILE_ZOOM) 2 * WEB_MERC_HALF / 2^z

tile_extent <- function(tx, ty, z = CANOPY_TILE_ZOOM) {
  s <- tile_size_3857(z)
  data.frame(xmin = -WEB_MERC_HALF + tx * s, xmax = -WEB_MERC_HALF + (tx + 1) * s,
             ymin = WEB_MERC_HALF - (ty + 1) * s, ymax = WEB_MERC_HALF - ty * s)
}

# Tiles (tx, ty) that intersect `geom` (any sf / sfc).
tiles_covering <- function(geom, z = CANOPY_TILE_ZOOM) {
  u <- sf::st_union(sf::st_transform(geom, 3857))
  s <- tile_size_3857(z)
  b <- sf::st_bbox(u)
  g <- expand.grid(tx = floor((b[["xmin"]] + WEB_MERC_HALF) / s):floor((b[["xmax"]] + WEB_MERC_HALF) / s),
                   ty = floor((WEB_MERC_HALF - b[["ymax"]]) / s):floor((WEB_MERC_HALF - b[["ymin"]]) / s))
  e <- tile_extent(g$tx, g$ty, z)
  polys <- lapply(seq_len(nrow(e)), function(i) sf::st_polygon(list(rbind(
    c(e$xmin[i], e$ymin[i]), c(e$xmax[i], e$ymin[i]), c(e$xmax[i], e$ymax[i]),
    c(e$xmin[i], e$ymax[i]), c(e$xmin[i], e$ymin[i])))))
  hit <- lengths(sf::st_intersects(sf::st_sfc(polys, crs = 3857), u)) > 0
  cbind(g[hit, ], e[hit, ])
}

canopy_tile_path <- function(tx, ty, z = CANOPY_TILE_ZOOM, dir = CANOPY_DIR) {
  file.path(dir, sprintf("%d_%d_%d.tif", z, tx, ty))
}

# One request per tile. wedge-api takes a centre and a half-width in ground metres, and
# measures that half-width north and south along the meridian. So the request is centred
# on the tile's middle latitude (not its Web Mercator centre), which makes the returned
# square exactly the tile. Centred on the Web Mercator centre, the square reaches one pixel
# row past the tile's south edge, and where that edge is a Meta source-tile border
# wedge-api returns only that one row.
canopy_tile_request <- function(tx, ty, z = CANOPY_TILE_ZOOM) {
  e <- tile_extent(tx, ty, z)
  lon <- (e$xmin + e$xmax) / 2 / 6378137 * 180 / pi
  lat <- (y_to_lat(e$ymax) + y_to_lat(e$ymin)) / 2
  radius <- (tile_size_3857(z) / 2 - 0.001) * cos(lat * pi / 180)
  httr2::request(wedge_url()) |>
    httr2::req_url_path("/tiff/trees") |>
    httr2::req_body_json(list(lat = lat, lon = lon, radius = radius, provider = TREE_PROVIDER)) |>
    httr2::req_retry(max_tries = 4, backoff = function(i) 5 * i,
                     is_transient = function(resp) httr2::resp_status(resp) %in% c(429, 500, 502, 503, 504)) |>
    httr2::req_timeout(600)
}

# Download the tiles that aren't cached yet, one request at a time: wedge-api answers one
# request in about 2 s, but slows to 80-90 s (with HTTP 500s) under 4 parallel requests. Each is cropped to its exact tile extent (a
# safeguard; requests are sized to return exactly the tile), checked to be square (2048 px at zoom 14, 1024 at zoom 15)
# pixels, and saved to CANOPY_DIR. Returns the paths that failed.
fetch_canopy_tiles <- function(tiles, z = CANOPY_TILE_ZOOM, dir = CANOPY_DIR, max_active = 1, chunk = 40) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  paths <- canopy_tile_path(tiles$tx, tiles$ty, z, dir)
  todo <- which(!file.exists(paths))
  message(length(todo), " of ", length(paths), " canopy tiles to download")
  failed <- character()
  for (ch in split(todo, ceiling(seq_along(todo) / chunk))) {
    tmp <- paste0(paths[ch], ".part.tif")
    reqs <- Map(canopy_tile_request, tiles$tx[ch], tiles$ty[ch], z)
    resps <- httr2::req_perform_parallel(reqs, paths = tmp, on_error = "continue",
                                         max_active = max_active, progress = FALSE)
    for (k in seq_along(ch)) {
      ok <- inherits(resps[[k]], "httr2_response") && httr2::resp_content_type(resps[[k]]) == "image/tiff"
      if (ok) {
        i <- ch[k]
        r <- tryCatch(terra::crop(terra::rast(tmp[k]), terra::ext(unlist(tiles[i, c("xmin", "xmax", "ymin", "ymax")])),
                                  snap = "near"), error = function(e) NULL)
        px <- tile_size_3857(z) / 1.194328566955879 # 2048 pixels at zoom 14, 1024 at zoom 15
        ok <- !is.null(r) && terra::nrow(r) == terra::ncol(r) && abs(terra::nrow(r) - px) < 0.5
        if (ok) terra::writeRaster(r, paths[i], datatype = "INT1U", gdal = "COMPRESS=DEFLATE", overwrite = TRUE)
      }
      unlink(tmp[k])
      if (!ok) failed <- c(failed, paths[ch[k]])
    }
    message(sprintf("  %d/%d tiles (%d failed)", sum(file.exists(paths)), length(paths), length(failed)))
  }
  failed
}

# All cached tiles as one virtual raster.
canopy_mosaic <- function(dir = CANOPY_DIR, filename = mosaic_path()) {
  f <- list.files(dir, pattern = "^[0-9]+_[0-9]+_[0-9]+\\.tif$", full.names = TRUE)
  terra::vrt(f, filename = filename, overwrite = TRUE)
}

# Ground size of one Web Mercator metre at latitude `lat`.
merc_k <- function(lat) cos(lat * pi / 180)
y_to_lat <- function(y) (2 * atan(exp(y / 6378137)) - pi / 2) * 180 / pi

# ---- Trees: treetops and crowns ---------------------------------------------------------
# Every tree in one mosaic tile. The tile is read with a halo of TREE_HALO_M from its
# neighbours so smoothing and crowns are complete at its edges; treetops are kept only
# inside the tile, so each tree is found exactly once.
#
# The method is the one the original build applied around each home:
#   1. smooth the canopy height with a 3x3 mean
#   2. a treetop is a smoothed pixel at least CANOPY_M tall that is the maximum of its 5x5
#      neighbourhood; of equal tops closer than 3 m (flat crowns) the first is kept
#   3. crowns: each canopy pixel (>= CANOPY_M) goes to the nearest treetop in the same
#      canopy patch (4-connected)
# Returns treetops as x, y (EPSG:3857), height (m) and crown area (m2 of ground).
detect_trees_tile <- function(mosaic, tile, halo_m = TREE_HALO_M) {
  lat <- y_to_lat((tile$ymin + tile$ymax) / 2)
  h <- halo_m / merc_k(lat)
  w <- terra::crop(mosaic, terra::ext(tile$xmin - h, tile$xmax + h, tile$ymin - h, tile$ymax + h), snap = "near")
  ft <- find_trees(w, lat)
  t <- ft$trees
  core <- t$x >= tile$xmin & t$x < tile$xmax & t$y > tile$ymin & t$y <= tile$ymax
  t[core, c("x", "y", "height", "crown_m2")]
}

# Every tree in a window of the canopy-height raster (EPSG:3857), by the method above.
# `lat` sets the ground size of a pixel. Returns list(trees = data.frame(x, y, height,
# crown_m2, cell), crown = tree number of each pixel (NA off the canopy), res_m = ground
# size of a pixel).
find_trees <- function(w, lat) {
  k <- merc_k(lat)
  res <- terra::res(w)[1] * k
  nr <- terra::nrow(w); nc <- terra::ncol(w)
  v <- terra::values(w, mat = FALSE)
  none <- list(trees = data.frame(x = numeric(), y = numeric(), height = numeric(), crown_m2 = numeric(),
                                  cell = integer()),
               crown = rep(NA_integer_, nr * nc), res_m = res)
  if (!any(v >= CANOPY_M, na.rm = TRUE)) return(none)

  sm <- terra::focal(w, w = 3, fun = "mean", na.rm = TRUE)
  mx <- terra::focal(sm, w = 5, fun = "max", na.rm = TRUE)
  sv <- terra::values(sm, mat = FALSE)
  is_top <- which(!is.na(sv) & sv >= CANOPY_M & sv >= terra::values(mx, mat = FALSE))
  if (!length(is_top)) return(none)

  can <- !is.na(v) & v >= CANOPY_M
  pid <- canopy_patches(can, nr, nc)
  is_top <- is_top[!is.na(pid[is_top])]
  if (!length(is_top)) return(none)

  # flat-topped crowns give several equal maxima side by side: keep one per 3 m, taking
  # tops in cell order as the original build did
  rr <- ceiling(3 / res)
  off <- expand.grid(dc = -rr:rr, dr = -rr:rr)
  off <- off[sqrt(off$dc^2 + off$dr^2) * res < 3 & !(off$dc == 0 & off$dr == 0), ]
  off_cell <- off$dr * nc + off$dc
  top_flag <- logical(nr * nc); top_flag[is_top] <- TRUE
  keep <- top_flag
  for (cell in is_top) if (keep[cell]) {
    nb <- cell + off_cell
    nb <- nb[nb >= 1 & nb <= nr * nc]
    keep[nb] <- FALSE
  }
  tops <- which(keep & top_flag)

  # crowns: nearest treetop within the same patch. A 3-D nearest-neighbour search with the
  # patch number as a widely spaced third coordinate keeps every match inside its patch.
  cpx <- which(can)
  col_of <- function(cell) (cell - 1) %% nc
  row_of <- function(cell) (cell - 1) %/% nc
  big <- 4 * (nr + nc)
  zt <- pid[tops] * big
  zc <- pid[cpx] * big
  box <- spatstat.geom::box3(c(-1, nc + 1), c(-1, nr + 1), c(min(zc) - 1, max(zc) + 1))
  X <- spatstat.geom::pp3(col_of(cpx), row_of(cpx), zc, box)
  Y <- spatstat.geom::pp3(col_of(tops), row_of(tops), zt, box)
  nn <- spatstat.geom::nncross(X, Y, what = "which")
  crown <- rep(NA_integer_, nr * nc)
  crown[cpx] <- nn
  xy <- terra::xyFromCell(w, tops)
  list(trees = data.frame(x = xy[, 1], y = xy[, 2], height = sv[tops],
                          crown_m2 = tabulate(nn, nbins = length(tops)) * res^2, cell = tops),
       crown = crown, res_m = res)
}

# Patch number of each canopy pixel (4-connected), NA elsewhere. Same result as
# terra::patches(directions = 4), which is very slow on tiles with many small patches.
canopy_patches <- function(can, nr, nc) {
  cells <- which(can)
  idx <- integer(nr * nc); idx[cells] <- seq_along(cells)
  col <- (cells - 1) %% nc
  right <- cells[col < nc - 1 & can[pmin(cells + 1, nr * nc)]]
  down <- cells[cells + nc <= nr * nc & can[pmin(cells + nc, nr * nc)]]
  el <- cbind(c(idx[right], idx[down]), c(idx[right + 1], idx[down + nc]))
  g <- igraph::make_graph(t(el), n = length(cells), directed = FALSE)
  pid <- rep(NA_integer_, nr * nc)
  pid[cells] <- igraph::components(g)$membership
  pid
}

# ---- Canopy share ------------------------------------------------------------------------
# Canopy and valid pixel counts on a coarse grid (CANOPY_AGG x CANOPY_AGG mosaic pixels per
# cell). Neighbourhood canopy and suburb canopy are both sums over this grid.
canopy_counts_tile <- function(mosaic, tile, agg = CANOPY_AGG) {
  r <- terra::crop(mosaic, terra::ext(unlist(tile[c("xmin", "xmax", "ymin", "ymax")])), snap = "near")
  can <- terra::aggregate(r >= CANOPY_M, agg, fun = "sum", na.rm = TRUE)
  val <- terra::aggregate(!is.na(r), agg, fun = "sum")
  c(can, val)
}

# Weights of a circular window of `radius_m` (ground) on a grid of `cell_m` (ground) cells:
# the share of each cell inside the circle, from 10 x 10 sub-samples per cell.
circle_weights <- function(radius_m, cell_m, sub = 10) {
  n <- ceiling(radius_m / cell_m)
  o <- (seq_len(sub) - 0.5) / sub - 0.5
  w <- outer(-n:n, -n:n, Vectorize(function(i, j) {
    mean(outer((i + o)^2, (j + o)^2, "+") <= (radius_m / cell_m)^2)
  }))
  w
}

# Canopy share within `radius_m` of each point, from the coarse count grids.
#   counts: SpatRaster with layers canopy and valid (EPSG:3857)
#   x, y:   points in EPSG:3857
# The window is centred on the cell holding each point (cells are about 7.5 m across, so a
# point is at most about 5 m from the centre of its 150 m window). Returns NA where less
# than MIN_VALID_SHARE of the window has canopy data.
canopy_share_at <- function(counts, x, y, radius_m = NEIGHBOURHOOD_M) {
  lat <- y_to_lat(mean(terra::ext(counts)[3:4]))
  cell_m <- terra::res(counts)[1] * merc_k(lat)
  w <- circle_weights(radius_m, cell_m)
  n <- (nrow(w) - 1) / 2
  can <- terra::as.matrix(counts[[1]], wide = TRUE)
  val <- terra::as.matrix(counts[[2]], wide = TRUE)
  can[is.na(can)] <- 0; val[is.na(val)] <- 0
  rc <- terra::rowColFromCell(counts, terra::cellFromXY(counts, cbind(x, y)))
  nr <- nrow(can); nc <- ncol(can)
  ok <- which(!is.na(rc[, 1]))
  r0 <- rc[ok, 1]; c0 <- rc[ok, 2]
  s_can <- s_val <- numeric(length(ok))
  for (di in -n:n) for (dj in -n:n) {
    wt <- w[di + n + 1, dj + n + 1]
    if (wt == 0) next
    r <- pmin(pmax(r0 + di, 1L), nr); cc <- pmin(pmax(c0 + dj, 1L), nc)
    off <- (r0 + di != r) | (c0 + dj != cc)   # window cells outside the grid count as no data
    idx <- (cc - 1) * nr + r
    s_can <- s_can + wt * ifelse(off, 0, can[idx])
    s_val <- s_val + wt * ifelse(off, 0, val[idx])
  }
  full <- sum(w) * CANOPY_AGG^2
  out <- rep(NA_real_, length(x))
  out[ok] <- ifelse(s_val >= MIN_VALID_SHARE * full, 100 * s_can / s_val, NA_real_)
  out
}

# Number of treetops with a crown of at least MIN_CROWN_M2 within `radius_m` (ground) of
# each point. Points and trees in EPSG:3857.
trees_within <- function(trees, x, y, radius_m = VIEW_M) {
  big <- trees[trees$crown_m2 >= MIN_CROWN_M2, ]
  k <- merc_k(y_to_lat(y))
  # search in Web Mercator metres with the largest stretch, then test in ground metres
  r3857 <- radius_m / min(k)
  X <- spatstat.geom::ppp(x, y, window = spatstat.geom::owin(range(c(x, big$x)) + c(-1, 1),
                                                             range(c(y, big$y)) + c(-1, 1)), check = FALSE)
  Y <- spatstat.geom::ppp(big$x, big$y, window = X$window, check = FALSE)
  cp <- spatstat.geom::crosspairs(X, Y, rmax = r3857, what = "ijd")
  ground <- cp$d * k[cp$i]
  tabulate(cp$i[ground <= radius_m], nbins = length(x))
}

# ---- One home, for the app -----------------------------------------------------------------
# The canopy heights around a point: from the local mosaic when the pipeline has been run
# (cache/canopy/), otherwise fetched from wedge-api (needs WEDGE_API_URL). The square
# reaches `radius_m` (ground) from the point. Returns NULL when neither is available.
canopy_around <- function(lon, lat, radius_m, mosaic_file = mosaic_path()) {
  xy <- sf::sf_project("EPSG:4326", "EPSG:3857", cbind(lon, lat))
  h <- radius_m / merc_k(lat)
  e <- terra::ext(xy[1] - h, xy[1] + h, xy[2] - h, xy[2] + h)
  if (file.exists(mosaic_file)) {
    r <- terra::crop(terra::rast(mosaic_file), e, snap = "out")
    return(list(r = r, source = "mosaic"))
  }
  if (is.na(wedge_url())) return(NULL)
  # wedge-api fills only the first Meta source tile (zoom 9) of a request that crosses a
  # source-tile border. Near a border, fetch the mosaic tiles covering the square instead:
  # they never cross one.
  z9 <- tile_size_3857(9)
  b <- unname(as.vector(e))  # xmin, xmax, ymin, ymax
  crosses <- floor((b[1] + WEB_MERC_HALF) / z9) != floor((b[2] + WEB_MERC_HALF) / z9) ||
    floor((WEB_MERC_HALF - b[4]) / z9) != floor((WEB_MERC_HALF - b[3]) / z9)
  if (crosses) {
    sq <- sf::st_as_sfc(sf::st_bbox(c(xmin = b[1], ymin = b[3], xmax = b[2], ymax = b[4]),
                                    crs = sf::st_crs(3857)))
    z <- canopy_zoom_for(lat)
    tiles <- tiles_covering(sq, z)
    dir <- file.path(tempdir(), "canopy_tiles")
    failed <- fetch_canopy_tiles(tiles, z = z, dir = dir)
    if (length(failed)) return(NULL)
    r <- terra::crop(terra::vrt(canopy_tile_path(tiles$tx, tiles$ty, z = z, dir = dir)), e, snap = "out")
    return(list(r = r, source = "wedge-api"))
  }
  f <- tempfile(fileext = ".tif")
  resp <- tryCatch(
    httr2::request(wedge_url()) |>
      httr2::req_url_path("/tiff/trees") |>
      httr2::req_body_json(list(lat = lat, lon = lon, radius = radius_m, provider = TREE_PROVIDER)) |>
      httr2::req_timeout(60) |>
      httr2::req_perform(path = f),
    error = function(e) NULL)
  if (is.null(resp) || httr2::resp_content_type(resp) != "image/tiff") return(NULL)
  list(r = terra::rast(f), source = "wedge-api")
}

# The trees and canopy behind one home's "3" and "30" measures, as map layers (EPSG:4326):
#   trees:  every treetop within VIEW_M, numbered when it counts (crown >= MIN_CROWN_M2)
#   crowns: the crown of each of those trees, from the canopy-height pixels
#   canopy: canopy (>= CANOPY_M) inside the NEIGHBOURHOOD_M circle, as polygons
#   view, nbhd: the two circles
# plus canopy_pct, the canopy share of the 150 m circle counted pixel by pixel.
#   r: canopy heights around the home (from canopy_around()), reaching at least
#      NEIGHBOURHOOD_M + TREE_HALO_M from it.
home_tree_detail <- function(r, lon, lat, trees = NULL, n_rule = NULL) {
  xy <- sf::sf_project("EPSG:4326", "EPSG:3857", cbind(lon, lat))
  k <- merc_k(lat)
  ft <- find_trees(r, lat)
  local <- ft$trees
  local$id <- seq_len(nrow(local))
  local$dist_m <- sqrt((local$x - xy[1])^2 + (local$y - xy[2])^2) * k

  # Tree tops come from the full-build cache when it is available, because a local crop can
  # merge or split a crown at its edge. The crop still supplies the actual crown polygons.
  t <- if (is.null(trees)) local[local$dist_m <= VIEW_M, , drop = FALSE] else {
    trees$dist_m <- sqrt((trees$x - xy[1])^2 + (trees$y - xy[2])^2) * k
    trees[trees$dist_m <= VIEW_M, , drop = FALSE]
  }
  t <- t[order(-(t$crown_m2 >= MIN_CROWN_M2), t$dist_m), , drop = FALSE]
  t$id <- seq_len(nrow(t))
  t$counts <- t$crown_m2 >= MIN_CROWN_M2
  t$extra <- rep(FALSE, nrow(t))
  # the rule count is authoritative: never number or darken more trees than it reports
  if (!is.null(n_rule) && !is.na(n_rule) && sum(t$counts) > n_rule) {
    keep <- which(t$counts)[seq_len(n_rule)]
    extra <- setdiff(which(t$counts), keep)
    t$counts[extra] <- FALSE
    t$extra[extra] <- TRUE
  }
  t$n <- ifelse(t$counts, cumsum(t$counts), NA_integer_)
  near <- t

  circle <- function(radius_m) {
    sf::st_buffer(sf::st_sfc(sf::st_point(xy[1, ]), crs = 3857), radius_m / k, nQuadSegs = 32)
  }
  view <- circle(VIEW_M)
  nbhd <- circle(NEIGHBOURHOOD_M)

  # Match each tree top to the local detection so its crown can be drawn. Global and local
  # tops are the same pixel, so a couple of metres is ample; an unmatched top still gets a
  # point, just no crown polygon.
  local_id <- integer(nrow(near))
  if (nrow(local)) for (i in seq_len(nrow(near))) {
    dd <- sqrt((local$x - near$x[i])^2 + (local$y - near$y[i])^2)
    j <- which.min(dd)
    if (length(j) && dd[j] <= 2) local_id[i] <- local$id[j]
  }

  # crowns of the trees whose top is within VIEW_M
  cr <- terra::rast(r)
  cv <- rep(NA_integer_, length(ft$crown))
  for (i in seq_len(nrow(near))) if (local_id[i] > 0) cv[ft$crown == local_id[i]] <- near$id[i]
  terra::values(cr) <- cv
  crowns <- if (any(!is.na(cv))) terra::as.polygons(cr, dissolve = TRUE) else NULL
  crowns <- if (is.null(crowns) || !nrow(crowns)) NULL else sf::st_as_sf(crowns)
  if (!is.null(crowns)) {
    names(crowns)[1] <- "id"
    i <- match(crowns$id, near$id)
    crowns$counts <- near$counts[i]
    crowns$counted <- ifelse(crowns$counts, "yes", "no")
    crowns$n <- near$n[i]
    crowns$crown_m2 <- near$crown_m2[i]
    crowns$tip <- ifelse(crowns$counts, sprintf("<b>Tree %d</b><br>crown %.0f m²", crowns$n, crowns$crown_m2),
                         ifelse(near$extra[i], sprintf("Crown %.0f m²; the full build counts only %s trees here",
                                                       crowns$crown_m2, if (is.null(n_rule)) "the rule's" else n_rule),
                                sprintf("Crown %.0f m², under %g m²: not counted", crowns$crown_m2, MIN_CROWN_M2)))
  }

  # canopy inside the neighbourhood circle, and its share counted pixel by pixel
  inside <- terra::rasterize(terra::vect(nbhd), r, touches = FALSE)
  v <- terra::values(r, mat = FALSE)
  inn <- !is.na(terra::values(inside, mat = FALSE)) & !is.na(v)
  canopy_pct <- if (any(inn)) 100 * mean(v[inn] >= CANOPY_M) else NA_real_
  cm <- terra::rast(r); terra::values(cm) <- ifelse(inn & v >= CANOPY_M, 1, NA)
  canopy <- terra::as.polygons(cm, dissolve = TRUE)
  canopy <- if (nrow(canopy)) sf::st_as_sf(canopy) else NULL

  to_ll <- function(g) if (is.null(g)) NULL else sf::st_transform(g, 4326)
  trees <- if (nrow(near)) sf::st_as_sf(near, coords = c("x", "y"), crs = 3857) else NULL
  if (!is.null(trees)) {
    trees$counted <- ifelse(trees$counts, "yes", "no")
    trees$label <- ifelse(trees$counts & trees$n <= 3, as.character(trees$n), "")
    trees$tip <- ifelse(trees$counts,
                        sprintf("<b>Tree %d</b><br>%.0f m tall, crown %.0f m², %.0f m from the home", trees$n,
                                trees$height, trees$crown_m2, trees$dist_m),
                        ifelse(trees$extra,
                               sprintf("%.0f m tall, crown %.0f m²; the full build counts only %s trees here",
                                       trees$height, trees$crown_m2, if (is.null(n_rule)) "the rule's" else n_rule),
                               sprintf("Treetop %.0f m tall, crown %.0f m² (under %g m²: not counted)", trees$height,
                                       trees$crown_m2, MIN_CROWN_M2)))
  }
  list(trees = to_ll(trees), crowns = to_ll(crowns), canopy = to_ll(canopy),
       view = to_ll(sf::st_sf(geometry = view)), nbhd = to_ll(sf::st_sf(geometry = nbhd)),
       canopy_pct = canopy_pct, n_counted = sum(near$counts),
       n_small = sum(!near$counts & !near$extra), n_extra = sum(near$extra))
}

# ---- One suburb, for the app ----------------------------------------------------------------
# Canopy heights under a polygon (sf, EPSG:3857): cropped from the local mosaic when the
# pipeline has been run, otherwise the mosaic tiles covering it fetched from wedge-api (kept
# in a temporary folder for the app's lifetime). NULL when neither is available.
canopy_over <- function(poly, mosaic_file, dir = file.path(tempdir(), "canopy_tiles")) {
  if (file.exists(mosaic_file)) {
    return(list(r = terra::crop(terra::rast(mosaic_file), terra::vect(poly), snap = "out"), source = "mosaic"))
  }
  if (is.na(wedge_url())) return(NULL)
  lat <- y_to_lat(mean(sf::st_bbox(poly)[c("ymin", "ymax")]))
  z <- canopy_zoom_for(lat)
  tiles <- tiles_covering(poly, z)
  failed <- fetch_canopy_tiles(tiles, z = z, dir = dir)
  if (length(failed)) return(NULL)
  r <- terra::crop(terra::vrt(canopy_tile_path(tiles$tx, tiles$ty, z = z, dir = dir)), terra::vect(poly), snap = "out")
  list(r = r, source = "wedge-api")
}

# The trees of one suburb as map layers (EPSG:4326):
#   canopy: every canopy pixel at least CANOPY_M tall inside the suburb, as polygons (the
#           canopy-height raster from wedge-api, outlined; simplified by about a pixel)
#   trees:  every treetop with a crown of at least MIN_CROWN_M2 inside the suburb
# Treetops come from the pipeline's per-tile cache (cache/treetops/) when it is there, so
# they are exactly the trees the rule counted; otherwise they are found in the suburb's
# raster (which can differ slightly at the suburb's edge).
#   poly: the suburb (sf, EPSG:3857); r: canopy heights over it (from canopy_over()).
suburb_tree_layers <- function(poly, r, tree_dir = "cache/treetops") {
  lat <- y_to_lat(mean(sf::st_bbox(poly)[c("ymin", "ymax")]))
  k <- merc_k(lat)
  m <- terra::mask(r, terra::vect(poly))
  can <- terra::classify(m >= CANOPY_M, cbind(0, NA))
  cp <- terra::as.polygons(can, dissolve = TRUE)
  canopy <- NULL
  if (nrow(cp)) {
    cp <- suppressWarnings(sf::st_cast(sf::st_as_sf(cp)[, 0], "POLYGON"))
    cp <- sf::st_simplify(cp, dTolerance = terra::res(r)[1], preserveTopology = TRUE)
    cp <- cp[as.numeric(sf::st_area(cp)) * k^2 >= 4, ]  # drop specks under 4 m2 of ground
    canopy <- sf::st_transform(cp, 4326)
  }

  z <- canopy_zoom_for(lat)
  tiles <- tiles_covering(poly, z)
  f <- file.path(tree_dir, sprintf("%d_%d_%d.rds", z, tiles$tx, tiles$ty))
  tops <- if (all(file.exists(f))) do.call(rbind, lapply(f, readRDS)) else find_trees(r, lat)$trees
  tops <- tops[tops$crown_m2 >= MIN_CROWN_M2, c("x", "y", "height", "crown_m2")]
  trees <- NULL
  if (nrow(tops)) {
    trees <- sf::st_as_sf(tops, coords = c("x", "y"), crs = 3857)
    trees <- trees[lengths(sf::st_intersects(trees, poly)) > 0, ]
    trees$tip <- sprintf("Tree · %.0f m tall · crown %.0f m²", trees$height, trees$crown_m2)
    trees <- sf::st_transform(trees[, "tip"], 4326)
  }
  list(canopy = canopy, trees = trees, n_trees = if (is.null(trees)) 0L else nrow(trees),
       canopy_pct = 100 * mean(terra::values(m, mat = FALSE) >= CANOPY_M, na.rm = TRUE))
}
