import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A labelled detail inside an opened row, with an optional copy button.
class DetailField extends StatelessWidget {
  const DetailField(this.label, this.value, {super.key, this.copyable = false, this.note});

  final String label;
  final String value;
  final bool copyable;

  /// A remark under the value.
  final String? note;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
          // Not SelectableText: its inner scrollable reads the tile's PageStorage slot
          // (a bool) as a scroll offset and throws.
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectionArea(child: Text(value)),
                if (note != null)
                  Text(note!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
          if (copyable)
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: value)),
            ),
        ],
      ),
    );
  }
}
