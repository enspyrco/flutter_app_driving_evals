import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';

/// What one tool call returned, as the model would receive it.
final class ToolReply {
  const ToolReply({
    required this.texts,
    required this.pngs,
    required this.isError,
    required this.took,
  });

  final List<String> texts;

  /// Base64 image data, in the order returned.
  final List<String> pngs;
  final bool isError;
  final Duration took;

  String get text => texts.join('\n');

  /// The bytes the model is sent: text as UTF-8, images as base64.
  int get payloadBytes =>
      texts.fold(0, (n, t) => n + utf8.encode(t).length) +
      pngs.fold(0, (n, p) => n + p.length);
}

/// One MCP server, started as a process and spoken to over stdio.
final class McpSession {
  McpSession._(this._process, this._server, this.stderrLines);

  final Process _process;
  final ServerConnection _server;

  /// What the server wrote to stderr, for diagnosing a failed call.
  final List<String> stderrLines;

  static Future<McpSession> start(
    String executable,
    List<String> arguments,
  ) async {
    final process = await Process.start(executable, arguments);
    final stderrLines = <String>[];
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(stderrLines.add);
    final client = MCPClient(
      Implementation(name: 'driving_evals', version: '0.1.0'),
    );
    final server = client.connectServer(
      stdioChannel(input: process.stdout, output: process.stdin),
    );
    await server
        .initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: client.capabilities,
            clientInfo: client.implementation,
          ),
        )
        .timeout(const Duration(seconds: 60));
    server.notifyInitialized();
    return McpSession._(process, server, stderrLines);
  }

  Future<List<Tool>> tools() async =>
      (await _server.listTools(ListToolsRequest())).tools;

  Future<ToolReply> call(
    String tool, [
    Map<String, Object?> arguments = const {},
    Duration timeout = const Duration(minutes: 5),
  ]) async {
    final clock = Stopwatch()..start();
    final result = await _server
        .callTool(CallToolRequest(name: tool, arguments: arguments))
        .timeout(timeout);
    return ToolReply(
      texts: [
        for (final c in result.content)
          if (c.isText) (c as TextContent).text,
      ],
      pngs: [
        for (final c in result.content)
          if (c.isImage) (c as ImageContent).data,
      ],
      isError: result.isError ?? false,
      took: clock.elapsed,
    );
  }

  Future<void> close() async {
    try {
      await _server.shutdown().timeout(const Duration(seconds: 5));
    } on Object {
      // Killed below either way.
    }
    _process.kill();
  }
}
