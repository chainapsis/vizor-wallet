// Designer defaults; keep visual tuning aligned with umbra-orb.
import 'package:flutter/widgets.dart';

import 'vault_orb_style.dart';

// Paste the web tuner's "Copy Dart" output over the matching constant: the
// tuner names it orbStyleDark or orbStyleLight after its mode.
//
// Crop. The orb fills the box it is given, so the canvas size and aspect ratio
// are the layout's: the whole window, one pane, a SizedBox or an AspectRatio.
// Inside that box three values frame it, in both constants below:
//   center      where the hexagon sits, 0..1 of the canvas (0.5, 0.5 = middle)
//   radius      its half-height, as a fraction of the canvas's shorter side;
//               this is the size on a landscape canvas (the 1080x720 window)
//   phoneScale  zoom on the whole look on a portrait canvas (phones and the
//               416x851 window); 1.75 crops the hexagon at the screen's sides
// Every platform uses the same values: the canvas's shape decides, never the OS.

/// Umbra, dark: a matte charcoal hexagon lifted by a soft violet underglow.
const orbStyleDark = OrbStyle(
  loop: Duration(seconds: 50),
  center: Offset(0.5, 0.5),
  radius: 0.32,
  phoneScale: 1.75,
  breath: 0.003,
  orbShade: 0,
  orbFill: 1,
  orbRim: 0.09,
  orbRimFalloff: 2.1,
  shapeRoundness: 0.25,
  shapeRotation: 30,
  lightAngle: 90,
  asymmetry: 0.92,
  ringWidth: 0.0005,
  ringIntensity: 0,
  ringDispersion: 0,
  ring2: 0,
  ring2Offset: -0.03,
  glowSize: 0.065,
  glowIntensity: 0.25,
  haloSize: 0.13,
  haloIntensity: 0.05,
  colorSpread: 0.025,
  spectrum: 0,
  filaments: 0.15,
  filamentCount: 25,
  filamentStretch: 0,
  filamentTwist: 0.02,
  filamentDetail: 0.03,
  prominence: 0,
  disk: 0,
  diskInner: 1,
  diskOuter: 1.5,
  diskTilt: 0,
  diskRoll: -45,
  diskLens: 0,
  doppler: 0,
  waves: 0.02,
  waveCount: 20,
  waveDispersion: 0.06,
  waveTwist: 0,
  waveSpeed: 1,
  waveReach: 0.2,
  orbits: 0,
  orbitCount: 0,
  orbitSpread: 0,
  orbitTrail: 0.02,
  orbitSpeed: 0,
  spin: 1,
  evolve: 1,
  vignette: 0,
  exposure: 1,
  dither: 1,
  lightMode: false,
  backgroundColor: Color(0xFF0F0F0F),
  orbColor: Color(0xFF0F0F0F),
  ringColor: Color(0xFFFFFFFF),
  innerColor: Color(0xFFCAC7E0),
  outerColor: Color(0xFFE7E5FF),
  accentColor: Color(0xFFFFFFFF),
  leftColor: Color(0xFFD9CBF0),
  rightColor: Color(0xFFC8DDEB),
);

/// Umbra, light: the same hexagon on an off-white page, lit by a soft lavender
/// haze instead of a shadow: blue-grey at the sides of the lit edge
/// ([leftColor], [rightColor]), lavender where the light falls ([innerColor]),
/// with fine filaments and iridescent ripples, like light through frosted
/// glass. The strongest glow shows exactly those colors.
const orbStyleLight = OrbStyle(
  loop: Duration(seconds: 50),
  center: Offset(0.5, 0.5),
  radius: 0.32,
  phoneScale: 1.75,
  breath: 0.003,
  orbShade: 0,
  orbFill: 1,
  orbRim: 0.2,
  orbRimFalloff: 2.1,
  shapeRoundness: 0.25,
  shapeRotation: 30,
  lightAngle: 90,
  asymmetry: 0.9,
  ringWidth: 0.0005,
  ringIntensity: 0,
  ringDispersion: 0,
  ring2: 0,
  ring2Offset: -0.03,
  glowSize: 0.09,
  glowIntensity: 0.45,
  haloSize: 0.3,
  haloIntensity: 0.14,
  colorSpread: 0.06,
  spectrum: 1,
  filaments: 0.25,
  filamentCount: 25,
  filamentStretch: 0,
  filamentTwist: 0.02,
  filamentDetail: 0.47,
  prominence: 0,
  disk: 0,
  diskInner: 1,
  diskOuter: 1.5,
  diskTilt: 0,
  diskRoll: -45,
  diskLens: 0,
  doppler: 0,
  waves: 0.23,
  waveCount: 19,
  waveDispersion: 0.1,
  waveTwist: 0,
  waveSpeed: 1,
  waveReach: 0.25,
  orbits: 0,
  orbitCount: 0,
  orbitSpread: 0,
  orbitTrail: 0.02,
  orbitSpeed: 0,
  spin: 1,
  evolve: 1,
  vignette: 0,
  exposure: 1,
  dither: 1,
  lightMode: true,
  backgroundColor: Color(0xFFF7F7F7),
  orbColor: Color(0xFFF4F4F7),
  ringColor: Color(0xFFFFFFFF),
  innerColor: Color(0xFFC5BDE5),
  outerColor: Color(0xFFC7C6D7),
  accentColor: Color(0xFFFFFFFF),
  leftColor: Color(0xFF9BA3CA),
  rightColor: Color(0xFF9BA3CA),
);

/// The Umbra look for a brightness, such as
/// `MediaQuery.platformBrightnessOf(context)`.
OrbStyle orbStyleFor(Brightness brightness) =>
    brightness == Brightness.light ? orbStyleLight : orbStyleDark;
