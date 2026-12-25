import 'package:flutter/material.dart';

import 'package:lolisnatcher/src/widgets/common/kaomoji.dart';

class DDEmptyState extends StatelessWidget {
  const DDEmptyState({
    required this.message,
    this.hint,
    this.category = KaomojiCategory.indifference,
    this.action,
    this.compact = false,
    super.key,
  });

  final String message;
  final String? hint;
  final KaomojiCategory category;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: EdgeInsets.all(compact ? 16 : 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Kaomoji(
                    category: category,
                    style: TextStyle(fontSize: compact ? 24 : 36, color: theme.colorScheme.onSurface),
                  ),
                ),
              ),
              SizedBox(height: compact ? 8 : 16),
              Text(
                message,
                textAlign: TextAlign.center,
                style: compact ? theme.textTheme.bodyMedium : theme.textTheme.titleMedium,
              ),
              if (hint != null) ...[
                const SizedBox(height: 6),
                Text(
                  hint!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
              if (action != null) ...[const SizedBox(height: 12), action!],
            ],
          ),
        ),
      ),
    );
  }
}
