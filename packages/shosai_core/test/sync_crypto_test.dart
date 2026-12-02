import 'package:test/test.dart';

import 'support/sync_key_vectors.dart';

void main() => registerSyncKeyVectors((name, body) => test(name, body));
