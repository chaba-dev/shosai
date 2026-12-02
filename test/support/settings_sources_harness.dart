import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/library/folders_controller.dart';
import 'package:shosai_flutter/library/folders_view.dart';
import 'package:shosai_flutter/shell/view.dart';

/// Settings' Sources section on its own, laid out as Settings lays it out:
/// a source's details dock beside the list on desktop and rise in a sheet
/// over it on phones and tablets.
class SettingsSourcesHarness extends StatelessWidget {
  const SettingsSourcesHarness({super.key, required this.controller});

  final FoldersController controller;

  /// The scrollable that holds the open source's details.
  static Finder get detailsScrollable => find
      .descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is SourcePanel || widget is SourceSheet,
        ),
        matching: find.byType(Scrollable),
      )
      .first;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final layout = ShellLayout.forWidth(constraints.maxWidth);
      return ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final selected = controller.model.selected != null;
          final page = Material(
            color: ShellPalette.of(context).canvas,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SourcesSection(layout: layout, folders: controller),
            ),
          );
          if (layout == ShellLayout.desktop) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: page),
                if (selected) SourcePanel(folders: controller, layout: layout),
              ],
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              page,
              if (selected) SourceSheet(folders: controller, layout: layout),
            ],
          );
        },
      );
    },
  );
}
