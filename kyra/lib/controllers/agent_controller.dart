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
      // LLM planner first (POST /plan); regex intercept below is only the
      // fallback for when the planner is unreachable.
      final plan = await _api.planGoal(backendUrl, goal);
      if (plan != null) {
        _log(
          StepLog.info(
            0,
            'Plan: ${plan.intentType} app=${plan.targetApp} query=${plan.query} '
            '(${plan.latencyMs.toStringAsFixed(0)}ms)',
          ),
        );
        final routed = await _routePlan(plan, goal);
        effectiveGoal = routed.goal;
        if (routed.done) {
          notified = true;
          return;
        }
      } else {
        _log(
          StepLog.info(0, 'Planner unavailable — using raw-goal heuristics'),
        );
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
      } // end planner-unavailable fallback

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

        // Fast path: a focused input + a search goal means type & submit now
        // instead of asking the CLICK-only model (it would just re-click the box).
        final searchQuery = _searchQuery(effectiveGoal);
        if (searchQuery != null && _hasFocusedEditable(tree)) {
          final ok = await _bridge.typeIntoFocusedInput(searchQuery);
          _log(
            StepLog(
              step: step,
              action: 'TYPE',
              success: ok,
              message: ok
                  ? 'COMPLETED — searched for "$searchQuery"'
                  : 'Failed to type search query into focused input',
              time: DateTime.now(),
            ),
          );
          await _notify(
            ok ? 'Kyra: Goal completed' : 'Kyra: Failed to type search query',
          );
          notified = true;
          break;
        }

        // Generic type/enter goal with a focused input: type (no submit), then
        // let the loop continue — the goal may still need a button tap next.
        final typeText = _typeText(effectiveGoal);
        if (typeText != null && _hasFocusedEditable(tree)) {
          final ok = await _bridge.typeIntoFocusedInput(
            typeText,
            submit: false,
          );
          _log(
            StepLog(
              step: step,
              action: 'TYPE',
              success: ok,
              message: ok
                  ? 'Typed "$typeText" into focused input'
                  : 'Failed to type into focused input',
              time: DateTime.now(),
            ),
          );
          if (!ok) {
            await _notify('Kyra: Failed to type into focused input');
            notified = true;
            break;
          }
          if (step < maxSteps && !_cancelled) {
            await Future.delayed(settleDelay);
          }
          continue;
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

  /// Routes a planner result. Returns (done, goal): done=true means the run
  /// is finished; otherwise the /act loop continues with goal as effectiveGoal.
  Future<({bool done, String goal})> _routePlan(
    ActionPlan plan,
    String rawGoal,
  ) async {
    final fallbackGoal = plan.subGoal ?? rawGoal;

    switch (plan.intentType) {
      case 'open_app':
        final app = plan.targetApp;
        if (app != null && await _bridge.launchApp(app)) {
          await _complete(1, 'COMPLETED — launched $app');
          return (done: true, goal: fallbackGoal);
        }
        return (done: false, goal: fallbackGoal);

      case 'web_search':
        final query = plan.query;
        if (query != null) {
          if (plan.targetApp != null) {
            await _bridge.launchApp(plan.targetApp!);
            await Future.delayed(const Duration(milliseconds: 800));
          }
          if (await _bridge.webSearch(query)) {
            await _complete(1, 'COMPLETED — web search: "$query"');
            return (done: true, goal: fallbackGoal);
          }
          return (done: false, goal: plan.subGoal ?? 'Search for $query');
        }
        return (done: false, goal: fallbackGoal);

      case 'media_play':
      case 'media_search':
        final app = plan.targetApp;
        final query = plan.query;
        if (app != null && query != null) {
          final result = await _bridge.mediaSearchInApp(
            app,
            query,
            autoPlay: plan.intentType == 'media_play',
          );
          if (result == 'opened_search' && plan.intentType == 'media_search') {
            await _complete(1, 'COMPLETED — opened $app search for "$query"');
            return (done: true, goal: fallbackGoal);
          }
          if (result != 'not_found') await _waitForAppReady();
        }
        return (done: false, goal: fallbackGoal);

      case 'ui_task':
        final app = plan.targetApp;
        if (app != null && !await _bridge.isAppInForeground(app)) {
          if (await _bridge.launchApp(app)) await _waitForAppReady();
        }
        return (done: false, goal: fallbackGoal);

      default:
        return (done: false, goal: fallbackGoal);
    }
  }

  Future<void> _complete(int step, String message) async {
    _log(
      StepLog(
        step: step,
        action: 'COMPLETE',
        success: true,
        message: message,
        time: DateTime.now(),
      ),
    );
    await _notify('Kyra: Goal completed');
  }

  /// Polls capture until a window is readable (app still starting otherwise).
  Future<void> _waitForAppReady() async {
    for (var i = 0; i < 6; i++) {
      try {
        await _bridge.captureUiTree();
        return;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  /// Extracts the query from "search (for) X (on google/chrome/the web)".
  String? _searchQuery(String goal) {
    final match = RegExp(
      r'\bsearch(?:\s+for)?\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(goal);
    if (match == null) return null;
    var query = match.group(1)!.trim();
    query = query
        .replaceAll(
          RegExp(r'\s+on\s+(google|chrome|the web)\s*$', caseSensitive: false),
          '',
        )
        .trim()
        .replaceAll(RegExp(r'^"|"$'), '')
        .trim();
    return query.isEmpty ? null : query;
  }

  /// Extracts text from "type/enter/write X (into …)".
  String? _typeText(String goal) {
    final match = RegExp(
      r'\b(?:type|enter|write)\s+(.+?)(?:\s+into\b.*)?$',
      caseSensitive: false,
    ).firstMatch(goal);
    final text = match?.group(1)?.trim().replaceAll(RegExp(r'^"|"$'), '');
    return (text == null || text.isEmpty) ? null : text;
  }

  bool _hasFocusedEditable(String tree) => tree
      .split('\n')
      .any(
        (line) =>
            line.contains('focused="true"') &&
            (line.startsWith('<input') || line.contains('editable="true"')),
      );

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
