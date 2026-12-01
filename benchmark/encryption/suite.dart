// The benchmark reaches the bundled libcrypto that `shosai_core` already
// ships, without adding a dependency to the application for a measurement.
// ignore_for_file: depend_on_referenced_packages

/// What encrypting a reader's library on the device would cost, measured on
/// the libcrypto the application bundles. See the README beside this file.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:openssl3/evp.dart' as evp;
import 'package:openssl3/openssl3.dart' as ssl;

import 'chunk_cipher.dart';

/// [memoryMib] is how much each in-memory pass processes, [fileMib] the size
/// of the file written to device storage (0 skips those passes), [repeats]
/// how many times every pass runs.
typedef BenchmarkConfig = ({int memoryMib, int fileMib, int repeats});

const _mib = 1024 * 1024;

/// In-memory passes loop over one buffer of this size, so a phone never holds
/// the whole pass in memory.
const _lapBytes = 8 * _mib;

/// The chunk `shosai_core` hashes a book in when it fingerprints it.
const _hashChunkBytes = 256 * 1024;

/// The chunk proposed for stored books: small enough to open a page range
/// without the whole file.
const _chunkBytes = 64 * 1024;
const _largeChunkBytes = _mib;

/// The widest table row: a 32-column label, a number and its range.
const _lineWidth = 58;

const _recordBytes = 256;
const _recordRounds = 2000;
const _agreementRounds = 200;

const _ciphers = [
  (label: 'AES-GCM', algorithm: 'AES-256-GCM'),
  (label: 'ChaCha', algorithm: 'ChaCha20-Poly1305'),
];

const _memory = 'IN MEMORY';
const _file = 'FILE ON DEVICE STORAGE';
const _small = 'SMALL OPERATIONS';

/// Runs every pass [BenchmarkConfig.repeats] times, interleaved so heat and
/// background work spread across them, and returns a JSON-encodable report.
///
/// Blocks its isolate; run it off the UI isolate. [scratchPath] is a
/// directory this may create, fill and delete.
Map<String, Object?> runEncryptionBenchmark(
  BenchmarkConfig config,
  String scratchPath,
  void Function(String) progress,
) {
  if (config.memoryMib < 8 || config.memoryMib % 8 != 0) {
    throw ArgumentError.value(config.memoryMib, 'memoryMib', 'multiple of 8');
  }
  if (config.fileMib < 0 || config.repeats < 1) {
    throw ArgumentError('fileMib and repeats must not be negative or zero');
  }
  progress('preparing');
  final plain = evp.Random.bytes(_lapBytes);
  final opened = Uint8List(_lapBytes);
  final laps = config.memoryMib * _mib ~/ _lapBytes;
  final header = evp.Random.bytes(16);
  final scratch = Directory(scratchPath);
  final disposables = <ChunkCipher>[];
  ChunkCipher cipher(String algorithm, int chunkBytes) {
    final created = ChunkCipher(
      algorithm,
      key: evp.Random.privateBytes(32),
      noncePrefix: evp.Random.bytes(ChunkCipher.noncePrefixBytes),
      header: header,
      chunkBytes: chunkBytes,
    );
    disposables.add(created);
    return created;
  }

  try {
    final checks = <String, bool>{};
    final passes = <_Pass>[
      _Pass(_memory, 'SHA-256, 256K updates', 'MiB/s', () {
        return _hash(plain, laps);
      }),
    ];
    for (final (:label, :algorithm) in _ciphers) {
      checks.addAll(_check(label, algorithm, plain, header));
      for (final (name, bytes) in [
        ('64K', _chunkBytes),
        ('1M', _largeChunkBytes),
      ]) {
        final reused = _Reused(cipher(algorithm, bytes));
        passes.addAll([
          _Pass(_memory, '$label $name seal, reused ctx', 'MiB/s', () {
            return reused.seal(plain, laps);
          }),
          _Pass(_memory, '$label $name open, reused ctx', 'MiB/s', () {
            return reused.open(plain, opened, laps);
          }),
        ]);
      }
      final packaged = _Packaged(algorithm, header);
      passes.addAll([
        _Pass(_memory, '$label 64K seal, package API', 'MiB/s', () {
          return packaged.seal(plain, laps);
        }),
        _Pass(_memory, '$label 64K open, package API', 'MiB/s', () {
          return packaged.open(plain, opened, laps);
        }),
      ]);
    }
    if (config.fileMib > 0) {
      final files = _Files(scratch, plain, config.fileMib * _mib);
      passes.addAll([
        _Pass(_file, 'write + flush', 'MiB/s', files.write),
        _Pass(_file, 'copy + SHA-256 (import today)', 'MiB/s', files.copy),
      ]);
      for (final (:label, :algorithm) in _ciphers) {
        final chunked = cipher(algorithm, _chunkBytes);
        passes.addAll([
          _Pass(_file, '$label read, seal, write', 'MiB/s', () {
            return files.seal(chunked);
          }),
          _Pass(_file, '$label read, open, write', 'MiB/s', () {
            return files.open(chunked);
          }),
        ]);
      }
    }
    passes.addAll(_smallPasses(header));

    String? fileError;
    for (var repeat = 0; repeat < config.repeats; repeat++) {
      for (final pass in passes) {
        if (pass.section == _file && fileError != null) continue;
        progress('run ${repeat + 1} of ${config.repeats}: ${pass.label}');
        try {
          pass.runs.add(pass.run());
        } on FileSystemException catch (error) {
          // Storage running out must not cost the in-memory numbers.
          if (pass.section != _file) rethrow;
          fileError = '${error.message}: ${error.osError?.message ?? ''}';
        }
      }
    }
    return {
      'schema': 1,
      'valid': checks.values.every((passed) => passed),
      'environment': _environment(),
      'config': {
        'memoryMib': config.memoryMib,
        'fileMib': config.fileMib,
        'repeats': config.repeats,
      },
      'checks': checks,
      'fileError': fileError,
      'measurements': [
        for (final pass in passes)
          if (pass.runs.length == config.repeats)
            {
              'section': pass.section,
              'label': pass.label,
              'unit': pass.unit,
              'runs': pass.runs,
              'median': _median(pass.runs),
            },
      ],
    };
  } finally {
    for (final created in disposables) {
      created.dispose();
    }
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  }
}

/// The report as fixed-width lines for a screen or a log.
List<String> formatEncryptionReport(Map<String, Object?> report) {
  final environment = report['environment'] as Map<String, Object?>;
  final config = report['config'] as Map<String, Object?>;
  final checks = report['checks'] as Map<String, Object?>;
  final measurements = (report['measurements'] as List<Object?>)
      .cast<Map<String, Object?>>();
  final failed = [
    for (final MapEntry(:key, :value) in checks.entries)
      if (value != true) key,
  ];
  final lines = [
    for (final line in [
      'Shosai encryption benchmark',
      '${environment['os']} ${environment['osVersion']}',
      '${environment['processors']} processors, ${environment['mode']} build, '
          'Dart ${environment['dart']}',
      '${environment['openssl']}',
      '${environment['cpuInfo']}',
      '${config['memoryMib']} MiB in memory, ${config['fileMib']} MiB file, '
          '${config['repeats']} runs: median (lowest to highest)',
      if (environment['mode'] != 'release')
        'NOT A RELEASE BUILD: these numbers do not describe the shipped app',
      failed.isEmpty
          ? 'checks: all ${checks.length} passed'
          : 'CHECKS FAILED, NUMBERS ARE NOT VALID: ${failed.join(', ')}',
    ])
      ..._wrapped(line),
  ];
  String? section;
  for (final measurement in measurements) {
    if (measurement['section'] != section) {
      section = measurement['section'] as String;
      lines
        ..add('')
        ..add('$section, ${measurement['unit']}');
    }
    final runs = (measurement['runs'] as List<Object?>).cast<double>();
    final sorted = [...runs]..sort();
    lines.add(
      '${(measurement['label'] as String).padRight(32)}'
      '${_number(measurement['median'] as double).padLeft(7)}'
      '  (${_number(sorted.first)} to ${_number(sorted.last)})',
    );
  }
  if (report['fileError'] case final String error) {
    lines
      ..add('')
      ..add('$_file stopped: $error');
  }
  return lines;
}

/// [line] broken at spaces to the table's width: a wider line would shrink
/// the whole screen to fit it.
List<String> _wrapped(String line) {
  final lines = <String>[];
  var rest = line;
  while (rest.length > _lineWidth) {
    final space = rest.lastIndexOf(' ', _lineWidth);
    final cut = space > 0 ? space : _lineWidth;
    lines.add(rest.substring(0, cut));
    rest = rest.substring(cut).trimLeft();
  }
  return lines..add(rest);
}

final class _Pass {
  _Pass(this.section, this.label, this.unit, this.run);

  final String section;
  final String label;
  final String unit;
  final double Function() run;
  final runs = <double>[];
}

double _median(List<double> runs) {
  final sorted = [...runs]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

String _number(double value) =>
    value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

double _mibPerSecond(int bytes, Stopwatch elapsed) =>
    bytes /
    _mib /
    (elapsed.elapsedMicroseconds / Duration.microsecondsPerSecond);

void _expectSame(Uint8List actual, Uint8List expected, String what) {
  if (actual.length != expected.length) {
    throw StateError('$what: ${actual.length} bytes, not ${expected.length}');
  }
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) throw StateError('$what: differs at byte $i');
  }
}

double _hash(Uint8List plain, int laps) {
  final elapsed = Stopwatch()..start();
  final stream = evp.Digest.sha256.start();
  for (var lap = 0; lap < laps; lap++) {
    for (var at = 0; at < plain.length; at += _hashChunkBytes) {
      stream.update(Uint8List.sublistView(plain, at, at + _hashChunkBytes));
    }
  }
  stream.finish();
  elapsed.stop();
  return _mibPerSecond(laps * plain.length, elapsed);
}

/// Chunks through one [ChunkCipher]. Copying each chunk into and out of
/// native memory is inside the timing, because a caller holding Dart bytes
/// pays it.
final class _Reused {
  _Reused(this.cipher)
    : _sealed = Uint8List(
        _lapBytes ~/
            cipher.chunkBytes *
            (cipher.chunkBytes + ChunkCipher.tagBytes),
      );

  final ChunkCipher cipher;
  final Uint8List _sealed;
  var _next = 0;
  var _base = 0;

  double seal(Uint8List plain, int laps) {
    final chunk = cipher.chunkBytes;
    final sealedChunk = chunk + ChunkCipher.tagBytes;
    final chunks = plain.length ~/ chunk;
    final elapsed = Stopwatch()..start();
    for (var lap = 0; lap < laps; lap++) {
      _base = _next;
      for (var i = 0; i < chunks; i++) {
        cipher.input.setRange(0, chunk, plain, i * chunk);
        cipher.seal(_next++, chunk, last: false);
        _sealed.setRange(i * sealedChunk, (i + 1) * sealedChunk, cipher.output);
      }
    }
    elapsed.stop();
    return _mibPerSecond(laps * plain.length, elapsed);
  }

  /// Opens what the last lap of [seal] left behind, [laps] times over.
  double open(Uint8List plain, Uint8List opened, int laps) {
    final chunk = cipher.chunkBytes;
    final sealedChunk = chunk + ChunkCipher.tagBytes;
    final chunks = plain.length ~/ chunk;
    opened.fillRange(0, opened.length, 0);
    final elapsed = Stopwatch()..start();
    for (var lap = 0; lap < laps; lap++) {
      for (var i = 0; i < chunks; i++) {
        cipher.input.setRange(0, sealedChunk, _sealed, i * sealedChunk);
        if (cipher.open(_base + i, sealedChunk, last: false) != chunk) {
          throw StateError('${cipher.algorithm} rejected its own chunk');
        }
        opened.setRange(i * chunk, (i + 1) * chunk, cipher.output);
      }
    }
    elapsed.stop();
    _expectSame(opened, plain, '${cipher.algorithm} reused round trip');
    return _mibPerSecond(laps * plain.length, elapsed);
  }
}

/// Chunks through the package's `Aead` exactly as it is published: what the
/// application would get with no new native code.
final class _Packaged {
  _Packaged(String algorithm, this._header)
    : _aead = _aeadFor(algorithm, evp.Random.privateBytes(32)),
      _prefix = evp.Random.bytes(ChunkCipher.noncePrefixBytes);

  final evp.Aead _aead;
  final Uint8List _header;
  final Uint8List _prefix;
  final _boxes = <evp.SealedBox>[];
  var _next = 0;
  var _base = 0;

  double seal(Uint8List plain, int laps) {
    final elapsed = Stopwatch()..start();
    for (var lap = 0; lap < laps; lap++) {
      _base = _next;
      _boxes.clear();
      for (var at = 0; at < plain.length; at += _chunkBytes) {
        _boxes.add(
          _aead.seal(
            chunkNonce(_prefix, _next++, last: false),
            Uint8List.sublistView(plain, at, at + _chunkBytes),
            aad: _header,
          ),
        );
      }
    }
    elapsed.stop();
    return _mibPerSecond(laps * plain.length, elapsed);
  }

  double open(Uint8List plain, Uint8List opened, int laps) {
    opened.fillRange(0, opened.length, 0);
    final elapsed = Stopwatch()..start();
    for (var lap = 0; lap < laps; lap++) {
      for (var i = 0; i < _boxes.length; i++) {
        opened.setAll(
          i * _chunkBytes,
          _aead.open(
            chunkNonce(_prefix, _base + i, last: false),
            _boxes[i],
            aad: _header,
          ),
        );
      }
    }
    elapsed.stop();
    _expectSame(opened, plain, '${_aead.algorithm} package round trip');
    return _mibPerSecond(laps * plain.length, elapsed);
  }
}

evp.Aead _aeadFor(String algorithm, Uint8List key) => switch (algorithm) {
  'AES-256-GCM' => evp.Aead.aes256Gcm(key),
  'ChaCha20-Poly1305' => evp.Aead.chacha20Poly1305(key),
  _ => throw ArgumentError.value(algorithm, 'algorithm'),
};

/// Proves the reused-context loop is the same cipher as the package's `Aead`
/// and that both refuse a chunk that was changed, moved, or cut short.
Map<String, bool> _check(
  String label,
  String algorithm,
  Uint8List plain,
  Uint8List header,
) {
  const index = 5;
  final key = evp.Random.privateBytes(32);
  final prefix = evp.Random.bytes(ChunkCipher.noncePrefixBytes);
  final chunk = Uint8List.sublistView(plain, 0, _chunkBytes);
  final aead = _aeadFor(algorithm, key);
  final nonce = chunkNonce(prefix, index, last: false);
  final expected = aead.sealCombined(nonce, chunk, aad: header);
  final cipher = ChunkCipher(
    algorithm,
    key: key,
    noncePrefix: prefix,
    header: header,
    chunkBytes: _chunkBytes,
  );
  try {
    cipher.input.setRange(0, _chunkBytes, chunk);
    final sealedLength = cipher.seal(index, _chunkBytes, last: false);
    final sealed = Uint8List.fromList(
      Uint8List.sublistView(cipher.output, 0, sealedLength),
    );
    bool opens(Uint8List bytes, int at, {required bool last}) {
      cipher.input.setRange(0, bytes.length, bytes);
      final length = cipher.open(at, bytes.length, last: last);
      return length == _chunkBytes &&
          _same(Uint8List.sublistView(cipher.output, 0, length), chunk);
    }

    final tampered = Uint8List.fromList(sealed)..[_chunkBytes ~/ 2] ^= 1;
    bool packageRejects() {
      try {
        aead.openCombined(nonce, tampered, aad: header);
        return false;
      } on evp.AuthenticationException {
        return true;
      }
    }

    return {
      '$label reused = package': _same(sealed, expected),
      '$label round trip': opens(sealed, index, last: false),
      '$label rejects a changed chunk': !opens(tampered, index, last: false),
      '$label rejects a moved chunk': !opens(sealed, index + 1, last: false),
      '$label rejects a false ending': !opens(sealed, index, last: true),
      '$label package rejects a changed chunk': packageRejects(),
    };
  } finally {
    cipher.dispose();
  }
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Whole-file passes on the device's own storage. Every pass ends with a
/// flush, and reads come from files this just wrote, so the page cache may
/// serve them: the passes compare with one another, not with a cold read.
final class _Files {
  _Files(this._directory, this._plain, this._bytes)
    : _expected = _digestOfRepeated(_plain, _bytes);

  final Directory _directory;
  final Uint8List _plain;
  final int _bytes;
  final Uint8List _expected;

  File _named(String name) => File('${_directory.path}/$name');

  double write() {
    _directory.createSync(recursive: true);
    final elapsed = Stopwatch()..start();
    final output = _named('plain').openSync(mode: FileMode.writeOnly);
    try {
      for (var left = _bytes; left > 0; left -= _plain.length) {
        output.writeFromSync(_plain, 0, left < _plain.length ? left : null);
      }
      output.flushSync();
    } finally {
      output.closeSync();
    }
    elapsed.stop();
    return _mibPerSecond(_bytes, elapsed);
  }

  /// What importing a book costs today: one read, one hash, one write.
  double copy() {
    final buffer = Uint8List(_hashChunkBytes);
    final elapsed = Stopwatch()..start();
    final input = _named('plain').openSync();
    final output = _named('copy').openSync(mode: FileMode.writeOnly);
    final stream = evp.Digest.sha256.start();
    final Uint8List digest;
    try {
      for (var left = _bytes; left > 0;) {
        final read = _fill(input, buffer, left);
        left -= read;
        stream.update(Uint8List.sublistView(buffer, 0, read));
        output.writeFromSync(buffer, 0, read);
      }
      output.flushSync();
      digest = stream.finish();
    } finally {
      stream.dispose();
      input.closeSync();
      output.closeSync();
    }
    elapsed.stop();
    _expectSame(digest, _expected, 'copied file');
    _named('copy').deleteSync();
    return _mibPerSecond(_bytes, elapsed);
  }

  double seal(ChunkCipher cipher) {
    final elapsed = Stopwatch()..start();
    final input = _named('plain').openSync();
    final output = _named('sealed').openSync(mode: FileMode.writeOnly);
    try {
      var index = 0;
      for (var left = _bytes; left > 0;) {
        final read = _fill(
          input,
          cipher.input,
          _least(left, cipher.chunkBytes),
        );
        left -= read;
        final sealed = cipher.seal(index++, read, last: left == 0);
        output.writeFromSync(cipher.output, 0, sealed);
      }
      output.flushSync();
    } finally {
      input.closeSync();
      output.closeSync();
    }
    elapsed.stop();
    return _mibPerSecond(_bytes, elapsed);
  }

  /// Opens the file [seal] wrote with the same [cipher], then checks the
  /// result against the plaintext's hash outside the timing.
  double open(ChunkCipher cipher) {
    final sealedChunk = cipher.chunkBytes + ChunkCipher.tagBytes;
    final sealed = _named('sealed');
    final elapsed = Stopwatch()..start();
    final input = sealed.openSync();
    final output = _named('opened').openSync(mode: FileMode.writeOnly);
    try {
      var index = 0;
      for (var left = sealed.lengthSync(); left > 0;) {
        final read = _fill(input, cipher.input, _least(left, sealedChunk));
        left -= read;
        final opened = cipher.open(index++, read, last: left == 0);
        if (opened < 0) {
          throw StateError('${cipher.algorithm} rejected its own file');
        }
        output.writeFromSync(cipher.output, 0, opened);
      }
      output.flushSync();
    } finally {
      input.closeSync();
      output.closeSync();
    }
    elapsed.stop();
    _expectSame(
      _digestOfFile(_named('opened')),
      _expected,
      '${cipher.algorithm} file round trip',
    );
    _named('opened').deleteSync();
    sealed.deleteSync();
    return _mibPerSecond(_bytes, elapsed);
  }
}

int _least(int a, int b) => a < b ? a : b;

/// Reads until [buffer] holds [wanted] bytes, or the file ends.
int _fill(RandomAccessFile input, Uint8List buffer, int wanted) {
  final end = _least(wanted, buffer.length);
  var filled = 0;
  while (filled < end) {
    final read = input.readIntoSync(buffer, filled, end);
    if (read == 0) throw StateError('The benchmark file ended early');
    filled += read;
  }
  return filled;
}

Uint8List _digestOfRepeated(Uint8List lap, int bytes) {
  final stream = evp.Digest.sha256.start();
  for (var left = bytes; left > 0; left -= lap.length) {
    stream.update(
      left < lap.length ? Uint8List.sublistView(lap, 0, left) : lap,
    );
  }
  return stream.finish();
}

Uint8List _digestOfFile(File file) {
  final buffer = Uint8List(_hashChunkBytes);
  final input = file.openSync();
  final stream = evp.Digest.sha256.start();
  try {
    while (true) {
      final read = input.readIntoSync(buffer);
      if (read == 0) return stream.finish();
      stream.update(Uint8List.sublistView(buffer, 0, read));
    }
  } finally {
    stream.dispose();
    input.closeSync();
  }
}

/// The per-record and per-device work sync would do, through the package as
/// published: a synced record, deriving a key, unlocking the library key
/// with a recovery key, and the key agreement behind pairing a device.
List<_Pass> _smallPasses(Uint8List header) {
  final record = evp.Random.bytes(_recordBytes);
  final prefix = evp.Random.bytes(ChunkCipher.noncePrefixBytes);
  final salt = evp.Random.bytes(16);
  final recoveryKey = evp.Random.privateBytes(32);
  final libraryKey = evp.Random.privateBytes(32);
  const info = [115, 104, 111, 115, 97, 105]; // "shosai"
  final passes = <_Pass>[];
  var next = 0;
  double microsEach(int rounds, void Function() body) {
    final elapsed = Stopwatch()..start();
    for (var i = 0; i < rounds; i++) {
      body();
    }
    elapsed.stop();
    return elapsed.elapsedMicroseconds / rounds;
  }

  Uint8List wrappingKey() =>
      evp.Hkdf.derive(ikm: recoveryKey, length: 32, salt: salt, info: info);

  for (final (:label, :algorithm) in _ciphers) {
    final aead = _aeadFor(algorithm, evp.Random.privateBytes(32));
    final fixedNonce = chunkNonce(prefix, 0xffffffff, last: true);
    final sealed = aead.seal(fixedNonce, record, aad: header);
    final lockNonce = evp.Random.bytes(ChunkCipher.nonceBytes);
    final locked = _aeadFor(
      algorithm,
      wrappingKey(),
    ).seal(lockNonce, libraryKey, aad: header);
    passes.addAll([
      _Pass(_small, '$label seal 256 B record', 'microseconds each', () {
        return microsEach(_recordRounds, () {
          aead.seal(
            chunkNonce(prefix, next++, last: true),
            record,
            aad: header,
          );
        });
      }),
      _Pass(_small, '$label open 256 B record', 'microseconds each', () {
        late Uint8List opened;
        final micros = microsEach(_recordRounds, () {
          opened = aead.open(fixedNonce, sealed, aad: header);
        });
        _expectSame(opened, record, '$algorithm record round trip');
        return micros;
      }),
      _Pass(_small, '$label unlock library key', 'microseconds each', () {
        late Uint8List unlocked;
        final micros = microsEach(_recordRounds, () {
          unlocked = _aeadFor(
            algorithm,
            wrappingKey(),
          ).open(lockNonce, locked, aad: header);
        });
        _expectSame(unlocked, libraryKey, '$algorithm unlock');
        return micros;
      }),
    ]);
  }
  final ours = evp.X25519.keyPair();
  final theirs = evp.X25519.keyPair();
  passes.addAll([
    _Pass(_small, 'HKDF-SHA-256 derive 32 B', 'microseconds each', () {
      return microsEach(_recordRounds, wrappingKey);
    }),
    _Pass(_small, 'X25519 key pair', 'microseconds each', () {
      return microsEach(_agreementRounds, evp.X25519.keyPair);
    }),
    _Pass(_small, 'X25519 agree', 'microseconds each', () {
      return microsEach(_agreementRounds, () {
        evp.X25519.agree(ours.privateKey, theirs.publicKey);
      });
    }),
  ]);
  return passes;
}

Map<String, Object?> _environment() {
  final capabilities = ssl.OpenSSLCapabilities.instance;
  return {
    'os': Platform.operatingSystem,
    'osVersion': Platform.operatingSystemVersion,
    'processors': Platform.numberOfProcessors,
    'dart': Platform.version.split(' ').first,
    'mode': const bool.fromEnvironment('dart.vm.product')
        ? 'release'
        : const bool.fromEnvironment('dart.vm.profile')
        ? 'profile'
        : 'debug',
    'openssl': capabilities.versionString,
    // Names the processor features libcrypto found; an assembly-free build
    // reports none, and its AES is several times slower.
    'cpuInfo': ssl.OpenSSL_version(
      ssl.OPENSSL_CPU_INFO,
    ).cast<Utf8>().toDartString(),
    'opensslBuild': capabilities.buildInfo,
  };
}
