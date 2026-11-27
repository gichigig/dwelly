import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:realestate/core/services/chat_service.dart';
import 'package:realestate/core/services/network_service.dart';

class OfflineMessage {
  final int? conversationId;
  final int? rentalId;
  final int? targetUserId;
  final String content;
  final String messageType;
  final String? mediaUrl;
  final String clientMessageId;
  final DateTime createdAt;

  OfflineMessage({
    this.conversationId,
    this.rentalId,
    this.targetUserId,
    required this.content,
    required this.messageType,
    this.mediaUrl,
    required this.clientMessageId,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
    'conversationId': conversationId,
    'rentalId': rentalId,
    'targetUserId': targetUserId,
    'content': content,
    'messageType': messageType,
    'mediaUrl': mediaUrl,
    'clientMessageId': clientMessageId,
    'createdAt': createdAt.toIso8601String(),
  };

  factory OfflineMessage.fromJson(Map<String, dynamic> json) => OfflineMessage(
    conversationId: json['conversationId'],
    rentalId: json['rentalId'],
    targetUserId: json['targetUserId'],
    content: json['content'],
    messageType: json['messageType'] ?? 'TEXT',
    mediaUrl: json['mediaUrl'],
    clientMessageId: json['clientMessageId'],
    createdAt: DateTime.parse(json['createdAt']),
  );
}

class OfflineQueueService {
  static const String _queueKey = 'offline_message_queue';
  static final _sentMessageController = StreamController<String>.broadcast();
  static Stream<String> get onMessageSent => _sentMessageController.stream;

  static bool _isProcessing = false;
  static StreamSubscription? _connectivitySubscription;
  static Timer? _retryTimer;
  static bool _initialized = false;

  static Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    // 1. Listen to hardware connectivity changes (WiFi / Cellular toggles)
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      result,
    ) {
      final hasConnection = result.any(
        (r) =>
            r == ConnectivityResult.mobile ||
            r == ConnectivityResult.wifi ||
            r == ConnectivityResult.ethernet,
      );
      if (hasConnection) {
        processQueue();
      }
    });

    // 2. Listen to verified internet reachability from NetworkService
    NetworkService.instance.status.addListener(() {
      final status = NetworkService.instance.status.value;
      if (status == NetworkStatus.online ||
          status == NetworkStatus.backOnline ||
          status == NetworkStatus.slow) {
        processQueue();
      }
    });

    // 3. Kick off initial queue check & periodic watcher
    _startPeriodicWatcher();
    unawaited(processQueue());
  }

  static void _startPeriodicWatcher() {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(const Duration(seconds: 6), (_) async {
      final prefs = await SharedPreferences.getInstance();
      final queue = await _getQueue(prefs);
      if (queue.isNotEmpty) {
        processQueue();
      }
    });
  }

  static Future<void> enqueueMessage(OfflineMessage message) async {
    final prefs = await SharedPreferences.getInstance();
    final queue = await _getQueue(prefs);

    if (!queue.any((m) => m.clientMessageId == message.clientMessageId)) {
      queue.add(message);
      await _saveQueue(prefs, queue);
    }

    _startPeriodicWatcher();
    // Attempt immediate drain in case network became available
    unawaited(processQueue());
  }

  static Future<List<OfflineMessage>> _getQueue(SharedPreferences prefs) async {
    final queueStr = prefs.getString(_queueKey);
    if (queueStr == null || queueStr.isEmpty) return [];
    try {
      final List<dynamic> decoded = jsonDecode(queueStr);
      return decoded.map((e) => OfflineMessage.fromJson(e)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveQueue(
    SharedPreferences prefs,
    List<OfflineMessage> queue,
  ) async {
    final encoded = jsonEncode(queue.map((e) => e.toJson()).toList());
    await prefs.setString(_queueKey, encoded);
  }

  static Future<void> _removeFromQueue(String clientMessageId) async {
    final prefs = await SharedPreferences.getInstance();
    final queue = await _getQueue(prefs);
    queue.removeWhere((m) => m.clientMessageId == clientMessageId);
    await _saveQueue(prefs, queue);
  }

  static Future<void> processQueue() async {
    if (_isProcessing) return;

    final connectivity = await Connectivity().checkConnectivity();
    final hasHardwareConnection = connectivity.any(
      (r) =>
          r == ConnectivityResult.mobile ||
          r == ConnectivityResult.wifi ||
          r == ConnectivityResult.ethernet,
    );
    if (!hasHardwareConnection) {
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    final queue = await _getQueue(prefs);

    if (queue.isEmpty) return;

    _isProcessing = true;

    try {
      for (final msg in List<OfflineMessage>.from(queue)) {
        try {
          if (msg.conversationId != null && msg.conversationId! > 0) {
            final result = await ChatService.sendMessageQueued(
              conversationId: msg.conversationId!,
              content: msg.content,
              messageType: msg.messageType,
              mediaUrl: msg.mediaUrl,
              clientMessageId: msg.clientMessageId,
            );

            if (result.status == 'OFFLINE_QUEUED') {
              break; // Still no usable network route
            }

            if (result.isSent || result.isQueued || result.isFailed) {
              await _removeFromQueue(msg.clientMessageId);
              if (result.isSent || result.isQueued) {
                _sentMessageController.add(msg.clientMessageId);
              }
            }
          } else {
            final result =
                await ChatService.startConversationAndSendMessageQueued(
                  rentalId: msg.rentalId,
                  targetUserId: msg.targetUserId,
                  content: msg.content,
                  messageType: msg.messageType,
                  mediaUrl: msg.mediaUrl,
                  clientMessageId: msg.clientMessageId,
                );

            if (result.messageResult.status == 'OFFLINE_QUEUED') {
              break; // Still no usable network route
            }

            if (result.messageResult.isSent ||
                result.messageResult.isQueued ||
                result.messageResult.isFailed) {
              await _removeFromQueue(msg.clientMessageId);
              if (result.messageResult.isSent ||
                  result.messageResult.isQueued) {
                _sentMessageController.add(msg.clientMessageId);
              }
            }
          }
        } catch (e) {
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('network') ||
              errStr.contains('socket') ||
              errStr.contains('timeout') ||
              errStr.contains('connection') ||
              errStr.contains('host lookup')) {
            break; // Network dropped during delivery; retry on next tick
          } else {
            // Non-network permanent failure: remove from queue so it does not block the pipeline
            await _removeFromQueue(msg.clientMessageId);
          }
        }
      }
    } finally {
      _isProcessing = false;
    }
  }

  static void dispose() {
    _connectivitySubscription?.cancel();
    _retryTimer?.cancel();
    _sentMessageController.close();
  }
}
