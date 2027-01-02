// The parts of Jellyfin's answers that Bloom reads, under the server's own names.

export const TICKS = 10_000_000

export interface NamedId { Name?: string; Id?: string }
export interface MediaUrl { Name?: string; Url?: string }

export interface UserData {
  PlaybackPositionTicks?: number
  PlayedPercentage?: number
  UnplayedItemCount?: number
  PlayCount?: number
  IsFavorite?: boolean
  Played?: boolean
  LastPlayedDate?: string
  ItemId?: string
}

export interface Person { Id?: string; Name?: string; Role?: string; Type?: string; PrimaryImageTag?: string }
export interface Chapter { StartPositionTicks?: number; Name?: string; ImageTag?: string }
export interface Trickplay { Width: number; Height: number; TileWidth: number; TileHeight: number; ThumbnailCount: number; Interval: number }

export interface MediaStream {
  Index: number
  Type?: string
  Codec?: string
  CodecTag?: string
  DvProfile?: number
  Profile?: string
  Level?: number
  Language?: string
  Title?: string
  DisplayTitle?: string
  IsDefault?: boolean
  IsForced?: boolean
  IsHearingImpaired?: boolean
  IsExternal?: boolean
  IsTextSubtitleStream?: boolean
  SupportsExternalStream?: boolean
  DeliveryMethod?: string
  DeliveryUrl?: string
  Path?: string
  Width?: number
  Height?: number
  BitRate?: number
  BitDepth?: number
  Channels?: number
  ChannelLayout?: string
  SampleRate?: number
  AverageFrameRate?: number
  RealFrameRate?: number
  VideoRange?: string
  /** How far a picture has to be turned to be upright. */
  Rotation?: number
  VideoRangeType?: string
  VideoDoViTitle?: string
  ColorTransfer?: string
  ColorPrimaries?: string
  PixelFormat?: string
  AudioSpatialFormat?: string
  IsInterlaced?: boolean
}

export interface MediaAttachment { Index: number; Codec?: string; FileName?: string; MimeType?: string; DeliveryUrl?: string }

export interface MediaSource {
  Id?: string
  Name?: string
  Path?: string
  Container?: string
  Size?: number
  Bitrate?: number
  RunTimeTicks?: number
  Protocol?: string
  IsRemote?: boolean
  IsInfiniteStream?: boolean
  SupportsDirectPlay?: boolean
  SupportsDirectStream?: boolean
  SupportsTranscoding?: boolean
  RequiresOpening?: boolean
  RequiresClosing?: boolean
  OpenToken?: string
  LiveStreamId?: string
  TranscodingUrl?: string
  TranscodingContainer?: string
  TranscodingSubProtocol?: string
  DefaultAudioStreamIndex?: number
  DefaultSubtitleStreamIndex?: number
  MediaStreams?: MediaStream[]
  MediaAttachments?: MediaAttachment[]
  ETag?: string
}

/** Every field is optional, because each list the server sends has a different set. */
export interface Item {
  Id: string
  ProviderIds?: Record<string, string>
  /** A catalog entry, not a Jellyfin file. */
  Seerr?: import('./listing').SeerrTitle
  Name?: string
  OriginalTitle?: string
  Type?: string
  CollectionType?: string
  MediaType?: string
  IsFolder?: boolean
  Overview?: string
  Taglines?: string[]
  Genres?: string[]
  GenreItems?: NamedId[]
  Studios?: NamedId[]
  Tags?: string[]
  ProductionYear?: number
  PremiereDate?: string
  EndDate?: string
  Status?: string
  OfficialRating?: string
  CommunityRating?: number
  CriticRating?: number
  RunTimeTicks?: number
  CumulativeRunTimeTicks?: number
  IndexNumber?: number
  IndexNumberEnd?: number
  ParentIndexNumber?: number
  ParentId?: string
  SortName?: string
  Container?: string
  Path?: string
  DateCreated?: string
  DateLastMediaAdded?: string
  LocationType?: string
  SeriesName?: string
  SeriesId?: string
  SeasonId?: string
  SeasonName?: string
  Album?: string
  AlbumId?: string
  AlbumArtist?: string
  Artists?: string[]
  ArtistItems?: NamedId[]
  AlbumArtists?: NamedId[]
  UserData?: UserData
  ChildCount?: number
  RecursiveItemCount?: number
  SongCount?: number
  LocalTrailerCount?: number
  SpecialFeatureCount?: number
  RemoteTrailers?: MediaUrl[]
  ExternalUrls?: MediaUrl[]
  People?: Person[]
  Chapters?: Chapter[]
  Trickplay?: Record<string, Record<string, Trickplay>>
  MediaSources?: MediaSource[]
  MediaStreams?: MediaStream[]
  MediaSourceCount?: number
  PartCount?: number
  HasLyrics?: boolean
  HasSubtitles?: boolean
  CanDelete?: boolean
  CanDownload?: boolean
  NormalizationGain?: number
  AlbumNormalizationGain?: number
  PlaylistItemId?: string
  ExtraType?: string
  ImageTags?: Record<string, string>
  BackdropImageTags?: string[]
  PrimaryImageAspectRatio?: number
  ImageBlurHashes?: Record<string, Record<string, string>>
  ParentLogoItemId?: string
  ParentLogoImageTag?: string
  ParentBackdropItemId?: string
  ParentBackdropImageTags?: string[]
  ParentThumbItemId?: string
  ParentThumbImageTag?: string
  ParentPrimaryImageItemId?: string
  ParentPrimaryImageTag?: string
  SeriesPrimaryImageTag?: string
  SeriesThumbImageTag?: string
  AlbumPrimaryImageTag?: string
  ChannelPrimaryImageTag?: string
  Width?: number
  Height?: number
  CameraMake?: string
  CameraModel?: string
  Aperture?: number
  ExposureTime?: number
  IsoSpeedRating?: number
  FocalLength?: number
  ChannelId?: string
  ChannelName?: string
  ChannelNumber?: string
  Number?: string
  StartDate?: string
  CurrentProgram?: Item
  EpisodeTitle?: string
  IsLive?: boolean
  IsMovie?: boolean
  IsSeries?: boolean
  IsNews?: boolean
  IsKids?: boolean
  IsSports?: boolean
  IsPremiere?: boolean
  IsRepeat?: boolean
  TimerId?: string
  SeriesTimerId?: string
  ProgramId?: string
}

export interface ItemsResult { Items: Item[]; TotalRecordCount?: number; StartIndex?: number }
export interface PlaybackInfo { MediaSources?: MediaSource[]; PlaySessionId?: string; ErrorCode?: string }

export interface UserPolicy {
  IsAdministrator?: boolean
  EnableContentDownloading?: boolean
  EnableLiveTvAccess?: boolean
  EnableLiveTvManagement?: boolean
  EnableCollectionManagement?: boolean
  EnableSubtitleManagement?: boolean
  EnableRemoteControlOfOtherUsers?: boolean
  SyncPlayAccess?: string
}

export interface UserConfiguration {
  AudioLanguagePreference?: string
  PlayDefaultAudioTrack?: boolean
  SubtitleLanguagePreference?: string
  DisplayMissingEpisodes?: boolean
  SubtitleMode?: string
  LatestItemsExcludes?: string[]
  RememberAudioSelections?: boolean
  RememberSubtitleSelections?: boolean
  EnableNextEpisodeAutoPlay?: boolean
  // Everything else a server has is kept as it is, because saving sends the whole thing back.
  [other: string]: unknown
}

export interface User { Id: string; Name?: string; PrimaryImageTag?: string; HasPassword?: boolean; Configuration?: UserConfiguration; Policy?: UserPolicy }
export interface AuthResult { User: User; AccessToken: string; ServerId?: string; SessionInfo?: { DeviceId?: string } }
export interface PublicInfo { Id?: string; ServerName?: string; Version?: string; LocalAddress?: string; ProductName?: string }
export interface BrandingInfo { LoginDisclaimer?: string; SplashscreenEnabled?: boolean }
export interface QuickConnectResult { Authenticated?: boolean; Secret?: string; Code?: string }

export interface Segment { Id?: string; Type?: string; StartTicks?: number; EndTicks?: number }
export interface LyricLine { Text?: string; Start?: number }
export interface Lyrics { Lyrics?: LyricLine[] }
export interface RemoteSubtitle { Id?: string; Name?: string; ProviderName?: string; Format?: string; DownloadCount?: number; CommunityRating?: number; IsHashMatch?: boolean; ThreeLetterISOLanguageName?: string }
export interface Filters { Genres?: string[]; Tags?: string[]; OfficialRatings?: string[]; Years?: number[] }
export interface RemoteImage { Url?: string; Type?: string; Language?: string }

export interface RecordingTimer {
  Id?: string
  Name?: string
  ChannelId?: string
  ChannelName?: string
  ProgramId?: string
  Overview?: string
  StartDate?: string
  EndDate?: string
  Status?: string
  SeriesTimerId?: string
  RecordNewOnly?: boolean
  RecordAnyTime?: boolean
  RecordAnyChannel?: boolean
  DayPattern?: string
  ProgramInfo?: Item
}

export interface PlayState { PositionTicks?: number; CanSeek?: boolean; IsPaused?: boolean; IsMuted?: boolean; VolumeLevel?: number; AudioStreamIndex?: number; SubtitleStreamIndex?: number }
export interface RemoteSession {
  Id?: string
  UserId?: string
  UserName?: string
  Client?: string
  DeviceName?: string
  DeviceId?: string
  SupportsRemoteControl?: boolean
  SupportsMediaControl?: boolean
  PlayableMediaTypes?: string[]
  SupportedCommands?: string[]
  NowPlayingItem?: Item
  NowPlayingQueue?: { Id: string }[]
  PlayState?: PlayState
}
export interface SyncGroup { GroupId?: string; GroupName?: string; State?: string; Participants?: string[] }
export interface ThemeMedia { ThemeSongsResult?: ItemsResult; ThemeVideosResult?: ItemsResult }
