/// 赛道分析页 AI 洞察卡（v1.9.0）。
///
/// 端侧为主：默认展示 [localAnalysis] 生成的本地分析，不联网、不上传任何
/// 遥测数据。云端 LLM 作为默认关闭的可选开关：用户主动开启并配置后，点
/// “云端深度分析”才把本页实测 facts 发到用户自填的 OpenAI 兼容端点。
/// API Key 只存本机，不写日志。
library;

import 'package:flutter/material.dart';

import 'ai_analysis_service.dart';

class AiInsightCard extends StatefulWidget {
  /// buildAiFacts 生成的纯实测 facts JSON。
  final String factsJson;
  final bool zh;

  const AiInsightCard({
    super.key,
    required this.factsJson,
    this.zh = true,
  });

  @override
  State<AiInsightCard> createState() => _AiInsightCardState();
}

class _AiInsightCardState extends State<AiInsightCard> {
  final _service = AiAnalysisService();
  late String _text;
  bool _busy = false;
  bool _cloudTried = false;
  AiSettings _settings = AiSettings.defaults;

  @override
  void initState() {
    super.initState();
    // 端侧分析：同步、离线、不上传。
    _text = localAnalysis(widget.factsJson, zh: widget.zh);
    AiSettingsStore.load().then((s) {
      if (mounted) setState(() => _settings = s);
    });
  }

  @override
  void dispose() {
    _service.close();
    super.dispose();
  }

  Future<void> _cloudAnalyze() async {
    if (!_settings.usable) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('请先在 设置 → AI 分析 里启用并填写 Base URL / API Key / 模型。'),
          ),
        );
      }
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await _service.analyze(
        settings: _settings,
        factsJson: widget.factsJson,
        zh: widget.zh,
      );
      if (mounted) setState(() => _text = result);
    } on AiAnalysisException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF151A20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFF2A2F35)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome, size: 18, color: Color(0xFF22D3EE)),
                const SizedBox(width: 6),
                Text(
                  widget.zh ? 'AI 驾驶洞察' : 'AI driving insights',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    widget.zh ? '端侧 · 不联网' : 'On-device · offline',
                    style: const TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              _text,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
                height: 1.6,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => setState(() {
                    _text = localAnalysis(widget.factsJson, zh: widget.zh);
                    _cloudTried = false;
                  }),
                  icon: const Icon(Icons.refresh, size: 15),
                  label: Text(widget.zh ? '重新本地分析' : 'Re-analyze locally'),
                ),
                const Spacer(),
                if (_settings.usable || _cloudTried)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _cloudAnalyze,
                    icon: _busy
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud, size: 15),
                    label: Text(widget.zh ? '云端深度分析' : 'Cloud analysis'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF22D3EE),
                      side: const BorderSide(color: Color(0xFF2A6A75)),
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(fontSize: 11),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              widget.zh
                  ? '云端分析为可选：需主动开启并配置，开启后仅上传本页实测数据；未开启时全部在本地计算。'
                  : 'Cloud analysis is optional: enable and configure it to upload only this page\'s measured data. Otherwise everything stays on-device.',
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }
}
