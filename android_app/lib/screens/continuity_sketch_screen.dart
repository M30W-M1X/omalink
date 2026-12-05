import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services/bridge_client.dart';
import '../theme/wizard_theme.dart';

class _SketchStroke {
  _SketchStroke({
    required this.color,
    required this.width,
    required this.points,
  });

  final Color color;
  final double width;
  final List<Offset> points;
}

class ContinuitySketchScreen extends StatefulWidget {
  const ContinuitySketchScreen({
    super.key,
    required this.client,
  });

  final BridgeClient client;

  @override
  State<ContinuitySketchScreen> createState() => _ContinuitySketchScreenState();
}

class _ContinuitySketchScreenState extends State<ContinuitySketchScreen> {
  final List<_SketchStroke> _strokes = <_SketchStroke>[];
  _SketchStroke? _activeStroke;
  int _selectedColorIdx = 0;
  double _strokeWidth = 4.5;
  bool _lightPaperBg = false;
  bool _sending = false;
  Size _canvasSize = const Size(360, 480);

  List<Color> get _palette => <Color>[
        WizardColors.cyanArcane,
        WizardColors.violetArcane,
        WizardColors.goldStarlight,
        WizardColors.emeraldSage,
        WizardColors.coralError,
        _lightPaperBg ? const Color(0xFF1A1B26) : const Color(0xFFF8FAFC),
      ];

  Future<Uint8List?> _renderPngBytes() async {
    if (_strokes.isEmpty) return null;
    const outW = 1280.0;
    final aspect = _canvasSize.width > 0 && _canvasSize.height > 0
        ? (_canvasSize.height / _canvasSize.width)
        : 0.75;
    final outH = (outW * aspect).clamp(640.0, 1800.0);
    final sx = outW / (_canvasSize.width > 0 ? _canvasSize.width : 360.0);
    final sy = outH / (_canvasSize.height > 0 ? _canvasSize.height : 480.0);
    final strokeScale = (sx + sy) * 0.5;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, outW, outH));

    final bgPaint = Paint()
      ..color = _lightPaperBg ? const Color(0xFFFDFBF7) : const Color(0xFF13141F);
    canvas.drawRect(Rect.fromLTWH(0, 0, outW, outH), bgPaint);

    for (final s in _strokes) {
      if (s.points.isEmpty) continue;
      final p = Paint()
        ..color = s.color
        ..strokeWidth = s.width * strokeScale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (s.points.length == 1) {
        final pt = Offset(s.points.first.dx * sx, s.points.first.dy * sy);
        canvas.drawCircle(
          pt,
          (s.width * strokeScale) * 0.5,
          Paint()..color = s.color,
        );
      } else {
        final path = Path()
          ..moveTo(s.points.first.dx * sx, s.points.first.dy * sy);
        for (var i = 1; i < s.points.length; i++) {
          path.lineTo(s.points[i].dx * sx, s.points[i].dy * sy);
        }
        canvas.drawPath(path, p);
      }
    }

    final picture = recorder.endRecording();
    final img = await picture.toImage(outW.round(), outH.round());
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  Future<void> _sendSketchToDesktop() async {
    if (_strokes.isEmpty || _sending) return;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => _sending = true);
    final png = await _renderPngBytes();
    if (png == null) {
      if (mounted) setState(() => _sending = false);
      return;
    }
    final ok = await widget.client.pushPngBytesToOmarchyClipboard(
      png,
      label: 'Continuity Sketch',
    );
    if (!mounted) return;
    setState(() => _sending = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Sketch copied to Omarchy clipboard! Press Ctrl+V on desktop.'
              : 'Could not send sketch to Omarchy clipboard.',
        ),
      ),
    );
    if (ok) {
      nav.pop();
    }
  }

  Future<void> _scanDocumentToDesktop() async {
    if (_sending) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    final ok = await widget.client.scanDocumentToOmarchyClipboard();
    if (!mounted) return;
    setState(() => _sending = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Document scan copied as PNG to Omarchy clipboard!'
              : 'Document scan cancelled or unavailable.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = _palette;
    final selectedColor = colors[_selectedColorIdx.clamp(0, colors.length - 1)];

    return Scaffold(
      backgroundColor: WizardColors.obsidian,
      appBar: AppBar(
        backgroundColor: WizardColors.obsidian,
        title: Text(
          'Continuity Sketch & Scan',
          style: TextStyle(
            color: WizardColors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: [
          IconButton(
            tooltip: _lightPaperBg ? 'Dark Slate Canvas' : 'Light Paper Canvas',
            onPressed: () => setState(() => _lightPaperBg = !_lightPaperBg),
            icon: Icon(
              _lightPaperBg ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
              color: WizardColors.goldStarlight,
            ),
          ),
          IconButton(
            tooltip: 'Undo Stroke',
            onPressed: _strokes.isEmpty
                ? null
                : () => setState(() => _strokes.removeLast()),
            icon: Icon(
              Icons.undo_rounded,
              color: _strokes.isEmpty ? WizardColors.textMuted : WizardColors.cyanArcane,
            ),
          ),
          IconButton(
            tooltip: 'Clear Canvas',
            onPressed: _strokes.isEmpty
                ? null
                : () => setState(_strokes.clear),
            icon: Icon(
              Icons.delete_sweep_outlined,
              color: _strokes.isEmpty ? WizardColors.textMuted : WizardColors.coralError,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Brush & Color Toolbar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  for (var i = 0; i < colors.length; i++)
                    GestureDetector(
                      onTap: () => setState(() => _selectedColorIdx = i),
                      child: Container(
                        width: 28,
                        height: 28,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          color: colors[i],
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _selectedColorIdx == i
                                ? WizardColors.textPrimary
                                : WizardColors.borderSubtle,
                            width: _selectedColorIdx == i ? 2.5 : 1.0,
                          ),
                        ),
                      ),
                    ),
                  const Spacer(),
                  SegmentedButton<double>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment<double>(value: 2.5, label: Text('S')),
                      ButtonSegment<double>(value: 4.5, label: Text('M')),
                      ButtonSegment<double>(value: 8.5, label: Text('L')),
                    ],
                    selected: <double>{_strokeWidth},
                    onSelectionChanged: (s) {
                      if (s.isNotEmpty) {
                        setState(() => _strokeWidth = s.first);
                      }
                    },
                  ),
                ],
              ),
            ),

            // Interactive Finger / Stylus Drawing Pad
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _canvasSize = Size(constraints.maxWidth, constraints.maxHeight);
                    return Container(
                      decoration: BoxDecoration(
                        color: _lightPaperBg
                            ? const Color(0xFFFDFBF7)
                            : const Color(0xFF13141F),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: WizardColors.borderSubtle),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (details) {
                          final stroke = _SketchStroke(
                            color: selectedColor,
                            width: _strokeWidth,
                            points: <Offset>[details.localPosition],
                          );
                          setState(() {
                            _activeStroke = stroke;
                            _strokes.add(stroke);
                          });
                        },
                        onPanUpdate: (details) {
                          final current = _activeStroke;
                          if (current == null) return;
                          setState(() {
                            current.points.add(details.localPosition);
                          });
                        },
                        onPanEnd: (_) => _activeStroke = null,
                        child: CustomPaint(
                          size: Size.infinite,
                          painter: _SketchCanvasPainter(
                            strokes: _strokes,
                            hintColor: _lightPaperBg
                                ? const Color(0xFF64748B)
                                : WizardColors.textMuted,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            // Bottom Action Bar: Document Scanner + Send Sketch PNG to PC
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _sending ? null : _scanDocumentToDesktop,
                      icon: const Icon(Icons.document_scanner_outlined, size: 18),
                      label: const Text('Scan Doc → PC'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: (_strokes.isEmpty || _sending) ? null : _sendSketchToDesktop,
                      style: FilledButton.styleFrom(
                        backgroundColor: WizardColors.cyanArcane,
                        foregroundColor: WizardColors.obsidian,
                      ),
                      icon: _sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Copy Sketch to PC'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SketchCanvasPainter extends CustomPainter {
  _SketchCanvasPainter({
    required this.strokes,
    required this.hintColor,
  });

  final List<_SketchStroke> strokes;
  final Color hintColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (strokes.isEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: 'Draw with finger or stylus — exports lossless PNG straight to Omarchy clipboard',
          style: TextStyle(color: hintColor.withValues(alpha: 0.65), fontSize: 13),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width - 48);
      tp.paint(
        canvas,
        Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2),
      );
      return;
    }

    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (s.points.length == 1) {
        canvas.drawCircle(s.points.first, s.width * 0.5, Paint()..color = s.color);
      } else {
        final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
        for (var i = 1; i < s.points.length; i++) {
          path.lineTo(s.points[i].dx, s.points[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SketchCanvasPainter oldDelegate) => true;
}
