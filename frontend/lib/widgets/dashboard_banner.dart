import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// The Dashboard hero banner (the supplied `dashboard_banner.jpg` artwork).
/// The artwork already carries the headline and an "Upload Report" button, so
/// the whole banner is tappable and opens the upload screen.
class DashboardBanner extends StatelessWidget {
  final VoidCallback onTap;

  const DashboardBanner({super.key, required this.onTap});

  // Pixel size of the asset, so the banner keeps its exact proportions at
  // every width (no cropping of the text or the button).
  static const double _aspect = 1600 / 533;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(22);
    return Semantics(
      button: true,
      label: 'Upload Report',
      child: Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: AppTheme.blue.withValues(alpha: 0.20),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: AspectRatio(
            aspectRatio: _aspect,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.asset(
                  'assets/images/dashboard_banner.jpg',
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (context, error, stackTrace) => Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(colors: [AppTheme.navy, AppTheme.blue]),
                    ),
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.all(20),
                    child: const Text(
                      'Win/Loss & Bonus Calculation',
                      style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onTap),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
