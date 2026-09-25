import gleam/float
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import lumiverse/api/account
import lumiverse/elements/button
import lumiverse/offline
import lustre
import lustre/attribute
import lustre/effect
import lustre/element
import lustre/element/html
import lustre/event

type Model {
  Model(
    downloads: Result(List(offline.Download), String),
    busy: Bool,
  )
}

type Msg {
  DownloadsLoaded(Result(List(offline.Download), String))
  ResumeDownload(offline.Download)
  DownloadEvent(offline.Event)
  DeleteChapter(offline.Download)
  DeleteSeries(Int)
  ClearDownloads
  StorageChanged(Result(Nil, String))
}

pub fn register() {
  let app = lustre.component(init, update, view, [])
  lustre.register(app, "downloads-page")
}

pub fn element() {
  element.element(
    "downloads-page",
    [attribute.class("flex w-full flex-col p-8")],
    [],
  )
}

fn init(_) {
  #(
    Model(downloads: Error("loading"), busy: False),
    load_effect(),
  )
}

fn load_effect() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    offline.load(fn(result) {
      dispatch(DownloadsLoaded(result))
      Nil
    })
    Nil
  })
}

fn update(m: Model, msg: Msg) {
  case msg {
    DownloadsLoaded(downloads) -> #(Model(..m, downloads:, busy: False), effect.none())
    ResumeDownload(download) -> #(
      Model(..m, busy: True),
      effect.from(fn(dispatch) {
        let user = account.get()
        offline.resume_download(
          download,
          account.image_key(user),
          fn(event) {
            dispatch(DownloadEvent(event))
            Nil
          },
        )
        Nil
      }),
    )
    DownloadEvent(event) ->
      case event {
        offline.Started(key, completed, _) -> #(
          update_progress(m, key, completed),
          effect.none(),
        )
        offline.Progress(key, completed, _) -> #(
          update_progress(m, key, completed),
          effect.none(),
        )
        offline.Finished(_, _, _) -> #(
          Model(..m, busy: False),
          load_effect(),
        )
        offline.DownloadError(_, _) -> #(
          Model(..m, busy: False),
          load_effect(),
        )
      }
    DeleteChapter(download) -> {
      #(
        Model(..m, busy: True),
        effect.from(fn(dispatch) {
          offline.delete_chapter(download, fn(result) {
            dispatch(StorageChanged(result))
            Nil
          })
          Nil
        }),
      )
    }
    DeleteSeries(series_id) -> {
      #(
        Model(..m, busy: True),
        effect.from(fn(dispatch) {
          offline.delete_series(series_id, fn(result) {
            dispatch(StorageChanged(result))
            Nil
          })
          Nil
        }),
      )
    }
    ClearDownloads -> {
      #(
        Model(..m, busy: True),
        effect.from(fn(dispatch) {
          offline.clear(fn(result) {
            dispatch(StorageChanged(result))
            Nil
          })
          Nil
        }),
      )
    }
    StorageChanged(Ok(_)) -> #(m, load_effect())
    StorageChanged(Error(_)) -> #(Model(..m, busy: False), effect.none())
  }
}

fn update_progress(m: Model, key: String, completed: Int) -> Model {
  Model(..m, downloads: m.downloads |> result.map(fn(downloads) {
    list.map(downloads, fn(download) {
      case download.key == key {
        True -> offline.Download(..download, completed_pages: completed)
        False -> download
      }
    })
  }))
}

fn view(m: Model) {
  html.div([attribute.class("font-[Poppins,sans-serif] flex flex-col gap-8")], [
    html.div([attribute.class("flex items-end justify-between gap-4")], [
      html.div([], [
        html.h1([attribute.class("font-[DM_Serif_Display,serif] text-4xl")], [
          element.text("Downloads"),
        ]),
        html.p([attribute.class("text-sm text-zinc-400 mt-1")], [
          element.text("Saved chapters stay available when the connection does not."),
        ]),
      ]),
      case m.downloads {
        Ok([]) -> element.none()
        Ok(_) -> button.button("Delete all", [
          button.danger(),
          attribute.disabled(m.busy),
          event.on_click(ClearDownloads),
        ])
        Error(_) -> element.none()
      },
    ]),
    case m.downloads {
      Error("loading") -> loading()
      Error(error) -> error_view(error)
      Ok([]) -> empty()
      Ok(downloads) ->
        html.div([attribute.class("flex flex-col gap-5")],
          list.map(group_series(downloads), fn(group) {
            series_block(m.busy, group)
          }),
        )
    },
  ])
}

fn loading() {
  html.div([attribute.class("flex items-center gap-3 text-zinc-400")], [
    html.i([attribute.class("ph ph-[spinner-ball] animate-spin text-2xl")], []),
    element.text("Loading downloads…"),
  ])
}

fn empty() {
  html.div([
    attribute.class(
      "rounded-xl border border-dashed border-zinc-700 bg-zinc-900/40 p-10 text-center",
    ),
  ], [
    html.i([attribute.class("ph ph-[download-simple] text-5xl text-zinc-600")], []),
    html.h2([attribute.class("mt-3 text-lg font-semibold")], [
      element.text("No downloaded chapters"),
    ]),
    html.p([attribute.class("mt-1 text-sm text-zinc-500")], [
      element.text("Open a series, choose Downloads, and save the chapters you want to read offline."),
    ]),
  ])
}

fn error_view(error: String) {
  html.p([attribute.class("text-sm text-red-400")], [
    element.text("Offline storage is unavailable: " <> error),
  ])
}

fn group_series(
  downloads: List(offline.Download),
) -> List(#(Int, String, List(offline.Download))) {
  list.fold(downloads, [], fn(groups, download) {
    case list.find(groups, fn(group: #(Int, String, List(offline.Download))) {
      group.0 == download.series_id
    }) {
      Error(_) -> list.append(groups, [#(download.series_id, download.series_name, [download])])
      Ok(_) -> list.map(groups, fn(group) {
        case group {
          #(id, name, items) if id == download.series_id -> #(id, name, [download, ..items])
          _ -> group
        }
      })
    }
  })
}

fn series_block(
  busy: Bool,
  group: #(Int, String, List(offline.Download)),
) -> element.Element(Msg) {
  let #(series_id, series_name, downloads) = group
  let volume_groups = group_volumes(downloads)
  let standalone = list.filter(downloads, fn(download) {
    download.volume_id == option.None && download.kind == offline.Chapter
  })
  let specials = list.filter(downloads, fn(download) {
    download.kind == offline.Special
  })
  html.section([
    attribute.class("rounded-xl border border-zinc-800 bg-zinc-900/50 overflow-hidden"),
  ], [
    html.div([attribute.class("flex items-center justify-between gap-4 px-4 py-3 border-b border-zinc-800")], [
      html.h2([attribute.class("font-semibold text-lg truncate")], [
        html.a([
          attribute.href("/series/" <> int.to_string(series_id)),
          attribute.class("hover:text-violet-300 transition-colors"),
        ], [element.text(series_name)]),
      ]),
      button.icon("ph ph-[trash]", "Delete series downloads", [
        button.ghost(),
        attribute.disabled(busy),
        event.on_click(DeleteSeries(series_id)),
      ]),
    ]),
    html.div(
      [attribute.class("p-4 flex flex-col gap-5")],
      list.append(
        list.map(volume_groups, fn(volume) { volume_block(busy, volume) }),
        [
          chapter_section(busy, "Standalone chapters", standalone),
          chapter_section(busy, "Specials", specials),
        ],
      ),
    ),
  ])
}

fn group_volumes(
  downloads: List(offline.Download),
) -> List(#(Float, String, List(offline.Download))) {
  list.fold(
    list.filter(downloads, fn(download) { download.volume_id != option.None }),
    [],
    fn(groups, download) {
      let name = option.unwrap(download.volume_name, "Volume")
      case list.find(groups, fn(group: #(Float, String, List(offline.Download))) {
        group.1 == name
      }) {
        Error(_) -> list.append(groups, [#(download.volume_order, name, [download])])
        Ok(_) -> list.map(groups, fn(group) {
          case group {
            #(order, group_name, items) if group_name == name ->
              #(order, group_name, [download, ..items])
            _ -> group
          }
        })
      }
    },
  )
  |> list.sort(fn(a, b) {
    let #(a_order, _, _) = a
    let #(b_order, _, _) = b
    float.compare(a_order, b_order)
  })
}

fn volume_block(
  busy: Bool,
  volume: #(Float, String, List(offline.Download)),
) -> element.Element(Msg) {
  let #(_, name, chapters) = volume
  html.div([attribute.class("flex flex-col gap-2")], [
    html.h3([attribute.class("text-sm font-semibold text-zinc-300")], [element.text(name)]),
    html.div([attribute.class("flex flex-col gap-2")],
      list.map(sort_downloads(chapters), fn(download) {
        chapter_row(busy, download)
      }),
    ),
  ])
}

fn chapter_section(
  busy: Bool,
  title: String,
  chapters: List(offline.Download),
) -> element.Element(Msg) {
  case chapters {
    [] -> element.none()
    _ -> html.div([attribute.class("flex flex-col gap-2")], [
      html.h3([attribute.class("text-sm font-semibold text-zinc-300")], [element.text(title)]),
      html.div([attribute.class("flex flex-col gap-2")],
        list.map(sort_downloads(chapters), fn(download) {
          chapter_row(busy, download)
        }),
      ),
    ])
  }
}

fn sort_downloads(downloads: List(offline.Download)) -> List(offline.Download) {
  list.sort(downloads, fn(a, b) { float.compare(a.sort_order, b.sort_order) })
}

fn chapter_row(busy: Bool, download: offline.Download) -> element.Element(Msg) {
  let status = status_label(download.status)
  let progress = int.to_string(download.completed_pages) <> "/" <> int.to_string(download.pages) <> " pages"
  html.div([
    attribute.class("flex items-center gap-3 rounded-lg bg-zinc-950/60 border border-zinc-800 px-3 py-2"),
  ], [
    html.div([attribute.class("min-w-0 flex-1")], [
      html.p([attribute.class("truncate text-sm text-zinc-200")], [element.text(download.chapter_title)]),
      html.p([attribute.class("text-xs text-zinc-500")], [element.text(progress <> " · " <> status)]),
      case download.error {
        option.None -> element.none()
        option.Some(error) -> html.p([attribute.class("text-xs text-red-400 truncate")], [element.text(error)])
      },
      cached_page_links(download),
    ]),
    case download.status {
      offline.Complete ->
        html.a([
          attribute.href("/read/" <> int.to_string(download.chapter_id)),
          attribute.class("text-sm text-violet-400 hover:text-violet-300 shrink-0"),
        ], [element.text("Read")])
      offline.Downloading | offline.Partial | offline.Failed -> button.button("Resume", [
        button.secondary(),
        attribute.disabled(busy),
        event.on_click(ResumeDownload(download)),
      ])
      _ -> element.none()
    },
    button.icon("ph ph-[trash]", "Delete chapter download", [
      button.ghost(),
      attribute.disabled(busy),
      event.on_click(DeleteChapter(download)),
    ]),
  ])
}

fn cached_page_links(download: offline.Download) -> element.Element(Msg) {
  case download.completed_pages <= 0 {
    True -> element.none()
    False ->
      html.details([attribute.class("mt-2")], [
        html.summary([attribute.class("cursor-pointer text-xs text-zinc-500 hover:text-zinc-300")], [
          element.text("Browse " <> int.to_string(download.completed_pages) <> " saved pages"),
        ]),
        html.div([attribute.class("flex flex-wrap gap-1 pt-2")],
          list.map(page_numbers(download.completed_pages), fn(page) {
            html.a([
              attribute.href(
                "/read/"
                  <> int.to_string(download.chapter_id)
                  <> "?page="
                  <> int.to_string(page + 1),
              ),
              attribute.class("text-xs rounded bg-zinc-800 px-2 py-1 text-zinc-300 hover:bg-violet-600 hover:text-white"),
            ], [element.text(int.to_string(page + 1))])
          }),
        ),
      ])
  }
}

fn page_numbers(last_count: Int) -> List(Int) {
  case last_count <= 0 {
    True -> []
    False -> [0, ..page_numbers_from(1, last_count - 1)]
  }
}

fn page_numbers_from(current: Int, last: Int) -> List(Int) {
  case current > last {
    True -> []
    False -> [current, ..page_numbers_from(current + 1, last)]
  }
}

fn status_label(status: offline.Status) -> String {
  case status {
    offline.Queued -> "queued"
    offline.Downloading -> "downloading"
    offline.Partial -> "partial"
    offline.Complete -> "available offline"
    offline.Failed -> "failed"
  }
}
