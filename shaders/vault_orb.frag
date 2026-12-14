#version 460 core
#include <flutter/runtime_effect.glsl>

// Orb: a rounded hexagon backlit like an eclipse, with optional accretion disk,
// interference waves and orbiting light trails. The glow can run from one color to
// another around the shape, like light split by frosted glass. Light mode draws the
// same scene for a light page: the layers tint the page like ink instead of adding
// light, and the strongest glow shows exactly its picked color.
//
// Single source of truth: Flutter compiles this file, and the web tuner
// (tuner/index.html) fetches and compiles the same text.
//
// Why it stays smooth and cheap:
//   * value noise with a quintic fade (C2-smooth): soft structure, no grain;
//   * the noise lattice wraps around the circle and around the loop, so there
//     is no seam at +/-180 deg and the loop is exact (all speeds are integers);
//   * light is tone-mapped with a filmic curve, so highlights burn to white
//     instead of clipping flat;
//   * layers switched off (intensity 0) are skipped by uniform branches;
//   * a 1-LSB static dither removes 8-bit banding without visible noise.
//
// Uniform ORDER MATTERS: Flutter sets them by float index (see orb_background.dart).

// Pack the designer's 81 floats into 21 vec4 bindings. On Metal each
// standalone runtime uniform consumes a buffer binding (only 31 are available).
// Aliases retain the original parameter order and all visual calculations.
uniform vec4 uParams0;
uniform vec4 uParams1;
uniform vec4 uParams2;
uniform vec4 uParams3;
uniform vec4 uParams4;
uniform vec4 uParams5;
uniform vec4 uParams6;
uniform vec4 uParams7;
uniform vec4 uParams8;
uniform vec4 uParams9;
uniform vec4 uParams10;
uniform vec4 uParams11;
uniform vec4 uParams12;
uniform vec4 uParams13;
uniform vec4 uParams14;
uniform vec4 uParams15;
uniform vec4 uParams16;
uniform vec4 uParams17;
uniform vec4 uParams18;
uniform vec4 uParams19;
uniform vec4 uParams20;

#define uSize (vec2(uParams0.x, uParams0.y)) // floats 0..1
#define uPhase (uParams0.z) // floats 2..2
#define uCenter (vec2(uParams0.w, uParams1.x)) // floats 3..4
#define uRadius (uParams1.y) // floats 5..5
#define uBreath (uParams1.z) // floats 6..6
#define uLightAngle (uParams1.w) // floats 7..7
#define uAsymmetry (uParams2.x) // floats 8..8
#define uOrbShade (uParams2.y) // floats 9..9
#define uOrbRim (uParams2.z) // floats 10..10
#define uOrbFill (uParams2.w) // floats 11..11
#define uOrbRimFalloff (uParams3.x) // floats 12..12
#define uRingWidth (uParams3.y) // floats 13..13
#define uRingIntensity (uParams3.z) // floats 14..14
#define uRingDispersion (uParams3.w) // floats 15..15
#define uRing2 (uParams4.x) // floats 16..16
#define uRing2Offset (uParams4.y) // floats 17..17
#define uGlowSize (uParams4.z) // floats 18..18
#define uGlowIntensity (uParams4.w) // floats 19..19
#define uHaloSize (uParams5.x) // floats 20..20
#define uHaloIntensity (uParams5.y) // floats 21..21
#define uColorSpread (uParams5.z) // floats 22..22
#define uFilaments (uParams5.w) // floats 23..23
#define uFilamentCount (uParams6.x) // floats 24..24
#define uFilamentStretch (uParams6.y) // floats 25..25
#define uFilamentTwist (uParams6.z) // floats 26..26
#define uFilamentDetail (uParams6.w) // floats 27..27
#define uProminence (uParams7.x) // floats 28..28
#define uDisk (uParams7.y) // floats 29..29
#define uDiskInner (uParams7.z) // floats 30..30
#define uDiskOuter (uParams7.w) // floats 31..31
#define uDiskTilt (uParams8.x) // floats 32..32
#define uDiskRoll (uParams8.y) // floats 33..33
#define uDiskLens (uParams8.z) // floats 34..34
#define uDoppler (uParams8.w) // floats 35..35
#define uWaves (uParams9.x) // floats 36..36
#define uWaveCount (uParams9.y) // floats 37..37
#define uWaveDispersion (uParams9.z) // floats 38..38
#define uWaveTwist (uParams9.w) // floats 39..39
#define uWaveSpeed (uParams10.x) // floats 40..40
#define uWaveReach (uParams10.y) // floats 41..41
#define uOrbits (uParams10.z) // floats 42..42
#define uOrbitCount (uParams10.w) // floats 43..43
#define uOrbitSpread (uParams11.x) // floats 44..44
#define uOrbitTrail (uParams11.y) // floats 45..45
#define uOrbitSpeed (uParams11.z) // floats 46..46
#define uSpin (uParams11.w) // floats 47..47
#define uEvolve (uParams12.x) // floats 48..48
#define uVignette (uParams12.y) // floats 49..49
#define uExposure (uParams12.z) // floats 50..50
#define uDither (uParams12.w) // floats 51..51
#define uShapeRoundness (uParams13.x) // floats 52..52
#define uShapeRotation (uParams13.y) // floats 53..53
#define uLightMode (uParams13.z) // floats 54..54
#define uBg (vec3(uParams13.w, uParams14.x, uParams14.y)) // floats 55..57
#define uOrbColor (vec3(uParams14.z, uParams14.w, uParams15.x)) // floats 58..60
#define uRingColor (vec3(uParams15.y, uParams15.z, uParams15.w)) // floats 61..63
#define uInnerColor (vec3(uParams16.x, uParams16.y, uParams16.z)) // floats 64..66
#define uOuterColor (vec3(uParams16.w, uParams17.x, uParams17.y)) // floats 67..69
#define uAccentColor (vec3(uParams17.z, uParams17.w, uParams18.x)) // floats 70..72
#define uSpectrum (uParams18.y) // floats 73..73
#define uLeftColor (vec3(uParams18.z, uParams18.w, uParams19.x)) // floats 74..76
#define uRightColor (vec3(uParams19.y, uParams19.z, uParams19.w)) // floats 77..79
#define uScale (uParams20.x) // floats 80..80

out vec4 fragColor;

const float TAU = 6.28318530718;

// Light mode composites like ink on paper. Each layer adds its color weighted by
// how much of it lies on the pixel (light) and that amount itself (ink); the page
// then moves toward the weighted color as the ink thickens, and never past it.
// Dark mode only reads `light`.
void add(inout vec3 light, inout vec3 ink, vec3 color, vec3 amount) {
  light += color * amount;
  ink += amount;
}

// OKLab (L, a, b) of a linear sRGB color.
vec3 oklab(vec3 c) {
  float l = dot(c, vec3(0.4122214708, 0.5363325363, 0.0514459929));
  float m = dot(c, vec3(0.2119034982, 0.6806995451, 0.1073969566));
  float s = dot(c, vec3(0.0883024619, 0.2817188376, 0.6299787005));
  vec3 r = pow(max(vec3(l, m, s), 0.0), vec3(1.0 / 3.0));
  return vec3(dot(r, vec3(0.2104542553, 0.7936177850, -0.0040720468)),
              dot(r, vec3(1.9779984951, -2.4285922050, 0.4505937099)),
              dot(r, vec3(0.0259040371, 0.7827717662, -0.8086757660)));
}

// OKLab to linear sRGB. A color outside the screen's gamut loses chroma toward
// the grey of the same lightness instead of clipping, so its hue holds.
vec3 fromOklab(vec3 lab) {
  float L = lab.x;
  float l = L + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
  float m = L - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
  float s = L - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
  l = l * l * l;
  m = m * m * m;
  s = s * s * s;
  vec3 rgb = vec3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                  -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                  -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
  vec3 g = vec3(clamp(L * L * L, 0.0, 1.0));
  vec3 d = rgb - g;
  vec3 room = mix((1.0 - g) / max(d, 1e-6), g / max(-d, 1e-6), step(d, vec3(0.0)));
  // Rounding can land a hair outside [0, 1]; a negative would turn pow() into NaN.
  return clamp(g + d * min(1.0, min(room.x, min(room.y, room.z))), 0.0, 1.0);
}

float hash(vec3 p) {
  p = fract(p * vec3(0.1031, 0.1030, 0.0973));
  p += dot(p, p.yxz + 33.33);
  return fract((p.x + p.y) * p.z);
}

// Value noise, quintic fade. Periodic in x (period.x cells) and z (period.y cells).
float pnoise(vec3 p, vec2 period) {
  vec3 i = floor(p);
  vec3 f = p - i;
  vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  float x0 = mod(i.x, period.x);
  float x1 = mod(i.x + 1.0, period.x);
  float z0 = mod(i.z, period.y);
  float z1 = mod(i.z + 1.0, period.y);
  float y1 = i.y + 1.0;
  float a = mix(hash(vec3(x0, i.y, z0)), hash(vec3(x1, i.y, z0)), u.x);
  float b = mix(hash(vec3(x0, y1, z0)), hash(vec3(x1, y1, z0)), u.x);
  float c = mix(hash(vec3(x0, i.y, z1)), hash(vec3(x1, i.y, z1)), u.x);
  float d = mix(hash(vec3(x0, y1, z1)), hash(vec3(x1, y1, z1)), u.x);
  return mix(mix(a, b, u.y), mix(c, d, u.y), u.z);
}

// Polar fbm. a: angle in turns, r: radial coordinate, n: cells per turn
// (integer), m: time cells per loop (integer), up to 3 octaves.
float pfbm(float a, float r, float n, float m, int octaves, float gain) {
  float sum = 0.0;
  float norm = 0.0;
  float amp = 1.0;
  float s = 1.0;
  for (int o = 0; o < 3; o++) {
    if (o >= octaves) break;
    float fo = float(o);
    sum += amp * pnoise(vec3(a * n * s, r * s + 7.1 * fo, uPhase * m * s + 0.37 * fo),
                        vec2(n * s, max(m * s, 1.0)));
    norm += amp;
    amp *= gain;
    s *= 2.0;
  }
  return sum / norm;
}

// Rounded hexagon with apothem 1 and corner radius k (k = 1 is the unit circle),
// flat edge on top. x: signed distance to the edge. y: the gauge, |p| over the
// distance to the edge along the same ray, whose level sets are scaled copies of
// the shape, so the dome shading stays smooth into the corners.
vec2 roundHex(vec2 p, float k) {
  const vec3 K = vec3(-0.866025404, 0.5, 0.577350269);
  p = abs(p);
  p -= 2.0 * min(dot(K.xy, p), 0.0) * K.xy;   // fold into the top edge's 60 deg sector
  float r = 1.0 - k;                          // apothem of the sharp core
  float hx = K.z * r;                         // half length of the flat part
  vec2 q = p - vec2(clamp(p.x, -hx, hx), r);
  float sd = length(q) * sign(q.y) - k;
  float l = length(p);
  vec2 u = p / max(l, 1e-6);
  float t = 1.0 / max(u.y, 1e-3);             // the ray leaves through the flat part,
  if (abs(u.x) * t > hx) {                    // or else through the corner arc
    vec2 c = vec2(sign(u.x) * hx, r);
    float b = dot(u, c);
    t = b + sqrt(max(b * b - dot(c, c) + k * k, 0.0));
  }
  return vec2(sd, l / t);
}

vec3 aces(vec3 x) {
  return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

// Accretion disk color (rgb) and emission (a) at disk radius rho (in orb radii), angle phi.
vec4 disk(float rho, float phi, int octaves, vec3 inner, vec3 accent, vec3 ring) {
  float rin = uDiskInner;
  float rout = max(uDiskOuter, rin + 0.1);
  float body = smoothstep(rin, rin * 1.06 + 0.03, rho) * (1.0 - smoothstep(rin + (rout - rin) * 0.45, rout, rho));
  if (body <= 0.0) return vec4(0.0);
  float fall = pow(rin / max(rho, rin), 1.6);
  float lr = log(max(rho, 1e-3));
  // Inner gas orbits faster: two layers at 2x and 1x spin, blended by radius.
  float a = phi / TAU + uFilamentTwist * lr;
  float n1 = pfbm(a - 2.0 * uSpin * uPhase, lr * 5.0, 10.0, uEvolve, octaves, 0.65);
  float n2 = pfbm(a - uSpin * uPhase, lr * 5.0 + 3.0, 10.0, uEvolve, octaves, 0.65);
  float tex = smoothstep(0.28, 0.78, mix(n1, n2, smoothstep(rin, rout, rho)));
  float beam = max(1.0 - uDoppler * cos(phi), 0.06); // left side approaches us
  float heat = 1.0 - smoothstep(rin, rin + (rout - rin) * 0.6, rho);
  vec3 col = mix(inner, accent, heat);
  col = mix(col, ring, 0.35 * uDoppler * max(-cos(phi), 0.0));
  return vec4(col, body * fall * mix(0.12, 1.9, tex) * beam * uDisk);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  float mn = min(uSize.x, uSize.y) * max(uScale, 1e-3);   // zoom scales every size alike
  float px = 1.0 / mn;
  vec2 p = (fc - uCenter * uSize) / mn;   // y points down, like Flutter
  float d = length(p);
  float theta = atan(p.y, p.x);
  float turn = theta / TAU;
  float t = uPhase * TAU;

  float R = max(uRadius * (1.0 + uBreath * sin(t)), 1e-4);

  // The hexagon (radius = apothem), turned so rotation 0 points a corner up.
  // Every layer that hugs the limb follows its edge.
  float ha = uShapeRotation + TAU / 12.0;
  float hc = cos(ha);
  float hs = sin(ha);
  vec2 hex = roundHex(vec2(hc * p.x + hs * p.y, -hs * p.x + hc * p.y) / R,
                      clamp(uShapeRoundness, 0.0, 1.0));
  float x = hex.x * R;                     // signed distance to the limb
  float rr = min(hex.y, 1.0);              // 0 at the centre, 1 on the limb
  float xo = max(x, 0.0);
  float outside = smoothstep(-px, px, x);
  float inside = 1.0 - outside;
  float lr = max(log(max(R + x, 1e-4) / R), -3.0);

  vec2 ldir = vec2(cos(uLightAngle), sin(uLightAngle));
  float lit = 0.5 + 0.5 * dot(p / max(d, 1e-4), ldir);
  float asym = mix(1.0, 0.12 + 1.5 * lit * lit, uAsymmetry);

  vec3 light = vec3(0.0);
  vec3 ink = vec3(0.0);

  // Filaments: streamers (radial) or arcs (orbital), twisted, spun by whole turns.
  float fil = 0.5;
  if (uFilaments > 0.0 || uWaves > 0.0) {
    float n = max(floor(uFilamentCount + 0.5), 1.0);
    float a = turn + uFilamentTwist * lr - uSpin * uPhase;
    float r = lr * n / TAU * exp2(-3.0 * uFilamentStretch);
    fil = smoothstep(0.2, 0.8, pfbm(a, r, n, uEvolve, 3, uFilamentDetail));
  }

  // Corona / atmosphere: perceptual falloffs (x2.2, computed in linear light).
  float fl = mix(1.0, 0.3 + 1.4 * fil, uFilaments);
  float fb = mix(1.0, 0.2 + 1.6 * fil, uFilaments);
  float glow = uGlowIntensity * fb * exp(-2.2 * xo / max(uGlowSize * fl, 1e-4));
  float halo = uHaloIntensity * exp(-2.2 * xo / max(uHaloSize * mix(1.0, fl, 0.5), 1e-4));
  float ramp = 1.0 - exp(-xo / max(uColorSpread, 1e-4));
  ramp = clamp(ramp + uAsymmetry * 0.7 * (0.5 - lit), 0.0, 1.0);
  // Spectrum: the glow's color at the limb runs from the left color through the
  // inner one to the right one, across the lit edge (sides as seen with the light
  // below). It wavers from filament to filament, and a slow wave travels once
  // around the shape per loop. Blends are in OKLab, so the colors between stay
  // clean, and every color on screen is a picked one or a blend of two.
  vec3 edgeC = uInnerColor;
  if (uSpectrum > 0.0) {
    float u = clamp(0.75 * sin(theta - uLightAngle) + 0.15 * (2.0 * fil - 1.0)
                    + 0.1 * sin(theta - t), -1.0, 1.0);          // -1 right .. 1 left
    vec3 side = u > 0.0 ? uLeftColor : uRightColor;
    edgeC = fromOklab(mix(oklab(uInnerColor), oklab(side), abs(u) * uSpectrum));
  }
  vec3 glowCol = mix(edgeC, uOuterColor, ramp);
  add(light, ink, glowCol, vec3((glow + halo) * asym * outside));

  // Interference: chromatic fringes travelling outward, optionally spiralling.
  if (uWaves > 0.0) {
    vec3 k = uWaveCount * (1.0 + vec3(-1.0, 0.0, 1.0) * uWaveDispersion);
    vec3 w = 0.5 + 0.5 * cos(TAU * (xo * k - uWaveSpeed * uPhase)
                             + uWaveTwist * theta + (fil - 0.5) * 4.0 * uFilaments);
    w = w * w * w;
    float env = exp(-2.2 * xo / max(uWaveReach, 1e-4)) * smoothstep(0.0, 0.03, xo);
    add(light, ink, glowCol, w * (env * uWaves * asym * outside));
  }

  // Prominences: small flames hugging the limb.
  if (uProminence > 0.0) {
    float m = max(uEvolve, 1.0) * 2.0;
    float pn = pnoise(vec3(turn * 40.0, 0.0, uPhase * m), vec2(40.0, m));
    float spike = smoothstep(0.55, 0.95, pn);
    float reach = R * (0.008 + 0.05 * spike);
    add(light, ink, uAccentColor, vec3(uProminence * spike * exp(-2.2 * xo / reach) * outside));
  }

  // Photon ring / limb, split per channel like light through a lens.
  float rw = max(uRingWidth, px);
  vec3 xr = (vec3(x) - vec3(1.0, 0.0, -1.0) * uRingDispersion) / rw;
  vec3 ring = uRingIntensity * exp(-xr * xr);
  float x2 = (x - uRing2Offset) / (rw * 0.8);
  ring += vec3(uRing2 * exp(-x2 * x2));
  add(light, ink, uRingColor, ring * mix(1.0, asym, 0.6));

  // The orb itself: a faint lit surface and a fresnel rim, so it reads as a
  // gently domed tile rather than a cut-out.
  vec3 nrm = vec3(p / max(d, 1e-4) * rr, sqrt(max(1.0 - rr * rr, 0.0)));
  float fres = pow(1.0 - nrm.z, max(uOrbRimFalloff, 0.1));
  float lam = max(dot(nrm, normalize(vec3(ldir, 0.45))), 0.0);
  add(light, ink, uOrbColor, vec3(uOrbShade * lam * inside));
  add(light, ink, edgeC, vec3(uOrbRim * fres * asym * inside));

  // Accretion disk: near half crosses in front of the orb, far half hides behind
  // it, and its lensed image wraps over and under the shadow.
  if (uDisk > 0.0) {
    float cr = cos(uDiskRoll);
    float sr = sin(uDiskRoll);
    vec2 q = vec2(cr * p.x + sr * p.y, -sr * p.x + cr * p.y);
    float s = sin(uDiskTilt);
    float se = sqrt(s * s + 0.0016);
    vec2 dq = vec2(q.x, q.y / se) / R;
    float front = smoothstep(-0.01, 0.01, q.y);
    vec4 dk = disk(length(dq), atan(dq.y, dq.x), 2, uInnerColor, uAccentColor, uRingColor);
    add(light, ink, dk.rgb, vec3(dk.a * (front + (1.0 - front) * outside)));
    if (uDiskLens > 0.0) {
      float ps = atan(q.y, q.x);
      float span = uDiskOuter - uDiskInner;
      float top = smoothstep(0.25, -0.25, sin(ps));                // 1 above the disk, 0 below
      float width = span * R * mix(0.12, 0.34, top) * (0.15 + 0.85 * abs(sin(ps)));
      float rl = uDiskInner + xo / max(width, 1e-4) * span;
      float over = mix(0.3, 1.0, top);
      vec4 dl = disk(rl, ps, 1, uInnerColor, uAccentColor, uRingColor);
      add(light, ink, dl.rgb, vec3(dl.a * uDiskLens * over * outside));
    }
  }

  // Orbits: tilted rings of light with comet-like heads; the far side hides.
  if (uOrbits > 0.0) {
    float wl = max(uRingWidth * 0.8, px);
    for (int k = 0; k < 6; k++) {
      float fk = float(k);
      if (fk >= uOrbitCount) break;
      float roll = TAU * fract(0.137 + fk * 0.382);
      float incl = 0.24 + 0.3 * fract(0.71 + fk * 0.618);   // never near edge-on: a flat ellipse fills with glow
      float a = R * (1.25 + fk * uOrbitSpread);
      float cr = cos(roll);
      float sr = sin(roll);
      vec2 q = vec2(cr * p.x + sr * p.y, -sr * p.x + cr * p.y);
      vec2 e = vec2(q.x, q.y / incl);
      float le = max(length(e), 1e-4);
      float g = length(vec2(q.x, q.y / (incl * incl))) / le;
      float dist = (le - a) / max(g, 1e-3);
      float psi = atan(e.y, e.x);
      float dir = mod(fk, 2.0) < 0.5 ? 1.0 : -1.0;
      float head = TAU * (dir * uOrbitSpeed * (1.0 + floor(fk * 0.5)) * uPhase + fract(fk * 0.29));
      float behind = mod(dir * (head - psi), TAU);                 // 0 at the head
      float tail = exp(-behind / max(uOrbitTrail * TAU, 1e-3)) * smoothstep(0.0, 0.05, behind);
      float hd = min(behind, TAU - behind);
      float headGlow = exp(-hd * hd * 400.0);
      float line = exp(-(dist * dist) / (wl * wl)) + 0.1 * exp(-abs(dist) / (wl * 4.0));
      float vis = mix(outside, 1.0, smoothstep(-0.03, 0.03, e.y / a));
      float energy = 0.012 + tail + 1.5 * headGlow;
      add(light, ink, mix(uOuterColor, uAccentColor, min(tail + headGlow, 1.0)),
          vec3(line * energy * uOrbits * vis));
    }
  }

  vec3 col;
  if (uLightMode < 0.5) {
    vec3 base = mix(uOrbColor * uOrbFill, uBg, outside);              // fill 0: a black occluder
    col = 1.0 - (1.0 - base) * (1.0 - aces(light * uExposure));      // screen over the base
    col = pow(max(col, vec3(0.0)), vec3(1.0 / 2.2));
  } else {
    // Ink on paper: the page (fill 0: a white occluder) moves toward the inks'
    // weighted color as they thicken, never past it. Mixed in sRGB, so each step
    // of ink looks as big as the last.
    vec3 paper = mix(mix(vec3(1.0), uOrbColor, uOrbFill), uBg, outside);
    vec3 tint = light / max(ink, vec3(1e-5));
    vec3 cover = 1.0 - exp(-3.0 * uExposure * ink);
    col = mix(pow(paper, vec3(1.0 / 2.2)), pow(max(tint, 0.0), vec3(1.0 / 2.2)), cover);
  }

  vec2 v = fc / uSize - 0.5;
  col *= pow(max(1.0 - uVignette * 2.0 * dot(v, v), 0.0), 1.0 / 2.2);   // darkens in both modes

  float ign = fract(52.9829189 * fract(dot(fc, vec2(0.06711056, 0.00583715))));
  col += (ign - 0.5) * uDither / 255.0;

  fragColor = vec4(col, 1.0);
}
