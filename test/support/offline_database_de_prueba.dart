import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vigilancia_durazno/data/local/offline_database.dart';

Future<(OfflineDatabase, File)> baseOfflineDePrueba() async {
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  FlutterSecureStorage.setMockInitialValues({});
  final temp = await Directory.systemTemp.createTemp('sigat-offline-');
  final file = File('${temp.path}${Platform.pathSeparator}sigat-offline.db');
  final db = OfflineDatabase(path: () async => file.path);
  addTearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });
  return (db, file);
}
