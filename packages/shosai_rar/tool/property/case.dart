import 'dart:math';
import 'dart:typed_data';

import 'content.dart';

const propertyPassword = 'shosai-property-42';

class FileSpec {
  FileSpec(this.path, this.kind, this.size, this.seed);

  final String path;
  final ContentKind kind;
  final int size;
  final int seed;

  Uint8List bytes() => generateContent(kind, size, seed);

  FileSpec scaled(double factor) =>
      FileSpec(path, kind, max(0, (size * factor).round()), seed);
}

class CaseSpec {
  CaseSpec({
    required this.id,
    required this.rar5,
    required this.level,
    required this.solid,
    required this.volumeSize,
    required this.password,
    required this.encryptHeaders,
    required this.files,
    this.extraArgs = const [],
    this.expectUnsupported = false,
  });

  final String id;
  final bool rar5;
  final int level;
  final bool solid;
  final int? volumeSize;
  final String? password;
  final bool encryptHeaders;
  final List<FileSpec> files;
  final List<String> extraArgs;
  final bool expectUnsupported;

  String describe() =>
      '$id ${rar5 ? 'rar5' : 'rar4'} m=$level solid=$solid '
      'volume=${volumeSize ?? '-'} '
      '${password == null ? 'plain' : (encryptHeaders ? 'headers' : 'data')} '
      'files=${files.length}';

  CaseSpec withoutFile(int index) {
    if (files.length <= 1) return this;
    return CaseSpec(
      id: '$id-min',
      rar5: rar5,
      level: level,
      solid: solid,
      volumeSize: volumeSize,
      password: password,
      encryptHeaders: encryptHeaders,
      files: [
        for (var i = 0; i < files.length; i++)
          if (i != index) files[i],
      ],
      extraArgs: extraArgs,
      expectUnsupported: expectUnsupported,
    );
  }

  CaseSpec scaled(double factor) => CaseSpec(
    id: '$id-min',
    rar5: rar5,
    level: level,
    solid: solid,
    volumeSize: volumeSize,
    password: password,
    encryptHeaders: encryptHeaders,
    files: [for (final file in files) file.scaled(factor)],
    extraArgs: extraArgs,
    expectUnsupported: expectUnsupported,
  );

  static CaseSpec random(int seed) {
    final random = Random(seed);
    final rar5 = random.nextInt(4) != 0;
    final level = rar5 ? random.nextInt(6) : random.nextInt(5);
    final solid = random.nextInt(3) == 0;
    int? volumeSize;
    if (random.nextInt(4) == 0) {
      const sizes = [8 * 1024, 16 * 1024, 32 * 1024, 64 * 1024];
      volumeSize = sizes[random.nextInt(sizes.length)];
    }
    final encryption = random.nextInt(5);
    final password = encryption == 0 ? null : propertyPassword;
    final encryptHeaders = encryption == 2;

    final names = <String>[
      'a.bin',
      'notes.txt',
      'nested/page-01.bin',
      'nested/deeper/page 02.bin',
      'image.bmp',
      'sound.wav',
      'tool.bin',
      '空/page-03.bin',
      'empty.bin',
    ]..shuffle(random);
    final count = 1 + random.nextInt(5);
    final files = <FileSpec>[];
    // Keep recorded seeds reproducible when named recipes add content kinds.
    const kinds = [
      ContentKind.random,
      ContentKind.text,
      ContentKind.pattern,
      ContentKind.bitmap,
      ContentKind.audio,
      ContentKind.executable,
      ContentKind.empty,
    ];
    for (var i = 0; i < count; i++) {
      final kind = kinds[random.nextInt(kinds.length)];
      var size = switch (kind) {
        ContentKind.empty => 0,
        ContentKind.text => 200 + random.nextInt(80 * 1024),
        ContentKind.bitmap => 54 + 256 * 3 * 128,
        ContentKind.audio => 44 + 4 * 11025,
        ContentKind.executable => 4096 + random.nextInt(60 * 1024),
        _ => 64 + random.nextInt(90 * 1024),
      };
      if (volumeSize != null &&
          i == 0 &&
          kind != ContentKind.empty &&
          size <= volumeSize) {
        size = volumeSize + 1024;
      }
      files.add(FileSpec(names[i], kind, size, seed * 31 + i));
    }
    return CaseSpec(
      id: 'seed-$seed',
      rar5: rar5,
      level: level,
      solid: solid,
      volumeSize: volumeSize,
      password: password,
      encryptHeaders: encryptHeaders,
      files: files,
      expectUnsupported: false,
    );
  }

  static List<CaseSpec> matrix() {
    final files = <FileSpec>[
      FileSpec('hello.txt', ContentKind.text, 2600, 1),
      FileSpec('random.bin', ContentKind.random, 8192, 2),
      FileSpec('pattern.bin', ContentKind.pattern, 8192, 3),
      FileSpec('image.bmp', ContentKind.bitmap, 12342, 4),
      FileSpec('audio.wav', ContentKind.audio, 17684, 5),
      FileSpec('tool.bin', ContentKind.executable, 16384, 6),
      FileSpec('empty.bin', ContentKind.empty, 0, 7),
      FileSpec('空/page.txt', ContentKind.text, 1550, 8),
    ];
    final cases = <CaseSpec>[];
    for (final rar5 in [true, false]) {
      for (final level in [0, 3, 5]) {
        for (final solid in [false, true]) {
          for (final volume in [null, 8192]) {
            for (final encryption in ['plain', 'data', 'headers']) {
              final id =
                  'matrix-${rar5 ? 'r5' : 'r4'}-m$level'
                  '${solid ? '-solid' : ''}'
                  '${volume == null ? '' : '-vol'}'
                  '-$encryption';
              cases.add(
                CaseSpec(
                  id: id,
                  rar5: rar5,
                  level: level,
                  solid: solid,
                  volumeSize: volume,
                  password: encryption == 'plain' ? null : propertyPassword,
                  encryptHeaders: encryption == 'headers',
                  files: files,
                  extraArgs: !rar5 && level == 5 ? const ['-mct-'] : const [],
                  expectUnsupported: false,
                ),
              );
            }
          }
        }
      }
    }
    cases.add(
      CaseSpec(
        id: 'matrix-r5-bla',
        rar5: true,
        level: 3,
        solid: false,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: files,
        extraArgs: const ['-htb'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-r5-bla-encrypted',
        rar5: true,
        level: 3,
        solid: false,
        volumeSize: null,
        password: propertyPassword,
        encryptHeaders: false,
        files: files,
        extraArgs: const ['-htb'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-r5-bla-split',
        rar5: true,
        level: 3,
        solid: false,
        volumeSize: 8192,
        password: null,
        encryptHeaders: false,
        files: files,
        extraArgs: const ['-htb'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-r5-bla-encrypted-split',
        rar5: true,
        level: 3,
        solid: false,
        volumeSize: 8192,
        password: propertyPassword,
        encryptHeaders: false,
        files: files,
        extraArgs: const ['-htb'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-ppmd',
        rar5: false,
        level: 5,
        solid: false,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: [FileSpec('text.txt', ContentKind.text, 22277, 99)],
        extraArgs: const ['-mct+'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-ppmd-solid',
        rar5: false,
        level: 5,
        solid: true,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: [
          FileSpec('a.txt', ContentKind.text, 22277, 99),
          FileSpec('b.txt', ContentKind.text, 10000, 100),
        ],
        extraArgs: const ['-mct+'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-ppmd-mixed',
        rar5: false,
        level: 5,
        solid: true,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: [
          FileSpec('cover.bmp', ContentKind.bitmap, 300000, 4),
          FileSpec('info.nfo', ContentKind.text, 22277, 99),
          FileSpec('page.bmp', ContentKind.executable, 200000, 5),
          FileSpec('more.nfo', ContentKind.text, 40000, 101),
        ],
        extraArgs: const ['-mct', '-ds'],
      ),
    );
    cases.add(
      CaseSpec(
        id: 'matrix-ppmd-headers',
        rar5: false,
        level: 5,
        solid: false,
        volumeSize: null,
        password: propertyPassword,
        encryptHeaders: true,
        files: [FileSpec('text.txt', ContentKind.text, 22277, 99)],
        extraArgs: const ['-mct+'],
      ),
    );
    cases.addAll(ppmdAllocatorCases());
    cases.add(
      CaseSpec(
        id: 'matrix-r4-window64k',
        rar5: false,
        level: 3,
        solid: false,
        volumeSize: null,
        password: null,
        encryptHeaders: false,
        files: [
          FileSpec('window.txt', ContentKind.text, 602100, 123),
          FileSpec('large.bmp', ContentKind.bitmap, 300000, 4),
        ],
        extraArgs: const ['-md64k'],
      ),
    );
    return cases;
  }

  /// Also used to generate the committed allocator regression archives.
  static List<CaseSpec> ppmdAllocatorCases() => [
    CaseSpec(
      id: 'matrix-ppmd-allocator-solid',
      rar5: false,
      level: 5,
      solid: true,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [
        FileSpec('head.txt', ContentKind.smallAlphabet, 180000, 19),
        FileSpec('tail.txt', ContentKind.smallAlphabet, 50000, 20),
      ],
      extraArgs: const ['-mc6:1t+', '-md1m', '-ds'],
    ),
    CaseSpec(
      id: 'matrix-ppmd-rescale',
      rar5: false,
      level: 5,
      solid: false,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [FileSpec('skewed.txt', ContentKind.skewed, 24000, 19)],
      extraArgs: const ['-mc2:1t+', '-md1m'],
    ),
    CaseSpec(
      id: 'matrix-ppmd-shrink-policy',
      rar5: false,
      level: 5,
      solid: false,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [FileSpec('skewed.txt', ContentKind.skewed, 350000, 19)],
      extraArgs: const ['-mc4:1t+', '-md1m'],
    ),
    CaseSpec(
      id: 'matrix-ppmd-glue-frontier',
      rar5: false,
      level: 5,
      solid: false,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [FileSpec('alphabet.txt', ContentKind.alphabet64, 300000, 19)],
      extraArgs: const ['-mc2:1t+', '-md1m'],
    ),
    CaseSpec(
      id: 'matrix-ppmd-text-boundary',
      rar5: false,
      level: 5,
      solid: false,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [FileSpec('alphabet.txt', ContentKind.alphabet32, 700000, 20)],
      extraArgs: const ['-mc4:1t+', '-md1m'],
    ),
    CaseSpec(
      id: 'matrix-ppmd-glue-cap',
      rar5: false,
      level: 5,
      solid: false,
      volumeSize: null,
      password: null,
      encryptHeaders: false,
      files: [FileSpec('alphabet.txt', ContentKind.alphabet128, 1250000, 19)],
      extraArgs: const ['-mc2:16t+', '-md1m'],
    ),
  ];
}
