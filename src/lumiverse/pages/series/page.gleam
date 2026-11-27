import gleam/bool
import gleam/dict
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/list
import gleam/option
import gleam/order
import gleam/result
import gleam/string
import lumiverse/api/account
import lumiverse/api/image_url
import lumiverse/api/reader
import lumiverse/api/series
import lumiverse/elements/button
import lumiverse/elements/panel
import lumiverse/elements/series as series_element
import lumiverse/elements/tag
import lumiverse/offline
import lumiverse/pages/error
import lumiverse/pages/series/editor
import lumiverse/pages/series/model.{type Model, type Msg, Model}
import lustre
import lustre/attribute
import lustre/component
import lustre/effect
import lustre/element
import lustre/element/html
import lustre/event
import modem
import plinth/browser/document
import plinth/javascript/date

pub fn register() {
  let app =
    lustre.component(init, update, view, [
      component.on_attribute_change("series-id", fn(value) {
        int.parse(value) |> result.map(model.SeriesID)
      }),
      component.on_property_change("admin", {
        decode.bool |> decode.map(model.Admin)
      }),
    ])
  lustre.register(app, "series-page")
}

pub fn element(attrs: List(attribute.Attribute(a))) {
  element.element(
    "series-page",
    [attribute.class("flex w-full flex-col p-8"), ..attrs],
    [],
  )
}

pub fn id(id: String) {
  attribute.attribute("series-id", id)
}

fn init(_) {
  #(
    Model(
      id: 0,
      series: option.None,
      details: option.None,
      downloads: Error("loading"),
      download_busy: False,
      download_queue: [],
      time_left: option.None,
      admin: False,
      sort_ascending: True,
      active_tab: model.StorylineTab,
      show_downloads: False,
      loading_reader: False,
      show_editor: False,
      editor_section: model.BasicInfoSection,
      new_tag_input: "",
      new_genre_input: "",
      basic_form: editor.basic_info_form(),
      details_form: editor.details_form(),
    ),
    effect.none(),
  )
}

fn update(m: Model, msg: Msg) {
  case msg {
    model.Admin(admin) -> #(Model(..m, admin:), effect.none())
    model.SeriesID(id) -> #(
      Model(..m, id:, show_downloads: False, download_queue: []),
      effect.batch([
        series.get(id, model.SeriesRetrieved),
        load_downloads(),
      ]),
    )
    model.SeriesRetrieved(Ok(srs)) -> {
      document.set_title(srs.name <> " | Lumiverse")
      #(
        Model(..m, series: option.Some(Ok(srs))),
        effect.batch([
          series.metadata(srs.id, model.MetadataRetrieved),
          series.details(srs.id, model.DetailsRetrieved),
          series.time_left(srs.id, model.TimeLeftRetrieved),
        ]),
      )
    }
    model.SeriesRetrieved(Error(e)) -> #(
      Model(..m, series: option.Some(Error(e))),
      effect.none(),
    )
    model.MetadataRetrieved(Ok(metadata)) -> {
      let assert option.Some(Ok(srs)) = m.series
      #(
        Model(
          ..m,
          series: option.Some(Ok(
            series.Series(..srs, metadata: option.Some(metadata)),
          )),
        ),
        effect.none(),
      )
    }
    model.MetadataRetrieved(Error(_)) -> #(m, effect.none())
    model.DetailsRetrieved(Ok(details)) -> #(
      Model(..m, details: option.Some(details)),
      effect.none(),
    )
    model.DetailsRetrieved(Error(_)) -> #(m, effect.none())
    model.DownloadsRetrieved(downloads) -> #(
      Model(..m, downloads: downloads),
      effect.none(),
    )
    model.DownloadChapter(chapter, volume, kind) ->
      case m.series {
        option.Some(Ok(srs)) -> #(
          Model(..m, download_busy: True),
          start_download(srs, chapter, volume, kind),
        )
        _ -> #(m, effect.none())
      }
    model.DownloadVolume(volume) ->
      case m.series {
        option.Some(Ok(srs)) ->
          pump_queue(
            Model(
              ..m,
              download_queue: list.append(
                m.download_queue,
                volume_queue(m, srs, volume),
              ),
            ),
          )
        _ -> #(m, effect.none())
      }
    model.DownloadAll ->
      case m.series, m.details {
        option.Some(Ok(srs)), option.Some(details) ->
          pump_queue(
            Model(
              ..m,
              download_queue: list.append(
                m.download_queue,
                series_queue(m, srs, details),
              ),
            ),
          )
        _, _ -> #(m, effect.none())
      }
    model.DownloadEvent(event) ->
      case event {
        offline.Started(key, completed, _) -> #(
          Model(..m, download_busy: True),
          load_downloads_with_progress(key, completed),
        )
        offline.Progress(key, completed, _) -> #(
          update_download_progress(m, key, completed),
          effect.none(),
        )
        offline.Finished(_, _, _) | offline.DownloadError(_, _) -> {
          let #(m, next) = pump_queue(Model(..m, download_busy: False))
          #(m, effect.batch([load_downloads(), next]))
        }
      }
    model.DeleteDownload(download) -> #(
      Model(..m, download_busy: True),
      effect.from(fn(dispatch) {
        offline.delete_chapter(download, fn(result) {
          dispatch(model.DownloadChanged(result))
          Nil
        })
        Nil
      }),
    )
    model.DownloadChanged(Ok(_)) -> #(
      Model(..m, download_busy: False),
      load_downloads(),
    )
    model.DownloadChanged(Error(_)) -> #(
      Model(..m, download_busy: False),
      effect.none(),
    )
    model.TimeLeftRetrieved(Ok(t)) -> #(
      Model(..m, time_left: option.Some(t)),
      effect.none(),
    )
    model.TimeLeftRetrieved(Error(_)) -> #(m, effect.none())
    model.Read ->
      case m.series {
        option.Some(Ok(srs)) -> #(
          Model(..m, loading_reader: True),
          reader.continue_point(srs.id, model.ContinuePointRetrieved),
        )
        _ -> #(m, effect.none())
      }
    model.ContinuePointRetrieved(Ok(cont_point)) -> #(
      Model(..m, loading_reader: False),
      modem.push(
        "/read/" <> cont_point.id |> int.to_string,
        option.None,
        option.None,
      ),
    )
    model.ContinuePointRetrieved(Error(_)) -> #(m, effect.none())
    model.SetTab(active_tab) -> #(Model(..m, active_tab:), effect.none())
    model.ToggleDownloads -> #(
      Model(..m, show_downloads: !m.show_downloads),
      effect.none(),
    )
    model.ToggleSort -> #(
      Model(..m, sort_ascending: !m.sort_ascending),
      effect.none(),
    )
    model.ReadChapter(id) -> #(
      m,
      modem.push("/read/" <> int.to_string(id), option.None, option.None),
    )
    model.ReadVolume(vol) -> {
      let sorted =
        list.sort(vol.chapters, fn(a: series.Chapter, b) {
          float.compare(a.sort_order, b.sort_order)
        })
      let target =
        result.or(
          list.find(sorted, fn(c) { c.pages_read > 0 && c.pages_read < c.pages }),
          result.or(
            list.find(sorted, fn(c) { c.pages_read == 0 }),
            list.first(sorted),
          ),
        )
      case target {
        Error(_) -> #(m, effect.none())
        Ok(chp) -> #(
          m,
          modem.push(
            "/read/" <> int.to_string(chp.id),
            option.None,
            option.None,
          ),
        )
      }
    }
    _ -> editor.update(m, msg)
  }
}

fn view(m: Model) {
  case m.series {
    option.Some(Error(_)) -> offline_display(m)
    option.Some(Ok(srs)) ->
      case srs.metadata, m.details {
        option.Some(metadata), option.Some(details) ->
          display(m, srs, metadata, details)
        _, _ -> offline_display_with_fallback(m, option.Some(srs))
      }
    option.None -> offline_display(m)
  }
}

fn offline_display(m: Model) -> element.Element(Msg) {
  offline_display_with_fallback(m, option.None)
}

fn offline_display_with_fallback(
  m: Model,
  fallback: option.Option(series.Series),
) -> element.Element(Msg) {
  case m.downloads {
    Error("loading") -> loading_display(fallback)
    Error(_) -> error.page(error.NotFound)
    Ok(downloads) -> {
      let saved =
        list.filter(downloads, fn(download) { download.series_id == m.id })
      case saved {
        [] ->
          case m.series {
            option.Some(Error(_)) -> error.page(error.NotFound)
            _ -> loading_display(fallback)
          }
        _ -> offline_series_display(m, saved)
      }
    }
  }
}

fn offline_series_display(
  m: Model,
  downloads: List(offline.Download),
) -> element.Element(Msg) {
  let series_name = case list.first(downloads) {
    Ok(download) -> download.series_name
    Error(_) -> "Offline series"
  }
  let volumes = offline_volume_groups(downloads)
  let standalone =
    list.filter(downloads, fn(download) {
      download.volume_id == option.None && download.kind == offline.Chapter
    })
  let specials =
    list.filter(downloads, fn(download) { download.kind == offline.Special })
  html.div([attribute.class("font-[Poppins,sans-serif] flex flex-col gap-5")], [
    html.div([attribute.class("flex items-start justify-between gap-4")], [
      html.div([], [
        html.h1([attribute.class("text-3xl sm:text-4xl font-bold")], [
          element.text(series_name),
        ]),
        html.p([attribute.class("text-sm text-zinc-400 mt-1")], [
          element.text("Offline downloads"),
        ]),
      ]),
      html.a(
        [
          attribute.href("/downloads"),
          attribute.class(
            "text-sm text-violet-400 hover:text-violet-300 shrink-0",
          ),
        ],
        [element.text("All downloads")],
      ),
    ]),
    html.div(
      [attribute.class("flex flex-col gap-4")],
      list.append(
        list.map(volumes, fn(volume) {
          offline_volume_block(m.download_busy, volume)
        }),
        [
          offline_record_section(
            m.download_busy,
            "Standalone chapters",
            standalone,
          ),
          offline_record_section(m.download_busy, "Specials", specials),
        ],
      ),
    ),
  ])
}

fn offline_volume_groups(
  downloads: List(offline.Download),
) -> List(#(Float, String, List(offline.Download))) {
  list.fold(
    list.filter(downloads, fn(download) { download.volume_id != option.None }),
    [],
    fn(groups, download) {
      let name = option.unwrap(download.volume_name, "Volume")
      case
        list.find(groups, fn(group: #(Float, String, List(offline.Download))) {
          group.1 == name
        })
      {
        Error(_) ->
          list.append(groups, [#(download.volume_order, name, [download])])
        Ok(_) ->
          list.map(groups, fn(group) {
            case group {
              #(order, group_name, items) if group_name == name -> #(
                order,
                group_name,
                [download, ..items],
              )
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

fn offline_volume_block(
  busy: Bool,
  volume: #(Float, String, List(offline.Download)),
) -> element.Element(Msg) {
  let #(_, name, downloads) = volume
  html.section(
    [attribute.class("rounded-lg border border-zinc-800 bg-zinc-900/40 p-3")],
    [
      html.h3([attribute.class("text-sm font-semibold text-zinc-200 mb-2")], [
        element.text(name),
      ]),
      html.div(
        [attribute.class("flex flex-col gap-2")],
        list.map(
          list.sort(downloads, fn(a, b) {
            float.compare(a.sort_order, b.sort_order)
          }),
          fn(download) { offline_record_row(busy, download) },
        ),
      ),
    ],
  )
}

fn offline_record_section(
  busy: Bool,
  title: String,
  downloads: List(offline.Download),
) -> element.Element(Msg) {
  case downloads {
    [] -> element.none()
    _ ->
      html.section(
        [
          attribute.class(
            "rounded-lg border border-zinc-800 bg-zinc-900/40 p-3",
          ),
        ],
        [
          html.h3(
            [attribute.class("text-sm font-semibold text-zinc-200 mb-2")],
            [element.text(title)],
          ),
          html.div(
            [attribute.class("flex flex-col gap-2")],
            list.map(
              list.sort(downloads, fn(a, b) {
                float.compare(a.sort_order, b.sort_order)
              }),
              fn(download) { offline_record_row(busy, download) },
            ),
          ),
        ],
      )
  }
}

fn offline_record_row(
  busy: Bool,
  download: offline.Download,
) -> element.Element(Msg) {
  html.div(
    [
      attribute.class(
        "rounded-lg border border-zinc-800 bg-zinc-950/50 px-3 py-2",
      ),
    ],
    [
      html.div([attribute.class("flex items-center gap-3")], [
        html.div([attribute.class("min-w-0 flex-1")], [
          html.p([attribute.class("truncate text-sm text-zinc-200")], [
            element.text(download.chapter_title),
          ]),
          html.p([attribute.class("text-xs text-zinc-500")], [
            element.text(
              int.to_string(download.completed_pages)
              <> "/"
              <> int.to_string(download.pages)
              <> " pages · "
              <> download_status(download),
            ),
          ]),
        ]),
        case download.status {
          offline.Complete ->
            html.a(
              [
                attribute.href("/read/" <> int.to_string(download.chapter_id)),
                attribute.class("text-sm text-violet-400 hover:text-violet-300"),
              ],
              [element.text("Read")],
            )
          _ -> element.none()
        },
        button.icon("ph ph-[trash]", "Delete download", [
          button.ghost(),
          attribute.disabled(busy),
          event.on_click(model.DeleteDownload(download)),
        ]),
      ]),
    ],
  )
}

fn start_download(
  srs: series.Series,
  chapter: series.Chapter,
  volume: option.Option(series.Volume),
  kind: offline.Kind,
) -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    let user = account.get()
    offline.start_download(
      srs,
      volume,
      kind,
      chapter,
      account.image_key(user),
      fn(event) {
        dispatch(model.DownloadEvent(event))
        Nil
      },
    )
    Nil
  })
}

fn pump_queue(m: Model) -> #(Model, effect.Effect(Msg)) {
  case m.download_queue {
    [] -> #(m, effect.none())
    [model.Queued(chapter, volume, kind), ..rest] ->
      case m.series {
        option.Some(Ok(srs)) -> #(
          Model(..m, download_queue: rest, download_busy: True),
          start_download(srs, chapter, volume, kind),
        )
        _ -> #(Model(..m, download_queue: []), effect.none())
      }
  }
}

fn volume_queue(
  m: Model,
  srs: series.Series,
  volume: series.Volume,
) -> List(model.Queued) {
  queue_missing(m, srs, option.Some(volume), offline.Chapter, volume.chapters)
}

fn series_queue(
  m: Model,
  srs: series.Series,
  details: series.Details,
) -> List(model.Queued) {
  let volumes =
    readable_volumes(details)
    |> list.sort(volume_sort(True))
    |> list.map(fn(volume) { volume_queue(m, srs, volume) })
    |> list.flatten
  list.flatten([
    volumes,
    queue_missing(
      m,
      srs,
      option.None,
      offline.Chapter,
      standalone_chapters(details),
    ),
    queue_missing(
      m,
      srs,
      option.None,
      offline.Special,
      standalone_specials(details),
    ),
  ])
}

fn queue_missing(
  m: Model,
  srs: series.Series,
  volume: option.Option(series.Volume),
  kind: offline.Kind,
  chapters: List(series.Chapter),
) -> List(model.Queued) {
  chapters
  |> list.sort(chapter_sort(True))
  |> list.filter(fn(chapter) {
    !chapter_complete(m, srs, chapter)
    && !list.any(m.download_queue, fn(queued) {
      queued.chapter.id == chapter.id
    })
  })
  |> list.map(fn(chapter) { model.Queued(chapter, volume, kind) })
}

fn all_chapters(details: series.Details) -> List(series.Chapter) {
  list.flatten([
    list.flatten(list.map(details.volumes, fn(volume) { volume.chapters })),
    standalone_chapters(details),
    standalone_specials(details),
  ])
}

fn chapter_complete(
  m: Model,
  srs: series.Series,
  chapter: series.Chapter,
) -> Bool {
  case find_download(m, srs, chapter) {
    Ok(download) -> download.status == offline.Complete
    Error(_) -> False
  }
}

fn load_downloads() -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    offline.load(fn(result) {
      dispatch(model.DownloadsRetrieved(result))
      Nil
    })
    Nil
  })
}

fn load_downloads_with_progress(
  key: String,
  completed: Int,
) -> effect.Effect(Msg) {
  effect.from(fn(dispatch) {
    offline.load(fn(result) {
      dispatch(model.DownloadsRetrieved(
        result
        |> result.map(fn(downloads) {
          list.map(downloads, fn(download) {
            case download.key == key {
              True -> offline.Download(..download, completed_pages: completed)
              False -> download
            }
          })
        }),
      ))
      Nil
    })
    Nil
  })
}

fn update_download_progress(m: Model, key: String, completed: Int) -> Model {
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

fn loading_display(srs: option.Option(series.Series)) {
  let account = account.get()
  let api_key = account |> account.image_key
  html.div(
    [attribute.class("font-[Poppins,sans-serif] flex flex-col gap-3 relative")],
    [
      html.div(
        [
          attribute.class(
            "absolute -top-8 -left-8 -right-8 h-72 sm:h-80 overflow-hidden pointer-events-none",
          ),
        ],
        [
          case srs {
            option.Some(s) ->
              html.img([
                attribute.class(
                  "absolute inset-0 w-full h-full object-cover blur-xl opacity-15 scale-110",
                ),
                attribute.src(image_url.series_cover_blur(s.id, api_key)),
                attribute.alt(""),
                attribute.attribute("aria-hidden", "true"),
                attribute.attribute("fetchpriority", "low"),
              ])
            option.None -> element.none()
          },
          html.div(
            [
              attribute.class(
                "absolute inset-0 bg-gradient-to-b from-zinc-950/20 to-zinc-950",
              ),
            ],
            [],
          ),
        ],
      ),
      html.div(
        [attribute.class("relative z-10 flex flex-col sm:flex-row gap-4")],
        [
          case srs {
            option.Some(s) ->
              html.img([
                attribute.class(
                  "max-sm:self-center bg-zinc-800 rounded-lg h-68 sm:h-80 aspect-[2/3] flex-shrink-0 object-cover shadow-2xl shadow-zinc-950",
                ),
                attribute.src(image_url.series_cover_w(s.id, api_key, 800)),
                attribute.attribute("fetchpriority", "high"),
                attribute.alt(""),
              ])
            option.None ->
              html.div(
                [
                  attribute.class(
                    "max-sm:self-center bg-zinc-800 rounded-lg h-68 sm:h-80 aspect-[2/3] flex-shrink-0 animate-pulse",
                  ),
                ],
                [],
              )
          },
          html.div(
            [
              attribute.class(
                "flex flex-col max-sm:gap-3 justify-between min-w-0 flex-1",
              ),
            ],
            [
              html.div([attribute.class("flex flex-col gap-2.5")], [
                html.div([attribute.class("flex flex-col gap-1")], [
                  html.div(
                    [
                      attribute.class(
                        "h-10 sm:h-14 w-3/4 bg-zinc-800 rounded animate-pulse",
                      ),
                    ],
                    [],
                  ),
                  html.div(
                    [
                      attribute.class(
                        "h-4 w-1/2 bg-zinc-800 rounded animate-pulse",
                      ),
                    ],
                    [],
                  ),
                ]),
                html.div(
                  [
                    attribute.class(
                      "h-3.5 w-32 bg-zinc-800 rounded animate-pulse",
                    ),
                  ],
                  [],
                ),
              ]),
              html.div(
                [
                  attribute.class(
                    "h-9 w-36 bg-zinc-800 rounded-lg animate-pulse",
                  ),
                ],
                [],
              ),
              html.div(
                [attribute.class("flex flex-wrap gap-2")],
                list.map(
                  [
                    "h-5 w-16 bg-zinc-800 rounded-full animate-pulse",
                    "h-5 w-20 bg-zinc-800 rounded-full animate-pulse",
                    "h-5 w-14 bg-zinc-800 rounded-full animate-pulse",
                  ],
                  fn(c) { html.div([attribute.class(c)], []) },
                ),
              ),
              html.div(
                [
                  attribute.class(
                    "h-3.5 w-24 bg-zinc-800 rounded animate-pulse",
                  ),
                ],
                [],
              ),
            ],
          ),
        ],
      ),
      html.div([attribute.class("relative z-10 flex flex-col gap-4")], [
        html.div([attribute.class("space-y-3")], [
          html.div([attribute.class("flex items-center gap-3")], [
            html.div(
              [attribute.class("h-7 w-16 bg-zinc-800 rounded animate-pulse")],
              [],
            ),
            html.div(
              [attribute.class("flex-1 h-px border-t border-zinc-700")],
              [],
            ),
          ]),
          html.div(
            [attribute.class("h-4 w-full bg-zinc-800 rounded animate-pulse")],
            [],
          ),
          html.div(
            [attribute.class("h-4 w-5/6 bg-zinc-800 rounded animate-pulse")],
            [],
          ),
          html.div(
            [attribute.class("h-4 w-4/6 bg-zinc-800 rounded animate-pulse")],
            [],
          ),
        ]),
      ]),
    ],
  )
}

fn display(
  m: Model,
  srs: series.Series,
  metadata: series.Metadata,
  details: series.Details,
) {
  let new_time_range = date.get_time(date.now()) - 3 * { 24 * 60 * 60 * 1000 }
  let account = account.get()
  let api_key = account |> account.image_key
  let cover_url = image_url.series_cover_w(srs.id, api_key, 800)
  let blur_url = image_url.series_cover_blur(srs.id, api_key)

  html.div(
    [attribute.class("font-[Poppins,sans-serif] flex flex-col gap-3 relative")],
    [
      background_blur(blur_url),
      editor.panel(m),
      download_panel(m, srs, details, api_key),
      series_header(m, srs, metadata, new_time_range, cover_url),
      html.div(
        [
          attribute.class("relative z-10 flex flex-col gap-4"),
        ],
        [about_section(metadata), content_tabs(m, details, api_key)],
      ),
    ],
  )
}

fn background_blur(blur_url: String) -> element.Element(Msg) {
  html.div(
    [
      attribute.class(
        "absolute -top-8 -left-8 -right-8 h-72 sm:h-80 overflow-hidden pointer-events-none",
      ),
    ],
    [
      html.img([
        attribute.class(
          "absolute inset-0 w-full h-full object-cover blur-xl opacity-15 scale-110",
        ),
        attribute.src(blur_url),
        attribute.attribute("aria-hidden", "true"),
        attribute.attribute("fetchpriority", "low"),
      ]),
      html.div(
        [
          attribute.class(
            "absolute inset-0 bg-gradient-to-b from-zinc-950/20 to-zinc-950",
          ),
        ],
        [],
      ),
    ],
  )
}

fn series_header(
  m: Model,
  srs: series.Series,
  metadata: series.Metadata,
  new_time_range: Int,
  cover_url: String,
) -> element.Element(Msg) {
  html.div([attribute.class("relative z-10 flex flex-col sm:flex-row gap-4")], [
    html.img([
      attribute.class(
        "max-sm:self-center bg-zinc-800 rounded-lg h-68 sm:h-80 aspect-[2/3] flex-shrink-0 object-cover shadow-2xl shadow-zinc-950",
      ),
      attribute.src(cover_url),
      attribute.rel("preload"),
      attribute.attribute("fetchpriority", "high"),
      attribute.attribute("as", "image"),
      attribute.alt("Cover image for " <> srs.localized_name),
    ]),
    html.div(
      [attribute.class("flex flex-col max-sm:gap-3 justify-between min-w-0")],
      [
        title_block(srs, metadata, new_time_range, m.time_left),
        progress_bar(srs),
        action_buttons(m),
        tags_bar(metadata),
        publication_status(metadata),
      ],
    ),
  ])
}

fn title_block(
  srs: series.Series,
  metadata: series.Metadata,
  new_time_range: Int,
  time_left: option.Option(series.Time),
) -> element.Element(Msg) {
  html.div([attribute.class("flex flex-col gap-2.5")], [
    html.div([attribute.class("flex flex-col gap-1")], [
      html.span(
        [
          attribute.class(
            "flex flex-nowrap gap-2 font-['Poppins'] font-extrabold items-center",
          ),
        ],
        [
          case srs.created |> date.get_time() > new_time_range {
            True ->
              tag.simple("New!", [
                attribute.class(
                  "bg-rose-600 normal-case! font-bold! text-[0.9rem]!",
                ),
              ])
            False -> element.none()
          },
          html.h1([attribute.class("text-xl sm:text-5xl")], [
            element.text(srs.name),
          ]),
        ],
      ),
      case srs.localized_name == "" {
        False ->
          html.h2(
            [attribute.class("font-medium text-zinc-400 text-base sm:text-lg")],
            [element.text(srs.localized_name)],
          )
        True -> element.none()
      },
    ]),
    html.div([attribute.class("flex items-center gap-2 flex-wrap")], [
      case metadata.age_rating {
        series.NotApplicable | series.UnknownRating -> element.none()
        rating -> series_element.age_rating(rating, [])
      },
      case time_left {
        option.None -> element.none()
        option.Some(t) ->
          html.span([attribute.class("text-sm text-zinc-400")], [
            element.text(case t.average_hours >. 0.0 {
              True ->
                "~"
                <> {
                  t.average_hours
                  |> float.ceiling
                  |> float.truncate
                  |> int.to_string
                }
                <> " hrs left"
              False -> int.to_string(t.page_count) <> " pages left"
            }),
          ])
      },
    ]),
  ])
}

fn progress_bar(srs: series.Series) -> element.Element(Msg) {
  case srs.pages {
    0 -> element.none()
    total ->
      html.div(
        [attribute.class("flex flex-col items-center gap-1 w-48 sm:w-64")],
        [
          html.div([attribute.class("w-full flex justify-between")], [
            html.span([attribute.class("text-xs text-zinc-400 shrink-0")], [
              element.text("Progress"),
            ]),
            html.span([attribute.class("text-xs text-zinc-400 shrink-0")], [
              element.text(
                float.to_string(
                  {
                    int.to_float(srs.pages_read) /. int.to_float(total) *. 100.0
                  }
                  |> float.to_precision(2),
                )
                <> "% read",
              ),
            ]),
          ]),
          html.div(
            [
              attribute.class(
                "w-full h-1.5 bg-zinc-700 rounded-full overflow-hidden",
              ),
            ],
            [
              html.div(
                [
                  attribute.class(case srs.pages_read == total {
                    True -> "h-full bg-emerald-500 rounded-full"
                    False -> "h-full bg-violet-500 rounded-full"
                  }),
                  attribute.style(
                    "width",
                    float.to_string(
                      int.to_float(srs.pages_read)
                      /. int.to_float(total)
                      *. 100.0,
                    )
                      <> "%",
                  ),
                ],
                [],
              ),
            ],
          ),
        ],
      )
  }
}

fn action_buttons(m: Model) -> element.Element(Msg) {
  let assert option.Some(Ok(srs)) = m.series
  html.div([attribute.class("flex flex-wrap gap-2")], [
    button.icon_label(
      "ph ph-[book-open-text] text-2xl",
      case srs.pages_read {
        0 -> "Start Reading"
        _ ->
          case srs.pages_read == srs.pages {
            False -> "Continue"
            True -> "Re-read"
          }
      },
      [
        event.on_click(model.Read),
        button.primary(),
        attribute.class("font-semibold"),
      ],
    ),
    case m.admin {
      False -> element.none()
      True ->
        button.icon("ph ph-[pencil-simple-line] text-2xl", "Edit series", [
          event.on_click(model.ShowEditor(True)),
          button.secondary(),
          attribute.class("font-medium"),
        ])
    },
    button.icon_label("ph ph-[download-simple] text-2xl", "Downloads", [
      button.secondary(),
      event.on_click(model.ToggleDownloads),
      attribute.class("font-medium"),
    ]),
  ])
}

fn tags_bar(metadata: series.Metadata) -> element.Element(Msg) {
  html.div(
    [attribute.class("flex flex-wrap gap-2")],
    list.map(tag.sort(metadata.tags |> list.append(metadata.genres)), fn(t) {
      tag.single(t, [])
    }),
  )
}

fn publication_status(metadata: series.Metadata) -> element.Element(Msg) {
  html.span([attribute.class("inline-flex items-center gap-1")], [
    html.i(
      [
        attribute.class("ph ph-[circle--fill]"),
        attribute.class(case metadata.publication_status {
          series.Ongoing -> "text-green-400"
          series.Hiatus -> "text-orange-400"
          series.Completed | series.Ended -> "text-sky-400"
          series.Cancelled -> "text-red-400"
          _ -> "text-gray-400"
        }),
      ],
      [],
    ),
    html.span([attribute.class(tag.tag_appearance)], [
      case metadata.release_year {
        0 -> element.none()
        year -> element.text(int.to_string(year) <> ", ")
      },
      element.text(series.publication_label(metadata.publication_status)),
    ]),
  ])
}

fn about_section(metadata: series.Metadata) -> element.Element(Msg) {
  let parsed = parse_summary(metadata.summary)
  html.div([attribute.class("space-y-3")], [
    html.div([attribute.class("flex items-center gap-3")], [
      html.h2(
        [attribute.class("font-[DM_Serif_Display,serif] font-bold text-2xl")],
        [element.text("About")],
      ),
      html.div([attribute.class("flex-1 h-px border-t border-zinc-700")], []),
    ]),
    html.pre(
      [
        attribute.class(
          "text-sm text-wrap font-[Poppins,sans-serif] text-zinc-300 leading-relaxed",
        ),
      ],
      [
        element.text(parsed.summary),
      ],
    ),
    case parsed.source, parsed.note {
      option.None, option.None -> element.none()
      option.Some(src), option.Some(nt) ->
        html.pre(
          [
            attribute.class(
              "text-xs text-wrap font-[Poppins,sans-serif] text-zinc-600 leading-relaxed",
            ),
          ],
          [
            element.text(src),
            element.text(" — "),
            element.text(nt),
          ],
        )
      option.Some(src), option.None ->
        html.pre(
          [
            attribute.class(
              "text-xs text-wrap font-[Poppins,sans-serif] text-zinc-600 leading-relaxed",
            ),
          ],
          [
            element.text(src),
          ],
        )
      option.None, option.Some(nt) ->
        html.pre(
          [
            attribute.class(
              "text-xs text-wrap font-[Poppins,sans-serif] text-zinc-600 italic leading-relaxed",
            ),
          ],
          [
            element.text(nt),
          ],
        )
    },
  ])
}

type ParsedSummary {
  ParsedSummary(
    summary: String,
    source: option.Option(String),
    note: option.Option(String),
  )
}

fn parse_summary(text: String) -> ParsedSummary {
  let lines = string.split(text, "\n")
  let source_match = "(Source: "
  let note_match = "*Note: "

  let #(summary_lines, extras) =
    list.fold(lines, #([], []), fn(acc, line) {
      let #(summ, extr) = acc
      case
        string.starts_with(line, source_match)
        || string.starts_with(line, note_match)
      {
        True -> #(summ, list.append(extr, [line]))
        False -> #(list.append(summ, [line]), extr)
      }
    })

  let summary = string.join(summary_lines, "\n") |> string.trim
  let source = case
    list.find(extras, fn(line) { string.starts_with(line, source_match) })
  {
    Ok(src) ->
      src
      |> string.drop_start(1)
      |> string.drop_end(1)
      |> option.Some
    Error(_) -> option.None
  }
  let note = case
    list.find(extras, fn(line) { string.starts_with(line, note_match) })
  {
    Ok(nt) ->
      nt
      |> string.drop_start(1)
      |> string.drop_end(1)
      |> option.Some
    Error(_) -> option.None
  }

  ParsedSummary(summary:, source:, note:)
}

fn content_tabs(
  m: Model,
  details: series.Details,
  api_key: String,
) -> element.Element(Msg) {
  let filtered_chapters = filtered_chapters(details)
  let has_volumes = !list.is_empty(readable_volumes(details))
  let has_chapters = !list.is_empty(filtered_chapters)

  html.div([attribute.class("space-y-4")], [
    tab_bar(m, has_volumes, has_chapters),
    case m.active_tab {
      model.StorylineTab ->
        storyline_tab(m, details, filtered_chapters, api_key)
      model.VolumesTab -> volumes_tab(m, details, api_key)
      model.ChaptersTab -> chapters_tab(m, filtered_chapters, api_key)
    },
  ])
}

fn filtered_chapters(details: series.Details) -> List(series.Chapter) {
  let chapters_from_vols =
    list.map(details.volumes, fn(vol: series.Volume) {
      list.map(vol.chapters, fn(chp: series.Chapter) { #(chp.id, True) })
    })
    |> list.flatten
    |> dict.from_list
  list.filter(
    list.append(details.chapters, details.specials),
    fn(chp: series.Chapter) {
      bool.negate(dict.has_key(chapters_from_vols, chp.id))
    },
  )
}

fn tab_bar(
  m: Model,
  has_volumes: Bool,
  has_chapters: Bool,
) -> element.Element(Msg) {
  html.div([attribute.class("flex items-center justify-between")], [
    html.div([attribute.class("flex gap-4 border-b border-zinc-800")], [
      tab_button(
        "Storyline",
        m.active_tab == model.StorylineTab,
        model.SetTab(model.StorylineTab),
      ),
      case has_volumes {
        False -> element.none()
        True ->
          tab_button(
            "Volumes",
            m.active_tab == model.VolumesTab,
            model.SetTab(model.VolumesTab),
          )
      },
      case has_chapters {
        False -> element.none()
        True ->
          tab_button(
            "Chapters",
            m.active_tab == model.ChaptersTab,
            model.SetTab(model.ChaptersTab),
          )
      },
    ]),
    button.icon_label(
      case m.sort_ascending {
        True -> "ph ph-[sort-ascending] text-2xl"
        False -> "ph ph-[sort-descending] text-2xl"
      },
      case m.sort_ascending {
        True -> "Ascending"
        False -> "Descending"
      },
      [button.secondary(), event.on_click(model.ToggleSort)],
    ),
  ])
}

fn storyline_tab(
  m: Model,
  details: series.Details,
  filtered_chapters: List(series.Chapter),
  api_key: String,
) -> element.Element(Msg) {
  let vol_items =
    list.map(readable_volumes(details), fn(vol: series.Volume) {
      model.StorylineVolume(vol, vol.max_number |> int.to_float)
    })
  let chp_items = list.map(filtered_chapters, model.StorylineChapter)
  let storyline =
    list.sort(list.append(vol_items, chp_items), fn(a, b) {
      let key_a = case a {
        model.StorylineVolume(_, k) -> k
        model.StorylineChapter(c) -> c.sort_order
      }
      let key_b = case b {
        model.StorylineVolume(_, k) -> k
        model.StorylineChapter(c) -> c.sort_order
      }
      let cmp = float.compare(key_a, key_b)
      case m.sort_ascending {
        True -> cmp
        False -> order.negate(cmp)
      }
    })
  html.div(
    [attribute.class("flex flex-wrap gap-3")],
    list.map(storyline, fn(item) {
      case item {
        model.StorylineVolume(vol, _) -> {
          let pct = case vol.pages {
            0 -> 0.0
            p -> int.to_float(vol.pages_read) /. int.to_float(p) *. 100.0
          }
          let chp_count = list.length(numbered_chapters(vol))
          cover_card(
            image_url.volume_cover(vol.id, api_key),
            vol.name,
            case chp_count > 1 {
              True -> option.Some(int.to_string(chp_count) <> " chapters")
              False -> option.None
            },
            pct,
            vol.pages_read == vol.pages && vol.pages > 0,
            [event.on_click(model.ReadVolume(vol))],
          )
        }
        model.StorylineChapter(chp) -> {
          let pct = case chp.pages {
            0 -> 0.0
            p -> int.to_float(chp.pages_read) /. int.to_float(p) *. 100.0
          }
          cover_card(
            image_url.chapter_cover(chp.id, api_key),
            chp.title,
            option.None,
            pct,
            chp.pages_read == chp.pages && chp.pages > 0,
            [event.on_click(model.ReadChapter(chp.id))],
          )
        }
      }
    }),
  )
}

fn volumes_tab(
  m: Model,
  details: series.Details,
  api_key: String,
) -> element.Element(Msg) {
  html.div(
    [attribute.class("flex flex-wrap gap-3")],
    list.map(
      list.sort(
        readable_volumes(details),
        fn(a: series.Volume, b: series.Volume) {
          let cmp = int.compare(a.max_number, b.max_number)
          case m.sort_ascending {
            True -> cmp
            False -> order.negate(cmp)
          }
        },
      ),
      fn(vol: series.Volume) {
        let pct = case vol.pages {
          0 -> 0.0
          p -> int.to_float(vol.pages_read) /. int.to_float(p) *. 100.0
        }
        let chp_count = list.length(numbered_chapters(vol))
        cover_card(
          image_url.volume_cover(vol.id, api_key),
          vol.name,
          case chp_count > 1 {
            True -> option.Some(int.to_string(chp_count) <> " chapters")
            False -> option.None
          },
          pct,
          vol.pages_read == vol.pages && vol.pages > 0,
          [event.on_click(model.ReadVolume(vol))],
        )
      },
    ),
  )
}

fn chapters_tab(
  m: Model,
  filtered_chapters: List(series.Chapter),
  api_key: String,
) -> element.Element(Msg) {
  let chp_sort = fn(a: series.Chapter, b: series.Chapter) {
    let cmp = float.compare(a.sort_order, b.sort_order)
    case m.sort_ascending {
      True -> cmp
      False -> order.negate(cmp)
    }
  }
  html.div(
    [attribute.class("flex flex-wrap gap-3")],
    list.map(list.sort(filtered_chapters, chp_sort), fn(chp: series.Chapter) {
      let pct = case chp.pages {
        0 -> 0.0
        p -> int.to_float(chp.pages_read) /. int.to_float(p) *. 100.0
      }
      cover_card(
        image_url.chapter_cover(chp.id, api_key),
        chp.title,
        option.None,
        pct,
        chp.pages_read == chp.pages && chp.pages > 0,
        [event.on_click(model.ReadChapter(chp.id))],
      )
    }),
  )
}

fn download_panel(
  m: Model,
  srs: series.Series,
  details: series.Details,
  api_key: String,
) -> element.Element(Msg) {
  case m.show_downloads {
    False -> element.none()
    True ->
      panel.shell(
        [],
        "Downloads",
        model.ToggleDownloads,
        html.div([attribute.class("flex flex-col gap-4")], [
          case m.downloads {
            Error("loading") ->
              html.div([attribute.class("flex flex-col gap-4")], [
                download_panel_intro(),
                html.div([attribute.class("text-sm text-zinc-400")], [
                  html.i(
                    [
                      attribute.class("ph ph-[spinner-ball] animate-spin mr-2"),
                    ],
                    [],
                  ),
                  element.text("Loading offline downloads…"),
                ]),
              ])
            Error(error) ->
              html.div([attribute.class("flex flex-col gap-4")], [
                download_panel_intro(),
                html.p([attribute.class("text-sm text-red-400")], [
                  element.text("Offline storage is unavailable: " <> error),
                ]),
              ])
            Ok(_) ->
              html.div([attribute.class("flex flex-col gap-4")], [
                download_panel_header(m, srs, details),
                download_groups(m, srs, api_key, details),
              ])
          },
        ]),
      )
  }
}

fn download_panel_intro() -> element.Element(Msg) {
  html.p([attribute.class("text-sm text-zinc-400")], [
    element.text("Download volumes or chapters for offline reading."),
  ])
}

fn download_panel_header(
  m: Model,
  srs: series.Series,
  details: series.Details,
) -> element.Element(Msg) {
  let chapters = all_chapters(details)
  let complete =
    list.all(chapters, fn(chapter) { chapter_complete(m, srs, chapter) })
  let started =
    list.any(chapters, fn(chapter) {
      result.is_ok(find_download(m, srs, chapter))
    })
  html.div(
    [
      attribute.class(
        "flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between",
      ),
    ],
    [
      download_panel_intro(),
      case list.is_empty(chapters) {
        True -> element.none()
        False ->
          case complete {
            True ->
              html.span(
                [
                  attribute.class(
                    "flex shrink-0 items-center gap-1 text-xs text-emerald-400",
                  ),
                ],
                [
                  html.i([attribute.class("ph ph-[check-circle]")], []),
                  element.text("All chapters offline"),
                ],
              )
            False ->
              button.render(
                [
                  html.i(
                    [
                      attribute.class(
                        "leading-none text-2xl ph ph-[download-simple]",
                      ),
                    ],
                    [],
                  ),
                  element.text(download_button_label(started)),
                ],
                [
                  button.primary(),
                  attribute.class(
                    "inline-flex items-center gap-1.5 shrink-0 font-medium",
                  ),
                  attribute.disabled(m.download_busy),
                  event.on_click(model.DownloadAll),
                ],
              )
          }
      },
    ],
  )
}

fn download_groups(
  m: Model,
  srs: series.Series,
  api_key: String,
  details: series.Details,
) -> element.Element(Msg) {
  // A volume without chapters has nothing to download and only adds noise.
  let volumes =
    readable_volumes(details) |> list.sort(volume_sort(m.sort_ascending))
  let standalone =
    standalone_chapters(details) |> list.sort(chapter_sort(m.sort_ascending))
  let specials =
    standalone_specials(details) |> list.sort(chapter_sort(m.sort_ascending))
  let chapter_title = case list.is_empty(volumes) {
    True -> "Chapters"
    False -> "Standalone chapters"
  }
  case volumes, list.append(standalone, specials) {
    [], [] ->
      html.p([attribute.class("text-sm text-zinc-500")], [
        element.text("This series has no chapters to download."),
      ])
    _, _ ->
      html.div(
        [attribute.class("flex flex-col gap-3")],
        list.append(
          list.map(volumes, fn(volume) {
            download_volume_section(m, srs, api_key, volume)
          }),
          [
            download_chapter_section(
              m,
              srs,
              chapter_title,
              standalone,
              offline.Chapter,
            ),
            download_chapter_section(
              m,
              srs,
              "Specials",
              specials,
              offline.Special,
            ),
          ],
        ),
      )
  }
}

fn volume_sort(ascending: Bool) {
  fn(a: series.Volume, b: series.Volume) {
    let cmp = int.compare(a.max_number, b.max_number)
    case ascending {
      True -> cmp
      False -> order.negate(cmp)
    }
  }
}

fn download_volume_section(
  m: Model,
  srs: series.Series,
  api_key: String,
  volume: series.Volume,
) -> element.Element(Msg) {
  let chapters = list.sort(volume.chapters, chapter_sort(True))
  let numbered = list.sort(numbered_chapters(volume), chapter_sort(True))
  let total = list.length(chapters)
  let saved =
    list.count(chapters, fn(chapter) { chapter_complete(m, srs, chapter) })
  let started =
    list.any(chapters, fn(chapter) {
      result.is_ok(find_download(m, srs, chapter))
    })
  html.section(
    [
      attribute.class(
        "overflow-hidden rounded-xl border border-zinc-800 bg-zinc-900/40",
      ),
    ],
    [
      html.div([attribute.class("flex items-center gap-3 p-3")], [
        html.img([
          attribute.class("h-16 w-12 shrink-0 rounded bg-zinc-800 object-cover"),
          attribute.src(image_url.volume_cover(volume.id, api_key)),
          attribute.attribute("loading", "lazy"),
          attribute.alt(volume.name),
        ]),
        html.div([attribute.class("min-w-0 flex-1")], [
          html.h3(
            [attribute.class("truncate text-sm font-semibold text-white")],
            [element.text(volume.name)],
          ),
          html.p([attribute.class("mt-0.5 text-xs text-zinc-500")], [
            element.text(volume_meta(volume, numbered, saved)),
          ]),
          case saved {
            0 -> element.none()
            _ ->
              html.div(
                [
                  attribute.class(
                    "mt-2 h-1 overflow-hidden rounded-full bg-zinc-800",
                  ),
                ],
                [
                  html.div(
                    [
                      attribute.class(
                        "h-full rounded-full "
                        <> case saved == total {
                          True -> "bg-emerald-500"
                          False -> "bg-violet-500"
                        },
                      ),
                      attribute.style(
                        "width",
                        float.to_string(percent(saved, total)) <> "%",
                      ),
                    ],
                    [],
                  ),
                ],
              )
          },
        ]),
        case saved == total {
          True ->
            html.span(
              [
                attribute.class(
                  "flex shrink-0 items-center gap-1 text-xs text-emerald-400",
                ),
              ],
              [
                html.i([attribute.class("ph ph-[check-circle]")], []),
                element.text("Offline"),
              ],
            )
          False ->
            button.render(
              [
                html.i(
                  [
                    attribute.class(
                      "leading-none text-2xl ph ph-[download-simple]",
                    ),
                  ],
                  [],
                ),
                html.span([attribute.class("max-sm:hidden")], [
                  element.text(download_button_label(started)),
                ]),
              ],
              [
                attribute.class(
                  "inline-flex items-center gap-1.5 shrink-0 font-medium",
                ),
                attribute.attribute(
                  "aria-label",
                  download_button_label(started),
                ),
                button.secondary(),
                attribute.disabled(m.download_busy),
                event.on_click(model.DownloadVolume(volume)),
              ],
            )
        },
      ]),
      case list.length(numbered) > 1 {
        False -> element.none()
        True ->
          html.div(
            [
              attribute.class(
                "divide-y divide-zinc-800/70 border-t border-zinc-800 bg-zinc-950/20 sm:pl-14",
              ),
            ],
            list.map(numbered, fn(chapter) {
              download_chapter_row(
                m,
                srs,
                option.Some(volume),
                offline.Chapter,
                chapter,
              )
            }),
          )
      },
    ],
  )
}

/// Same wording for volumes and chapters: "Download" until a file exists,
/// "Finish Download" once a volume has some (but not all) files saved.
fn download_button_label(started: Bool) -> String {
  case started {
    True -> "Finish Download"
    False -> "Download"
  }
}

fn volume_meta(
  volume: series.Volume,
  numbered: List(series.Chapter),
  saved: Int,
) -> String {
  let pages = int.to_string(volume.pages) <> " pages"
  let base = case list.length(numbered) {
    0 -> pages
    1 -> "1 chapter · " <> pages
    count -> int.to_string(count) <> " chapters · " <> pages
  }
  case saved {
    0 -> base
    _ -> base <> " · " <> int.to_string(saved) <> " saved"
  }
}

fn percent(part: Int, total: Int) -> Float {
  case total <= 0 {
    True -> 0.0
    False -> int.to_float(part) /. int.to_float(total) *. 100.0
  }
}

fn download_chapter_section(
  m: Model,
  srs: series.Series,
  title: String,
  chapters: List(series.Chapter),
  kind: offline.Kind,
) -> element.Element(Msg) {
  case chapters {
    [] -> element.none()
    _ ->
      html.section(
        [
          attribute.class(
            "overflow-hidden rounded-xl border border-zinc-800 bg-zinc-900/40",
          ),
        ],
        [
          html.div([attribute.class("border-b border-zinc-800 px-3 py-2")], [
            html.h3(
              [
                attribute.class(
                  "text-xs font-medium uppercase tracking-wider text-zinc-500",
                ),
              ],
              [element.text(title)],
            ),
          ]),
          html.div(
            [attribute.class("divide-y divide-zinc-800/70")],
            list.map(chapters, fn(chapter) {
              download_chapter_row(m, srs, option.None, kind, chapter)
            }),
          ),
        ],
      )
  }
}

fn chapter_sort(ascending: Bool) {
  fn(a: series.Chapter, b: series.Chapter) {
    let cmp = float.compare(a.sort_order, b.sort_order)
    case ascending {
      True -> cmp
      False -> order.negate(cmp)
    }
  }
}

fn standalone_chapters(details: series.Details) -> List(series.Chapter) {
  list.filter(details.chapters, fn(chapter) {
    !chapter_in_volume(details, chapter.id)
    && !special_chapter(details, chapter.id)
  })
}

fn standalone_specials(details: series.Details) -> List(series.Chapter) {
  list.filter(details.specials, fn(chapter) {
    !chapter_in_volume(details, chapter.id)
  })
}

fn chapter_in_volume(details: series.Details, chapter_id: Int) -> Bool {
  list.any(details.volumes, fn(volume) {
    list.any(volume.chapters, fn(chapter) { chapter.id == chapter_id })
  })
}

fn readable_volumes(details: series.Details) -> List(series.Volume) {
  list.filter(details.volumes, fn(volume) { !list.is_empty(volume.chapters) })
}

/// File-per-volume libraries (one archive per volume, common for scanned
/// manga) give Kavita a single synthetic chapter whose number — and therefore
/// sort order — is negative (-100000). The volume name carries the numbering,
/// so those chapters must not be counted or listed as chapters.
fn numbered_chapters(volume: series.Volume) -> List(series.Chapter) {
  list.filter(volume.chapters, fn(chapter) { chapter.sort_order >=. 0.0 })
}

fn special_chapter(details: series.Details, chapter_id: Int) -> Bool {
  list.any(details.specials, fn(chapter) { chapter.id == chapter_id })
}

fn find_download(
  m: Model,
  srs: series.Series,
  chapter: series.Chapter,
) -> Result(offline.Download, Nil) {
  case m.downloads {
    Error(_) -> Error(Nil)
    Ok(downloads) ->
      list.find(downloads, fn(download) {
        download.key == offline.key(srs.id, chapter.id)
      })
      |> result.map_error(fn(_) { Nil })
  }
}

fn download_chapter_row(
  m: Model,
  srs: series.Series,
  volume: option.Option(series.Volume),
  kind: offline.Kind,
  chapter: series.Chapter,
) -> element.Element(Msg) {
  let download = find_download(m, srs, chapter)
  html.div([attribute.class("flex items-center gap-3 px-3 py-2")], [
    html.div([attribute.class("min-w-0 flex-1")], [
      html.p([attribute.class("truncate text-sm text-zinc-200")], [
        element.text(chapter.title),
      ]),
      html.p([attribute.class("truncate text-xs text-zinc-500")], [
        element.text(chapter_meta(download, chapter)),
      ]),
    ]),
    case download {
      Error(_) -> element.none()
      Ok(saved) -> download_row_progress(saved)
    },
    download_row_action(m, volume, kind, chapter, download),
  ])
}

fn chapter_meta(
  download: Result(offline.Download, Nil),
  chapter: series.Chapter,
) -> String {
  let pages = int.to_string(chapter.pages) <> " pages"
  case download {
    Error(_) -> pages
    Ok(saved) -> pages <> " · " <> download_status(saved)
  }
}

fn download_row_progress(download: offline.Download) -> element.Element(Msg) {
  case download.status {
    offline.Queued -> element.none()
    _ ->
      html.div(
        [
          attribute.class(
            "hidden h-1 w-16 shrink-0 overflow-hidden rounded-full bg-zinc-800 sm:block",
          ),
        ],
        [
          html.div(
            [
              attribute.class(case download.status {
                offline.Complete -> "h-full rounded-full bg-emerald-500"
                offline.Failed -> "h-full rounded-full bg-red-400"
                _ -> "h-full rounded-full bg-violet-500"
              }),
              attribute.style(
                "width",
                float.to_string(download_progress_percent(download)) <> "%",
              ),
            ],
            [],
          ),
        ],
      )
  }
}

fn download_row_action(
  m: Model,
  volume: option.Option(series.Volume),
  kind: offline.Kind,
  chapter: series.Chapter,
  download: Result(offline.Download, Nil),
) -> element.Element(Msg) {
  case download {
    Error(_) ->
      button.icon("ph ph-[download-simple]", "Download " <> chapter.title, [
        button.secondary(),
        attribute.disabled(m.download_busy),
        event.on_click(model.DownloadChapter(chapter, volume, kind)),
      ])
    Ok(saved) ->
      html.div([attribute.class("flex shrink-0 items-center gap-1")], [
        case saved.status {
          offline.Complete ->
            html.a(
              [
                attribute.href("/read/" <> int.to_string(saved.chapter_id)),
                attribute.class(
                  "px-1 text-sm text-violet-400 hover:text-violet-300",
                ),
              ],
              [element.text("Read")],
            )
          _ ->
            button.icon("ph ph-[arrow-clockwise]", "Finish Download", [
              button.secondary(),
              attribute.disabled(m.download_busy),
              event.on_click(model.DownloadChapter(chapter, volume, kind)),
            ])
        },
        button.icon("ph ph-[trash]", "Delete download", [
          button.ghost(),
          attribute.disabled(m.download_busy),
          event.on_click(model.DeleteDownload(saved)),
        ]),
      ])
  }
}

fn download_progress_percent(download: offline.Download) -> Float {
  case download.pages <= 0 {
    True -> 0.0
    False ->
      int.to_float(download.completed_pages)
      /. int.to_float(download.pages)
      *. 100.0
  }
}

fn download_status(download: offline.Download) -> String {
  case download.status {
    offline.Queued -> "queued"
    offline.Downloading ->
      int.to_string(download.completed_pages)
      <> "/"
      <> int.to_string(download.pages)
    offline.Partial ->
      "partial "
      <> int.to_string(download.completed_pages)
      <> "/"
      <> int.to_string(download.pages)
    offline.Complete -> "available offline"
    offline.Failed -> "failed"
  }
}

fn tab_button(label: String, active: Bool, msg: Msg) {
  html.button(
    [
      attribute.class("pb-2 px-1 text-sm border-b-2 -mb-px transition-colors"),
      case active {
        True -> attribute.class("font-medium border-violet-500 text-white")
        False ->
          attribute.class(
            "font-light border-transparent text-zinc-400 hover:text-white",
          )
      },
      event.on_click(msg),
    ],
    [element.text(label)],
  )
}

fn cover_card(
  cover_url: String,
  title: String,
  subtitle: option.Option(String),
  pct: Float,
  complete: Bool,
  attrs: List(attribute.Attribute(Msg)),
) {
  html.div(
    [attribute.class("w-28 sm:w-40 space-y-2 cursor-pointer group"), ..attrs],
    [
      html.img([
        attribute.class(
          "rounded bg-zinc-800 w-full object-cover h-40 sm:h-60 group-hover:brightness-110 transition",
        ),
        attribute.src(cover_url),
        attribute.attribute("loading", "lazy"),
        attribute.alt(title),
      ]),
      html.div([attribute.class("space-y-1")], [
        html.span([attribute.class("font-medium text-sm block")], [
          element.text(title),
        ]),
        case subtitle {
          option.None -> element.none()
          option.Some(s) ->
            html.span([attribute.class("text-xs text-zinc-400 block")], [
              element.text(s),
            ])
        },
        html.div(
          [attribute.class("h-1 bg-zinc-700 rounded-full overflow-hidden mt-1")],
          [
            html.div(
              [
                attribute.class(case complete {
                  True -> "h-full bg-emerald-500 rounded-full"
                  False -> "h-full bg-violet-500 rounded-full"
                }),
                attribute.style("width", float.to_string(pct) <> "%"),
              ],
              [],
            ),
          ],
        ),
      ]),
    ],
  )
}
