import 'package:flutter/services.dart';

/// Calls the Kotlin side and turns every platform problem into "no answer".
/// A plugin that is missing (e.g. after a hot restart) or a device that is being
/// unplugged must never throw into the app.
Future<T?> safeInvoke<T>(MethodChannel channel, String method,
    [Object? args]) async {
  try {
    return await channel.invokeMethod<T>(method, args);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

Future<List<T>?> safeInvokeList<T>(MethodChannel channel, String method) async {
  try {
    return await channel.invokeListMethod<T>(method);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

Future<Map<K, V>?> safeInvokeMap<K, V>(
    MethodChannel channel, String method) async {
  try {
    return await channel.invokeMapMethod<K, V>(method);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}
