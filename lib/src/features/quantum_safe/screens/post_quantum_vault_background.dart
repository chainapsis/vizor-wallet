import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'vault_orb_presets.dart';
import 'vault_orb_style.dart';

/// Geometry is relative to the Vault pane, not the app window or sidebar.
/// Preserve Umbra's landscape and portrait defaults without a jump at square.
@immutable
class VaultOrbGeometry {
  const VaultOrbGeometry(this.scale);
  factory VaultOrbGeometry.forSize(Size size) {
    final t = ((size.height / math.max(1, size.width) - 1) / .5).clamp(
      0.0,
      1.0,
    );
    final eased = t * t * (3 - 2 * t);
    return VaultOrbGeometry(1 + (orbStyleDark.phoneScale - 1) * eased);
  }
  final double scale;
}

/// Per-view, reversible cadence. Temporary sync/resize work must never leave
/// the vault permanently frozen. Inspect raster work, not ticker callbacks.
class VaultOrbCadence {
  int _samples = 0, _slow = 0, _goodWindows = 0;
  bool halfRate = false;
  void record(Duration rasterDuration) {
    _samples++;
    if (rasterDuration > const Duration(milliseconds: 22)) _slow++;
    if (_samples < 60) return;
    if (_slow >= 15) {
      halfRate = true;
      _goodWindows = 0;
    } else if (_slow == 0 && ++_goodWindows >= 3) {
      halfRate = false;
    } else if (_slow != 0) {
      _goodWindows = 0;
    }
    _samples = 0;
    _slow = 0;
  }
}

/// Designer Umbra shader; the clock repaints only the background.
/// A fixed phase supports deterministic captures of the real shader.
class PostQuantumVaultBackground extends StatefulWidget {
  const PostQuantumVaultBackground({required this.dark, this.phase, super.key});
  final bool dark;
  final double? phase;
  static ui.FragmentProgram? _compiledProgram;
  static Future<ui.FragmentProgram>? _program;
  static Future<ui.FragmentProgram> loadProgram() async {
    if (_compiledProgram case final program?) return program;
    return _compiledProgram = await (_program ??= ui.FragmentProgram.fromAsset(
      'shaders/vault_orb.frag',
    ));
  }

  @override
  State<PostQuantumVaultBackground> createState() => _BackgroundState();
}

class _BackgroundState extends State<PostQuantumVaultBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: orbStyleDark.loop,
  )..addListener(_tick);
  late final ValueNotifier<double> _phase = ValueNotifier(widget.phase ?? 0);
  ui.FragmentShader? _shader;
  VaultOrbCadence _cadence = VaultOrbCadence();
  bool _foreground = true, _observingTimings = false;
  int _ticks = 0;

  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    PostQuantumVaultBackground.loadProgram()
        .then((program) {
          if (!mounted) return;
          setState(() => _shader = program.fragmentShader());
          _updateClock();
        })
        .catchError((Object error, StackTrace stack) {
          PostQuantumVaultBackground._program = null;
          if (!mounted) return;
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'post_quantum_vault_background',
            ),
          );
        });
  }

  void _tick() {
    if (!_cadence.halfRate || (++_ticks).isEven) _phase.value = _clock.value;
  }

  void _timings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _cadence.record(timing.rasterDuration);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateClock();
  }

  @override
  void didUpdateWidget(PostQuantumVaultBackground old) {
    super.didUpdateWidget(old);
    if (widget.phase != null) _phase.value = widget.phase!;
    if (old.phase != null && widget.phase == null) _clock.value = _phase.value;
    _updateClock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateClock();
  }

  void _updateClock() {
    final enabled =
        _shader != null &&
        _foreground &&
        widget.phase == null &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    if (enabled && !_clock.isAnimating) {
      _cadence = VaultOrbCadence();
      _clock.repeat();
    } else if (!enabled && _clock.isAnimating) {
      _clock.stop();
    }
    final observe = enabled && !kDebugMode;
    if (observe != _observingTimings) {
      _observingTimings = observe;
      if (observe) {
        SchedulerBinding.instance.addTimingsCallback(_timings);
      } else {
        SchedulerBinding.instance.removeTimingsCallback(_timings);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_observingTimings) {
      SchedulerBinding.instance.removeTimingsCallback(_timings);
    }
    _clock.dispose();
    _phase.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.dark ? orbStyleDark : orbStyleLight;
    return IgnorePointer(
      child: RepaintBoundary(
        child: _shader == null
            ? ColoredBox(color: style.backgroundColor)
            : CustomPaint(painter: _VaultPainter(_shader!, style, _phase)),
      ),
    );
  }
}

class _VaultPainter extends CustomPainter {
  _VaultPainter(this.shader, this.style, this.phase) : super(repaint: phase);
  final ui.FragmentShader shader;
  final OrbStyle style;
  final ValueListenable<double> phase;
  late final List<double> _uniforms = style.staticUniforms();
  late final Paint _paint = Paint()..shader = shader;
  @override
  void paint(Canvas canvas, Size size) {
    var index = 0;
    void float(double value) => shader.setFloat(index++, value);
    float(size.width);
    float(size.height);
    float(phase.value);
    _uniforms.forEach(float);
    shader.setFloat(80, VaultOrbGeometry.forSize(size).scale);
    // The last vec4 has three unused padding components.
    for (var i = 81; i < 84; i++) {
      shader.setFloat(i, 0);
    }
    canvas.drawRect(Offset.zero & size, _paint);
  }

  @override
  bool shouldRepaint(_VaultPainter old) =>
      old.shader != shader || old.style != style || old.phase != phase;
}
