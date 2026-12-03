# Tree canopy cover from wedge-api /tiff/trees (Meta canopy height map, ~1 m pixels).
# Thresholds are in R/config.R.

wedge_url <- function() {
  u <- Sys.getenv("WEDGE_API_URL", "")
  if (nzchar(u) && u != "...") u else NA_character_
}

# Cache file for the tile centred on lat/lon. Tiles are keyed by location, not by sample
# number, so changing the sampling controls never reuses a tile for the wrong place.
tile_path <- function(lat, lon, dir = "cache/trees") {
  file.path(dir, sprintf("%.6f_%.6f.tif", lat, lon))
}

# Requested centre (lon/lat) of every cached tile. Centres are recorded in
# <dir>/index.csv when a tile is downloaded; that matters because wedge-api clips tiles
# that cross a Meta source-tile border, so a clipped tile's extent is not centred on the
# home. Tiles missing from index.csv fall back to the centre of their extent.
tile_index <- function(dir = "cache/trees") {
  f <- list.files(dir, pattern = "\\.tif$", full.names = TRUE)
  csv <- file.path(dir, "index.csv")
  known <- if (file.exists(csv)) utils::read.csv(csv) else data.frame(path = character(), lon = numeric(), lat = numeric())
  known <- known[known$path %in% f, ]
  rest <- setdiff(f, known$path)
  if (!length(rest)) return(known)
  ctr <- t(vapply(rest, function(p) {
    e <- as.vector(terra::ext(terra::rast(p)))
    c((e[1] + e[2]) / 2, (e[3] + e[4]) / 2)
  }, numeric(2)))
  ll <- sf::st_coordinates(sf::st_transform(sf::st_as_sf(data.frame(x = ctr[, 1], y = ctr[, 2]),
                                                         coords = c("x", "y"), crs = 3857), 4326))
  rbind(known, data.frame(path = rest, lon = ll[, 1], lat = ll[, 2], row.names = NULL))
}

# Record the requested centre of downloaded tiles in <dir>/index.csv.
add_to_tile_index <- function(paths, lon, lat, dir = "cache/trees") {
  csv <- file.path(dir, "index.csv")
  utils::write.table(data.frame(path = paths, lon = lon, lat = lat), csv, sep = ",",
                     row.names = FALSE, col.names = !file.exists(csv), append = file.exists(csv))
}

# For each lon/lat, the cached tile centred within `tol_m` of it, or NA.
find_tiles <- function(lon, lat, index, tol_m = 2) {
  if (!nrow(index)) return(rep(NA_character_, length(lon)))
  a <- sf::st_as_sf(data.frame(lon, lat), coords = c("lon", "lat"), crs = 4326) |> sf::st_transform(METRIC_CRS)
  b <- sf::st_as_sf(index, coords = c("lon", "lat"), crs = 4326) |> sf::st_transform(METRIC_CRS)
  nn <- sf::st_nearest_feature(a, b)
  d <- as.numeric(sf::st_distance(a, b[nn, ], by_element = TRUE))
  ifelse(d <= tol_m, index$path[nn], NA_character_)
}

tree_tile_request <- function(lat, lon, radius = TILE_RADIUS_M) {
  httr2::request(wedge_url()) |>
    httr2::req_url_path("/tiff/trees") |>
    httr2::req_body_json(list(lat = lat, lon = lon, radius = radius)) |>
    httr2::req_retry(max_tries = 4, backoff = function(i) 5 * i,
                     is_transient = function(resp) httr2::resp_status(resp) %in% c(429, 500, 502, 503, 504)) |>
    httr2::req_timeout(600)
}

# Download canopy-height GeoTIFFs centred on each lat/lon, a few at a time.
# Files that already exist are skipped, so an interrupted run can be resumed.
# Returns the paths that failed.
fetch_tree_tiles <- function(lat, lon, paths, radius = TILE_RADIUS_M, max_active = 4, chunk = 200) {
  todo <- which(!file.exists(paths))
  message(length(todo), " of ", length(paths), " tiles to download")
  failed <- character()
  for (ch in split(todo, ceiling(seq_along(todo) / chunk))) {
    dir.create(unique(dirname(paths[ch])), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(paths[ch], ".part")
    reqs <- Map(tree_tile_request, lat[ch], lon[ch], radius)
    resps <- httr2::req_perform_parallel(reqs, paths = tmp, on_error = "continue",
                                         max_active = max_active, progress = FALSE)
    ok <- vapply(resps, function(r) inherits(r, "httr2_response") &&
                   httr2::resp_content_type(r) == "image/tiff", logical(1))
    file.rename(tmp[ok], paths[ch][ok])
    if (any(ok)) add_to_tile_index(paths[ch][ok], lon[ch][ok], lat[ch][ok], dirname(paths[ch][ok][1]))
    unlink(tmp[!ok])
    failed <- c(failed, paths[ch][!ok])
    message(sum(file.exists(paths)), "/", length(paths), " tiles (", length(failed), " failed)")
  }
  failed
}

# Count canopy / valid pixels of the tiles inside the suburb polygon.
canopy_cover_for_suburb <- function(tile_paths, suburb_geom) {
  canopy <- 0; valid <- 0; total <- 0
  for (p in tile_paths) {
    if (!file.exists(p)) next
    r <- terra::rast(p)
    poly <- terra::vect(sf::st_transform(suburb_geom, terra::crs(r)))
    v <- terra::values(terra::mask(r, poly), mat = FALSE)
    inside <- terra::values(terra::rasterize(poly, r, field = 1, touches = FALSE), mat = FALSE)
    v <- v[!is.na(inside)]
    total <- total + length(v)
    ok <- !is.na(v)
    valid <- valid + sum(ok)
    canopy <- canopy + sum(v[ok] >= CANOPY_M)
  }
  data.frame(
    tree_cover_pct = if (valid > 0) 100 * canopy / valid else NA_real_,
    valid_px = valid,
    valid_px_share = if (total > 0) valid / total else NA_real_
  )
}

# ---- 3-30-300 rule (Konijnendijk 2023) -------------------------------------------
# "3": trees in view from home, measured as in the Dutch method the paper cites:
#      trees within VIEW_M (30 m) of the home with a crown of at least MIN_CROWN_M2 (25 m2).
# "30": tree canopy share within NEIGHBOURHOOD_M (150 m) of the home.

# Ground size of a pixel in metres. Tiles come in Web Mercator (EPSG:3857), whose
# metres are stretched by 1 / cos(latitude).
ground_scale <- function(r, lat) {
  if (grepl("3857|Pseudo-Mercator", terra::crs(r, describe = TRUE)$code %||% terra::crs(r))) cos(lat * pi / 180) else 1
}

# Individual trees around one home from a canopy height tile centred on it.
# Returns the number of trees with a crown >= MIN_CROWN_M2 whose top lies within VIEW_M,
# and the canopy share within NEIGHBOURHOOD_M.
home_tree_metrics <- function(tile, lon, lat) {
  r <- terra::rast(tile)
  k <- ground_scale(r, lat)
  home <- terra::project(terra::vect(cbind(lon, lat), crs = "EPSG:4326"), terra::crs(r))
  hxy <- terra::crds(home)

  # neighbourhood canopy share within NEIGHBOURHOOD_M
  xy <- terra::xyFromCell(r, seq_len(terra::ncell(r)))
  d_all <- sqrt((xy[, 1] - hxy[1])^2 + (xy[, 2] - hxy[2])^2) * k
  v <- terra::values(r, mat = FALSE)
  inn <- d_all <= NEIGHBOURHOOD_M & !is.na(v)
  # tiles crossing a Meta source-tile border are only partly filled by wedge-api:
  # need at least half of the neighbourhood circle
  circle_px <- pi * NEIGHBOURHOOD_M^2 / (prod(terra::res(r)) * k^2)
  canopy_nbhd <- if (sum(inn) >= 0.5 * circle_px) 100 * mean(v[inn] >= CANOPY_M) else NA_real_

  # trees: work on a window big enough to hold whole crowns near the buffer edge
  half <- (VIEW_M + 15) / k
  e <- terra::ext(hxy[1] - half, hxy[1] + half, hxy[2] - half, hxy[2] + half)
  re <- as.vector(terra::ext(r))
  if (e$xmin < re[1] || e$xmax > re[2] || e$ymin < re[3] || e$ymax > re[4]) {
    return(data.frame(trees_30m = NA_integer_, canopy_nbhd = canopy_nbhd)) # partial tile
  }
  w <- terra::crop(r, e)
  sm <- terra::focal(w, w = 3, fun = "mean", na.rm = TRUE)
  mx <- terra::focal(sm, w = 5, fun = "max", na.rm = TRUE)
  sv <- terra::values(sm, mat = FALSE)
  is_top <- which(!is.na(sv) & sv >= CANOPY_M & sv >= terra::values(mx, mat = FALSE))
  if (!length(is_top)) return(data.frame(trees_30m = 0L, canopy_nbhd = canopy_nbhd))

  # crowns: canopy pixels go to the nearest treetop in the same canopy patch
  can <- terra::ifel(w >= CANOPY_M, 1, NA)
  pid <- terra::values(terra::patches(can, directions = 4), mat = FALSE)
  cxy <- terra::xyFromCell(w, seq_len(terra::ncell(w)))
  tops <- data.frame(cell = is_top, x = cxy[is_top, 1], y = cxy[is_top, 2], patch = pid[is_top])
  # flat-topped crowns give several equal maxima side by side: keep one per 3 m
  tops <- tops[!is.na(tops$patch), ]
  keep <- rep(TRUE, nrow(tops))
  for (i in seq_len(nrow(tops))) if (keep[i]) {
    near <- which(sqrt((tops$x - tops$x[i])^2 + (tops$y - tops$y[i])^2) * k < 3)
    keep[setdiff(near, i)] <- FALSE
  }
  tops <- tops[keep, ]
  crown_px <- integer(nrow(tops))
  for (p in unique(tops$patch)) {
    ti <- which(tops$patch == p)
    pc <- which(pid == p)
    if (length(ti) == 1) { crown_px[ti] <- length(pc); next }
    d2 <- outer(cxy[pc, 1], tops$x[ti], "-")^2 + outer(cxy[pc, 2], tops$y[ti], "-")^2
    crown_px[ti] <- tabulate(max.col(-d2, ties.method = "first"), nbins = length(ti))
  }
  px_m2 <- prod(terra::res(w)) * k^2
  dist_home <- sqrt((tops$x - hxy[1])^2 + (tops$y - hxy[2])^2) * k
  n <- sum(dist_home <= VIEW_M & crown_px * px_m2 >= MIN_CROWN_M2)
  data.frame(trees_30m = n, canopy_nbhd = canopy_nbhd)
}
