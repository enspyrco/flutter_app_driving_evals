import 'dart:convert';
import 'package:driving_evals/src/mcp_session.dart';

Future<void> main(List<String> args) async {
  final s = await McpSession.start(args.first, args.skip(1).toList());
  for (final t in await s.tools()) {
    print('## ${t.name}\n${t.description}\n${jsonEncode(t.inputSchema)}\n');
  }
  await s.close();
}
