package let waveMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct PulseUniforms {
    float4 viewport;
    float4 presentation;
    float4 bands;
    float4 impact;
    float4 texture;
    float4 character;
    float4 flow;
    float4 primary;
    float4 secondary;
    float4 accent;
    float4 tint;
    float4 touchA;
    float4 touchB;
    float4 touchC;
};

vertex VertexOut waveVertexShader(uint vertexID [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = positions[vertexID] * 0.5 + 0.5;
    return out;
}

// Modulo 289
float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

// 2D Simplex Noise
float snoise(float2 v) {
    const float4 C = float4(0.211324865405187,
                            0.366025403784439,
                           -0.577350269189626,
                            0.024390243902439);
    float2 i  = floor(v + dot(v, C.yy));
    float2 x0 = v -   i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = mod289(i);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0))
                     + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    float3 x = 2.0 * fract(p * C.www) - 1.0;
    float3 h = abs(x) - 0.5;
    float3 ox = floor(x + 0.5);
    float3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x  = a0.x  * x0.x  + h.x  * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

static_assert(sizeof(PulseUniforms) == 224, "Pulse uniform layout");

float cloud(float2 p, float time, float grain) {
    float base = snoise(p + float2(time * 0.87, -time * 0.37));
    if (grain > 0.68) {
        base += 0.26 * snoise(float2(-p.y, p.x) * 2.19 + float2(9.4, time * 0.64));
    }
    return base;
}

float3 pulseRipple(float2 uv, float2 aspect, float4 touch) {
    if (touch.w <= 0.0) { return float3(0.0); }
    const float2 offset = (uv - touch.xy) * aspect;
    const float distance = length(offset);
    if (distance >= 0.26) { return float3(0.0); }
    const float radius = 0.012 + touch.z * 0.37;
    const float band = (distance - radius) / (0.034 + touch.z * 0.038);
    const float tail = mix(0.29, 0.56, smoothstep(0.61, 1.0, touch.w));
    const float lifetime = smoothstep(0.0, 0.065, touch.z) * (1.0 - smoothstep(0.09, tail, touch.z));
    const float weight = exp(-band * band) * touch.w * lifetime * (1.0 - smoothstep(0.15, 0.26, distance));
    return float3(offset / max(0.016, distance) * weight, weight);
}

fragment float4 waveFragmentShader(VertexOut in [[stage_in]], constant PulseUniforms &u [[buffer(0)]]) {
    const float2 size = max(float2(1.0), u.viewport.xy);
    const float height = mix(size.y * u.presentation.w, size.y, u.presentation.x);
    if (in.position.y >= height) { return float4(0.0); }

    const float2 xy = float2(in.position.x / size.x, in.position.y / height);
    const float center = clamp(size.y * u.presentation.y / height, 0.04, 0.96);
    const float pixels = min(size.x, height);
    const float2 anchor = (xy - float2(0.5, center)) * float2(size.x, height) / pixels;

    const float sub = u.bands.x, bass = u.bands.y, mid = u.bands.z, high = u.bands.w;
    const float onset = u.impact.x, flux = u.impact.y, beat = u.impact.z, loud = u.impact.w;
    const float chaos = u.texture.y, width = u.texture.z, centroid = u.texture.x;
    const float dynamics = u.character.x, voice = u.character.y, section = u.character.z;
    const float inner = u.viewport.z, outer = u.flow.x, detail = u.flow.z;
    const float reduced = u.presentation.z;
    const float2 p = anchor / (1.0 + sub * 0.045 + bass * 0.018);
    const float r = length(p);

    // Flow and stereo shear bend the pigment inside a centered volume.
    float2 warp = float2(
        snoise(p * 1.96 + float2(outer * 0.53, 8.29)),
        snoise(float2(-p.y, p.x) * 1.73 - float2(4.65, outer * 0.68))
    );
    const float2 shear = float2(p.y * u.texture.w, p.x * width) * 0.13;
    float2 q = p + shear + warp * (0.25 + 0.08 * sub + 0.07 * section) * u.flow.y;
    float2 eddy = float2(
        snoise(q * 3.2 + float2(-inner * 0.72, 0.6)),
        snoise(q.yx * 3.08 + float2(7.7, inner * 0.69))
    );
    float2 s = q + eddy * (0.17 + mid * 0.12 + chaos * 0.10 + flux * 0.06);
    const float a = cloud(s * float2(3.2, 2.3), inner, detail);
    const float b = cloud(float2(q.y, -q.x) * float2(2.6, 3.1) + float2(6.34, -1.32), -outer, detail);
    const float4 edgeShape = float4(p * float2(1.05, 0.97), p * float2(1.0, 1.10));
    const float scallop = smoothstep(0.18, 0.49, r);
    const float massA = 1.0 - smoothstep(0.11, 0.65, length(edgeShape.xy) - a * 0.12 * scallop);
    const float massB = 1.0 - smoothstep(0.10, 0.70, length(edgeShape.zw) + b * 0.10 * scallop);
    const float under = 1.0 - smoothstep(0.17, 0.87, length(p * float2(0.95, 1.03)));

    // Angular noise across a unit circle has no seam. A different field drives
    // the length of each filament and curves it with distance.
    const float rayScale = 1.0 + sub * 0.23 + bass * 0.14 + max(beat, onset) * 0.10;
    const float2 rayPoint = anchor / rayScale;
    const float rayDistance = length(rayPoint);
    const float2 direction = normalize(rayPoint + float2(0.00001, 0.00003));
    const float2 bend = float2(-direction.y, direction.x) * (warp.x * 0.21 + width * 0.13) * rayDistance;
    const float2 rayDomain = direction + bend;
    const float ray = snoise(rayDomain * (3.3 + high * 1.8) + float2(-outer * 0.82, outer * 0.34));
    const float lengthNoise = snoise(direction * 2.14 + float2(outer * 0.41, 5.2));
    const float reach = 0.48 + 0.19 * lengthNoise + 0.22 * bass + 0.33 * onset + 0.1 * dynamics;
    float jets = smoothstep(0.32 - bass * 0.12, 0.78, ray)
        * smoothstep(0.14, 0.46, rayDistance) * (1.0 - smoothstep(reach * 0.64, reach, rayDistance));
    jets *= (0.17 + 0.29 * bass + 0.46 * onset + 0.17 * beat + 0.12 * u.character.w) * (1.0 - reduced * 0.82);
    float glint = 0.0;
    if (detail > 0.68) {
        float filament = snoise(rayDomain * (9.0 + high * 4.0) + float2(outer * 0.42, 18.1));
        glint = smoothstep(0.64, 0.94, filament) * jets * (0.12 + 0.42 * high + 0.22 * flux);
    }

    const float fold = a + b * 0.39 - 0.08 + section * 0.11;
    const float softness = clamp(fwidth(fold), 0.025, 0.18);
    float contour = 1.0 - smoothstep(0.019, 0.068 + softness, abs(fold));
    contour *= massA * massB * (0.09 + 0.31 * voice + 0.26 * high + 0.15 * flux);
    float ribbon = 1.0 - smoothstep(0.020, 0.17, abs(b - 0.27 - eddy.y * 0.21));
    ribbon *= max(0.0, massB - massA * 0.33) * (0.12 + 0.15 * mid + 0.24 * voice);

    const float dark = u.viewport.w;
    const float3 temperature = mix(float3(0.61, 0.74, 0.98), float3(1.0, 0.63, 0.40), centroid);
    const float3 ink = mix(u.primary.rgb, u.tint.rgb, 0.25 + section * 0.15);
    const float3 glass = mix(u.secondary.rgb, temperature, 0.16 + centroid * 0.16);
    const float3 spark = mix(u.accent.rgb, temperature, 0.31 + high * 0.21);
    const float front = massA * (1.0 + 0.64 * a);
    const float back = massB * (0.91 - 0.61 * b);
    const float bodyRatio = front / max(0.001, front + back);
    float3 pigment = mix(glass, ink, smoothstep(0.16, 0.80, bodyRatio));
    pigment = mix(pigment, spark, saturate(ribbon + contour * 0.73 + glint + jets * 0.95));
    const float scatter = pow(saturate(under * (0.6 + loud * 0.4)), 2.0);
    pigment += (ribbon * 0.16 + contour * 0.25 + glint * 0.44 + scatter * 0.11) * (0.65 + 0.35 * u.flow.w);
    const float depth = saturate(massA * 0.61 + massB * 0.56 + under * 0.39 + jets * 0.61);
    const float light = 0.64 + 0.28 * loud + 0.08 * beat;
    pigment = mix(pigment, pigment * light, dark);
    // Keep the text readable on light pages with the existing caption shade.
    const float caption = exp(-dot((p - float2(0.0, 0.13)) * float2(2.1, 4.4),
                                   (p - float2(0.0, 0.13)) * float2(2.1, 4.4))) * u.presentation.x;
    pigment *= 1.0 - caption * 0.22;
    if (u.touchA.w + u.touchB.w + u.touchC.w > 0.0 && reduced < 0.5) {
        const float2 uv = in.position.xy / size;
        const float2 aspect = size / pixels;
        const float3 ripple = pulseRipple(uv, aspect, u.touchA) + pulseRipple(uv, aspect, u.touchB)
            + pulseRipple(uv, aspect, u.touchC);
        if (ripple.z > 0.001) {
            const float refraction = cloud((s + ripple.xy * 0.085) * float2(3.2, 2.3), inner, detail) - a;
            pigment += (ink - glass) * refraction * 0.41;
            pigment = mix(pigment, mix(spark, float3(1.0), 0.32), saturate(ripple.z * 0.28));
        }
    }
    const float sky = smoothstep(0.0, mix(0.18, 0.12, u.presentation.x), xy.y);
    const float side = mix(0.32, 1.0, smoothstep(0.0, mix(0.16, 0.07, onset), min(xy.x, 1.0 - xy.x)));
    // Feather the last strip before the drawable ends, including in the compact presentation.
    const float hem = 1.0 - smoothstep(height - pixels * 0.12, height, in.position.y);
    const float alpha = saturate(depth * (0.73 + 0.23 * loud) + jets * 0.23) * sky * side * hem;
    return float4(saturate(pigment) * alpha, alpha);
}

struct MixBurstUniforms {
    float2 resolution;
    float2 origin;
    float time;
    float isDark;
    float cornerRadius;
    float padding;
};

fragment float4 mixBurstFragmentShader(
    VertexOut in [[stage_in]],
    constant MixBurstUniforms &u [[buffer(0)]]
) {
    float2 res = max(u.resolution, float2(1.0));
    float scale = min(res.x, res.y) / 390.0;
    float2 pixel = in.position.xy;
    float2 offset = pixel - u.origin;
    float distance = length(offset);
    float angle = atan2(offset.y, offset.x);
    float t = u.time;
    float progress = clamp((t - 0.04) / 0.55, 0.0, 1.0);
    float farthest = length(max(u.origin, res - u.origin));
    float radius = farthest * (1.0 - pow(1.0 - progress, 1.6));
    float ripple = sin(angle * 5.0 - t * 12.0) * 2.0 * scale * (1.0 - progress);
    float front = (distance - radius - ripple) / scale;
    float launch = smoothstep(0.01, 0.07, t) * (1.0 - smoothstep(0.40, 0.65, t));
    float shock = (exp(-front * front / 55.0) * 0.14
                 + exp(-front * front / 650.0) * 0.06) * launch;
    float core = exp(-distance * distance / (2500.0 * scale * scale))
                 * exp(-pow((t - 0.08) / 0.07, 2.0)) * 0.08;

    // Signed distance to the screen contour. Multiple continuous falloffs create
    // a luminous inner bloom rather than a hard stroked rectangle.
    float corner = u.cornerRadius;
    float2 q = abs(pixel - res * 0.5) - (res * 0.5 - corner - 1.5 * scale);
    float sdf = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - corner;
    float edge = abs(sdf) / scale;
    float localArrival = 0.04 + 0.55 * (1.0 - pow(max(0.0, 1.0 - distance / max(farthest, 1.0)), 0.625));
    float arrival = exp(-pow((t - localArrival) / 0.10, 2.0));
    float settle = smoothstep(0.18, 0.55, t) * (1.0 - smoothstep(0.65, 1.30, t));
    float flow = 0.82 + 0.18 * sin(pixel.y / res.y * 9.0 - pixel.x / res.x * 5.0 - t * 3.5);
    float rim = exp(-edge * edge / 6.0) * 0.40
              + exp(-edge * edge / 55.0) * 0.20
              + exp(-edge * edge / 220.0) * 0.05;
    float glow = rim * (settle * flow + arrival * 0.20);
    float phase = pixel.x / res.x * 0.65 + pixel.y / res.y * 0.45 - t * 0.18;
    float hueFlow = 0.5 + 0.5 * sin(6.2831853 * phase);
    float3 color = mix(float3(0.20, 0.48, 1.0), float3(0.94, 0.18, 0.65), hueFlow);
    float warmth = pow(0.5 + 0.5 * sin(6.2831853 * phase + 1.6), 5.0);
    color = mix(color, float3(1.0, 0.46, 0.22), warmth * 0.65);
    float alpha = clamp(shock + core + glow, 0.0, 0.60);
    alpha *= 1.0 - smoothstep(0.0, 2.0 * scale, sdf);
    alpha *= u.isDark > 0.5 ? 1.0 : 0.82;
    return float4(color * alpha, alpha);
}

"""
