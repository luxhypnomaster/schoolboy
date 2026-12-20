import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  bool _scanned = false;
  int _scanner = 0;

  void _onDetect(BarcodeCapture capture) {
    if (_scanned || !mounted) return;
    final value = capture.barcodes
        .where((barcode) => barcode.format == BarcodeFormat.qrCode)
        .map((barcode) => barcode.rawValue)
        .whereType<String>()
        .where((text) => text.isNotEmpty)
        .firstOrNull;
    if (value == null) return;
    _scanned = true;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Сканировать QR')),
    body: SizedBox.expand(
      child: MobileScanner(
        key: ValueKey(_scanner),
        // No scanWindow. ML Kit decodes the complete camera image.
        fit: BoxFit.contain,
        onDetect: _onDetect,
        errorBuilder: (_, _) => Center(
          child: TextButton(
            onPressed: () => setState(() => _scanner++),
            child: const Text('Повторить запуск камеры'),
          ),
        ),
      ),
    ),
  );
}
