import 'package:flutter/material.dart';

import '../models/act_models.dart';

/// Scrollable live execution log; auto-scrolls to the newest entry.
class StepLogList extends StatefulWidget {
  final List<StepLog> logs;

  const StepLogList({super.key, required this.logs});

  @override
  State<StepLogList> createState() => _StepLogListState();
}

class _StepLogListState extends State<StepLogList> {
  final _scrollController = ScrollController();

  @override
  void didUpdateWidget(StepLogList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.logs.length != oldWidget.logs.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.logs.isEmpty) {
      return const Center(
        child: Text('No steps yet — enter a goal and press Start.'),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      itemCount: widget.logs.length,
      itemBuilder: (context, i) {
        final log = widget.logs[i];
        final icon = switch (log.success) {
          true => const Icon(Icons.check_circle, color: Colors.green),
          false => const Icon(Icons.error, color: Colors.red),
          null => const Icon(Icons.info_outline, color: Colors.grey),
        };
        final title = log.action != null
            ? 'Step ${log.step} · ${log.action}${log.targetNodeId != null ? ' id=${log.targetNodeId}' : ''}'
                  '${log.latencyMs != null ? ' · ${log.latencyMs!.toStringAsFixed(0)}ms' : ''}'
            : 'Step ${log.step}';
        return ListTile(
          dense: true,
          leading: icon,
          title: Text(title),
          subtitle: Text(log.message),
        );
      },
    );
  }
}
