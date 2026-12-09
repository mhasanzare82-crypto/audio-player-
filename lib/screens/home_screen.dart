// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/audio_bookmark.dart';
import '../models/audio_playlist.dart';
import '../models/audio_track.dart';
import '../models/volume_range.dart';
import '../services/library_store.dart';
import '../services/folder_library_service.dart';
import '../services/scheduled_playback_service.dart';
import 'volume_automation_screen.dart';
import 'color_settings_screen.dart';
import 'radio_screen.dart';
import '../services/main_player_notification_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.isDark,
    required this.themeId,
    required this.onToggleTheme,
    required this.onSelectTheme,
    required this.colorOverrides,
    required this.onColorOverridesChanged,
  });

  final bool isDark;
  final String themeId;
  final VoidCallback onToggleTheme;
  final ValueChanged<String> onSelectTheme;
  final Map<String, int> colorOverrides;
  final ValueChanged<Map<String, int>> onColorOverridesChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  static const MethodChannel _audioRecordingChannel = MethodChannel(
    'com.mhasanzare82.audioplayer/audio_recording',
  );
  bool _isRecording = false;
  bool _recordingRequestInProgress = false;
  // Android audio focus is intentionally not requested so this player can
  // mix with audio from other apps. iOS keeps normal session activation.
  final AudioPlayer _player = AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: !Platform.isAndroid,
  );
  final AudioPlayer _smartPlayer = AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: !Platform.isAndroid,
  );
  final LibraryStore _store = LibraryStore();
  final FolderLibraryService _folderService = FolderLibraryService();
  final List<AudioTrack> _tracks = [];
  bool _librarySearchOpen = false;
  String? _expandedLibraryActionsPath;
  final Map<String, Future<Duration?>> _libraryDurationFutures = {};
  String _librarySearchQuery = '';
  final List<Map<String, String>> _libraryFolders = [];
  final Map<String, String> _trackFolderUris = {};
  String? _activeLibraryFolderUri;
  String _activeLibraryRelativePath = '';
  Map<String, String> _lyrics = {};
  int _currentIndex = -1;
  bool _shuffle = false;
  LoopMode _loopMode = LoopMode.off;
  double _speed = 1;
  double _volume = 1;
  double _smartVolume = 1;
  bool _showSmartVolumeSlider = false;
  double _crossfadePosition = 0.5;
  double _masterOutputVolume = 1.0;
  bool _mainPausedByCrossfade = false;
  bool _smartPausedByCrossfade = false;
  Future<void> _crossfadePlaybackSync = Future<void>.value();
  static const double _crossfadeZeroThreshold = 0.0001;
  bool _showCrossfadePanel = false;
  bool _showFloatingMixerPanel = false;
  final Object _mixerTapRegionGroup = Object();
  bool _isSmartSeeking = false;
  bool _showSmartSeekSlider = true;
  double _smartSeekPreviewMs = 0;
  final Map<String, List<VolumeRange>> _volumeRangesByTrack = {};
  double? _lastAppliedVolume;
  late final TabController _tabController;
  Timer? _lyricsHoldTimer;
  Timer? _themeHoldTimer;
  Timer? _seekHoldTimer;
  bool _seekHoldTriggered = false;
  int _seekStepSeconds = 10;
  static const String _seekStepPreferenceKey = 'player_seek_step_seconds_v1';
  Timer? _messageTimer;
  int _messageGeneration = 0;
  bool _themeLongPressTriggered = false;
  bool _lyricsEditing = false;
  final List<AudioBookmark> _bookmarks = [];
  int? _pendingTopicStartMs;
  Timer? _fullTrackBookmarkHoldTimer;
  bool _fullTrackBookmarkHoldTriggered = false;
  String? _pendingTopicAudioPath;
  final List<AudioPlaylist> _playlists = [];
  String _smartTopicMode = 'manual';
  String _smartOrderMode = 'sequential';
  String? _selectedSmartTopic;
  String? _activeSmartTopic;
  bool _smartQueueReady = false;
  final List<AudioBookmark> _smartQueueBookmarks = [];
  late final AnimationController _smartTopicMarqueeController;
  late final AnimationController _lyricsMarqueeController;
  double _lyricsMarqueeSpeed = 1.0;
  String? _expandedPlaylistId;
  static const String _favoritesPlaylistId = 'audio_player_favorites_v1';
  static const String _favoritesPlaylistName = 'علاقه‌مندی‌ها';

  AudioTrack? get _currentTrack =>
      _currentIndex >= 0 && _currentIndex < _tracks.length
          ? _tracks[_currentIndex]
          : null;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 6, initialIndex: 3, vsync: this);
    _smartTopicMarqueeController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 10),
    )..repeat();
    _lyricsMarqueeController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 20),
    );
    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      if (state.playing && !_lyricsMarqueeController.isAnimating) {
        _lyricsMarqueeController.repeat();
      } else if (!state.playing && _lyricsMarqueeController.isAnimating) {
        _lyricsMarqueeController.stop(canceled: false);
      }
    });
    _configureAudioSession();
    MainPlayerNotificationService.configure(_handleMainPlayerNotificationAction, _setPlayerVolume);
    unawaited(MainPlayerNotificationService.show());

    _player.positionStream.listen((position) {
      unawaited(_applyEffectiveVolume(position: position));
    });
    ScheduledPlaybackService.setStopHandler(() async {
      _mainPausedByCrossfade = false;
      await _player.stop();
      _showMessage('پخش صوت طبق زمان‌بندی متوقف شد.');
    });
    _restoreLibrary();
    _player.currentIndexStream.listen((index) {
      if (!mounted) return;
      final nextIndex = index ?? -1;
      final pendingPath = _pendingTopicAudioPath;
      final pendingWasCanceled = _pendingTopicStartMs != null &&
          (nextIndex < 0 ||
              nextIndex >= _tracks.length ||
              _tracks[nextIndex].path != pendingPath);
      if (pendingWasCanceled) {
        _pendingTopicStartMs = null;
        _pendingTopicAudioPath = null;
      }
      setState(() {
        _currentIndex = nextIndex;
        _lyricsEditing = false;
      });
      if (pendingWasCanceled) {
        _showMessage('با تغییر فایل صوتی، شروعِ ثبت‌نشدهٔ موضوع لغو شد؛ می‌توانی بازهٔ جدیدی ثبت کنی.');
      }
      _lastAppliedVolume = null;
      unawaited(_applyEffectiveVolume(position: Duration.zero));
    });
    _player.shuffleModeEnabledStream.listen((value) {
      if (mounted) setState(() => _shuffle = value);
    });
    _player.loopModeStream.listen((value) {
      if (mounted) setState(() => _loopMode = value);
    });
  }

  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(
        AudioSessionConfiguration.music().copyWith(
          avAudioSessionCategoryOptions:
              AVAudioSessionCategoryOptions.mixWithOthers,
        ),
      );
    } catch (error) {
      debugPrint('Audio session configuration failed: $error');
    }
  }

  Future<void> _restoreLibrary() async {
    try {
      final savedVolume = await _store.loadVolume();
      final preferences = await SharedPreferences.getInstance();
      final savedSmartVolume = preferences.getDouble('smart_topic_volume_v1') ?? 1.0;
      _smartVolume = savedSmartVolume.clamp(0.0, 1.0).toDouble();
      final savedCrossfade = preferences.getDouble('audio_crossfade_position_v1') ?? 0.5;
      _crossfadePosition = savedCrossfade.clamp(0.0, 1.0).toDouble();
      final savedMasterOutput = preferences.getDouble('master_output_volume_v1') ?? 1.0;
      _masterOutputVolume = savedMasterOutput.clamp(0.0, 1.0).toDouble();
      final savedMarqueeSpeed = preferences.getDouble('lyrics_marquee_speed_v1') ?? 1.0;
      _lyricsMarqueeSpeed = savedMarqueeSpeed.clamp(0.1, 1.2).toDouble();
      _lyricsMarqueeController.duration = Duration(
        milliseconds: (20000 / _lyricsMarqueeSpeed).round(),
      );
      final savedSeekStep = preferences.getInt(_seekStepPreferenceKey) ?? 10;
      _seekStepSeconds = const [10, 20, 30, 60].contains(savedSeekStep)
          ? savedSeekStep
          : 10;
      await _applySmartEffectiveVolume();
      for (final key in preferences.getKeys().where(
        (key) => key.startsWith('volume_ranges_v1_'),
      )) {
        final savedRanges = preferences.getString(key);
        if (savedRanges == null) continue;
        try {
          final ranges = (jsonDecode(savedRanges) as List<dynamic>)
              .map((item) => VolumeRange.fromMap(
                    Map<String, dynamic>.from(item as Map),
                  ))
              .toList()
            ..sort((a, b) => a.startMs.compareTo(b.startMs));
          _volumeRangesByTrack[key.substring('volume_ranges_v1_'.length)] = ranges;
        } catch (error) {
          debugPrint('Saved volume schedule is invalid for $key: $error');
        }
      }
      if (mounted) setState(() => _volume = savedVolume);
      await MainPlayerNotificationService.syncVolume(savedVolume);
      await _applyEffectiveVolume();
      final saved = await _store.loadTracks();
      final savedFolders = await _store.loadFolders();
      final savedTrackFolders = preferences.getString('library_track_folder_uris_v1');
      if (savedTrackFolders != null) {
        try {
          _trackFolderUris
            ..clear()
            ..addAll(Map<String, String>.from(jsonDecode(savedTrackFolders) as Map));
        } catch (error) {
          debugPrint('Saved folder membership is invalid: $error');
        }
      }

      // Restore the saved library without scanning selected folders.
      // Folder scanning is performed only after the user explicitly presses Scan.
      final restoredLyrics = await _store.loadLyrics();
      final restoredBookmarks = await _store.loadBookmarks();
      final savedPlaylists = await _store.loadPlaylists();
      _smartTopicMode = preferences.getString('smart_topic_mode_v1') ?? 'manual';
      _smartOrderMode = preferences.getString('smart_order_mode_v1') ?? 'sequential';
      _selectedSmartTopic = preferences.getString('smart_selected_topic_v1');

      final restoredTracks = saved
          .where((track) =>
              track.path.startsWith('content://') || File(track.path).existsSync())
          .toList();
      final restoredPlaylists = savedPlaylists.toList();
      final hadFavoritesPlaylist =
          restoredPlaylists.any((item) => item.id == _favoritesPlaylistId);
      if (!hadFavoritesPlaylist) {
        restoredPlaylists.add(const AudioPlaylist(
          id: _favoritesPlaylistId,
          name: _favoritesPlaylistName,
          trackPaths: [],
        ));
      }

      if (restoredTracks.length != saved.length || !hadFavoritesPlaylist) {
        await _store.saveTracks(restoredTracks);
        await _store.savePlaylists(restoredPlaylists);
      }
      await preferences.setString(
        'library_track_folder_uris_v1',
        jsonEncode(_trackFolderUris),
      );
      if (!mounted) return;
      setState(() {
        _tracks.addAll(restoredTracks);
        _libraryFolders
          ..clear()
          ..addAll(savedFolders);
        _lyrics = restoredLyrics;
        _playlists
          ..clear()
          ..addAll(restoredPlaylists);
        _bookmarks
          ..clear()
          ..addAll(restoredBookmarks);
      });
      if (_tracks.isNotEmpty) {
        await _replacePlaylist(autoplay: false);
      }
    } catch (error) {
      debugPrint('Library restore failed: $error');
    }
  }

  Future<void> _persistTracks() => _store.saveTracks(_tracks);

  Future<void> _createBackup() async {
    try {
      final contents = await _store.exportBackupJson();
      final now = DateTime.now();
      String two(int value) => value.toString().padLeft(2, '0');
      final fileName = 'audio_player_backup_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}.json';
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'ذخیره نسخه پشتیبان',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: Uint8List.fromList(utf8.encode(contents)),
      );
      if (savedPath == null) return;
      _showMessage('نسخه پشتیبان با موفقیت ذخیره شد.');
    } catch (error) {
      _showMessage('تهیه نسخه پشتیبان ناموفق بود: $error');
    }
  }

  String _backupTrackFileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').last.trim().toLowerCase();
  }

  String _normalizeBackupTrackTitle(String title) =>
      title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Map<String, String> _matchBackupTrackPaths(List<dynamic> backupTracks) {
    final available = _tracks
        .where((track) =>
            track.path.startsWith('content://') || File(track.path).existsSync())
        .toList();
    final mapping = <String, String>{};

    for (final item in backupTracks) {
      if (item is! Map) continue;
      final oldPath = item['path']?.toString();
      if (oldPath == null || oldPath.isEmpty) continue;

      final exact = available.where((track) => track.path == oldPath).toList();
      if (exact.length == 1) {
        mapping[oldPath] = exact.single.path;
        continue;
      }

      // A renamed/moved file is matched only when its filename is unique
      // in the current library. Ambiguous names are deliberately left alone.
      final oldName = _backupTrackFileName(oldPath);
      final byName = available
          .where((track) => _backupTrackFileName(track.path) == oldName)
          .toList();
      if (byName.length == 1) {
        mapping[oldPath] = byName.single.path;
        continue;
      }

      // Fall back to a unique title match only; never guess between duplicates.
      final oldTitle = _normalizeBackupTrackTitle(
        item['title']?.toString() ?? '',
      );
      if (oldTitle.isEmpty) continue;
      final byTitle = available
          .where((track) =>
              _normalizeBackupTrackTitle(track.title) == oldTitle)
          .toList();
      if (byTitle.length == 1) {
        mapping[oldPath] = byTitle.single.path;
      }
    }
    return mapping;
  }

  String _remapBackupPath(String path, Map<String, String> mapping) =>
      mapping[path] ?? path;

  String _remapBackupReferences(
    String source,
    Map<String, String> pathMapping,
  ) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'audio_player_backup' ||
        decoded['version'] != 1) {
      throw const FormatException('ساختار یا نسخه فایل پشتیبان معتبر نیست.');
    }

    final tracks = decoded['tracks'];
    final lyrics = decoded['lyrics'];
    final bookmarks = decoded['bookmarks'];
    final playlists = decoded['playlists'];
    if (tracks is! List ||
        lyrics is! Map ||
        bookmarks is! List ||
        playlists is! List) {
      throw const FormatException('بخشی از اطلاعات فایل پشتیبان ناقص است.');
    }

    final remappedTracks = tracks.map((item) {
      if (item is! Map) {
        throw const FormatException('اطلاعات فایل‌های صوتی معتبر نیست.');
      }
      final track = Map<String, dynamic>.from(item);
      final oldPath = track['path']?.toString() ?? '';
      track['path'] = _remapBackupPath(oldPath, pathMapping);
      return track;
    }).toList();

    final remappedLyrics = <String, String>{};
    for (final entry in lyrics.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException('اطلاعات متن آهنگ‌ها معتبر نیست.');
      }
      final newPath = _remapBackupPath(entry.key as String, pathMapping);
      remappedLyrics[newPath] = entry.value as String;
    }

    final remappedBookmarks = bookmarks.map((item) {
      if (item is! Map) {
        throw const FormatException('اطلاعات نشانک‌ها معتبر نیست.');
      }
      final bookmark = Map<String, dynamic>.from(item);
      final oldPath = bookmark['audioPath']?.toString() ?? '';
      bookmark['audioPath'] = _remapBackupPath(oldPath, pathMapping);
      final matchedTrack = _tracks.where((track) => track.path == bookmark['audioPath']);
      if (matchedTrack.length == 1) {
        bookmark['audioTitle'] = matchedTrack.single.title;
      }
      return bookmark;
    }).toList();

    final remappedPlaylists = playlists.map((item) {
      if (item is! Map) {
        throw const FormatException('اطلاعات پلی‌لیست‌ها معتبر نیست.');
      }
      final playlist = Map<String, dynamic>.from(item);
      final paths = playlist['trackPaths'];
      if (paths is! List) {
        throw const FormatException('فهرست آهنگ‌های پلی‌لیست معتبر نیست.');
      }
      playlist['trackPaths'] = paths
          .whereType<String>()
          .map((path) => _remapBackupPath(path, pathMapping))
          .toList();
      return playlist;
    }).toList();

    return jsonEncode({
      ...decoded,
      'tracks': remappedTracks,
      'lyrics': remappedLyrics,
      'bookmarks': remappedBookmarks,
      'playlists': remappedPlaylists,
    });
  }

  Future<void> _restoreBackup() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.single.bytes;
      if (bytes == null) {
        _showMessage('خواندن فایل پشتیبان ممکن نشد.');
        return;
      }
      final contents = utf8.decode(bytes);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('بازیابی نسخه پشتیبان'),
          content: const Text(
            'اطلاعات نشانک‌ها، پلی‌لیست‌ها و متن‌ها از نسخه پشتیبان بازیابی می‌شوند. برنامه فایل‌های صوتی موجود را با مسیر دقیق و در صورت تغییر مسیر، فقط با نام یکتای فایل یا عنوان یکتا تطبیق می‌دهد. موارد مبهم به فایل دیگری متصل نمی‌شوند. فایل‌های صوتی داخل نسخه پشتیبان نیستند.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('بازیابی اطلاعات'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final backupData = jsonDecode(contents);
      if (backupData is! Map<String, dynamic> ||
          backupData['tracks'] is! List) {
        throw const FormatException('فهرست فایل‌های صوتی در نسخه پشتیبان معتبر نیست.');
      }
      final pathMapping = _matchBackupTrackPaths(
        backupData['tracks'] as List<dynamic>,
      );
      final remappedContents = _remapBackupReferences(contents, pathMapping);

      await _store.restoreBackupJson(remappedContents);
      final savedTracks = await _store.loadTracks();
      final availableTracks = savedTracks
          .where((track) =>
              track.path.startsWith('content://') || File(track.path).existsSync())
          .toList();
      final restoredLyrics = await _store.loadLyrics();
      final restoredBookmarks = await _store.loadBookmarks();
      final restoredPlaylists = await _store.loadPlaylists();
      if (!restoredPlaylists.any((item) => item.id == _favoritesPlaylistId)) {
        restoredPlaylists.add(const AudioPlaylist(
          id: _favoritesPlaylistId,
          name: _favoritesPlaylistName,
          trackPaths: [],
        ));
        await _store.savePlaylists(restoredPlaylists);
      }

      if (!mounted) return;
      setState(() {
        _tracks
          ..clear()
          ..addAll(availableTracks);
        _lyrics = restoredLyrics;
        _bookmarks
          ..clear()
          ..addAll(restoredBookmarks);
        _playlists
          ..clear()
          ..addAll(restoredPlaylists);
        _currentIndex = -1;
        _expandedPlaylistId = null;
        _lyricsEditing = false;
      });

      if (_tracks.isEmpty) {
        _mainPausedByCrossfade = false;
        await _player.stop();
      } else {
        await _replacePlaylist(autoplay: false);
      }
      _showMessage(
        'اطلاعات بازیابی شد. ${savedTracks.length - availableTracks.length} فایل صوتی در دسترس نبود؛ در صورت نیاز آن‌ها را دوباره به کتابخانه اضافه کن.',
      );
    } catch (error) {
      _showMessage('بازیابی نسخه پشتیبان ناموفق بود: $error');
    }
  }

  Future<void> _pickAudio() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mp3', 'wav', 'flac', 'aac', 'm4a'],
        allowMultiple: true,
        withData: false,
      );
      if (result == null || result.files.isEmpty) return;

      final directory = await getApplicationDocumentsDirectory();
      final added = <AudioTrack>[];
      for (final item in result.files) {
        final sourcePath = item.path;
        if (sourcePath == null) continue;
        final extension = item.extension?.toLowerCase() ?? '';
        if (!['mp3', 'wav', 'flac', 'aac', 'm4a'].contains(extension)) {
          continue;
        }
        final source = File(sourcePath);
        if (!await source.exists()) continue;

        final safeName = item.name.replaceAll(RegExp(r'[^\w.\- ]'), '_');
        final destination = File(
          '${directory.path}/${DateTime.now().microsecondsSinceEpoch}_$safeName',
        );
        await source.copy(destination.path);
        added.add(AudioTrack(
          path: destination.path,
          title: item.name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
        ));
      }

      if (added.isEmpty) {
        _showMessage('فایل قابل استفاده‌ای انتخاب نشد.');
        return;
      }
      setState(() => _tracks.addAll(added));
      await _persistTracks();
      await _replacePlaylist(autoplay: _currentIndex < 0);
      _showMessage('${added.length} فایل به کتابخانه اضافه شد.');
    } catch (error) {
      _showMessage('افزودن فایل ناموفق بود: $error');
    }
  }

  Future<void> _openFolderManager() async {
    final folders = await _store.loadFolders();
    if (!mounted) return;
    final selected = folders.map((folder) => Map<String, String>.from(folder)).toList();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('پوشه‌های کتابخانه'),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Text('هنوز پوشه‌ای انتخاب نشده است.'),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: selected.length,
                      itemBuilder: (context, index) => ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(
                          selected[index]['name'] ?? 'پوشه',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: 'حذف پوشه',
                          icon: const Icon(Icons.close),
                          onPressed: () => setDialogState(
                            () => selected.removeAt(index),
                          ),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      final root = await _folderService.pickFolder();
                      if (root == null) return;
                      final choices = await _selectFoldersFromTree(root);
                      if (choices == null || choices.isEmpty) return;
                      setDialogState(() {
                        for (final folder in choices) {
                          if (!selected.any((item) => item['uri'] == folder['uri'])) {
                            selected.add(folder);
                          }
                        }
                      });
                    } catch (error) {
                      if (mounted) _showMessage('انتخاب پوشه‌ها ناموفق بود: $error');
                    }
                  },
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('افزودن پوشه و زیرپوشه‌ها'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton.icon(
              onPressed: selected.isEmpty
                  ? null
                  : () {
                      final result = selected
                          .map((folder) => Map<String, String>.from(folder))
                          .toList();
                      Navigator.pop(dialogContext);
                      unawaited(_scanSelectedFolders(result));
                    },
              icon: const Icon(Icons.sync),
              label: const Text('شروع اسکن'),
            ),
          ],
        ),
      ),
    );
  }

  Future<List<Map<String, String>>?> _selectFoldersFromTree(
    Map<String, String> root,
  ) async {
    final folders = await _folderService.listFolders(root['uri']!);
    if (!mounted) return null;
    final selectedUris = <String>{};
    return showDialog<List<Map<String, String>>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('انتخاب پوشه‌ها: ${root['name'] ?? 'پوشه'}'),
          content: SizedBox(
            width: double.maxFinite,
            height: 420,
            child: folders.isEmpty
                ? const Center(child: Text('پوشه یا زیرپوشه‌ای پیدا نشد.'))
                : ListView.builder(
                    itemCount: folders.length,
                    itemBuilder: (context, index) {
                      final folder = folders[index];
                      final uri = folder['uri']!;
                      final relativePath = folder['relativePath'] ?? '';
                      final depth = relativePath
                          .split('/')
                          .where((part) => part.isNotEmpty)
                          .length;
                      return CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsetsDirectional.only(
                          start: depth * 14.0,
                          end: 4,
                        ),
                        controlAffinity: ListTileControlAffinity.leading,
                        secondary: Icon(
                          depth == 0
                              ? Icons.folder
                              : Icons.subdirectory_arrow_right,
                        ),
                        title: Text(
                          folder['name'] ?? 'پوشه',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: relativePath.isEmpty
                            ? const Text('پوشه اصلی انتخاب‌شده')
                            : Text(
                                relativePath,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                        value: selectedUris.contains(uri),
                        onChanged: (checked) => setDialogState(() {
                          if (checked == true) {
                            selectedUris.add(uri);
                          } else {
                            selectedUris.remove(uri);
                          }
                        }),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: selectedUris.isEmpty
                  ? null
                  : () => Navigator.pop(
                        dialogContext,
                        folders
                            .where((folder) => selectedUris.contains(folder['uri']))
                            .map((folder) => Map<String, String>.from(folder))
                            .toList(),
                      ),
              child: Text('افزودن ${selectedUris.length} پوشه'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _scanSelectedFolders(List<Map<String, String>> folders) async {
    try {
      await _store.saveFolders(folders);
      if (mounted) {
        setState(() {
          _libraryFolders
            ..clear()
            ..addAll(folders.map((folder) => Map<String, String>.from(folder)));
        });
      }
      _showMessage('در حال اسکن پوشه‌ها...');
      final existing = _tracks.map((track) => track.path).toSet();
      final added = <AudioTrack>[];
      var duplicates = 0;
      var scannedCount = 0;
      for (final folder in folders) {
        final folderUri = folder['uri']!;
        final found = await _folderService.scanFolders([folderUri]);
        scannedCount += found.length;
        for (final item in found) {
        final uri = item['uri']!;
        _trackFolderUris[uri] = folderUri;
        if (!existing.add(uri)) {
          duplicates++;
          continue;
        }
        final name = item['name']!;
        final dotIndex = name.lastIndexOf('.');
        final title = dotIndex > 0 ? name.substring(0, dotIndex) : name;
        added.add(AudioTrack(
          path: uri,
          title: title,
          folderUri: folderUri,
          relativeFolderPath: item['relativePath'] ?? '',
        ));
        }
      }
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('library_track_folder_uris_v1', jsonEncode(_trackFolderUris));
      if (added.isNotEmpty) {
        setState(() => _tracks.addAll(added));
        await _persistTracks();
        await _replacePlaylist(autoplay: false);
      }
      _showMessage(
        'اسکن تمام شد: ${added.length} فایل جدید، '
        '$duplicates فایل تکراری از $scannedCount فایل شناسایی‌شده.',
      );
    } catch (error) {
      _showMessage('اسکن پوشه‌ها ناموفق بود: $error');
    }
  }

  Future<void> _applyEffectiveVolume({Duration? position}) async {
    final positionMs = (position ?? _player.position).inMilliseconds;
    final trackPath = _currentTrack?.path;
    final ranges = trackPath == null
        ? const <VolumeRange>[]
        : (_volumeRangesByTrack[base64Url.encode(utf8.encode(trackPath))] ??
            const <VolumeRange>[]);
    final scheduled = scheduledVolumeAt(ranges, positionMs, _volume);
    final effective = (scheduled * (1.0 - _crossfadePosition) * _masterOutputVolume)
        .clamp(0.0, 1.0)
        .toDouble();
    if (_lastAppliedVolume != null &&
        (effective - _lastAppliedVolume!).abs() < 0.0001) {
      return;
    }
    _lastAppliedVolume = effective;
    await _player.setVolume(effective);
  }

  Future<void> _applySmartEffectiveVolume() async {
    final effective = (_smartVolume * _crossfadePosition * _masterOutputVolume)
        .clamp(0.0, 1.0)
        .toDouble();
    await _smartPlayer.setVolume(effective);
  }

  Future<void> _setCrossfadePosition(double value) async {
    final normalized = value.clamp(0.0, 1.0).toDouble();
    if (mounted) setState(() => _crossfadePosition = normalized);
    _lastAppliedVolume = null;
    await Future.wait([
      _applyEffectiveVolume(),
      _applySmartEffectiveVolume(),
    ]);
    await _syncCrossfadePlayback();
  }

  Future<void> _syncCrossfadePlayback() {
    _crossfadePlaybackSync = _crossfadePlaybackSync.then((_) async {
      final mainHasShare = _crossfadePosition < 1.0 - _crossfadeZeroThreshold;
      final smartHasShare = _crossfadePosition > _crossfadeZeroThreshold;

      if (!mainHasShare) {
        if (_player.playing) {
          _mainPausedByCrossfade = true;
          await _player.pause();
        }
      } else if (_mainPausedByCrossfade) {
        _mainPausedByCrossfade = false;
        await _player.play();
      }

      if (!smartHasShare) {
        if (_smartPlayer.playing) {
          _smartPausedByCrossfade = true;
          await _smartPlayer.pause();
        }
      } else if (_smartPausedByCrossfade) {
        _smartPausedByCrossfade = false;
        await _smartPlayer.play();
      }
    }).catchError((Object error) {
      debugPrint('Crossfade playback synchronization failed: $error');
    });
    return _crossfadePlaybackSync;
  }

  Future<void> _toggleMainPlayback() async {
    _mainPausedByCrossfade = false;
    if (_player.playing) {
      await _player.pause();
    } else {
      await _player.play();
      await _syncCrossfadePlayback();
    }
  }

  Future<void> _handleMainPlayerNotificationAction(String action) async {
    try {
      switch (action) {
        case 'play':
          if (_player.processingState == ProcessingState.idle &&
              _tracks.isNotEmpty) {
            await _playTrack(_currentIndex >= 0 ? _currentIndex : 0);
          } else {
            _mainPausedByCrossfade = false;
            await _player.play();
            await _syncCrossfadePlayback();
          }
          break;
        case 'pause':
          _mainPausedByCrossfade = false;
          await _player.pause();
          break;
        case 'previous':
          await _player.seekToPrevious();
          break;
        case 'next':
          await _player.seekToNext();
          break;
        case 'stop':
          _mainPausedByCrossfade = false;
          await _player.stop();
          break;
        case 'volume':
          await _showVolumeSettings();
          break;
        case 'close':
          await MainPlayerNotificationService.hide();
          break;
      }
    } catch (error) {
      debugPrint('Main player notification action failed: $error');
    }
  }

  Future<void> _saveCrossfadePosition(double value) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble('audio_crossfade_position_v1', value);
  }

  Future<void> _setMasterOutputVolume(double value) async {
    final normalized = value.clamp(0.0, 1.0).toDouble();
    if (mounted) setState(() => _masterOutputVolume = normalized);
    _lastAppliedVolume = null;
    await Future.wait([
      _applyEffectiveVolume(),
      _applySmartEffectiveVolume(),
    ]);
  }

  Future<void> _saveMasterOutputVolume(double value) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble('master_output_volume_v1', value);
  }

  Future<void> _setPlayerVolume(double value) async {
    final normalized = value.clamp(0.0, 1.0).toDouble();
    if (mounted) setState(() => _volume = normalized);
    _lastAppliedVolume = null;
    await _applyEffectiveVolume();
    await _store.saveVolume(normalized);
    await MainPlayerNotificationService.syncVolume(normalized);
  }

  Future<void> _openVolumeAutomation() async {
    final track = _currentTrack;
    if (track == null) {
      _showMessage('ابتدا یک فایل صوتی را انتخاب کن.');
      return;
    }
    final trackKey = base64Url.encode(utf8.encode(track.path));
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => VolumeAutomationScreen(
          initialRanges: List<VolumeRange>.from(
            _volumeRangesByTrack[trackKey] ?? const <VolumeRange>[],
          ),
          onSave: (ranges) async {
            final preferences = await SharedPreferences.getInstance();
            final key = 'volume_ranges_v1_$trackKey';
            await preferences.setString(
              key,
              jsonEncode(ranges.map((range) => range.toMap()).toList()),
            );
            if (!mounted) return;
            setState(() {
              _volumeRangesByTrack[trackKey] = List<VolumeRange>.from(ranges)
                ..sort((a, b) => a.startMs.compareTo(b.startMs));
              _lastAppliedVolume = null;
            });
            await _applyEffectiveVolume();
          },
        ),
      ),
    );
  }

  Future<void> _showVolumeSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Icon(Icons.volume_up_outlined),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('صدای خروجی پلیر')),
                  Text('${(_volume * 100).round()}%'),
                ],
              ),
              Slider(
                value: _volume,
                min: 0,
                max: 1,
                divisions: 100,
                label: '${(_volume * 100).round()}%',
                onChanged: (value) {
                  setSheetState(() {});
                  _setPlayerVolume(value);
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => _setPlayerVolume(0),
                    child: const Text('بی‌صدا'),
                  ),
                  TextButton(
                    onPressed: () => _setPlayerVolume(1),
                    child: const Text('صدای کامل'),
                  ),
                ],
              ),
              Text(
                'این تنظیم فقط بلندی صدای همین پلیر را تغییر می‌دهد و صدای کلی گوشی را تنظیم نمی‌کند.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _replacePlaylist({required bool autoplay}) async {
    if (_tracks.isEmpty) {
      _mainPausedByCrossfade = false;
      await _player.stop();
      return;
    }
    final oldIndex = _currentIndex < 0
        ? 0
        : _currentIndex.clamp(0, _tracks.length - 1).toInt();
    final sources = _tracks.map((track) {
      final uri = Uri.parse(track.path);
      return AudioSource.uri(
        uri.scheme == 'content' ? uri : Uri.file(track.path),
      );
    }).toList();
    await _player.setAudioSources(
      sources,
      initialIndex: oldIndex,
      initialPosition: Duration.zero,
    );
    if (autoplay) {
      _mainPausedByCrossfade = false;
      await _player.play();
      await _syncCrossfadePlayback();
    }
  }
  Future<void> _playTrack(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    try {
      if (_player.sequence.length != _tracks.length) {
        await _replacePlaylist(autoplay: false);
      }
      await _player.seek(Duration.zero, index: index);
      _mainPausedByCrossfade = false;
      await _player.play();
      await _syncCrossfadePlayback();
    } catch (error) {
      _showMessage('پخش این فایل ممکن نشد: $error');
    }
  }

  Future<void> _confirmRemoveTrack(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    final track = _tracks[index];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف از کتابخانه'),
        content: Text('«${track.title}» فقط از کتابخانهٔ برنامه حذف می‌شود و فایل اصلی در حافظه باقی می‌ماند. ادامه می‌دهی؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف از کتابخانه'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _removeTrack(index);
  }

  Future<void> _renameTrack(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    final track = _tracks[index];
    final controller = TextEditingController(text: track.title);
    final newTitle = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ویرایش نام فایل'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.rtl,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
          decoration: const InputDecoration(labelText: 'نام جدید'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('ذخیره'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (newTitle == null || newTitle.isEmpty || newTitle == track.title) return;
    if (_tracks.any((item) => item.path != track.path && item.title == newTitle)) {
      _showMessage('فایلی با این نام در کتابخانه وجود دارد.');
      return;
    }
    try {
      final isImportedLibraryCopy = track.path.contains('/library_tracks/');
      final renamed = isImportedLibraryCopy
          ? {
              'path': track.path,
              'name': '$newTitle.${track.path.split('.').last}',
            }
          : await _folderService.renameItem(track.path, newTitle);
      final newPath = renamed['path'];
      if (newPath == null || newPath.isEmpty) {
        throw StateError('مسیر جدید فایل از سیستم دریافت نشد.');
      }
      final oldPath = track.path;
      final renamedName = renamed['name'] ?? newTitle;
      final dotIndex = renamedName.lastIndexOf('.');
      final displayTitle = dotIndex > 0
          ? renamedName.substring(0, dotIndex)
          : renamedName;
      final oldIndex = _tracks.indexWhere((item) => item.path == oldPath);
      if (oldIndex < 0) return;
      _tracks[oldIndex] = AudioTrack(path: newPath, title: displayTitle);
      for (var i = 0; i < _bookmarks.length; i++) {
        final bookmark = _bookmarks[i];
        if (bookmark.audioPath != oldPath) continue;
        _bookmarks[i] = AudioBookmark(
          id: bookmark.id,
          audioPath: newPath,
          audioTitle: displayTitle,
          positionMs: bookmark.positionMs,
          endPositionMs: bookmark.endPositionMs,
          isTopicRange: bookmark.isTopicRange,
          isFullTrack: bookmark.isFullTrack,
          createdAt: bookmark.createdAt,
          title: bookmark.title,
          topic: bookmark.topic,
        );
      }
      for (var i = 0; i < _playlists.length; i++) {
        final playlist = _playlists[i];
        _playlists[i] = playlist.copyWith(
          trackPaths: playlist.trackPaths
              .map((path) => path == oldPath ? newPath : path)
              .toList(),
        );
      }
      final savedLyrics = _lyrics.remove(oldPath);
      if (savedLyrics != null) _lyrics[newPath] = savedLyrics;
      if (_pendingTopicAudioPath == oldPath) _pendingTopicAudioPath = newPath;
      await _persistTracks();
      await _store.saveBookmarks(_bookmarks);
      await _store.savePlaylists(_playlists);
      await _store.saveLyrics(_lyrics);
      await _replacePlaylist(autoplay: false);
      if (mounted) setState(() {});
      _showMessage('نام فایل در حافظه و کتابخانه تغییر کرد.');
    } catch (error) {
      _showMessage('تغییر نام فایل ناموفق بود: $error');
    }
  }

  Future<void> _removeTrack(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    final removed = _tracks.removeAt(index);
    _bookmarks.removeWhere((bookmark) => bookmark.audioPath == removed.path);
    if (_pendingTopicAudioPath == removed.path) {
      _pendingTopicStartMs = null;
      _pendingTopicAudioPath = null;
    }
    for (var i = 0; i < _playlists.length; i++) {
      final playlist = _playlists[i];
      _playlists[i] = playlist.copyWith(
        trackPaths: playlist.trackPaths.where((path) => path != removed.path).toList(),
      );
    }
    await _store.savePlaylists(_playlists);
    await _store.saveBookmarks(_bookmarks);
    _lyrics.remove(removed.path);
    await _store.saveLyrics(_lyrics);
    await _persistTracks();
    if (_tracks.isEmpty) {
      _mainPausedByCrossfade = false;
      await _player.stop();
      setState(() => _currentIndex = -1);
    } else {
      await _replacePlaylist(autoplay: false);
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleAudioRecording() async {
    if (!Platform.isAndroid) {
      _showMessage('ضبط صدای خروجی در حال حاضر فقط روی اندروید پشتیبانی می‌شود.');
      return;
    }
    if (_recordingRequestInProgress) return;
    if (_currentTrack == null) {
      _showMessage('ابتدا یک فایل صوتی را در پلیر اصلی پخش یا انتخاب کن.');
      return;
    }

    _recordingRequestInProgress = true;
    if (mounted) setState(() {});
    try {
      if (!_isRecording) {
        final started = await _audioRecordingChannel.invokeMethod<bool>('startRecording');
        if (started != true) {
          _showMessage('درخواست ضبط لغو شد یا مجوز ضبط صادر نشد.');
          return;
        }
        if (mounted) setState(() => _isRecording = true);
        _showMessage('ضبط صدای پلیر شروع شد.');
        return;
      }

      final savedUri = await _audioRecordingChannel.invokeMethod<String>('stopRecording');
      if (savedUri == null || savedUri.isEmpty) {
        if (mounted) setState(() => _isRecording = false);
        _showMessage('فایل ضبط‌شده ذخیره نشد. دوباره تلاش کن.');
        return;
      }

      final now = DateTime.now();
      String two(int value) => value.toString().padLeft(2, '0');
      final title = 'ضبط_${now.year}${two(now.month)}${two(now.day)}_'
          '${two(now.hour)}${two(now.minute)}${two(now.second)}';
      _tracks.add(AudioTrack(path: savedUri, title: title));
      if (mounted) setState(() {});
      await _persistTracks();
      if (mounted) {
        setState(() => _isRecording = false);
        _showMessage('ضبط ذخیره شد و به کتابخانه اضافه شد؛ در پوشهٔ Music/ضبط‌ها هم قرار دارد.');
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _isRecording = false);
      _showMessage(error.message ?? 'عملیات ضبط صدا ناموفق بود.');
    } catch (error) {
      if (mounted) setState(() => _isRecording = false);
      _showMessage('ذخیرهٔ فایل ضبط‌شده ناموفق بود: $error');
    } finally {
      _recordingRequestInProgress = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _addBookmark() async {
    final track = _currentTrack;
    if (track == null) {
      _showMessage('ابتدا یک فایل صوتی را برای پخش انتخاب کن.');
      return;
    }

    final position = _player.position;
    final details = await _showBookmarkDetailsDialog(
      initialTitle: track.title,
    );
    if (details == null) return;
    if (details['topic']!.isEmpty) {
      _showMessage('برای استفاده از پخش هوشمند، موضوع نشانک را وارد کن.');
      return;
    }

    final now = DateTime.now();
    final bookmark = AudioBookmark(
      id: now.microsecondsSinceEpoch.toString(),
      audioPath: track.path,
      audioTitle: track.title,
      positionMs: position.inMilliseconds,
      createdAt: now,
      title: details['title']!.isEmpty ? track.title : details['title']!,
      topic: details['topic']!,
    );
    final updatedBookmarks = [..._bookmarks, bookmark]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    try {
      await _store.saveBookmarks(updatedBookmarks);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(updatedBookmarks);
      });
      _showMessage(
        'نشانک معمولی در ${_formatDuration(position)} ذخیره شد. این نشانک وارد پخش هوشمند نمی‌شود.',
      );
    } catch (error) {
      _showMessage('ذخیره نشانک ناموفق بود: $error');
    }
  }

  Future<void> _addFullTrackBookmark() async {
    final track = _currentTrack;
    if (track == null) {
      _showMessage('ابتدا یک فایل صوتی را برای نشانک‌گذاری انتخاب کن.');
      return;
    }
    final details = await _showBookmarkDetailsDialog(initialTitle: track.title);
    if (details == null) return;
    if (details['title']!.trim().isEmpty || details['topic']!.trim().isEmpty) {
      _showMessage('نام نشانک و موضوع آن را وارد کن.');
      return;
    }
    final now = DateTime.now();
    final bookmark = AudioBookmark(
      id: now.microsecondsSinceEpoch.toString(),
      audioPath: track.path,
      audioTitle: track.title,
      positionMs: 0,
      createdAt: now,
      title: details['title']!.trim(),
      topic: details['topic']!.trim(),
      isFullTrack: true,
    );
    final updated = [..._bookmarks, bookmark]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    try {
      await _store.saveBookmarks(updated);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(updated);
        _selectedSmartTopic = bookmark.topic;
      });
      await _saveSmartSettings();
      _showMessage('کل فایل «${track.title}» با موضوع «${bookmark.topic}» به نشانک‌ها اضافه شد و برای پخش هوشمند انتخاب شد.');
    } catch (error) {
      _showMessage('ذخیره نشانک فایل ناموفق بود: $error');
    }
  }

  void _startFullTrackBookmarkHold() {
    _fullTrackBookmarkHoldTriggered = false;
    _fullTrackBookmarkHoldTimer?.cancel();
    _fullTrackBookmarkHoldTimer = Timer(const Duration(seconds: 2), () {
      _fullTrackBookmarkHoldTriggered = true;
      _addFullTrackBookmark();
    });
  }

  void _endFullTrackBookmarkHold() {
    _fullTrackBookmarkHoldTimer?.cancel();
    _fullTrackBookmarkHoldTimer = null;
    if (!_fullTrackBookmarkHoldTriggered) _toggleTopicRangeBookmark();
  }

  void _cancelFullTrackBookmarkHold() {
    _fullTrackBookmarkHoldTimer?.cancel();
    _fullTrackBookmarkHoldTimer = null;
  }

  Future<void> _toggleTopicRangeBookmark() async {
    final track = _currentTrack;
    if (track == null) {
      _showMessage('ابتدا یک فایل صوتی را برای ثبت موضوع انتخاب کن.');
      return;
    }

    final startMs = _pendingTopicStartMs;
    if (startMs == null) {
      final positionMs = _player.position.inMilliseconds;
      setState(() {
        _pendingTopicStartMs = positionMs;
        _pendingTopicAudioPath = track.path;
      });
      _showMessage('شروع موضوع در ${_formatDuration(Duration(milliseconds: positionMs))} ثبت شد؛ برای ثبت پایان، دوباره همین دکمه را بزن.');
      return;
    }

    if (_pendingTopicAudioPath != track.path) {
      _showMessage('برای ثبت پایان، ابتدا به همان فایل صوتی که شروع موضوع را در آن ثبت کردی برگرد.');
      return;
    }

    final endMs = _player.position.inMilliseconds;
    if (endMs <= startMs) {
      _showMessage('زمان پایان باید بعد از زمان شروع باشد. نشانگر شروع حفظ شد؛ کمی جلوتر برو و دوباره بزن.');
      return;
    }

    final details = await _showBookmarkDetailsDialog(initialTitle: track.title);
    if (details == null) return;
    if (details['topic']!.isEmpty) {
      _showMessage('برای نشانک موضوعی، نام موضوع را وارد کن.');
      return;
    }

    final now = DateTime.now();
    final bookmark = AudioBookmark(
      id: now.microsecondsSinceEpoch.toString(),
      audioPath: track.path,
      audioTitle: track.title,
      positionMs: startMs,
      endPositionMs: endMs,
      isTopicRange: true,
      createdAt: now,
      title: details['title']!.isEmpty ? track.title : details['title']!,
      topic: details['topic']!,
    );
    final updatedBookmarks = [..._bookmarks, bookmark]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    try {
      await _store.saveBookmarks(updatedBookmarks);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(updatedBookmarks);
        _selectedSmartTopic ??= bookmark.topic;
        _pendingTopicStartMs = null;
        _pendingTopicAudioPath = null;
      });
      await _saveSmartSettings();
      _showMessage('بازه موضوع «${bookmark.topic}» از ${_formatDuration(Duration(milliseconds: startMs))} تا ${_formatDuration(Duration(milliseconds: endMs))} ذخیره شد.');
    } catch (error) {
      _showMessage('ذخیره بازه موضوع ناموفق بود: $error');
    }
  }

  List<String> get _availableSmartTopics {
    final topics = _bookmarks
        .where((bookmark) =>
            bookmark.isFullTrack ||
            (bookmark.isTopicRange &&
                bookmark.endPositionMs != null &&
                bookmark.endPositionMs! > bookmark.positionMs))
        .map((bookmark) => bookmark.topic.trim())
        .where((topic) => topic.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return topics;
  }

  Future<Map<String, String>?> _showBookmarkDetailsDialog({
    required String initialTitle,
    String initialTopic = '',
  }) async {
    final titleController = TextEditingController(text: initialTitle);
    final topicController = TextEditingController(text: initialTopic);
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('مشخصات نشانک'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              autofocus: true,
              textDirection: TextDirection.rtl,
              decoration: const InputDecoration(labelText: 'عنوان نشانک'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: topicController,
              textDirection: TextDirection.rtl,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'موضوع',
                hintText: 'مثلاً تمرکز',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, {
              'title': titleController.text.trim(),
              'topic': topicController.text.trim(),
            }),
            child: const Text('ذخیره'),
          ),
        ],
      ),
    );
    titleController.dispose();
    topicController.dispose();
    return result;
  }

  Future<void> _editBookmark(AudioBookmark bookmark) async {
    final details = await _showBookmarkDetailsDialog(
      initialTitle: bookmark.title.isEmpty ? bookmark.audioTitle : bookmark.title,
      initialTopic: bookmark.topic,
    );
    if (details == null) return;
    if (details['topic']!.isEmpty) {
      _showMessage('برای استفاده از پخش هوشمند، موضوع نشانک را وارد کن.');
      return;
    }
    final updated = _bookmarks
        .map((item) => item.id == bookmark.id
            ? AudioBookmark(
                id: item.id,
                audioPath: item.audioPath,
                audioTitle: item.audioTitle,
                positionMs: item.positionMs,
                endPositionMs: item.endPositionMs,
                isTopicRange: item.isTopicRange,
                isFullTrack: item.isFullTrack,
                createdAt: item.createdAt,
                title: details['title']!,
                topic: details['topic']!,
              )
            : item)
        .toList();
    try {
      await _store.saveBookmarks(updated);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(updated);
      });
    } catch (error) {
      _showMessage('ویرایش نشانک ذخیره نشد: $error');
    }
  }

  Future<void> _deleteBookmark(AudioBookmark bookmark) async {
    final updated = _bookmarks.where((item) => item.id != bookmark.id).toList();
    try {
      await _store.saveBookmarks(updated);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(updated);
      });
    } catch (error) {
      _showMessage('حذف نشانک ناموفق بود: $error');
    }
  }

  Future<void> _saveSmartSettings() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('smart_topic_mode_v1', _smartTopicMode);
      await preferences.setString('smart_order_mode_v1', _smartOrderMode);
      if (_selectedSmartTopic == null) {
        await preferences.remove('smart_selected_topic_v1');
      } else {
        await preferences.setString('smart_selected_topic_v1', _selectedSmartTopic!);
      }
    } catch (error) {
      _showMessage('ذخیره تنظیمات پخش هوشمند ناموفق بود: $error');
    }
  }

  Future<void> _startSmartPlayback() async {
    final topics = _availableSmartTopics;
    if (topics.isEmpty) {
      _showMessage('ابتدا در تب نشانک‌ها برای نشانک‌ها موضوع تعیین کن.');
      _tabController.animateTo(1);
      return;
    }

    String topic;
    if (_smartTopicMode == 'random') {
      topic = topics[Random().nextInt(topics.length)];
    } else {
      final selected = _selectedSmartTopic;
      if (selected == null || !topics.contains(selected)) {
        _showMessage('ابتدا یک موضوع برای پخش هوشمند انتخاب کن.');
        _tabController.animateTo(4);
        return;
      }
      topic = selected;
    }

    final matching = _bookmarks
        .where((bookmark) =>
            (bookmark.isFullTrack ||
                (bookmark.isTopicRange &&
                    bookmark.endPositionMs != null &&
                    bookmark.endPositionMs! > bookmark.positionMs)) &&
            bookmark.topic.trim() == topic &&
            _tracks.any((track) => track.path == bookmark.audioPath))
        .toList();
    if (matching.isEmpty) {
      _showMessage('برای این موضوع نشانک قابل پخشی پیدا نشد.');
      return;
    }

    if (_smartOrderMode == 'random') {
      matching.shuffle(Random());
    } else {
      matching.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }

    final sources = <AudioSource>[];
    for (final bookmark in matching) {
      final parsed = Uri.parse(bookmark.audioPath);
      final uri = parsed.scheme == 'content'
          ? parsed
          : Uri.file(bookmark.audioPath);
      if (bookmark.isFullTrack) {
        sources.add(AudioSource.uri(uri));
      } else {
        sources.add(
          ClippingAudioSource(
            child: AudioSource.uri(uri),
            start: Duration(milliseconds: bookmark.positionMs),
            end: Duration(milliseconds: bookmark.endPositionMs!),
          ),
        );
      }
    }

    try {
      _mainPausedByCrossfade = false;
      await _player.pause();
      await _smartPlayer.stop();
      await _smartPlayer.setAudioSources(
        sources,
        initialIndex: 0,
        initialPosition: Duration.zero,
      );
      if (!mounted) return;
      setState(() {
        _activeSmartTopic = topic;
        _smartQueueBookmarks
          ..clear()
          ..addAll(matching);
        _smartQueueReady = true;
      });
      _smartPausedByCrossfade = false;
      await _smartPlayer.play();
      await _syncCrossfadePlayback();
    } catch (error) {
      if (mounted) {
        setState(() {
          _smartQueueReady = false;
          _smartQueueBookmarks.clear();
        });
        _showMessage('شروع پخش هوشمند ناموفق بود: $error');
      }
    }
  }

  Future<void> _setSmartPlayerVolume(double value) async {
    final normalized = value.clamp(0.0, 1.0).toDouble();
    if (mounted) setState(() => _smartVolume = normalized);
    await _applySmartEffectiveVolume();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble('smart_topic_volume_v1', normalized);
  }

  Future<void> _skipSmartItem({required bool next}) async {
    if (!_smartQueueReady || _smartQueueBookmarks.isEmpty) return;
    final currentIndex = _smartPlayer.currentIndex ?? 0;
    final targetIndex = currentIndex + (next ? 1 : -1);
    if (targetIndex < 0 || targetIndex >= _smartQueueBookmarks.length) {
      _showMessage(next ? 'به انتهای فهرست پخش هوشمند رسیده‌ای.' : 'این اولین مورد فهرست پخش هوشمند است.');
      return;
    }
    try {
      await _smartPlayer.seek(Duration.zero, index: targetIndex);
      if (!_smartPlayer.playing) {
        _smartPausedByCrossfade = false;
        await _smartPlayer.play();
        await _syncCrossfadePlayback();
      }
      if (mounted) setState(() => _isSmartSeeking = false);
    } catch (error) {
      _showMessage('رفتن به مورد ${next ? 'بعدی' : 'قبلی'} ناموفق بود: $error');
    }
  }

  Future<void> _toggleSmartPlayback() async {
    _smartPausedByCrossfade = false;
    if (_smartPlayer.playing) {
      await _smartPlayer.pause();
      return;
    }
    if (_smartQueueReady &&
        _smartPlayer.processingState != ProcessingState.completed) {
      await _smartPlayer.play();
      await _syncCrossfadePlayback();
      return;
    }
    await _startSmartPlayback();
  }

  Future<void> _stopSmartPlayback() async {
    _smartPausedByCrossfade = false;
    await _smartPlayer.stop();
    if (mounted) {
      setState(() {
        _smartQueueReady = false;
        _activeSmartTopic = null;
        _smartQueueBookmarks.clear();
      });
    }
  }

  Future<void> _playBookmark(AudioBookmark bookmark) async {
    final trackIndex =
        _tracks.indexWhere((track) => track.path == bookmark.audioPath);
    if (trackIndex < 0) {
      _showMessage('فایل صوتی این نشانک در کتابخانه موجود نیست.');
      return;
    }

    try {
      if (_player.sequence.length != _tracks.length) {
        await _replacePlaylist(autoplay: false);
      }
      final position = Duration(milliseconds: bookmark.positionMs);
      await _player.seek(position, index: trackIndex);
      _mainPausedByCrossfade = false;
      await _player.play();
      await _syncCrossfadePlayback();
    } catch (error) {
      _showMessage('پخش از نشانک ممکن نشد: $error');
    }
  }

  Widget _buildBookmarksTab(ColorScheme colors) {
    final track = _currentTrack;
    final trackBookmarks = track == null
        ? const <AudioBookmark>[]
        : _bookmarks
            .where((bookmark) => bookmark.audioPath == track.path)
            .toList();

    if (track == null) {
      return const Center(
        child: Text(
          'برای مشاهده نشانک‌ها، ابتدا یک فایل صوتی انتخاب کن.',
          textAlign: TextAlign.center,
        ),
      );
    }

    if (trackBookmarks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'برای «${track.title}» هنوز نشانکی ثبت نشده است. هنگام پخش این فایل، دکمه نشانک را لمس کن.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView.separated(
      key: ValueKey('bookmarks-${track.path}'),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      itemCount: trackBookmarks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final bookmark = trackBookmarks[index];
        final createdAt = bookmark.createdAt;
        final dateLabel =
            '${createdAt.year}/${createdAt.month.toString().padLeft(2, '0')}/${createdAt.day.toString().padLeft(2, '0')}  '
            '${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}';

        return Card(
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            leading: Icon(
              bookmark.isTopicRange || bookmark.isFullTrack
                  ? Icons.bookmark_added_rounded
                  : Icons.bookmark_rounded,
              color: colors.primary,
            ),
            title: Text(
              bookmark.title.isEmpty ? bookmark.audioTitle : bookmark.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            subtitle: Text(
              '${bookmark.isFullTrack ? 'فایل کامل' : bookmark.isTopicRange ? 'بازه موضوعی' : 'نشانک معمولی'}  •  ${bookmark.topic.isEmpty ? 'بدون موضوع' : bookmark.topic}  •  ${_formatDuration(Duration(milliseconds: bookmark.positionMs))}${bookmark.isTopicRange && bookmark.endPositionMs != null ? ' تا ${_formatDuration(Duration(milliseconds: bookmark.endPositionMs!))}' : ''}  •  $dateLabel',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            trailing: PopupMenuButton<String>(
              tooltip: 'مدیریت نشانک',
              onSelected: (value) {
                if (value == 'edit') _editBookmark(bookmark);
                if (value == 'delete') _deleteBookmark(bookmark);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('ویرایش عنوان و موضوع')),
                PopupMenuItem(value: 'delete', child: Text('حذف نشانک')),
              ],
            ),
            onTap: () => _playBookmark(bookmark),
          ),
        );
      },
    );
  }

  Future<void> _createPlaylist() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ساخت پلی‌لیست جدید'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.rtl,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
          decoration: const InputDecoration(
            labelText: 'نام پلی‌لیست',
            hintText: 'مثلاً موسیقی آرامش‌بخش',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('ساختن'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    final playlist = AudioPlaylist(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim(),
      trackPaths: const [],
    );
    setState(() {
      _playlists.add(playlist);
      _expandedPlaylistId = playlist.id;
    });
    await _store.savePlaylists(_playlists);
  }

  Future<void> _addCurrentTrackToPlaylist(AudioPlaylist playlist) async {
    final track = _currentTrack;
    if (track == null) return;
    if (playlist.trackPaths.contains(track.path)) {
      _showMessage('این فایل از قبل در پلی‌لیست «${playlist.name}» وجود دارد.');
      return;
    }
    final index = _playlists.indexWhere((item) => item.id == playlist.id);
    if (index < 0) return;
    setState(() {
      _playlists[index] = playlist.copyWith(
        trackPaths: [...playlist.trackPaths, track.path],
      );
      _expandedPlaylistId = playlist.id;
    });
    await _store.savePlaylists(_playlists);
    _showMessage('«${track.title}» به پلی‌لیست «${playlist.name}» اضافه شد.');
  }

  Future<void> _addFolderContentsToPlaylist(AudioPlaylist playlist) async {
    try {
      final root = await _folderService.pickFolder();
      if (root == null || !mounted) return;
      final selectedFolders = await _selectFoldersFromTree(root);
      if (selectedFolders == null || selectedFolders.isEmpty || !mounted) return;

      _showMessage('در حال افزودن فایل‌های پوشه به پلی‌لیست...');
      final playlistPaths = <String>{...playlist.trackPaths};
      final libraryPaths = <String>{..._tracks.map((track) => track.path)};
      final addedTracks = <AudioTrack>[];
      final addedPaths = <String>[];
      var discovered = 0;

      for (final folder in selectedFolders) {
        final folderUri = folder['uri'];
        if (folderUri == null || folderUri.isEmpty) continue;
        final found = await _folderService.scanFolders([folderUri]);
        discovered += found.length;
        for (final item in found) {
          final uri = item['uri'];
          if (uri == null || uri.isEmpty || !playlistPaths.add(uri)) continue;
          addedPaths.add(uri);
          if (!libraryPaths.add(uri)) continue;
          final name = item['name'] ?? 'فایل صوتی';
          final dotIndex = name.lastIndexOf('.');
          final title = dotIndex > 0 ? name.substring(0, dotIndex) : name;
          _trackFolderUris[uri] = folderUri;
          addedTracks.add(AudioTrack(
            path: uri,
            title: title,
            folderUri: folderUri,
            relativeFolderPath: item['relativePath'] ?? '',
          ));
        }
      }

      if (!mounted) return;
      final playlistIndex = _playlists.indexWhere((item) => item.id == playlist.id);
      if (playlistIndex < 0) return;

      setState(() {
        _tracks.addAll(addedTracks);
        final latestPlaylist = _playlists[playlistIndex];
        _playlists[playlistIndex] = latestPlaylist.copyWith(
          trackPaths: [...latestPlaylist.trackPaths, ...addedPaths],
        );
        _expandedPlaylistId = playlist.id;
      });

      if (addedTracks.isNotEmpty) {
        await _persistTracks();
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString(
          'library_track_folder_uris_v1',
          jsonEncode(_trackFolderUris),
        );
      }
      await _store.savePlaylists(_playlists);
      _showMessage(
        addedPaths.isEmpty
            ? 'فایل صوتی جدیدی برای افزودن پیدا نشد ($discovered فایل بررسی شد).'
            : '${addedPaths.length} فایل از پوشه‌های انتخاب‌شده به پلی‌لیست «${playlist.name}» اضافه شد.',
      );
    } catch (error) {
      if (mounted) _showMessage('افزودن پوشه به پلی‌لیست ناموفق بود: $error');
    }
  }

  Future<void> _removeFromPlaylist(AudioPlaylist playlist, String path) async {
    final index = _playlists.indexWhere((item) => item.id == playlist.id);
    if (index < 0) return;
    setState(() {
      _playlists[index] = playlist.copyWith(
        trackPaths: playlist.trackPaths.where((item) => item != path).toList(),
      );
    });
    await _store.savePlaylists(_playlists);
  }

  bool get _currentTrackIsFavorite {
    final track = _currentTrack;
    if (track == null) return false;
    final index = _playlists.indexWhere((item) => item.id == _favoritesPlaylistId);
    return index >= 0 && _playlists[index].trackPaths.contains(track.path);
  }

  Future<void> _toggleCurrentTrackFavorite() async {
    final track = _currentTrack;
    if (track == null) {
      _showMessage('ابتدا یک فایل صوتی را برای پخش انتخاب کن.');
      return;
    }
    var index = _playlists.indexWhere((item) => item.id == _favoritesPlaylistId);
    if (index < 0) {
      _playlists.add(const AudioPlaylist(
        id: _favoritesPlaylistId,
        name: _favoritesPlaylistName,
        trackPaths: [],
      ));
      index = _playlists.length - 1;
    }
    final favorites = _playlists[index];
    final isFavorite = favorites.trackPaths.contains(track.path);
    setState(() {
      _playlists[index] = favorites.copyWith(
        trackPaths: isFavorite
            ? favorites.trackPaths.where((path) => path != track.path).toList()
            : [...favorites.trackPaths, track.path],
      );
      _expandedPlaylistId = _favoritesPlaylistId;
    });
    await _store.savePlaylists(_playlists);
    _showMessage(isFavorite
        ? '«${track.title}» از علاقه‌مندی‌ها حذف شد.'
        : '«${track.title}» به علاقه‌مندی‌ها اضافه شد.');
  }

  Future<void> _deletePlaylist(AudioPlaylist playlist) async {
    if (playlist.id == _favoritesPlaylistId) {
      _showMessage('پلی‌لیست علاقه‌مندی‌ها قابل حذف نیست.');
      return;
    }
    setState(() => _playlists.removeWhere((item) => item.id == playlist.id));
    await _store.savePlaylists(_playlists);
  }

  Widget _buildPlaylistsTab(ColorScheme colors) {
    final current = _currentTrack;
    return Column(
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: IconButton.filled(
              tooltip: 'پلی‌لیست جدید',
              onPressed: _createPlaylist,
              icon: const Icon(Icons.add_rounded),
            ),
          ),
        ),
        Expanded(
          child: _playlists.isEmpty
              ? const SizedBox.shrink()
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  itemCount: _playlists.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final playlist = _playlists[index];
                    final expanded = _expandedPlaylistId == playlist.id;
                    final tracks = playlist.trackPaths
                        .map((path) => _tracks.where((track) => track.path == path))
                        .where((matches) => matches.isNotEmpty)
                        .map((matches) => matches.first)
                        .toList();
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: ExpansionTile(
                        key: PageStorageKey(playlist.id),
                        initiallyExpanded: expanded,
                        onExpansionChanged: (value) => setState(() {
                          _expandedPlaylistId = value ? playlist.id : null;
                        }),
                        title: Text(
                          playlist.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        children: [
                          if (playlist.id != _favoritesPlaylistId)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: TextButton.icon(
                                  onPressed: () => _addFolderContentsToPlaylist(playlist),
                                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                                  label: const Text('افزودن محتوای پوشه'),
                                ),
                              ),
                            ),
                          if (current != null)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: TextButton(
                                  onPressed: () => _addCurrentTrackToPlaylist(playlist),
                                  child: const Text('افزودن آهنگ در حال پخش'),
                                ),
                              ),
                            ),
                          if (playlist.id != _favoritesPlaylistId)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: TextButton(
                                  onPressed: () => _deletePlaylist(playlist),
                                  child: const Text('حذف پلی‌لیست'),
                                ),
                              ),
                            ),
                          if (tracks.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(16),
                              child: Text('این پلی‌لیست هنوز خالی است.'),
                            )
                          else
                            ...tracks.map((track) => ListTile(
                                  dense: true,
                                  title: Text(
                                    track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onTap: () {
                                    final trackIndex = _tracks.indexOf(track);
                                    if (trackIndex >= 0) _playTrack(trackIndex);
                                  },
                                  trailing: TextButton(
                                    onPressed: () => _removeFromPlaylist(
                                      playlist,
                                      track.path,
                                    ),
                                    child: const Text('حذف'),
                                  ),
                                )),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _saveLyrics(String path, String value) async {
    _lyrics[path] = value;
    await _store.saveLyrics(_lyrics);
  }

  Future<void> _toggleShuffle() async {
    await _player.setShuffleModeEnabled(!_shuffle);
  }

  Future<void> _cycleRepeat() async {
    final next = switch (_loopMode) {
      LoopMode.off => LoopMode.one,
      LoopMode.one => LoopMode.all,
      LoopMode.all => LoopMode.off,
    };
    await _player.setLoopMode(next);
  }

  Future<void> _seekRelative(int seconds) async {
    final duration = _player.duration ?? Duration.zero;
    final next = _player.position + Duration(seconds: seconds);
    final bounded = next < Duration.zero
        ? Duration.zero
        : next > duration
            ? duration
            : next;
    await _player.seek(bounded);
  }

  Future<void> _showSeekStepMenu(BuildContext buttonContext) async {
    if (!mounted || !buttonContext.mounted) return;
    final renderObject = buttonContext.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;

    final offset = renderObject.localToGlobal(Offset.zero);
    final size = renderObject.size;
    final screenSize = MediaQuery.sizeOf(buttonContext);
    final selected = await showMenu<int>(
      context: buttonContext,
      position: RelativeRect.fromLTRB(
        offset.dx,
        offset.dy,
        screenSize.width - offset.dx - size.width,
        screenSize.height - offset.dy - size.height,
      ),
      initialValue: _seekStepSeconds,
      items: const [
        PopupMenuItem<int>(value: 10, child: Text('۱۰ ثانیه')),
        PopupMenuItem<int>(value: 20, child: Text('۲۰ ثانیه')),
        PopupMenuItem<int>(value: 30, child: Text('۳۰ ثانیه')),
        PopupMenuItem<int>(value: 60, child: Text('۶۰ ثانیه')),
      ],
    );

    if (selected == null || !mounted ||
        !const [10, 20, 30, 60].contains(selected)) {
      return;
    }

    setState(() => _seekStepSeconds = selected);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_seekStepPreferenceKey, selected);
  }

  Widget _buildSeekStepButton({
    required bool forward,
    required bool enabled,
    required ColorScheme colors,
  }) {
    final icon = forward
        ? Icons.fast_forward_rounded
        : Icons.fast_rewind_rounded;
    final tooltip =
        '$_seekStepSeconds ثانیه ${forward ? 'جلو' : 'عقب'}؛ برای تغییر گام ۲ ثانیه نگه‌دار';

    if (!enabled) {
      return IconButton(
        tooltip: tooltip,
        onPressed: null,
        icon: Icon(icon, size: 27),
      );
    }

    return Builder(
      builder: (buttonContext) => Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTapDown: (_) {
              _seekHoldTimer?.cancel();
              _seekHoldTriggered = false;
              _seekHoldTimer = Timer(const Duration(seconds: 2), () {
                if (!mounted || !buttonContext.mounted) return;
                _seekHoldTriggered = true;
                unawaited(_showSeekStepMenu(buttonContext));
              });
            },
            onTapUp: (_) => _seekHoldTimer?.cancel(),
            onTapCancel: () => _seekHoldTimer?.cancel(),
            onTap: () {
              _seekHoldTimer?.cancel();
              if (_seekHoldTriggered) {
                _seekHoldTriggered = false;
                return;
              }
              unawaited(
                _seekRelative(forward ? _seekStepSeconds : -_seekStepSeconds),
              );
            },
            child: SizedBox(
              width: 48,
              height: 48,
              child: Icon(
                icon,
                size: 27,
                color: colors.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<Duration?> _loadLibraryTrackDuration(String path) async {
    final probe = AudioPlayer();
    try {
      final uri = Uri.parse(path);
      if (uri.scheme == 'content') {
        await probe.setAudioSources([AudioSource.uri(uri)]);
      } else {
        await probe.setFilePath(path);
      }
      return probe.duration;
    } catch (_) {
      return null;
    } finally {
      await probe.dispose();
    }
  }

  bool _randomJumpInProgress = false;

  Future<void> _randomJump() async {
    if (_randomJumpInProgress || _tracks.isEmpty) return;
    _randomJumpInProgress = true;
    try {
      final wasPlayingAtStart = _player.playing;
      if (_player.sequence.length != _tracks.length) {
        await _replacePlaylist(autoplay: false);
      }
      if (_player.sequence.length != _tracks.length || _tracks.isEmpty) {
        _showMessage('فهرست پخش آماده نیست؛ دوباره تلاش کن.');
        return;
      }

      // Match the exact folder currently selected in the Library. The empty
      // relative path means files directly inside the selected parent folder,
      // not files in its child folders, just like the Library list itself.
      final selectedFolderUri = _activeLibraryFolderUri;
      final selectedRelativePath = _activeLibraryRelativePath;
      final eligibleIndices = <int>[];
      for (var index = 0; index < _tracks.length; index++) {
        final track = _tracks[index];
        if (selectedFolderUri == null ||
            ((track.folderUri ?? _trackFolderUris[track.path]) ==
                    selectedFolderUri &&
                track.relativeFolderPath == selectedRelativePath)) {
          eligibleIndices.add(index);
        }
      }

      if (eligibleIndices.isEmpty) {
        _showMessage('در پوشهٔ انتخاب‌شده فایل صوتی‌ای وجود ندارد.');
        return;
      }

      final random = Random();
      final currentIndexAtStart = _player.currentIndex ?? _currentIndex;
      final candidates = eligibleIndices
          .where((index) => index != currentIndexAtStart)
          .toList()
        ..shuffle(random);

      int? selectedIndex;
      Duration? selectedDuration;
      for (final index in candidates) {
        final duration = await _libraryTrackDuration(_tracks[index].path);
        final currentIndexNow = _player.currentIndex ?? _currentIndex;
        if (eligibleIndices.length > 1 && index == currentIndexNow) continue;
        if (duration != null && duration.inMilliseconds > 0) {
          selectedIndex = index;
          selectedDuration = duration;
          break;
        }
      }

      // If no other eligible track has valid metadata, use a valid track
      // from the selected folder; never fall back to a track outside it.
      if (selectedIndex == null) {
        final fallbackIndices = <int>[
          if (eligibleIndices.contains(currentIndexAtStart)) currentIndexAtStart,
          ...eligibleIndices.where((index) => index != currentIndexAtStart),
        ];
        for (final index in fallbackIndices) {
          final duration = await _libraryTrackDuration(_tracks[index].path);
          if (duration != null && duration.inMilliseconds > 0) {
            selectedIndex = index;
            selectedDuration = duration;
            break;
          }
        }
      }

      if (selectedIndex == null || selectedDuration == null) {
        _showMessage('مدت‌زمان معتبر برای فایل‌های پوشهٔ انتخاب‌شده پیدا نشد.');
        return;
      }

      final durationMs = selectedDuration.inMilliseconds;
      final latestStartMs =
          durationMs > 1000 ? durationMs - 1000 : durationMs - 1;
      final randomPosition = Duration(
        milliseconds: random.nextInt(latestStartMs + 1),
      );

      // seek(index:) addresses the original sequence index. Shuffle changes
      // playback order, not the index used to address an item in sequence.
      final shouldResumePlayback = wasPlayingAtStart &&
          (_player.playing ||
              _player.processingState == ProcessingState.completed);
      await _player.seek(randomPosition, index: selectedIndex);
      if (shouldResumePlayback) {
        await _player.play();
        await _syncCrossfadePlayback();
      }
    } catch (error) {
      _showMessage('پرش تصادفی انجام نشد: $error');
    } finally {
      _randomJumpInProgress = false;
    }
  }

  Future<Duration?> _libraryTrackDuration(String path) =>
      _libraryDurationFutures.putIfAbsent(
        path,
        () => _loadLibraryTrackDuration(path),
      );

  String _formatDuration(Duration value) {
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60);
    final seconds = value.inSeconds.remainder(60);
    return hours > 0
        ? '${two(hours)}:${two(minutes)}:${two(seconds)}'
        : '${two(minutes)}:${two(seconds)}';
  }

  Future<DateTime?> _chooseScheduleDateTime(String title) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 2),
      helpText: title,
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(minutes: 5))),
      helpText: 'ساعت اجرا',
    );
    if (time == null) return null;
    final scheduled = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!scheduled.isAfter(DateTime.now())) {
      _showMessage('زمان انتخاب‌شده باید در آینده باشد.');
      return null;
    }
    return scheduled;
  }

  Future<void> _scheduleStartDialog() async {
    if (_tracks.isEmpty) {
      _showMessage('ابتدا یک فایل صوتی به کتابخانه اضافه کن.');
      return;
    }
    String selectedPath = _currentTrack?.path ?? _tracks.first.path;
    final path = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('شروع خودکار پخش'),
          content: DropdownButtonFormField<String>(
            initialValue: selectedPath,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'فایل صوتی'),
            items: _tracks.map((track) => DropdownMenuItem<String>(
              value: track.path,
              child: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            )).toList(),
            onChanged: (value) {
              if (value != null) setDialogState(() => selectedPath = value);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, selectedPath),
              child: const Text('انتخاب زمان'),
            ),
          ],
        ),
      ),
    );
    if (path == null || !mounted) return;
    final at = await _chooseScheduleDateTime('تاریخ شروع پخش');
    if (at == null) return;
    final track = _tracks.firstWhere((item) => item.path == path);
    try {
      await ScheduledPlaybackService.scheduleStart(path: track.path, title: track.title, at: at);
      _showMessage('شروع پخش «${track.title}» برای ${_formatScheduleDateTime(at)} تنظیم شد.');
    } catch (error) {
      _showMessage('تنظیم شروع خودکار ناموفق بود: $error');
    }
  }

  Future<void> _scheduleStopDialog() async {
    final at = await _chooseScheduleDateTime('تاریخ توقف پخش');
    if (at == null) return;
    try {
      await ScheduledPlaybackService.scheduleStop(at: at);
      _showMessage('توقف پخش برای ${_formatScheduleDateTime(at)} تنظیم شد.');
    } catch (error) {
      _showMessage('تنظیم توقف خودکار ناموفق بود: $error');
    }
  }

  String _formatScheduleDateTime(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(value.year % 100)}/${two(value.month)}/${two(value.day)} - ${two(value.hour)}:${two(value.minute)}';
  }

  Future<void> _cancelScheduledStart() async {
    try {
      await ScheduledPlaybackService.cancelStart();
      _showMessage('شروع خودکار لغو شد.');
    } catch (error) {
      _showMessage('لغو زمان شروع ناموفق بود: $error');
    }
  }

  Future<void> _cancelScheduledStop() async {
    try {
      await ScheduledPlaybackService.cancelStop();
      _showMessage('توقف خودکار لغو شد.');
    } catch (error) {
      _showMessage('لغو زمان توقف ناموفق بود: $error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _messageTimer?.cancel();
    final generation = ++_messageGeneration;
    messenger
      ..hideCurrentMaterialBanner()
      ..showMaterialBanner(
        MaterialBanner(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
          leading: const Icon(Icons.info_outline_rounded),
          content: Dismissible(
            key: ValueKey('app-message-$generation'),
            direction: DismissDirection.horizontal,
            onDismissed: (_) {
              _messageTimer?.cancel();
              messenger.hideCurrentMaterialBanner();
            },
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(message),
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'بستن پیام',
              visualDensity: VisualDensity.compact,
              onPressed: () {
                _messageTimer?.cancel();
                messenger.hideCurrentMaterialBanner();
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      );
    _messageTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || generation != _messageGeneration) return;
      messenger.hideCurrentMaterialBanner();
    });
  }

  @override
  void dispose() {
    _lyricsHoldTimer?.cancel();
    _themeHoldTimer?.cancel();
    _seekHoldTimer?.cancel();
    _messageTimer?.cancel();
    _fullTrackBookmarkHoldTimer?.cancel();
    unawaited(MainPlayerNotificationService.hide());
    _lyricsMarqueeController.dispose();
    _smartTopicMarqueeController.dispose();
    _tabController.dispose();
    _player.dispose();
    unawaited(_smartPlayer.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
        body: Stack(
          children: [
            Column(
              children: [
                _buildPlayerToolbar(colors),
                _buildLyricsMarqueeBar(colors),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildLyricsTab(colors),
                      _buildBookmarksTab(colors),
                      _buildPlaylistsTab(colors),
                      _buildLibraryTab(colors),
                      _buildSmartTab(colors),
                      const RadioScreen(),
                    ],
                  ),
                ),
                _buildBottomNavigation(colors),
                _buildPlayerPanel(colors),
              ],
            ),
            if (_showFloatingMixerPanel)
              Positioned(
                left: 12,
                right: 12,
                bottom: 104,
                child: _buildFloatingMixerPanel(colors),
              ),
          ],
        ),
      );
  }


  Widget _buildFloatingMixerPanel(ColorScheme colors) {
    Widget volumeSlider({
      required String title,
      required IconData icon,
      required double value,
      required ValueChanged<double> onChanged,
      required ValueChanged<double> onChangeEnd,
    }) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
            Text('${(value * 100).round()}٪'),
          ]),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Slider(
              value: value.clamp(0.0, 1.0).toDouble(),
              min: 0,
              max: 1,
              divisions: 100,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ],
      );
    }

    Widget progressSlider({
      required String title,
      required IconData icon,
      required AudioPlayer player,
    }) {
      return StreamBuilder<Duration>(
        stream: player.positionStream,
        initialData: player.position,
        builder: (context, positionSnapshot) {
          return StreamBuilder<Duration?>(
            stream: player.durationStream,
            initialData: player.duration,
            builder: (context, durationSnapshot) {
              final position = positionSnapshot.data ?? Duration.zero;
              final duration = durationSnapshot.data ?? Duration.zero;
              final maxMs = duration.inMilliseconds.toDouble();
              final safeMax = maxMs > 0 ? maxMs : 1.0;
              final value = position.inMilliseconds.toDouble().clamp(0.0, safeMax).toDouble();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(icon, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
                    Text('${_formatDuration(position)} / ${_formatDuration(duration)}', style: const TextStyle(fontSize: 11)),
                  ]),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Slider(
                      value: value,
                      min: 0,
                      max: safeMax,
                      onChanged: maxMs <= 0 ? null : (next) {
                        player.seek(Duration(milliseconds: next.round()));
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      );
    }

    return Material(
      elevation: 12,
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Icon(Icons.tune_rounded, color: colors.primary),
              const SizedBox(width: 8),
              const Expanded(child: Text('کنترل شناور صدا', style: TextStyle(fontWeight: FontWeight.w700))),
              IconButton(
                tooltip: 'بستن پنل',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _showFloatingMixerPanel = false),
                icon: const Icon(Icons.close_rounded),
              ),
            ]),
            volumeSlider(
              title: 'ترکیب صدای پلیر اصلی و هوشمند',
              icon: Icons.compare_arrows_rounded,
              value: _crossfadePosition,
              onChanged: (value) => unawaited(_setCrossfadePosition(value)),
              onChangeEnd: _saveCrossfadePosition,
            ),
            volumeSlider(
              title: 'بلندی صدای خروجی نهایی',
              icon: Icons.volume_up_rounded,
              value: _masterOutputVolume,
              onChanged: (value) => unawaited(_setMasterOutputVolume(value)),
              onChangeEnd: _saveMasterOutputVolume,
            ),
            const Divider(height: 10),
            progressSlider(title: 'پیشرفت پلیر اصلی', icon: Icons.music_note_rounded, player: _player),
            progressSlider(title: 'پیشرفت پلیر هوشمند', icon: Icons.psychology_rounded, player: _smartPlayer),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomNavigation(ColorScheme colors) {
    return Material(
      color: colors.surface,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Row(
          children: [
            Expanded(
              child: TabBar(
                controller: _tabController,
                isScrollable: false,
                labelStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
                unselectedLabelStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 1.0,
                ),
                labelPadding: EdgeInsets.zero,
                indicatorSize: TabBarIndicatorSize.label,
                tabs: const [
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.notes_rounded, size: 26)),
                    ),
                    text: 'متن',
                  ),
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.bookmarks_outlined, size: 26)),
                    ),
                    text: 'نشانک',
                  ),
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.queue_music_rounded, size: 26)),
                    ),
                    text: 'پلی‌لیست',
                  ),
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.library_music_outlined, size: 26)),
                    ),
                    text: 'کتابخانه',
                  ),
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.psychology_rounded, size: 26)),
                    ),
                    text: 'بخش هوشمند',
                  ),
                  Tab(
                    height: 68,
                    iconMargin: EdgeInsets.only(bottom: 3),
                    icon: SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(child: Icon(Icons.radio_rounded, size: 26)),
                    ),
                    text: 'رادیو',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSmartTab(ColorScheme colors) {
    final topics = _availableSmartTopics;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _smartTopicMode,
                isExpanded: true,
                itemHeight: 38,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'انتخاب موضوع',
                  labelStyle: TextStyle(fontSize: 11),
                  border: OutlineInputBorder(),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'manual',
                    child: Text('انتخاب موضوع توسط من', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'random',
                    child: Text('انتخاب موضوع تصادفی', style: TextStyle(fontSize: 12)),
                  ),
                ],
                onChanged: (value) async {
                  if (value == null) return;
                  setState(() => _smartTopicMode = value);
                  await _saveSmartSettings();
                  if (value == 'manual' && topics.isNotEmpty && mounted) {
                    await showDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('انتخاب موضوع'),
                        content: SizedBox(
                          width: 320,
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final topic in topics)
                                ListTile(
                                  title: Text(topic),
                                  trailing: _selectedSmartTopic == topic
                                      ? const Icon(Icons.check_rounded)
                                      : null,
                                  onTap: () async {
                                    setState(() => _selectedSmartTopic = topic);
                                    await _saveSmartSettings();
                                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _smartOrderMode,
                isExpanded: true,
                itemHeight: 38,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'ترتیب پخش نشانک‌ها',
                  labelStyle: TextStyle(fontSize: 11),
                  border: OutlineInputBorder(),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'sequential',
                    child: Text('به ترتیب ثبت', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'random',
                    child: Text('به‌صورت تصادفی', style: TextStyle(fontSize: 12)),
                  ),
                ],
                onChanged: (value) async {
                  if (value == null) return;
                  setState(() => _smartOrderMode = value);
                  await _saveSmartSettings();
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          textDirection: TextDirection.rtl,
          children: [
            const Text(
              'موضوع در حال پخش:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final topicText = _activeSmartTopic ?? '—';
                  final textPainter = TextPainter(
                    text: TextSpan(
                      text: topicText,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    textDirection: Directionality.of(context),
                    maxLines: 1,
                  )..layout();
                  final textWidth = textPainter.width;
                  final viewportWidth = constraints.maxWidth;
                  if (textWidth <= viewportWidth) {
                    return Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        topicText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    );
                  }
                  return ClipRect(
                    child: SizedBox(
                      height: 22,
                      child: AnimatedBuilder(
                        animation: _smartTopicMarqueeController,
                        builder: (context, child) {
                          final travel = viewportWidth + textWidth;
                          final offset = viewportWidth -
                              (_smartTopicMarqueeController.value * travel);
                          return Transform.translate(
                            offset: Offset(offset, 0),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: child,
                            ),
                          );
                        },
                        child: SizedBox(
                          width: textWidth,
                          child: Text(
                            topicText,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'مورد قبلی هوشمند',
                onPressed: !_smartQueueReady ||
                        (_smartPlayer.currentIndex ?? 0) <= 0
                    ? null
                    : () => _skipSmartItem(next: false),
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              const SizedBox(width: 4),
              FilledButton.icon(
                onPressed: topics.isEmpty ? null : _toggleSmartPlayback,
                icon: StreamBuilder<bool>(
                  stream: _smartPlayer.playingStream,
                  initialData: _smartPlayer.playing,
                  builder: (context, snapshot) => Icon(
                    snapshot.data == true
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                ),
                label: StreamBuilder<bool>(
                  stream: _smartPlayer.playingStream,
                  initialData: _smartPlayer.playing,
                  builder: (context, snapshot) => Text(
                    snapshot.data == true ? 'مکث' : 'پخش هوشمند',
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                tooltip: 'توقف پخش هوشمند',
                onPressed: _stopSmartPlayback,
                icon: const Icon(Icons.stop_rounded),
              ),
              IconButton(
                tooltip: 'مورد بعدی هوشمند',
                onPressed: !_smartQueueReady ||
                        (_smartPlayer.currentIndex ?? 0) >=
                            _smartQueueBookmarks.length - 1
                    ? null
                    : () => _skipSmartItem(next: true),
                icon: const Icon(Icons.skip_next_rounded),
              ),
              IconButton(
                tooltip: 'نمایش یا پنهان‌کردن پیشرفت پلیر',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(
                  () => _showSmartSeekSlider = !_showSmartSeekSlider,
                ),
                icon: Icon(
                  Icons.linear_scale_rounded,
                  color: _showSmartSeekSlider ? colors.primary : null,
                ),
              ),
              IconButton(
                tooltip: 'تنظیم صدای پلیر هوشمند',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(
                  () => _showSmartVolumeSlider = !_showSmartVolumeSlider,
                ),
                icon: Icon(
                  _smartVolume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: _showSmartVolumeSlider ? colors.primary : null,
                ),
              ),
              IconButton(
                tooltip: 'ترکیب صدای پلیرها و کنترل چهاراسلایدری',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(
                  () => _showFloatingMixerPanel = !_showFloatingMixerPanel,
                ),
                icon: Icon(
                  Icons.tune_rounded,
                  color: _showFloatingMixerPanel ? colors.primary : null,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        if (_showSmartVolumeSlider)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 8, end: 8, top: 2),
            child: Row(
              children: [
                const Icon(Icons.volume_down_rounded, size: 18),
                Expanded(
                  child: Slider(
                    value: _smartVolume,
                    min: 0,
                    max: 1,
                    divisions: 100,
                    label: '${(_smartVolume * 100).round()}٪',
                    onChanged: (value) {
                      setState(() => _smartVolume = value);
                      unawaited(_applySmartEffectiveVolume());
                    },
                    onChangeEnd: (value) async {
                      await _setSmartPlayerVolume(value);
                      if (mounted) setState(() => _showSmartVolumeSlider = false);
                    },
                  ),
                ),
                SizedBox(
                  width: 38,
                  child: Text(
                    '${(_smartVolume * 100).round()}٪',
                    textAlign: TextAlign.end,
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        if (_showSmartSeekSlider)
          StreamBuilder<Duration>(
          stream: _smartPlayer.positionStream,
          initialData: Duration.zero,
          builder: (context, positionSnapshot) {
            return StreamBuilder<Duration?>(
              stream: _smartPlayer.durationStream,
              builder: (context, durationSnapshot) {
                final position = positionSnapshot.data ?? Duration.zero;
                final duration = durationSnapshot.data ?? Duration.zero;
                final max = duration.inMilliseconds.toDouble();
                final currentMs = _isSmartSeeking
                    ? _smartSeekPreviewMs
                    : position.inMilliseconds.toDouble();
                final safeMax = max > 0 ? max : 1.0;
                final sliderValue = currentMs.clamp(0.0, safeMax).toDouble();
                final displayPosition = Duration(
                  milliseconds: sliderValue.round(),
                );
                return Column(
                  children: [
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Slider(
                        value: sliderValue,
                        min: 0,
                        max: safeMax,
                        onChanged: max <= 0
                            ? null
                            : (value) {
                                setState(() {
                                  _isSmartSeeking = true;
                                  _smartSeekPreviewMs = value;
                                });
                              },
                        onChangeEnd: max <= 0
                            ? null
                            : (value) async {
                                await _smartPlayer.seek(
                                  Duration(milliseconds: value.round()),
                                );
                                if (mounted) {
                                  setState(() => _isSmartSeeking = false);
                                }
                              },
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_formatDuration(displayPosition)),
                        Text(_formatDuration(duration)),
                      ],
                    ),
                  ],
                );
              },
            );
          },
        ),
        const SizedBox(height: 8),
        if (_smartQueueBookmarks.isNotEmpty)
          StreamBuilder<int?>(
            stream: _smartPlayer.currentIndexStream,
            initialData: _smartPlayer.currentIndex,
            builder: (context, snapshot) {
              final activeIndex = snapshot.data ?? -1;
              return Container(
                constraints: const BoxConstraints(maxHeight: 240),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  itemCount: _smartQueueBookmarks.length,
                  itemBuilder: (context, index) {
                    final bookmark = _smartQueueBookmarks[index];
                    final isActive = index == activeIndex;
                    final endMs = bookmark.endPositionMs ?? bookmark.positionMs;
                    final duration = Duration(
                      milliseconds: (endMs - bookmark.positionMs).clamp(0, 1 << 31).toInt(),
                    );
                    return Container(
                      constraints: const BoxConstraints(minHeight: 42),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      color: isActive
                          ? colors.primary.withValues(alpha: 0.10)
                          : null,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 48,
                            child: Text(
                              bookmark.isFullTrack ? 'کل فایل' : _formatDuration(duration),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isActive ? colors.primary : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            isActive ? Icons.graphic_eq_rounded : Icons.bookmark_outline_rounded,
                            size: 17,
                            color: isActive ? colors.primary : colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  bookmark.audioTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  bookmark.topic,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isActive ? colors.primary : colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isActive)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(start: 6),
                              child: Text(
                                'در حال پخش',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: colors.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              );
            },
          )
        else if (topics.isEmpty)
          const ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.info_outline_rounded, size: 20),
            title: Text('هنوز موضوعی ثبت نشده است.', style: TextStyle(fontSize: 13)),
            subtitle: Text(
              'در نوار پخش، با دکمه نشانک موضوعی ابتدا و انتهای هر موضوع را ثبت کن.',
              style: TextStyle(fontSize: 11),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'برای نمایش فهرست، پخش یک موضوع را شروع کن.',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),

      ],
    );
  }

  void _onThemeButtonDown(PointerDownEvent event) {
    _themeLongPressTriggered = false;
    _themeHoldTimer?.cancel();
    _themeHoldTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _themeLongPressTriggered = true;
      _showPresetThemePicker();
    });
  }

  void _onThemeButtonUp(PointerUpEvent event) {
    final wasLongPress = _themeLongPressTriggered;
    final wasShortPress = _themeHoldTimer?.isActive ?? false;
    _themeHoldTimer?.cancel();
    _themeHoldTimer = null;
    _themeLongPressTriggered = false;
    if (!wasLongPress && wasShortPress) widget.onToggleTheme();
  }

  void _onThemeButtonCancel(PointerCancelEvent event) {
    _themeHoldTimer?.cancel();
    _themeHoldTimer = null;
    _themeLongPressTriggered = false;
  }

  Future<void> _showPresetThemePicker() async {
    const themes = <({String id, String name, Color color, String description})>[
      (id: 'teal', name: 'فیروزه‌ای', color: Color(0xFF16A6A0), description: 'تم پیش‌فرض فعلی'),
      (id: 'blue', name: 'آبی اقیانوسی', color: Color(0xFF2878D0), description: 'آرام و خنک'),
      (id: 'purple', name: 'بنفش', color: Color(0xFF8764D8), description: 'بنفش مدرن'),
      (id: 'green', name: 'سبز جنگلی', color: Color(0xFF39865A), description: 'طبیعی و ملایم'),
      (id: 'amber', name: 'کهربایی', color: Color(0xFFD28A22), description: 'گرم و پرانرژی'),
      (id: 'rose', name: 'رز', color: Color(0xFFC65D78), description: 'صورتی متمایل به رز'),
      (id: 'slate', name: 'خاکستری', color: Color(0xFF718096), description: 'خنثی و مینیمال'),
    ];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('انتخاب تم برنامه'),
        content: SizedBox(
          width: 360,
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  'حالت فعلی: ${widget.isDark ? 'شب' : 'روز'}',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
              ),
              for (final theme in themes)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 15,
                    backgroundColor: theme.color,
                  ),
                  title: Text(theme.name),
                  subtitle: Text(theme.description),
                  trailing: widget.themeId == theme.id
                      ? const Icon(Icons.check_circle_rounded)
                      : null,
                  onTap: () {
                    widget.onSelectTheme(theme.id);
                    Navigator.pop(dialogContext);
                  },
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('بستن'),
          ),
        ],
      ),
    );
  }

  Future<void> _openColorSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ColorSettingsScreen(
          initialColors: widget.colorOverrides,
          isDark: widget.isDark,
          themeId: widget.themeId,
          onColorsChanged: widget.onColorOverridesChanged,
        ),
      ),
    );
  }

  Future<void> _showSettingsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.settings_rounded),
            SizedBox(width: 10),
            Text('تنظیمات برنامه'),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.save_alt_rounded),
                  title: const Text('تهیه نسخه پشتیبان'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _createBackup();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.settings_backup_restore_rounded),
                  title: const Text('بازیابی نسخه پشتیبان'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _restoreBackup();
                  },
                ),
                const Divider(),
                ListTile(
                  leading: Icon(
                    widget.isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                  ),
                  title: Text(widget.isDark ? 'فعال‌کردن تم روز' : 'فعال‌کردن تم شب'),
                  onTap: widget.onToggleTheme,
                ),
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: const Text('انتخاب رنگ و ظاهر تم'),
                  subtitle: Text('حالت فعلی: ${widget.isDark ? 'شب' : 'روز'}'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _showPresetThemePicker();
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.color_lens_rounded),
                  title: const Text('تنظیمات رنگ'),
                  subtitle: const Text('شخصی‌سازی رنگ اجزای برنامه با اسلایدر'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _openColorSettings();
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.play_circle_outline_rounded),
                  title: const Text('تنظیم شروع خودکار'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _scheduleStartDialog();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.stop_circle_outlined),
                  title: const Text('تنظیم توقف خودکار'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _scheduleStopDialog();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.event_busy_rounded),
                  title: const Text('لغو شروع خودکار'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _cancelScheduledStart();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.timer_off_outlined),
                  title: const Text('لغو توقف خودکار'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _cancelScheduledStop();
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.multiline_chart_rounded),
                  title: const Text('نقشه تغییرات صدا'),
                  onTap: () {
                    Navigator.pop(dialogContext);
                    _openVolumeAutomation();
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('بستن'),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerToolbar(ColorScheme colors) {
    return Material(
      color: colors.surfaceContainerHighest,
      child: SafeArea(
        top: true,
        bottom: false,
        child: SizedBox(
          height: 48,
          width: double.infinity,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: IconButton(
              tooltip: 'تنظیمات برنامه',
              onPressed: _showSettingsDialog,
              icon: const Icon(Icons.settings_rounded, size: 25),
            ),
          ),
        ),
      ),
    );
  }


  Future<void> _showLyricsMarqueeSettings() async {
    var draftSpeed = _lyricsMarqueeSpeed;
    final selected = await showDialog<double>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: const Text('سرعت حرکت متن آهنگ'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${draftSpeed.toStringAsFixed(1)} برابر'),
              Slider(
                value: draftSpeed,
                min: 0.1,
                max: 1.2,
                divisions: 11,
                label: '${draftSpeed.toStringAsFixed(1)}x',
                onChanged: (value) => updateDialog(() => draftSpeed = value),
              ),
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [Text('آهسته'), Text('سریع')],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, draftSpeed),
              child: const Text('ذخیره'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _lyricsMarqueeSpeed = selected;
      _lyricsMarqueeController.duration = Duration(
        milliseconds: (20000 / selected).round(),
      );
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble('lyrics_marquee_speed_v1', selected);
    if (_player.playing) _lyricsMarqueeController.repeat();
  }

  Widget _buildLyricsMarqueeBar(ColorScheme colors) {
    final track = _currentTrack;
    final rawLyrics = track == null ? '' : (_lyrics[track.path] ?? '').trim();
    final marqueeText = rawLyrics.isEmpty
        ? (track?.title ?? 'متن آهنگ در این نوار نمایش داده می‌شود')
        : rawLyrics.replaceAll(RegExp(r'\s*\n+\s*'), '     •     ');
    return Container(
      height: 42,
      color: colors.surfaceContainerLow,
      padding: const EdgeInsetsDirectional.only(start: 10, end: 4),
      child: Row(
        children: [
          Icon(Icons.lyrics_rounded, size: 18, color: colors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: ClipRect(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final textStyle = Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w500,
                  );
                  final painter = TextPainter(
                    text: TextSpan(text: marqueeText, style: textStyle),
                    textDirection: TextDirection.rtl,
                    maxLines: 1,
                  )..layout();
                  final textWidth = painter.width;
                  final travel = constraints.maxWidth + textWidth + 24;
                  return AnimatedBuilder(
                    animation: _lyricsMarqueeController,
                    builder: (context, child) => Transform.translate(
                      offset: Offset(
                        -textWidth - 24 +
                            (_lyricsMarqueeController.value * travel),
                        0,
                      ),
                      child: child,
                    ),
                    child: SizedBox(
                      width: textWidth + 24,
                      child: Text(
                        marqueeText,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        textDirection: TextDirection.rtl,
                        style: textStyle,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          IconButton(
            tooltip: 'تنظیم سرعت حرکت متن',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            onPressed: _showLyricsMarqueeSettings,
            icon: const Icon(Icons.settings_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryTab(ColorScheme colors) {
    // Flatten every known folder path into a separate selectable row.
    // The root folder and each nested level remain independently selectable.
    final folderRows = <({String uri, String relativePath, String label})>[];
    for (final root in _libraryFolders) {
      final rootUri = root['uri'] ?? '';
      if (rootUri.isEmpty) continue;
      final rootName = root['name'] ?? 'پوشه';
      folderRows.add((uri: rootUri, relativePath: '', label: rootName));
      final nestedPaths = <String>{};
      for (final track in _tracks) {
        final trackRoot = track.folderUri ?? _trackFolderUris[track.path];
        if (trackRoot != rootUri) continue;
        final parts = track.relativeFolderPath
            .split('/')
            .where((part) => part.isNotEmpty)
            .toList();
        var current = '';
        for (final part in parts) {
          current = current.isEmpty ? '$part/' : '$current$part/';
          nestedPaths.add(current);
        }
      }
      final sortedNestedPaths = nestedPaths.toList()..sort();
      for (final relativePath in sortedNestedPaths) {
        final displayPath = relativePath
            .split('/')
            .where((part) => part.isNotEmpty)
            .join(' / ');
        folderRows.add((
          uri: rootUri,
          relativePath: relativePath,
          label: '$rootName / $displayPath',
        ));
      }
    }
    final hasLibraryItems = _libraryFolders.isNotEmpty || _tracks.isNotEmpty;
    final actions = Row(
      children: [
        IconButton.filledTonal(
          tooltip: 'انتخاب فایل صوتی',
          onPressed: _pickAudio,
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.audio_file_rounded, size: 20),
        ),
        const SizedBox(width: 3),
        IconButton.filledTonal(
          tooltip: 'جستجو در کتابخانه',
          onPressed: () => setState(() {
            _librarySearchOpen = !_librarySearchOpen;
            if (!_librarySearchOpen) _librarySearchQuery = '';
          }),
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          padding: EdgeInsets.zero,
          icon: Icon(
            _librarySearchOpen ? Icons.close_rounded : Icons.search_rounded,
            size: 20,
          ),
        ),
        const SizedBox(width: 3),
        IconButton.filledTonal(
          tooltip: 'انتخاب پوشه',
          onPressed: _openFolderManager,
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.create_new_folder_outlined, size: 20),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: _librarySearchOpen
              ? SizedBox(
                  height: 36,
                  child: TextField(
                    autofocus: true,
                    textAlignVertical: TextAlignVertical.center,
                    decoration: const InputDecoration(
                      hintText: 'جستجوی آهنگ...',
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onChanged: (value) => setState(
                      () => _librarySearchQuery = value.trim(),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: ChoiceChip(
                    label: const Text('همه'),
                    selected: _activeLibraryFolderUri == null,
                    onSelected: (_) => setState(() {
                       _activeLibraryFolderUri = null;
                       _activeLibraryRelativePath = '';
                     }),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                for (final folder in folderRows)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      avatar: const Icon(Icons.folder_rounded, size: 16),
                      label: Text(folder.label),
                      selected: _activeLibraryFolderUri == folder.uri &&
                          _activeLibraryRelativePath == folder.relativePath,
                      onSelected: (_) => setState(() {
                        _activeLibraryFolderUri = folder.uri;
                        _activeLibraryRelativePath = folder.relativePath;
                      }),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );

    if (!hasLibraryItems) {
      return Center(child: actions);
    }

    final query = _librarySearchQuery.toLowerCase();
    final folderTracks = _activeLibraryFolderUri == null
        ? _tracks
        : _tracks.where((track) =>
            (track.folderUri ?? _trackFolderUris[track.path]) ==
                _activeLibraryFolderUri).toList();
    final visibleTracks = folderTracks.where((track) =>
        track.relativeFolderPath == _activeLibraryRelativePath &&
        (query.isEmpty ||
            track.title.toLowerCase().contains(query) ||
            track.path.toLowerCase().contains(query))).toList();
    final childFolders = <String>{};
    if (_activeLibraryFolderUri == null) {
      childFolders.addAll(_libraryFolders.map((folder) => folder['uri'] ?? ''));
      childFolders.remove('');
    } else {
      for (final track in folderTracks) {
        final relative = track.relativeFolderPath;
        if (!relative.startsWith(_activeLibraryRelativePath) ||
            relative == _activeLibraryRelativePath) { continue; }
        final remainder = relative.substring(_activeLibraryRelativePath.length);
        final segment = remainder.split('/').first;
        if (segment.isNotEmpty &&
            (query.isEmpty || segment.toLowerCase().contains(query))) {
          childFolders.add(segment);
        }
      }
    }
    final visibleChildFolders = childFolders.toList()..sort();
    final itemCount = visibleChildFolders.length + visibleTracks.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: actions,
        ),
        if (_activeLibraryFolderUri != null &&
            _activeLibraryRelativePath.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'بازگشت به پوشه قبلی',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    final parts = _activeLibraryRelativePath
                        .split('/')
                        .where((part) => part.isNotEmpty)
                        .toList();
                    if (parts.isNotEmpty) parts.removeLast();
                    _activeLibraryRelativePath =
                        parts.isEmpty ? '' : '${parts.join('/')}/';
                  }),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text(
                    '${_libraryFolders.firstWhere(
                      (folder) => folder['uri'] == _activeLibraryFolderUri,
                      orElse: () => {'name': 'پوشه'},
                    )['name']} / ${_activeLibraryRelativePath.replaceAll('/', ' / ')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: itemCount == 0
              ? Center(
                  child: Text(
                    query.isNotEmpty
                        ? 'آهنگی با این عبارت در این محدوده پیدا نشد.'
                        : _activeLibraryFolderUri != null
                            ? 'این پوشه آهنگ ثبت‌شده‌ای ندارد.'
                            : 'فایلی در کتابخانه وجود ندارد.',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                )
              : ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            itemCount: itemCount,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              color: colors.outlineVariant.withValues(alpha: 0.55),
            ),
            itemBuilder: (context, index) {
              if (index < visibleChildFolders.length) {
                final folderName = visibleChildFolders[index];
                if (_activeLibraryFolderUri == null) {
                  final folder = _libraryFolders.firstWhere(
                    (item) => item['uri'] == folderName,
                    orElse: () => {'uri': folderName, 'name': 'پوشه'},
                  );
                  return ListTile(
                    leading: const Icon(Icons.folder_rounded),
                    title: Text(folder['name'] ?? 'پوشه'),
                    trailing: const Icon(Icons.chevron_left_rounded),
                    onTap: () => setState(() {
                      _activeLibraryFolderUri = folderName;
                      _activeLibraryRelativePath = '';
                    }),
                  );
                }
                return ListTile(
                  leading: const Icon(Icons.folder_rounded),
                  title: Text(folderName),
                  trailing: const Icon(Icons.chevron_left_rounded),
                  onTap: () => setState(() {
                    _activeLibraryRelativePath =
                        '$_activeLibraryRelativePath$folderName/';
                  }),
                );
              }
              final track = visibleTracks[index - visibleChildFolders.length];
              final trackIndex = _tracks.indexOf(track);
              final isCurrent = _currentIndex == trackIndex;
              return ListTile(
                dense: false,
                visualDensity: const VisualDensity(vertical: -1),
                minVerticalPadding: 4,
                minTileHeight: 48,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                tileColor: isCurrent
                    ? colors.primary.withValues(alpha: 0.10)
                    : null,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: _MarqueeText(
                        text: track.title,
                        style: const TextStyle(fontSize: 14),
                        gap: 28,
                      ),
                    ),
                    const SizedBox(width: 8),
                    FutureBuilder<Duration?>(
                      future: _libraryTrackDuration(track.path),
                      builder: (context, snapshot) {
                        final duration = snapshot.data;
                        return Text(
                          duration == null ? '--:--' : _formatDuration(duration),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        );
                      },
                    ),
                  ],
                ),
                onTap: () => _playTrack(trackIndex),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_expandedLibraryActionsPath == track.path) ...[
                      TextButton.icon(
                        onPressed: () {
                          setState(() => _expandedLibraryActionsPath = null);
                          _renameTrack(trackIndex);
                        },
                        icon: const Icon(Icons.drive_file_rename_outline_rounded, size: 18),
                        label: const Text('ویرایش'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          setState(() => _expandedLibraryActionsPath = null);
                          _confirmRemoveTrack(trackIndex);
                        },
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('حذف'),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.error,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                      ),
                    ],
                    IconButton(
                      tooltip: 'گزینه‌های فایل',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        _expandedLibraryActionsPath =
                            _expandedLibraryActionsPath == track.path
                                ? null
                                : track.path;
                      }),
                      icon: const Icon(Icons.more_vert_rounded),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _onLyricsPointerDown(PointerDownEvent event) {
    _lyricsHoldTimer?.cancel();
    _lyricsHoldTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _lyricsEditing = true);
    });
  }

  void _onLyricsPointerEnd(PointerEvent event) {
    _lyricsHoldTimer?.cancel();
  }

  Widget _buildLyricsTab(ColorScheme colors) {
    final track = _currentTrack;
    if (track == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.edit_note, size: 44, color: colors.primary),
              const SizedBox(height: 12),
              const Text(
                'متن صدا ...',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      );
    }
    if (_lyricsEditing) {
      return _LyricsEditor(
        key: ValueKey('edit-${track.path}'),
        track: track,
        initialText: _lyrics[track.path] ?? '',
        onSave: (value) => _saveLyrics(track.path, value),
        onSaveComplete: () {
          if (mounted) setState(() => _lyricsEditing = false);
        },
      );
    }
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: colors.primary, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Expanded(
            child: Listener(
              onPointerDown: _onLyricsPointerDown,
              onPointerUp: _onLyricsPointerEnd,
              onPointerCancel: _onLyricsPointerEnd,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    (_lyrics[track.path] ?? '').trim().isEmpty
                        ? 'متن صدا ...'
                        : _lyrics[track.path]!,
                    textDirection: TextDirection.rtl,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.8),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Spacer(),
              TextButton.icon(
                onPressed: () async {
                  await _store.saveLyrics(_lyrics);
                  _showMessage('متن ویس ذخیره شد.');
                },
                icon: const Icon(Icons.save_outlined),
                label: const Text('ذخیره'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerPanel(ColorScheme colors) {
    final track = _currentTrack;
    return Material(
      color: colors.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.graphic_eq_rounded, color: colors.primary, size: 21),
                        const SizedBox(width: 9),
                        Expanded(
                          child: _MarqueeText(
                            text: track?.title ?? 'فایلی برای پخش انتخاب نشده',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'در حال پخش',
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 7),
                  IconButtonTheme(
                    data: IconButtonThemeData(
                      style: IconButton.styleFrom(
                        minimumSize: const Size(32, 36),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        iconSize: 20,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      mainAxisSize: MainAxisSize.max,
                      children: [
                      IconButton(
                        tooltip: 'ثبت نشانک در زمان فعلی',
                        onPressed: track == null ? null : _addBookmark,
                        icon: const Icon(Icons.bookmark_add_outlined),
                      ),
                      IconButton(
                        tooltip: _isRecording ? 'توقف ضبط و ذخیره فایل' : 'ضبط صدای پلیر',
                        onPressed: track == null || _recordingRequestInProgress
                            ? null
                            : _toggleAudioRecording,
                        color: _isRecording ? colors.error : null,
                        icon: Icon(_isRecording
                            ? Icons.stop_circle_rounded
                            : Icons.fiber_manual_record_rounded),
                      ),
                      Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: track == null
                            ? null
                            : (_) => _startFullTrackBookmarkHold(),
                        onPointerUp: track == null
                            ? null
                            : (_) => _endFullTrackBookmarkHold(),
                        onPointerCancel: (_) => _cancelFullTrackBookmarkHold(),
                        child: IconButton(
                          tooltip: 'لمس کوتاه: نشانک بازه | نگه‌داشتن ۲ ثانیه: نشانک کل فایل',
                          onPressed: null,
                          color: _pendingTopicStartMs == null ? null : colors.primary,
                          icon: Icon(
                            _pendingTopicStartMs == null
                                ? Icons.bookmark_add_rounded
                                : Icons.bookmark_added_rounded,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: _currentTrack == null
                            ? 'علاقه‌مندی‌ها (ابتدا یک فایل پخش کن)'
                            : _currentTrackIsFavorite
                                ? 'حذف از علاقه‌مندی‌ها'
                                : 'افزودن به علاقه‌مندی‌ها',
                        onPressed: _toggleCurrentTrackFavorite,
                        icon: Icon(
                          _currentTrackIsFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          color: _currentTrackIsFavorite
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                      ),
                      IconButton(
                        tooltip: 'پرش تصادفی فایل و زمان',
                        onPressed: track == null || _randomJumpInProgress
                            ? null
                            : _randomJump,
                        icon: const Icon(Icons.casino_outlined),
                      ),
                      IconButton(
                        tooltip: 'پخش هوشمند',
                        onPressed: _toggleSmartPlayback,
                        icon: StreamBuilder<bool>(
                          stream: _smartPlayer.playingStream,
                          initialData: _smartPlayer.playing,
                          builder: (context, snapshot) => Icon(
                            snapshot.data == true
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'تنظیم صدای پلیر',
                        onPressed: _showVolumeSettings,
                        icon: Icon(
                          _volume == 0
                              ? Icons.volume_off_rounded
                              : _volume < 0.5
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded,
                          color: colors.primary,
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () async {
                          await showDialog<void>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('سرعت پخش'),
                              content: SizedBox(
                                width: double.maxFinite,
                                child: SingleChildScrollView(
                                  child: Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: 8,
                                    runSpacing: 10,
                                    children: List<double>.generate(
                                      27,
                                      (index) => 0.70 + (index * 0.05),
                                    ).map((value) {
                                      final selected = (_speed - value).abs() < 0.001;
                                      return ChoiceChip(
                                        label: Text('${value.toStringAsFixed(2)}x'),
                                        selected: selected,
                                        onSelected: (_) async {
                                          setState(() => _speed = value);
                                          await _player.setSpeed(value);
                                          if (dialogContext.mounted) {
                                            Navigator.of(dialogContext).pop();
                                          }
                                        },
                                      );
                                    }).toList(),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
                          child: Text(
                            '${_speed.toStringAsFixed(2)}x',
                            style: TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'نمایش چهار اسلایدر کنترل پلیرها',
                        onPressed: () => setState(
                          () => _showFloatingMixerPanel = !_showFloatingMixerPanel,
                        ),
                        icon: Icon(
                          Icons.tune_rounded,
                          color: _showFloatingMixerPanel ? colors.primary : null,
                        ),
                      ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_showCrossfadePanel)
                TapRegion(
                  groupId: _mixerTapRegionGroup,
                  onTapOutside: (_) {
                    if (_showCrossfadePanel && mounted) {
                      setState(() => _showCrossfadePanel = false);
                    }
                  },
                  child: Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 6, bottom: 8),
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.compare_arrows_rounded, size: 18),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text('ترکیب صدای پلیرها', style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                            Text('${((1 - _crossfadePosition) * 100).round()}٪ / ${(_crossfadePosition * 100).round()}٪'),
                          ],
                        ),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Slider(
                            value: _crossfadePosition,
                            min: 0,
                            max: 1,
                            divisions: 100,
                            label: 'اصلی ${((1 - _crossfadePosition) * 100).round()}٪ | هوشمند ${(_crossfadePosition * 100).round()}٪',
                            onChanged: (value) => unawaited(_setCrossfadePosition(value)),
                            onChangeEnd: (value) => _saveCrossfadePosition(value),
                          ),
                        ),
                        const Divider(height: 12),
                        Row(
                          children: [
                            const Icon(Icons.volume_up_rounded, size: 18),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text('بلندی صدای خروجی نهایی', style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                            Text('${(_masterOutputVolume * 100).round()}٪'),
                          ],
                        ),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Slider(
                            value: _masterOutputVolume,
                            min: 0,
                            max: 1,
                            divisions: 100,
                            label: '${(_masterOutputVolume * 100).round()}٪',
                            onChanged: (value) => unawaited(_setMasterOutputVolume(value)),
                            onChangeEnd: (value) => _saveMasterOutputVolume(value),
                          ),
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Text(
                            'این اسلایدر روی خروجی ترکیب‌شدهٔ هر دو پلیر اعمال می‌شود.',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              StreamBuilder<Duration>(
                stream: _player.positionStream,
                initialData: Duration.zero,
                builder: (context, snapshot) {
                  final position = snapshot.data ?? Duration.zero;
                  final duration = _player.duration ?? Duration.zero;
                  final max = duration.inMilliseconds.toDouble();
                  final value = position.inMilliseconds
                      .toDouble()
                      .clamp(0.0, max > 0 ? max : 1.0)
                      .toDouble();
                  final trackRanges = _bookmarks
                      .where((bookmark) =>
                          bookmark.isTopicRange &&
                          bookmark.audioPath == track?.path &&
                          bookmark.endPositionMs != null &&
                          bookmark.endPositionMs! > bookmark.positionMs)
                      .toList();
                  return Column(
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final usableWidth =
                              (constraints.maxWidth - 32).clamp(0.0, double.infinity).toDouble();
                          return Stack(
                            children: [
                              Slider(
                                value: value,
                                max: max > 0 ? max : 1,
                                onChanged: track == null
                                    ? null
                                    : (next) => _player.seek(
                                          Duration(milliseconds: next.round()),
                                        ),
                              ),
                              if (max > 0)
                                ...trackRanges.expand((bookmark) {
                                  final startFraction =
                                      (bookmark.positionMs / max).clamp(0.0, 1.0).toDouble();
                                  final endFraction =
                                      (bookmark.endPositionMs! / max).clamp(0.0, 1.0).toDouble();
                                  return <Widget>[
                                    PositionedDirectional(
                                      start: 16 + usableWidth * startFraction - 1.5,
                                      top: 16,
                                      child: Container(
                                        width: 3,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: colors.tertiary,
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                    PositionedDirectional(
                                      start: 16 + usableWidth * endFraction - 1.5,
                                      top: 16,
                                      child: Container(
                                        width: 3,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: colors.primary,
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                  ];
                                }),
                            ],
                          );
                        },
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(_formatDuration(position),
                              style: Theme.of(context).textTheme.labelSmall),
                          Text(_formatDuration(duration),
                              style: Theme.of(context).textTheme.labelSmall),
                        ],
                      ),
                    ],
                  );
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: 'پخش تصادفی',
                    onPressed: track == null ? null : _toggleShuffle,
                    color: _shuffle ? colors.primary : colors.onSurfaceVariant,
                    icon: const Icon(Icons.shuffle, size: 27),
                  ),
                  _buildSeekStepButton(
                    forward: false,
                    enabled: track != null,
                    colors: colors,
                  ),
                  IconButton(
                    tooltip: 'قبلی',
                    onPressed: track == null
                        ? null
                        : () async {
                            if (_player.position > const Duration(seconds: 3)) {
                              await _player.seek(Duration.zero);
                            } else {
                              await _player.seekToPrevious();
                            }
                          },
                    icon: const Icon(Icons.skip_previous_rounded, size: 32),
                  ),
                  StreamBuilder<PlayerState>(
                    stream: _player.playerStateStream,
                    builder: (context, snapshot) {
                      final playing = snapshot.data?.playing ?? false;
                      final processing = snapshot.data?.processingState;
                      final busy = processing == ProcessingState.loading ||
                          processing == ProcessingState.buffering;
                      return SizedBox(
                        width: 60,
                        height: 60,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            shape: const CircleBorder(),
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: track == null
                              ? null
                              : _toggleMainPlayback,
                          child: busy
                              ? const SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Icon(
                                  playing ? Icons.pause : Icons.play_arrow,
                                  size: 34,
                                ),
                        ),
                      );
                    },
                  ),
                  IconButton(
                    tooltip: 'بعدی',
                    onPressed: track == null ? null : _player.seekToNext,
                    icon: const Icon(Icons.skip_next_rounded, size: 32),
                  ),
                  _buildSeekStepButton(
                    forward: true,
                    enabled: track != null,
                    colors: colors,
                  ),
                  IconButton(
                    tooltip: 'حالت تکرار',
                    onPressed: track == null ? null : _cycleRepeat,
                    color: _loopMode == LoopMode.off
                        ? colors.onSurfaceVariant
                        : colors.primary,
                    icon: Icon(
                      _loopMode == LoopMode.one
                          ? Icons.repeat_one
                          : Icons.repeat,
                      size: 27,
                    ),
                  ),
                ],
              ),
              Text(
                _loopMode == LoopMode.one
                    ? 'تکرار همین آهنگ'
                    : _loopMode == LoopMode.all
                        ? 'تکرار فهرست'
                        : 'بدون تکرار',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricsEditor extends StatefulWidget {
  const _LyricsEditor({
    super.key,
    required this.track,
    required this.initialText,
    required this.onSave,
    required this.onSaveComplete,
  });

  final AudioTrack track;
  final String initialText;
  final Future<void> Function(String value) onSave;
  final VoidCallback onSaveComplete;

  @override
  State<_LyricsEditor> createState() => _LyricsEditorState();
}

class _LyricsEditorState extends State<_LyricsEditor> {
  late final TextEditingController _controller;
  late final TextEditingController _searchController;
  final FocusNode _lyricsFocusNode = FocusNode();
  Timer? _saveTimer;
  bool _saving = false;
  bool _saved = true;
  bool _hasSearched = false;
  List<int> _matches = [];
  int _activeMatch = -1;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    _searchController = TextEditingController();
  }

  void _scheduleSave(String value) {
    _saveTimer?.cancel();
    setState(() {
      _saved = false;
      _saving = false;
    });
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_save(value));
    });
    if (_matches.isNotEmpty) {
      setState(() {
        _matches = [];
        _activeMatch = -1;
        _hasSearched = false;
      });
    }
  }

  void _findMatches({bool preservePosition = false}) {
    final query = _searchController.text;
    final text = _controller.text;
    _hasSearched = true;
    if (query.isEmpty || text.isEmpty) {
      setState(() {
        _matches = [];
        _activeMatch = -1;
      });
      return;
    }

    final source = text.toLowerCase();
    final needle = query.toLowerCase();
    final found = <int>[];
    var offset = 0;
    while (offset <= source.length - needle.length) {
      final index = source.indexOf(needle, offset);
      if (index < 0) break;
      found.add(index);
      offset = index + needle.length;
    }

    final previousStart = preservePosition && _activeMatch >= 0 &&
            _activeMatch < _matches.length
        ? _matches[_activeMatch]
        : -1;
    var nextActive = found.isEmpty ? -1 : 0;
    if (previousStart >= 0 && found.isNotEmpty) {
      final sameIndex = found.indexOf(previousStart);
      if (sameIndex >= 0) nextActive = sameIndex;
    }
    setState(() {
      _matches = found;
      _activeMatch = nextActive;
    });
    if (found.isNotEmpty) _selectMatch(nextActive);
  }

  void _selectMatch(int index) {
    if (index < 0 || index >= _matches.length) return;
    final start = _matches[index];
    final end = start + _searchController.text.length;
    _lyricsFocusNode.requestFocus();
    _controller.selection = TextSelection(baseOffset: start, extentOffset: end);
    setState(() => _activeMatch = index);
  }

  void _moveMatch(int step) {
    if (_matches.isEmpty) return;
    final next = (_activeMatch + step + _matches.length) % _matches.length;
    _selectMatch(next);
  }

  Future<void> _save(String value) async {
    if (!mounted) return;
    setState(() => _saving = true);
    await widget.onSave(value);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = true;
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (!_saved) {
      unawaited(widget.onSave(_controller.text));
    }
    _controller.dispose();
    _searchController.dispose();
    _lyricsFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasMatches = _matches.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'متن ویس',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 5),
          Text(
            widget.track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.primary, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  textDirection: TextDirection.rtl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _findMatches(),
                  onChanged: (_) {
                    setState(() {
                      _matches = [];
                      _activeMatch = -1;
                      _hasSearched = false;
                    });
                  },
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                    hintText: 'جست‌وجو در متن همین ویس...',
                    hintStyle: const TextStyle(fontSize: 12),
                    prefixIcon: const Icon(Icons.search, size: 17),
                    prefixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    border: const OutlineInputBorder(),
                    suffixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    suffixIcon: IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                      tooltip: 'جست‌وجو',
                      onPressed: _findMatches,
                      icon: const Icon(Icons.search_rounded, size: 17),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                style: IconButton.styleFrom(minimumSize: const Size(32, 32), maximumSize: const Size(32, 32), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                tooltip: 'نتیجه قبلی',
                onPressed: hasMatches ? () => _moveMatch(-1) : null,
                icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
              ),
              const SizedBox(width: 3),
              IconButton.filledTonal(
                style: IconButton.styleFrom(minimumSize: const Size(32, 32), maximumSize: const Size(32, 32), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                tooltip: 'نتیجه بعدی',
                onPressed: hasMatches ? () => _moveMatch(1) : null,
                icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              _searchController.text.isEmpty
                  ? 'جست‌وجو فقط در متن فایل انتخاب‌شده انجام می‌شود.'
                  : hasMatches
                      ? 'نتیجه ${_activeMatch + 1} از ${_matches.length}'
                      : _hasSearched
                          ? 'کلمه‌ای با این عبارت پیدا نشد.'
                          : 'برای شروع، دکمه جست‌وجو را بزن.',
              style: TextStyle(
                fontSize: 11,
                color: hasMatches ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: _controller,
              focusNode: _lyricsFocusNode,
              expands: true,
              minLines: null,
              maxLines: null,
              textAlignVertical: TextAlignVertical.top,
              textDirection: TextDirection.rtl,
              onChanged: _scheduleSave,
              style: const TextStyle(fontSize: 14),
              decoration: const InputDecoration(
                hintText: 'متن این ویس را اینجا بنویس...',
                contentPadding: EdgeInsets.all(16),
                alignLabelWithHint: true,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                _saving
                    ? Icons.sync
                    : _saved
                        ? Icons.check_circle_outline
                        : Icons.edit_note,
                size: 18,
                color: _saved ? colors.primary : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 7),
              Text(
                _saving
                    ? 'در حال ذخیره...'
                    : _saved
                        ? 'متن ذخیره شده است'
                        : 'ذخیره خودکار فعال است',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _saving
                    ? null
                    : () async {
                        _saveTimer?.cancel();
                        await _save(_controller.text);
                        if (mounted) widget.onSaveComplete();
                      },
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('ذخیره', style: TextStyle(fontSize: 13)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}


class _MarqueeText extends StatefulWidget {
  const _MarqueeText({
    required this.text,
    required this.style,
    this.gap = 36,
  });

  final String text;
  final TextStyle style;
  final double gap;

  @override
  State<_MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<_MarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
  }

  @override
  void didUpdateWidget(covariant _MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.style != widget.style) {
      _controller.stop();
      _controller.value = 0;
      _started = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          textDirection: TextDirection.rtl,
          maxLines: 1,
        )..layout();
        final textWidth = painter.width;
        final availableWidth = constraints.maxWidth;

        if (textWidth <= availableWidth || availableWidth <= 0) {
          return Align(
            alignment: Alignment.centerRight,
            child: Text(
              widget.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.rtl,
              style: widget.style,
            ),
          );
        }

        final distance = textWidth + widget.gap;
        if (!_started) {
          _started = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final milliseconds =
                (distance / 32 * 1000).round().clamp(1800, 20000).toInt();
            _controller.duration = Duration(milliseconds: milliseconds);
            _controller.repeat();
          });
        }

        return ClipRect(
          child: SizedBox(
            height: painter.height,
            width: availableWidth,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Transform.translate(
                offset: Offset(-distance * _controller.value, 0),
                child: child,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.text,
                    maxLines: 1,
                    softWrap: false,
                    textDirection: TextDirection.rtl,
                    style: widget.style,
                  ),
                  SizedBox(width: widget.gap),
                  Text(
                    widget.text,
                    maxLines: 1,
                    softWrap: false,
                    textDirection: TextDirection.rtl,
                    style: widget.style,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
