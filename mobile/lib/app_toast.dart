import 'dart:math' as math;

import 'package:flutter/material.dart';

void showAppToast(BuildContext context, String message) {
  final displayMessage = message.trim().replaceFirst(RegExp(r'[.!?]+$'), '');
  if (displayMessage.isEmpty) return;

  final messenger = ScaffoldMessenger.of(context);
  final colors = Theme.of(context).colorScheme;
  final screenWidth = MediaQuery.sizeOf(context).width;
  final toastTextStyle = TextStyle(
    color: colors.onSurface,
    fontSize: 13,
    fontWeight: FontWeight.w500,
  );
  final maxToastWidth = math.min(360.0, math.max(64.0, screenWidth - 40));
  final textPainter = TextPainter(
    text: TextSpan(text: displayMessage, style: toastTextStyle),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final toastWidth = (textPainter.width + 32).clamp(64.0, maxToastWidth);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const ValueKey('app-toast'),
        content: SizedBox(
          width: toastWidth - 32,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              displayMessage,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              style: toastTextStyle,
            ),
          ),
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        width: toastWidth,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        backgroundColor: colors.surface,
        elevation: 3,
        shape: StadiumBorder(side: BorderSide(color: colors.outlineVariant)),
      ),
    );
}
