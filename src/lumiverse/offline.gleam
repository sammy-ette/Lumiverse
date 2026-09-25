import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option
import gleam/result
import localstorage
import lumiverse/api/image_url
import lumiverse/api/reader
import lumiverse/api/series

@external(javascript, "./offline_ffi.mjs", "fetchPage")
fn fetch_page_raw(
  url: String,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil

@external(javascript, "./offline_ffi.mjs", "deleteCachedPages")
fn delete_cached_pages_raw(
  chapter_id: Int,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil

@external(javascript, "./offline_ffi.mjs", "postProgress")
fn post_progress_raw(
  token: String,
  body: String,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil

@external(javascript, "./offline_ffi.mjs", "isOnline")
pub fn is_online() -> Bool

@external(javascript, "./offline_ffi.mjs", "watchOnline")
pub fn watch_online(callback: fn() -> Nil) -> Nil

pub type Download {
  Download(
    key: String,
    series_id: Int,
    series_name: String,
    volume_id: option.Option(Int),
    volume_name: option.Option(String),
    volume_order: Float,
    kind: Kind,
    chapter_id: Int,
    chapter_title: String,
    sort_order: Float,
    pages: Int,
    completed_pages: Int,
    progress_page: Int,
    progress_pending: Bool,
    status: Status,
    error: option.Option(String),
    library_id: Int,
    subtitle: String,
  )
}

pub type Kind {
  Chapter
  Special
}

pub type Status {
  Queued
  Downloading
  Partial
  Complete
  Failed
}

pub type Event {
  Started(key: String, completed: Int, total: Int)
  Progress(key: String, completed: Int, total: Int)
  Finished(key: String, completed: Int, total: Int)
  DownloadError(key: String, error: String)
}

const manifest_key = "lumiverse_downloads"

pub fn load(
  callback: fn(Result(List(Download), String)) -> Nil,
) -> Nil {
  callback(read_downloads())
}

pub fn start_download(
  srs: series.Series,
  volume: option.Option(series.Volume),
  kind: Kind,
  chapter: series.Chapter,
  api_key: String,
  callback: fn(Event) -> Nil,
) -> Nil {
  let fresh = new_download(srs, volume, kind, chapter)
  let download = case read_downloads() {
    Ok(downloads) ->
      case list.find(downloads, fn(saved) { saved.key == fresh.key }) {
        Ok(saved) -> saved
        Error(_) -> fresh
      }
    Error(_) -> fresh
  }
  begin_download(api_key, download, callback)
}

pub fn resume_download(
  download: Download,
  api_key: String,
  callback: fn(Event) -> Nil,
) -> Nil {
  begin_download(api_key, download, callback)
}

pub fn delete_chapter(
  download: Download,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  delete_cached_pages_raw(download.chapter_id, fn(result) {
    case result {
      Error(error) -> callback(Error(error))
      Ok(_) -> {
        let saved = case read_downloads() {
          Ok(downloads) ->
            write_downloads(
              list.filter(downloads, fn(item) { item.key != download.key }),
            )
          Error(error) -> Error(error)
        }
        callback(saved)
      }
    }
    Nil
  })
}

pub fn delete_series(
  series_id: Int,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  case read_downloads() {
    Error(error) -> callback(Error(error))
    Ok(downloads) -> {
      let series_downloads = list.filter(downloads, fn(item) {
        item.series_id == series_id
      })
      delete_chapter_pages(series_downloads, fn(result) {
        case result {
          Error(error) -> callback(Error(error))
          Ok(_) -> callback(write_downloads(
            list.filter(downloads, fn(item) { item.series_id != series_id }),
          ))
        }
        Nil
      })
    }
  }
}

pub fn clear(
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  case read_downloads() {
    Error(error) -> callback(Error(error))
    Ok(downloads) -> delete_chapter_pages(downloads, fn(result) {
      case result {
        Error(error) -> callback(Error(error))
        Ok(_) -> {
          let _ = localstorage.remove(manifest_key)
          callback(Ok(Nil))
        }
      }
      Nil
    })
  }
}

fn delete_chapter_pages(
  downloads: List(Download),
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  case downloads {
    [] -> callback(Ok(Nil))
    [download, ..rest] ->
      delete_cached_pages_raw(download.chapter_id, fn(result) {
        case result {
          Error(error) -> callback(Error(error))
          Ok(_) -> delete_chapter_pages(rest, callback)
        }
        Nil
      })
  }
}

pub fn save_progress(
  download: Download,
  progress: reader.Progress,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  let updated = Download(
    ..download,
    series_id: case progress.series_id > 0 {
      True -> progress.series_id
      False -> download.series_id
    },
    volume_id: case progress.volume_id > 0 {
      True -> option.Some(progress.volume_id)
      False -> download.volume_id
    },
    progress_page: progress.page_number,
    progress_pending: True,
    library_id: case progress.library_id > 0 {
      True -> progress.library_id
      False -> download.library_id
    },
  )
  let saved = case read_downloads() {
    Ok(downloads) ->
      write_downloads(replace_download(downloads, updated))
    Error(error) -> Error(error)
  }
  callback(saved)
}

pub fn sync(
  token: String,
  callback: fn(Result(Bool, String)) -> Nil,
) -> Nil {
  case read_downloads() {
    Error(error) -> callback(Error(error))
    Ok(downloads) -> sync_pending(token, downloads, [], False, callback)
  }
}

fn begin_download(
  api_key: String,
  download: Download,
  callback: fn(Event) -> Nil,
) -> Nil {
  let total = positive(download.pages)
  let current = Download(
    ..download,
    pages: total,
    completed_pages: clamp(download.completed_pages, total),
    status: Downloading,
    error: option.None,
  )
  case save_download(current) {
    Error(error) -> callback(DownloadError(current.key, error))
    Ok(_) -> {
      callback(Started(current.key, current.completed_pages, total))
      download_pages(
        current,
        page_urls(current, api_key),
        0,
        total,
        callback,
      )
  }
  }
}

fn download_pages(
  current: Download,
  remaining: List(String),
  processed: Int,
  total: Int,
  callback: fn(Event) -> Nil,
) -> Nil {
  case remaining {
    [] -> finish_download(current, total, callback)
    [url, ..rest] ->
      fetch_page_with_retry(url, 3, fn(result) {
        case result {
          Error(error) -> fail_download(current, error, callback)
          Ok(_) -> {
            let completed = processed + 1
            case completed <= current.completed_pages {
              True -> download_pages(
                current,
                rest,
                completed,
                total,
                callback,
              )
              False -> {
                let updated = Download(
                  ..current,
                  completed_pages: completed,
                  status: Downloading,
                  error: option.None,
                )
                case save_download(updated) {
                  Error(save_error) ->
                    fail_download(updated, save_error, callback)
                  Ok(_) -> {
                    callback(Progress(updated.key, completed, total))
                    download_pages(
                      updated,
                      rest,
                      completed,
                      total,
                      callback,
                    )
                  }
                }
              }
            }
            Nil
          }
        }
        Nil
      })
  }
}

fn fetch_page_with_retry(
  url: String,
  attempts: Int,
  callback: fn(Result(Nil, String)) -> Nil,
) -> Nil {
  fetch_page_raw(url, fn(result) {
    case result {
      Ok(_) -> callback(Ok(Nil))
      Error(_) if attempts > 1 -> fetch_page_with_retry(url, attempts - 1, callback)
      Error(error) -> callback(Error(error))
    }
    Nil
  })
}

fn finish_download(
  current: Download,
  total: Int,
  callback: fn(Event) -> Nil,
) -> Nil {
  let completed = Download(
    ..current,
    pages: total,
    completed_pages: total,
    status: Complete,
    error: option.None,
  )
  case save_download(completed) {
    Error(error) -> callback(DownloadError(completed.key, error))
    Ok(_) -> callback(Finished(completed.key, total, total))
  }
}

fn fail_download(
  current: Download,
  error: String,
  callback: fn(Event) -> Nil,
) -> Nil {
  let failed = Download(
    ..current,
    status: case current.completed_pages > 0 {
      True -> Partial
      False -> Failed
    },
    error: option.Some(error),
  )
  let _ = save_download(failed)
  callback(DownloadError(failed.key, error))
}

fn sync_pending(
  token: String,
  remaining: List(Download),
  kept: List(Download),
  changed: Bool,
  callback: fn(Result(Bool, String)) -> Nil,
) -> Nil {
  case remaining {
    [] -> {
      let downloads = list.reverse(kept)
      case changed {
        True ->
          case write_downloads(downloads) {
            Ok(_) -> callback(Ok(True))
            Error(error) -> callback(Error(error))
          }
        False -> callback(Ok(False))
      }
    }
    [download, ..rest] ->
      case download.progress_pending && download.library_id > 0 {
        False -> sync_pending(
          token,
          rest,
          [download, ..kept],
          changed,
          callback,
        )
        True ->
          post_progress_raw(token, progress_body(download), fn(result) {
            case result {
              Ok(_) -> sync_pending(
                token,
                rest,
                [Download(..download, progress_pending: False), ..kept],
                True,
                callback,
              )
              Error(_) -> sync_pending(
                token,
                rest,
                [download, ..kept],
                changed,
                callback,
              )
            }
          })
      }
  }
}


fn page_urls(download: Download, api_key: String) -> List(String) {
  page_numbers(download.pages)
  |> list.map(fn(page) {
    image_url.reader_page(
      download.chapter_id,
      page,
      api_key,
    )
  })
}

fn new_download(
  srs: series.Series,
  volume: option.Option(series.Volume),
  kind: Kind,
  chapter: series.Chapter,
) -> Download {
  let #(volume_id, volume_name, volume_order) = case volume {
    option.None -> #(option.None, option.None, 0.0)
    option.Some(vol) -> #(
      option.Some(vol.id),
      option.Some(vol.name),
      int.to_float(vol.max_number),
    )
  }
  Download(
    key: key(srs.id, chapter.id),
    series_id: srs.id,
    series_name: srs.name,
    volume_id:,
    volume_name:,
    volume_order:,
    kind:,
    chapter_id: chapter.id,
    chapter_title: chapter.title,
    sort_order: chapter.sort_order,
    pages: positive(chapter.pages),
    completed_pages: 0,
    progress_page: 0,
    progress_pending: False,
    status: Queued,
    error: option.None,
    library_id: 0,
    subtitle: chapter.title,
  )
}

fn read_downloads() -> Result(List(Download), String) {
  case localstorage.read(manifest_key) {
    Error(_) -> Ok([])
    Ok(raw) ->
      json.parse(raw, manifest_decoder())
      |> result.map_error(fn(_) { "invalid downloads manifest" })
  }
}

fn save_download(download: Download) -> Result(Nil, String) {
  case read_downloads() {
    Ok(downloads) -> write_downloads(replace_download(downloads, download))
    Error(error) -> Error(error)
  }
}

fn replace_download(downloads: List(Download), download: Download) -> List(Download) {
  downloads
  |> list.filter(fn(item) { item.key != download.key })
  |> list.append([download])
}

fn write_downloads(downloads: List(Download)) -> Result(Nil, String) {
  let manifest = json.object([
    #("version", json.int(1)),
    #("downloads", json.array(downloads, download_to_json)),
  ])
  localstorage.write(manifest_key, json.to_string(manifest))
  Ok(Nil)
}

pub fn key(series_id: Int, chapter_id: Int) -> String {
  int.to_string(series_id) <> ":" <> int.to_string(chapter_id)
}

fn download_to_json(download: Download) -> json.Json {
  json.object([
    #("key", json.string(download.key)),
    #("seriesId", json.int(download.series_id)),
    #("seriesName", json.string(download.series_name)),
    #("volumeId", json.nullable(download.volume_id, json.int)),
    #("volumeName", json.nullable(download.volume_name, json.string)),
    #("volumeOrder", json.float(download.volume_order)),
    #("kind", json.string(kind_to_string(download.kind))),
    #("chapterId", json.int(download.chapter_id)),
    #("chapterTitle", json.string(download.chapter_title)),
    #("sortOrder", json.float(download.sort_order)),
    #("pages", json.int(download.pages)),
    #("completedPages", json.int(download.completed_pages)),
    #("progressPage", json.int(download.progress_page)),
    #("progressPending", json.bool(download.progress_pending)),
    #("status", json.string(status_to_string(download.status))),
    #("error", json.nullable(download.error, json.string)),
    #("libraryId", json.int(download.library_id)),
    #("subtitle", json.string(download.subtitle)),
  ])
}

fn kind_to_string(kind: Kind) -> String {
  case kind {
    Chapter -> "chapter"
    Special -> "special"
  }
}

fn status_to_string(status: Status) -> String {
  case status {
    Queued -> "queued"
    Downloading -> "downloading"
    Partial -> "partial"
    Complete -> "complete"
    Failed -> "failed"
  }
}

fn page_numbers(pages: Int) -> List(Int) {
  case pages <= 0 {
    True -> []
    False -> [0, ..page_numbers_from(1, pages - 1)]
  }
}

fn page_numbers_from(current: Int, last: Int) -> List(Int) {
  case current > last {
    True -> []
    False -> [current, ..page_numbers_from(current + 1, last)]
  }
}

fn positive(value: Int) -> Int {
  case value > 0 {
    True -> value
    False -> 0
  }
}

fn clamp(value: Int, maximum: Int) -> Int {
  case value < 0 {
    True -> 0
    False -> case value > maximum {
      True -> maximum
      False -> value
    }
  }
}

fn manifest_decoder() -> decode.Decoder(List(Download)) {
  decode.field("downloads", decode.list(download_decoder()), decode.success)
}

fn download_decoder() -> decode.Decoder(Download) {
  use key <- decode.field("key", decode.string)
  use series_id <- decode.field("seriesId", decode.int)
  use series_name <- decode.field("seriesName", decode.string)
  use volume_id <- decode.field("volumeId", decode.optional(decode.int))
  use volume_name <- decode.field("volumeName", decode.optional(decode.string))
  use volume_order <- decode.field("volumeOrder", decode.float)
  use kind <- decode.field("kind", kind_decoder())
  use chapter_id <- decode.field("chapterId", decode.int)
  use chapter_title <- decode.field("chapterTitle", decode.string)
  use sort_order <- decode.field("sortOrder", decode.float)
  use pages <- decode.field("pages", decode.int)
  use completed_pages <- decode.field("completedPages", decode.int)
  use progress_page <- decode.field("progressPage", decode.int)
  use progress_pending <- decode.field("progressPending", decode.optional(decode.bool))
  use status <- decode.field("status", status_decoder())
  use error <- decode.field("error", decode.optional(decode.string))
  use library_id <- decode.field("libraryId", decode.int)
  use subtitle <- decode.field("subtitle", decode.string)
  decode.success(Download(
    key:,
    series_id:,
    series_name:,
    volume_id:,
    volume_name:,
    volume_order:,
    kind:,
    chapter_id:,
    chapter_title:,
    sort_order:,
    pages:,
    completed_pages:,
    progress_page:,
    progress_pending: option.unwrap(progress_pending, False),
    status:,
    error:,
    library_id:,
    subtitle:,
  ))
}

fn kind_decoder() -> decode.Decoder(Kind) {
  decode.then(decode.string, fn(value) {
    case value {
      "special" -> decode.success(Special)
      _ -> decode.success(Chapter)
    }
  })
}

fn status_decoder() -> decode.Decoder(Status) {
  decode.then(decode.string, fn(value) {
    case value {
      "queued" -> decode.success(Queued)
      "downloading" -> decode.success(Downloading)
      "partial" -> decode.success(Partial)
      "complete" -> decode.success(Complete)
      "failed" -> decode.success(Failed)
      _ -> decode.success(Failed)
    }
  })
}

fn progress_body(download: Download) -> String {
  json.object([
    #("volumeId", json.int(option.unwrap(download.volume_id, 0))),
    #("chapterId", json.int(download.chapter_id)),
    #("pageNum", json.int(download.progress_page)),
    #("seriesId", json.int(download.series_id)),
    #("libraryId", json.int(download.library_id)),
  ])
  |> json.to_string
}
