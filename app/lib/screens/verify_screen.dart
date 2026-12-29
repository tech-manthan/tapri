import 'dart:convert';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../services/media.dart';
import '../state/app_state.dart';
import '../widgets/common.dart';

/// The verified badge: a selfie doing a gesture we pick, checked by a person
/// on the Tapri team, then deleted.
class VerifyScreen extends StatefulWidget {
  const VerifyScreen({super.key});
  @override
  State<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends State<VerifyScreen> {
  String? _id, _gesture, _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final (id, gesture, status) = await context.read<AppState>().api.startVerification();
      if (mounted) {
        setState(() {
          _id = id;
          _gesture = gesture;
          _status = status;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _status = e.message);
    }
  }

  Future<void> _shoot() async {
    final app = context.read<AppState>();
    final id = _id;
    if (id == null) return;
    final shot = await ImagePicker().pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.front);
    if (shot == null) return;
    setState(() => _busy = true);
    try {
      final jpeg = preparePhoto(await shot.readAsBytes(), maxBytes: 170 * 1024);
      if (jpeg == null) throw ApiException(400, 'bad_photo', "Couldn't use that photo.");
      await app.api.sendSelfie(id, base64Encode(jpeg));
      if (mounted) setState(() => _status = 'pending');
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Get verified')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Text("A verified badge tells people you're a real person. You take one selfie doing the gesture shown below. A person on the Tapri team checks it, then it is deleted.", style: t.bodyMedium),
        const SizedBox(height: 24),
        if (_status == 'pending')
          const Panel(child: Text("Thanks. We'll check your selfie, usually within a day."))
        else if (_gesture != null) ...[
          Text('Take a selfie while you:', style: t.titleMedium),
          const SizedBox(height: 8),
          Panel(child: Text(_gesture!, key: const Key('gesture'), style: t.titleLarge)),
          const SizedBox(height: 24),
          FilledButton.icon(key: const Key('take_selfie'), onPressed: _busy ? null : _shoot, icon: const Icon(Icons.photo_camera), label: const Text('Take the selfie')),
        ] else if (_status != null)
          Text(_status!, style: t.bodyMedium)
        else
          const Center(child: CircularProgressIndicator()),
      ]),
    );
  }
}
