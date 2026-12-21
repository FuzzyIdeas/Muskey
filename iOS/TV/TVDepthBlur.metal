#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The depth of field of a camera, for a record that lies farther away than the one in the middle of the screen: the edge
// that faces the middle stays in focus, and the blur grows towards the far edge, as if the record leaned away.
//
// Each pixel averages the layer over a disc, the shape of a lens's aperture, as a lens blurs what lies behind the point
// that it focuses on. The samples sit on a golden-angle spiral (Vogel's method), which covers the disc evenly without
// rings, and each pixel turns the spiral by its own angle, which turns the steps between samples into fine grain instead
// of copies of the edges. A Gaussian blur of the whole record spread every edge into a soft glow, and the record read as
// a blob; a disc keeps the grooves and the label as out-of-focus shapes.
//
// The radius at each pixel comes from its distance to the sharp edge, so the blur fades in without a seam.
//
// While the records slide, each sample also lies somewhere along the path that the record moved through while a
// camera's shutter was open, so a fast record smears sideways. The places along the path are spread evenly over the
// samples and shuffled by the pixel's angle.
//
// Arguments, in order:
//   size    the size of the layer, in points, with `room` on each side of the record
//   room    the empty margin around the record that the blur spreads into
//   near    the edge that stays sharp: -1 the left, 1 the right
//   radius  the radius of the blur at the far edge, in points (0 draws the layer unchanged)
//   focus   the share of the record's width, from the sharp edge, that stays in focus
//   smear   the length of the motion blur, in points (0 for a record that stands still)
[[ stitchable ]] half4 tvDepthBlur(float2 position, SwiftUI::Layer layer, float2 size, float room, float near, float radius,
                                   float focus, float smear) {
    float width = max(size.x - 2.0 * room, 1.0);
    float x = clamp((position.x - room) / width, 0.0, 1.0);
    float depth = near < 0.0 ? x : 1.0 - x;
    float r = radius * smoothstep(focus, 1.0, depth);
    if (r < 0.4 && smear < 0.5) return layer.sample(position);
    // A smear alone is a line, which needs fewer samples than a disc.
    const int samples = r < 0.4 ? 24 : 64;
    const float golden = 2.39996323;
    // A cheap hash of the pixel, as an angle.
    float spin = fract(sin(dot(position, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    half4 sum = half4(0.0h);
    for (int i = 0; i < samples; i++) {
        float distance = sqrt((float(i) + 0.5) / float(samples)) * r;
        float angle = float(i) * golden + spin;
        float along = (fract((float(i) + 0.5) * 0.6180340 + spin * 0.1591549) - 0.5) * smear;
        sum += layer.sample(position + float2(cos(angle), sin(angle)) * distance + float2(along, 0.0));
    }
    return sum / half(samples);
}
