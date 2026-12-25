import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:rover_storage/rover_storage.dart';

import '../app_state.dart';

const drawingTypes = XTypeGroup(label: 'Drawings', extensions: ['dxf', 'dwg'], uniformTypeIdentifiers: ['public.data']);
const imageTypes = XTypeGroup(label: 'Images', extensions: ['png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp'], uniformTypeIdentifiers: ['public.image']);
const pdfTypes = XTypeGroup(label: 'PDF', extensions: ['pdf'], uniformTypeIdentifiers: ['com.adobe.pdf']);
const svgTypes = XTypeGroup(label: 'SVG', extensions: ['svg'], uniformTypeIdentifiers: ['public.svg-image']);

/// Picks an SVG file and starts SVGIMPORT with its path.
Future<void> importSvgDialog(DocumentState doc) async {
  final file = await openFile(acceptedTypeGroups: [svgTypes]);
  if (file == null) return;
  if (!doc.session.isIdle) await doc.session.escape();
  unawaited(doc.session.script(['SVGIMPORT', file.path]));
}

/// Picks a file and starts the matching attach command with its path.
Future<void> attachReference(DocumentState doc, RefKind kind) async {
  final file = await openFile(acceptedTypeGroups: [switch (kind) { RefKind.xref => drawingTypes, RefKind.image => imageTypes, RefKind.pdf => pdfTypes }]);
  if (file == null) return;
  if (!doc.session.isIdle) await doc.session.escape();
  final cmd = switch (kind) { RefKind.xref => 'XATTACH', RefKind.image => 'IMAGEATTACH', RefKind.pdf => 'PDFATTACH' };
  unawaited(doc.session.script([cmd, file.path]));
}

/// External References palette: status and actions for xrefs, images, and
/// PDF underlays.
class ReferencesPanel extends StatelessWidget {
  final DocumentState doc;
  const ReferencesPanel({super.key, required this.doc});

  ReferenceManager get refs => doc.refs;

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
    } on Object catch (e) {
      doc.session.message('$e');
    }
  }

  Future<void> _locate(ReferenceInfo r) async {
    final file = await openFile(
        acceptedTypeGroups: [switch (r.kind) { RefKind.xref => drawingTypes, RefKind.image => imageTypes, RefKind.pdf => pdfTypes }]);
    if (file != null) await _run(() => refs.setPath(r, file.path));
  }

  Future<void> _grant() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Grant access');
    if (dir != null) await _run(() => refs.grantFolder(dir));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<void>(
      stream: refs.changes,
      builder: (context, _) => ListenableBuilder(
        listenable: doc.changes,
        builder: (context, _) {
          final list = refs.references;
          final needsAccess = list.any((r) => r.status == RefStatus.needsAccess || r.status == RefStatus.notFound);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
              child: Row(children: [
                Text('External References', style: theme.textTheme.titleSmall),
                const Spacer(),
                PopupMenuButton<RefKind>(
                  tooltip: 'Attach',
                  icon: const Icon(Icons.add_link, size: 18),
                  onSelected: (k) => attachReference(doc, k),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: RefKind.xref, child: Text('Attach DWG/DXF…')),
                    PopupMenuItem(value: RefKind.image, child: Text('Attach Image…')),
                    PopupMenuItem(value: RefKind.pdf, child: Text('Attach PDF…')),
                  ],
                ),
                IconButton(
                  tooltip: 'Reload all',
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: list.isEmpty ? null : () => _run(refs.loadAll),
                ),
              ]),
            ),
            if (needsAccess)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: const Text('Grant access to a folder…'),
                  onPressed: _grant,
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: list.isEmpty
                  ? Center(child: Text('No external references', style: TextStyle(color: theme.colorScheme.outline)))
                  : ListView(children: [for (final r in list) _tile(context, r)]),
            ),
          ]);
        },
      ),
    );
  }

  Widget _tile(BuildContext context, ReferenceInfo r) {
    final theme = Theme.of(context);
    final color = switch (r.status) {
      RefStatus.loaded => Colors.green,
      RefStatus.unloaded => theme.colorScheme.outline,
      RefStatus.needsAccess => Colors.orange,
      _ => theme.colorScheme.error,
    };
    final icon = switch (r.kind) { RefKind.xref => Icons.layers_outlined, RefKind.image => Icons.image_outlined, RefKind.pdf => Icons.picture_as_pdf_outlined };
    return ListTile(
      key: Key('ref_${r.name}'),
      dense: true,
      leading: Icon(icon, size: 18),
      title: Text('${r.name}${r.overlay ? ' (overlay)' : ''}', overflow: TextOverflow.ellipsis),
      subtitle: Text(r.error ?? r.resolvedPath ?? r.savedPath, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(4)),
          child: Text(r.status.label, style: TextStyle(fontSize: 10, color: color)),
        ),
        PopupMenuButton<String>(
          iconSize: 16,
          onSelected: (a) => switch (a) {
            'reload' => _run(() => refs.reload(r)),
            'unload' => _run(() async => refs.unload(r.blockName!)),
            'detach' => _run(() async => refs.detach(r.blockName!)),
            'bind' => _run(() async => refs.bind(r.blockName!)),
            'locate' => _locate(r),
            _ => null,
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'reload', child: Text('Reload')),
            if (r.kind == RefKind.xref) ...[
              const PopupMenuItem(value: 'unload', child: Text('Unload')),
              const PopupMenuItem(value: 'bind', child: Text('Bind')),
              const PopupMenuItem(value: 'detach', child: Text('Detach')),
            ],
            const PopupMenuItem(value: 'locate', child: Text('Change path…')),
          ],
        ),
      ]),
    );
  }
}

/// Banner listing files that changed on disk.
class FileNoticeBar extends StatelessWidget {
  final DocumentState doc;
  final Future<void> Function() reloadDrawing;
  const FileNoticeBar({super.key, required this.doc, required this.reloadDrawing});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<FileNotice>>(
        valueListenable: doc.notices,
        builder: (context, notices, _) => Column(mainAxisSize: MainAxisSize.min, children: [
          for (final n in notices)
            Container(
              key: Key('notice_${n.name}'),
              color: const Color(0xFF5A4A12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: Row(children: [
                const Icon(Icons.sync_problem, size: 16, color: Colors.white),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    n.reference != null ? 'Reference "${n.name}" changed on disk.' : '${n.name} was changed outside OpenDraft.',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    doc.dismissNotice(n);
                    if (n.reference != null) {
                      await doc.refs.reload(n.reference);
                    } else {
                      await reloadDrawing();
                    }
                  },
                  child: const Text('Reload'),
                ),
                TextButton(onPressed: () => doc.dismissNotice(n), child: const Text('Dismiss')),
              ]),
            ),
        ]),
      );
}
