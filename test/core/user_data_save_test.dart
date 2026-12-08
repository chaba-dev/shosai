import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/core/user_data_save.dart';

class _SavePicker extends FileSelectorPlatform {
  _SavePicker(this.path);

  final String path;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(path);
}

void main() {
  test('desktop export publishes only a finished replacement', () async {
    final directory = Directory.systemTemp.createTempSync();
    final target = File('${directory.path}/export.json');
    final previousPicker = FileSelectorPlatform.instance;
    addTearDown(() async {
      FileSelectorPlatform.instance = previousPicker;
      await directory.delete(recursive: true);
    });
    FileSelectorPlatform.instance = _SavePicker(target.path);
    await target.writeAsString('{"previous":true}');

    await expectLater(
      saveUserData((path) async {
        await File(path).writeAsString('{"partial":');
        throw const FileSystemException('write failed');
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), '{"previous":true}');
    expect(directory.listSync().map((entry) => entry.path), [target.path]);

    final payload = '{"data":"${'あ' * 30000}末"}';
    expect(
      await saveUserData((path) async {
        final stage = File(path);
        expect(stage.parent.path, isNot(directory.path));
        expect((await stage.parent.stat()).mode & 0x1ff, 0x1c0); // 0700
        await stage.writeAsString(payload);
      }),
      isTrue,
    );
    expect(await target.readAsString(), payload);
    expect((await target.stat()).mode & 0x1ff, 0x180);
    expect(directory.listSync().map((entry) => entry.path), [target.path]);
  }, skip: !Platform.isLinux && !Platform.isMacOS);
}
