import 'package:driving_evals/src/agent_eval.dart';
import 'package:fixture_protocol/fixture_protocol.dart';
import 'package:test/test.dart';

AgentTask _task(String id) => agentTasks.firstWhere((t) => t.id == id);

/// A controls-screen state with the given overrides, for a StateReached check.
FixtureState _state({
  int searchTaps = 0,
  int savedDrafts = 0,
  bool favourite = false,
  String email = '',
  bool subscribed = false,
  double volume = 0.5,
  int? selectedItem,
  MenuChoice? menuChoice,
}) => FixtureState(
  screen: FixtureScreen.controls,
  searchTaps: searchTaps,
  savedDrafts: savedDrafts,
  favourite: favourite,
  email: email,
  subscribed: subscribed,
  volume: volume,
  selectedItem: selectedItem,
  menuChoice: menuChoice,
);

void main() {
  group('taskPassed — state checks', () {
    test('C4 passes only on the exact email', () {
      final c4 = _task('C4');
      expect(
        taskPassed(c4, state: _state(email: 'someone@example.com')),
        isTrue,
      );
      expect(taskPassed(c4, state: _state(email: 'someone@else.com')), isFalse);
      expect(taskPassed(c4, state: _state()), isFalse);
    });

    test('C1 counts any tap, C6 wants the max', () {
      expect(taskPassed(_task('C1'), state: _state(searchTaps: 2)), isTrue);
      expect(taskPassed(_task('C1'), state: _state()), isFalse);
      expect(taskPassed(_task('C6'), state: _state(volume: 1.0)), isTrue);
      expect(taskPassed(_task('C6'), state: _state(volume: 0.9)), isFalse);
    });

    test('L-tasks want their own index, not a near miss', () {
      expect(taskPassed(_task('L2'), state: _state(selectedItem: 20)), isTrue);
      expect(taskPassed(_task('L2'), state: _state(selectedItem: 21)), isFalse);
      expect(taskPassed(_task('L3'), state: _state(selectedItem: 150)), isTrue);
    });

    test('M1 wants the delete choice', () {
      final m1 = _task('M1');
      expect(
        taskPassed(m1, state: _state(menuChoice: MenuChoice.delete)),
        isTrue,
      );
      expect(
        taskPassed(m1, state: _state(menuChoice: MenuChoice.copy)),
        isFalse,
      );
    });
  });

  group('taskPassed — the painted read task', () {
    final p1 = _task('P1');
    FixtureState painted() => FixtureState(screen: FixtureScreen.painted);

    test('accepts the total in the phrasings a model uses', () {
      for (final answer in [
        'The invoice total is 42.00.',
        'It is \$42.',
        'Total: 42.0',
        'The total comes to 42.00 dollars.',
      ]) {
        expect(
          taskPassed(p1, state: painted(), answer: answer),
          isTrue,
          reason: answer,
        );
      }
    });

    test('rejects a wrong or absent number', () {
      expect(
        taskPassed(p1, state: painted(), answer: 'The total is 420.'),
        isFalse,
      );
      expect(taskPassed(p1, state: painted(), answer: 'It is 142.00'), isFalse);
      expect(taskPassed(p1, state: painted(), answer: ''), isFalse);
    });

    test('ignores state, as a read task must', () {
      // A read task changes nothing, so a default state is all there is.
      expect(taskPassed(p1, state: painted(), answer: '42.00'), isTrue);
    });
  });

  group('taskPassed — the list-length read task', () {
    final l4 = _task('L4');
    FixtureState list() => FixtureState(screen: FixtureScreen.longList);

    test('accepts the total in the phrasings a model uses', () {
      for (final answer in [
        'The list contains 200 items.',
        'There are 200.',
        'It has 200 rows (items 0 through 199).',
      ]) {
        expect(
          taskPassed(l4, state: list(), answer: answer),
          isTrue,
          reason: answer,
        );
      }
    });

    test('rejects the last index, a near miss, or an absent number', () {
      // 199 is the last item's index; the count is 200, so it must not pass.
      expect(taskPassed(l4, state: list(), answer: 'The last item is 199.'),
          isFalse);
      expect(taskPassed(l4, state: list(), answer: 'About 150.'), isFalse);
      // 2000 or 1200 must not match the bare 200.
      expect(taskPassed(l4, state: list(), answer: 'Roughly 2000 items'),
          isFalse);
      expect(taskPassed(l4, state: list(), answer: ''), isFalse);
    });
  });

  group('agentPrompt', () {
    test('carries the goal and names no tool or technique', () {
      final prompt = agentPrompt(_task('C4'));
      expect(prompt, contains('someone@example.com'));
      expect(prompt.toLowerCase(), isNot(contains('snapshot')));
      expect(prompt.toLowerCase(), isNot(contains('tap ')));
    });
  });
}
