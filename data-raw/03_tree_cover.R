# Trees and canopy for every home and suburb, from a canopy-height mosaic covering all the
# suburbs (R/trees.R). docs/METHODS.md (section 5) explains the method.
#   1. fetch the mosaic tiles (wedge-api; cached in cache/canopy/)
#   2. find every tree in every tile (cached in cache/treetops/, shared by all regions)
#   3. count canopy and valid pixels on a ~7.5 m grid
#   4. per home point: trees within VIEW_M, canopy within NEIGHBOURHOOD_M
#   5. per suburb: canopy across the whole suburb
source("data-raw/_setup.R")

suburbs <- readRDS(data_path("suburbs.rds"))
points <- readRDS(cache_path("points.rds"))

# 1. mosaic tiles covering every suburb, plus a margin for neighbourhoods at the edge
tiles <- tiles_covering(sf::st_buffer(suburbs, NEIGHBOURHOOD_M + 50))
paths <- canopy_tile_path(tiles$tx, tiles$ty)
need <- sum(!file.exists(paths))
message(nrow(tiles), " canopy tiles cover the suburbs; ", need, " to download")
if (need) {
  if (is.na(wedge_url())) stop(need, " canopy tiles are missing and WEDGE_API_URL is not set (see .Renviron.example).")
  failed <- fetch_canopy_tiles(tiles)
  if (length(failed)) stop(length(failed), " canopy tiles failed; rerun the script to retry them")
}
mosaic_file <- mosaic_path()
invisible(terra::vrt(paths, filename = mosaic_file, overwrite = TRUE))

# 2. trees, tile by tile, in parallel (each worker opens the mosaic itself)
dir.create("cache/treetops", showWarnings = FALSE)
tree_paths <- file.path("cache/treetops", sub("\\.tif$", ".rds", basename(paths)))
todo <- which(!file.exists(tree_paths))
message("Finding trees in ", length(todo), " tiles...")
t0 <- Sys.time()
invisible(parallel::mclapply(todo, function(i) {
  mos <- terra::rast(mosaic_file)
  saveRDS(detect_trees_tile(mos, tiles[i, ]), tree_paths[i])
  NULL
}, mc.cores = TREE_WORKERS))
if (!all(file.exists(tree_paths))) stop("Tree detection failed for ", sum(!file.exists(tree_paths)), " tiles; rerun to retry")
trees <- do.call(rbind, lapply(tree_paths, readRDS))
message(sprintf("%s treetops (%s with a crown of %g m2 or more) in %.1f min",
                format(nrow(trees), big.mark = ","), format(sum(trees$crown_m2 >= MIN_CROWN_M2), big.mark = ","),
                MIN_CROWN_M2, as.numeric(difftime(Sys.time(), t0, units = "mins"))))
saveRDS(trees, cache_path("treetops.rds"))

# 3. canopy and valid pixel counts on the coarse grid
mos <- terra::rast(mosaic_file)
counts_file <- cache_path("canopy_counts.tif")
if (!file.exists(counts_file) || any(file.mtime(paths) > file.mtime(counts_file))) {
  cnt <- lapply(seq_len(nrow(tiles)), function(i) canopy_counts_tile(mos, tiles[i, ]))
  terra::merge(terra::sprc(cnt), filename = counts_file, overwrite = TRUE,
               wopt = list(datatype = "INT1U", names = c("canopy", "valid")))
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
attr(point_trees, "settings") <- pipeline_settings()[c("TREE_PROVIDER", "CANOPY_TILE_ZOOM", "CANOPY_M", "VIEW_M",
                                                       "MIN_CROWN_M2", "NEIGHBOURHOOD_M", "CANOPY_AGG")]
attr(point_trees, "n_trees") <- c(all = nrow(trees), counted = sum(trees$crown_m2 >= MIN_CROWN_M2))
print(summary(point_trees[, c("trees_30m", "canopy_nbhd")]))
saveRDS(point_trees, cache_path("point_trees.rds"))

# 5. per suburb: canopy and valid counts of the coarse cells whose centre is in the suburb
zones <- terra::rasterize(terra::vect(sf::st_transform(suburbs, 3857)), counts, field = seq_len(nrow(suburbs)))
z <- terra::zonal(counts, zones, fun = "sum", na.rm = TRUE)
names(z) <- c("i", "canopy", "valid")
tree_cover <- data.frame(suburb_id = suburbs$suburb_id[z$i],
                         tree_cover_pct = 100 * z$canopy / z$valid,
                         valid_px = z$valid)
print(summary(tree_cover$tree_cover_pct))
saveRDS(tree_cover, data_path("tree_cover.rds"))
