import 'package:flutter/material.dart';

import 'sync_controller.dart';
import 'sync_models.dart';

/// Bottom sheet allowing the user to inspect field-by-field differences
/// and choose Server version, Local version, or field-by-field Merge.
class ConflictResolutionSheet extends StatefulWidget {
  final SyncConflict conflict;
  final SyncController controller;

  const ConflictResolutionSheet({
    super.key,
    required this.conflict,
    required this.controller,
  });

  @override
  State<ConflictResolutionSheet> createState() =>
      _ConflictResolutionSheetState();
}

class _ConflictResolutionSheetState extends State<ConflictResolutionSheet> {
  // true = use local value for field, false = use server value for field
  final Map<String, bool> _useLocalChoice = {};
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    for (final fc in widget.conflict.fieldConflicts) {
      _useLocalChoice[fc.field] = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflict = widget.conflict;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Selesaikan Konflik: ${conflict.entityTitle}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                conflict.conflictType == 'delete_update_conflict'
                    ? 'Item ini diubah atau dihapus di server saat kamu offline.'
                    : 'Anggota tim lain mengubah field yang sama saat kamu offline. Pilih versi yang dipertahankan.',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 16),
              ...conflict.fieldConflicts.map((fc) {
                final pickLocal = _useLocalChoice[fc.field] ?? true;
                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Field: ${fc.field}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 8),
                        RadioGroup<bool>(
                          groupValue: pickLocal,
                          onChanged: (v) => setState(
                            () => _useLocalChoice[fc.field] = v ?? true,
                          ),
                          child: Column(
                            children: [
                              RadioListTile<bool>(
                                dense: true,
                                value: true,
                                title: Text(
                                  'Perubahan offline-mu: ${fc.localValue}',
                                ),
                              ),
                              RadioListTile<bool>(
                                dense: true,
                                value: false,
                                title: Text(
                                  'Versi server terbaru: ${fc.serverValue}',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _submitting ? null : _acceptServer,
                      child: const Text('Pakai Versi Server'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: _submitting ? null : _applySelection,
                      child: const Text('Terapkan Pilihan'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _acceptServer() async {
    setState(() => _submitting = true);
    await widget.controller.resolveKeepServer(widget.conflict);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _applySelection() async {
    setState(() => _submitting = true);
    final merged = Map<String, dynamic>.from(widget.conflict.localPayload);
    for (final fc in widget.conflict.fieldConflicts) {
      final pickLocal = _useLocalChoice[fc.field] ?? true;
      merged[fc.field] = pickLocal ? fc.localValue : fc.serverValue;
    }
    await widget.controller.resolveWithCustomPayload(widget.conflict, merged);
    if (mounted) Navigator.of(context).pop();
  }
}
