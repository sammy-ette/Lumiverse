import gleam/bool
import gleam/float
import gleam/int
import gleam/javascript/array
import gleam/list
import gleam/option
import gleam/order
import gleam/result
import gleam/string
import gleam/uri
import localstorage
import lumiverse/api/account
import lumiverse/api/image_url
import lumiverse/api/reader
import lumiverse/api/scrobble
import lumiverse/api/series
import lumiverse/components
import lumiverse/pages/reader/display/long_strip
import lumiverse/pages/reader/display/single
import lumiverse/pages/reader/elements
import lumiverse/pages/reader/hint
import lumiverse/pages/reader/menu
import lumiverse/pages/reader/model
import lumiverse/pages/reader/settings
import lumiverse/pages/reader/utils
import lumiverse/offline
import lustre
import lustre/attribute
import lustre/component
import lustre/effect
import lustre/element
import lustre/element/html
import modem
import plinth/browser/document
import plinth/browser/element as plinth_element
import plinth/browser/shadow
import plinth/browser/window

pub fn register() {
  let app =
    lustre.component(init, update, view, [
      component.on_attribute_change("chapter-id", fn(value) {
        int.parse(value) |> result.map(model.ID)
      }),
      component.on_attribute_change("page", fn(value) {
        int.parse(value) |> result.map(model.Page)
      }),
      component.on_disconnect(model.Unmount),
    ])
  lustre.register(app, "reader-page")
}

pub fn element(attrs: List(attribute.Attribute(a))) {
  element.element(
    "reader-page",
    [attribute.class("w-full h-screen block"), ..attrs],
    [],
  )
}

pub fn id(id: String) {
  attribute.attribute("chapter-id", id)
}

pub fn page(page: option.Option(Int)) {
  attribute.attribute("page", case page {
    option.Some(value) -> int.to_string(value)
    option.None -> ""
  })
}

pub fn init(_) {
  let prefs = settings.load_prefs()
  let show_hint = localstorage.read("reader_hint_seen") |> result.is_error
  #(
    model.Model(
      id: 0,
      requested_page: option.None,
      offline_chapter: option.None,
      offline_downloads: [],
      loading: True,
      progress: option.None,
      prev_chapter: option.None,
      next_chapter: option.None,
      chapter_info: option.None,
      pending_chapter_info: option.None,
      image_loaded: False,
      show_hint:,
      show_settings: False,
      show_menu: False,
      settings_section: model.PageLayout,
      reading_mode: model.PageByPage,
      prefs:,
      zen: False,
      editing_page: False,
      scrubber_hovered: False,
      strip_loaded: 10,
    ),
    effect.batch([
      effect.from(fn(dispatch) {
        utils.add_listener("keydown", fn(raw) {
          case utils.event_key(raw) {
            "ArrowRight" | "d" | "l" -> dispatch(model.NavigateRight)
            "ArrowLeft" | "a" | "h" -> dispatch(model.NavigateLeft)
            "ArrowUp" | "w" -> dispatch(model.ScrollUp)
            "ArrowDown" | "s" -> dispatch(model.ScrollDown)
            "z" -> dispatch(model.ToggleZen)
            _ -> Nil
          }
        })
        Nil
      }),
      effect.from(fn(dispatch) {
        utils.add_listener("fullscreenchange", fn(_) {
          let doc = window.document(window.self())
          let is_fullscreen = document.fullscreen_element(doc) |> result.is_ok
          dispatch(model.SyncZen(is_fullscreen))
        })
        Nil
      }),
      effect.from(fn(dispatch) {
        utils.add_listener("scroll", fn(_) { dispatch(model.LongStripScroll) })
        Nil
      }),
    ]),
  )
}

fn build_page_url(chapter_id: Int, page: Int) -> String {
  let user = account.get()
  image_url.reader_page(chapter_id, page, user |> account.image_key)
}

fn preload_pages(
  _m: model.Model,
  chapter_id: Int,
  from_page: Int,
  max_page: Int,
  count: Int,
) -> effect.Effect(model.Msg) {
  effect.from(fn(_) {
    utils.range(1, count)
    |> list.each(fn(offset) {
      let page = from_page + offset
      case page <= max_page {
      True -> utils.preload_image(build_page_url(chapter_id, page))
        False -> Nil
      }
    })
  })
}

fn save_progress_effect(
  m: model.Model,
  progress: reader.Progress,
) -> effect.Effect(model.Msg) {
  case m.offline_chapter {
    option.Some(download) ->
      effect.from(fn(dispatch) {
        offline.save_progress(download, progress, fn(result) {
          dispatch(model.OfflineProgressSaved(result))
          Nil
        })
        Nil
      })
    option.None -> reader.save_progress(progress, model.ProgressUpdate)
  }
}

fn apply_chapter_info(
  m: model.Model,
  chapter_info: reader.ChapterInfo,
) -> #(model.Model, effect.Effect(model.Msg)) {
  let assert option.Some(Ok(progress)) = m.progress
  let requested_page = case m.requested_page {
    option.Some(page) ->
      case chapter_info.pages > 0 {
        True -> int.clamp(page, min: 0, max: chapter_info.pages - 1)
        False -> 0
      }
    option.None -> progress.page_number
  }
  let updated_progress =
    reader.Progress(
      ..progress,
      series_id: chapter_info.series_id,
      volume_id: chapter_info.volume_id,
      page_number: requested_page,
    )
  let m =
    model.Model(
      ..m,
      loading: False,
      progress: option.Some(Ok(updated_progress)),
      chapter_info: option.Some(chapter_info),
      pending_chapter_info: option.None,
    )
  utils.update_title(m)
  #(
    m,
    effect.batch([
      reader.prev_chapter(
        chapter_info.series_id,
        chapter_info.volume_id,
        m.id,
        model.PreviousChapter,
      ),
      reader.next_chapter(
        chapter_info.series_id,
        chapter_info.volume_id,
        m.id,
        model.NextChapter,
      ),
      series.metadata(chapter_info.series_id, model.SeriesMetadataRetrieved),
      case m.reading_mode {
        model.LongStrip -> effect.from(fn(_) { utils.observe_lazy_images() })
        model.PageByPage ->
          preload_pages(
            m,
            updated_progress.chapter_id,
            updated_progress.page_number,
            chapter_info.pages - 1,
            m.prefs.preload_count,
          )
      },
    ]),
  )
}

fn apply_offline_chapter(
  m: model.Model,
  download: offline.Download,
  downloads: List(offline.Download),
) -> #(model.Model, effect.Effect(model.Msg)) {
  let volume_id = option.unwrap(download.volume_id, 0)
  let pages = download.pages |> int.max(0)
  let page_number = case pages {
    0 -> 0
    _ -> int.clamp(
      case m.requested_page {
        option.Some(page) -> page
        option.None -> download.progress_page
      },
      min: 0,
      max: pages - 1,
    )
  }
  let chapter_info = reader.ChapterInfo(
    volume_id: volume_id,
    series_id: download.series_id,
    series_name: download.series_name,
    library_id: download.library_id,
    pages:,
    subtitle: download.subtitle,
  )
  let progress = reader.Progress(
    volume_id:,
    chapter_id: download.chapter_id,
    page_number:,
    series_id: download.series_id,
    library_id: download.library_id,
  )
  let #(prev_chapter, next_chapter) =
    offline_neighbors(downloads, download.series_id, download.chapter_id)
  let m = model.Model(
    ..m,
    id: download.chapter_id,
    loading: False,
    offline_chapter: option.Some(download),
    progress: option.Some(Ok(progress)),
    chapter_info: option.Some(chapter_info),
    pending_chapter_info: option.None,
    prev_chapter:,
    next_chapter:,
    offline_downloads: downloads,
  )
  utils.update_title(m)
  #(
    m,
    case m.reading_mode {
      model.LongStrip -> effect.from(fn(_) { utils.observe_lazy_images() })
      model.PageByPage ->
        preload_pages(
          m,
          progress.chapter_id,
          progress.page_number,
          pages - 1,
          m.prefs.preload_count,
        )
    },
  )
}

fn offline_neighbors(
  downloads: List(offline.Download),
  series_id: Int,
  chapter_id: Int,
) -> #(option.Option(Int), option.Option(Int)) {
  let sorted =
    downloads
    |> list.filter(fn(download) {
      download.status == offline.Complete && download.series_id == series_id
    })
    |> list.sort(fn(a, b) {
      let sort_cmp = float.compare(a.sort_order, b.sort_order)
      case sort_cmp {
        order.Eq -> {
          let volume_order = float.compare(a.volume_order, b.volume_order)
          case volume_order {
            order.Eq -> int.compare(a.chapter_id, b.chapter_id)
            _ -> volume_order
          }
        }
        _ -> sort_cmp
      }
    })
  find_offline_neighbors(sorted, chapter_id, option.None)
}

fn find_offline_neighbors(
  downloads: List(offline.Download),
  chapter_id: Int,
  previous: option.Option(Int),
) -> #(option.Option(Int), option.Option(Int)) {
  case downloads {
    [] -> #(option.None, option.None)
    [download, ..rest] ->
      case download.chapter_id == chapter_id {
        True -> #(
          previous,
          case list.first(rest) {
            Ok(next) -> option.Some(next.chapter_id)
            Error(_) -> option.None
          },
        )
        False -> find_offline_neighbors(rest, chapter_id, option.Some(download.chapter_id))
      }
  }
}

pub fn update(m: model.Model, msg: model.Msg) {
  case msg {
    model.Page(page) -> {
      let requested_page = case page <= 1 {
        True -> 0
        False -> page - 1
      }
      let m = model.Model(..m, requested_page: option.Some(requested_page))
      case m.chapter_info, m.progress {
        option.Some(_), option.Some(Ok(_)) -> update(m, model.GoToPage(requested_page))
        _, _ -> #(m, effect.none())
      }
    }
    model.ID(id) -> #(
      model.Model(
        ..m,
        id:,
        requested_page: option.None,
        offline_chapter: option.None,
        offline_downloads: [],
        loading: True,
        progress: option.None,
        chapter_info: option.None,
        pending_chapter_info: option.None,
        prev_chapter: option.None,
        next_chapter: option.None,
      ),
      effect.batch([
        reader.progress(id, model.ProgressRetrieved),
        reader.chapter_info(id, model.ChapterInfoRetrieved),
        effect.from(fn(dispatch) {
          offline.load(fn(result) {
            dispatch(model.OfflineDownloadsRetrieved(result))
            Nil
          })
          Nil
        }),
      ]),
    )

    model.ProgressRetrieved(Ok(progress)) ->
      case m.offline_chapter {
        option.Some(_) -> #(m, effect.none())
        option.None ->
          case m.pending_chapter_info {
            option.Some(chapter_info) ->
              apply_chapter_info(
                model.Model(
                  ..m,
                  progress: option.Some(Ok(progress)),
                  pending_chapter_info: option.None,
                ),
                chapter_info,
              )
            option.None -> #(
              model.Model(..m, progress: option.Some(Ok(progress))),
              effect.none(),
            )
          }
      }

    model.ChapterInfoRetrieved(Ok(chapter_info)) ->
      case m.offline_chapter {
        option.Some(_) -> #(m, effect.none())
        option.None ->
          case m.progress {
            option.Some(Ok(_)) -> apply_chapter_info(m, chapter_info)
            _ -> #(
              model.Model(..m, pending_chapter_info: option.Some(chapter_info)),
              effect.none(),
            )
          }
      }
    model.OfflineDownloadsRetrieved(Ok(downloads)) -> {
      let m = model.Model(..m, offline_downloads: downloads)
      case list.find(downloads, fn(download) {
        download.chapter_id == m.id && download.status == offline.Complete
      }) {
        Ok(download) -> apply_offline_chapter(m, download, downloads)
        Error(_) -> #(m, effect.none())
      }
    }
    model.OfflineDownloadsRetrieved(Error(_)) -> #(m, effect.none())

    model.OfflineProgressSaved(Ok(Nil)) -> update(m, model.ProgressUpdate(Ok(Nil)))
    model.OfflineProgressSaved(Error(_)) -> update(m, model.ProgressUpdate(Ok(Nil)))

    model.NextChapterInfoPrefetched(_) -> #(m, effect.none())
    model.SeriesMetadataRetrieved(Ok(meta)) -> {
      let is_manhwa =
        list.any(meta.tags |> list.append(meta.genres), fn(t) {
          t.title |> string.lowercase == "manhwa"
        })
      case is_manhwa, m.reading_mode {
        True, model.PageByPage -> #(
          model.Model(..m, reading_mode: model.LongStrip),
          effect.from(fn(_) { utils.observe_lazy_images() }),
        )
        _, _ -> #(m, effect.none())
      }
    }
    model.PreviousChapter(Ok(id)) ->
      case m.offline_chapter {
        option.Some(_) -> #(m, effect.none())
        option.None -> #(
          model.Model(..m, prev_chapter: case id {
            -1 -> option.None
            _ -> option.Some(id)
          }),
          effect.none(),
        )
      }
    model.NextChapter(Ok(id)) ->
      case m.offline_chapter {
        option.Some(_) -> #(m, effect.none())
        option.None -> #(
          model.Model(..m, next_chapter: case id {
            -1 -> option.None
            _ -> option.Some(id)
          }),
          effect.none(),
        )
      }
    model.NavigateRight ->
      case m.prefs.direction {
        model.LTR -> update(m, model.Next)
        model.RTL -> update(m, model.Previous)
      }
    model.NavigateLeft ->
      case m.prefs.direction {
        model.LTR -> update(m, model.Previous)
        model.RTL -> update(m, model.Next)
      }
    model.Next -> {
      let assert option.Some(chapter_info) = m.chapter_info
      let assert option.Some(Ok(current_progress)) = m.progress
      let advanced_progress =
        reader.Progress(
          ..current_progress,
          page_number: current_progress.page_number + 1
            |> int.clamp(min: 0, max: chapter_info.pages),
        )
      utils.scroll_reader()
      // Prefetch next chapter's chapter_info when near the end of the current chapter
      // chapter_info is slow on the server on first request
      let prefetch_eff = case
        m.next_chapter,
        advanced_progress.page_number >= chapter_info.pages - 10
      {
        option.Some(next_id), True ->
          reader.chapter_info(next_id, model.NextChapterInfoPrefetched)
        _, _ -> effect.none()
      }
      let preload_eff =
        preload_pages(
          m,
          advanced_progress.chapter_id,
          advanced_progress.page_number,
          chapter_info.pages - 1,
          m.prefs.preload_count,
        )
      #(
        model.Model(
          ..m,
          progress: option.Some(Ok(advanced_progress)),
          image_loaded: False,
        ),
        effect.batch([
          save_progress_effect(m, advanced_progress),
          prefetch_eff,
          preload_eff,
        ]),
      )
    }
    model.Previous -> {
      let assert option.Some(Ok(current_progress)) = m.progress
      case current_progress.page_number - 1 {
        -1 ->
          case m.prev_chapter {
            option.None -> #(m, effect.none())
            option.Some(prev_chapter) -> {
              let assert Ok(prev_uri) =
                uri.parse("/read/" <> int.to_string(prev_chapter))
              #(m, modem.load(prev_uri))
            }
          }
        num -> {
          let assert option.Some(chapter_info) = m.chapter_info
          let num = case current_progress.page_number == chapter_info.pages {
            True -> num - 1
            False -> num
          }
          let advanced_progress =
            reader.Progress(..current_progress, page_number: num)
          utils.scroll_reader()
          #(
            model.Model(
              ..m,
              progress: option.Some(Ok(advanced_progress)),
              image_loaded: False,
            ),
            effect.batch([
              save_progress_effect(m, advanced_progress),
              preload_pages(
                m,
                advanced_progress.chapter_id,
                advanced_progress.page_number,
                chapter_info.pages - 1,
                m.prefs.preload_count,
              ),
            ]),
          )
        }
      }
    }
    model.GoToPage(page) -> {
      let assert option.Some(Ok(current_progress)) = m.progress
      let assert option.Some(chapter_info) = m.chapter_info
      let clamped = int.clamp(page, min: 0, max: chapter_info.pages - 1)
      let new_progress =
        reader.Progress(..current_progress, page_number: clamped)
      utils.scroll_reader()
      #(
        model.Model(
          ..m,
          progress: option.Some(Ok(new_progress)),
          image_loaded: False,
          editing_page: False,
        ),
        effect.batch([
          save_progress_effect(m, new_progress),
          preload_pages(
            m,
            new_progress.chapter_id,
            new_progress.page_number,
            chapter_info.pages - 1,
            m.prefs.preload_count,
          ),
        ]),
      )
    }
    model.EditPage -> #(model.Model(..m, editing_page: True), effect.none())
    model.ConfirmPageEdit(str) ->
      case int.parse(str) {
        Error(_) -> #(model.Model(..m, editing_page: False), effect.none())
        Ok(n) -> update(m, model.GoToPage(n - 1))
      }
    model.EndStrip -> {
      let assert option.Some(chapter_info) = m.chapter_info
      let assert option.Some(Ok(current_progress)) = m.progress
      let finished_progress =
        reader.Progress(..current_progress, page_number: chapter_info.pages)
      #(
        model.Model(..m, progress: option.Some(Ok(finished_progress))),
        effect.batch([
          save_progress_effect(m, finished_progress),
          effect.from(fn(_) { utils.window_scroll_to(0.0) }),
        ]),
      )
    }
    model.ProgressUpdate(Ok(Nil)) -> {
      let assert option.Some(chapter_info) = m.chapter_info
      let assert option.Some(Ok(current_progress)) = m.progress
      case int.compare(current_progress.page_number, chapter_info.pages) {
        order.Eq -> {
          let next_uri = case m.next_chapter {
            option.None ->
              "/series/" <> int.to_string(current_progress.series_id)
            option.Some(next_chapter) -> "/read/" <> int.to_string(next_chapter)
          }
          #(
            model.Model(..m, progress: option.None),
            effect.batch([
              modem.push(next_uri, option.None, option.None),
              case m.offline_chapter {
                option.Some(_) -> effect.none()
                option.None ->
                  scrobble.report_chapter_read(
                    current_progress.series_id,
                    current_progress.chapter_id,
                    fn(_) { model.Nothing },
                  )
              },
            ]),
          )
        }
        _ -> #(m, effect.none())
      }
    }
    model.PageLoaded -> #(
      model.Model(..m, image_loaded: True, loading: False),
      effect.none(),
    )
    model.DismissHint -> {
      localstorage.write("reader_hint_seen", "1")
      #(model.Model(..m, show_hint: False), effect.none())
    }
    model.ToggleSettings -> #(
      model.Model(
        ..m,
        show_settings: m.show_settings |> bool.negate,
        show_menu: False,
      ),
      effect.none(),
    )
    model.ToggleZen -> {
      case m.zen {
        False -> #(
          model.Model(..m, zen: True),
          effect.from(fn(_) {
            utils.capture_window_scroll()
            let assert Ok(host) =
              document.get_elements_by_tag_name("reader-page")
              |> array.get(0)
            let assert Ok(root) = shadow.shadow_root(host)
            let assert Ok(reader_div) =
              shadow.query_selector(root, "#reader-content")
            let _ = plinth_element.request_fullscreen(reader_div)
            Nil
          }),
        )
        True -> #(
          model.Model(..m, zen: False),
          effect.from(fn(_) {
            utils.capture_element_scroll()
            let _ = document.exit_fullscreen(window.document(window.self()))
            Nil
          }),
        )
      }
    }
    model.SyncZen(is_fullscreen) -> #(
      model.Model(..m, zen: is_fullscreen),
      effect.from(fn(_) {
        case is_fullscreen {
          True -> utils.apply_scroll_to_element()
          False -> utils.apply_scroll_to_window()
        }
      }),
    )
    model.ScrollUp -> #(
      m,
      effect.from(fn(_) { utils.do_scroll_by(-m.prefs.scroll_speed) }),
    )
    model.ScrollDown -> #(
      m,
      effect.from(fn(_) { utils.do_scroll_by(m.prefs.scroll_speed) }),
    )
    model.ScrubberHover(hovered) -> #(
      model.Model(..m, scrubber_hovered: hovered),
      effect.none(),
    )
    model.LongStripScroll if m.reading_mode == model.LongStrip -> {
      let #(scroll_top, scroll_height, client_height) = case m.zen {
        True -> {
          let assert Ok(host) =
            document.get_elements_by_tag_name("reader-page")
            |> array.get(0)
          let assert Ok(root) = shadow.shadow_root(host)
          let assert Ok(reader_div) =
            shadow.query_selector(root, "#reader-content")
          #(
            plinth_element.scroll_top(reader_div),
            plinth_element.scroll_height(reader_div),
            plinth_element.client_height(reader_div) |> int.to_float,
          )
        }
        False -> {
          let win = window.self()
          #(
            window.scroll_y(win) |> int.to_float,
            document.body() |> plinth_element.scroll_height,
            window.inner_height(win) |> int.to_float,
          )
        }
      }

      let pages = case m.chapter_info {
        option.Some(info) -> info.pages
        option.None -> 0
      }
      case scroll_top +. client_height >=. scroll_height -. 100.0 {
        True -> #(
          model.Model(
            ..m,
            strip_loaded: m.strip_loaded + 10 |> int.clamp(0, pages - 1),
          ),
          effect.none(),
        )
        False -> #(m, effect.none())
      }
    }
    model.ToggleMenu -> menu.update(m, msg)
    model.Unmount -> #(m, effect.from(fn(_) { utils.remove_listeners() }))
    _ -> settings.update(m, msg)
  }
}

pub fn view(m: model.Model) {
  utils.update_title(m)

  case m.progress {
    option.None | option.Some(Error(_)) -> element.none()
    option.Some(Ok(progress)) -> reader_view(m, progress)
  }
}

fn reader_view(m: model.Model, progress: reader.Progress) {
  let user = account.get()
  let page_image_url = fn(page: Int) {
    image_url.reader_page(progress.chapter_id, page, user |> account.image_key)
  }

  html.div(
    [
      attribute.id("reader-page"),
      attribute.class("relative flex flex-col bg-zinc-950 min-h-screen"),
      components.redirect_click(model.Nothing),
    ],
    [
      settings.panel(m),
      menu.panel(m),
      hint.overlay(m),

      // actual reader content
      elements.reader_header(m),
      case m.reading_mode {
        model.PageByPage -> single.view(m, progress, page_image_url)
        model.LongStrip -> long_strip.view(m, progress, page_image_url)
      },
    ],
  )
}
