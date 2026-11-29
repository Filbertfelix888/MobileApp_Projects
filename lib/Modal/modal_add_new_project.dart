import 'package:flutter/material.dart';

import '../OfflineSync/offline_sync_bootstrap.dart';
import '../network.dart';

class ModalAddNewProject extends StatefulWidget {
  final VoidCallback onSuccess;

  const ModalAddNewProject({super.key, required this.onSuccess});

  @override
  State<ModalAddNewProject> createState() => _ModalAddNewProjectState();
}

class _ModalAddNewProjectState extends State<ModalAddNewProject> {
  final _formKey = GlobalKey<FormState>();

  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _dueDateController = TextEditingController();

  DateTime? _selectedDate = DateTime.now();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    // Default nilai due_date adalah hari ini (setara dayjs())
    _updateDateText(_selectedDate);
  }

  void _updateDateText(DateTime? date) {
    if (date != null) {
      _dueDateController.text =
          "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
    }
  }

  // Handle Pemilihan DatePicker (minDate = DateTime.now())
  Future<void> _selectDate(BuildContext context) async {
    final DateTime now = DateTime.now();
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? now,
      firstDate: now, // minDate: dayjs()
      lastDate: DateTime(now.year + 10),
    );

    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
        _updateDateText(picked);
      });
    }
  }

  Future<void> _handleSubmit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      final payload = {
        'title': _titleController.text,
        'description': _descriptionController.text,
        // Format ISO String setara datetime.getIsoString() di React
        'due_date': _selectedDate?.toUtc().toIso8601String(),
      };

      // Memanggil API Create Board dari network.dart
      await BoardService.createBoard(payload);

      if (mounted) {
        Navigator.pop(context); // Tutup modal
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Berhasil membuat proyek baru !')),
        );
        widget.onSuccess(); // Refresh data di home_page
      }
    } catch (error) {
      // Bila gagal karena backend tidak terjangkau (offline), proyek
      // disimpan lokal lewat fitur Offline Sync dan disinkronkan nanti —
      // bukan ditolak dengan pesan error mentah.
      var savedOffline = false;
      if (error is! UnauthorizedException) {
        savedOffline = await OfflineSync.saveProjectOfflineIfUnreachable(
          title: _titleController.text,
          description: _descriptionController.text,
          dueDate: _selectedDate,
        );
      }
      if (savedOffline) {
        if (mounted) {
          Navigator.pop(context); // Tutup modal
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Kamu sedang offline — proyek disimpan di perangkat dan '
                'akan tersinkron saat kembali online',
              ),
            ),
          );
          widget.onSuccess(); // Refresh data di home_page
        }
      } else if (error is! UnauthorizedException && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString().replaceAll('Exception: ', '')),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _dueDateController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        constraints: BoxConstraints(
          minWidth: 280,
          maxWidth: 440,
          maxHeight: MediaQuery.sizeOf(context).height * .9,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Buat proyek baru',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),

              // Tampilan Loading jika _isLoading == true (setara renderLoading)
              if (_isLoading)
                const SizedBox(
                  height: 250,
                  child: Center(child: CircularProgressIndicator()),
                )
              // Tampilan Form jika sedang tidak loading (setara renderForm)
              else
                Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Field: Nama Proyek
                      TextFormField(
                        controller: _titleController,
                        decoration: InputDecoration(
                          labelText: 'Nama proyek',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Nama proyek wajib diisi';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // Field: Deskripsi Proyek (multiline / rows={5})
                      TextFormField(
                        controller: _descriptionController,
                        maxLines: 4,
                        decoration: InputDecoration(
                          labelText: 'Deskripsi',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          contentPadding: const EdgeInsets.all(12),
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Deskripsi wajib diisi';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // Field: DatePicker Deadline Proyek
                      TextFormField(
                        controller: _dueDateController,
                        readOnly: true,
                        onTap: () => _selectDate(context),
                        decoration: InputDecoration(
                          labelText: 'Deadline proyek',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          suffixIcon: const Icon(Icons.calendar_today_outlined),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Deadline proyek wajib diisi';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 20),

                      // Actions: Save or cancel.
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                            onPressed: _isLoading ? null : _handleSubmit,
                            child: const Text('Simpan'),
                          ),
                          TextButton(
                            onPressed: _isLoading
                                ? null
                                : () => Navigator.pop(context),
                            child: const Text('Batalkan'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
