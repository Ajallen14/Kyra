import 'package:flutter_test/flutter_test.dart';
import 'package:kyra/models/act_models.dart';

void main() {
  test('ActRequest omits empty history, sends backend field names', () {
    final json = const ActRequest(
      goal: 'Click on Login',
      uiTree: '<node id="1"/>',
    ).toJson();
    expect(json, {'goal': 'Click on Login', 'ui_tree': '<node id="1"/>'});
  });

  test('ActResponse parses backend JSON and round-trips to action map', () {
    final response = ActResponse.fromJson({
      'action': 'CLICK',
      'target_node_id': '15',
      'latency_ms': 842.5,
      'model': 'kyra-qwen35',
    });
    expect(response.targetNodeId, '15');
    expect(response.latencyMs, 842.5);
    expect(response.toActionJson(), {
      'action': 'CLICK',
      'target_node_id': '15',
    });
  });

  test('COMPLETE response parses with null target and is terminal', () {
    final response = ActResponse.fromJson({
      'action': 'COMPLETE',
      'target_node_id': null,
      'latency_ms': 12.0,
      'model': 'kyra-qwen35',
    });
    expect(response.isComplete, isTrue);
    expect(response.targetNodeId, isNull);
    expect(response.toActionJson(), {'action': 'COMPLETE'});
  });

  test('TYPE response parses text/submit and round-trips', () {
    final response = ActResponse.fromJson({
      'action': 'TYPE',
      'target_node_id': null,
      'text': "today's weather",
      'submit': true,
      'latency_ms': 9.0,
      'model': 'kyra-qwen35',
    });
    expect(response.text, "today's weather");
    expect(response.toActionJson(), {
      'action': 'TYPE',
      'text': "today's weather",
      'submit': true,
    });
  });

  test('ActionPlan parses planner JSON', () {
    final plan = ActionPlan.fromJson({
      'intent_type': 'media_play',
      'target_app': 'Spotify',
      'query': 'malar song',
      'sub_goal': 'Play malar song',
      'latency_ms': 786.0,
    });
    expect(plan.intentType, 'media_play');
    expect(plan.targetApp, 'Spotify');
    expect(plan.query, 'malar song');
    expect(plan.subGoal, 'Play malar song');
  });
}
