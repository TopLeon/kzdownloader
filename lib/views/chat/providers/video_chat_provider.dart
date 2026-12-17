import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:kzdownloader/core/download/providers/download_provider.dart';
import 'package:kzdownloader/core/services/db_service.dart';
import 'package:kzdownloader/core/services/llm_service.dart';
import 'package:kzdownloader/core/download/logic/yt_dlp_service.dart';
import 'package:kzdownloader/core/services/settings_service.dart';
import 'package:kzdownloader/models/download_task.dart';

part 'video_chat_provider.g.dart';

// Represents the state of the video chat.
class VideoChatState {
  final DownloadTask? currentVideo;
  final List<ChatMessage> messages;
  final bool isLoading;
  final String? cachedSystemPrompt;

  VideoChatState({
    this.currentVideo,
    this.messages = const [],
    this.isLoading = false,
    this.cachedSystemPrompt,
  });

  VideoChatState copyWith({
    DownloadTask? currentVideo,
    List<ChatMessage>? messages,
    bool? isLoading,
    String? cachedSystemPrompt,
  }) {
    return VideoChatState(
      currentVideo: currentVideo ?? this.currentVideo,
      messages: messages ?? this.messages,
      isLoading: isLoading ?? this.isLoading,
      cachedSystemPrompt: cachedSystemPrompt ?? this.cachedSystemPrompt,
    );
  }
}

// A chat message in the video chat.
class ChatMessage {
  final String text;
  final bool isUser;
  final DateTime timestamp;

  ChatMessage({
    required this.text,
    required this.isUser,
    required this.timestamp,
  });
}

// Notifier for managing video chat logic.
@Riverpod(keepAlive: true)
class VideoChatNotifier extends _$VideoChatNotifier {
  final _llmService = LlmService();
  late final DbService _dbService;
  StreamSubscription<String>? _currentSubscription;

  @override
  VideoChatState build() {
    _dbService = ref.read(dbServiceProvider);

    ref.onDispose(() {
      _currentSubscription?.cancel();
    });

    Future.microtask(() => _loadInitialVideo());

    return VideoChatState();
  }

  Future<void> _loadInitialVideo() async {
    try {
      await ref.read(dbInitProvider.future);
      final tasks = await _dbService.getAllTasks();
      if (tasks.isEmpty) return;

      final tasksWithSummary = tasks
          .where((t) => t.summary != null && t.summary!.isNotEmpty)
          .toList();

      if (tasksWithSummary.isNotEmpty) {
        selectVideo(tasksWithSummary.last);
      } else {
        selectVideo(tasks.last);
      }
    } catch (e) {
      debugPrint("Error loading initial video: $e");
    }
  }

  // Selects a video for the chat session and loads its history.
  void selectVideo(DownloadTask video) {
    if (state.currentVideo?.id == video.id) {
      state = state.copyWith(currentVideo: video);
      return;
    }

    // Cancel any in-flight stream for the previous video so responses never bleed across videos
    _currentSubscription?.cancel();
    _currentSubscription = null;

    final history = <ChatMessage>[];
    if (video.qaHistory != null) {
      for (var qa in video.qaHistory!) {
        if (qa.question != null) {
          history.add(ChatMessage(
            text: qa.question!,
            isUser: true,
            timestamp: qa.timestamp ?? DateTime.now(),
          ));
        }
        if (qa.answer != null) {
          history.add(ChatMessage(
            text: qa.answer!,
            isUser: false,
            timestamp: qa.timestamp ?? DateTime.now(),
          ));
        }
      }
    }

    state = VideoChatState(
      currentVideo: video,
      messages: history,
      cachedSystemPrompt: null,
    );
  }

  // Refreshes the current video from the database to get the latest data
  Future<void> refreshCurrentVideo() async {
    if (state.currentVideo == null) return;

    try {
      final freshTask = await _dbService.getTask(state.currentVideo!.id);
      if (freshTask != null) {
        state = state.copyWith(currentVideo: freshTask);
      }
    } catch (e) {
      debugPrint("Error refreshing current video: $e");
    }
  }

  // Generates a deep detailed report of the video.
  Future<void> generateDeepReport() async {
    if (state.currentVideo == null) return;

    final settings = ref.read(settingsServiceProvider);
    final langCode = await settings.getLanguage() ?? 'en';

    final prompts = {
      'it': "Analizza il contesto fornito e genera un Report Completo del video. "
          "Struttura: Riassunto Esecutivo, Punti Chiave (elenco), Dettagli Tecnici, Conclusioni. "
          "Usa Markdown.",
      'en': "Analyze the provided context and generate a Full Video Report. "
          "Structure: Executive Summary, Key Points (list), Technical Details, Conclusions. "
          "Use Markdown.",
    };

    final prompt = prompts[langCode] ?? prompts['en']!;

    await _sendLlmRequest(prompt, useHistory: false);
  }

  // Sends a message to the LLM and updates the chat state.
  Future<void> sendMessage(String text) async {
    await _sendLlmRequest(text, useHistory: false);
  }

  Future<void> _sendLlmRequest(String userText,
      {required bool useHistory}) async {
    if (state.currentVideo == null || userText.trim().isEmpty) return;

    final targetVideo = state.currentVideo!;
    final targetVideoId = targetVideo.id;

    final userMsg = ChatMessage(
      text: userText,
      isUser: true,
      timestamp: DateTime.now(),
    );

    final aiMsgPlaceholder = ChatMessage(
      text: "",
      isUser: false,
      timestamp: DateTime.now(),
    );

    state = state.copyWith(
      messages: [...state.messages, userMsg, aiMsgPlaceholder],
      isLoading: true,
    );

    try {
      final lang =
          await ref.read(settingsServiceProvider).getLanguage() ?? 'it';

      if (state.currentVideo?.id != targetVideoId) return;

      String systemContent = state.cachedSystemPrompt ?? "";
      if (systemContent.isEmpty) {
        systemContent = await _buildSystemPrompt(targetVideo);
        if (state.currentVideo?.id != targetVideoId) return;
        state = state.copyWith(cachedSystemPrompt: systemContent);
      }

      final llmMessages = <LlmMsg>[];
      llmMessages.add(LlmMsg(role: 'system', content: systemContent));

      if (useHistory) {
        final existingHistory = state.messages.length > 2
            ? state.messages.sublist(0, state.messages.length - 2)
            : <ChatMessage>[];

        final recentHistory = existingHistory.length > 4
            ? existingHistory.sublist(existingHistory.length - 4)
            : existingHistory;

        for (var m in recentHistory) {
          llmMessages.add(LlmMsg(
            role: m.isUser ? 'user' : 'assistant',
            content: m.text,
          ));
        }
      }

      final forcedPrompt = """
TASK:
Analyze the transcript provided in the context and answer the user's request.

USER REQUEST:
"$userText"

RESPONSE INSTRUCTIONS:
1. Answer exclusively in language: $lang.
2. If the user enters single words (e.g. "conclusions", "objectives"), provide a detailed summary of that specific topic based on the video.
3. Do not repeat instructions. Go straight to the point.
4. Use Markdown formatting for better readability.

RESPONSE:
""";

      llmMessages.add(LlmMsg(role: 'user', content: forcedPrompt));

      final responseBuffer = StringBuffer();
      DateTime lastUiUpdate = DateTime.fromMillisecondsSinceEpoch(0);
      final stream = await _llmService.streamChat(llmMessages, maxTokens: 2048);

      if (state.currentVideo?.id != targetVideoId) return;

      await _currentSubscription?.cancel();

      _currentSubscription = stream.listen(
        (chunk) {
          if (state.currentVideo?.id != targetVideoId) return;
          responseBuffer.write(chunk);
          final now = DateTime.now();
          if (now.difference(lastUiUpdate).inMilliseconds >= 50) {
            lastUiUpdate = now;
            _updateLastMessage(responseBuffer.toString());
          }
        },
        onDone: () async {
          _currentSubscription = null;
          if (state.currentVideo?.id != targetVideoId) return;
          final fullResponse = responseBuffer.toString();
          _updateLastMessage(fullResponse);
          state = state.copyWith(isLoading: false);
          if (fullResponse.isNotEmpty) {
            await _saveChatToDb(targetVideoId, userText, fullResponse.trim());
          }
        },
        onError: (e) {
          debugPrint("Chat Error: $e");
          _currentSubscription = null;
          if (state.currentVideo?.id != targetVideoId) return;
          state = state.copyWith(isLoading: false);
          _updateLastMessage("⚠️ Error: $e");
        },
      );
    } catch (e) {
      if (state.currentVideo?.id != targetVideoId) return;
      state = state.copyWith(isLoading: false);
      _updateLastMessage("❌ Request error: $e");
    }
  }

  void _updateLastMessage(String text) {
    if (state.messages.isEmpty) return;
    final updatedMessages = List<ChatMessage>.from(state.messages);
    updatedMessages[updatedMessages.length - 1] = ChatMessage(
      text: text,
      isUser: false,
      timestamp: DateTime.now(),
    );
    state = state.copyWith(messages: updatedMessages);
  }

  Future<void> _saveChatToDb(
      int taskId, String question, String answer) async {
    final newQA = QAItem()
      ..question = question
      ..answer = answer
      ..timestamp = DateTime.now();

    await _dbService.updateTask(taskId, (t) {
      final updatedHistory = List<QAItem>.from(t.qaHistory ?? []);
      updatedHistory.add(newQA);
      t.qaHistory = updatedHistory;
    });

    final fresh = await _dbService.getTask(taskId);
    if (fresh != null && state.currentVideo?.id == taskId) {
      state = state.copyWith(currentVideo: fresh);
    }
  }

  Future<String> _buildSystemPrompt(DownloadTask video) async {
    String transcript = await _getTranscript(video);

    final settings = SettingsService();
    final maxChars = await settings.getMaxCharactersForAI();
    if (transcript.length > maxChars) {
      transcript = "${transcript.substring(0, maxChars)}\n[...TRUNCATED...]";
    }

    return '''
CONTEXT SECTION

Video Transcript:
"""
$transcript
"""
Video Description:
"""
${video.cachedDescription ?? "N/A"}
"""
Video Name: 
"""
${video.title ?? "N/A"}
"""
Channel Name:
"""
${video.channelName ?? "N/A"}
"""
''';
  }

  Future<String> _getTranscript(DownloadTask video) async {
    if (video.cachedTranscript != null && video.cachedTranscript!.isNotEmpty) {
      return video.cachedTranscript!;
    }

    try {
      final settings = SettingsService();
      final lang = await settings.getLanguage();
      final langCode = (lang == 'it') ? 'it' : 'en';

      final yt = YtDlpService();
      final transcript =
          await yt.fetchVideoSubtitles(video.url, langCode: langCode);
      await _dbService.updateTask(video.id, (t) {
        t.cachedTranscript = transcript;
      });

      final fresh = await _dbService.getTask(video.id);
      if (fresh != null && state.currentVideo?.id == video.id) {
        state = state.copyWith(currentVideo: fresh, cachedSystemPrompt: null);
      }

      return transcript ?? "No transcript available.";
    } catch (e) {
      return video.cachedDescription ?? "No transcript available.";
    }
  }
}
