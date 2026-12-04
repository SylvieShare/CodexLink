import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/conversation_controller.dart';
import '../data/questions.dart';

class NativeQuestionCard extends StatelessWidget {
  const NativeQuestionCard({
    super.key,
    required this.controller,
    required this.approval,
  });
  final ConversationController controller;
  final JsonMap approval;

  @override
  Widget build(BuildContext context) {
    final id = approval['id'] as String;
    final questions = CodexQuestion.parse(
      asMap(approval['params'])['questions'],
    );
    if (questions.isEmpty) return const SizedBox.shrink();
    return InlineQuestionCard(
      key: ValueKey(id),
      controller: controller,
      draft: controller.questionDraft(id, questions, approvalId: id),
      questions: questions,
    );
  }
}

class InlineQuestionCard extends StatefulWidget {
  const InlineQuestionCard({
    super.key,
    required this.controller,
    required this.draft,
    required this.questions,
  });
  final ConversationController controller;
  final QuestionDraft draft;
  final List<CodexQuestion> questions;
  @override
  State<InlineQuestionCard> createState() => _InlineQuestionCardState();
}

class _InlineQuestionCardState extends State<InlineQuestionCard> {
  String? _error;
  QuestionDraft get draft => widget.draft;
  ConversationController get chat => widget.controller;

  Future<void> _act(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _choose(CodexQuestion q, int index) async {
    if (chat.sending || draft.busy || draft.requestId != null) return;
    setState(() {
      draft.selections[q.id] = index;
      draft.committedText.remove(q.id);
      _error = null;
    });
    if (index >= 0 && draft.readyToSend) {
      await _act(() => chat.submitQuestion(draft));
    }
  }

  Future<void> _confirmText(CodexQuestion q) async {
    if (draft.answer(q).isEmpty) return;
    setState(() => draft.committedText.add(q.id));
    if (draft.readyToSend) await _act(() => chat.submitQuestion(draft));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final known =
          draft.approvalId == null ||
          chat.approvals.any((a) => a['id'] == draft.approvalId);
      final closed = draft.sent || !known;
      final editable =
          !closed &&
          chat.questionAvailable(draft) &&
          !chat.loading &&
          !chat.sending &&
          !chat.uncertain &&
          !chat.speedBusy &&
          !chat.permissionsBusy &&
          !chat.dismissingQuestion &&
          draft.requestId == null;
      final multi = widget.questions.length > 1;
      final skipped = chat.wasDismissed(draft, widget.questions.first);
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: closed
              ? colors.surfaceContainerLow
              : colors.primaryContainer.withValues(alpha: .28),
          border: Border.all(
            color: closed
                ? colors.outlineVariant
                : colors.primary.withValues(alpha: .5),
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  closed ? Icons.task_alt_rounded : Icons.help_outline_rounded,
                  size: 19,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    closed
                        ? (skipped
                              ? 'Вопрос снят'
                              : draft.submitted
                              ? 'Ответ отправлен'
                              : 'Вопрос закрыт')
                        : (multi ? 'Вопросы помощника' : 'Вопрос помощника'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                ),
                if (draft.busy)
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (multi && !closed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Ответы будут отправлены вместе после выбора последнего.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            for (final (index, q) in widget.questions.indexed) ...[
              const SizedBox(height: 10),
              Text(
                multi ? '${index + 1}. ${q.title}' : q.title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final (i, option) in q.options.indexed)
                if (!closed || chat.confirmedChoice(draft, q) == i)
                  _Option(
                    key: ValueKey('question-${q.id}-option-$i'),
                    label: option.label,
                    description: option.description,
                    selected: closed || draft.selections[q.id] == i,
                    onTap: editable ? () => _choose(q, i) : null,
                  ),
              if (!closed && q.allowOther && q.options.isNotEmpty)
                _Option(
                  key: ValueKey('question-${q.id}-other'),
                  label: 'Свой ответ',
                  description: '',
                  selected: draft.selections[q.id] == -1,
                  onTap: editable ? () => _choose(q, -1) : null,
                ),
              if (!closed &&
                  (q.options.isEmpty || draft.selections[q.id] == -1)) ...[
                const SizedBox(height: 8),
                TextFormField(
                  key: ValueKey('question-${q.id}-text'),
                  initialValue: draft.text[q.id],
                  enabled: editable,
                  obscureText: q.secret,
                  enableSuggestions: !q.secret,
                  autocorrect: !q.secret,
                  minLines: 1,
                  maxLines: q.secret ? 1 : 4,
                  maxLength: 20000,
                  decoration: const InputDecoration(
                    labelText: 'Ваш ответ',
                    counterText: '',
                  ),
                  onChanged: (value) => setState(() {
                    draft.text[q.id] = value;
                    draft.committedText.remove(q.id);
                  }),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: ValueKey('question-${q.id}-submit'),
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      multi ? 'Подтвердить ответ' : 'Отправить ответ',
                    ),
                    onPressed: editable && draft.answer(q).isNotEmpty
                        ? () => _confirmText(q)
                        : null,
                  ),
                ),
              ],
            ],
            if (_error != null && !closed)
              Text(_error!, style: TextStyle(color: colors.error)),
            if (!closed && draft.requestId != null)
              Wrap(
                children: [
                  TextButton(
                    onPressed: chat.sending
                        ? null
                        : () => _act(() => chat.submitQuestion(draft)),
                    child: const Text('Проверить отправку'),
                  ),
                  TextButton(
                    onPressed: chat.sending
                        ? null
                        : () => setState(() {
                            draft.requestId = null;
                            _error = null;
                          }),
                    child: const Text('Отправка не состоялась'),
                  ),
                ],
              ),
            if (!closed && chat.questionDismissalSupported)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.done_all_rounded, size: 17),
                  label: Text(
                    multi ? 'Пропустить весь запрос' : 'Уже ответил в чате',
                  ),
                  onPressed:
                      chat.canDismissQuestion(
                        draft.dismissalId(widget.questions.first),
                      )
                      ? () => _act(
                          () => chat.dismissQuestion(
                            draft.threadId,
                            draft.dismissalId(widget.questions.first),
                          ),
                        )
                      : null,
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Option extends StatelessWidget {
  const _Option({
    super.key,
    required this.label,
    required this.description,
    required this.selected,
    required this.onTap,
  });
  final String label, description;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? colors.primaryContainer : colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 19,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label),
                        if (description.isNotEmpty)
                          Text(
                            description,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class QuestionReminder extends StatelessWidget {
  const QuestionReminder({
    super.key,
    required this.controller,
    required this.id,
    required this.title,
  });
  final ConversationController controller;
  final String id, title;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const Icon(Icons.help_outline_rounded),
      title: Text(title),
      subtitle: const Text('Вопрос из предыдущих сообщений'),
      trailing: IconButton(
        tooltip: 'Уже ответил в чате',
        icon: const Icon(Icons.done_all_rounded),
        onPressed: controller.canDismissQuestion(id)
            ? () async {
                try {
                  await controller.dismissQuestion(controller.threadId!, id);
                } catch (error) {
                  controller.onError(error);
                }
              }
            : null,
      ),
    ),
  );
}
