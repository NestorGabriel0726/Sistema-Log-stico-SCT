import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'app_spacing.dart';

enum ScreenDeviceType { mobile, tablet, desktop }

abstract class AppResponsive {
  static ScreenDeviceType deviceType(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width < AppSpacing.breakpointMobile) return ScreenDeviceType.mobile;
    if (width < AppSpacing.breakpointTablet) return ScreenDeviceType.tablet;
    return ScreenDeviceType.desktop;
  }

  static bool isMobile(BuildContext context) =>
      MediaQuery.sizeOf(context).width < AppSpacing.breakpointMobile;

  static bool isTablet(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return width >= AppSpacing.breakpointMobile &&
        width < AppSpacing.breakpointTablet;
  }

  static bool isDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= AppSpacing.breakpointTablet;

  static double dialogWidth(BuildContext context, {double max = 560}) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    return math.min(screenWidth * 0.94, max);
  }
}

/// Widget para centralizar conteúdo garantindo largura máxima confortável em tablets e desktops.
class ResponsiveCenter extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final EdgeInsetsGeometry padding;

  const ResponsiveCenter({
    super.key,
    required this.child,
    this.maxWidth = AppSpacing.formMaxWidth,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

