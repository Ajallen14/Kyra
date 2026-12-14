import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../controllers/agent_controller.dart';
import '../models/act_models.dart';
import '../services/accessibility_bridge.dart';
import '../services/kyra_api_service.dart';
import '../widgets/step_log_list.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _bridge = AccessibilityBridge();
  final _api = KyraApiService();
  late final AgentController _agent;

  final _goalCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _maxStepsCtrl = TextEditingController(text: '10');

  bool _serviceEnabled = false;
  HealthResponse? _health;
  String? _healthError;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _agent = AgentController(
      api: _api,
      bridge: _bridge,
      backendUrl: AppConfig.envUrl,
    );
    _agent.addListener(_onAgentChanged);
    _init();
  }

  Future<void> _init() async {
    final url = await AppConfig.loadBackendUrl();
    if (!mounted) return;
    setState(() {
      _urlCtrl.text = url;
      _agent.backendUrl = url;
    });
    await _refreshService();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _agent.removeListener(_onAgentChanged);
    _agent.dispose();
    _goalCtrl.dispose();
    _urlCtrl.dispose();
    _maxStepsCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Refresh the badge after returning from Accessibility Settings.
    if (state == AppLifecycleState.resumed) _refreshService();
  }

  void _onAgentChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshService() async {
    final enabled = await _bridge.isServiceEnabled();
    if (mounted) setState(() => _serviceEnabled = enabled);
  }

  Future<void> _saveAndCheck() async {
    final url = AppConfig.normalize(_urlCtrl.text);
    if (url.isEmpty) {
      _snack('Enter a backend URL first');
      return;
    }
    await AppConfig.saveBackendUrl(url);
    _agent.backendUrl = url;
    setState(() {
      _checking = true;
      _healthError = null;
    });
    try {
      final health = await _api.getHealth(url);
      if (mounted) setState(() => _health = health);
    } catch (e) {
      if (mounted) setState(() => _healthError = e.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _captureDebug() async {
    try {
      final tree = await _bridge.captureUiTree();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Captured UI tree'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(child: SelectableText(tree)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _start() async {
    if (!_serviceEnabled) {
      _snack('Enable the Kyra accessibility service first');
      return;
    }
    await AppConfig.saveBackendUrl(_urlCtrl.text);
    _agent.backendUrl = AppConfig.normalize(_urlCtrl.text);
    _agent.maxSteps = int.tryParse(_maxStepsCtrl.text) ?? 10;
    await _agent.run(_goalCtrl.text);
  }

  void _snack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final healthText = _checking
        ? 'Checking…'
        : _healthError != null
        ? 'Unreachable — $_healthError'
        : _health == null
        ? 'Not checked yet'
        : _health!.inferenceOk
        ? 'OK — model ${_health!.model} available'
        : 'Backend up, but model ${_health!.model} NOT available';

    return Scaffold(
      appBar: AppBar(title: const Text('Kyra Agent')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Scrollable controls: on small screens / with keyboard open they
            // shrink+scroll instead of overflowing (RenderFlex pixel overflow).
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.accessibility_new,
                        color: _serviceEnabled ? Colors.green : Colors.grey,
                      ),
                      title: Text(
                        _serviceEnabled
                            ? 'Accessibility service enabled'
                            : 'Accessibility service disabled',
                      ),
                      trailing: ElevatedButton(
                        onPressed: () => _bridge.openAccessibilitySettings(),
                        child: const Text('Enable Service'),
                      ),
                    ),
                    TextField(
                      controller: _urlCtrl,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'Backend URL',
                        hintText: 'http://192.168.x.x:8000',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        ElevatedButton(
                          onPressed: _checking ? null : _saveAndCheck,
                          child: const Text('Save & Check Health'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: Text(healthText)),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _goalCtrl,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Goal',
                        hintText: 'e.g. Click on Login',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        SizedBox(
                          width: 100,
                          child: TextField(
                            controller: _maxStepsCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Max steps',
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _agent.running ? null : _start,
                            icon: const Icon(Icons.play_arrow),
                            label: const Text('Start'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        ElevatedButton.icon(
                          onPressed: _agent.running ? _agent.stop : null,
                          icon: const Icon(Icons.stop),
                          label: const Text('Stop'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _captureDebug,
                      icon: const Icon(Icons.bug_report_outlined),
                      label: const Text('Test Capture UI Tree'),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 24),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Execution log',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            Expanded(child: StepLogList(logs: _agent.logs)),
          ],
        ),
      ),
    );
  }
}
