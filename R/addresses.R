# Homes: address points from each state's public ArcGIS feature service.
#   Victoria:   Vicmap Address (Victorian Government, CC BY 4.0)
#   Queensland: Property address Queensland (Queensland Government, CC BY 4.0), the
#               Addresses layer of the QSCF land parcel property framework
# docs/METHODS.md (section 1) explains which addresses count as homes.
#
# Each source is downloaded as is (cached per cell), then mapped onto one schema that
# select_homes() works on:
#   pfi          address id
#   ezi_address  the address as text ("1/12 SMITH STREET SUBURB 3000")
#   status_ok    a current, primary address (Vicmap: approved; Queensland: primary, not an alias)
#   has_number   has a house number and road name
#   blg_unit_type  unit type code (both states use the same codes)
#   point_pref   the preferred point when one address has two (Vicmap: virtual point;
#                Queensland: property centroid)
ADDRESS_SOURCES <- list(
  vicmap = list(
    name = "Vicmap Address",
    url = paste0("https://services-ap1.arcgis.com/P744lA0wf4LlBZ84/arcgis/rest/",
                 "services/Vicmap_Address/FeatureServer/0/query"),
    oid = "OBJECTID", page = 2000,
    fields = c("pfi", "property_pfi", "ezi_address", "is_primary", "property_status",
               "geocode_feature", "address_class", "blg_unit_type", "building_name",
               "complex_name", "distance_related_flag", "outside_property", "hsa_flag",
               "locality_name", "mesh_block", "lga_code"),
    normalise = function(a) {
      data.frame(pfi = as.character(a$pfi), ezi_address = a$ezi_address,
                 status_ok = a$property_status %in% "A", has_number = a$address_class %in% "S",
                 blg_unit_type = a$blg_unit_type, point_pref = a$geocode_feature %in% "V",
                 lon = a$lon, lat = a$lat)
    }
  ),
  qld = list(
    name = "Property address Queensland",
    url = paste0("https://spatial-gis.information.qld.gov.au/arcgis/rest/services/",
                 "PlanningCadastre/QSCF_LandParcelPropertyFramework/FeatureServer/0/query"),
    oid = "objectid", page = 4000,
    fields = c("address_pid", "address", "address_status", "address_standard", "geocode_type",
               "unit_type", "unit_number", "street_number", "street_name", "lot", "plan",
               "property_name", "locality", "local_authority"),
    normalise = function(a) {
      data.frame(pfi = as.character(a$address_pid), ezi_address = sub(" QLD$", "", a$address),
                 status_ok = a$address_status %in% "P",
                 has_number = !is.na(a$street_number) & nzchar(a$street_number) &
                   !is.na(a$street_name) & nzchar(a$street_name),
                 blg_unit_type = a$unit_type, point_pref = a$geocode_type %in% "PC",
                 lon = a$lon, lat = a$lat)
    }
  )
)

# Square cells (in degrees) covering the suburbs. The service times out on one query over
# the whole study area but answers a ~1 km cell in about a second.
address_cells <- function(suburbs, cell_deg = ADDRESS_CELL_DEG) {
  s <- sf::st_transform(suburbs, 4326)
  g <- sf::st_make_grid(s, cellsize = cell_deg)
  g <- g[lengths(sf::st_intersects(g, sf::st_union(s))) > 0]
  bb <- t(vapply(g, function(x) as.numeric(sf::st_bbox(x)), numeric(4)))
  data.frame(cell = seq_len(nrow(bb)), xmin = bb[, 1], ymin = bb[, 2], xmax = bb[, 3], ymax = bb[, 4])
}

# Pages are keyed on the object id (id > the last one seen) rather than resultOffset: the
# Vicmap service rejects offsets of 50,000 or more, and the CBD cells hold more than that.
address_page_request <- function(cell, after_oid, source) {
  httr2::request(source$url) |>
    httr2::req_url_query(
      where = sprintf("%s > %.0f", source$oid, after_oid),
      geometry = sprintf("%.6f,%.6f,%.6f,%.6f", cell$xmin, cell$ymin, cell$xmax, cell$ymax),
      geometryType = "esriGeometryEnvelope", inSR = 4326, spatialRel = "esriSpatialRelIntersects",
      outFields = paste(c(source$oid, source$fields), collapse = ","), outSR = 4326,
      returnGeometry = "true", orderByFields = source$oid, resultRecordCount = source$page, f = "json"
    ) |>
    httr2::req_retry(max_tries = 5, backoff = function(i) 3 * i) |>
    httr2::req_timeout(180)
}

parse_address_page <- function(resp) {
  j <- jsonlite::fromJSON(httr2::resp_body_string(resp))
  if (!is.null(j$error)) stop("Address query failed: ", j$error$message, " ",
                              paste(j$error$details, collapse = " "))
  n <- length(j$features$attributes[[1]])
  list(n = n, more = isTRUE(j$exceededTransferLimit) && n > 0,
       data = if (n) cbind(j$features$attributes, lon = j$features$geometry$x, lat = j$features$geometry$y))
}

# Download every cell, caching each to <dir>/cell_<n>.rds so an interrupted run resumes.
# Cells are fetched `workers` at a time; each round asks every active cell for its next page.
# Returns one data.frame of unique addresses (points on a cell border are fetched twice),
# mapped onto the common schema (see ADDRESS_SOURCES).
fetch_addresses <- function(cells, dir = cache_path("addresses"), workers = 6, source = ADDRESS_SOURCES[[RG$addresses]]) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, sprintf("cell_%04d.rds", cells$cell))
  queue <- which(!file.exists(path))
  message(length(queue), " of ", nrow(cells), " address cells to download")
  active <- list() # cell index -> list(last = OBJECTID, pages = list())
  done <- 0
  while (length(queue) || length(active)) {
    while (length(active) < workers && length(queue)) {
      active[[as.character(queue[1])]] <- list(last = 0, pages = list())
      queue <- queue[-1]
    }
    ids <- as.integer(names(active))
    reqs <- lapply(ids, function(i) address_page_request(cells[i, ], active[[as.character(i)]]$last, source))
    resps <- httr2::req_perform_parallel(reqs, on_error = "continue", progress = FALSE)
    for (k in seq_along(ids)) {
      key <- as.character(ids[k])
      pg <- if (inherits(resps[[k]], "httr2_response")) tryCatch(parse_address_page(resps[[k]]), error = function(e) e) else resps[[k]]
      if (inherits(pg, "error")) { # leave the cell for a rerun
        warning("cell ", ids[k], " failed: ", conditionMessage(pg))
        active[[key]] <- NULL
        next
      }
      st <- active[[key]]
      if (pg$n) st$pages[[length(st$pages) + 1]] <- pg$data
      if (pg$more) {
        st$last <- max(pg$data[[source$oid]])
        active[[key]] <- st
      } else {
        saveRDS(if (length(st$pages)) do.call(rbind, st$pages) else data.frame(), path[ids[k]])
        active[[key]] <- NULL
        done <- done + 1
        if (done %% 50 == 0) message(sprintf("  %d cells done", done))
      }
    }
  }
  have <- file.exists(path)
  if (!all(have)) stop(sum(!have), " address cells are missing; rerun to retry them")
  a <- as.data.frame(data.table::rbindlist(lapply(path, readRDS), fill = TRUE))
  a <- source$normalise(a)
  a[!duplicated(a$pfi), ]
}

# ---- ABS mesh blocks -----------------------------------------------------------------
# 2021 mesh block polygons (ABS ASGS Edition 3, CC BY 4.0) from the ABS feature service,
# and the 2021 Census dwelling count of each (Mesh Block Counts, 2021). An address counts
# as a home only inside a mesh block where the Census counted at least one dwelling.
# Vicmap Address has its own mesh_block attribute, but about 15% of its codes are not
# 2021 codes, so addresses are matched to mesh blocks by location instead.
ABS_MB_URL <- "https://geo.abs.gov.au/arcgis/rest/services/ASGS2021/MB/FeatureServer/0/query"
ABS_MB_COUNTS_URL <- "https://www.abs.gov.au/census/guide-census-data/mesh-block-counts/2021/Mesh%20Block%20Counts%2C%202021.xlsx"

fetch_mesh_blocks <- function(bbox, path = cache_path("mb_2021.rds"), state = RG$abs_state) {
  if (file.exists(path)) return(readRDS(path))
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  out <- list(); last <- 0
  repeat {
    resp <- httr2::request(ABS_MB_URL) |>
      httr2::req_url_query(
        where = sprintf("objectid > %.0f AND state_code_2021 = '%s'", last, state),
        geometry = sprintf("%.6f,%.6f,%.6f,%.6f", bbox[["xmin"]], bbox[["ymin"]], bbox[["xmax"]], bbox[["ymax"]]),
        geometryType = "esriGeometryEnvelope", inSR = 4326, spatialRel = "esriSpatialRelIntersects",
        outFields = "objectid,mb_code_2021,mb_category_2021", outSR = 4326, orderByFields = "objectid",
        resultRecordCount = 2000, f = "geojson") |>
      httr2::req_retry(max_tries = 5, backoff = function(i) 3 * i) |>
      httr2::req_timeout(300) |>
      httr2::req_perform()
    page <- sf::st_read(httr2::resp_body_string(resp), quiet = TRUE)
    if (!nrow(page)) break
    out[[length(out) + 1]] <- page
    last <- max(page$objectid)
    if (nrow(page) < 2000) break
  }
  mb <- do.call(rbind, out)
  mb <- mb[!duplicated(mb$mb_code_2021), c("mb_code_2021", "mb_category_2021")]
  saveRDS(mb, path)
  mb
}

# Dwellings and people counted in each mesh block of the region's state at the 2021 Census.
read_mb_counts <- function(path = "cache/abs/mb_counts_2021.xlsx", sheets = RG$abs_sheets) {
  if (!file.exists(path)) {
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    httr2::request(ABS_MB_COUNTS_URL) |> httr2::req_perform(path = path)
  }
  # one or two sheets per state: Table 2 and 2.1 are Victoria, Table 3 and 3.1 Queensland
  d <- do.call(rbind, lapply(sheets, function(s) {
    x <- readxl::read_excel(path, sheet = s, skip = 6, col_types = "text")
    x[, 1:5]
  }))
  names(d) <- c("mb_code_2021", "mb_category", "area_km2", "dwellings", "persons")
  d <- d[grepl("^[0-9]{11}$", d$mb_code_2021), ]
  d$dwellings <- as.integer(d$dwellings)
  d$persons <- as.integer(d$persons)
  as.data.frame(d[, c("mb_code_2021", "mb_category", "dwellings", "persons")])
}

# ---- Which addresses are homes --------------------------------------------------------
# Applies the filters in docs/METHODS.md (section 1), in order, and records how many
# addresses each one removed.
#   addr: from fetch_addresses(); suburbs: sf in METRIC_CRS; mb: fetch_mesh_blocks();
#   counts: read_mb_counts()
# Returns list(homes = sf of home addresses in METRIC_CRS, steps = data.frame).
select_homes <- function(addr, suburbs, mb, counts) {
  steps <- data.frame(step = "Address points downloaded", kept = nrow(addr))
  log_step <- function(label, a) {
    steps[nrow(steps) + 1, ] <<- list(label, nrow(a))
    a
  }
  a <- sf::st_as_sf(addr, coords = c("lon", "lat"), crs = 4326, remove = FALSE)
  a <- sf::st_transform(a, METRIC_CRS)

  # 1. in one of the study suburbs
  hit <- sf::st_intersects(a, suburbs)
  a$suburb_id <- suburbs$suburb_id[vapply(hit, function(i) if (length(i)) i[1] else NA_integer_, integer(1))]
  a <- log_step("in one of the suburbs", a[!is.na(a$suburb_id), ])
  # 2. a current, primary address: approved, not proposed (Vicmap); primary, not an alias
  #    of another address (Queensland)
  a <- log_step("current primary address (not proposed, not an alias)", a[a$status_ok, ])
  # 3. a full street address: house number and road name. Vicmap's MISCELLANEOUS class
  #    is mostly bare road names (reserves, road frontages).
  a <- log_step("has a house number and road", a[a$has_number, ])
  # 4. not a unit type that is never a dwelling (shop, office, car space, store, ...)
  a <- log_step("unit type can be a dwelling", a[!a$blg_unit_type %in% NON_DWELLING_UNITS, ])
  # 5. in a 2021 mesh block where the Census counted at least one dwelling
  mbm <- sf::st_transform(mb, METRIC_CRS)
  hit <- sf::st_intersects(a, mbm)
  a$mb_code_2021 <- mbm$mb_code_2021[vapply(hit, function(i) if (length(i)) i[1] else NA_integer_, integer(1))]
  a$mb_category <- counts$mb_category[match(a$mb_code_2021, counts$mb_code_2021)]
  a$mb_dwellings <- counts$dwellings[match(a$mb_code_2021, counts$mb_code_2021)]
  a <- log_step("in a mesh block with dwellings (2021 Census)", a[a$mb_dwellings %in% seq_len(1e6), ])
  # 6. in a mesh block that is mainly not housing (commercial, industrial, education, ...),
  #    only unit addresses: the few dwellings there are flats and apartments, while plain
  #    street addresses are mostly the businesses. Primary Production blocks keep every
  #    address, since many were farmland in 2021 and are housing estates now.
  mixed <- !a$mb_category %in% HOUSING_MB_CATEGORIES & is.na(a$blg_unit_type)
  a <- log_step("in a mainly non-residential mesh block, a unit", a[!mixed, ])
  # 7. one point per address: some addresses have two points (two property records)
  a <- a[order(a$ezi_address, !a$point_pref, a$pfi), ]
  a <- log_step("one point per address", a[!duplicated(a$ezi_address), ])
  # 8. the base address of a unit development ("12 Smith St" when "1/12 Smith St",
  #    "2/12 Smith St", ... exist) is the lot, not another dwelling
  is_unit <- grepl("^[^ ]*/", a$ezi_address)
  street <- sub("^[^ ]*/", "", a$ezi_address)
  base_of_units <- !is_unit & street %in% street[is_unit]
  a <- log_step("not the base address of a unit development", a[!base_of_units, ])

  a$home_id <- a$pfi
  list(homes = a[, c("home_id", "ezi_address", "suburb_id", "blg_unit_type", "mb_code_2021",
                     "mb_category", "mb_dwellings", "lon", "lat")],
       steps = steps)
}

# Homes at the same point (units in one building) share every measure, so the measures
# are computed once per point. Returns one row per point with n_homes and a label.
home_points <- function(homes) {
  key <- sprintf("%.7f %.7f", homes$lon, homes$lat)
  first <- !duplicated(key)
  pts <- homes[first, c("suburb_id", "ezi_address", "lon", "lat")]
  pts$n_homes <- as.integer(table(factor(key, levels = key[first])))
  pts$point_id <- sprintf("p%07d", seq_len(nrow(pts)))
  homes$point_id <- pts$point_id[match(key, key[first])]
  # label: the street address, without the unit number when several homes share the point
  street <- sub("^[^ ]*/", "", pts$ezi_address)
  pts$label <- ifelse(pts$n_homes > 1, sprintf("%s (%d homes)", title_case(street), pts$n_homes),
                      title_case(pts$ezi_address))
  pts$ezi_address <- NULL
  list(points = pts[, c("point_id", "suburb_id", "n_homes", "label", "lon", "lat")],
       home_point = sf::st_drop_geometry(homes)[, c("home_id", "point_id")])
}
