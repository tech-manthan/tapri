import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// Voice filters. The real ones run inside Android's audio path (see
/// android/.../VoiceEffects.kt), which mirrors this code line for line; this
/// Dart copy is what the tests check, so the maths is known to be right.
///
/// Effects: "robot" (ring modulation), "high" and "low" (pitch shift with
/// two crossfaded read heads), "echo" (a 250 ms echo).
class VoiceFx {
  final String effect;
  final int sampleRate;
  final Float32List _ring;
  int _write = 0;
  double _read = 0;
  double _phase = 0;

  VoiceFx(this.effect, {this.sampleRate = 48000}) : _ring = Float32List(sampleRate);

  static const effects = {'robot', 'high', 'low', 'echo'};

  double get _ratio => effect == 'high' ? 1.5 : (effect == 'low' ? 0.75 : 1.0);

  /// Processes samples in place.
  void process(Float32List samples) {
    switch (effect) {
      case 'robot':
        final step = 2 * math.pi * 60 / sampleRate;
        for (var i = 0; i < samples.length; i++) {
          samples[i] = samples[i] * math.sin(_phase);
          _phase += step;
          if (_phase > 2 * math.pi) _phase -= 2 * math.pi;
        }
      case 'echo':
        final delay = sampleRate ~/ 4;
        for (var i = 0; i < samples.length; i++) {
          final past = _ring[(_write - delay + _ring.length) % _ring.length];
          final out = samples[i] + 0.45 * past;
          _ring[_write] = out;
          _write = (_write + 1) % _ring.length;
          samples[i] = out.clamp(-32768.0, 32767.0);
        }
      case 'high' || 'low':
        // A window of 40 ms; two heads half a window apart, faded by a
        // triangle so the jumps where a head wraps can't be heard.
        final window = sampleRate * 0.04;
        for (var i = 0; i < samples.length; i++) {
          _ring[_write] = samples[i];
          final d1 = (_write - _read + _ring.length) % _ring.length;
          final d2 = (d1 + window / 2) % window;
          final a = _tap(_write - d1 % window);
          final b = _tap(_write - d2);
          final fade = 1 - ((d1 % window) / (window / 2) - 1).abs();
          samples[i] = a * fade + b * (1 - fade);
          _read = (_read + _ratio) % _ring.length;
          _write = (_write + 1) % _ring.length;
          // Keep the read head within a window behind the write head.
          final lag = (_write - _read + _ring.length) % _ring.length;
          if (lag > window || lag < 1) _read = (_write - window / 2 + _ring.length) % _ring.length;
        }
    }
  }

  double _tap(double pos) {
    final p = (pos + _ring.length) % _ring.length;
    final i = p.floor();
    final f = p - i;
    return _ring[i % _ring.length] * (1 - f) + _ring[(i + 1) % _ring.length] * f;
  }
}

/// Tells Android which voice filter to apply to the microphone. Null turns
/// it off. Does nothing where the native side isn't there (tests, iOS).
class VoiceEffects {
  static const _channel = MethodChannel('tapri/voice');

  static Future<bool> set(String? effect) async {
    if (effect != null && !VoiceFx.effects.contains(effect)) return false;
    try {
      return await _channel.invokeMethod<bool>('setEffect', {'effect': effect}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
