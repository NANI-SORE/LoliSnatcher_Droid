import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/pages/snatcher_page.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_controller.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/hidden_items_page.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_action_label.dart';

class DDSelectionActions extends StatelessWidget {
  const DDSelectionActions({required this.controller, required this.toggleDrawer, super.key});
  final DownloadsDrawerController controller;
  final VoidCallback toggleDrawer;
  @override
  Widget build(BuildContext context) => Obx(() {
    final selected = controller.currentTabOrNull?.selected ?? [];
    final favourites = selected.where((e) => e.isFavourite.value == true).length;
    final notFavourites = selected.where((e) => e.isFavourite.value == false).length;
    final saved = selected.where((e) => e.isSnatched.value == true).length;
    final tab = controller.currentTabOrNull;
    if (selected.isEmpty) {
      if (tab == null || tab.allHiddenItems.isEmpty) return const SizedBox.shrink();
      return ListTile(
        leading: const Icon(Icons.visibility_off_outlined),
        title: Text('${context.loc.settings.downloads.hiddenItems} (${tab.allHiddenItems.length})'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HiddenItemsPage(tab: tab))),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: () => controller.onStartSnatching(context, false),
              onLongPress: () => controller.onStartSnatching(context, true),
              icon: const Icon(Icons.download_outlined),
              label: Text(context.loc.downloadQueue.downloadSelected(count: selected.length)),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: context.loc.downloadQueue.selectionActions,
            onSelected: (action) async {
              switch (action) {
                case 'hidden':
                  if (tab != null) {
                    await Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => HiddenItemsPage(tab: tab)));
                  }
                case 'again':
                  await controller.onStartSnatching(context, true);
                case 'favourite':
                  await controller.favouriteSelected();
                case 'unfavourite':
                  await controller.unfavouriteSelected();
                case 'unmark':
                  await controller.removeSnatchedStatusFromSelected();
                case 'clear':
                  controller.currentTabOrNull?.selected.clear();
              }
            },
            itemBuilder: (_) => [
              if (tab != null && tab.allHiddenItems.isNotEmpty)
                PopupMenuItem(
                  value: 'hidden',
                  child: DDActionLabel(
                    icon: Icons.visibility_off_outlined,
                    label: context.loc.settings.downloads.hiddenItems,
                    count: tab.allHiddenItems.length,
                  ),
                ),
              PopupMenuItem(
                value: 'again',
                child: DDActionLabel(
                  icon: Icons.download_outlined,
                  label: context.loc.downloadQueue.redownload,
                  count: selected.length,
                ),
              ),
              if (notFavourites > 0)
                PopupMenuItem(
                  value: 'favourite',
                  child: DDActionLabel(
                    icon: Icons.favorite,
                    label: context.loc.settings.downloads.favouriteSelected,
                    count: notFavourites,
                  ),
                ),
              if (favourites > 0)
                PopupMenuItem(
                  value: 'unfavourite',
                  child: DDActionLabel(
                    icon: Icons.heart_broken,
                    label: context.loc.settings.downloads.unfavouriteSelected,
                    count: favourites,
                  ),
                ),
              if (saved > 0)
                PopupMenuItem(
                  value: 'unmark',
                  child: DDActionLabel(
                    icon: Icons.remove_done,
                    label: context.loc.settings.downloads.removeSnatchedStatusFromSelected,
                    count: saved,
                  ),
                ),
              PopupMenuItem(
                value: 'clear',
                child: DDActionLabel(
                  icon: Icons.deselect,
                  label: context.loc.settings.downloads.clearSelected,
                  count: selected.length,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  });
}

class DDNavigationButtons extends StatelessWidget {
  const DDNavigationButtons({required this.controller, required this.toggleDrawer, this.onSelectByQuery, super.key});
  final DownloadsDrawerController controller;
  final VoidCallback toggleDrawer;
  final Future<bool> Function(BuildContext)? onSelectByQuery;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 260 || MediaQuery.textScalerOf(context).scale(16) > 18;
        final add = FilledButton.tonalIcon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SnatcherPage())),
          icon: const Icon(Icons.add),
          label: Text(context.loc.snatcher.title),
        );
        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              onLongPress: onSelectByQuery == null
                  ? null
                  : () async {
                      if (await onSelectByQuery!(context)) toggleDrawer();
                    },
              tooltip: context.loc.selectAll,
              onPressed: () {
                final tab = controller.currentTabOrNull;
                if (tab == null) return;
                final items = tab.booruHandler.filteredFetched;
                tab.selected.addAll(items.where((item) => !tab.selected.contains(item)));
                toggleDrawer();
              },
              icon: const Icon(Icons.select_all),
            ),
            IconButton(
              tooltip: context.loc.downloadQueue.savedFiles,
              onPressed: controller.settingsHandler.booruList.any((b) => b.type?.isDownloads == true)
                  ? () {
                      final source = controller.settingsHandler.booruList
                          .where((b) => b.type?.isDownloads == true)
                          .first;
                      controller.searchHandler.addTabByString('', switchToNew: true, customBooru: source);
                      toggleDrawer();
                    }
                  : null,
              icon: const Icon(Icons.photo_library_outlined),
            ),
          ],
        );
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              add,
              Center(child: actions),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: add),
            const SizedBox(width: 4),
            actions,
          ],
        );
      },
    ),
  );
}
