import 'package:flutter/material.dart';

import '../theme/custom_theme.dart';
import '../theme/pluto_ui.dart';

/// Shared building blocks for the in-app admin screens, so every editor reads
/// the same way: a page header, one list, and one form open at a time.

/// Dark plum secondary buttons with a single lilac primary action.
ThemeData adminTheme() {
  final ThemeData base = CustomTheme.darkTheme;
  final RoundedRectangleBorder shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
  );
  const EdgeInsets padding = EdgeInsets.symmetric(horizontal: 18, vertical: 14);
  const TextStyle label = TextStyle(
    fontFamily: 'Montserrat',
    fontSize: 14,
    fontWeight: FontWeight.w600,
  );
  return base.copyWith(
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF2A2136),
        foregroundColor: PlutoColors.ink,
        side: const BorderSide(color: Color(0x38D4B2FF)),
        elevation: 0,
        minimumSize: const Size(48, 48),
        padding: padding,
        textStyle: label,
        shape: shape,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: padding,
        textStyle: label,
        shape: shape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: PlutoColors.ink,
        side: const BorderSide(color: Color(0x55D4B2FF)),
        minimumSize: const Size(48, 48),
        padding: padding,
        textStyle: label,
        shape: shape,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: const Color(0xFF1B1524),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0x29D4B2FF)),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: Color(0x1FD4B2FF),
      space: 1,
      thickness: 1,
    ),
  );
}

/// Page title with a way back, a one-line description and the main action.
class AdminPageHeader extends StatelessWidget {
  const AdminPageHeader({
    super.key,
    required this.title,
    this.description,
    this.backLabel,
    this.onBack,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? description;
  final String? backLabel;
  final VoidCallback? onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final Widget heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 26,
              height: 1.2,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (description != null) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            description!,
            style: const TextStyle(color: PlutoColors.muted, height: 1.45),
          ),
        ],
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (onBack != null)
          TextButton.icon(
            onPressed: onBack,
            style: TextButton.styleFrom(
              foregroundColor: PlutoColors.muted,
              padding: const EdgeInsets.only(right: 12),
              minimumSize: const Size(48, 44),
            ),
            icon: const Icon(Icons.chevron_left, size: 22),
            label: Text(backLabel ?? 'Admin'),
          ),
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget actionRow = Wrap(
              spacing: 10,
              runSpacing: 10,
              children: actions,
            );
            if (actions.isEmpty) return heading;
            if (constraints.maxWidth < 640) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  heading,
                  const SizedBox(height: 14),
                  actionRow,
                ],
              );
            }
            return Row(
              children: <Widget>[
                Expanded(child: heading),
                const SizedBox(width: 24),
                actionRow,
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Lays out an admin section: the header, then the list, with the open form
/// beside it on wide screens and in its place on phones.
class AdminSplitView extends StatelessWidget {
  const AdminSplitView({
    super.key,
    required this.header,
    required this.list,
    this.editor,
    this.controller,
  });

  static const double splitWidth = 1000;

  final Widget header;
  final Widget list;
  final Widget? editor;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= splitWidth;
        final Widget? form = editor;
        final EdgeInsets padding = EdgeInsets.fromLTRB(
          wide ? 32 : 16,
          wide ? 20 : 8,
          wide ? 32 : 16,
          plutoScrollBottomInset(context, 40),
        );
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: wide && form != null ? 1240 : 920,
            ),
            child: wide && form != null
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        flex: 6,
                        child: ListView(
                          padding: padding.copyWith(right: 12),
                          children: <Widget>[
                            header,
                            const SizedBox(height: 20),
                            list,
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 5,
                        child: ListView(
                          controller: controller,
                          primary: false,
                          padding: padding.copyWith(left: 12),
                          children: <Widget>[form],
                        ),
                      ),
                    ],
                  )
                : ListView(
                    controller: controller,
                    padding: padding,
                    children: form != null
                        ? <Widget>[form]
                        : <Widget>[header, const SizedBox(height: 20), list],
                  ),
          ),
        );
      },
    );
  }
}

/// The open form: a title, a close button, fields, then save and cancel.
class AdminEditorCard extends StatelessWidget {
  const AdminEditorCard({
    super.key,
    required this.title,
    required this.onClose,
    required this.children,
    required this.saveLabel,
    required this.onSave,
    this.description,
  });

  final String title;
  final String? description;
  final VoidCallback? onClose;
  final List<Widget> children;
  final String saveLabel;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: onClose,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (description != null)
              Text(
                description!,
                style: const TextStyle(color: PlutoColors.muted, height: 1.45),
              ),
            const SizedBox(height: 16),
            ...children,
            const SizedBox(height: 20),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton(
                    onPressed: onSave,
                    child: Text(saveLabel),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(onPressed: onClose, child: const Text('Cancel')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A titled run of fields inside a form.
class AdminFieldGroup extends StatelessWidget {
  const AdminFieldGroup({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          title,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );
}

enum AdminTone { good, quiet, warning }

/// A small status label. The words carry the meaning; colour only supports it.
class AdminPill extends StatelessWidget {
  const AdminPill(this.label, {super.key, this.tone = AdminTone.quiet});

  /// "Visible" or "Hidden", used wherever an item can be switched off.
  const AdminPill.visibility({super.key, required bool visible})
    : label = visible ? 'Visible' : 'Hidden',
      tone = visible ? AdminTone.good : AdminTone.quiet;

  /// "Published" or "Draft".
  const AdminPill.published({super.key, required bool published})
    : label = published ? 'Published' : 'Draft',
      tone = published ? AdminTone.good : AdminTone.quiet;

  final String label;
  final AdminTone tone;

  @override
  Widget build(BuildContext context) {
    final Color color = switch (tone) {
      AdminTone.good => PlutoColors.mint,
      AdminTone.warning => PlutoColors.orange,
      AdminTone.quiet => PlutoColors.muted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          height: 1.2,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Square artwork at the start of a row, falling back to an icon.
class AdminThumb extends StatelessWidget {
  const AdminThumb({
    super.key,
    required this.icon,
    this.image,
    this.color = PlutoColors.lilac,
    this.round = false,
  });

  final IconData icon;
  final ImageProvider? image;
  final Color color;
  final bool round;

  @override
  Widget build(BuildContext context) {
    final Widget fallback = Icon(icon, size: 22, color: color);
    final ImageProvider? picture = image;
    return ExcludeSemantics(
      child: Container(
        width: 48,
        height: 48,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(round ? 24 : 12),
        ),
        child: picture == null
            ? fallback
            : Image(
                image: picture,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback,
              ),
      ),
    );
  }
}

/// One item in a list. The whole row opens the editor.
class AdminRow extends StatelessWidget {
  const AdminRow({
    super.key,
    required this.title,
    this.leading,
    this.details = const <String>[],
    this.pill,
    this.onTap,
    this.trailing = const <Widget>[],
    this.selected = false,
  });

  final String title;
  final Widget? leading;

  /// Supporting lines under the title. Empty ones are skipped.
  final List<String> details;
  final Widget? pill;
  final VoidCallback? onTap;
  final List<Widget> trailing;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? const Color(0x1FD4B2FF) : Colors.transparent,
      child: Semantics(
        button: onTap != null,
        selected: selected,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: <Widget>[
                if (leading != null) ...<Widget>[
                  leading!,
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (pill != null) pill!,
                        ],
                      ),
                      for (final String line in details)
                        if (line.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              line,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: PlutoColors.muted,
                                fontSize: 13,
                                height: 1.4,
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ...trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Rows in one card, separated by hairlines.
class AdminListCard extends StatelessWidget {
  const AdminListCard({super.key, required this.children, this.title});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: Text(
              title!,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < children.length; i++) ...<Widget>[
                if (i > 0) const Divider(),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Shown when a list has nothing in it, or could not load.
class AdminEmptyState extends StatelessWidget {
  const AdminEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      child: Column(
        children: <Widget>[
          Icon(icon, size: 32, color: PlutoColors.lilac),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          if (body != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              body!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: PlutoColors.muted, height: 1.45),
            ),
          ],
          if (action != null) ...<Widget>[const SizedBox(height: 18), action!],
        ],
      ),
    ),
  );
}

class AdminLoading extends StatelessWidget {
  const AdminLoading({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox(
    height: 160,
    child: Center(child: CircularProgressIndicator()),
  );
}

/// Asks before anything is removed. Returns true only on an explicit yes.
Future<bool> confirmAdminDelete(
  BuildContext context, {
  required String title,
  required String body,
  String action = 'Delete',
}) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: PlutoColors.danger,
            foregroundColor: const Color(0xFF3B0A08),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
