import 'package:flutter/widgets.dart';

/// 手机竖屏 / 窄窗口阈值：小于该宽度时详情页使用单列手机排版。
const double kPhoneWidthBreakpoint = 600;

/// 最短边达到该值时按平板处理（桌面端另有宽屏布局，不使用此阈值）。
const double kTabletShortestSide = 600;

bool isPhoneWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width < kPhoneWidthBreakpoint;

bool isTabletSurface(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide >= kTabletShortestSide;
