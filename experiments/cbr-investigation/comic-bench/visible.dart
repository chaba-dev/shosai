import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env=Platform.environment, root=env['COMIC_BENCH']!, name=env['COMIC_FILE']!;
  final snap='$root/snapshot', watch=Stopwatch()..start();
  double elapsed()=>watch.elapsedMicroseconds/1000000;
  final out=<String,Object>{'file':name};
  try {
    await copyAndFingerprint('$root/$name',snap);
    out['snapshot']=elapsed();
    final f=await File(snap).open();
    Future<CbzArchive> open() async=>CbzArchive.open(CbzFileSource(f,await f.length()));
    final admission=await open(); await admission.comicInfo(); await admission.close();
    final a=await open();await a.comicInfo();
    Future<void> raster(int i) async {
      final bytes=await a.pageBytes(i);
      final size=imageSizeFromHeader(bytes)!;
      if(!a.decodable(size)) throw StateError('oversize');
      final w=name.startsWith('big')?2400:1600, h=name.startsWith('big')?3600:2400;
      if(size.width!=(i%17==0?h:w)||size.height!=(i%17==0?w:h)) throw StateError('geometry $i');
      final codec=await ui.instantiateImageCodec(bytes,targetWidth:size.width~/2,targetHeight:size.height~/2);
      final image=(await codec.getNextFrame()).image;
      final rgba=await image.toByteData(format:ui.ImageByteFormat.rawStraightRgba);
      if(rgba?.lengthInBytes!=size.width*size.height) throw StateError('raster $i');
      image.dispose();codec.dispose();
    }
    final far=a.pages.length*9~/10;
    final resume=env['CBR_RESUME']=='1';
    await raster(resume?far:0);out['first']=elapsed();out['startPage']=resume?far+1:1;
    var lap=elapsed();await raster(resume?far+1:1);out['next']=elapsed()-lap;
    lap=elapsed();await raster(resume?0:far);out['jump']=elapsed()-lap;
    await a.close();await f.close();out['peakMiB']=ProcessInfo.maxRss/1048576;
    print('VISIBLE ${jsonEncode(out)}');
  } finally {await File(snap).delete();}
  exit(0);
}
