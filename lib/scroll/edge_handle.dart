import 'package:flutter/material.dart';

const scrollHandleWidth = 24;
const scrollHandleHeight = 72;
const scrollHandleVisualWidth = 4.5;
const scrollHandleVisualHeight = 36.0;

int scrollHandleTop(double screenHeight, double centerFraction) =>
    (screenHeight * centerFraction.clamp(.35, .98) - scrollHandleHeight / 2)
        .clamp(0.0, screenHeight - scrollHandleHeight)
        .round();

class ScrollEdgeHandle extends StatelessWidget {
  const ScrollEdgeHandle({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: scrollHandleWidth.toDouble(),
    height: scrollHandleHeight.toDouble(),
    child: const Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: scrollHandleVisualWidth,
        height: scrollHandleVisualHeight,
        child: ColoredBox(color: Color(0xff39ff14)),
      ),
    ),
  );
}
