import 'dart:typed_data';

import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

/// Checks a photo on the phone for nudity before it's sent, and again when
/// it arrives (a modified app could skip the sender's check). The photo
/// never leaves the phone for this.
abstract class NudityScanner {
  /// A score from 0 (clearly fine) to 1 (clearly explicit), or null when the
  /// phone can't check. Callers treat null as "not safe": no check, no photo.
  Future<double?> score(Uint8List jpeg);

  /// Scores at or above this are blocked.
  static const blockAt = 0.5;
}

/// Uses an on-device TFLite model at [asset]. The model isn't bundled: put a
/// 224x224 image classifier with explicit-content classes there (for
/// example an open NSFW model) and list which outputs count as explicit.
class TfliteNudityScanner implements NudityScanner {
  final String asset;
  final List<int> explicitOutputs;
  Interpreter? _interpreter;
  bool _failed = false;

  TfliteNudityScanner({this.asset = 'assets/models/nsfw.tflite', this.explicitOutputs = const [1, 3, 4]});

  @override
  Future<double?> score(Uint8List jpeg) async {
    if (_failed) return null;
    try {
      _interpreter ??= await Interpreter.fromAsset(asset);
      final decoded = img.decodeImage(jpeg);
      if (decoded == null) return null;
      final small = img.copyResize(decoded, width: 224, height: 224);
      final input = [
        List.generate(224, (y) => List.generate(224, (x) {
              final p = small.getPixel(x, y);
              return [p.r / 255.0, p.g / 255.0, p.b / 255.0];
            }))
      ];
      final classes = _interpreter!.getOutputTensor(0).shape.last;
      final output = [List<double>.filled(classes, 0)];
      _interpreter!.run(input, output);
      return explicitOutputs.where((i) => i < classes).fold<double>(0, (a, i) => a + output[0][i]).clamp(0, 1);
    } catch (_) {
      // No model in the app, or the phone can't run it: fail closed.
      _failed = true;
      return null;
    }
  }
}

/// Makes a photo ready to send: at most 1024 pixels on its longest side,
/// JPEG, with the camera's metadata (where and when it was taken) removed.
/// Returns null when the photo can't be made small enough.
Uint8List? preparePhoto(Uint8List original, {int maxBytes = 150 * 1024}) {
  final decoded = img.decodeImage(original);
  if (decoded == null) return null;
  var image = img.bakeOrientation(decoded);
  image.exif = img.ExifData();
  final longest = image.width > image.height ? image.width : image.height;
  if (longest > 1024) {
    image = image.width >= image.height ? img.copyResize(image, width: 1024) : img.copyResize(image, height: 1024);
  }
  for (final q in const [80, 65, 50, 35]) {
    final out = Uint8List.fromList(img.encodeJpg(image, quality: q));
    if (out.length <= maxBytes) return out;
  }
  return null;
}

/// The width and height a JPEG says it has, read from its header without
/// decoding it, or null if it isn't a well-formed JPEG. A photo from the other
/// phone is checked with this first: a small file can claim to be enormous and
/// run the phone out of memory when it's decoded.
(int, int)? jpegSize(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) return null;
    final marker = b[i + 1];
    if (marker == 0xFF) {
      i++;
      continue;
    }
    if (marker == 0xD9 || marker == 0xDA) return null;
    final len = (b[i + 2] << 8) | b[i + 3];
    if (len < 2) return null;
    // Start-of-frame markers carry the size (C0 to CF, except C4, C8 and CC).
    if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
      final h = (b[i + 5] << 8) | b[i + 6];
      final w = (b[i + 7] << 8) | b[i + 8];
      return w == 0 || h == 0 ? null : (w, h);
    }
    i += 2 + len;
  }
  return null;
}

/// The largest side we accept from the other phone. Ours sends at most 1024.
const maxIncomingPhotoSide = 1280;

/// Translates messages on the phone. Text is never sent anywhere for this;
/// the phone downloads a language pack once and works offline after that.
abstract class Translator {
  /// The text in [target] (a code like "en"), or null if it can't.
  Future<String?> translate(String text, String target);

  /// The language a text is in, or null when unsure.
  Future<String?> detect(String text);
}

class MlKitTranslator implements Translator {
  final _id = LanguageIdentifier(confidenceThreshold: 0.6);
  final _models = OnDeviceTranslatorModelManager();
  final Map<String, OnDeviceTranslator> _open = {};

  @override
  Future<String?> detect(String text) async {
    try {
      final code = await _id.identifyLanguage(text);
      return code == 'und' ? null : code;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> translate(String text, String target) async {
    try {
      final from = await detect(text);
      if (from == null || from == target) return null;
      final src = TranslateLanguage.values.where((l) => l.bcpCode == from).firstOrNull;
      final dst = TranslateLanguage.values.where((l) => l.bcpCode == target).firstOrNull;
      if (src == null || dst == null) return null;
      for (final m in [src, dst]) {
        if (!await _models.isModelDownloaded(m.bcpCode)) await _models.downloadModel(m.bcpCode);
      }
      final t = _open.putIfAbsent('$from>$target', () => OnDeviceTranslator(sourceLanguage: src, targetLanguage: dst));
      return await t.translateText(text);
    } catch (_) {
      return null;
    }
  }
}

/// For tests and phones without the language packs.
class FakeTranslator implements Translator {
  final Map<String, String> dictionary;
  FakeTranslator(this.dictionary);
  @override
  Future<String?> detect(String text) async => dictionary.containsKey(text) ? 'hi' : 'en';
  @override
  Future<String?> translate(String text, String target) async => dictionary[text];
}

class FakeScanner implements NudityScanner {
  final double? value;
  FakeScanner(this.value);
  @override
  Future<double?> score(Uint8List jpeg) async => value;
}

/// Shown when a photo is held back.
const photoBlockedNote = 'Photo hidden: it may not be safe.';

/// Keeps widgets that need these from importing three packages.
typedef PhotoBytes = Uint8List;
Widget memoryImage(Uint8List bytes) =>
    Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true, cacheWidth: maxIncomingPhotoSide);
