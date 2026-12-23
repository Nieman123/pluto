import 'package:flutter/material.dart';

import 'theme/pluto_ui.dart';

/// The red used for sign-in problems: field outlines, icon and border.
const Color authErrorColor = Color(0xFFFF6B6B);

/// Feedback inside the sign-in, reset and sign-up forms. Errors are red and
/// carry an icon, so they never rely on color alone.
class AuthNotice extends StatelessWidget {
  const AuthNotice(
      {super.key, required this.message, this.title, this.isError = true});

  final String? title;
  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final Color accent = isError ? authErrorColor : PlutoColors.lilac;
    final Color text = isError ? const Color(0xFFFFE1DF) : PlutoColors.ink;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 13, 16, 13),
        decoration: BoxDecoration(
          color: isError ? const Color(0xFF4A1620) : const Color(0xFF2F2340),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: accent.withValues(alpha: .75)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(isError ? Icons.error_outline : Icons.info_outline,
                color: accent, size: 21),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (title != null) ...<Widget>[
                    Text(title!,
                        style: TextStyle(
                            color: text,
                            fontSize: 14.5,
                            height: 1.35,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                  ],
                  Text(message,
                      style: TextStyle(
                          color: text, fontSize: 13.5, height: 1.45)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
