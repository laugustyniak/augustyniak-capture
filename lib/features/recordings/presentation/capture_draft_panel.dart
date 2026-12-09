import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../data/media_picker.dart';
import '../domain/capture_draft.dart';
import '../domain/capture_type.dart';
import 'capture_draft_controller.dart';

/// Notes, links and files added to the capture being recorded, editable until
/// SAVE. Everything here is already on disk as the draft; SAVE turns it into
/// further segments of the take.
class CaptureDraftPanel extends StatefulWidget {
  CaptureDraftPanel({super.key, required this.draft, required this.picker});

  final CaptureDraftController draft;
  final MediaPicker picker;

  @override
  State<CaptureDraftPanel> createState() => _CaptureDraftPanelState();
}

class _CaptureDraftPanelState extends State<CaptureDraftPanel> {
  late final TextEditingController _text = TextEditingController(
    text: widget.draft.draft.pendingText,
  );
  String? _error;
  bool _picking = false;

  @override
  void dispose() {
    unawaited(widget.draft.flush());
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final String value = _text.text;
    _text.clear();
    widget.draft.setPendingText(value);
    await widget.draft.commitPendingText();
  }

  Future<void> _attach() async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final List<PickedMedia> picked = await widget.picker.pick(
        CaptureType.file,
      );
      final String? failure = await widget.draft.addFiles(picked);
      if (mounted) setState(() => _error = failure);
    } catch (exception) {
      if (mounted) setState(() => _error = exception.toString());
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _edit(CaptureDraftItem item) async {
    final String? edited = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _EditNoteDialog(initial: item.text!),
    );
    if (edited != null) await widget.draft.updateText(item.id, edited);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.draft,
      builder: (BuildContext context, _) {
        final List<CaptureDraftItem> items = widget.draft.items;
        return ConsoleCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                items.isEmpty
                    ? 'ADD TO THIS CAPTURE'
                    : 'ADDED TO THIS CAPTURE · ${items.length}',
                style: ConsoleText.eyebrow,
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: ConsoleField(
                      controller: _text,
                      hintText: 'Type a note or paste a link',
                      minLines: 1,
                      maxLines: 4,
                      onChanged: widget.draft.setPendingText,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConsoleIconButton(
                    icon: Icons.add_rounded,
                    onTap: _add,
                    semanticLabel: 'Add note to capture',
                    size: 40,
                  ),
                  const SizedBox(width: 6),
                  ConsoleIconButton(
                    icon: Icons.attach_file_rounded,
                    onTap: _attach,
                    semanticLabel: 'Attach files to capture',
                    active: _picking,
                    size: 40,
                  ),
                ],
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: ConsoleText.micro.copyWith(color: Console.redSoft),
                ),
              ],
              for (final CaptureDraftItem item in items) ...<Widget>[
                const SizedBox(height: 8),
                CaptureDraftItemRow(
                  item: item,
                  onEdit: item.kind == CaptureDraftItemKind.text
                      ? () => _edit(item)
                      : null,
                  onRemove: () => widget.draft.removeItem(item.id),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Owns its own text controller: disposing one the caller created, right
/// after `showDialog` returns, would pull it from under the field while the
/// route's exit animation still paints it.
class _EditNoteDialog extends StatefulWidget {
  _EditNoteDialog({required this.initial});

  final String initial;

  @override
  State<_EditNoteDialog> createState() => _EditNoteDialogState();
}

class _EditNoteDialogState extends State<_EditNoteDialog> {
  late final TextEditingController _field = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit note'),
      content: SizedBox(
        width: 420,
        child: ConsoleField(
          controller: _field,
          autofocus: true,
          maxLines: 6,
          minLines: 2,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('CANCEL'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_field.text),
          child: const Text('SAVE'),
        ),
      ],
    );
  }
}

/// One draft item: a thumbnail for an image, an icon otherwise, the text or
/// file name, and edit/remove controls.
class CaptureDraftItemRow extends StatelessWidget {
  CaptureDraftItemRow({
    super.key,
    required this.item,
    required this.onRemove,
    this.onEdit,
  });

  final CaptureDraftItem item;
  final VoidCallback onRemove;
  final VoidCallback? onEdit;

  IconData get _icon {
    if (item.kind == CaptureDraftItemKind.text) {
      return item.isUrl ? Icons.link_rounded : Icons.notes_rounded;
    }
    return switch (item.type) {
      CaptureType.image => Icons.image_outlined,
      CaptureType.video => Icons.movie_outlined,
      CaptureType.audioRecording ||
      CaptureType.audioUpload => Icons.graphic_eq_rounded,
      CaptureType.text => Icons.description_outlined,
      _ => Icons.insert_drive_file_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    final bool image =
        item.kind == CaptureDraftItemKind.file &&
        item.type == CaptureType.image;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Console.surfaceDeep,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Console.border),
      ),
      child: Row(
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox.square(
              dimension: 36,
              child: image
                  ? Image.file(
                      File(item.filePath!),
                      fit: BoxFit.cover,
                      cacheWidth: 96,
                      errorBuilder: (_, _, _) =>
                          Icon(_icon, size: 18, color: Console.muted),
                    )
                  : ColoredBox(
                      color: Console.iconTile,
                      child: Icon(_icon, size: 18, color: Console.textSoft),
                    ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: onEdit,
              child: Text(
                item.kind == CaptureDraftItemKind.text
                    ? item.text!
                    : (item.fileName ?? 'file'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.body.copyWith(
                  fontSize: 13,
                  color: item.isUrl ? Console.accent : Console.text,
                ),
              ),
            ),
          ),
          if (onEdit != null)
            IconButton(
              tooltip: 'Edit',
              icon: Icon(Icons.edit_outlined, size: 17, color: Console.muted),
              onPressed: onEdit,
            ),
          IconButton(
            tooltip: 'Remove',
            icon: Icon(Icons.close_rounded, size: 18, color: Console.muted),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

/// Shown on the queue while a draft waits with no recording running — after
/// a restart, or after DISCARD kept the notes. OPEN edits it, SAVE files it.
class CaptureDraftBanner extends StatelessWidget {
  CaptureDraftBanner({
    super.key,
    required this.draft,
    required this.picker,
    required this.onSave,
  });

  final CaptureDraftController draft;
  final MediaPicker picker;
  final Future<bool> Function() onSave;

  Future<void> _open(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Console.background,
    builder: (BuildContext context) => Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: CaptureDraftPanel(draft: draft, picker: picker),
      ),
    ),
  );

  Future<void> _discard(BuildContext context) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Discard this draft?',
      message:
          'The notes, links and attached file copies in the draft are '
          'deleted. Saved captures are not touched.',
      confirmLabel: 'DISCARD',
    );
    if (confirmed) await draft.clear();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: draft,
      builder: (BuildContext context, _) {
        if (!draft.isLoaded || draft.draft.isEmpty) {
          return const SizedBox.shrink();
        }
        final int count =
            draft.items.length +
            (draft.draft.pendingText.trim().isEmpty ? 0 : 1);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: ConsoleCard(
            accent: Console.amber.withValues(alpha: .5),
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: Row(
              children: <Widget>[
                Icon(Icons.edit_note_rounded, size: 18, color: Console.amber),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'DRAFT · $count ${count == 1 ? 'ITEM' : 'ITEMS'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.eyebrow.copyWith(color: Console.amber),
                  ),
                ),
                TextButton(
                  onPressed: () => _open(context),
                  child: const Text('OPEN'),
                ),
                TextButton(
                  onPressed: () => unawaited(onSave()),
                  child: const Text('SAVE'),
                ),
                IconButton(
                  tooltip: 'Discard draft',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: Console.redSoft,
                  ),
                  onPressed: () => _discard(context),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
