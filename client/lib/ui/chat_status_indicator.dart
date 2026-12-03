import 'package:flutter/material.dart';

import '../data/models.dart';

Color chatRunningColor(Brightness brightness) => brightness == Brightness.dark
    ? const Color(0xff7cdcc0)
    : const Color(0xff147d64);

class ChatStatusIndicator extends StatelessWidget {
  const ChatStatusIndicator({
    super.key,
    required this.id,
    required this.status,
  });
  final String id;
  final ChatStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SizedBox.square(
      dimension: 26,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (status.hasQuestion)
            Tooltip(
              message: 'Ожидает вашего ответа',
              child: Icon(
                Icons.help_outline_rounded,
                key: ValueKey('thread-question-$id'),
                size: 21,
                color: colors.primary,
              ),
            )
          else if (status.running || status.busy)
            SizedBox.square(
              dimension: 17,
              child: CircularProgressIndicator(
                key: ValueKey('thread-progress-$id'),
                strokeWidth: 2,
                value: MediaQuery.disableAnimationsOf(context) ? .7 : null,
                color: status.running
                    ? chatRunningColor(theme.brightness)
                    : colors.primary,
                semanticsLabel: status.running ? 'В работе' : 'Обработка',
              ),
            )
          else if (status.unread)
            Tooltip(
              message: 'Новый результат',
              child: Icon(
                Icons.task_alt_rounded,
                key: ValueKey('thread-unread-$id'),
                size: 20,
                color: colors.primary,
              ),
            ),
          if (status.externalWriter)
            Align(
              alignment: status.hasActivity
                  ? Alignment.bottomRight
                  : Alignment.center,
              child: Tooltip(
                message: 'Чатом управляет другой клиент',
                child: status.hasActivity
                    ? Icon(
                        Icons.lock_rounded,
                        size: 12,
                        color: Colors.amber.shade700,
                      )
                    : CustomPaint(
                        size: const Size.square(22),
                        painter: _ClientLockPainter(
                          theme.brightness == Brightness.dark
                              ? Colors.amber.shade300
                              : Colors.amber.shade900,
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ClientLockPainter extends CustomPainter {
  const _ClientLockPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(11, 15)
        ..lineTo(3, 15)
        ..quadraticBezierTo(2, 15, 2, 14)
        ..lineTo(2, 5)
        ..quadraticBezierTo(2, 4, 3, 4)
        ..lineTo(17, 4)
        ..quadraticBezierTo(18, 4, 18, 5)
        ..lineTo(18, 7)
        ..moveTo(8, 15)
        ..lineTo(8, 18)
        ..moveTo(5, 18)
        ..lineTo(11, 18),
      pen,
    );
    canvas.drawPath(
      Path()
        ..moveTo(15, 13)
        ..lineTo(15, 11)
        ..cubicTo(15, 8, 19, 8, 19, 11)
        ..lineTo(19, 13),
      pen,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(13.5, 13, 7, 6),
        const Radius.circular(1.3),
      ),
      pen,
    );
  }

  @override
  bool shouldRepaint(_ClientLockPainter oldDelegate) =>
      color != oldDelegate.color;
}
