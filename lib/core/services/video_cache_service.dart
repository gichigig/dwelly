import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import 'api_service.dart';
import 'dwelly_media_cache_manager.dart';

/// Manages video controller lifecycle, concurrency, and caching for fast playback.
class VideoCacheService {
  VideoCacheService._();

  static final Set<String> _inFlightDownloads = {};

  // ── Concurrency limiter: max 2 simultaneous background downloads ──
  static const int _maxConcurrentDownloads = 2;
  static int _activeDownloads = 0;
  static final List<Completer<void>> _downloadQueue = [];

  static Future<void> _acquireDownloadSlot() async {
    if (_activeDownloads < _maxConcurrentDownloads) {
      _activeDownloads++;
      return;
    }
    final completer = Completer<void>();
    _downloadQueue.add(completer);
    return completer.future;
  }

  static void _releaseDownloadSlot() {
    if (_downloadQueue.isNotEmpty) {
      _downloadQueue.removeAt(0).complete();
    } else {
      _activeDownloads--;
    }
  }

  // ── Active player manager: only keep a limited number alive ──
  static const int _maxActivePlayers = 3;
  static final List<_TrackedController> _activePlayers = [];

  /// Register a controller so the manager can evict old ones when limit is exceeded.
  static void _trackController(VideoPlayerController controller, String url) {
    // Remove any existing entry for this URL
    _activePlayers.removeWhere((t) => t.url == url);
    _activePlayers.add(_TrackedController(controller: controller, url: url));

    // Evict oldest if over limit
    while (_activePlayers.length > _maxActivePlayers) {
      final evicted = _activePlayers.removeAt(0);
      try {
        evicted.controller.pause();
        evicted.controller.dispose();
      } catch (_) {}
    }
  }

  /// Untrack a controller (call before manual dispose).
  static void untrackController(VideoPlayerController? controller) {
    if (controller == null) return;
    _activePlayers.removeWhere((t) => t.controller == controller);
  }

  /// Pre-cache a video in the background for instant future playback.
  /// Respects the concurrent download limit so visible videos aren't starved.
  static void precacheVideo(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return;
    final resolvedUrl = ApiService.resolveMediaUrl(rawUrl);
    if (resolvedUrl == null ||
        resolvedUrl.isEmpty ||
        _inFlightDownloads.contains(resolvedUrl)) {
      return;
    }

    _inFlightDownloads.add(resolvedUrl);
    unawaited(() async {
      try {
        await _acquireDownloadSlot();
        final fileInfo = await DwellyMediaCacheManager.instance
            .getFileFromCache(resolvedUrl);
        if (fileInfo == null || !fileInfo.file.existsSync()) {
          await DwellyMediaCacheManager.instance.downloadFile(resolvedUrl);
        }
      } catch (e) {
        debugPrint('[VideoCache] Precache error for $resolvedUrl: $e');
      } finally {
        _releaseDownloadSlot();
        _inFlightDownloads.remove(resolvedUrl);
      }
    }());
  }

  /// Create and initialize an optimized VideoPlayerController from disk cache or network.
  /// Controller setup (volume, looping, play) is parallelized for speed.
  static Future<VideoPlayerController> createController(
    String rawUrl, {
    double volume = 0,
    bool looping = true,
    bool autoPlay = true,
  }) async {
    final resolvedUrl = ApiService.resolveMediaUrl(rawUrl) ?? rawUrl;
    VideoPlayerController controller;

    try {
      final fileInfo = await DwellyMediaCacheManager.instance
          .getFileFromCache(resolvedUrl)
          .timeout(const Duration(milliseconds: 300));

      if (fileInfo != null && fileInfo.file.existsSync()) {
        // Instant 0ms playback from disk cache!
        controller = VideoPlayerController.file(fileInfo.file);
      } else {
        // Start streaming immediately over network and cache to disk in background
        controller = VideoPlayerController.networkUrl(Uri.parse(resolvedUrl));
        precacheVideo(resolvedUrl);
      }
    } catch (_) {
      // Fallback to direct network streaming
      controller = VideoPlayerController.networkUrl(Uri.parse(resolvedUrl));
      precacheVideo(resolvedUrl);
    }

    await controller.initialize();

    // Parallelize post-init setup for ~100-200ms savings
    await Future.wait([
      controller.setVolume(volume),
      controller.setLooping(looping),
      if (autoPlay) controller.play(),
    ]);

    _trackController(controller, resolvedUrl);

    return controller;
  }
}

class _TrackedController {
  final VideoPlayerController controller;
  final String url;
  _TrackedController({required this.controller, required this.url});
}
