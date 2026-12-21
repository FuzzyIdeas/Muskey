#include <metal_stdlib>
using namespace metal;

// The backdrops behind the record on the TV. Each one is drawn into a small drawable (768 × 432) that the screen scales
// up, because every look here is blurry: the scaling is the blur, and the GPU shades about 330 000 pixels a frame
// instead of 8 million at 4K.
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
    float4 coverLook; // the disc's width in record radii (0 fills the screen), the light's strength, the drift, the motion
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
    if (t < 0.3) { a = c.u.c0.rgb; b = c.u.c1.rgb; f = t / 0.3; }
    else if (t < 0.6) { a = c.u.c1.rgb; b = c.u.c2.rgb; f = (t - 0.3) / 0.3; }
    else if (t < 0.8) { a = c.u.c2.rgb; b = c.u.c3.rgb; f = (t - 0.6) / 0.2; }
    else { a = c.u.c3.rgb; b = c.u.c0.rgb; f = (t - 0.8) / 0.2; }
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
    col += c.u.c0.rgb * exp(-sq((y - b) / wb)) * (0.35 + 0.6 * L.x);
    float m = 0.1 * sin(p.x * 2.1 - T * 0.21 + 1.3) * (0.3 + L.y) + 0.03 * sin(p.x * 5.0 + T * 0.4), wm = 0.035 + 0.06 * L.y;
    col += c.u.c1.rgb * exp(-sq((y - m) / wm)) * (0.3 + 0.6 * L.y);
    float h = 0.07 * sin(p.x * 4.3 + T * 0.33 + 2.4) * (0.3 + L.z) + 0.02 * sin(p.x * 11.0 + T * 0.9), wh = 0.014 + 0.03 * L.z;
    col += c.u.c2.rgb * exp(-sq((y - h) / wh)) * (0.35 + 0.7 * L.z);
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

// The blurred cover at a point of its picture, mixed from the cover before and the new one while they cross-fade.
inline float3 coverAt(constant BackdropUniforms &u, texture2d<float> before, texture2d<float> now, float2 cuv) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 b0 = u.coverHas.x > 0.5 ? before.sample(s, cuv).rgb : u.bg.rgb;
    float3 b1 = u.coverHas.y > 0.5 ? now.sample(s, cuv).rgb : u.bg.rgb;
    return mix(b0, b1, sm(0.0, 1.0, u.coverFade));
}

// Soft blobs in the cover's colours, each taking its colour from another part of the cover. The weights are shared out
// between the blobs, so they melt into each other like a gradient with no edges.
inline float3 coverBlobs(constant BackdropUniforms &u, texture2d<float> before, texture2d<float> now, float2 p, float t) {
    float3 sum = 0.0;
    float total = 0.0;
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float2 centre = float2(sin(t * (0.7 + 0.13 * fi) + fi * 2.1) * 0.75, cos(t * (0.5 + 0.11 * fi) + fi * 1.7) * 0.42);
        float2 from = 0.5 + float2(sin(t * 0.37 + fi * 1.9), cos(t * 0.29 + fi * 2.6)) * 0.42;
        float radius = 0.26 + 0.08 * sin(t * 0.9 + fi * 1.3);
        float2 d = p - centre;
        float w = exp(-dot(d, d) / (radius * radius)) + 1e-4;
        sum += coverAt(u, before, now, from) * w;
        total += w;
    }
    return sum / total;
}

// Blobs with soft edges that rise and sink slowly over the darker cover, like wax in a lamp.
inline float3 coverLava(constant BackdropUniforms &u, texture2d<float> before, texture2d<float> now, float2 p, float2 cuv, float t) {
    float field = 0.0;
    float3 sum = 0.0;
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float2 centre = float2(sin(t * (0.31 + 0.07 * fi) + fi * 2.4) * 0.62, sin(t * (0.53 + 0.09 * fi) + fi * 1.1) * 0.32);
        float radius = 0.17 + 0.07 * fract(fi * 0.618) + 0.03 * sin(t * 1.1 + fi);
        float2 d = p - centre;
        float k = radius * radius / max(dot(d, d), 1e-4);
        float angle = fi * 1.0472;
        sum += coverAt(u, before, now, 0.5 + float2(cos(angle), sin(angle)) * 0.38) * k;
        field += k;
    }
    float3 wax = sum / field;
    float3 under = coverAt(u, before, now, cuv) * 0.5;
    return mix(under, wax * 1.25, sm(0.55, 1.7, field));
}

// The blurred cover under the light (TVCoverBase), or the dark base where there is none. It moves over half a minute and
// more, much slower than any look, so the screen never sits still and never competes with the record. The mode in
// `coverLook.w` picks how: 0 bends it with slow waves, 1 lets it flow like a liquid, 2 melts its colours into soft
// blobs, 3 lets blobs with soft edges rise and sink over it, 4 turns it slowly around the record.
inline float3 base(BackdropOut in, constant BackdropUniforms &u, texture2d<float> before, texture2d<float> now) {
    if (u.coverHas.x < 0.5 && u.coverHas.y < 0.5) return u.bg.rgb;
    float t = u.time * 0.035, drift = u.coverLook.z;
    int mode = int(u.coverLook.w + 0.5);
    float2 p = float2((in.uv.x - 0.5) * u.res.x / u.res.y, in.uv.y - 0.5);
    float2 cuv;
    float weight = 1.0;
    if (u.coverLook.x > 0.0) {
        float2 q = (p - u.rec.xy) / (u.rec.z * u.coverLook.x);
        weight = sm(1.0, 0.35, length(q));
        cuv = float2(q.x, -q.y) * 0.5 + 0.5;
    } else {
        cuv = float2(in.uv.x, 1.0 - in.uv.y);
    }
    float3 picture;
    if (mode == 1) {
        // Two layers of noise push the picture around, the second one pushed by the first, so it flows like a liquid.
        float2 q = cuv * 2.2;
        float2 warp = float2(noise(q + float2(t * 0.9, t * 0.4)), noise(q + float2(5.2 - t * 0.5, 1.3 + t * 0.7))) - 0.5;
        float2 warp2 = float2(noise(q * 1.9 + warp * 2.0 + t * 0.3), noise(q * 1.9 + warp * 2.0 + 3.7 - t * 0.25)) - 0.5;
        picture = coverAt(u, before, now, cuv + (warp * 0.4 + warp2 * 0.25) * drift);
    } else if (mode == 2) {
        picture = coverBlobs(u, before, now, p, t * drift);
    } else if (mode == 3) {
        picture = coverLava(u, before, now, p, cuv, t * drift);
    } else if (mode == 4) {
        // Turns around the record, a little faster near it, and breathes in and out.
        float2 q = p - u.rec.xy;
        float r = length(q);
        float a = atan2(q.y, q.x) + drift * (t * 0.6 + 0.5 * sin(t * 0.6) * exp(-r * 1.5));
        float2 turned = u.rec.xy + float2(cos(a), sin(a)) * r * (1.0 + 0.04 * sin(t * 0.8));
        picture = coverAt(u, before, now, float2(turned.x * u.res.y / u.res.x + 0.5, 0.5 - turned.y));
    } else {
        // Slow waves bend the picture, and the picture breathes in and out by a few percent.
        float2 w = float2(sin(cuv.y * 3.1 + t * 1.3) + sin(cuv.y * 1.7 - t * 0.9 + 1.2),
                          sin(cuv.x * 2.7 - t * 1.1 + 2.3) + sin(cuv.x * 1.3 + t * 0.7)) * 0.5;
        float breathe = 1.0 - drift * 0.05 * (0.5 + 0.5 * sin(t * 0.8));
        picture = coverAt(u, before, now, 0.5 + (cuv - 0.5) * breathe + w * 0.035 * drift);
    }
    return mix(u.bg.rgb, picture, weight);
}

inline float3 colour(BackdropOut in, constant BackdropUniforms &u, constant uchar4 *history, float3 under) {
    Ctx c = { u, history, in.uv };
    float2 p = float2((in.uv.x - 0.5) * aspect(c), in.uv.y - 0.5);
    float3 light = look(c, p, u.effect);
    // A song with another look blends into it: both looks are drawn until the old one has faded out.
    if (u.fade < 1.0) light = mix(look(c, p, u.previous), light, sm(0.0, 1.0, u.fade));
    // Light adds up on the dark base and rolls off softly instead of clipping, then the corners darken a little.
    float3 col = 1.0 - exp(-(under + light * u.gain * u.coverLook.y) * 1.3);
    return col * mix(0.5, 1.0, sm(1.3, 0.25, length(p * float2(0.82, 1.15))));
}

// Behind the enlarged lyrics, a grey veil lowers the contrast and the colour of the backdrop, so the lines read over any
// look. It is laid over the picture on screen only, never over the colours that the next frame starts from.
inline float3 veil(float3 col, float frost) {
    float amount = sm(0.0, 1.0, frost);
    float3 grey = float3(dot(col, float3(0.2126, 0.7152, 0.0722)));
    return mix(col, mix(col, grey, 0.4) * 0.7 + 0.025, amount);
}

// A little noise keeps the dark gradients from banding once the picture is scaled up to the TV.
inline float3 dither(float2 position, constant BackdropUniforms &u) {
    return (h21(position + fract(u.time * 7.0)) - 0.5) / 255.0;
}

} // namespace backdrop

/// One frame of the look as it is, with nothing smoothed between frames.
fragment float4 backdropFragment(BackdropOut in [[stage_in]],
                                 constant BackdropUniforms &u [[buffer(0)]],
                                 constant uchar4 *history [[buffer(1)]],
                                 texture2d<float> coverBefore [[texture(2)]],
                                 texture2d<float> coverNow [[texture(3)]]) {
    using namespace backdrop;
    return float4(veil(colour(in, u, history, base(in, u, coverBefore, coverNow)), u.frost) + dither(in.position.xy, u), 1.0);
}

struct SmoothOut {
    float4 screen [[color(0)]];
    float4 near [[color(1)]];
    float4 far [[color(2)]];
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
                                          texture2d<float> coverBefore [[texture(2)]],
                                          texture2d<float> coverNow [[texture(3)]]) {
    using namespace backdrop;
    float3 col = colour(in, u, history, base(in, u, coverBefore, coverNow));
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
    o.screen = float4(veil(f, u.frost) + dither(in.position.xy, u), 1.0);
    o.near = float4(n, 1.0);
    o.far = float4(f, 1.0);
    return o;
}
