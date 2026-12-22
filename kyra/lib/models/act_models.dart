// Dart mirrors of kyra-backend/app/schemas.py — field names must not drift.

class ActRequest {
  final String goal;
  final String uiTree;
  final List<Map<String, dynamic>>? history;

  const ActRequest({required this.goal, required this.uiTree, this.history});

  Map<String, dynamic> toJson() => {
    'goal': goal,
    'ui_tree': uiTree,
    if (history != null && history!.isNotEmpty) 'history': history,
  };
}

class ActResponse {
  final String action;

  /// Null for non-node actions (SCROLL/OPEN_APP/BACK/HOME/WAIT/COMPLETE/DONE).
  final String? targetNodeId;

  /// TYPE action payload; null for non-TYPE actions.
  final String? text;
  final bool submit;
  final String? direction;
  final String? appName;
  final double latencyMs;
  final String model;

  const ActResponse({
    required this.action,
    this.targetNodeId,
    this.text,
    this.submit = false,
    this.direction,
    this.appName,
    required this.latencyMs,
    required this.model,
  });

  bool get isComplete => action == 'COMPLETE' || action == 'DONE';

  factory ActResponse.fromJson(Map<String, dynamic> json) => ActResponse(
    action: json['action'] as String,
    targetNodeId: json['target_node_id']?.toString(),
    text: json['text'] as String?,
    submit: json['submit'] as bool? ?? false,
    direction: json['direction'] as String?,
    appName: json['app_name'] as String?,
    latencyMs: (json['latency_ms'] as num).toDouble(),
    model: json['model'] as String? ?? '',
  );

  /// The action-only map the Kotlin service expects.
  Map<String, dynamic> toActionJson() => {
    'action': action,
    if (targetNodeId != null) 'target_node_id': targetNodeId,
    if (action == 'TYPE') ...{'text': text ?? '', 'submit': submit},
    if (action == 'SCROLL') ...{'direction': direction},
    if (action == 'OPEN_APP') ...{'app_name': appName},
  };
}

/// Mirror of kyra-backend POST /plan response.
class ActionPlan {
  final String intentType;
  final String? targetApp;
  final String? query;
  final String? subGoal;
  final double latencyMs;

  const ActionPlan({
    required this.intentType,
    this.targetApp,
    this.query,
    this.subGoal,
    this.latencyMs = 0,
  });

  factory ActionPlan.fromJson(Map<String, dynamic> json) => ActionPlan(
    intentType: json['intent_type'] as String,
    targetApp: json['target_app'] as String?,
    query: json['query'] as String?,
    subGoal: json['sub_goal'] as String?,
    latencyMs: (json['latency_ms'] as num?)?.toDouble() ?? 0,
  );
}

class HealthResponse {
  final String status;
  final String model;
  final bool inferenceOk;

  const HealthResponse({
    required this.status,
    required this.model,
    required this.inferenceOk,
  });

  factory HealthResponse.fromJson(Map<String, dynamic> json) => HealthResponse(
    status: json['status'] as String? ?? '',
    model: json['model'] as String? ?? '',
    inferenceOk: json['inference_ok'] as bool? ?? false,
  );
}

class StepLog {
  final int step;
  final String? action;
  final String? targetNodeId;
  final double? latencyMs;
  final bool? success;
  final String message;
  final DateTime time;

  const StepLog({
    required this.step,
    this.action,
    this.targetNodeId,
    this.latencyMs,
    this.success,
    required this.message,
    required this.time,
  });

  factory StepLog.info(int step, String message) =>
      StepLog(step: step, message: message, time: DateTime.now());
}
