/// The translators behind subtitle auto-translation, one per way there is to
/// translate on a device Aether runs on.
///
/// * On Android and iOS, Google ML Kit's on-device translation: lines never
///   leave the device, and once a language's model (about 30 MB) has been
///   fetched it works offline.
/// * Everywhere else - Windows - and on a phone where ML Kit cannot do the job
///   (the track does not say its language, ML Kit does not have the language,
///   or its models cannot be fetched on a device without Google's services),
///   Google Translate's public web endpoint. It needs no key, but it is not an
///   official API: it can refuse requests or change, and the lines are sent
///   online, which the menu tells the viewer.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import '../domain/subtitle_translation.dart';

/// The translator for this device. A provider so a test can put its own in.
final subtitleTranslatorProvider = Provider<SubtitleTranslator Function()>((
  ref,
) {
  return createPlatformSubtitleTranslator;
});

/// Translations made this run of the app, shared by every player screen, so
/// the next episode's recap lines or a reopened film are already done.
final subtitleTranslationCacheProvider = Provider<SubtitleTranslationCache>(
  (ref) => SubtitleTranslationCache(),
);

/// A fresh translator for this platform: on-device with an online fallback on
/// Android and iOS, online on desktop.
SubtitleTranslator createPlatformSubtitleTranslator() {
  if (kIsWeb) return GoogleWebSubtitleTranslator();
  if (Platform.isAndroid || Platform.isIOS) {
    return FallbackSubtitleTranslator(
      primary: MlKitSubtitleTranslator(),
      fallback: GoogleWebSubtitleTranslator(),
    );
  }
  return GoogleWebSubtitleTranslator();
}

/// Google ML Kit's on-device translation.
class MlKitSubtitleTranslator implements SubtitleTranslator {
  MlKitSubtitleTranslator({OnDeviceTranslatorModelManager? models})
    : _models = models ?? OnDeviceTranslatorModelManager();

  final OnDeviceTranslatorModelManager _models;
  OnDeviceTranslator? _translator;

  @override
  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  bool get translatesOnline => false;

  @override
  Future<void> prepare({required String? source, required String target}) async {
    if (!isSupported) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.unsupportedPlatform,
      );
    }
    // ML Kit has no "detect it for me": it translates from one named language.
    if (source == null) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.unknownSourceLanguage,
      );
    }
    final from = mlKitLanguageOf(source);
    final to = mlKitLanguageOf(target);
    if (from == null || to == null) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.unsupportedLanguage,
      );
    }
    for (final language in {from, to}) {
      try {
        if (await _models.isModelDownloaded(language.bcpCode)) continue;
        // The viewer asked for this language just now, so the model is fetched
        // on whatever network there is rather than waiting for Wi-Fi.
        final fetched = await _models.downloadModel(
          language.bcpCode,
          isWifiRequired: false,
        );
        if (!fetched) {
          throw const SubtitleTranslationException(
            SubtitleTranslationFailure.offline,
            'language model could not be downloaded',
          );
        }
      } on PlatformException catch (error) {
        throw SubtitleTranslationException(
          SubtitleTranslationFailure.offline,
          error.message,
        );
      } on MissingPluginException {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.unsupportedPlatform,
        );
      }
    }
    await _translator?.close();
    _translator = OnDeviceTranslator(sourceLanguage: from, targetLanguage: to);
  }

  @override
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  }) async {
    final translator = _translator;
    if (translator == null) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.failed,
        'not prepared',
      );
    }
    try {
      // One line per call: ML Kit takes a single string, and on-device each
      // takes milliseconds, so a batch is a loop rather than a request.
      return [for (final line in lines) await translator.translateText(line)];
    } on PlatformException catch (error) {
      throw SubtitleTranslationException(
        SubtitleTranslationFailure.failed,
        error.message,
      );
    }
  }

  @override
  Future<void> close() async {
    final translator = _translator;
    _translator = null;
    await translator?.close();
  }
}

/// The ML Kit language for an ISO 639-1 [code], or null when ML Kit has none.
TranslateLanguage? mlKitLanguageOf(String code) {
  final normalized = switch (code.toLowerCase()) {
    // ML Kit names Hebrew and Indonesian by their current codes; sources
    // still send the retired ones.
    'iw' => 'he',
    'in' => 'id',
    final other => other,
  };
  return BCP47Code.fromRawValue(normalized);
}

/// Google Translate's public web endpoint - the one its own widgets use.
class GoogleWebSubtitleTranslator implements SubtitleTranslator {
  GoogleWebSubtitleTranslator({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
            ),
          );

  final Dio _dio;

  static final Uri _endpoint = Uri.parse(
    'https://translate.googleapis.com/translate_a/single',
  );

  @override
  bool get isSupported => true;

  @override
  bool get translatesOnline => true;

  @override
  Future<void> prepare({required String? source, required String target}) =>
      Future.value();

  @override
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  }) async {
    if (lines.isEmpty) return const [];
    // One request for the batch, lines joined by line breaks, which the
    // service keeps; should it merge or split a line, each is sent alone.
    final joined = await _request(lines.join('\n'), source, target);
    final split = joined.split('\n');
    if (split.length == lines.length) return split;
    return [
      for (final line in lines) (await _request(line, source, target)).trim(),
    ];
  }

  Future<String> _request(String text, String? source, String target) async {
    try {
      final response = await _dio.postUri<String>(
        _endpoint.replace(
          queryParameters: {
            'client': 'gtx',
            'sl': source ?? 'auto',
            'tl': target,
            'dt': 't',
          },
        ),
        data: {'q': text},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
        ),
      );
      return parseGoogleWebTranslation(response.data ?? '');
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 429 || status == 403) {
        throw SubtitleTranslationException(
          SubtitleTranslationFailure.rateLimited,
          'HTTP $status',
        );
      }
      if (status == 400) {
        throw const SubtitleTranslationException(
          SubtitleTranslationFailure.unsupportedLanguage,
        );
      }
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout ||
          error.error is SocketException) {
        throw SubtitleTranslationException(
          SubtitleTranslationFailure.offline,
          error.message,
        );
      }
      throw SubtitleTranslationException(
        SubtitleTranslationFailure.failed,
        error.message,
      );
    }
  }

  @override
  Future<void> close() async {}
}

/// The translated text of a Google web endpoint answer: the first part of
/// each of its sentences, run together.
String parseGoogleWebTranslation(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! List || decoded.isEmpty || decoded.first is! List) {
      throw const FormatException('no sentences');
    }
    final buffer = StringBuffer();
    for (final sentence in decoded.first as List) {
      if (sentence is List && sentence.isNotEmpty && sentence.first is String) {
        buffer.write(sentence.first as String);
      }
    }
    return buffer.toString();
  } on FormatException catch (error) {
    throw SubtitleTranslationException(
      SubtitleTranslationFailure.failed,
      'unreadable answer: ${error.message}',
    );
  }
}

/// [primary], unless it cannot do the job for a reason [fallback] might not
/// share - then [fallback], for as long as this pair of languages is on.
class FallbackSubtitleTranslator implements SubtitleTranslator {
  FallbackSubtitleTranslator({required this.primary, required this.fallback});

  final SubtitleTranslator primary;
  final SubtitleTranslator fallback;

  SubtitleTranslator? _using;

  /// Reasons the fallback is worth trying for. Being offline is not one: a
  /// web service will not fare better.
  static const Set<SubtitleTranslationFailure> _retryable = {
    SubtitleTranslationFailure.unsupportedPlatform,
    SubtitleTranslationFailure.unsupportedLanguage,
    SubtitleTranslationFailure.unknownSourceLanguage,
    SubtitleTranslationFailure.failed,
  };

  @override
  bool get isSupported => primary.isSupported || fallback.isSupported;

  @override
  bool get translatesOnline =>
      (_using ?? primary).translatesOnline;

  @override
  Future<void> prepare({required String? source, required String target}) async {
    try {
      await primary.prepare(source: source, target: target);
      _using = primary;
    } on SubtitleTranslationException catch (error) {
      if (!_retryable.contains(error.reason) || !fallback.isSupported) rethrow;
      await fallback.prepare(source: source, target: target);
      _using = fallback;
    }
  }

  @override
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  }) async {
    final using = _using;
    if (using == null) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.failed,
        'not prepared',
      );
    }
    return using.translate(lines, source: source, target: target);
  }

  @override
  Future<void> close() async {
    _using = null;
    await primary.close();
    await fallback.close();
  }
}
