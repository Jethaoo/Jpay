import 'package:flutter/material.dart';

/// Opens a receipt photo full screen: pinch to zoom, drag to pan,
/// double-tap to zoom in on a spot and double-tap again to reset.
Future<void> showReceiptViewer(BuildContext context, ImageProvider image) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ReceiptViewerScreen(image: image),
    ),
  );
}

class ReceiptViewerScreen extends StatefulWidget {
  final ImageProvider image;

  const ReceiptViewerScreen({super.key, required this.image});

  static const doubleTapScale = 2.5;

  @override
  State<ReceiptViewerScreen> createState() => _ReceiptViewerScreenState();
}

class _ReceiptViewerScreenState extends State<ReceiptViewerScreen> {
  final _transform = TransformationController();
  Offset _doubleTapAt = Offset.zero;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _onDoubleTap() {
    if (_transform.value.getMaxScaleOnAxis() > 1.01) {
      _transform.value = Matrix4.identity();
      return;
    }
    // Scale around the tapped point so that spot stays under the finger.
    const scale = ReceiptViewerScreen.doubleTapScale;
    _transform.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(
        -_doubleTapAt.dx * (scale - 1),
        -_doubleTapAt.dy * (scale - 1),
        0,
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Black like a photo viewer, in light and dark mode.
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Receipt'),
      ),
      body: GestureDetector(
        onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
        onDoubleTap: _onDoubleTap,
        child: InteractiveViewer(
          transformationController: _transform,
          minScale: 1,
          maxScale: 6,
          child: SizedBox.expand(
            child: Image(
              image: widget.image,
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
              errorBuilder: (_, _, _) => const Center(
                child: Text(
                  "Couldn't load the receipt photo.",
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
