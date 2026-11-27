import gleam/float
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import lumiverse/api/account
import lumiverse/api/image_url
import lumiverse/elements/button
import lumiverse/offline
import lustre
import lustre/attribute
import lustre/component
import lustre/effect
import lustre/element
import lustre/element/html
import lustre/event
import plinth/javascript/global

type Model {
  Model(
    downloads: Result(List(offline.Download), String),
    busy: Bool,
    poll_timer: option.Option(global.TimerID),
  )
}

type Msg {
  DownloadsLoaded(Result(List(offline.Download), String))
  DownloadsPolled(Result(List(offline.Download), String))
  PollDownloads
  PollTimerStarted(global.TimerID)
  ResumeDownload(offline.Download)
  DownloadEvent(offline.Event)
  DeleteChapter(offline.Download)
  DeleteSeries(Int)
  ClearDownloads
  StorageChanged(Result(Nil, String))
  Unmount
}

pub fn register() {
  let app =
    lustre.component(init, update, view, [component.on_disconnect(Unmount)])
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
    Model(downloads: Error("loading"), busy: False, poll_timer: option.None),
    effect.batch([load_effect(), start_polling()]),
  )
}

fn start_polling() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    let timer = global.set_interval(500, fn() { dispatch(PollDownloads) })
    dispatch(PollTimerStarted(timer))
    Nil
  })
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

fn poll_effect() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    offline.load(fn(result) {
      dispatch(DownloadsPolled(result))
      Nil
    })
    Nil
  })
}

fn update(m: Model, msg: Msg) {
  case msg {
    DownloadsLoaded(downloads) -> #(
      Model(..m, downloads:, busy: False),
      effect.none(),
    )
    DownloadsPolled(downloads) -> #(Model(..m, downloads:), effect.none())
    PollDownloads -> #(m, poll_effect())
    PollTimerStarted(timer) -> #(
      Model(..m, poll_timer: option.Some(timer)),
      effect.none(),
    )
    ResumeDownload(download) -> #(
      Model(..m, busy: True),
      effect.from(fn(dispatch) {
        let user = account.get()
        offline.resume_download(download, account.image_key(user), fn(event) {
          dispatch(DownloadEvent(event))
          Nil
        })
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
        offline.Finished(_, _, _) -> #(Model(..m, busy: False), load_effect())
        offline.DownloadError(_, _) -> #(Model(..m, busy: False), load_effect())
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
    Unmount -> {
      case m.poll_timer {
        option.Some(timer) -> global.clear_interval(timer)
        option.None -> Nil
      }
      #(m, effect.none())
    }
  }
}

fn update_progress(m: Model, key: String, completed: Int) -> Model {
  Model(
    ..m,
    downloads: m.downloads
      |> result.map(fn(downloads) {
        list.map(downloads, fn(download) {
          case download.key == key {
            True -> offline.Download(..download, completed_pages: completed)
            False -> download
          }
        })
      }),
  )
}

fn view(m: Model) {
  let user = account.get()
  let api_key = account.image_key(user)
  html.div([attribute.class("font-[Poppins,sans-serif] flex flex-col gap-8")], [
    html.div([attribute.class("flex items-end justify-between gap-4")], [
      html.div([], [
        html.h1([attribute.class("font-[DM_Serif_Display,serif] text-4xl")], [
          element.text("Downloads"),
        ]),
        html.p([attribute.class("text-sm text-zinc-400 mt-1")], [
          element.text(
            "Saved chapters stay available when the connection does not.",
          ),
        ]),
      ]),
      case m.downloads {
        Ok([]) -> element.none()
        Ok(_) ->
          button.button("Delete all", [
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
        html.div(
          [attribute.class("flex flex-col gap-10")],
          list.map(group_series(downloads), fn(group) {
            series_block(m.busy, api_key, group)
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
  html.div(
    [
      attribute.class(
        "rounded-xl border border-dashed border-zinc-700 bg-zinc-900/40 p-10 text-center",
      ),
    ],
    [
      html.i(
        [attribute.class("ph ph-[download-simple] text-5xl text-zinc-600")],
        [],
      ),
      html.h2([attribute.class("mt-3 text-lg font-semibold")], [
        element.text("No downloaded chapters"),
      ]),
      html.p([attribute.class("mt-1 text-sm text-zinc-500")], [
        element.text(
          "Open a series, use the Downloads button, and save chapters for offline reading.",
        ),
      ]),
    ],
  )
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
    case
      list.find(groups, fn(group: #(Int, String, List(offline.Download))) {
        group.0 == download.series_id
      })
    {
      Error(_) ->
        list.append(groups, [
          #(download.series_id, download.series_name, [download]),
        ])
      Ok(_) ->
        list.map(groups, fn(group) {
          case group {
            #(id, name, items) if id == download.series_id -> #(id, name, [
              download,
              ..items
            ])
            _ -> group
          }
        })
    }
  })
}

fn series_block(
  busy: Bool,
  api_key: String,
  group: #(Int, String, List(offline.Download)),
) -> element.Element(Msg) {
  let #(series_id, series_name, downloads) = group
  html.section([attribute.class("flex flex-col gap-4")], [
    html.div([attribute.class("flex items-center justify-between gap-4")], [
      html.div([], [
        html.h2([attribute.class("font-semibold text-xl truncate")], [
          html.a(
            [
              attribute.href("/series/" <> int.to_string(series_id)),
              attribute.class("hover:text-violet-300 transition-colors"),
            ],
            [element.text(series_name)],
          ),
        ]),
        html.p([attribute.class("text-xs text-zinc-500 mt-1")], [
          element.text(int.to_string(list.length(downloads)) <> " chapters"),
        ]),
      ]),
      button.icon("ph ph-[trash]", "Delete series downloads", [
        button.ghost(),
        attribute.disabled(busy),
        event.on_click(DeleteSeries(series_id)),
      ]),
    ]),
    html.div(
      [attribute.class("flex flex-wrap gap-3")],
      list.map(sort_downloads(downloads), fn(download) {
        download_card(busy, api_key, download)
      }),
    ),
  ])
}

fn sort_downloads(downloads: List(offline.Download)) -> List(offline.Download) {
  list.sort(downloads, fn(a, b) { float.compare(a.sort_order, b.sort_order) })
}

fn download_card(
  busy: Bool,
  api_key: String,
  download: offline.Download,
) -> element.Element(Msg) {
  let group = download_group_label(download)
  let status = status_label(download.status)
  let progress =
    int.to_string(download.completed_pages)
    <> "/"
    <> int.to_string(download.pages)
    <> " pages"
  html.div([attribute.class("w-28 sm:w-40 space-y-2 group")], [
    html.img([
      attribute.class(
        "rounded bg-zinc-800 w-full object-cover h-40 sm:h-60 group-hover:brightness-110 transition",
      ),
      attribute.src(image_url.chapter_cover(download.chapter_id, api_key)),
      attribute.attribute("loading", "lazy"),
      attribute.alt(download.chapter_title),
    ]),
    html.div([attribute.class("space-y-1")], [
      html.span([attribute.class("text-xs text-zinc-500 block truncate")], [
        element.text(group),
      ]),
      html.span([attribute.class("font-medium text-sm block truncate")], [
        element.text(download.chapter_title),
      ]),
      html.span([attribute.class("text-xs text-zinc-400 block truncate")], [
        element.text(progress <> " · " <> status),
      ]),
      progress_bar(download),
      case download.error {
        option.None -> element.none()
        option.Some(error) ->
          html.p([attribute.class("text-xs text-red-400 truncate")], [
            element.text(error),
          ])
      },
      html.div([attribute.class("flex items-center gap-1 pt-1")], [
        download_action(busy, download),
        button.icon("ph ph-[trash]", "Delete chapter download", [
          button.ghost(),
          attribute.disabled(busy),
          event.on_click(DeleteChapter(download)),
        ]),
      ]),
    ]),
  ])
}

fn download_group_label(download: offline.Download) -> String {
  case download.volume_name {
    option.Some(name) -> name
    option.None ->
      case download.kind {
        offline.Special -> "Specials"
        offline.Chapter -> "Standalone chapters"
      }
  }
}

fn download_action(
  busy: Bool,
  download: offline.Download,
) -> element.Element(Msg) {
  case download.status {
    offline.Complete ->
      html.a(
        [
          attribute.href("/read/" <> int.to_string(download.chapter_id)),
          attribute.class("text-xs text-violet-400 hover:text-violet-300"),
        ],
        [element.text("Read")],
      )
    offline.Downloading | offline.Partial | offline.Failed ->
      button.icon("ph ph-[arrow-clockwise]", "Resume download", [
        button.secondary(),
        attribute.disabled(busy),
        event.on_click(ResumeDownload(download)),
      ])
    _ -> element.none()
  }
}

fn progress_bar(download: offline.Download) -> element.Element(Msg) {
  html.div(
    [attribute.class("h-1 bg-zinc-700 rounded-full overflow-hidden mt-1")],
    [
      html.div(
        [
          attribute.class(case download.status {
            offline.Complete -> "h-full bg-emerald-500 rounded-full"
            offline.Failed -> "h-full bg-red-400 rounded-full"
            _ -> "h-full bg-violet-500 rounded-full"
          }),
          attribute.style(
            "width",
            float.to_string(progress_percent(download)) <> "%",
          ),
        ],
        [],
      ),
    ],
  )
}

fn progress_percent(download: offline.Download) -> Float {
  case download.pages <= 0 {
    True -> 0.0
    False ->
      int.to_float(download.completed_pages)
      /. int.to_float(download.pages)
      *. 100.0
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
