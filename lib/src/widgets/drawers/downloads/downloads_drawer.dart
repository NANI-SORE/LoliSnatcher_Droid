import 'package:flutter/material.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/pages/downloads_page.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_content.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_control_panel.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_controller.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_queue_controls.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_theme.dart';

class DownloadsDrawer extends StatefulWidget {
  const DownloadsDrawer({
    required this.toggleDrawer,
    super.key,
  });

  final VoidCallback toggleDrawer;

  @override
  State<DownloadsDrawer> createState() => _DownloadsDrawerState();
}

class _DownloadsDrawerState extends State<DownloadsDrawer> {
  late final DownloadsDrawerController controller;
  late final VoidCallback _stopListening;

  @override
  void initState() {
    super.initState();
    controller = DownloadsDrawerController();
    final focus = controller.snatchHandler.focusedBatch;
    _stopListening = focus.addListener(() => _openBatch(focus.value));
    _openBatch(focus.value);
  }

  void _openBatch(String? id) {
    if (id == null || id.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final focus = controller.snatchHandler.focusedBatch;
      if (!mounted || focus.value != id) return;
      focus.value = null;
      DownloadsPage.open(context, batchId: id);
    });
  }

  @override
  void dispose() {
    _stopListening();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: downloadDrawerTheme(Theme.of(context)),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 296 || MediaQuery.textScalerOf(context).scale(16) > 18;
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.loc.downloadQueue.downloads,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        DDQueueControls(compact: true, iconOnly: narrow),
                      ],
                    ),
                  ),
                  ListTile(
                    leading: narrow ? null : const Icon(Icons.history_rounded),
                    title: Text(context.loc.downloadQueue.queueAndHistory),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => DownloadsPage.open(context),
                  ),
                  const Divider(height: 1),
                  Expanded(child: DDContent(controller: controller)),
                  const Divider(height: 1),
                  DDControlPanel(
                    controller: controller,
                    toggleDrawer: widget.toggleDrawer,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
