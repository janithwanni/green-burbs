# Trees and canopy for every home and suburb, from a canopy-height mosaic covering all the
# suburbs (R/trees.R). docs/METHODS.md (section 5) explains the method.
#   1. fetch the mosaic tiles (wedge-api; cached in cache/canopy/)
#   2. find every tree in every tile (cached in cache/treetops/, shared by all regions)
#   3. count canopy and valid pixels on a ~7.5 m grid
#   4. per home point: trees within VIEW_M, canopy within NEIGHBOURHOOD_M
#   5. per suburb: canopy across the whole suburb
#
# GB_ALLOW_MISSING_TREES=1 builds from the tiles already downloaded, without fetching the
# rest: homes and suburbs whose canopy isn't fully downloaded get no tree measures (NA),
# and a tile's trees are only found (and cached) once all its neighbours are there.
source("data-raw/_setup.R")
allow_missing <- cfg("ALLOW_MISSING_TREES", FALSE)

suburbs <- readRDS(data_path("suburbs.rds"))
points <- readRDS(cache_path("points.rds"))

# 1. mosaic tiles covering every suburb, plus a margin for neighbourhoods at the edge
tiles <- tiles_covering(sf::st_buffer(suburbs, NEIGHBOURHOOD_M + 50))
paths <- canopy_tile_path(tiles$tx, tiles$ty)
need <- sum(!file.exists(paths))
message(nrow(tiles), " canopy tiles cover the suburbs; ", need, " to download")
if (need && !allow_missing) {
  if (is.na(wedge_url())) stop(need, " canopy tiles are missing and WEDGE_API_URL is not set (see .Renviron.example).")
  failed <- fetch_canopy_tiles(tiles)
  if (length(failed)) stop(length(failed), " canopy tiles failed; rerun the script to retry them")
}
have <- file.exists(paths)
if (!all(have)) warning(sum(!have), " of ", nrow(tiles), " canopy tiles are missing: their homes and suburbs get no tree measures")
# a tile is usable for trees when it and every neighbour in the set are downloaded
key <- paste(tiles$tx, tiles$ty)
nb_ok <- vapply(seq_len(nrow(tiles)), function(i) {
  nb <- paste(tiles$tx[i] + rep(-1:1, 3), tiles$ty[i] + rep(-1:1, each = 3))
  all(have[match(nb[nb %in% key], key)])
}, logical(1))
usable <- have & nb_ok
mosaic_file <- mosaic_path()
invisible(terra::vrt(paths[have], filename = mosaic_file, overwrite = TRUE))

# 2. trees, tile by tile, in parallel (each worker opens the mosaic itself)
dir.create("cache/treetops", showWarnings = FALSE)
tree_paths <- file.path("cache/treetops", sub("\\.tif$", ".rds", basename(paths)))
todo <- which(usable & !file.exists(tree_paths))
message("Finding trees in ", length(todo), " tiles...")
t0 <- Sys.time()
invisible(parallel::mclapply(todo, function(i) {
  mos <- terra::rast(mosaic_file)
  saveRDS(detect_trees_tile(mos, tiles[i, ]), tree_paths[i])
  NULL
}, mc.cores = TREE_WORKERS))
if (!all(file.exists(tree_paths[usable]))) stop("Tree detection failed for ", sum(!file.exists(tree_paths[usable])), " tiles; rerun to retry")
trees <- do.call(rbind, lapply(tree_paths[usable], readRDS))
message(sprintf("%s treetops (%s with a crown of %g m2 or more) in %.1f min",
                format(nrow(trees), big.mark = ","), format(sum(trees$crown_m2 >= MIN_CROWN_M2), big.mark = ","),
                MIN_CROWN_M2, as.numeric(difftime(Sys.time(), t0, units = "mins"))))
saveRDS(trees, cache_path("treetops.rds"))

# 3. canopy and valid pixel counts on the coarse grid (rebuilt when tiles are added)
readLines_count <- function(f) {
  f <- paste0(f, ".tiles")
  if (file.exists(f)) as.integer(readLines(f, warn = FALSE)) else NA_integer_
}
mos <- terra::rast(mosaic_file)
counts_file <- cache_path("canopy_counts.tif")
if (!file.exists(counts_file) || any(file.mtime(paths[have]) > file.mtime(counts_file)) ||
    !identical(readLines_count(counts_file), sum(have))) {
  cnt <- lapply(which(have), function(i) canopy_counts_tile(mos, tiles[i, ]))
  terra::merge(terra::sprc(cnt), filename = counts_file, overwrite = TRUE,
               wopt = list(datatype = "INT1U", names = c("canopy", "valid")))
  writeLines(as.character(sum(have)), paste0(counts_file, ".tiles"))
}
counts <- terra::rast(counts_file)

# 4. per home point (every home is inside a suburb, and the mosaic reaches 200 m beyond
#    them, so the 30 m circle is always covered)
xy <- sf::st_coordinates(sf::st_transform(points, 3857))
point_trees <- data.frame(
  point_id = points$point_id,
  trees_30m = trees_within(trees, xy[, 1], xy[, 2]),
  canopy_nbhd = canopy_share_at(counts, xy[, 1], xy[, 2])
)
# With tiles missing: a home is measured only when every tile under its 30 m tree window
# (with crowns, 45 m) is usable, and every tile under its 150 m circle is downloaded.
covered_by <- function(r_m, ok) {
  h <- r_m / merc_k(y_to_lat(xy[, 2]))
  s <- tile_size_3857()
  all_ok <- rep(TRUE, nrow(xy))
  for (dx in c(-1, 1)) for (dy in c(-1, 1)) {
    k <- paste(floor((xy[, 1] + dx * h + WEB_MERC_HALF) / s), floor((WEB_MERC_HALF - (xy[, 2] + dy * h)) / s))
    all_ok <- all_ok & (k %in% key[ok])
  }
  all_ok
}
if (!all(have)) {
  point_trees$trees_30m[!covered_by(VIEW_M + 15, usable)] <- NA_integer_
  point_trees$canopy_nbhd[!covered_by(NEIGHBOURHOOD_M, have)] <- NA_real_
}
attr(point_trees, "settings") <- pipeline_settings()[c("TREE_PROVIDER", "CANOPY_TILE_ZOOM", "CANOPY_M", "VIEW_M",
                                                       "MIN_CROWN_M2", "NEIGHBOURHOOD_M", "CANOPY_AGG")]
attr(point_trees, "n_trees") <- c(all = nrow(trees), counted = sum(trees$crown_m2 >= MIN_CROWN_M2))
attr(point_trees, "canopy_tiles") <- c(total = nrow(tiles), missing = sum(!have))
print(summary(point_trees[, c("trees_30m", "canopy_nbhd")]))
saveRDS(point_trees, cache_path("point_trees.rds"))

# 5. per suburb: canopy and valid counts of the coarse cells whose centre is in the suburb
zones <- terra::rasterize(terra::vect(sf::st_transform(suburbs, 3857)), counts, field = seq_len(nrow(suburbs)))
z <- terra::zonal(counts, zones, fun = "sum", na.rm = TRUE)
names(z) <- c("i", "canopy", "valid")
tree_cover <- data.frame(suburb_id = suburbs$suburb_id[z$i],
                         tree_cover_pct = 100 * z$canopy / z$valid,
                         valid_px = z$valid)
# a suburb not fully covered by downloaded tiles gets no canopy figure
if (!all(have)) {
  e <- tile_extent(tiles$tx, tiles$ty)
  tp <- sf::st_sfc(lapply(seq_len(nrow(e)), function(i) sf::st_polygon(list(rbind(
    c(e$xmin[i], e$ymin[i]), c(e$xmax[i], e$ymin[i]), c(e$xmax[i], e$ymax[i]), c(e$xmin[i], e$ymax[i]),
    c(e$xmin[i], e$ymin[i]))))), crs = 3857)
  hit <- sf::st_intersects(sf::st_transform(suburbs, 3857), tp)
  full <- vapply(hit, function(i) all(have[i]), logical(1))
  tree_cover$tree_cover_pct[!full[match(tree_cover$suburb_id, suburbs$suburb_id)]] <- NA_real_
}
print(summary(tree_cover$tree_cover_pct))
saveRDS(tree_cover, data_path("tree_cover.rds"))
