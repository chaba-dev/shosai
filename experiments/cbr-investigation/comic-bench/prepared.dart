import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:shosai_cbz/shosai_cbz.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_rar/shosai_rar.dart';
import 'replay.dart' show Source;

// Scratch control for already-admitted synthetic JPEG-only, single-volume
// archives. Never use archive names as filesystem paths. No reader cache API.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env=Platform.environment, root=env['COMIC_BENCH']!, name=env['COMIC_FILE']!;
  final snap='$root/snapshot', cache='$root/prepared-data';
  final watch=Stopwatch()..start(); double time()=>watch.elapsedMicroseconds/1e6;
  if(env['CBR_PREP']=='1') {
    await copyAndFingerprint('$root/$name',snap);
    final f=File(snap).openSync();final source=Source(f);
    final c=await CbzArchive.open(CbzFileSource(f,source.length));
    final order={for(final (i,p) in c.pages.indexed)p.path:i};
    await c.comicInfo();await c.close();
    final archive=RarArchive.open([source],limits:const RarLimits(maxTotalBytes:2*1024*1024*1024));
    await Directory(cache).create();final data=File('$cache/data').openSync(mode:FileMode.write);
    final sizes=List<List<int>?>.filled(order.length,null);
    for(final entry in archive.entries){final i=order[entry.name];if(i==null)continue;final b=entry.read(),s=imageSizeFromHeader(b)!;sizes[i]=[data.positionSync(),b.length,s.width,s.height];data.writeFromSync(b);}
    data.flushSync();data.closeSync();File('$cache/index').writeAsStringSync(jsonEncode(sizes),flush:true);f.closeSync();
    print('PREP ${jsonEncode({'file':name,'seconds':time(),'bytes':File('$cache/data').lengthSync()+File('$cache/index').lengthSync()})}');
  } else {
    // Include a fresh full-file identity check and snapshot copy, as before.
    await copyAndFingerprint('$root/$name',snap);final hashed=time();
    final sizes=jsonDecode(File('$cache/index').readAsStringSync()) as List;
    final f=File('$cache/data').openSync();
    Future<void> render(int i) async {final v=(sizes[i] as List).cast<int>();f.setPositionSync(v[0]);final b=f.readSync(v[1]);final s=imageSizeFromHeader(b)!;if(s.width!=v[2]||s.height!=v[3]||s.width*s.height>40000000)throw StateError('size');final c=await ui.instantiateImageCodec(b,targetWidth:s.width~/2,targetHeight:s.height~/2);final img=(await c.getNextFrame()).image;final rgba=await img.toByteData(format:ui.ImageByteFormat.rawStraightRgba);if(rgba?.lengthInBytes!=s.width*s.height)throw StateError('rgba');img.dispose();c.dispose();}
    final start=env['CBR_RESUME']=='1'?sizes.length*9~/10:0;
    await render(start);final first=time();await render(start+1);final next=time();await render(start==0?sizes.length*9~/10:0);
    print('CACHED ${jsonEncode({'file':name,'start':start+1,'hash':hashed,'first':first,'next':next-first,'jump':time()-next})}');f.closeSync();
  }
  await File(snap).delete();exit(0);
}
