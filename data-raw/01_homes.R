# Suburbs, and every home in them: address points that pass the filters in
# select_homes() (R/addresses.R). docs/METHODS.md (section 1) explains each filter.
source("data-raw/_setup.R")

suburbs <- read_suburbs()

# Addresses, downloaded in small cells (cached in cache/<region>/addresses/)
cells <- address_cells(suburbs)
addr <- fetch_addresses(cells)
message(format(nrow(addr), big.mark = ","), " ", ADDRESS_SOURCES[[RG$addresses]]$name, " points in ", nrow(cells), " cells")

# 2021 mesh blocks and their Census dwelling counts
mb <- fetch_mesh_blocks(sf::st_bbox(sf::st_transform(suburbs, 4326)))
counts <- read_mb_counts()

sel <- select_homes(addr, suburbs, mb, counts)
print(sel$steps)
hp <- home_points(sel$homes)
points <- sf::st_as_sf(hp$points, coords = c("lon", "lat"), crs = 4326, remove = FALSE) |>
  sf::st_transform(METRIC_CRS)

# Check: homes per suburb against the dwellings the 2021 Census counted there (mesh
# blocks are assigned to the suburb that holds their centre)
mbm <- sf::st_transform(mb, METRIC_CRS)
ctr <- suppressWarnings(sf::st_point_on_surface(sf::st_geometry(mbm)))
mb_sub <- suburbs$suburb_id[vapply(sf::st_intersects(ctr, suburbs), function(i) if (length(i)) i[1] else NA_integer_, integer(1))]
census <- tapply(counts$dwellings[match(mbm$mb_code_2021, counts$mb_code_2021)], mb_sub, sum, na.rm = TRUE)
suburbs$census_dwellings <- as.integer(census[suburbs$suburb_id])
suburbs$census_dwellings[is.na(suburbs$census_dwellings)] <- 0L
suburbs$n_homes <- as.integer(table(factor(sel$homes$suburb_id, levels = suburbs$suburb_id)))
ratio <- suburbs$n_homes / pmax(suburbs$census_dwellings, 1)
message(sprintf("Homes: %s at %s points. 2021 Census dwellings in the same suburbs: %s (homes / dwellings = %.2f; per suburb median %.2f, 10-90%% %.2f-%.2f)",
                format(nrow(sel$homes), big.mark = ","), format(nrow(points), big.mark = ","),
                format(sum(suburbs$census_dwellings), big.mark = ","), nrow(sel$homes) / sum(suburbs$census_dwellings),
                median(ratio), quantile(ratio, .1), quantile(ratio, .9)))

attr(points, "settings") <- pipeline_settings()[c("MAX_CBD_KM", "NON_DWELLING_UNITS", "HOUSING_MB_CATEGORIES")]
attr(points, "home_steps") <- sel$steps
attr(points, "n_homes") <- nrow(sel$homes)
saveRDS(suburbs, data_path("suburbs.rds"))
saveRDS(points, cache_path("points.rds"))   # large, so kept out of data/; steps 3-5 read it
# every home address and the point it is at (large, so kept out of data/)
homes <- cbind(sf::st_drop_geometry(sel$homes), point_id = hp$home_point$point_id)
saveRDS(homes, cache_path("home_addresses.rds"))
