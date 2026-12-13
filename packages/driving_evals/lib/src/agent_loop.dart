import 'dart:convert';
import 'dart:io';

import 'package:checked_json/checked_json.dart';
import 'package:dart_mcp/client.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';

import 'mcp_session.dart';

/// The agent loop: the model proposes tool calls, the harness runs them, and
/// the turns build up until the model answers without calling a tool. The
/// model is reached through [AsksModel], a seam the live runner fills with a
/// [ClaudeCodeDriver] over its socket and a test fills with a scripted fake,
/// so the loop's logic is proven without a seat.

/// Asks the model one call and returns what it replied, or why nothing did.
typedef AsksModel = Future<Outcome<ModelReply>> Function(ModelCall call);

/// Runs one call the model proposed and returns the result the model hears,
/// with the bytes that result carried — the observation cost, separate from
/// the model's own thinking.
typedef RunsOneCall = Future<({ToolResult result, int bytes})> Function(
  ToolCall call,
);

/// Why a run ended.
enum AgentStop {
  /// The model answered without calling a tool.
  finished,

  /// The model's own output ran into a token limit mid-reply.
  cutOff,

  /// The loop hit [RunAgent.maxTurns] with the model still calling tools.
  maxTurns,

  /// The driver could not run the call at all (no sign-in, bad request).
  nothingRan,

  /// A call started and may have half-run before it stopped.
  stoppedPartway,
}

/// The tokens a run spent, summed across its model turns the way the
/// model-agnostic vocabulary reports them.
final class AgentUsage {
  const AgentUsage({
    required this.input,
    required this.output,
    required this.cacheRead,
    required this.cacheCreation,
  });

  final int input;
  final int output;
  final int cacheRead;
  final int cacheCreation;

  int get total => input + output + cacheRead + cacheCreation;

  AgentUsage plus(ModelUsage? u) => u == null
      ? this
      : AgentUsage(
          input: input + u.input,
          output: output + u.output,
          cacheRead: cacheRead + u.cacheRead,
          cacheCreation: cacheCreation + (u.cacheCreation ?? 0),
        );

  static const zero = AgentUsage(
    input: 0,
    output: 0,
    cacheRead: 0,
    cacheCreation: 0,
  );
}

/// One tool call the model made, with the observation it heard back. This is
/// the field-usage record the observation-cost frontier is built from: it keeps
/// which tool was called with which arguments (so which refs the model actually
/// used), the full text the tool returned, and that text's byte cost. From a
/// run of these we can see which of a snapshot's elements the model acted on
/// and which it was shown for nothing — the raw material for pruning a tool's
/// observation down to what driving needs.
final class AgentCall {
  const AgentCall({
    required this.modelTurn,
    required this.name,
    required this.input,
    required this.observation,
    required this.bytes,
    required this.failed,
  });

  /// The model turn (1-based) this call was proposed on.
  final int modelTurn;

  /// The tool name as the model sent it.
  final String name;

  /// The arguments the model passed, e.g. `{ref: s12}`.
  final Map<String, Object?> input;

  /// The text the tool returned — the observation the model then read.
  final String observation;

  /// The bytes [observation] carried, the per-call observation cost.
  final int bytes;

  /// Whether the call came back as a failure rather than a result.
  final bool failed;

  Map<String, Object?> toJson() => {
    'modelTurn': modelTurn,
    'name': name,
    'input': input,
    'observation': observation,
    'bytes': bytes,
    'failed': failed,
  };
}

/// What one agent run spent and said. [answer] is the model's final text,
/// which a read task is graded on; [toolResultBytes] is the bytes the tool
/// results carried, the observation cost the token eval cares about; [trace] is
/// every call the model made, in order, for the field-usage analysis.
final class AgentRun {
  const AgentRun({
    required this.stop,
    required this.answer,
    required this.usage,
    required this.toolCalls,
    required this.modelTurns,
    required this.toolResultBytes,
    required this.trace,
  });

  final AgentStop stop;
  final String answer;
  final AgentUsage usage;
  final int toolCalls;
  final int modelTurns;
  final int toolResultBytes;
  final List<AgentCall> trace;
}

/// Drives [ask] through a task: start from [prompt], offer [tools], and each
/// time the model proposes calls, run them with [run] and feed the answers
/// back, until the model finishes or [maxTurns] model turns pass.
Future<AgentRun> runAgent({
  required AsksModel ask,
  required ModelSignInName signIn,
  required ModelName model,
  required String systemPrompt,
  required String prompt,
  required List<OfferedTool> tools,
  required RunsOneCall run,
  int maxTurns = 30,
}) async {
  final turns = <ModelTurn>[UserSaid(prompt)];
  final trace = <AgentCall>[];
  var usage = AgentUsage.zero;
  var toolCalls = 0;
  var toolResultBytes = 0;

  for (var modelTurns = 1; modelTurns <= maxTurns; modelTurns++) {
    final request = ModelRequest(tools: tools, turns: turns).encode();
    final outcome = await ask(
      ModelCall(
        signIn: signIn,
        model: model,
        systemPrompt: systemPrompt,
        request: request,
      ),
    );

    final AgentStop? stop;
    final String answer;
    switch (outcome) {
      case Ran(:final output):
        usage = usage.plus(output.usage);
        switch (output) {
          case ProposedToolCalls(:final text, :final calls):
            turns.add(AgentCalledTools(text: text, calls: calls));
            for (final call in calls) {
              final ran = await run(call);
              turns.add(ToolAnswered(callId: call.id, result: ran.result));
              toolCalls++;
              toolResultBytes += ran.bytes;
              final (observation, failed) = switch (ran.result) {
                ToolRan(:final text) => (text, false),
                ToolFailed(:final text) => (text, true),
                ToolRefused(:final why) => (why, true),
              };
              trace.add(
                AgentCall(
                  modelTurn: modelTurns,
                  name: call.name.asSent,
                  input: call.input.object,
                  observation: observation,
                  bytes: ran.bytes,
                  failed: failed,
                ),
              );
            }
            continue;
          case FinishedReply(:final text):
            stop = AgentStop.finished;
            answer = text;
          case CutOffReply(:final text):
            stop = AgentStop.cutOff;
            answer = text;
        }
      case NothingRan(:final why):
        stop = AgentStop.nothingRan;
        answer = why;
      case StoppedPartway(:final why):
        stop = AgentStop.stoppedPartway;
        answer = why;
    }

    return AgentRun(
      stop: stop,
      answer: answer,
      usage: usage,
      toolCalls: toolCalls,
      modelTurns: modelTurns,
      toolResultBytes: toolResultBytes,
      trace: trace,
    );
  }

  return AgentRun(
    stop: AgentStop.maxTurns,
    answer: '',
    usage: usage,
    toolCalls: toolCalls,
    modelTurns: maxTurns,
    toolResultBytes: toolResultBytes,
    trace: trace,
  );
}

/// The tool's MCP tools as the model-agnostic [OfferedTool] shape. A name the
/// vocabulary can't hold (over 64 characters, or an odd character) is dropped
/// rather than failing the whole offer — the model simply isn't shown it.
List<OfferedTool> offeredFrom(List<Tool> tools) => [
  for (final tool in tools)
    if (ToolName.parse(tool.name) case final name?)
      OfferedTool(
        name: name,
        description: tool.description ?? '',
        inputSchema: JsonObject.decode(jsonEncode(tool.inputSchema)),
      ),
];

/// The text a call to a re-used tool hears once its reuse is refused: the first
/// call ran, so the model has observed once and the server is emitting change
/// reports — this tells it to rely on those instead of observing again, so a
/// run that insists on re-observing fails cleanly while one that trusts the
/// change report succeeds. The re-snapshot trust measure.
String refusalForReuse(String toolName) =>
    'The $toolName tool can be used only once per run, and you have used it. '
    'Use the change report returned by each action instead.';

/// Allows the first call to each name in [refuseAfterFirstUse] and refuses
/// every later call to it, holding the per-name counts, so one instance serves
/// one run. The first snapshot is the opening observation the server needs to
/// set its diff baseline; refusing it would measure "no tree and no diffs",
/// not "diffs instead of re-snapshotting". Separated from the IO in [runAgainst]
/// so the allow-first-then-refuse decision is testable without an [McpSession].
final class RefusesReuse {
  RefusesReuse(this._refuseAfterFirstUse);

  final Set<String> _refuseAfterFirstUse;
  final _used = <String>{};

  /// The refusal result for a call to [name], or null when the call should run
  /// for real (not a refused name, or its first use this run).
  ({ToolResult result, int bytes})? forCall(CalledToolName name) {
    final asSent = name.asSent;
    if (!_refuseAfterFirstUse.contains(asSent)) return null;
    if (_used.add(asSent)) return null; // first use of this name: allow it
    final why = refusalForReuse(asSent);
    return (result: ToolRefused(why), bytes: utf8.encode(why).length);
  }
}

/// Runs each proposed call against [session] as a [ToolResult] the model hears,
/// except a refused re-use (a later call to a name in [refuseAfterFirstUse]),
/// which returns a [ToolRefused] without touching the session — the way reuse
/// of an offered tool (e.g. re-snapshotting) is denied cleanly so the model can
/// recover, instead of a withheld name reaching the driver and derailing the
/// run. An unknown name or an errored call is a [ToolFailed], never an
/// exception that sinks the run. A returned image can't ride in a text-only
/// tool result, so its presence is noted and its bytes still counted — the
/// reason the painted/vision task cannot be driven through this loop yet.
RunsOneCall runAgainst(
  McpSession session, {
  Set<String> refuseAfterFirstUse = const {},
}) {
  final refuser = RefusesReuse(refuseAfterFirstUse);
  return (call) async {
    final refused = refuser.forCall(call.name);
    if (refused != null) return refused;
    try {
      final reply = await session.call(call.name.asSent, call.input.object);
      final imageBytes = reply.pngs.fold(0, (n, p) => n + p.length);
      final text = reply.pngs.isEmpty
          ? reply.text
          : '${reply.text}\n[${reply.pngs.length} image(s), $imageBytes base64 '
                'bytes, not included: a tool result carries only text]';
      return (
        result: reply.isError ? ToolFailed(text) : ToolRan(text),
        bytes: reply.payloadBytes,
      );
    } on Object catch (e) {
      return (result: ToolFailed('${call.name.asSent} failed: $e'), bytes: 0);
    }
  };
}

/// Asks the driver listening on [socket] one [call] and returns the outcome,
/// over the one-call-per-connection protocol: write the call, close the
/// writing side, read the framed reply lines until the finishing one.
Future<Outcome<ModelReply>> askDriverAt(File socket, ModelCall call) async {
  final connection = await Socket.connect(
    InternetAddress(socket.path, type: InternetAddressType.unix),
    0,
  );
  connection.add(utf8.encode(jsonEncode(call.toJson())));
  await connection.flush();
  await connection.close();
  final answer = await utf8.decoder.bind(connection).join();
  for (final line in const LineSplitter().convert(answer)) {
    if (line.trim().isEmpty) continue;
    final message = decodeProgramMessage(
      jsonDecode(line),
      (json, _) => ReplyArriving.fromJson(json),
      (json, _) => ModelReply.fromJson(json),
    );
    if (message case Finished(:final outcome)) return outcome;
  }
  return const NothingRan('the driver sent no finishing reply');
}
