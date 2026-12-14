import 'package:flutter/material.dart';

import '../../src/product.dart';
import '../theme/x_theme.dart';
import '../tokens/typography.dart';

/// Approved kit symbol, tinted with the current Studio accent. Never mirrored.
class XBrand extends StatelessWidget {
  const XBrand({super.key, this.size = 32, this.showName = false});

  final double size;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    return Semantics(
      label: productName,
      image: true,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        textDirection: TextDirection.ltr,
        children: [
          Image.asset(
            'assets/brand/symbol-white.png',
            width: size,
            height: size * 112 / 128,
            color: colors.primary,
            filterQuality: FilterQuality.high,
            matchTextDirection: false,
          ),
          if (showName) ...[
            const SizedBox(width: 8),
            Text(
              productName,
              textDirection: TextDirection.ltr,
              style: XType.card.copyWith(
                color: colors.textPrimary,
                letterSpacing: -0.3,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
