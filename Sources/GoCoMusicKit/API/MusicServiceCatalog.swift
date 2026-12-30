import Foundation

/// Semantic operations used by the shared music UI. An unavailable operation
/// is hidden or rejected, never silently sent to a different platform.
 public enum MusicServiceFeature: String, CaseIterable, Sendable {
    case login, profile, profileStatistics, playRanking, accountSync
    case recommendedPlaylists, recommendedSongs, personalizedSuggestions, regionalSongs, radarPlaylists
    case dailySongs, recommendationFeedback, personalFM, fmFeedback, intelligenceList, newAlbums, topArtists
    case toplists, toplistSongs, highQualityPlaylists, playlistDetail, songDetails
    case userPlaylists, likedSongs, favoriteChanges, collectionAlbums, collectionArtists
    case searchSongs, searchArtists, searchAlbums, searchPlaylists, searchSuggestions
    case albumDetail, artistDetail, artistAlbums, similarArtists
    case playback, playbackReporting, audioQualities, lyrics, comments, commentChanges
    case playlistCreation, playlistDeletion, playlistTrackAddition, playlistChanges, playlistSubscriptions, recentPlays, cloud, cloudChanges
}

 public struct MusicServiceMapping {
     public let netease: String
     public let qq: String?
     public let kugou: String?
     public var qishui: String? = nil
     public var bodian: String? = nil
     public var bilibili: String? = nil
    /// Describes a semantic limitation, rather than presenting an approximation
    /// as the platform's original personalized/realtime/full-library endpoint.
     public var qqNote = ""
     public var kugouNote = ""

     public func endpoint(for provider: MusicProvider) -> String? {
        switch provider {
        case .netease: return netease
        case .qq: return qq
        case .kugou: return kugou
        case .qishui: return qishui
        case .bodian: return bodian
        case .bilibili: return bilibili
        default: return nil
        }
    }
}

 public enum MusicServiceCatalog {
     public static let mappings: [MusicServiceFeature: MusicServiceMapping] = [
        .login: .init(netease: "qrKey / qrCheck / loginCellphone", qq: "QQMusicAuth.fetchQRCode / poll → QQConnectLogin.LoginServer.QQLogin", kugou: "qrKey / pollQR", qishui: "passport/web/get_qrcode / check_qrconnect", bodian: "ucenter/login/qrCode / qrCodeStatus / users/login", bilibili: "passport/web/qrcode/generate / poll"),
        .profile: .init(netease: "userAccount", qq: "QQMusicAuth session profile", kugou: "KugouMusicAuth session profile", qishui: "luna/pc/me", bodian: "users/login userInfo", bilibili: "x/web-interface/nav"),
        .profileStatistics: .init(netease: "userDetail / playRecords", qq: nil, kugou: nil),
        .playRanking: .init(netease: "playRecords", qq: "ListenReportSvr.GetRank", kugou: "listeningRanking / v2/get_list"),
        .accountSync: .init(netease: "SyncService", qq: nil, kugou: nil),
        .recommendedPlaylists: .init(netease: "personalizedPlaylists / recommendResource", qq: "PlaylistSquare.GetRecommendFeed", kugou: "recommendPlaylists", qishui: "luna/discover/mix", bodian: "service/finds/playlist"),
        .recommendedSongs: .init(netease: "homeDiscovery / homeTopSongs", qq: "GetRadarSong / get_radio_track", kugou: "everydayRecommend", bodian: "service/home/aiPlaylistDetail (index 0)"),
        .personalizedSuggestions: .init(netease: "similarSongs", qq: "GetSimilarSongs", kugou: nil),
        .regionalSongs: .init(netease: "homeTopSongs(areaID:)", qq: nil, kugou: nil),
        .radarPlaylists: .init(netease: "radarPlaylists", qq: nil, kugou: nil),
        .dailySongs: .init(netease: "dailyRecommendSongs", qq: "uniform_get_Dissinfo (202)", kugou: "everydayRecommend", bodian: "service/home/aiPlaylistDetail (潮趣日推)"),
        .recommendationFeedback: .init(netease: "dislikeRecommendedSong", qq: nil, kugou: nil),
        .fmFeedback: .init(netease: "fmTrash", qq: nil, kugou: nil),
        .highQualityPlaylists: .init(netease: "highQualityPlaylists", qq: nil, kugou: nil),
        .similarArtists: .init(netease: "similarArtists", qq: "GetSimilarSingerList", kugou: nil),
        .personalFM: .init(netease: "personalFM", qq: "GetRadarSong", kugou: "personalFM", bodian: "service/music/recommendList"),
        .intelligenceList: .init(netease: "intelligenceList", qq: nil, kugou: nil),
        .newAlbums: .init(netease: "newAlbums", qq: "get_new_album_info", kugou: "newAlbums / mobile_newalbum_sp", kugouNote: "每个地区仅返回少量新碟，不支持翻页"),
        .topArtists: .init(netease: "topArtists", qq: "SingerList.GetSingerListIndex", kugou: "hotSingers / ocean/v6/singer/list"),
        .toplists: .init(netease: "toplists", qq: "topLists", kugou: "topLists", qishui: "luna/pc/discover", bodian: "service/home/bangNew"),
        .toplistSongs: .init(netease: "toplistPreviewTracks / playlistDetail", qq: "topListSongs", kugou: "rankSongs", qishui: "luna/pc/charts/{id}", bodian: "service/bang/{id}/musics"),
        .playlistDetail: .init(netease: "playlistDetail", qq: "playlistSongs", kugou: "playlistSongs", qishui: "luna/playlist/detail", bodian: "service/playlist/info / {id}/musicList", bilibili: "x/v3/fav/resource/list"),
        .songDetails: .init(netease: "songDetails", qq: "catalog / embedded platformSong", kugou: "catalog / embedded platformSong", qishui: "embedded qishui track", bodian: "embedded bodian track", bilibili: "x/web-interface/view", qqNote: "从已返回的歌曲元数据恢复", kugouNote: "从已返回的歌曲元数据恢复"),
        .userPlaylists: .init(netease: "userPlaylists", qq: "userPlaylists", kugou: "userPlaylists", qishui: "luna/pc/me/playlist", bodian: "service/playlist/userCreate / fond / collect/4/list", bilibili: "x/v3/fav/folder/created|collected", qqNote: "按来源区分创建与收藏", kugouNote: "区分创建与收藏的账号歌单"),
        .likedSongs: .init(netease: "likedTrackIDs / likedSongsPlaylist", qq: "favoriteSongs / qqLikedPlaylistID", kugou: "userPlaylists → playlistSongs", qishui: "luna/pc/me/playlist (type 1) → playlist/detail", bodian: "service/playlist/fond → musicList"),
        .favoriteChanges: .init(netease: "likeTrack", qq: "PlaylistDetailWrite / SongFavRead", kugou: "我喜欢 list: v6/add_song / v4/delete_songs", qishui: "luna/pc/me/collection/media[/delete]", bodian: "service/playlist/music[/delete] (我喜欢)"),
        .collectionAlbums: .init(netease: "likedAlbums / subscribeAlbum", qq: "favoriteAlbums / AlbumFavWrite", kugou: nil, qishui: "luna/me/collection/mixed / luna/pc/me/collection/album", bodian: "service/collect/4/list (sourceType 6) / service/collect (source 6) / collect/multipleState"),
        .collectionArtists: .init(netease: "likedArtists / subscribeArtist", qq: "followedArtists / followArtist", kugou: "v4/follow_list / followservice/v3/(un)follow_singer", qishui: "luna/me/collection/artist / luna/pc/me/collection/artist", bodian: "service/collect/7/list / service/collect (source 7)"),
        .searchSongs: .init(netease: "search(type: .songs)", qq: "searchSongs", kugou: "searchSongs", qishui: "luna/search/track", bodian: "search/music/list", bilibili: "x/web-interface/wbi/search/type (video)"),
        .searchArtists: .init(netease: "search(type: .artists)", qq: "searchArtists", kugou: "searchArtists", qishui: "luna/search/artist", bodian: "search/artist/list", bilibili: "x/web-interface/wbi/search/type (bili_user)"),
        .searchAlbums: .init(netease: "search(type: .albums)", qq: "searchAlbums", kugou: "searchAlbums", qishui: "luna/search/album", bodian: "search/album/list"),
        .searchPlaylists: .init(netease: "search(type: .playlists)", qq: "DoSearchForQQMusicLite", kugou: "searchPlaylists / v1/search/special", qishui: "luna/search/playlist", bodian: "search/playlist/list"),
        .searchSuggestions: .init(netease: "searchSuggest / searchDefaultKeyword", qq: "GetSmartBoxResult / GetHotkeyForQQMusicMobile", kugou: "hotWords / v2/getSearchTip", qishui: "luna/suggest-words / luna/pc/sug", bodian: "search/tip/v2/list / search/topic/word/list"),
        .albumDetail: .init(netease: "album", qq: "albumSongs / GetAlbumSongList", kugou: "albumSongs / v1/album_audio/lite", qishui: "luna/pc/albums/{id}", bodian: "service/album/{id} / album/music/{id}", kugouNote: "缺少 album_id 时才按名称匹配唯一专辑"),
        .artistDetail: .init(netease: "artist", qq: "artistHotSongs / GetSingerSongList", kugou: "artistSongs", qishui: "luna/pc/artists/{id}", bodian: "service/artist/{id} / artist/music/{id}", bilibili: "x/space/wbi/arc/search"),
        .artistAlbums: .init(netease: "artistAlbums", qq: "artistAlbums / GetAlbumList", kugou: "searchAlbums → artist-name match", qishui: "luna/pc/artists/{id}/albums", bodian: "service/artist/album/{id}", kugouNote: "搜索匹配，非完整唱片目录"),
        .playback: .init(netease: "songURL / preferredSongURL", qq: "songURLResult (songmid / media_mid)", kugou: "songURL (hash / album_audio_id)", qishui: "luna/pc/track_v2 / luna/h5/seo_track", bodian: "play/music/v2/checkRight / audioUrl", bilibili: "x/player/wbi/playurl (dash audio)"),
        .playbackReporting: .init(netease: "PlaybackHistoryReporter / NCBL", qq: nil, kugou: "KugouPlaybackReporter / CSCC / upload_songs", qishui: "POST luna/pc/me/recently-played-media", bodian: "POST playlist/history/add", kugouNote: "按真实引擎进度上报；历史回读与排行入账分别确认"),
        .audioQualities: .init(netease: "songAudioQualities", qq: nil, kugou: "songAudioQualities / songURL(quality:)", qishui: "luna/pc/track_v2 full streams", bodian: "play/music/v2/audioUrl (128kmp3 / 320kmp3 / 2000kflac)", bilibili: "x/player/wbi/playurl dash audio ids", kugouNote: "提供标准、极高、无损与 Hi-Res 请求，实际可用音质由歌曲及账号决定"),
        .lyrics: .init(netease: "lyric", qq: "lyric(songmid:)", kugou: "lyric(hash:duration:)", qishui: "luna/h5/seo_track", bodian: "mlyric mobi.s (lrcx)"),
        .comments: .init(netease: "songComments", qq: "comments(songID:)", kugou: "comments(mixSongID:hash:)", qishui: "luna/pc/comments", bodian: "comments/v3/hot / comments/v3/new (android)"),
        .commentChanges: .init(netease: "likeSongComment / sendSongComment / deleteSongComment", qq: nil, kugou: nil),
        .playlistCreation: .init(netease: "createPlaylist", qq: "AddPlaylist / GetPlaylistByUin", kugou: "createPlaylist / v5/add_list", qishui: "POST luna/pc/me/playlist", bodian: "POST service/playlist"),
        .playlistDeletion: .init(netease: "deletePlaylist", qq: "DelPlaylist", kugou: "deleteKugouPlaylist / v2/delete_list", qishui: "POST luna/pc/me/playlist/delete", bodian: "DELETE service/playlist"),
        .playlistTrackAddition: .init(netease: "playlistTracks(add)", qq: "AddSonglist", kugou: "addSongs / v6/add_song", qishui: "POST luna/pc/me/playlist/media/append", bodian: "service/playlist/music"),
        .playlistChanges: .init(netease: "createPlaylist / deletePlaylist / playlistTracks", qq: "AddPlaylist / EditPlaylist / DelPlaylist / PlaylistDetailWrite", kugou: "v4/delete_songs / v1/modify_list", qishui: "luna/pc/me/playlist/media/delete / playlist/update", bodian: "service/playlist/music/delete / PUT service/playlist"),
        .playlistSubscriptions: .init(netease: "subscribePlaylist", qq: "PlaylistFavWrite", kugou: "createPlaylist(type: 1) / unsubscribePlaylist", qishui: "luna/me/collection/mixed / luna/pc/me/collection/playlist", bodian: "POST service/collect (source 4)"),
        .recentPlays: .init(netease: "recentSongs / playRecords", qq: nil, kugou: "recentSongPlays / playhistory/v1/get_songs", qishui: "GET luna/pc/me/recently-played-media", bodian: "GET playlist/history/page (sourceType 1)"),
        .cloud: .init(netease: "cloudSongs", qq: "WeiyunMusicRead.GetMatchAudio", kugou: "cloudLibrary / userCloudURL", kugouNote: "列表、容量与播放"),
        .cloudChanges: .init(netease: "cloudUpload / cloudDelete", qq: nil, kugou: "uploadCloudFile / deleteCloudSongs (add_files / del_files)"),
    ]
}

/// A module one platform puts on the home page.
 public enum HomeModule: Hashable, Sendable {
    /// Songs similar to the liked ones.
    case similar
    case discovery(HomeDiscoverySlot)
    case scenes, albums, artists

     public var id: String {
        switch self {
        case .similar: return "similar"
        case .discovery(let slot): return "discovery:\(slot.rawValue)"
        case .scenes: return "scenes"
        case .albums: return "albums"
        case .artists: return "artists"
        }
    }
}

extension MusicProvider {
     public func supports(_ feature: MusicServiceFeature) -> Bool {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self) {
            if descriptor.features.contains(feature) { return true }
            #if os(watchOS)
            if usesNativeClient {
                return MusicServiceCatalog.mappings[feature]?.endpoint(for: self) != nil
            }
            #endif
            return false
        }
        guard usesNativeClient else { return false }
        return MusicServiceCatalog.mappings[feature]?.endpoint(for: self) != nil
    }
    /// What each platform puts on the home page. A module without content is
    /// left out, and so are all modules of a disabled platform.
     public var homeModules: [HomeModule] {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self), !usesNativeClient {
            return descriptor.homeModules
        }
        guard usesNativeClient else { return [] }
        switch self {
        case .netease: return [.similar, .discovery(.trending), .discovery(.regional), .discovery(.playlists), .albums, .artists]
        case .qq: return [.similar, .discovery(.newSongs), .discovery(.playlists), .discovery(.radios), .albums, .artists]
        case .kugou: return [.discovery(.trending), .discovery(.forYou), .discovery(.newSongs), .discovery(.hiddenGems),
                             .discovery(.playlists), .albums, .artists]
        case .qishui: return [.scenes, .discovery(.radios)]
        case .bodian: return [.discovery(.encounterSongs), .discovery(.similarSongs), .discovery(.personalPlaylists),
                              .discovery(.treasurePlaylists), .discovery(.themePlaylists)]
        case .bilibili: return []
        default: return []
        }
    }
     public var homeDiscoverySlots: [HomeDiscoverySlot] {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self), !usesNativeClient {
            return descriptor.homeModules.compactMap {
                if case .discovery(let slot) = $0 { return slot }
                return nil
            }
        }
        guard usesNativeClient else { return [] }
        if self == .qishui { return [.radios] }
        if self == .bodian { return [.personalPlaylists, .encounterSongs, .treasurePlaylists, .similarSongs, .themePlaylists] }
        if self == .bilibili { return [] }
        if self == .qq { return [.playlists, .trending, .newSongs, .radios] }
        if self == .kugou { return [.playlists, .trending, .forYou, .newSongs, .hiddenGems] }
        return supports(.regionalSongs) ? [.playlists, .trending, .regional] : [.playlists, .trending]
    }
     public var dailySongsTitle: String {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self), !usesNativeClient { return descriptor.dailySongsTitle }
        guard usesNativeClient else { return String(localized: "每日推荐") }
        return self == .qq ? String(localized: "每日 30 首") : String(localized: "每日推荐")
    }
     public var playlistSectionTitle: String {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self), !usesNativeClient { return descriptor.playlistSectionTitle }
        guard usesNativeClient else { return String(localized: "我的播放列表") }
        return self == .netease ? String(localized: "创建的播放列表") : String(localized: "我的播放列表")
    }
}
