import 'package:checked_json/checked_json.dart';
import 'package:dart_mcp/client.dart';
import 'package:driving_evals/src/agent_loop.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:test/test.dart';

final _signIn = ModelSignInName.parse('seat')!;
final _model = ModelName.parse('test-model')!;

OfferedTool _tapTool() => OfferedTool(
  name: ToolName.parse('tap')!,
  description: 'tap a ref',
  inputSchema: JsonObject.of({'type': 'object'}),
);

ToolCall _tap(String id) => ToolCall(
  id: ToolCallId.parse(id)!,
  name: CalledToolName.fromSent('tap'),
  input: ToolInput.parse('{"ref":"s12"}')!,
);

ModelUsage _usage(int input, int output) =>
    ModelUsage(input: input, cacheRead: 0, output: output);

/// An [AsksModel] that replies with [replies] in order, recording each call it
/// is asked. Past the end it repeats the last reply.
AsksModel _scripted(List<Outcome<ModelReply>> replies, {List<ModelCall>? seen}) {
  var i = 0;
  return (call) async {
    seen?.add(call);
    final reply = replies[i < replies.length ? i : replies.length - 1];
    i++;
    return reply;
  };
}

/// A tool runner that always answers [text] and reports [bytes].
RunsOneCall _answers(String text, {int bytes = 10}) =>
    (call) async => (result: ToolRan(text), bytes: bytes);

void main() {
  group('runAgent', () {
    test('runs a proposed call, feeds the result back, finishes', () async {
      final seen = <ModelCall>[];
      final ask = _scripted([
        Ran(
          ProposedToolCalls(
            text: 'tapping',
            calls: [_tap('toolu_1')],
            usage: _usage(100, 10),
          ),
        ),
        Ran(FinishedReply(text: 'done', usage: _usage(200, 5))),
      ], seen: seen);

      final run = await runAgent(
        ask: ask,
        signIn: _signIn,
        model: _model,
        systemPrompt: 'sys',
        prompt: 'do it',
        tools: [_tapTool()],
        run: _answers('ok', bytes: 42),
      );

      expect(run.stop, AgentStop.finished);
      expect(run.answer, 'done');
      expect(run.toolCalls, 1);
      expect(run.modelTurns, 2);
      expect(run.toolResultBytes, 42);
      // Usage sums across both model turns.
      expect(run.usage.total, 100 + 10 + 200 + 5);

      // The trace records the call: its turn, name, args, observation and cost.
      expect(run.trace, hasLength(1));
      final traced = run.trace.single;
      expect(traced.modelTurn, 1);
      expect(traced.name, 'tap');
      expect(traced.input['ref'], 's12');
      expect(traced.observation, 'ok');
      expect(traced.bytes, 42);
      expect(traced.failed, isFalse);

      // The second request carries the call and its answer as turns.
      expect(seen, hasLength(2));
      final secondTurns = ModelRequest.decode(seen[1].request).turns;
      expect(secondTurns.map((t) => t.runtimeType.toString()), [
        'UserSaid',
        'AgentCalledTools',
        'ToolAnswered',
      ]);
      final answered = secondTurns.whereType<ToolAnswered>().single;
      expect(answered.callId, ToolCallId.parse('toolu_1'));
      expect((answered.result as ToolRan).text, 'ok');
    });

    test('stops at maxTurns when the model never finishes', () async {
      var n = 0;
      final run = await runAgent(
        ask: (call) async =>
            Ran(ProposedToolCalls(text: '', calls: [_tap('toolu_${n++}')])),
        signIn: _signIn,
        model: _model,
        systemPrompt: 'sys',
        prompt: 'go',
        tools: [_tapTool()],
        run: _answers('ok'),
        maxTurns: 3,
      );
      expect(run.stop, AgentStop.maxTurns);
      expect(run.modelTurns, 3);
      expect(run.toolCalls, 3);
    });

    test('a driver that could not run surfaces as nothingRan', () async {
      final run = await runAgent(
        ask: _scripted([const NothingRan('no sign-in seat')]),
        signIn: _signIn,
        model: _model,
        systemPrompt: 'sys',
        prompt: 'go',
        tools: [_tapTool()],
        run: _answers('ok'),
      );
      expect(run.stop, AgentStop.nothingRan);
      expect(run.answer, 'no sign-in seat');
      expect(run.toolCalls, 0);
    });

    test('a cut-off reply is reported as such', () async {
      final run = await runAgent(
        ask: _scripted([Ran(CutOffReply(text: 'half', usage: _usage(9, 9)))]),
        signIn: _signIn,
        model: _model,
        systemPrompt: 'sys',
        prompt: 'go',
        tools: [_tapTool()],
        run: _answers('ok'),
      );
      expect(run.stop, AgentStop.cutOff);
      expect(run.answer, 'half');
    });
  });

  group('offeredFrom', () {
    test('converts MCP tools, keeping name, description and schema', () {
      final tools = [
        Tool.fromMap({
          'name': 'snapshot',
          'description': 'see the screen',
          'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
        }),
      ];
      final offered = offeredFrom(tools);
      expect(offered, hasLength(1));
      expect(offered.single.name.value, 'snapshot');
      expect(offered.single.description, 'see the screen');
      expect(offered.single.inputSchema.string('type'), 'object');
    });

    test('drops a tool whose name the vocabulary cannot hold', () {
      final tools = [
        Tool.fromMap({
          'name': 'a.dotted.name',
          'description': 'd',
          'inputSchema': {'type': 'object'},
        }),
      ];
      expect(offeredFrom(tools), isEmpty);
    });

  });

  group('RefusesReuse', () {
    CalledToolName named(String name) => CalledToolName.fromSent(name);

    test('allows the first call to a refused name, refuses later ones', () {
      final refuser = RefusesReuse({'snapshot'});
      // First snapshot is the opening observation — it runs for real.
      expect(refuser.forCall(named('snapshot')), isNull);
      // Every re-snapshot is refused, recoverably.
      final again = refuser.forCall(named('snapshot'));
      expect(again, isNotNull);
      expect(again!.result, isA<ToolRefused>());
      expect((again.result as ToolRefused).why, refusalForReuse('snapshot'));
      // The refusal text is an observation the model reads, so it has a cost.
      expect(again.bytes, refusalForReuse('snapshot').length);
      // Still refused on the third call.
      expect(refuser.forCall(named('snapshot')), isNotNull);
    });

    test('never refuses a name that is not in the set', () {
      final refuser = RefusesReuse({'snapshot'});
      expect(refuser.forCall(named('tap')), isNull);
      expect(refuser.forCall(named('tap')), isNull);
    });

    test('an empty set refuses nothing, even on reuse', () {
      final refuser = RefusesReuse(const {});
      expect(refuser.forCall(named('snapshot')), isNull);
      expect(refuser.forCall(named('snapshot')), isNull);
    });
  });
}
