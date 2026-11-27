import formal/form
import gleam/option
import lumiverse/api/reader
import lumiverse/api/series
import lumiverse/offline
import rsvp

pub type Tab {
  StorylineTab
  VolumesTab
  ChaptersTab
}

pub type StorylineItem {
  StorylineVolume(vol: series.Volume, sort_key: Float)
  StorylineChapter(chp: series.Chapter)
}

pub type EditorSection {
  BasicInfoSection
  TagsSection
  DetailsSection
}

pub type Queued {
  Queued(
    chapter: series.Chapter,
    volume: option.Option(series.Volume),
    kind: offline.Kind,
  )
}

pub type BasicInfoEdit {
  BasicInfoEdit(series_name: String, localized_name: String)
}

pub type DetailsEdit {
  DetailsEdit(summary: String)
}

pub type Model {
  Model(
    id: Int,
    series: option.Option(Result(series.Series, rsvp.Error)),
    details: option.Option(series.Details),
    downloads: Result(List(offline.Download), String),
    download_busy: Bool,
    download_queue: List(Queued),
    time_left: option.Option(series.Time),
    admin: Bool,
    sort_ascending: Bool,
    active_tab: Tab,
    show_downloads: Bool,
    loading_reader: Bool,
    // editor state
    show_editor: Bool,
    editor_section: EditorSection,
    new_tag_input: String,
    new_genre_input: String,
    basic_form: form.Form(BasicInfoEdit),
    details_form: form.Form(DetailsEdit),
  )
}

pub type Msg {
  SeriesID(Int)
  SeriesRetrieved(Result(series.Series, rsvp.Error))
  MetadataRetrieved(Result(series.Metadata, rsvp.Error))
  DetailsRetrieved(Result(series.Details, rsvp.Error))
  DownloadsRetrieved(Result(List(offline.Download), String))
  DownloadChapter(series.Chapter, option.Option(series.Volume), offline.Kind)
  DownloadVolume(series.Volume)
  DownloadAll
  DownloadEvent(offline.Event)
  DeleteDownload(offline.Download)
  DownloadChanged(Result(Nil, String))
  ContinuePointRetrieved(Result(reader.ContinuePoint, rsvp.Error))
  TagsRetrieved(String, Result(List(series.Tag), rsvp.Error))
  GenresRetrieved(String, Result(List(series.Tag), rsvp.Error))
  TimeLeftRetrieved(Result(series.Time, rsvp.Error))
  MetadataUpdated(Result(Nil, rsvp.Error))
  Read
  Admin(Bool)
  ToggleSort
  ReadChapter(Int)
  ReadVolume(series.Volume)
  SetTab(Tab)
  ToggleDownloads
  // editor msgs
  ShowEditor(Bool)
  SwitchEditorSection(EditorSection)
  UpdateNewTagInput(String)
  SubmitNewTag
  RemoveTag(Int)
  UpdateNewGenreInput(String)
  SubmitNewGenre
  RemoveGenre(Int)
  BasicInfoSubmitted(Result(BasicInfoEdit, form.Form(BasicInfoEdit)))
  DetailsSubmitted(Result(DetailsEdit, form.Form(DetailsEdit)))
}
