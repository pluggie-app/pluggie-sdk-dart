// ignore_for_file: avoid_print
import 'package:pluggie/pluggie.dart';

Future<void> main() async {
  final pluggie = PluggieClient(
    url: 'https://api.example.com',
    environment: 'production',
    publishableKey: 'plg_pk_replace_me',
  );
  final result =
      await pluggie.auth.signIn(email: 'ada@example.com', password: 'secret');
  if (result is SignedIn) {
    final page =
        await pluggie.collection('posts').list(const ListQuery(limit: 5));
    print('${result.user.email} sees ${page.data.length} posts');
  }
  await pluggie.close();
}
