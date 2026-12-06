import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'card_style.dart';
import 'glass_button.dart';
import 'native.dart';

/// 意见反馈固定收件人。
const String kFeedbackRecipient = 'tao.wangcnh@foxmail.com';

/// 构建与当前界面语言一致的邮件主题。
String buildFeedbackSubject({required String type, required S s}) {
  return s.t('DriveTrack 意见反馈 · $type', 'DriveTrack Feedback · $type');
}

/// 构建邮件正文，只使用用户主动填写的信息和已传入的应用摘要。
String buildFeedbackBody({
  required String type,
  required String description,
  String contact = '',
  required String versionName,
  required String packageName,
  required String operatingSystem,
  required S s,
}) {
  final detail = description.trim();
  final trimmedContact = contact.trim();
  return <String>[
    '${s.t('反馈类型', 'Feedback type')}: $type',
    '',
    s.t('详细描述', 'Description'),
    detail,
    if (trimmedContact.isNotEmpty) ...[
      '',
      '${s.t('联系方式', 'Contact')}: $trimmedContact',
    ],
    '',
    s.t('App 信息', 'App information'),
    '${s.t('App 版本', 'App version')}: $versionName',
    '${s.t('包名', 'Package name')}: $packageName',
    '${s.t('平台', 'Platform')}: $operatingSystem',
  ].join('\n');
}

/// 由 Uri 统一编码查询参数，避免主题、正文中的中文、空格和换行破坏邮件链接。
Uri buildFeedbackMailto({required String subject, required String body}) {
  return Uri(
    scheme: 'mailto',
    path: kFeedbackRecipient,
    queryParameters: <String, String>{'subject': subject, 'body': body},
  );
}

enum _FeedbackType { feature, issue, experience, other }

/// 独立意见反馈页：整理邮件并交给系统邮件应用，不伪造发送结果。
class FeedbackPage extends StatefulWidget {
  final String versionName;
  final String packageName;

  /// 测试可注入调起结果；真实页面固定走现有 Native.openUrl。
  final Future<bool> Function(String url)? openUrl;

  const FeedbackPage({
    super.key,
    required this.versionName,
    required this.packageName,
    this.openUrl,
  });

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  final _formKey = GlobalKey<FormState>();
  final _descriptionController = TextEditingController();
  final _contactController = TextEditingController();
  _FeedbackType _type = _FeedbackType.feature;
  bool _opening = false;

  @override
  void dispose() {
    _descriptionController.dispose();
    _contactController.dispose();
    super.dispose();
  }

  String _typeLabel(S s, _FeedbackType type) => switch (type) {
    _FeedbackType.feature => s.t('功能建议', 'Feature request'),
    _FeedbackType.issue => s.t('问题反馈', 'Bug report'),
    _FeedbackType.experience => s.t('体验问题', 'Experience issue'),
    _FeedbackType.other => s.t('其他', 'Other'),
  };

  InputDecoration _inputDecoration(
    BuildContext context, {
    required String label,
    required String hint,
  }) {
    final accent = CardStyle.accent(context);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: color),
    );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      alignLabelWithHint: true,
      filled: true,
      fillColor: CardStyle.innerCardColor,
      labelStyle: const TextStyle(color: Colors.white70),
      hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
      contentPadding: const EdgeInsets.all(16),
      border: border(CardStyle.borderColor),
      enabledBorder: border(CardStyle.borderColor),
      focusedBorder: border(accent),
      errorBorder: border(Colors.redAccent),
      focusedErrorBorder: border(Colors.redAccent),
    );
  }

  Widget _sectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _summaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openMail() async {
    if (_opening || !(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    setState(() => _opening = true);
    final s = S.of(context);
    final type = _typeLabel(s, _type);
    final subject = buildFeedbackSubject(type: type, s: s);
    final body = buildFeedbackBody(
      type: type,
      description: _descriptionController.text,
      contact: _contactController.text,
      versionName: widget.versionName,
      packageName: widget.packageName,
      operatingSystem: Platform.operatingSystem,
      s: s,
    );
    final mailto = buildFeedbackMailto(subject: subject, body: body);
    try {
      final opened = await (widget.openUrl ?? Native.openUrl)(
        mailto.toString(),
      );
      if (!mounted) return;
      if (opened) {
        showAppNotice(
          context,
          s.t(
            '已打开邮件应用，请在邮件应用中确认发送',
            'Mail app opened. Please confirm sending in the mail app.',
          ),
        );
      } else {
        // 没有邮件应用时保留完整邮件内容，交给用户自行粘贴发送。
        final clipboardText =
            '${s.t('收件人', 'Recipient')}: $kFeedbackRecipient\n'
            '${s.t('主题', 'Subject')}: $subject\n'
            '${s.t('正文', 'Body')}:\n$body';
        await Clipboard.setData(ClipboardData(text: clipboardText));
        if (!mounted) return;
        showAppNotice(
          context,
          s.t(
            '未找到可用邮件应用，收件人、主题和正文已复制到剪贴板。',
            'No mail app is available. Recipient, subject, and body have been copied to the clipboard.',
          ),
          AppNoticeKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = CardStyle.accent(context);
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(s.t('意见反馈', 'Feedback')),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: withAppBarTopInset(
            context,
            const EdgeInsets.fromLTRB(16, 24, 16, 32),
          ),
          children: [
            DriveTrackCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.mail_outline, color: accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('让 DriveTrack 更好用', 'Help improve DriveTrack'),
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          s.t(
                            '整理为邮件后由你确认发送，反馈将发送至',
                            'We will prepare an email for you to review and send to',
                          ),
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          kFeedbackRecipient,
                          style: TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            DriveTrackCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle(s.t('反馈类型', 'Feedback type')),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final type in _FeedbackType.values)
                        ChoiceChip(
                          label: Text(_typeLabel(s, type)),
                          selected: _type == type,
                          onSelected: _opening
                              ? null
                              : (selected) {
                                  if (selected) setState(() => _type = type);
                                },
                          selectedColor: accent.withValues(alpha: 0.22),
                          backgroundColor: CardStyle.innerCardColor,
                          checkmarkColor: accent,
                          side: BorderSide(
                            color: _type == type
                                ? accent
                                : CardStyle.borderColor,
                          ),
                          labelStyle: TextStyle(
                            color: _type == type ? accent : Colors.white70,
                            fontWeight: _type == type
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            DriveTrackCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle(s.t('反馈内容', 'Your feedback')),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('feedbackDescriptionField'),
                    controller: _descriptionController,
                    minLines: 6,
                    maxLines: 10,
                    textInputAction: TextInputAction.newline,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: _inputDecoration(
                      context,
                      label: s.t('详细描述', 'Description'),
                      hint: s.t(
                        '请描述建议、问题现象或复现步骤（必填）',
                        'Describe your suggestion, the issue, or reproduction steps (required)',
                      ),
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? s.t('请填写详细描述', 'Please enter a description')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('feedbackContactField'),
                    controller: _contactController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: _inputDecoration(
                      context,
                      label: s.t('联系方式（可选）', 'Contact (optional)'),
                      hint: s.t(
                        '邮箱或其他联系方式，便于进一步沟通',
                        'Email or another way to reach you for follow-up',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            DriveTrackCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle(s.t('自动附带的信息', 'Included automatically')),
                  const SizedBox(height: 4),
                  Text(
                    s.t(
                      '仅包含以下应用与平台摘要，不采集设备型号。',
                      'Only the app and platform summary below is included. No device model is collected.',
                    ),
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  DriveTrackInnerCard(
                    child: Column(
                      children: [
                        _summaryRow(
                          s.t('App 版本', 'App version'),
                          widget.versionName,
                        ),
                        _summaryRow(
                          s.t('包名', 'Package name'),
                          widget.packageName,
                        ),
                        _summaryRow(
                          s.t('平台', 'Platform'),
                          Platform.operatingSystem,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              key: const Key('feedbackSubmitButton'),
              width: double.infinity,
              height: 50,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: _opening ? null : _openMail,
                icon: _opening
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.mail_outline),
                label: Text(
                  _opening
                      ? s.t('正在打开…', 'Opening…')
                      : s.t('打开邮件应用', 'Open mail app'),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              s.t(
                '邮件应用打开后，请检查内容并手动发送。',
                'Review the content and send it manually in your mail app.',
              ),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
