import 'package:flutter/services.dart';

import '../domain/quick_record.dart';

/// The Kotlin half is `MainActivity`'s `quick_record` channel.
class ChannelQuickRecordSource implements QuickRecordSource {
  const ChannelQuickRecordSource();

  static const MethodChannel _channel = MethodChannel(
    'ai.augustyniak.capture/quick_record',
  );

  @override
  Future<QuickRecordCommand?> take() async =>
      QuickRecordCommand.fromName(await _channel.invokeMethod<String>('take'));

  @override
  void listen(void Function() onAvailable) {
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'available') onAvailable();
    });
  }
}
