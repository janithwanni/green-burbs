# How green is my suburb? Melbourne suburbs against the 3-30-300 rule
# (Konijnendijk 2023, doi:10.1007/s11676-022-01523-z):
#   3 trees in view of every home, 30% canopy in every neighbourhood,
#   no more than 300 m to a public green space.
# Reads only data/*.rds, built by data-raw/01..05.

library(shiny)
library(bslib)
library(mapgl)
library(sf)
sf_use_s2(FALSE)

suburbs <- readRDS("data/green_suburbs.rds")
parks <- readRDS("data/parks_ll.rds")
homes <- readRDS("data/homes.rds")
entrances <- readRDS("data/entrances_ll.rds")
choices <- readRDS("data/walk_choices.rds")   # per home: best entrance of each park routed, ranked
routes <- readRDS("data/walk_routes.rds")     # per home: walks to the 3 closest parks
settings <- readRDS("data/settings.rds")      # what the data was built with

# Suburbs use a blue scale so the green parks stay clearly visible on top
BLUES <- c("#f1f5fb", "#cfdcef", "#9fb9de", "#6b93c7", "#3f6ea9", "#1f4a80")
PARK_BIG <- "#2e9a47"   # green space >= 1 ha (counts for the 300 m rule)
PARK_SMALL <- "#9fd8a8" # smaller parks
ACCENT <- "#2e7d32"
RULE_COLS <- c("#c2410c", "#f59e0b", "#84cc16", "#15803d") # homes meeting 0..3 rules

# How a walk's end point was found; see docs/METHODS.md
ENTRANCE_TYPES <- c(gate = "Mapped gate or entrance", path = "Path or street meets the park edge",
                    street = "Open street frontage", edge = "Park edge (no path reaches it)",
                    inside = "Home is inside the green space")
# the same, as a phrase: "ending at ..."
ENTRANCE_PHRASE <- c(gate = "a mapped gate or entrance", path = "a point where a path or street meets the park edge",
                     street = "open street frontage (no path into this park is mapped)",
                     edge = "a point on the park edge (no path or street reaches this park)",
                     inside = "the green space itself")
ENTRANCE_SHORT <- c(gate = "via a gate", path = "via a path", street = "via street frontage",
                    edge = "via an edge point", inside = "inside")
ENTRANCE_COLS <- c(gate = "#7c3aed", path = "#0f766e", street = "#d97706", edge = "#6b7280")

fmt_m <- function(m) ifelse(m >= 1000, sprintf("%.1f km", m / 1000), sprintf("%.0f m", round(m, -1)))
fmt_min <- function(s) sprintf("%.0f min", pmax(1, round(s / 60)))
fmt_walk <- function(m, s) ifelse(m == 0, "Inside the green space", sprintf("%s walk · %s", fmt_m(m), fmt_min(s)))
fmt_pct <- function(x) sprintf("%.0f%%", x)
tick <- function(ok) if (isTRUE(ok)) "✓" else "✗"

# One entry per colour-by option
METRICS <- list(
  pct_all = list(label = "3-30-300", legend = "Homes meeting all three rules", stops = c(0, 20, 40, 60, 80, 100)),
  pct_3 = list(label = "3 trees", legend = "Homes with 3+ trees within 30 m", stops = c(0, 20, 40, 60, 80, 100)),
  tree_cover_pct = list(label = "30% canopy", legend = "Suburb tree canopy (target 30%)", stops = c(0, 10, 20, 30, 45, 60)),
  pct_300 = list(label = "300 m park", legend = "Homes within 300 m walk of a 1 ha+ green space", stops = c(0, 20, 40, 60, 80, 100))
)

for (k in names(METRICS)) {
  suburbs[[paste0("rank_", k)]] <- rank(-suburbs[[k]], ties.method = "min", na.last = "keep")
  suburbs[[paste0("tip_", k)]] <- sprintf("<b>%s</b><br>%s", suburbs$suburb_name, fmt_pct(suburbs[[k]]))
}
N <- nrow(suburbs)
all_bounds <- unname(st_bbox(suburbs))

fill_color <- function(k) {
  interpolate(column = k, values = METRICS[[k]]$stops, stops = BLUES, na_color = "#e5e5e5")
}

parks$kind <- ifelse(parks$is_1ha, "1 ha or more", "Under 1 ha")
parks$tip <- sprintf("<b>%s</b><br>%s%s", parks$name, parks$size,
                     ifelse(parks$is_1ha, " · counts for the 300 m rule", ""))

homes$tip <- sprintf(
  "<b>%d of 3 rules met</b><br>%s %s trees within 30 m<br>%s %s canopy within 150 m<br>%s %s to %s<br><i>Click to see how this was chosen</i>",
  homes$rules_met,
  vapply(homes$meets_3, tick, ""), ifelse(is.na(homes$trees_30m), "?", homes$trees_30m),
  vapply(homes$meets_30, tick, ""), ifelse(is.na(homes$canopy_nbhd), "?", fmt_pct(homes$canopy_nbhd)),
  vapply(homes$meets_300, tick, ""), ifelse(is.na(homes$walk_m), "?", fmt_m(homes$walk_m)), homes$park_name
)
homes$rules_met[is.na(homes$rules_met)] <- 0

# Walks: the GraphHopper path (solid) and the off-network legs at each end (dashed)
routes$suburb_id <- homes$suburb_id[match(routes$home_id, homes$home_id)]
routes$tip <- sprintf("<b>%s</b><br>%s<br>to: %s<br>choice %d for this home",
                      routes$park_name, fmt_walk(routes$walk_m, routes$walk_s),
                      tolower(ENTRANCE_TYPES[routes$entrance_type]), routes$rank)
connectors <- st_sf(home_id = routes$home_id, rank = routes$rank, suburb_id = routes$suburb_id,
                    geometry = routes$connectors)
connectors <- connectors[!st_is_empty(connectors), ]
routes$connectors <- NULL

entrances$tip <- sprintf("<b>Entrance: %s</b><br>%s<br>%s", tolower(ENTRANCE_TYPES[entrances$type]),
                         entrances$detail, parks$name[match(entrances$park_id, parks$park_id)])

# ---- UI ---------------------------------------------------------------------

css <- "
html, body { height: 100%; }
.app { display: flex; height: 100vh; }
.map-wrap { position: relative; flex: 1; min-width: 0; }
.panel { width: 360px; flex: none; border-left: 1px solid #e6e6e6; background: #fff;
         display: flex; flex-direction: column; overflow: hidden; }
.panel-head { padding: 20px 20px 8px; }
.panel-head h1 { font-size: 1.15rem; font-weight: 600; margin: 0 0 2px; }
.panel-head .sub { color: #777; font-size: .85rem; margin-bottom: 14px; }
.panel-body { padding: 4px 20px 20px; overflow-y: auto; flex: 1; }
.panel .selectize-input { border-radius: 8px; padding: 8px 12px; box-shadow: none; }
.muted { color: #777; font-size: .8rem; }
.section-label { color: #777; font-size: .72rem; text-transform: uppercase; letter-spacing: .06em;
                 margin: 18px 0 6px; }
.rank-list { list-style: none; padding: 0; margin: 0; }
.rank-list li { display: flex; justify-content: space-between; padding: 6px 8px; border-radius: 6px;
                cursor: pointer; font-size: .9rem; }
.rank-list li:hover { background: #f1f5fb; }
.rank-list .n { color: #999; width: 2.2em; display: inline-block; }
.rank-list .v { color: #444; font-variant-numeric: tabular-nums; }
.suburb-name { font-size: 1.5rem; font-weight: 600; margin: 8px 0 0; }
.headline { margin: 6px 0 16px; color: #444; }
.headline b { font-size: 1.6rem; color: #1f4a80; margin-right: 4px; }
.rule { display: grid; grid-template-columns: 26px 1fr auto; gap: 2px 8px; padding: 12px 0;
        border-bottom: 1px solid #f0f0f0; align-items: baseline; }
.rule .tick { font-weight: 700; font-size: 1rem; }
.rule .tick.ok { color: #15803d; } .rule .tick.no { color: #c2410c; }
.rule .k { font-weight: 600; }
.rule .v { font-weight: 600; font-variant-numeric: tabular-nums; white-space: nowrap; }
.rule .d { grid-column: 2 / 4; color: #777; font-size: .82rem; }
.park { padding: 12px 0; border-bottom: 1px solid #f0f0f0; }
.park .k { color: #555; font-size: .85rem; }
.park .name { font-weight: 600; margin-top: 2px; }
.park .d { color: #777; font-size: .85rem; }
.back { display: inline-block; margin-top: 4px; color: ACCENT; text-decoration: none; font-size: .9rem; }
.note { margin-top: 18px; }
.metric-toggle { position: absolute; top: 12px; left: 12px; z-index: 5; background: #fff;
                 border-radius: 10px; padding: 4px; box-shadow: 0 1px 4px rgba(0,0,0,.15); }
.metric-toggle .shiny-input-container { margin: 0; width: auto; }
.metric-toggle .control-label { display: none; }
.metric-toggle .shiny-options-group { display: flex; gap: 2px; }
.metric-toggle .radio-inline { margin: 0 !important; padding: 0 !important; }
.metric-toggle input { display: none; }
.metric-toggle .radio-inline span { display: block; padding: 6px 12px; border-radius: 7px; cursor: pointer;
                                    font-size: .85rem; color: #444; white-space: nowrap; }
.metric-toggle input:checked + span { background: #1f4a80; color: #fff; }
.legend-box { position: absolute; top: 60px; left: 12px; z-index: 5; background: #fff; border-radius: 8px;
              padding: 8px 10px; box-shadow: 0 1px 4px rgba(0,0,0,.15); font-size: .75rem; color: #555; width: 250px; }
.legend-bar { position: relative; height: 8px; border-radius: 4px; margin: 4px 0; }
.legend-bar .target { position: absolute; top: -3px; width: 2px; height: 14px; background: #111; }
.legend-ends { display: flex; justify-content: space-between; }
.key { margin-top: 6px; display: flex; align-items: center; gap: 6px; }
.key .sw { display: inline-block; width: 14px; height: 10px; border-radius: 2px; }
.key .ln { display: inline-block; width: 18px; height: 3px; background: #1b3a1f; border-radius: 2px; }
.key .dot { display: inline-block; width: 10px; height: 10px; border-radius: 50%; border: 1.5px solid #fff;
            box-shadow: 0 0 0 1px #999; }
.dots { display: flex; gap: 8px; flex-wrap: wrap; }
.key .dash { display: inline-block; width: 18px; border-top: 2px dashed #1b3a1f; }
.key .ent { display: inline-block; width: 8px; height: 8px; border-radius: 50%; border: 1px solid #fff;
            box-shadow: 0 0 0 1px #999; }
.choices { width: 100%; font-size: .82rem; border-collapse: collapse; margin-top: 6px; }
.choices th { color: #777; font-weight: 500; text-align: left; padding: 4px 4px; border-bottom: 1px solid #eee; }
.choices td { padding: 5px 4px; border-bottom: 1px solid #f3f3f3; vertical-align: top; }
.choices td.n { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
.choices tr.win td { font-weight: 600; background: #f0faf2; }
.tag { display: inline-block; font-size: .68rem; padding: 0 5px; border-radius: 4px; background: #eef2f7;
       color: #445; margin-left: 4px; font-weight: 500; }
.explain { font-size: .85rem; color: #333; line-height: 1.45; margin: 6px 0 4px; }
.warnbox { font-size: .8rem; background: #fff7ed; border: 1px solid #fed7aa; border-radius: 6px;
           padding: 6px 8px; margin-top: 8px; color: #7c2d12; }
details.how { margin-top: 14px; font-size: .8rem; color: #555; }
details.how summary { cursor: pointer; font-weight: 600; color: #333; }
details.how table { width: 100%; border-collapse: collapse; margin: 6px 0 10px; }
details.how td { padding: 3px 2px; border-bottom: 1px solid #f3f3f3; vertical-align: top; }
details.how td:last-child { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
details.how h4 { font-size: .75rem; text-transform: uppercase; letter-spacing: .05em; color: #777; margin: 12px 0 2px; }
"
css <- gsub("ACCENT", ACCENT, css)

ui <- page_fillable(
  title = "How green is my suburb?",
  padding = 0,
  theme = bs_theme(version = 5, primary = ACCENT, base_font = font_google("Inter"),
                   "body-color" = "#222"),
  tags$head(tags$style(HTML(css))),
  div(class = "app",
    div(class = "map-wrap",
      maplibreOutput("map", height = "100%"),
      div(class = "metric-toggle",
        radioButtons("metric", NULL, inline = TRUE, selected = "pct_all",
                     choiceNames = lapply(names(METRICS), \(k) METRICS[[k]]$label),
                     choiceValues = names(METRICS))
      ),
      div(class = "legend-box", uiOutput("legend"))
    ),
    div(class = "panel",
      div(class = "panel-head",
        h1("How green is my suburb?"),
        div(class = "sub", "Melbourne suburbs against the 3-30-300 rule"),
        selectizeInput("search", NULL, width = "100%",
                       choices = c("", sort(suburbs$suburb_name)),
                       options = list(placeholder = "Search a suburb"))
      ),
      div(class = "panel-body", uiOutput("panel"))
    )
  )
)

# ---- Server -------------------------------------------------------------------

server <- function(input, output, session) {
  selected <- reactiveVal(NULL) # suburb_id

  output$map <- renderMaplibre({
    k <- isolate(input$metric) %||% "pct_all"
    maplibre(style = carto_style("positron"), bounds = all_bounds) |>
      add_navigation_control(position = "bottom-right", show_compass = FALSE) |>
      add_fill_layer(
        id = "suburbs", source = suburbs,
        fill_color = fill_color(k), fill_opacity = 0.75,
        tooltip = paste0("tip_", k),
        before_id = "road_service_case"
      ) |>
      # Parks are always shown, above the suburb shading
      add_fill_layer(
        id = "parks", source = parks,
        fill_color = match_expr("kind", values = c("1 ha or more", "Under 1 ha"),
                                stops = c(PARK_BIG, PARK_SMALL), default = PARK_SMALL),
        fill_opacity = 0.85, fill_outline_color = "#1e6b33", tooltip = "tip",
        hover_options = list(fill_opacity = 1), before_id = "road_service_case"
      ) |>
      add_line_layer(id = "suburb-lines", source = suburbs, line_color = "#ffffff",
                     line_width = 0.8, line_opacity = 0.9) |>
      add_line_layer(id = "selected-line", source = suburbs, line_color = "#111111",
                     line_width = 2.4, filter = list("==", list("get", "suburb_id"), ""))
  })

  observeEvent(input$metric, {
    maplibre_proxy("map") |>
      set_paint_property("suburbs", "fill-color", fill_color(input$metric)) |>
      set_tooltip("suburbs", paste0("tip_", input$metric))
  }, ignoreInit = TRUE)

  output$legend <- renderUI({
    k <- input$metric
    st <- METRICS[[k]]$stops
    target <- if (k == "tree_cover_pct") 30 else NULL
    tagList(
      div(METRICS[[k]]$legend),
      div(class = "legend-bar",
          style = sprintf("background: linear-gradient(to right, %s);", paste(BLUES, collapse = ", ")),
          if (!is.null(target))
            span(class = "target", style = sprintf("left: calc(%.1f%% - 1px);", 100 * (target - st[1]) / (max(st) - st[1])))),
      div(class = "legend-ends", span(fmt_pct(st[1])), if (!is.null(target)) span("30% target"),
          span(paste0(fmt_pct(max(st)), if (k == "tree_cover_pct") "+"))),
      div(class = "key", span(class = "sw", style = sprintf("background:%s", PARK_BIG)), "Green space, 1 ha or more"),
      div(class = "key", span(class = "sw", style = sprintf("background:%s", PARK_SMALL)), "Smaller park"),
      if (!is.null(selected())) tagList(
        div(class = "key", span(class = "ln"), "Walk to nearest 1 ha+ green space entrance"),
        div(class = "key", span(class = "dash"), "Off the path network (not counted)"),
        div(class = "key dots", "Entrances:",
            lapply(names(ENTRANCE_COLS), \(t) span(span(class = "ent", style = sprintf("background:%s", ENTRANCE_COLS[[t]])),
                                                 paste0(" ", t)))),
        div(class = "key dots", "Homes:",
            lapply(3:0, \(i) span(span(class = "dot", style = sprintf("background:%s", RULE_COLS[i + 1])),
                                  sprintf(" %d rule%s", i, if (i == 1) "" else "s"))))
      )
    )
  })

  # Selection: map click, search box, ranking list; clicking a home shows its choices
  home_sel <- reactiveVal(NULL) # home_id

  observeEvent(input$map_feature_click, {
    f <- input$map_feature_click
    if (!is.null(f) && identical(f$layer, "homes")) home_sel(f$properties$home_id)
  })
  observeEvent(input$map_click, {
    pt <- st_sfc(st_point(c(input$map_click$lng, input$map_click$lat)), crs = 4326)
    hit <- st_intersects(pt, suburbs)[[1]]
    if (length(hit)) selected(suburbs$suburb_id[hit[1]])
  })
  observeEvent(input$search, {
    if (nzchar(input$search)) selected(suburbs$suburb_id[match(input$search, suburbs$suburb_name)])
  })
  observeEvent(input$pick, selected(input$pick))
  observeEvent(input$back, {
    selected(NULL)
    updateSelectizeInput(session, "search", selected = "")
  })
  observeEvent(input$back_home, home_sel(NULL))
  observeEvent(selected(), home_sel(NULL), ignoreNULL = FALSE)

  SUBURB_LAYERS <- c("routes", "route-conn", "route-parks", "entrances", "homes", "best-route", "best-label")
  HOME_LAYERS <- c("home-radius", "home-parks", "home-ent", "home-alt", "home-conn", "home-best", "home-pin")

  observeEvent(selected(), ignoreNULL = FALSE, {
    p <- maplibre_proxy("map")
    for (id in c(HOME_LAYERS, SUBURB_LAYERS)) p <- clear_layer(p, id)
    id <- selected()
    if (is.null(id)) {
      p |>
        set_filter("selected-line", list("==", list("get", "suburb_id"), "")) |>
        set_paint_property("suburbs", "fill-opacity", 0.75) |>
        fit_bounds(all_bounds, animate = TRUE)
      return()
    }
    sub <- suburbs[suburbs$suburb_id == id, ]
    r <- routes[routes$suburb_id == id & routes$rank == 1, ]
    cn <- connectors[connectors$suburb_id == id & connectors$rank == 1, ]
    pk <- parks[parks$park_id %in% r$park_id, ]
    ent <- entrances[entrances$park_id %in% r$park_id, ]
    h <- homes[homes$suburb_id == id, ]
    p <- p |>
      set_filter("selected-line", list("==", list("get", "suburb_id"), id)) |>
      set_paint_property("suburbs", "fill-opacity",
                         list("case", list("==", list("get", "suburb_id"), id), 0.45, 0.2))
    if (nrow(r)) {
      best <- r[which.min(r$walk_m), ]
      mid <- st_line_sample(st_transform(st_geometry(best), 7855), sample = 0.5)
      best_pt <- st_sf(label = sprintf("Shortest: %s", fmt_walk(best$walk_m, best$walk_s)),
                       geometry = st_transform(st_cast(mid, "POINT"), 4326)[1])
      p <- p |>
        # outline the green spaces the walks end at, and their entrances
        add_line_layer(id = "route-parks", source = pk, line_color = "#14532d", line_width = 2.2) |>
        add_line_layer(id = "route-conn", source = cn, line_color = "#1b3a1f", line_width = 1.5,
                       line_dasharray = c(2, 2)) |>
        add_line_layer(id = "routes", source = r, line_color = "#1b3a1f", line_width = 3,
                       line_opacity = 0.9, line_cap = "round", line_join = "round", tooltip = "tip",
                       hover_options = list(line_width = 6)) |>
        add_line_layer(id = "best-route", source = best, line_color = "#0b2410", line_width = 6,
                       line_cap = "round", line_join = "round", tooltip = "tip") |>
        add_circle_layer(id = "entrances", source = ent, circle_radius = 3.5,
                         circle_color = match_expr("type", values = names(ENTRANCE_COLS),
                                                   stops = unname(ENTRANCE_COLS)),
                         circle_stroke_color = "#ffffff", circle_stroke_width = 1, tooltip = "tip") |>
        add_symbol_layer(id = "best-label", source = best_pt, text_field = get_column("label"),
                         text_font = list("Open Sans Bold"), text_size = 13, text_anchor = "bottom",
                         text_offset = c(0, -0.9), text_allow_overlap = TRUE, text_max_width = 30,
                         text_color = "#0b2410", text_halo_color = "#ffffff", text_halo_width = 2)
    }
    p |>
      add_circle_layer(id = "homes", source = h, circle_radius = 6,
                       circle_color = match_expr("rules_met", values = 0:3, stops = RULE_COLS),
                       circle_stroke_color = "#ffffff", circle_stroke_width = 2, tooltip = "tip",
                       hover_options = list(circle_radius = 9)) |>
      fit_bounds(unname(st_bbox(sub)), animate = TRUE)
  })

  # One home: every green space it was routed to, their entrances, the search radius, and
  # the walks to its 3 closest parks
  observeEvent(home_sel(), ignoreNULL = FALSE, {
    p <- maplibre_proxy("map")
    for (id in HOME_LAYERS) p <- clear_layer(p, id)
    hid <- home_sel()
    show <- if (is.null(hid)) 1 else 0.25
    for (id in c("routes", "route-conn", "best-route", "best-label")) {
      paint <- if (id == "best-label") "text-opacity" else "line-opacity"
      p <- tryCatch(set_paint_property(p, id, paint, show), error = function(e) p)
    }
    if (is.null(hid)) return()
    h <- homes[homes$home_id == hid, ]
    ch <- choices[choices$home_id == hid, ]
    rr <- routes[routes$home_id == hid, ]
    cn <- connectors[connectors$home_id == hid, ]
    ent <- entrances[entrances$park_id %in% ch$park_id, ]
    pk <- parks[parks$park_id %in% ch$park_id, ]
    if (isTRUE(h$search_radius_m > 0)) {
      ring <- st_transform(st_buffer(st_transform(st_geometry(h), 7855), h$search_radius_m), 4326)
      p <- add_line_layer(p, id = "home-radius", source = st_sf(geometry = ring), line_color = "#1f4a80",
                          line_width = 1.5, line_dasharray = c(3, 2))
    }
    p |>
      add_line_layer(id = "home-parks", source = pk, line_color = "#14532d", line_width = 1.5) |>
      add_circle_layer(id = "home-ent", source = ent, circle_radius = 4,
                       circle_color = match_expr("type", values = names(ENTRANCE_COLS), stops = unname(ENTRANCE_COLS)),
                       circle_stroke_color = "#ffffff", circle_stroke_width = 1, tooltip = "tip") |>
      add_line_layer(id = "home-alt", source = rr[rr$rank > 1, ], line_color = "#64748b", line_width = 3.5,
                     line_opacity = 0.9, line_cap = "round", line_join = "round", tooltip = "tip") |>
      add_line_layer(id = "home-conn", source = cn, line_color = "#111111", line_width = 1.5,
                     line_dasharray = c(2, 2)) |>
      add_line_layer(id = "home-best", source = rr[rr$rank == 1, ], line_color = "#0b2410", line_width = 6,
                     line_cap = "round", line_join = "round", tooltip = "tip") |>
      add_circle_layer(id = "home-pin", source = h, circle_radius = 9, circle_color = "#111111",
                       circle_stroke_color = "#ffffff", circle_stroke_width = 3)
  })

  observeEvent(selected(), {
    nm <- suburbs$suburb_name[suburbs$suburb_id == selected()]
    if (!identical(input$search, nm)) updateSelectizeInput(session, "search", selected = nm)
  })

  output$panel <- renderUI({
    k <- input$metric
    id <- selected()
    if (is.null(id)) return(rankings_ui(k))
    if (!is.null(home_sel())) return(home_ui(homes[homes$home_id == home_sel(), ],
                                             choices[choices$home_id == home_sel(), ]))
    suburb_ui(suburbs[suburbs$suburb_id == id, ], k)
  })
}

rank_item <- function(row, k) {
  tags$li(
    onclick = sprintf("Shiny.setInputValue('pick', '%s', {priority: 'event'})", row$suburb_id),
    span(span(class = "n", row[[paste0("rank_", k)]]), row$suburb_name),
    span(class = "v", fmt_pct(row[[k]]))
  )
}

rankings_ui <- function(k) {
  d <- st_drop_geometry(suburbs)
  d <- d[!is.na(d[[paste0("rank_", k)]]), ]
  d <- d[order(d[[paste0("rank_", k)]], d$suburb_name), ]
  top <- head(d, 10)
  bottom <- tail(d, 10)
  tagList(
    div(class = "section-label", paste("Best ·", METRICS[[k]]$legend)),
    tags$ul(class = "rank-list", lapply(seq_len(nrow(top)), \(i) rank_item(top[i, ], k))),
    div(class = "section-label", "Worst"),
    tags$ul(class = "rank-list", lapply(seq_len(nrow(bottom)), \(i) rank_item(bottom[i, ], k))),
    p(class = "muted note",
      tags$b("The 3-30-300 rule"), " (Konijnendijk 2023): every home should see at least ",
      tags$b("3 trees"), ", every neighbourhood should have at least ", tags$b("30% tree canopy"),
      ", and every home should be within ", tags$b("300 m"), " of a public green space (1 ha+, per WHO)."),
    how_ui(),
    p(class = "muted",
      "Data: Meta canopy height map via wedge-api; OpenStreetMap parks, paths and gates; GraphHopper routing (ghroute); Vicmap localities.")
  )
}

# The choices behind the numbers, from data/settings.rds (what the data was built with)
how_ui <- function() {
  st <- settings
  row <- function(k, v) tags$tr(tags$td(k), tags$td(v))
  smp <- st$sampling
  gs <- st$green_space
  rt <- st$routing
  tr <- st$trees
  ck <- st$checks
  et <- st$entrance_types
  n_et <- function(t) if (t %in% names(et)) format(et[[t]], big.mark = ",") else "0"
  tags$details(class = "how",
    tags$summary("How it was measured: the choices made"),
    tags$h4("Sample homes"),
    tags$table(
      row("Homes per km² of suburb", smp$HOMES_PER_KM2),
      row("Per suburb, at least / at most", sprintf("%g / %g", smp$MIN_HOMES, smp$MAX_HOMES)),
      row("Sample homes", format(st$n_homes, big.mark = ",")),
      row(sprintf("Suburbs within %g km of the CBD", smp$MAX_CBD_KM), st$n_suburbs)),
    tags$h4("300 m: where a walk ends"),
    tags$table(
      row("Green space counts from", sprintf("%g ha", gs$GREEN_SPACE_M2 / 1e4)),
      row(paste("Mapped gates / entrances (within", gs$ENTRANCE_NODE_M, "m of edge)"), n_et("gate")),
      row("Paths or streets meeting the edge", n_et("path")),
      row(if (isTRUE(gs$ALWAYS_USE_FRONTAGE)) "Street frontage points (all parks)"
          else "Street frontage points (parks with no gate or path)", n_et("street")),
      row("Edge points (no path reaches the park)", n_et("edge")),
      row("Entrances closer than this are merged", paste(gs$ENTRANCE_MERGE_M, "m"))),
    tags$h4("300 m: choosing the closest"),
    tags$table(
      row("Search radius, widened if needed", paste(fmt_m(rt$SEARCH_RADII_M), collapse = " → ")),
      row("Home → entrance walks routed", format(ck$pairs_routed, big.mark = ",")),
      row("Entrances routed per home (median)", ck$median_entrances_per_home),
      row("Green spaces routed per home (median)", ck$median_parks_per_home),
      row("Homes where routing picked a different park than the straight line", fmt_pct(100 * ck$routing_changed_park)),
      row("Homes where the shortest walk is proven", sprintf("%.1f%%", 100 * ck$exact)),
      row(sprintf("Walks ending within %g m of their entrance", rt$SNAP_WARN_M),
          sprintf("%.1f%%", 100 * (1 - ck$end_gap_over_warn / ck$routed)))),
    tags$h4("3 trees and 30% canopy"),
    tags$table(
      row("Tree canopy is at least", paste(tr$CANOPY_M, "m tall")),
      row("A tree counts with a crown of at least", paste(tr$MIN_CROWN_M2, "m²")),
      row("Trees counted within", paste(tr$VIEW_M, "m of the home")),
      row("Neighbourhood canopy within", paste(tr$NEIGHBOURHOOD_M, "m"))),
    p("Every home is routed on foot to every entrance of every 1 ha+ green space within the search radius, and the shortest walk is the one that counts. ",
      "A walk is never shorter than the straight line, so no entrance outside the radius could be closer. ",
      "Click a home on the map to see the green spaces it was routed to.")
  )
}

suburb_ui <- function(s, k) {
  rule <- function(ok, label, value, detail) {
    div(class = "rule",
        span(class = paste("tick", if (isTRUE(ok)) "ok" else "no"), tick(ok)),
        span(class = "k", label), span(class = "v", value),
        div(class = "d", detail))
  }
  tagList(
    actionLink("back", "← All suburbs", class = "back"),
    div(class = "suburb-name", s$suburb_name),
    div(class = "headline", tags$b(fmt_pct(s$pct_all)), "of homes meet all three rules",
        div(class = "muted", sprintf("#%d of %d for %s", s[[paste0("rank_", k)]], N,
                                     tolower(METRICS[[k]]$legend)))),
    rule(s$suburb_3, "3 trees", fmt_pct(s$pct_3),
         sprintf("of homes have 3+ trees within 30 m (typical home: %s)", s$median_trees)),
    rule(s$suburb_30, "30% canopy", fmt_pct(s$tree_cover_pct),
         sprintf("suburb tree canopy; %s of homes have 30%%+ within 150 m", fmt_pct(s$pct_30))),
    rule(s$suburb_300, "300 m to a park", fmt_pct(s$pct_300),
         sprintf("of homes within a 300 m walk of a 1 ha+ green space entrance (median walk %s)", fmt_m(s$walk_median_m))),
    div(class = "park",
        div(class = "k", "Closest 1 ha+ green space"),
        div(class = "name", s$nearest_park),
        div(class = "d", if (isTRUE(s$nearest_park_walk_m == 0)) "A sample home is inside it"
                         else paste(fmt_m(s$nearest_park_walk_m), "walk from the nearest sample home"))),
    p(class = "muted note",
      sprintf("A tick means the suburb meets the rule as a whole: the typical home sees 3+ trees, the suburb has 30%%+ canopy, the typical home is within 300 m. Based on %d sample homes. ",
              s$n_homes),
      tags$b("Click a home"), " to see which green spaces and entrances were compared to find its closest.")
  )
}

# One home: its three rules, and the choices behind its walk
home_ui <- function(h, ch) {
  ch <- ch[order(ch$rank), ]
  straight_first <- if (nrow(ch)) ch$park_id[which.min(ch$straight_m)] else NA
  rule <- function(ok, label, value) {
    div(class = "rule", span(class = paste("tick", if (isTRUE(ok)) "ok" else "no"), tick(ok)),
        span(class = "k", label), span(class = "v", value))
  }
  explain <- if (isTRUE(h$inside_park)) {
    p(class = "explain", "This home is inside ", tags$b(h$park_name), ", a green space of 1 ha or more, so its walk counts as 0 m and nothing was routed.")
  } else if (is.na(h$walk_m)) {
    p(class = "explain", "No walk could be routed from this home.")
  } else {
    tagList(
      p(class = "explain",
        sprintf("Walked on the path network to all %d entrances of %d green spaces of 1 ha or more within %s (straight line). ",
                h$n_entrances_routed, h$n_parks_routed, fmt_m(h$search_radius_m)),
        HTML(sprintf("The shortest walk wins: <b>%s</b> to <b>%s</b>, ending at %s.",
                     fmt_m(h$walk_m), htmltools::htmlEscape(h$park_name), ENTRANCE_PHRASE[[h$entrance_type]])),
        if (isTRUE(h$exact)) " Walks are never shorter than the straight line, so no entrance outside the circle could be closer."),
      if (!isTRUE(h$exact)) div(class = "warnbox", "No walk was short enough to rule out entrances beyond the largest search radius; this is the shortest one found."),
      if (isTRUE(h$end_gap_m > settings$routing$SNAP_WARN_M))
        div(class = "warnbox", sprintf("The walk ends %s from the entrance where it joins the path network.", fmt_m(h$end_gap_m))),
      p(class = "muted", sprintf("Walks start where the home joins the path network, %s away (dashed; not counted).",
                                 fmt_m(h$home_snap_m)))
    )
  }
  tagList(
    actionLink("back_home", "← Back to suburb", class = "back"),
    div(class = "suburb-name", sprintf("Sample home %d", h$pt)),
    div(class = "headline", tags$b(sprintf("%d of 3", h$rules_met)), "rules met"),
    rule(h$meets_3, "3 trees", ifelse(is.na(h$trees_30m), "?", sprintf("%d within 30 m", h$trees_30m))),
    rule(h$meets_30, "30% canopy", ifelse(is.na(h$canopy_nbhd), "?", paste(fmt_pct(h$canopy_nbhd), "within 150 m"))),
    rule(h$meets_300, "300 m to a park", ifelse(is.na(h$walk_m), "?", fmt_m(h$walk_m))),
    div(class = "section-label", "How the closest green space was chosen"),
    explain,
    if (nrow(ch)) tags$table(class = "choices",
      tags$thead(tags$tr(tags$th("#"), tags$th("Green space"), tags$th("Walk"), tags$th("Straight"),
                         tags$th("Entrances"))),
      tags$tbody(lapply(seq_len(nrow(ch)), function(i) {
        c <- ch[i, ]
        tags$tr(class = if (c$rank == 1) "win",
          tags$td(c$rank),
          tags$td(c$park_name,
                  if (identical(c$park_id, straight_first) && c$rank != 1) span(class = "tag", "nearest by straight line"),
                  div(class = "muted", ENTRANCE_SHORT[[c$entrance_type]])),
          tags$td(class = "n", fmt_m(c$walk_m)),
          tags$td(class = "n", fmt_m(c$straight_m)),
          tags$td(class = "n", c$n_park_entrances_routed))
      }))),
    if (nrow(ch)) p(class = "muted", sprintf("Each row is the best entrance of one green space (the %d closest by walk are listed). The map shows the walks to the 3 closest; the dotted circle is the search radius.",
                                             nrow(ch)))
  )
}

shinyApp(ui, server)
