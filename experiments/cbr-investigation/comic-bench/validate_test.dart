import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shosai_flutter/reader/cbz/engine.dart';
import 'package:shosai_flutter/reader/pdf/engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('comic geometry, unreadable pages and image limits survive the worker', () async {
    final directory=Directory('.amp/in/orb-backup/comic-bench/validate-data');
    await directory.create(recursive:true);
    addTearDown(()=>directory.delete(recursive:true));
    final huge=img.encodePng(img.Image(width:1,height:1));
    huge[16]=0;huge[17]=0;huge[18]=0x4e;huge[19]=0x20;
    for(final stored in [false,true]) {
      final archive=Archive();
      for(final entry in {
        '1.png':<int>[1,2,3],
        '2.png':img.encodePng(img.Image(width:3,height:7)),
        '3.png':img.encodePng(img.Image(width:9,height:2)),
        '4.png':huge,
      }.entries) {
        archive.add(stored?ArchiveFile.noCompress(entry.key,entry.value.length,entry.value):ArchiveFile.bytes(entry.key,entry.value));
      }
      final file=File('${directory.path}/$stored.cbz');
      await file.writeAsBytes(ZipEncoder().encode(archive));
      final doc=await CbzPageDocument.open(file.path);
      try {
        expect(doc.pageCount,4);
        expect([for(var p=0;p<4;p++) (doc.pageSize(p).width,doc.pageSize(p).height)],[(3.0,7.0),(3.0,7.0),(9.0,2.0),(20000.0,1.0)]);
        expect(doc.widePages,[false,false,true,true]);
        await expectLater(doc.render(0,1),throwsA(isA<PdfEngineException>()));
        final raster=await doc.render(1,1);
        expect((raster.width,raster.height,raster.pixels.length),(3,7,84));
        await expectLater(doc.render(3,1),throwsA(isA<PdfEngineLimitException>()));
      } finally {await doc.dispose();}
    }
    final bad=Archive()..add(ArchiveFile.bytes('1.png',[1,2,3]));
    final file=File('${directory.path}/bad.cbz');
    await file.writeAsBytes(ZipEncoder().encode(bad));
    await expectLater(CbzPageDocument.open(file.path),throwsA(isA<PdfEngineException>()));
    for(final version in [4,5]) {
      final doc=await CbzPageDocument.open('fixtures/cbr/sample-rar$version.cbr');
      expect(doc.pageCount,10);expect(doc.markedRightToLeft,isTrue);
      await doc.dispose();
    }
  });
}
