import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../packages/shosai_core/test/support/sync_key_vectors.dart';

/// Physical lab only. Runs the identical pure Dart suite against packaged
/// OpenSSL. Does not import main.dart, open any store or render reader UI.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  registerSyncKeyVectors((name, body) => test(name, body));
}
