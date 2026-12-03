# Every tunable choice in the pipeline, in one place. docs/METHODS.md explains why each
# value was chosen. The scripts in data-raw/ save the values they used to
# data/settings.rds, and the app shows them.
#
# Any value marked [env] can be overridden for one run without editing this file, e.g.
#   GB_ALWAYS_USE_FRONTAGE=1 Rscript data-raw/run_all.R

.cfg_env <- environment()

cfg <- function(name, default) {
  v <- Sys.getenv(paste0("GB_", name), "")
  if (!nzchar(v)) return(default)
  if (is.logical(default)) return(toupper(v) %in% c("TRUE", "T", "1", "YES"))
  as.numeric(v)
}

# ---- Region --------------------------------------------------------------------------
# The pipeline builds one region per run, chosen with GB_REGION (default melbourne):
#   GB_REGION=brisbane Rscript data-raw/run_all.R
# Each region writes its own data/<region>/ and cache/<region>/; canopy tiles
# (cache/canopy/) and the ABS mesh block counts (cache/abs/) are shared.
REGIONS <- list(
  melbourne = list(
    name = "Melbourne", state = "Victoria", state_abbr = "VIC",
    cbd = c(144.9631, -37.8136),
    crs = 7855,                   # GDA2020 / MGA zone 55
    osm_url = "https://download.bbbike.org/osm/bbbike/Melbourne/Melbourne.osm.pbf",
    localities = "vicmap",        # Vicmap localities (data-raw/localities.geojson)
    addresses = "vicmap",         # Vicmap Address
    abs_state = "2", abs_sheets = c("Table 2", "Table 2.1")
  ),
  brisbane = list(
    name = "Brisbane", state = "Queensland", state_abbr = "QLD",
    cbd = c(153.0260, -27.4705),
    crs = 7856,                   # GDA2020 / MGA zone 56
    osm_url = "https://download.bbbike.org/osm/bbbike/Brisbane/Brisbane.osm.pbf",
    localities = "qld",           # Queensland locality boundaries
    addresses = "qld",            # Queensland property addresses
    abs_state = "3", abs_sheets = c("Table 3", "Table 3.1")
  )
)
REGION <- Sys.getenv("GB_REGION", "melbourne")
if (!REGION %in% names(REGIONS)) stop("GB_REGION must be one of: ", paste(names(REGIONS), collapse = ", "))
RG <- REGIONS[[REGION]]
DATA_DIR <- file.path("data", REGION)
CACHE_DIR <- file.path("cache", REGION)
data_path <- function(...) file.path(DATA_DIR, ...)
cache_path <- function(...) file.path(CACHE_DIR, ...)

# ---- Study area -------------------------------------------------------------------
CBD_LONLAT <- RG$cbd
METRIC_CRS <- RG$crs            # GDA2020 / MGA, metres
MAX_CBD_KM <- 25                # suburbs whose centre is within this of the CBD

# ---- Homes: address points -----------------------------------------------------------------
# Every home is a real address (Vicmap Address in Victoria, Queensland property addresses
# in Queensland). docs/METHODS.md (section 1) explains which addresses count as homes.
# Unit types that are never a dwelling are dropped (both states use the same codes):
NON_DWELLING_UNITS <- c(
  "ANT", "ATM", "BBOX", "BBQ", "BERT", "BLDG", "BTSD", "CAGE", "CARP", "CARS", "CARW", "CLUB",
  "COOL", "CTYD", "FCTY", "GATE", "GRGE", "HALL", "HELI", "HNGR", "JETY", "KSK", "LBBY", "LOT",
  "LSE", "MBTH", "OFFC", "PSWY", "REST", "RESV", "RPTN", "SE", "SHCS", "SHED", "SHOP", "SHRM",
  "SIGN", "STLL", "STOR", "SUBS", "TNCY", "VLT", "WARD", "WC", "WHSE", "WKSH")
# Mesh block categories where every address that passes the other filters is a home. In
# other categories (commercial, industrial, education, ...) only unit addresses are.
HOUSING_MB_CATEGORIES <- c("Residential", "Primary Production")
ADDRESS_CELL_DEG <- 0.02        # download cell size; the service times out on bigger queries

# ---- Green space ("300") ------------------------------------------------------------
MIN_PARK_M2 <- 1000             # smaller parks are dropped entirely
GREEN_SPACE_M2 <- 10000         # target green space: at least 1 ha (WHO 2017)
PARK_M <- 300                   # rule: no more than 300 m walk from home
PARK_MERGE_M <- 2               # OSM pieces closer than this are one green space

# ---- Park entrances ---------------------------------------------------------------
# A walk ends at a park entrance, not at the nearest point on the park's edge.
# Entrance types, in order of preference:
#   gate   - an OSM gate / entrance node on the park edge
#   path   - a footpath, track or street that crosses or ends at the park edge
#   street - (fallback) open street frontage, only for parks with no gate or path
#   edge   - (last resort) points on the edge, only for parks no path or street reaches
WALK_HIGHWAYS <- c("footway", "path", "pedestrian", "steps", "track", "cycleway", "bridleway",
                   "living_street", "residential", "service", "unclassified", "road",
                   "tertiary", "tertiary_link", "secondary", "secondary_link",
                   "primary", "primary_link")      # motorways and trunk roads are excluded
ENTRANCE_BARRIERS <- c("gate", "entrance", "kissing_gate", "swing_gate", "turnstile",
                       "full-height_turnstile", "lift_gate", "bollard", "cycle_barrier",
                       "stile", "chain", "block", "motorcycle_barrier")
ENTRANCE_TAG_EXCLUDE <- c("garage", "home", "shop", "staircase", "service", "emergency")
ENTRANCE_NODE_M <- 10           # a gate / entrance node counts when this close to the edge
PATH_END_M <- 5                 # a path ending this close to the edge reaches it
FRONTAGE_M <- 20                # an edge point this close to a street is open street frontage
FRONTAGE_SPACING_M <- 25        # spacing of street and edge points along the park outline
ENTRANCE_MERGE_M <- 10          # entrances of one park closer than this are one entrance
ALWAYS_USE_FRONTAGE <- cfg("ALWAYS_USE_FRONTAGE", FALSE) # [env] add street frontage to every park

# ---- Walking network ---------------------------------------------------------------------
# Walks may also follow trunk roads, as GraphHopper's foot profile allows (motorways stay
# excluded); a trunk road crossing a park edge is still not an entrance.
ROUTE_HIGHWAYS <- c(WALK_HIGHWAYS, "trunk", "trunk_link")
MIN_NETWORK_NODES <- 200        # network pieces smaller than this that connect to nothing are dropped (as GraphHopper does)
NETWORK_BUFFER_M <- 3000        # the network extends this far beyond the suburbs

# ---- Routing ----------------------------------------------------------------------
# One shortest-path search over the walking network, started from every entrance of every
# 1 ha+ green space at once, gives every home its walk to the nearest entrance. Nothing is
# chosen by straight-line distance first, and there is no search radius.
WALK_KMH <- 5                   # walking speed for the minutes shown (GraphHopper's foot speed)
SNAP_WARN_M <- 25               # flag homes and entrances this far or further from the network
APP_ROUTES_PER_HOME <- 3        # walks drawn when a home is clicked: the best to each of the 3 closest parks
APP_CHOICES_PER_HOME <- 8       # parks listed per home in the app's "choices" table
APP_SEARCH_M <- 3000            # the app routes a clicked home over the network within this distance
GH_CHECK_HOMES <- cfg("GH_CHECK_HOMES", 2000) # [env] homes also routed with GraphHopper as a check (0 to skip)

# ---- Trees ("3" and "30") -------------------------------------------------------------
TREE_PROVIDER <- "metav2"       # wedge-api provider: Meta global canopy height map v2 (~1 m)
# Mosaic tiles: the coarsest Web Mercator zoom (14 or finer) whose tiles wedge-api can
# serve in one request at this latitude. wedge-api caps the half-width at 1,000 ground m;
# a zoom-14 tile is 966 m across half its width in Melbourne but 1,085 m in Brisbane, so
# Brisbane uses zoom 15 (~1.1 km squares, 1024 x 1024 px).
canopy_zoom_for <- function(lat, max_radius_m = 1000) {
  z <- 14
  while ((2 * 20037508.342789244 / 2^z) / 2 * cos(lat * pi / 180) > max_radius_m) z <- z + 1
  z
}
CANOPY_TILE_ZOOM <- canopy_zoom_for(RG$cbd[2])
CANOPY_DIR <- "cache/canopy"    # where mosaic tiles are cached (shared by all regions)
# The region's mosaic: a virtual raster of its tiles, kept beside them (it refers to them by
# relative path).
mosaic_path <- function(region = REGION) file.path(CANOPY_DIR, sprintf("mosaic_%s.vrt", region))
CANOPY_M <- 3                   # a pixel counts as tree canopy when canopy height >= this (m)
VIEW_M <- 30                    # buffer around the home for the "3 trees" rule
MIN_CROWN_M2 <- 25              # a tree counts when its crown is at least this large
NEIGHBOURHOOD_M <- 150          # radius used for the home's neighbourhood canopy
HOME_DETAIL_M <- 300            # app: canopy crop around a clicked home (>= NEIGHBOURHOOD_M + TREE_HALO_M)
TREE_HALO_M <- 40               # trees are found with this much of the neighbouring tiles around each tile
CANOPY_AGG <- 8                 # neighbourhood canopy is summed on cells of 8 x 8 pixels (~7.5 m)
MIN_VALID_SHARE <- 0.5          # neighbourhood canopy needs data for at least half its circle
TREE_WORKERS <- cfg("TREE_WORKERS", 4) # [env] tiles processed in parallel when finding trees

# Named list of the settings above, saved with the data so the app can show them.
pipeline_settings <- function() {
  nm <- c("REGION", "MAX_CBD_KM", "NON_DWELLING_UNITS", "HOUSING_MB_CATEGORIES",
          "MIN_PARK_M2", "GREEN_SPACE_M2", "PARK_M", "PARK_MERGE_M",
          "ENTRANCE_NODE_M", "PATH_END_M", "FRONTAGE_M", "FRONTAGE_SPACING_M",
          "ENTRANCE_MERGE_M", "ALWAYS_USE_FRONTAGE", "ROUTE_HIGHWAYS", "MIN_NETWORK_NODES",
          "WALK_KMH", "SNAP_WARN_M", "TREE_PROVIDER", "CANOPY_TILE_ZOOM",
          "CANOPY_M", "VIEW_M", "MIN_CROWN_M2", "NEIGHBOURHOOD_M", "CANOPY_AGG")
  mget(nm, envir = .cfg_env)
}
