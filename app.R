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
routes <- readRDS("data/park_routes.rds")
parks <- readRDS("data/parks_ll.rds")
homes <- readRDS("data/homes.rds")

# Suburbs use a blue scale so the green parks stay clearly visible on top
BLUES <- c("#f1f5fb", "#cfdcef", "#9fb9de", "#6b93c7", "#3f6ea9", "#1f4a80")
PARK_BIG <- "#2e9a47"   # green space >= 1 ha (counts for the 300 m rule)
PARK_SMALL <- "#9fd8a8" # smaller parks
ACCENT <- "#2e7d32"
RULE_COLS <- c("#c2410c", "#f59e0b", "#84cc16", "#15803d") # homes meeting 0..3 rules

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
  "<b>%d of 3 rules met</b><br>%s %s trees within 30 m<br>%s %s canopy within 150 m<br>%s %s to %s",
  homes$rules_met,
  vapply(homes$meets_3, tick, ""), ifelse(is.na(homes$trees_30m), "?", homes$trees_30m),
  vapply(homes$meets_30, tick, ""), ifelse(is.na(homes$canopy_nbhd), "?", fmt_pct(homes$canopy_nbhd)),
  vapply(homes$meets_300, tick, ""), fmt_m(homes$walk_m), homes$park_name
)
homes$rules_met[is.na(homes$rules_met)] <- 0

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
        div(class = "key", span(class = "ln"), "Walk to nearest 1 ha+ green space"),
        div(class = "key dots", "Homes:",
            lapply(3:0, \(i) span(span(class = "dot", style = sprintf("background:%s", RULE_COLS[i + 1])),
                                  sprintf(" %d rule%s", i, if (i == 1) "" else "s"))))
      )
    )
  })

  # Selection: map click, search box, ranking list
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

  observeEvent(selected(), ignoreNULL = FALSE, {
    p <- maplibre_proxy("map")
    for (id in c("routes", "route-parks", "homes", "best-route", "best-label")) p <- clear_layer(p, id)
    id <- selected()
    if (is.null(id)) {
      p |>
        set_filter("selected-line", list("==", list("get", "suburb_id"), "")) |>
        set_paint_property("suburbs", "fill-opacity", 0.75) |>
        fit_bounds(all_bounds, animate = TRUE)
      return()
    }
    sub <- suburbs[suburbs$suburb_id == id, ]
    r <- routes[routes$suburb_id == id, ]
    pk <- parks[parks$park_id %in% r$park_id, ]
    h <- homes[homes$suburb_id == id, ]
    r$tip <- sprintf("<b>%s</b><br>%s", r$park_name, fmt_walk(r$walk_m, r$walk_s))
    best <- r[which.min(r$walk_m), ]
    mid <- st_line_sample(st_transform(st_geometry(best), 7855), sample = 0.5)
    best_pt <- st_sf(
      label = if (best$walk_m == 0) "Inside a green space" else sprintf("Shortest: %s", fmt_walk(best$walk_m, best$walk_s)),
      geometry = st_transform(st_cast(mid, "POINT"), 4326)[1]
    )

    p |>
      set_filter("selected-line", list("==", list("get", "suburb_id"), id)) |>
      set_paint_property("suburbs", "fill-opacity",
                         list("case", list("==", list("get", "suburb_id"), id), 0.45, 0.2)) |>
      # outline the green spaces the walks end at
      add_line_layer(id = "route-parks", source = pk, line_color = "#14532d", line_width = 2.2) |>
      add_line_layer(id = "routes", source = r, line_color = "#1b3a1f", line_width = 3,
                     line_opacity = 0.9, line_cap = "round", line_join = "round", tooltip = "tip",
                     hover_options = list(line_width = 6)) |>
      add_line_layer(id = "best-route", source = best, line_color = "#0b2410", line_width = 6,
                     line_cap = "round", line_join = "round", tooltip = "tip") |>
      add_circle_layer(id = "homes", source = h, circle_radius = 6,
                       circle_color = match_expr("rules_met", values = 0:3, stops = RULE_COLS),
                       circle_stroke_color = "#ffffff", circle_stroke_width = 2, tooltip = "tip",
                       hover_options = list(circle_radius = 9)) |>
      add_symbol_layer(id = "best-label", source = best_pt, text_field = get_column("label"),
                       text_font = list("Open Sans Bold"), text_size = 13, text_anchor = "bottom",
                       text_offset = c(0, -0.9), text_allow_overlap = TRUE, text_max_width = 30,
                       text_color = "#0b2410", text_halo_color = "#ffffff", text_halo_width = 2) |>
      fit_bounds(unname(st_bbox(sub)), animate = TRUE)
  })

  observeEvent(selected(), {
    nm <- suburbs$suburb_name[suburbs$suburb_id == selected()]
    if (!identical(input$search, nm)) updateSelectizeInput(session, "search", selected = nm)
  })

  output$panel <- renderUI({
    k <- input$metric
    id <- selected()
    if (is.null(id)) return(rankings_ui(k))
    suburb_ui(suburbs[suburbs$suburb_id == id, ], routes[routes$suburb_id == id, ], k)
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
    p(class = "muted",
      sprintf("Homes are approximated by %d evenly spaced points across %d suburbs within 25 km of the CBD. ",
              nrow(homes), N),
      "3 trees: trees with a crown of at least 25 m² within 30 m. 30%: canopy ≥ 3 m tall. ",
      "300 m: walking distance on the street and path network."),
    p(class = "muted",
      "Data: Meta canopy height map via wedge-api; OpenStreetMap parks; GraphHopper routing (ghroute); Vicmap localities.")
  )
}

suburb_ui <- function(s, r, k) {
  best <- r[which.min(r$walk_m), ]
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
         sprintf("of homes within a 300 m walk of a 1 ha+ green space (median walk %s)", fmt_m(s$walk_median_m))),
    div(class = "park",
        div(class = "k", "Closest 1 ha+ green space"),
        div(class = "name", best$park_name),
        div(class = "d", fmt_walk(best$walk_m, best$walk_s))),
    p(class = "muted note",
      sprintf("A tick means the suburb meets the rule as a whole: the typical home sees 3+ trees, the suburb has 30%%+ canopy, the typical home is within 300 m. Based on %d sample homes; hover a dot to see each one.",
              s$n_homes))
  )
}

shinyApp(ui, server)
