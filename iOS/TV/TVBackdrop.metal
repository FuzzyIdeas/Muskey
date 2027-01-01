#include <metal_stdlib>
using namespace metal;

// The backdrops behind the record on the TV. Each one is drawn into a small texture (768 × 432), because every look here
// is blurry, and the GPU shades about 330 000 pixels a frame instead of 8 million at 4K. `backdropScreenFragment` then
// scales the picture up to every pixel of the screen.
//
// Space: `p` has y from -0.5 at the bottom to 0.5 at the top and x scaled by the aspect ratio, so a circle is round.
// The record's centre and radius come in that space too, so a look can flow out of the record or around it.

struct BackdropUniforms {
    float2 res;      // drawable size in pixels
    float time;      // seconds, slowed down while paused
    float gain;      // overall brightness of the light
    float4 levels;   // bass, mids, highs, loudness, each 0...1, slowed to the phrases of the music (TVBackdropLevels)
    float4 c0, c1, c2, c3;  // the cover's main colour, its neighbour, a deeper main and a faint accent
    float4 bg;       // the dark base, tinted by the cover
    float4 rec;      // record centre x, y and radius
    int effect;      // which look to draw, 1 to 10 without a 7
    float phase;     // how far the history has moved toward its next entry, from 0 to 1
    int previous;    // the look that fades out under `effect` after a song with another look
    float fade;      // how far `effect` has faded in over `previous`, from 0 to 1
    float follow;    // how far each pixel moves toward its new colour in this frame (backdropSmoothFragment)
    float frost;     // how frosted the backdrop is behind the enlarged lyrics, from 0 to 1
    float coverFade; // how far the new blurred cover has faded in over the one before, from 0 to 1
    float2 coverHas; // 1 where the cover before and the new cover exist, 0 where the dark base takes their place
    float4 coverLook; // the cover's blur, the light's strength, the movement and the brightness, each 1 as designed
    float4 coverTone; // the strength of the cover's colours, then nothing
    float4 swatch[6]; // the cover's main colours in OKLab, each with its share of the cover, the most telling first
    float4 base[4];  // the colours of the light over the dark base, as c0 to c3 are over a cover
};

struct BackdropOut {
    float4 position [[position]];
    float2 uv;
};

vertex BackdropOut backdropVertex(uint vid [[vertex_id]]) {
    // One triangle that covers the screen, with uv going from the bottom of the screen up.
    float2 p = float2((vid << 1) & 2, vid & 2);
    BackdropOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = p;
    return o;
}

namespace backdrop {

struct Ctx {
    constant BackdropUniforms &u;
    constant uchar4 *wave;   // 256 entries: loudness, bass, mids, highs of the last 12.8 seconds, newest first
    float2 uv;
    float3 c0, c1, c2, c3;   // the colours of the light: the cover's, or the palette's over the dark base
};

inline float aspect(Ctx c) { return c.u.res.x / c.u.res.y; }

inline float sm(float a, float b, float x) {
    float t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

// The colours come as main, neighbour, deeper main and accent. The main colour and its neighbour take most of the
// cycle and the accent a short stretch, so a song's light stays in two or three hues.
inline float3 pal(Ctx c, float t) {
    t = fract(t);
    float3 a, b;
    float f;
    if (t < 0.3) { a = c.c0; b = c.c1; f = t / 0.3; }
    else if (t < 0.6) { a = c.c1; b = c.c2; f = (t - 0.3) / 0.3; }
    else if (t < 0.8) { a = c.c2; b = c.c3; f = (t - 0.6) / 0.2; }
    else { a = c.c3; b = c.c0; f = (t - 0.8) / 0.2; }
    f = f * f * (3.0 - 2.0 * f);
    return mix(a, b, f);
}

inline float h21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

inline float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(h21(i), h21(i + float2(1, 0)), f.x), mix(h21(i + float2(0, 1)), h21(i + float2(1, 1)), f.x), f.y);
}

inline float fbm(float2 p) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < 5; i++) { s += a * noise(p); p = p * 2.02 + float2(1.7, 9.2); a *= 0.5; }
    return s;
}

inline float4 entry(Ctx c, int i) { return float4(c.wave[clamp(i, 0, 255)]) / 255.0; }

// The history moves one entry every 0.05 seconds. Reading it `phase` of an entry back slides it smoothly between two
// moves: the Dot field reads it at the fixed place of each dot, which otherwise jumps 20 times a second and flashes.
// Two entries are mixed by hand, as a texture's linear filter mixes its texels.
inline float4 wave(Ctx c, float u) {
    float x = (clamp(u, 0.0, 1.0) * 0.996 + 0.002 - c.u.phase / 256.0) * 256.0 - 0.5;
    float i = floor(x);
    return mix(entry(c, int(i)), entry(c, int(i) + 1), x - i);
}
inline float reach(Ctx c) { return aspect(c) * 0.5 + abs(c.u.rec.x); }
inline float sq(float x) { return x * x; }

// 1 Aurora ribbon
float3 aurora(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float3 col = 0; float y = p.y - c.u.rec.y;
    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float ctr = 0.09 * sin(p.x * (1.1 + 0.35 * fi) + T * (0.13 + 0.04 * fi) + fi * 1.9)
                  + 0.045 * sin(p.x * (2.6 + fi * 0.5) - T * (0.19 + 0.03 * fi) + fi * 4.0) * (0.6 + L.y);
        float w = 0.045 + 0.075 * L.w + 0.05 * L.x * (fi < 0.5 ? 1.0 : 0.3);
        float d = y - ctr;
        col += pal(c, fi * 0.27 + p.x * 0.08 + T * 0.01) * exp(-d * d / (w * w * 2.0)) * (0.38 + 0.45 * L.w);
    }
    return col;
}

// 2 Waveform from the record
float3 fromRecord(Ctx c, float2 p) {
    float T = c.u.time;
    float u = max(abs(p.x - c.u.rec.x) - c.u.rec.z * 0.55, 0.0) / reach(c);
    float4 w = (wave(c, u - 0.02) + wave(c, u - 0.01) * 2 + wave(c, u) * 2 + wave(c, u + 0.01) * 2 + wave(c, u + 0.02)) / 8.0;
    float h = 0.025 + 0.3 * w.r * (1.0 - 0.5 * u);
    float y = abs(p.y - c.u.rec.y), d = y - h;
    float body = sm(0.09, -0.06, d), glow = exp(-max(d, 0.0) * 9.0) * 0.5;
    float core = exp(-y * y / (0.0008 + 0.002 * w.r)) * 0.55;
    return pal(c, u * 0.9 + T * 0.015) * (body * 0.55 + glow * 0.6 + core) * sm(1.0, 0.55, u) * (0.8 + 0.6 * w.r);
}

// 3 Bass, mids and highs
float3 threeBands(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float3 col = 0; float y = p.y - c.u.rec.y;
    float b = 0.12 * sin(p.x * 0.9 + T * 0.12) * (0.4 + L.x), wb = 0.07 + 0.12 * L.x;
    col += c.c0 * exp(-sq((y - b) / wb)) * (0.35 + 0.6 * L.x);
    float m = 0.1 * sin(p.x * 2.1 - T * 0.21 + 1.3) * (0.3 + L.y) + 0.03 * sin(p.x * 5.0 + T * 0.4), wm = 0.035 + 0.06 * L.y;
    col += c.c1 * exp(-sq((y - m) / wm)) * (0.3 + 0.6 * L.y);
    float h = 0.07 * sin(p.x * 4.3 + T * 0.33 + 2.4) * (0.3 + L.z) + 0.02 * sin(p.x * 11.0 + T * 0.9), wh = 0.014 + 0.03 * L.z;
    col += c.c2 * exp(-sq((y - h) / wh)) * (0.35 + 0.7 * L.z);
    return col * 1.15;
}

// 4 Liquid colour
float3 liquid(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float3 acc = 0; float ws = 0;
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float2 q = float2(sin(T * (0.05 + 0.013 * fi) + fi * 2.4) * aspect(c) * 0.42, sin(T * (0.043 + 0.011 * fi) + fi * 1.3) * 0.36);
        float r = 0.28 + 0.13 * L.x * (fi < 1.5 ? 1.0 : 0.4) + 0.05 * L.w;
        float d = length(p - q), w = exp(-d * d / (r * r));
        acc += pal(c, fi * 0.2 + 0.05) * w; ws += w;
    }
    return acc / max(ws, 0.001) * (0.3 + 0.25 * L.w) * (0.35 + 0.65 * clamp(ws, 0.0, 1.0));
}

// 5 Silk
float3 silk(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float y = p.y - c.u.rec.y; float2 s = float2(p.x * 0.9, y * 2.2);
    float2 q = float2(fbm(s + float2(T * 0.03, 0)), fbm(s + float2(5.2, 1.3) - float2(0, T * 0.025)));
    float f = fbm(s * 1.3 + q * 2.2 + float2(T * 0.04, 0));
    float folds = pow(0.5 + 0.5 * sin(f * 9.0 + q.x * 4.0 + T * 0.25), 3.0);
    float mask = exp(-y * y / (0.02 + 0.05 * L.w + 0.02 * L.x));
    return pal(c, f * 1.2 + q.y * 0.5 + T * 0.01) * mask * (0.25 + 0.55 * folds * (0.6 + 0.8 * L.z)) * (0.7 + 0.5 * L.w);
}

// 6 Horizon
float3 horizon(Ctx c, float2 p) {
    // The record sits on the horizon like a sun going down, so the reflection falls behind the title, dimly.
    float T = c.u.time; float hy = c.u.rec.y - c.u.rec.z * 0.4;
    float u = abs(p.x - c.u.rec.x) / reach(c);
    float4 w = (wave(c, u - 0.015) + wave(c, u) * 2 + wave(c, u + 0.015)) / 4.0;
    float line = hy + 0.02 * sin(p.x * 3.0 + T * 0.2) + 0.17 * w.r * (1.0 - 0.5 * u);
    if (p.y > hy) {
        float d = p.y - line, g = d < 0 ? 1.0 : exp(-d * 5.5), edge = exp(-abs(d) * 40.0);
        float3 col = mix(pal(c, 0.05 + u * 0.3), pal(c, 0.55 + u * 0.2), clamp((p.y - hy) * 2.2, 0.0, 1.0));
        return col * (g * (0.45 + 0.55 * w.r) + edge * 0.8);
    }
    float ry = hy - (p.y - hy), wob = 0.012 * sin(p.y * 60.0 + T * 1.3);
    float uu = abs(p.x + wob - c.u.rec.x) / reach(c);
    float4 w2 = wave(c, uu);
    float d = ry - (hy + 0.17 * w2.r * (1.0 - 0.5 * uu)), g = d < 0 ? 1.0 : exp(-d * 5.5);
    return pal(c, 0.1 + uu * 0.3) * g * 0.28 * (0.35 + 0.4 * w2.r) * sm(hy - 0.5, hy, p.y);
}

// 8 Ripples
float3 ripples(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float2 d = p - c.u.rec.xy; float rr = max(length(d) - c.u.rec.z, 0.0);
    float4 w = (wave(c, rr / 1.1 - 0.01) + wave(c, rr / 1.1) * 2 + wave(c, rr / 1.1 + 0.01)) / 4.0;
    float a = atan2(d.y, d.x);
    float rw = rr + 0.012 * sin(a * 5.0 + T * 0.3) + 0.008 * sin(a * 3.0 - T * 0.2);
    // The rings travel at the speed of the history, so each ring keeps the loudness it left the record with.
    float ring = pow(0.5 + 0.5 * cos((rw - T * 0.086) * 52.0), 5.0);
    return pal(c, rw * 0.8 - T * 0.02 + 0.08 * sin(a)) * (ring * (0.15 + 0.9 * w.r) + exp(-rr * 4.0) * 0.35 * (0.4 + L.w)) * sm(1.2, 0.0, rr);
}

// 9 Dot field
// Each column of dots reads the loudness over half a second of the history, not one moment of it, and a dot lights
// over several rows: read at one moment, the dots at the edge of the lit area switched between dark and bright with
// every accent of the music, and a big screen of them flashed.
float3 dots(Ctx c, float2 p) {
    float T = c.u.time; float cell = 0.032;
    float2 g = p / cell, id = floor(g) + 0.5, f = g - id, cp = id * cell;
    float u = abs(cp.x - c.u.rec.x) / reach(c);
    float4 w = (wave(c, u - 0.02) + wave(c, u - 0.01) * 2 + wave(c, u) * 3 + wave(c, u + 0.01) * 2 + wave(c, u + 0.02)) / 9.0;
    float h = 0.03 + 0.28 * w.r * (1.0 - 0.4 * u), y = abs(cp.y - c.u.rec.y);
    float lit = sm(h + 0.12, h - 0.08, y), rad = 0.18 + 0.2 * lit;
    float dm = sm(rad + 0.12, rad - 0.12, length(f));
    return pal(c, u * 0.9 + T * 0.01 + y * 0.6) * dm * (0.07 + 0.55 * lit) * (0.8 + 0.25 * w.r);
}

// 10 Glow strings
float3 strings(Ctx c, float2 p) {
    float4 L = c.u.levels; float T = c.u.time;
    float3 col = 0; float y = p.y - c.u.rec.y;
    float env = sm(aspect(c) * 0.5 + 0.05, aspect(c) * 0.5 - 0.35, abs(p.x));
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float lv = fi < 1.5 ? L.x : (fi < 3.5 ? L.y : L.z);
        float A = (0.04 + 0.2 * lv) * env;
        float yi = A * sin(p.x * (1.6 + 0.55 * fi) + T * (0.35 + 0.11 * fi) + fi * 1.7) * (0.7 + 0.3 * sin(p.x * 0.7 - T * 0.1 + fi));
        float w = 0.004 + 0.004 * lv, d = abs(y - yi);
        col += pal(c, fi * 0.21 + 0.05) * (w / (d + w) * 0.5 + exp(-d * d / (w * w * 30.0)) * 0.6) * (0.25 + 0.5 * lv);
    }
    return col;
}

} // namespace backdrop

namespace backdrop {

inline float3 look(Ctx c, float2 p, int effect) {
    switch (effect) {
        case 1: return aurora(c, p);
        case 2: return fromRecord(c, p);
        case 3: return threeBands(c, p);
        case 4: return liquid(c, p);
        case 5: return silk(c, p);
        case 6: return horizon(c, p);
        case 8: return ripples(c, p);
        case 9: return dots(c, p);
        default: return strings(c, p);
    }
}

inline float3 toLab(float3 srgb) {
    float3 c = mix(srgb / 12.92, pow((srgb + 0.055) / 1.055, float3(2.4)), step(0.04045, srgb));
    float3 lms = float3(dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)),
                        dot(c, float3(0.2119034982, 0.6806995451, 0.1073969566)),
                        dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
    lms = pow(max(lms, 0.0), float3(1.0 / 3.0));
    return float3(dot(lms, float3(0.2104542553, 0.7936177850, -0.0040720468)),
                  dot(lms, float3(1.9779984951, -2.4285922050, 0.4505937099)),
                  dot(lms, float3(0.0259040371, 0.7827717662, -0.8086757660)));
}

// A colour that sRGB can't show moves toward the grey of its lightness until it fits, which keeps its hue: cut off
// channel by channel, a dark blue turns violet.
inline float3 toSRGB(float3 lab) {
    float3 lms = float3(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z,
                        lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z,
                        lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z);
    lms = lms * lms * lms;
    float3 c = float3(dot(lms, float3(4.0767416621, -3.3077115913, 0.2309699292)),
                      dot(lms, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
                      dot(lms, float3(-0.0041960863, -0.7034186147, 1.7076147010)));
    float grey = clamp(lab.x * lab.x * lab.x, 0.0, 1.0);
    float low = min(c.x, min(c.y, c.z)), high = max(c.x, max(c.y, c.z));
    float fit = 1.0;
    if (low < 0.0) fit = min(fit, grey / max(grey - low, 1e-5));
    if (high > 1.0) fit = min(fit, (1.0 - grey) / max(high - grey, 1e-5));
    c = clamp(mix(float3(grey), c, fit), 0.0, 1.0);
    return mix(c * 12.92, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

inline float3 coverTexel(texture2d_array<float> cover, float2 cuv, int slice) {
    constexpr sampler s(filter::linear, address::mirrored_repeat);
    return cover.sample(s, cuv, uint(slice)).rgb;
}

// The cover's colour in OKLab at a point of its picture, mixed from the cover before and the new one while they
// cross-fade. The picture comes in three strengths of blur, and `blur` from 0 to 1 picks between them.
inline float3 coverAt(constant BackdropUniforms &u, texture2d_array<float> before, texture2d_array<float> now, float2 cuv, float blur) {
    float b = clamp(blur * u.coverLook.x, 0.0, 1.0) * 2.0;
    int slice = min(int(b), 1);
    float f = b - float(slice);
    // Where only one of the two covers exists, it is the whole picture, and `colour` fades it against the dark base.
    bool old = u.coverHas.x > 0.5 && (u.coverFade < 1.0 || u.coverHas.y < 0.5), fresh = u.coverHas.y > 0.5;
    float3 b0 = 0.0, b1 = 0.0;
    if (old) b0 = mix(coverTexel(before, cuv, slice), coverTexel(before, cuv, slice + 1), f);
    if (fresh) b1 = mix(coverTexel(now, cuv, slice), coverTexel(now, cuv, slice + 1), f);
    return !old ? b1 : !fresh ? b0 : mix(b0, b1, sm(0.0, 1.0, u.coverFade));
}

// Slow waves bend the picture, and it breathes in and out by a few percent.
inline float2 adrift(float2 cuv, float t, float amount) {
    float2 w = float2(sin(cuv.y * 3.1 + t * 1.3) + sin(cuv.y * 1.7 - t * 0.9 + 1.2),
                      sin(cuv.x * 2.7 - t * 1.1 + 2.3) + sin(cuv.x * 1.3 + t * 0.7)) * 0.5;
    return 0.5 + (cuv - 0.5) * (1.0 - amount * 0.05 * (0.5 + 0.5 * sin(t * 0.8))) + w * 0.04 * amount;
}

// The cover's main colours as soft blobs that wander over the screen, each as big as its share of the cover. The
// weights fall off slowly, so the blobs melt into each other and never show an edge.
inline float3 coverBlobs(constant BackdropUniforms &u, float2 p, float t) {
    float3 sum = float3(0.0);
    float total = 0.0;
    for (int i = 0; i < 9; i++) {
        float fi = float(i);
        float4 colour = u.swatch[i % 6];
        float2 centre = float2(sin(t * (0.7 + 0.09 * fi) + fi * 2.4) * 0.8, cos(t * (0.5 + 0.08 * fi) + fi * 1.7) * 0.44);
        float radius = (0.12 + 0.3 * sqrt(colour.w)) * (1.0 + 0.15 * sin(t * 0.9 + fi * 1.3));
        float2 d = p - centre;
        float w = 1.0 / (1.0 + dot(d, d) / (radius * radius) * 2.0);
        w = w * w * w * radius;
        sum += colour.rgb * w;
        total += w;
    }
    return sum / total;
}

// A colour of the cover at another lightness, as the same paint in shade or in light. Its chroma falls with its
// lightness, as in a dim room: with the chroma kept, a dark red turns to blood and a dark blue to ultraviolet. A yellow
// in shade turns toward amber, since a darker yellow of the same hue is olive. A pale colour loses less, so cream stays
// warm instead of going grey.
inline float3 atLightness(constant BackdropUniforms &u, float3 lab, float l) {
    float c = length(lab.yz), h = c > 1e-4 ? atan2(lab.z, lab.y) : 0.0;
    float shade = clamp((lab.x - l) / 0.5, 0.0, 1.0);
    h -= sm(0.9, 1.5, h) * sm(2.3, 1.8, h) * shade * 0.24;
    float dimmed = pow(clamp(l / max(lab.x, 0.02), 0.0, 1.0), mix(0.15, 0.55, sm(0.03, 0.12, c)));
    c = min(c * dimmed * (1.12 + 0.75 * shade * sm(0.11, 0.03, c)), 0.2) * u.coverTone.x;
    return float3(l, c * cos(h), c * sin(h));
}

// The cover in the dark room, lit by the look. Each look treats the cover in the way that suits its shapes, because one
// treatment fits none of them: thin strings need a calm, dark ground, dots want detail to show, and a horizon wants
// something to reflect. `ground` is the cover where little light falls, `lit` is what the light shows, `dim` is how
// dark the ground gets, `tint` is how much of the light's colour (one of the cover's main ones) covers what is under
// it, and `boost` is the strength of the light.
//
// A bright cover makes a brighter room, and a black one stays black.
inline float3 coverRoom(Ctx c, constant BackdropUniforms &u, texture2d_array<float> before, texture2d_array<float> now, float2 p, int effect) {
    float3 light = look(c, p, effect);
    float move = u.coverLook.z, t = u.time * 0.035 * move, T = u.time;
    float2 cuv = float2(c.uv.x, 1.0 - c.uv.y), way = adrift(cuv, t, move);
    float3 ground, lit;
    float dim = 0.85, tint = 0.2, boost = 1.0;
    if (effect == 1) {
        // Aurora ribbon: a calm sky, and ribbons in the cover's main colours.
        ground = coverAt(u, before, now, way, 0.95);
        lit = coverAt(u, before, now, way + float2(0.0, 0.08 * sin(p.x * 1.3 + t)), 0.6);
        dim = 0.85; tint = 0.5;
    } else if (effect == 2) {
        // Waveform from the record: the wave is a window on a closer and clearer picture of the cover.
        ground = coverAt(u, before, now, way, 1.0);
        lit = coverAt(u, before, now, 0.5 + (way - 0.5) * 0.8, 0.5);
        dim = 0.74; tint = 0.12; boost = 1.15;
    } else if (effect == 3) {
        // Bass, mids and highs: the cover is drawn out sideways into layers, and each band has its main colour.
        float2 q = float2(0.5 + (way.x - 0.5) * 0.28, way.y + 0.05 * sin(p.x * 1.4 + t * 1.7) + 0.025 * sin(p.x * 3.1 - t * 1.1));
        ground = coverAt(u, before, now, q, 0.6);
        lit = ground;
        dim = 0.86; tint = 0.7;
    } else if (effect == 4) {
        // Liquid colour: the cover flows, and its main colours wander through it as blobs.
        float2 q = cuv * 1.8;
        float2 warp = float2(noise(q + float2(t * 0.9, t * 0.4)), noise(q + float2(5.2 - t * 0.5, 1.3 + t * 0.7))) - 0.5;
        ground = mix(coverAt(u, before, now, way + warp * 0.35 * move, 0.7), coverBlobs(u, p, t * 1.6), 0.55);
        lit = ground;
        dim = 0.95; tint = 0.0; boost = 0.9;
    } else if (effect == 5) {
        // Silk: the cover is printed on the cloth, so the folds bend it.
        float2 q = float2(p.x * 1.6, (p.y - u.rec.y) * 3.4);
        float2 fold = float2(noise(q + float2(T * 0.04, 0.0)), noise(q * 1.3 + float2(5.2, 1.3 - T * 0.03))) - 0.5;
        ground = coverAt(u, before, now, way, 0.85);
        lit = coverAt(u, before, now, way + fold * float2(0.3, 0.22), 0.4);
        dim = 0.82; tint = 0.12; boost = 1.5;
    } else if (effect == 6) {
        // Horizon: the cover stands on the horizon as the sky, and lies under it as its reflection in water.
        float hy = u.rec.y - u.rec.z * 0.4;
        float up = p.y > hy ? (p.y - hy) / (0.5 - hy) : (hy - p.y) / (hy + 0.5) * 0.85;
        float wob = p.y > hy ? 0.0 : (0.012 * sin(p.y * 46.0 + T * 0.9) + 0.02 * sin(p.y * 17.0 - T * 0.5 + p.x * 2.0)) * (0.4 + up);
        ground = coverAt(u, before, now, float2(way.x + wob, 0.97 - 0.94 * up), 0.56);
        lit = ground;
        dim = p.y > hy ? 0.95 : 0.72 - 0.2 * up; tint = 0.15; boost = 0.8;
    } else if (effect == 8) {
        // Ripples: the rings bend the cover, as rings on water bend what lies under it.
        float2 d = p - u.rec.xy;
        float r = max(length(d) - u.rec.z, 0.0), a = atan2(d.y, d.x);
        float rw = r + 0.012 * sin(a * 5.0 + T * 0.3) + 0.008 * sin(a * 3.0 - T * 0.2);
        float2 out = d / max(length(d), 1e-3) * float2(u.res.y / u.res.x, -1.0);
        float2 bent = way + out * 0.032 * sin((rw - T * 0.086) * 52.0) * sm(1.2, 0.0, r) * (0.4 + u.levels.w);
        ground = coverAt(u, before, now, bent, 0.62);
        lit = ground;
        dim = 0.85; tint = 0.1; boost = 0.75;
    } else if (effect == 9) {
        // Dot field: the cover printed in dots, each dot in the colour that the cover has there, over a dark ground.
        float cell = 0.032;
        float2 at = (floor(p / cell) + 0.5) * cell;
        ground = coverAt(u, before, now, way, 1.0);
        lit = coverAt(u, before, now, float2(at.x / aspect(c) + 0.5, 0.5 - at.y), 0.22);
        dim = 0.62; tint = 0.0; boost = 2.2;
    } else {
        // Glow strings: a dark, even ground, and each string in one of the cover's main colours.
        ground = coverAt(u, before, now, way, 1.0);
        lit = ground;
        dim = 0.7; tint = 0.8; boost = 1.7;
    }
    float most = max(light.x, max(light.y, light.z));
    if (tint > 0.0 && most > 1e-4) lit = mix(lit, toLab(clamp(light / most, 0.0, 1.0)), tint);
    float k = (1.0 - exp(-most * boost * u.gain * u.coverLook.y * 1.2)) * 0.9;
    // Black print on a cover stays dark where the light falls on it, and white shines.
    float low = min((0.07 + 0.56 * ground.x) * dim * u.coverLook.w, 0.66);
    float high = min((0.34 + 0.48 * lit.x) * (0.6 + 0.4 * u.coverLook.w), 0.88);
    float3 col = mix(atLightness(u, ground, low), atLightness(u, lit, max(high, low)), k);
    col.x *= mix(0.7, 1.0, sm(1.3, 0.25, length(p * float2(0.82, 1.15))));
    return col;
}

inline float3 colour(BackdropOut in, constant BackdropUniforms &u, constant uchar4 *history,
                     texture2d_array<float> before, texture2d_array<float> now) {
    Ctx c = { u, history, in.uv, u.c0.rgb, u.c1.rgb, u.c2.rgb, u.c3.rgb };
    float2 p = float2((in.uv.x - 0.5) * aspect(c), in.uv.y - 0.5);
    // A song with another look blends into it: both looks are drawn until the old one has faded out.
    float shown = sm(0.0, 1.0, u.fade);
    // How much of the picture is a cover: a song without one fades to the dark base, and back from it.
    float covered = mix(u.coverHas.x, u.coverHas.y, sm(0.0, 1.0, u.coverFade));
    float3 room = 0.0;
    if (covered > 0.0) {
        room = coverRoom(c, u, before, now, p, u.effect);
        if (u.fade < 1.0) room = mix(coverRoom(c, u, before, now, p, u.previous), room, shown);
        room = toSRGB(room);
        if (covered >= 1.0) return room;
    }
    Ctx d = { u, history, in.uv, u.base[0].rgb, u.base[1].rgb, u.base[2].rgb, u.base[3].rgb };
    float3 light = look(d, p, u.effect);
    if (u.fade < 1.0) light = mix(look(d, p, u.previous), light, shown);
    // Light adds up on the dark base and rolls off softly instead of clipping, then the corners darken a little.
    float3 col = 1.0 - exp(-(u.bg.rgb + light * u.gain) * 1.3);
    return mix(col * mix(0.5, 1.0, sm(1.3, 0.25, length(p * float2(0.82, 1.15)))), room, covered);
}

// Behind the enlarged lyrics, a grey veil lowers the contrast and the colour of the backdrop, so the lines read over any
// look. It is laid over the picture on screen only, never over the colours that the next frame starts from.
inline float3 veil(float3 col, float frost) {
    float amount = sm(0.0, 1.0, frost);
    float3 grey = float3(dot(col, float3(0.2126, 0.7152, 0.0722)));
    return mix(col, mix(col, grey, 0.4) * 0.7 + 0.025, amount);
}

// A little noise keeps the dark gradients from banding. It stays in place, since noise that changes on every frame
// makes a dark screen shimmer.
inline float3 dither(float2 position) {
    return (h21(position) - 0.5) / 255.0;
}

// The picture between its pixels, as a smooth curve (a cubic B-spline in four linear samples). Linear scaling alone shows
// the squares of a picture that is scaled up five times.
inline float3 smoothly(texture2d<float> picture, float2 uv) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(picture.get_width(), picture.get_height());
    float2 at = uv * size - 0.5, f = fract(at);
    at -= f;
    float2 f2 = f * f, f3 = f2 * f;
    float2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0, w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0, w3 = f3 / 6.0;
    float2 left = w0 + w1, right = 1.0 - left;
    float2 a = (at - 0.5 + w1 / left) / size, b = (at + 1.5 + w3 / right) / size;
    return (picture.sample(s, a).rgb * left.x + picture.sample(s, float2(b.x, a.y)).rgb * right.x) * left.y
         + (picture.sample(s, float2(a.x, b.y)).rgb * left.x + picture.sample(s, b).rgb * right.x) * right.y;
}

} // namespace backdrop

/// One frame of the look as it is, with nothing smoothed between frames.
fragment float4 backdropFragment(BackdropOut in [[stage_in]],
                                 constant BackdropUniforms &u [[buffer(0)]],
                                 constant uchar4 *history [[buffer(1)]],
                                 texture2d_array<float> coverBefore [[texture(2)]],
                                 texture2d_array<float> coverNow [[texture(3)]]) {
    using namespace backdrop;
    return float4(veil(colour(in, u, history, coverBefore, coverNow), u.frost) + dither(in.position.xy), 1.0);
}

struct SmoothOut {
    float4 near [[color(0)]];
    float4 far [[color(1)]];
};

/// The look as the TV shows it: every pixel eases toward its new colour through two stages, each with a time constant
/// of 0.12 seconds, so no part of the screen can flash. Light that changes 8 times a second keeps less than a
/// thirtieth of its swing, while a swell over a second keeps most of it. The two stages are kept from the frame
/// before in `near` and `far`.
fragment SmoothOut backdropSmoothFragment(BackdropOut in [[stage_in]],
                                          constant BackdropUniforms &u [[buffer(0)]],
                                          constant uchar4 *history [[buffer(1)]],
                                          texture2d<float, access::read> near [[texture(0)]],
                                          texture2d<float, access::read> far [[texture(1)]],
                                          texture2d_array<float> coverBefore [[texture(2)]],
                                          texture2d_array<float> coverNow [[texture(3)]]) {
    using namespace backdrop;
    float3 col = colour(in, u, history, coverBefore, coverNow);
    uint2 px = uint2(in.position.xy);
    // The stages hold nothing on the first frame, and a new texture can start out as NaN, which would stay in every
    // frame after it and leave only the green of the looks on screen. The first frame, and every frame with Reduce
    // Motion, starts from the colours as they are.
    float3 nearBefore = near.read(px).rgb, farBefore = far.read(px).rgb;
    bool fresh = u.follow >= 1.0 || any(isnan(nearBefore)) || any(isnan(farBefore));
    if (fresh) nearBefore = farBefore = col;
    if (u.frost > 0.0 && !fresh) {
        // Frosted glass behind the enlarged lyrics, drawn here instead of a material over the view: a blur over a
        // picture that changes on every frame made the screen flicker. Each pixel takes in the eased colours around it
        // from the frame before, so the look blurs a little more with every frame, and eases out the same way.
        int2 last = int2(far.get_width(), far.get_height()) - 1;
        float3 around = 0.0;
        for (int k = 0; k < 8; k++) {
            float2 d = float2(cos(float(k) * 0.785398), sin(float(k) * 0.785398)) * 7.0;
            around += far.read(uint2(clamp(int2(px) + int2(round(d)), int2(0), last))).rgb;
        }
        col = mix(col, around / 8.0, 0.88 * sm(0.0, 1.0, u.frost));
    }
    float3 n = mix(nearBefore, col, u.follow);
    float3 f = mix(farBefore, n, u.follow);
    SmoothOut o;
    o.near = float4(n, 1.0);
    o.far = float4(f, 1.0);
    return o;
}

/// The eased picture on every pixel of the screen, with the veil behind the enlarged lyrics.
fragment float4 backdropScreenFragment(BackdropOut in [[stage_in]],
                                       constant BackdropUniforms &u [[buffer(0)]],
                                       texture2d<float> picture [[texture(0)]]) {
    using namespace backdrop;
    float3 col = smoothly(picture, float2(in.uv.x, 1.0 - in.uv.y));
    return float4(veil(col, u.frost) + dither(in.position.xy), 1.0);
}
