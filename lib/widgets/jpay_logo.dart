import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Premium fintech mark: gold Space Grotesk "j" on near-black.
/// Drawn, not an image, so it stays crisp at any size and matches
/// the Android adaptive launcher icon.
class JpayLogo extends StatelessWidget {
  const JpayLogo({super.key, this.size = 92});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: 'Jpay logo',
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.24),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1C1C20), Color(0xFF08080A)],
          ),
        ),
        alignment: Alignment.center,
        child: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFF5DCAA), Color(0xFFBE9146)],
          ).createShader(bounds),
          child: Text(
            'j',
            style: GoogleFonts.spaceGrotesk(
              fontSize: size * 0.72,
              fontWeight: FontWeight.w700,
              height: 1,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
