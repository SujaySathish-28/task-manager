import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class AssistantOrb extends StatefulWidget {
  const AssistantOrb({
    super.key,
    this.size = 96,
    this.animate = true,
    this.icon = Icons.auto_awesome_rounded,
  });

  final double size;
  final bool animate;
  final IconData icon;

  @override
  State<AssistantOrb> createState() => _AssistantOrbState();
}

class _AssistantOrbState extends State<AssistantOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant AssistantOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (widget.animate) {
      if (!_controller.isAnimating) _controller.repeat(reverse: true);
    } else {
      _controller.stop();
      _controller.value = 0.5;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = Curves.easeInOut.transform(_controller.value);
          final scale = 1 + (math.sin(progress * math.pi) * 0.035);
          final glow = 0.22 + (progress * 0.16);
          return Transform.scale(
            scale: scale,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: glow),
                    blurRadius: widget.size * 0.45,
                    spreadRadius: widget.size * 0.04,
                  ),
                ],
              ),
              child: child,
            ),
          );
        },
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary,
                scheme.primaryContainer,
                scheme.secondary.withValues(alpha: 0.9),
              ],
            ),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.35),
              width: 1.2,
            ),
          ),
          child: Icon(
            widget.icon,
            color: scheme.onPrimary,
            size: widget.size * 0.38,
          ),
        ),
      ),
    );
  }
}
