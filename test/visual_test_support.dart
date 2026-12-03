import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/main.dart';

String? _family;
Future<void> loadVisualFonts() async {
  final textPath = Platform.environment['MUSE_RENDER_FONT'];
  final iconPath = Platform.environment['MUSE_RENDER_ICONS'];
  if (textPath == null && iconPath == null) return;
  if (textPath == null || iconPath == null) {
    throw StateError('Visual acceptance requires both font files');
  }
  final textFile = File(textPath);
  final iconFile = File(iconPath);
  if (!textFile.existsSync() || !iconFile.existsSync()) {
    throw StateError('Visual acceptance fonts missing');
  }
  final textFont = FontLoader('MuseRender');
  textFont.addFont(Future.value(ByteData.sublistView(textFile.readAsBytesSync())));
  await textFont.load();
  final iconFont = FontLoader('MaterialIcons');
  iconFont.addFont(Future.value(ByteData.sublistView(iconFile.readAsBytesSync())));
  await iconFont.load();
  _family = 'MuseRender';
}

Widget visualApp(GlobalKey root, Widget page) => RepaintBoundary(
  key: root,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: museTheme(fontFamily: _family),
    home: page,
  ),
);

Future<void> capture(WidgetTester tester, GlobalKey root, String name) async {
  await tester.pump();
  if (_family == null) return; // Never publish Ahem placeholder glyphs as acceptance images.
  final boundary = root.currentContext!.findRenderObject() as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('test-output');
      await dir.create(recursive: true);
      await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
