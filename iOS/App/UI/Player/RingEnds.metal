#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The ends of the ring of keys while it is open for a record that slides or flies sideways (RingArc in KeyRing.swift):
// each end fades out and smears along the circle, as if it moved too fast for the eye and something were eating it
// away. The band itself narrows to nothing at the ends in its path, before this runs.
//
// The smear turns around the ring's middle rather than going sideways, since the keys slide along the circle as the
// gap grows and shrinks. It is longest at the very end and past it, in the gap, and shrinks to nothing a little way
// into the arc, so the middle of what is left stays sharp. The taps are weighted as a triangle, heavier near the
// pixel, as in MotionBlur.metal, and each one is turned from the one before by a fixed step instead of being worked out
// with a sine and a cosine. Only pixels within the band's radii near an end do any of this work; the rest of the layer
// is sampled once.
//
// Arguments, in order:
//   center  the middle of the ring, in the layer's points
//   radii   the radius of the middle of the band, and how far from it on either side the band is drawn, in points
//   arc     the angle of the middle of what is left, clockwise from the top, and half the angle that it spans
//   ends    as angles: the longest smear on each side of a pixel, how far into the arc the smear reaches, how far
//           into the arc the fade reaches, and how far past the end into the gap
[[ stitchable ]] half4 ringEnds(float2 position, SwiftUI::Layer layer, float2 center, float2 radii, float2 arc, float4 ends) {
    const float smear = ends.x, window = ends.y, fade = ends.z, past = ends.w;
    const float2 d = position - center;
    const float r = length(d);
    if (abs(r - radii.x) > radii.y) return layer.sample(position);
    // The angle from the middle of what is left, from -π to π, so that the turn from π to -π falls in the gap.
    float off = atan2(d.x, -d.y) - arc.x;
    off -= 2.0 * M_PI_F * round(off / (2.0 * M_PI_F));
    // How far this pixel is into what is left from the nearer end, as an angle: negative in the gap.
    const float e = arc.y - abs(off);
    if (e >= max(window, fade)) return layer.sample(position);
    if (e <= -past) return half4(0.0h);

    // This pixel smears the most at the end and past it, and not at all from `window` into the arc.
    const float k = window > 0.0 ? clamp(1.0 - e / window, 0.0, 1.0) : 0.0;
    const float s = smear * k * k;
    float4 color;
    if (s * r < 0.5) {
        color = float4(layer.sample(position));
    } else {
        // About one tap for every 1.5 points along the circle, as in MotionBlur.metal, up to a limit that keeps it cheap.
        const int taps = clamp(int(ceil(s * r / 1.5)), 2, 32);
        const float step = s / float(taps);
        const float c = cos(step), n = sin(step);
        float4 sum = float4(layer.sample(position)) * float(taps + 1);
        float total = float(taps + 1);
        float2 ahead = d, behind = d;
        for (int i = 1; i <= taps; i++) {
            ahead = float2(ahead.x * c - ahead.y * n, ahead.x * n + ahead.y * c);
            behind = float2(behind.x * c + behind.y * n, behind.y * c - behind.x * n);
            const float weight = float(taps + 1 - i);
            sum += (float4(layer.sample(center + ahead)) + float4(layer.sample(center + behind))) * weight;
            total += 2.0 * weight;
        }
        color = sum / total;
    }
    // Nothing is left `past` beyond the end, and all of it from `fade` into the arc, easing in and out between.
    const float t = clamp((e + past) / max(past + fade, 0.0001), 0.0, 1.0);
    return half4(color * (t * t * (3.0 - 2.0 * t)));
}
