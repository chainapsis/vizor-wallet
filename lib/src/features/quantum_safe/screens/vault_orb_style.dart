// Adapted from the designer-provided umbra-orb Flutter implementation.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Designer-supplied Umbra parameters, shared by both app themes.
///
/// Visual presets live in vault_orb_presets.dart. [center] and [radius] are
/// relative to the Vault content pane. The painter smoothly interpolates to
/// [phoneScale] on portrait canvases instead of jumping at a square aspect.
///
/// Sizes are fractions of the shortest side of the canvas; disk radii are in
/// orb radii; angles are in degrees. A layer whose intensity is 0 ([filaments],
/// [disk], [waves], [orbits], [prominence]) costs nothing: the shader skips it.
/// The `int` fields are integers on purpose: they keep the loop seamless.
@immutable
class OrbStyle {
  const OrbStyle({
    this.loop = const Duration(seconds: 50),
    this.center = const Offset(0.5, 0.5),
    this.radius = 0.32,
    this.phoneScale = 1.75,
    this.breath = 0.003,
    this.orbShade = 0,
    this.orbFill = 1,
    this.orbRim = 0.09,
    this.orbRimFalloff = 2.1,
    this.shapeRoundness = 0.25,
    this.shapeRotation = 30,
    this.lightAngle = 90,
    this.asymmetry = 0.92,
    this.ringWidth = 0.0005,
    this.ringIntensity = 0,
    this.ringDispersion = 0,
    this.ring2 = 0,
    this.ring2Offset = -0.03,
    this.glowSize = 0.065,
    this.glowIntensity = 0.25,
    this.haloSize = 0.13,
    this.haloIntensity = 0.05,
    this.colorSpread = 0.025,
    this.spectrum = 0,
    this.filaments = 0.15,
    this.filamentCount = 25,
    this.filamentStretch = 0,
    this.filamentTwist = 0.02,
    this.filamentDetail = 0.03,
    this.prominence = 0,
    this.disk = 0,
    this.diskInner = 1,
    this.diskOuter = 1.5,
    this.diskTilt = 0,
    this.diskRoll = -45,
    this.diskLens = 0,
    this.doppler = 0,
    this.waves = 0.02,
    this.waveCount = 20,
    this.waveDispersion = 0.06,
    this.waveTwist = 0,
    this.waveSpeed = 1,
    this.waveReach = 0.2,
    this.orbits = 0,
    this.orbitCount = 0,
    this.orbitSpread = 0,
    this.orbitTrail = 0.02,
    this.orbitSpeed = 0,
    this.spin = 1,
    this.evolve = 1,
    this.vignette = 0,
    this.exposure = 1,
    this.dither = 1,
    this.lightMode = false,
    this.backgroundColor = const Color(0xFF0F0F0F),
    this.orbColor = const Color(0xFF0F0F0F),
    this.ringColor = const Color(0xFFFFFFFF),
    this.innerColor = const Color(0xFFCAC7E0),
    this.outerColor = const Color(0xFFE7E5FF),
    this.accentColor = const Color(0xFFFFFFFF),
    this.leftColor = const Color(0xFFD9CBF0),
    this.rightColor = const Color(0xFFC8DDEB),
  });

  /// Length of one seamless loop.
  final Duration loop;

  /// Orb center, 0..1 of the canvas (0.5, 0.5 is the middle).
  final Offset center;

  /// Hexagon apothem (half its height with a flat edge on top), as a fraction
  /// of the canvas's shorter side. Tuner: Orb > Radius, 0.03..0.5.
  final double radius;

  /// Zoom on the whole look on a portrait canvas (see [isPhone]). Every size
  /// grows by this factor, the glow with the hexagon, as if the picture were
  /// scaled up; 1.75 lets the hexagon run past the sides of the screen, cropped
  /// by them. Text laid over the orb is not part of the shader and keeps its
  /// size.
  final double phoneScale;

  /// Whether a canvas of [size] gets [phoneScale]: it is taller than wide.
  ///
  /// That is Vizor's small layout (phones, and the desktop app's 416x851
  /// window) as opposed to its large one (the 1080x720 window). Vizor picks its
  /// layout from the window's shape the same way, so the crop follows the app
  /// on iOS, Android, macOS, Windows and Linux without platform checks, and
  /// switches live when the desktop window is resized, snapped or maximized.
  static bool isPhone(Size size) => size.height > size.width;

  /// Breathing: the radius swells and shrinks by this fraction once per loop
  /// (0.003 = 0.3%). Tuner: Orb > Breathing, 0..0.06.
  final double breath;

  /// Surface: faint diffuse light on the orb's face from [lightAngle], in
  /// [orbColor]. 0 keeps the face flat. Tuner: Orb > Surface, 0..0.5.
  final double orbShade;

  /// Flat fill of [orbColor] inside the orb. 0 keeps the orb a black occluder;
  /// 1 with [orbColor] equal to [backgroundColor] gives a matte orb that only
  /// shows through its rim and glow.
  final double orbFill;

  /// Inner rim: a fresnel glow just inside the edge, in the glow's edge color;
  /// its width is [orbRimFalloff]. Tuner: Orb > Inner rim, 0..2.
  final double orbRim;

  /// Exponent of the inner rim: 4 is a thin fresnel edge, ~2 a soft wide glow.
  /// Tuner: Orb > Rim falloff, 0.5..8.
  final double orbRimFalloff;

  /// Corner radius of the hexagon, as a fraction of its apothem: 0 is sharp,
  /// 0.25 the Umbra look. The apothem (centre to the middle of an edge) is
  /// [radius].
  final double shapeRoundness;

  /// Rotation of the hexagon in degrees: 0 points a corner up, 30 (the same as
  /// 90) lays a flat edge on top.
  final double shapeRotation;

  /// Direction the light comes from, in degrees: 0 = right, 90 = down.
  final double lightAngle;

  /// How much brighter every glow is on the side facing [lightAngle]: 0 is
  /// even all round, 1 puts nearly all of it on the lit side. Tuner: Light >
  /// Asymmetry, 0..1.
  final double asymmetry;

  /// Width of the thin limb ring, as a fraction of the shorter side (never
  /// thinner than a pixel). Also the line width of [orbits]. Tuner: Limb ring >
  /// Width, 0.0005..0.03.
  final double ringWidth;

  /// Brightness of the limb ring, in [ringColor]; 0 turns it off. Tuner: Limb
  /// ring > Intensity, 0..5.
  final double ringIntensity;

  /// Splits the limb ring into red, green and blue by this distance, like a
  /// lens. Tuner: Limb ring > Dispersion, 0..0.01.
  final double ringDispersion;

  /// Brightness of a second ring [ring2Offset] from the edge; 0 turns it off.
  /// Tuner: Limb ring > Outer ring, 0..3.
  final double ring2;

  /// Distance of the second ring from the edge, as a fraction of the shorter
  /// side; negative is inside the orb. Tuner: Limb ring > Outer gap,
  /// -0.03..0.06.
  final double ring2Offset;

  /// How far the main glow reaches past the edge, as a fraction of the shorter
  /// side. Tuner: Glow > Reach, 0.005..0.4.
  final double glowSize;

  /// Brightness of the main glow; in [lightMode], how strongly it tints the
  /// page. Tuner: Glow > Intensity, 0..5.
  final double glowIntensity;

  /// Reach of the wide, faint halo around the glow, as a fraction of the
  /// shorter side. Tuner: Glow > Halo reach, 0.02..1.5.
  final double haloSize;

  /// Brightness of the halo. Tuner: Glow > Halo, 0..1.5.
  final double haloIntensity;

  /// Distance past the edge over which the glow turns from its edge color
  /// ([innerColor], or the [spectrum] blend) to [outerColor], as a fraction of
  /// the shorter side. Tuner: Glow > Color shift, 0.005..0.6.
  final double colorSpread;

  /// Blends the glow across the lit edge from [leftColor] through [innerColor]
  /// to [rightColor], like light split by frosted glass: 0 is [innerColor] all
  /// round, 1 reaches the side colors. The blend wavers from filament to
  /// filament and drifts around the shape once per loop.
  final double spectrum;

  /// Streaky structure in the glow and the waves: 0 is smooth. Tuner:
  /// Filaments > Amount, 0..1.
  final double filaments;

  /// Filament cells around the shape. A whole number, so the pattern meets
  /// itself at the top. Tuner: Filaments > Count, 1..64.
  final int filamentCount;

  /// -1 bends the filaments into arcs around the orb, +1 into rays out from
  /// it. Tuner: Filaments > Arc / ray, -1..1.
  final double filamentStretch;

  /// Twists the filaments (and the disk's gas) into a log spiral; 0 is straight.
  /// Tuner: Filaments > Twist, -1.5..1.5.
  final double filamentTwist;

  /// Gain of the finer noise octaves: 0 is soft, 1 busy. See [evolve]. Tuner:
  /// Filaments > Detail, 0..1.
  final double filamentDetail;

  /// Small flames along the edge, in [accentColor]; 0 turns them off. Tuner:
  /// Filaments > Prominences, 0..3.
  final double prominence;

  /// Brightness of an accretion disk around the orb: its near half crosses in
  /// front, its far half hides behind. 0 turns it off. Tuner: Accretion disk >
  /// Intensity, 0..4.
  final double disk;

  /// Inner edge of the disk, in orb radii (1 is the orb's edge). Tuner:
  /// Accretion disk > Inner edge, 1..3.
  final double diskInner;

  /// Outer edge of the disk, in orb radii. Tuner: Accretion disk > Outer edge,
  /// 1.5..8.
  final double diskOuter;

  /// Disk inclination in degrees, 0 = edge-on.
  final double diskTilt;

  /// Turns the disk's plane within the picture, in degrees. Tuner: Accretion
  /// disk > Roll, -45..45.
  final double diskRoll;

  /// Brightness of the disk's lensed image, which wraps over and under the orb.
  /// Tuner: Accretion disk > Lensed arc, 0..2.
  final double diskLens;

  /// Brightens the disk's approaching (left) side and dims the other. Tuner:
  /// Accretion disk > Doppler, 0..0.95.
  final double doppler;

  /// Brightness of interference fringes travelling out from the edge, in the
  /// glow's colors; 0 turns them off. Tuner: Waves > Intensity, 0..3.
  final double waves;

  /// Density of the fringes: rings per shorter side of distance. Tuner: Waves >
  /// Density, 2..80.
  final double waveCount;

  /// Splits each fringe into red, green and blue, for an iridescent edge.
  /// Tuner: Waves > Dispersion, 0..0.3.
  final double waveDispersion;

  /// Turns the fringes into a spiral with this many arms; 0 keeps rings.
  /// Tuner: Waves > Twist, -6..6.
  final int waveTwist;

  /// Fringes that pass per loop, outward when positive. A whole number, so the
  /// loop stays seamless. Tuner: Waves > Speed, -6..6.
  final int waveSpeed;

  /// How far the fringes reach before fading, as a fraction of the shorter
  /// side. Tuner: Waves > Reach, 0.01..1.
  final double waveReach;

  /// Brightness of tilted rings of light with comet heads circling the orb; 0
  /// turns them off. Tuner: Orbits > Intensity, 0..4.
  final double orbits;

  /// Number of orbits. Tuner: Orbits > Count, 0..6.
  final int orbitCount;

  /// Gap between successive orbits, in orb radii (the first sits at 1.25).
  /// Tuner: Orbits > Spread, 0..0.6.
  final double orbitSpread;

  /// Length of each comet's tail, as a fraction of a turn. Tuner: Orbits >
  /// Trail, 0.02..1.
  final double orbitTrail;

  /// Turns per loop of the comet heads; alternate orbits run opposite ways.
  /// Tuner: Orbits > Speed, 0..6.
  final int orbitSpeed;

  /// Whole turns per loop of the filaments and disk (negative turns back).
  final int spin;

  /// Morph cycles per loop. At 1 only the finer filament octaves morph (the
  /// base noise wraps after one cell), so use 2 or more when [filamentDetail]
  /// is 0.
  final int evolve;

  /// Darkens the canvas toward its corners, in both modes. Tuner: Finish >
  /// Vignette, 0..1.
  final double vignette;

  /// Dark mode: overall brightness of the light before tone mapping. Light
  /// mode: how fast the ink builds up. Tuner: Finish > Exposure, 0.2..6.
  final double exposure;

  /// Anti-banding dither in 1/255 steps: 1 is invisible but removes banding.
  final double dither;

  /// Draws for a light page: every layer tints the page toward its color like
  /// ink instead of adding light, and the strongest glow shows exactly its
  /// color, never past it. [exposure] sets how quickly the ink builds up.
  /// Pair it with a light [backgroundColor].
  final bool lightMode;

  /// Page color outside the orb; also painted while the shader loads.
  final Color backgroundColor;

  /// Color of the orb's face ([orbFill]) and of its lit surface ([orbShade]).
  final Color orbColor;

  /// Color of the limb rings ([ringIntensity], [ring2]) and of the disk's
  /// doppler highlight.
  final Color ringColor;

  /// Glow color at the edge, also used by the inner rim. With [spectrum] above
  /// 0 it is the middle of the blend, where the light falls. Also the disk's hot
  /// inner gas.
  final Color innerColor;

  /// Glow color further out, reached over [colorSpread]. Also the color of the
  /// orbit lines.
  final Color outerColor;

  /// Color of prominences, of the disk's outer gas and of the comet heads.
  final Color accentColor;

  /// Glow color on the left of the lit edge, with the light from below; see
  /// [spectrum].
  final Color leftColor;

  /// Glow color on the right of the lit edge; see [spectrum].
  final Color rightColor;

  /// Shader uniforms from index 3 on, in the order `orb.frag` declares them.
  /// Indices 0..2 (size and phase) change every frame and are set separately.
  List<double> staticUniforms({bool phone = false}) {
    const deg = math.pi / 180;
    double lin(double c) =>
        math.pow(c, 2.2).toDouble(); // sRGB -> linear, as in the tuner
    List<double> rgb(Color c) => [lin(c.r), lin(c.g), lin(c.b)];
    return [
      center.dx, center.dy, radius, breath, lightAngle * deg, asymmetry,
      orbShade, orbRim, orbFill, orbRimFalloff, //
      ringWidth, ringIntensity, ringDispersion, ring2, ring2Offset, //
      glowSize, glowIntensity, haloSize, haloIntensity, colorSpread, //
      filaments, filamentCount.toDouble(), filamentStretch, filamentTwist,
      filamentDetail, prominence, //
      disk, diskInner, diskOuter, diskTilt * deg, diskRoll * deg, diskLens,
      doppler, //
      waves, waveCount, waveDispersion, waveTwist.toDouble(),
      waveSpeed.toDouble(), waveReach, //
      orbits, orbitCount.toDouble(), orbitSpread, orbitTrail,
      orbitSpeed.toDouble(), //
      spin.toDouble(), evolve.toDouble(), //
      vignette, exposure, dither, //
      shapeRoundness, shapeRotation * deg, lightMode ? 1 : 0, //
      ...rgb(backgroundColor), ...rgb(orbColor), ...rgb(ringColor),
      ...rgb(innerColor), ...rgb(outerColor), ...rgb(accentColor),
      spectrum, ...rgb(leftColor), ...rgb(rightColor),
      phone ? phoneScale : 1.0, // uScale
    ];
  }

  List<Object> get _props => [
    loop,
    center,
    radius,
    phoneScale,
    breath,
    orbShade,
    orbFill,
    orbRim,
    orbRimFalloff,
    shapeRoundness,
    shapeRotation,
    lightAngle,
    asymmetry,
    ringWidth,
    ringIntensity,
    ringDispersion,
    ring2,
    ring2Offset,
    glowSize,
    glowIntensity,
    haloSize,
    haloIntensity,
    colorSpread,
    spectrum,
    filaments,
    filamentCount,
    filamentStretch,
    filamentTwist,
    filamentDetail,
    prominence,
    disk,
    diskInner,
    diskOuter,
    diskTilt,
    diskRoll,
    diskLens,
    doppler,
    waves,
    waveCount,
    waveDispersion,
    waveTwist,
    waveSpeed,
    waveReach,
    orbits,
    orbitCount,
    orbitSpread,
    orbitTrail,
    orbitSpeed,
    spin,
    evolve,
    vignette,
    exposure,
    dither,
    lightMode,
    backgroundColor,
    orbColor,
    ringColor,
    innerColor,
    outerColor,
    accentColor,
    leftColor,
    rightColor,
  ];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrbStyle && listEquals(other._props, _props);

  @override
  int get hashCode => Object.hashAll(_props);
}
