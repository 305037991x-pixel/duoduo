import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/providers/providers.dart';
import '../../services/gateway_client.dart';
import '../../services/openai_service.dart';
import 'qr_login_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _Settings();
}

class _Settings extends ConsumerState<SettingsScreen> {
  final url = TextEditingController(),
      token = TextEditingController(),
      base = TextEditingController(),
      model = TextEditingController(),
      key = TextEditingController();
  bool direct = false, ready = false, busy = false;
  String provider = '', status = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    for (final c in [url, token, base, model, key]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    await config();
    if (!mounted) return;
    url.text = prefs.getString('gateway_url') ?? GatewayClient.defaultUrl;
    token.text = prefs.getString('gateway_token') ?? '';
    direct = prefs.getBool('direct_mode') ?? false;
    status = '出题规则 ${prefs.getString('active_rules_version') ?? '尚未连接'}';
    setState(() => ready = true);
  }

  Future<void> config([String? id]) async {
    final cfg = await AIConfig.load(id);
    if (!mounted) return;
    setState(() {
      provider = cfg.provider;
      base.text = cfg.baseUrl;
      model.text = cfg.model;
      key.text = cfg.key;
    });
  }

  Future<void> run(Future<String?> Function() task) async {
    setState(() => busy = true);
    try {
      final result = await task();
      if (result != null && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is FormatException ? e.message : '操作失败，请检查配置或文件')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gateway_url', url.text.trim());
    await prefs.setString('gateway_token', token.text.trim());
    await prefs.setBool('direct_mode', direct);
    if (direct) {
      await AIConfig(
              provider, base.text.trim(), model.text.trim(), key.text.trim())
          .save();
    }
    return '设置已保存';
  }

  Future<String> check() async {
    await save();
    if (!mounted) return '';
    final h = await ref.read(gatewayProvider).health();
    if (h['ok'] != true) throw const FormatException('网关未就绪');
    status =
        '${h['model']} · ${h['thinking_level']} · 规则 ${h['rules_version']}\n今日剩余 ${h['daily_token_budget'] - h['daily_tokens_used']} Token';
    if (mounted) ref.read(deckOperationsProvider).flush();
    return '连接正常';
  }

  Future<bool> confirm(String text) async =>
      await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(content: Text(text), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('确定'))
              ])) ??
      false;
  Future<String?> backup() async {
    final data = await ref.read(databaseProvider).backup();
    final path = await FilePicker.saveFile(
        fileName: '多多学.json', bytes: utf8.encode(jsonEncode(data)));
    return path == null ? null : '已导出本地备份';
  }

  Future<String?> restore() async {
    final result = await FilePicker.pickFiles(
        type: FileType.custom, allowedExtensions: ['json'], withData: true);
    if (result == null || !mounted) return null;
    final data = jsonDecode(utf8.decode(result.files.single.bytes!));
    if (!await confirm('将用备份替换本机材料、题包、反馈和学习记录，确定恢复？') || !mounted) return null;
    final ops = ref.read(deckOperationsProvider);
    await ops.db.restore(data);
    ops.refresh();
    return '备份已恢复';
  }

  Future<String?> clear() async {
    if (!await confirm(
            '清除本机全部材料、图片、题包、字幕、反馈、作答、统计和待上报记录，并移除设备口令、直连设置与 B 站登录。外部备份和已上报数据不受影响。确定清除？') ||
        !mounted) {
      return null;
    }
    final ops = ref.read(deckOperationsProvider);
    await ops.db.clear();
    await (await SharedPreferences.getInstance()).clear();
    ops.refresh();
    if (mounted) {
      ref.invalidate(bilibiliServiceProvider);
      await load();
    }
    return '已清除本机数据';
  }

  Widget field(TextEditingController controller, String label,
          {bool secret = false}) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: TextField(
              controller: controller,
              decoration: InputDecoration(labelText: label),
              obscureText: secret,
              autocorrect: false,
              enableSuggestions: false));
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: !ready
          ? const LinearProgressIndicator()
          : AbsorbPointer(
              absorbing: busy,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                if (busy) const LinearProgressIndicator(),
                field(url, '网关地址'),
                field(token, '个人设备口令', secret: true),
                Text(status),
                ExpansionTile(title: const Text('高级 / 调试'), children: [
                  SwitchListTile(
                      title: const Text('直连模型出题'),
                      value: direct,
                      onChanged: (v) => setState(() => direct = v)),
                  if (direct) ...[
                    DropdownButton<String>(
                        value: provider,
                        items: [
                          for (final p in AIProviders.builtin)
                            DropdownMenuItem(value: p.id, child: Text(p.name))
                        ],
                        onChanged: (v) => config(v)),
                    field(base, '直连接口地址'),
                    field(model, '模型'),
                    field(key, '密钥', secret: true)
                  ]
                ]),
                Row(children: [
                  Expanded(
                      child: TextButton(
                          onPressed: () => run(check),
                          child: const Text('保存并检测网关'))),
                  Expanded(
                      child: FilledButton(
                          onPressed: () => run(save),
                          child: const Text('保存设置')))
                ]),
                const Divider(),
                ListTile(
                    title: const Text('B 站扫码登录'),
                    leading: const Icon(Icons.qr_code),
                    onTap: () => QrLoginDialog.show(context)),
                ListTile(
                    title: const Text('导出本地 JSON 备份'),
                    subtitle: const Text('包含原始学习材料，不含登录凭据'),
                    onTap: () => run(backup)),
                ListTile(title: const Text('从备份恢复'), onTap: () => run(restore)),
                ListTile(
                    title: Text('清除全部数据',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                    onTap: () => run(clear))
              ])));
}
