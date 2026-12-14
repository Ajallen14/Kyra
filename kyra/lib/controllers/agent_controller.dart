import 'package:flutter/foundation.dart';

import '../models/act_models.dart';
import '../services/accessibility_bridge.dart';
import '../services/kyra_api_service.dart';

/// Runs the observe → think → act loop against kyra-backend.
class AgentController extends ChangeNotifier {
  AgentController({
    required this._api,
    required this._bridge,
    required this.backendUrl,
  });

  final KyraApiService _api;
  final AccessibilityBridge _bridge;

  String backendUrl;
  int maxSteps = 10;
  Duration settleDelay = const Duration(milliseconds: 1200);

  final List<StepLog> logs = [];
  final List<Map<String, dynamic>> _history = [];

  bool _running = false;
  bool _cancelled = false;

  bool get running => _running;

  /// Actions executed this run (kept locally; deliberately not sent to the model —
  /// training prompts contain no history, and changing the prompt format hurts accuracy).
  List<Map<String, dynamic>> get history => List.unmodifiable(_history);

  void stop() => _cancelled = true;

  Future<void> run(String goal) async {
    if (_running || goal.trim().isEmpty) return;
    _running = true;
    _cancelled = false;
    _history.clear();
    logs.clear();
    notifyListeners();

    var notified = false;
    var effectiveGoal = goal;
    String? lastActionKey;
    var repeatCount = 0;
    try {
      // Fast path: "open <app>" launches the app directly instead of hunting
      // for its icon in a UI tree. Compound goals continue with the remainder.
      final launchMatch = RegExp(
        r'^\s*(open|launch)\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(goal.trim());
      if (launchMatch != null) {
        final rest = launchMatch.group(2)!.trim();
        final andSplit = RegExp(
          r'^(.+?)\s+and\s+(.+)$',
          caseSensitive: false,
        ).firstMatch(rest);
        final appName = (andSplit?.group(1) ?? rest).trim();
        final remainder = andSplit?.group(2)?.trim();

        if (await _bridge.launchApp(appName)) {
          if (remainder == null) {
            _log(
              StepLog(
                step: 1,
                action: 'COMPLETE',
                success: true,
                message: 'COMPLETED — launched $appName',
                time: DateTime.now(),
              ),
            );
            await _notify('Kyra: Goal completed');
            return;
          }
          _log(
            StepLog.info(0, 'Launched $appName; continuing with: $remainder'),
          );
          effectiveGoal = remainder;
          await Future.delayed(const Duration(milliseconds: 1500));
        } else {
          _log(
            StepLog.info(
              0,
              'App not found: $appName — falling back to UI loop',
            ),
          );
        }
      }

      // Hide Kyra so the agent observes/acts on the target app, not this UI.
      await _bridge.moveTaskToBack();

      for (var step = 1; step <= maxSteps; step++) {
        if (_cancelled) {
          _log(StepLog.info(step, 'Stopped by user'));
          notified = true; // user is watching; no toast needed
          break;
        }

        // Observe.
        final String tree;
        try {
          tree = await _bridge.captureUiTree();
        } catch (e) {
          _log(
            StepLog(
              step: step,
              success: false,
              message: 'Observe failed: $e',
              time: DateTime.now(),
            ),
          );
          await _notify('Kyra: Failed to capture the screen');
          notified = true;
          break;
        }

        // Client-side completion: switch already in the goal's desired state.
        // (The CLICK-only model cannot emit COMPLETE yet — see _goalSatisfied.)
        if (_goalSatisfied(tree, effectiveGoal)) {
          _log(
            StepLog(
              step: step,
              action: 'COMPLETE',
              success: true,
              message:
                  'COMPLETED — goal already satisfied (toggle in desired state)',
              time: DateTime.now(),
            ),
          );
          await _notify('Kyra: Goal completed');
          notified = true;
          break;
        }

        // Think.
        final ActResponse response;
        try {
          response = await _api.act(
            backendUrl,
            ActRequest(goal: effectiveGoal, uiTree: tree),
          );
        } catch (e) {
          _log(
            StepLog(
              step: step,
              success: false,
              message: 'Backend failed: $e',
              time: DateTime.now(),
            ),
          );
          await _notify('Kyra: Backend error');
          notified = true;
          break;
        }

        // Backend terminal action (future model): stop without executing.
        if (response.isComplete) {
          _log(
            StepLog(
              step: step,
              action: 'COMPLETE',
              latencyMs: response.latencyMs,
              success: true,
              message: 'COMPLETED — model reported the goal is done',
              time: DateTime.now(),
            ),
          );
          await _notify('Kyra: Goal completed');
          notified = true;
          break;
        }

        if (_cancelled) {
          _log(
            StepLog.info(step, 'Stopped before executing ${response.action}'),
          );
          notified = true;
          break;
        }

        // Stagnation guard: same action+target 3x in a row means the taps aren't
        // changing the screen (e.g. target not actually clickable/visible).
        final actionKey = '${response.action}:${response.targetNodeId}';
        if (actionKey == lastActionKey) {
          repeatCount++;
        } else {
          lastActionKey = actionKey;
          repeatCount = 1;
        }
        if (repeatCount >= 3) {
          _log(
            StepLog(
              step: step,
              action: response.action,
              targetNodeId: response.targetNodeId,
              latencyMs: response.latencyMs,
              success: false,
              message: 'Stopped: agent stuck repeating the same action',
              time: DateTime.now(),
            ),
          );
          await _notify(
            'Kyra: Stopped — agent stuck repeating the same action',
          );
          notified = true;
          break;
        }

        // Act.
        final result = await _bridge.executeAction(response.toActionJson());
        _history.add(response.toActionJson());
        _log(
          StepLog(
            step: step,
            action: response.action,
            targetNodeId: response.targetNodeId,
            latencyMs: response.latencyMs,
            success: result.success,
            message: result.message,
            time: DateTime.now(),
          ),
        );
        if (!result.success) {
          await _notify('Kyra: Action failed at step $step');
          notified = true;
          break;
        }

        if (step < maxSteps && !_cancelled) {
          await Future.delayed(settleDelay);
        }
      }

      // Ran out of steps without completion — never fail silently in the background.
      if (!notified && !_cancelled) {
        _log(
          StepLog(
            step: maxSteps,
            success: false,
            message:
                'Reached max steps ($maxSteps) without completing the goal',
            time: DateTime.now(),
          ),
        );
        await _notify('Kyra: Stopped after max steps');
      }
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  /// Toast + bring Kyra back to the foreground so the user sees the outcome.
  Future<void> _notify(String message) async {
    try {
      await _bridge.showToast(message);
    } catch (_) {
      // best effort — the log entry already records the outcome
    }
    try {
      await _bridge.bringAppToFront();
    } catch (_) {
      // best effort
    }
  }

  /// True when a toggle relevant to the goal is already in the desired state.
  ///
  /// shortcut: heuristic over the serialized tree — goal must be phrased
  /// "turn on/off THING" and a `checked="…"` node with THING in its own or a
  /// neighbouring line must match. Upgrade to a model-emitted COMPLETE once the
  /// model is retrained with terminal actions.
  bool _goalSatisfied(String tree, String goal) {
    final lower = goal.toLowerCase();
    final bool desired;
    if (RegExp(r'\b(turn on|switch on|enable)\b').hasMatch(lower)) {
      desired = true;
    } else if (RegExp(r'\b(turn off|switch off|disable)\b').hasMatch(lower)) {
      desired = false;
    } else {
      return false;
    }

    final phrase = lower
        .replaceAll(
          RegExp(r'\b(turn on|switch on|turn off|switch off|enable|disable)\b'),
          ' ',
        )
        .replaceAll(
          RegExp(r'\b(please|the|a|an|setting|settings|toggle|switch)\b'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (phrase.isEmpty) return false;

    final lines = tree.split('\n');
    final checkedRe = RegExp(r'checked="(true|false)"');
    for (var i = 0; i < lines.length; i++) {
      final match = checkedRe.firstMatch(lines[i]);
      if (match == null || (match.group(1) == 'true') != desired) continue;
      final from = i - 2 < 0 ? 0 : i - 2;
      final to = i + 3 > lines.length ? lines.length : i + 3;
      if (lines.sublist(from, to).join('\n').toLowerCase().contains(phrase)) {
        return true;
      }
    }
    return false;
  }

  void _log(StepLog entry) {
    logs.add(entry);
    notifyListeners();
  }
}
