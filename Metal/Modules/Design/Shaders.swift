package let waveMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct WaveUniforms {
    float2 resolution;
    float time;
    float amplitude;
    float isPlaying;
    float isDark;
    float hasThemeColor;
    float mixShake;
    float3 themeColor;
    float4 audio; // bass, treble, loudness, energy
    float4 vocal; // smoothed midrange presence; remaining channels reserved
    float4 dynamics; // vibe speed, deformation, detail, glow
    float3 vibeTint;
    float4 presentation; // expansion, vertical center, reduce motion, compact height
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

fragment float4 waveFragmentShader(
    VertexOut in [[stage_in]],
    constant WaveUniforms &uniforms [[buffer(0)]]
) {
    float2 res = uniforms.resolution;
    if (res.x <= 0.0 || res.y <= 0.0) {
        return float4(0.0);
    }

    float expansion = uniforms.presentation.x;
    float compactHeight = max(1.0, res.y * uniforms.presentation.w);
    float visualHeight = mix(compactHeight, res.y, expansion);
    if (in.position.y > visualHeight + 2.0) { return float4(0.0); }
    float minDim = min(res.x, visualHeight);
    float centerY = uniforms.presentation.y;
    float2 p = (in.position.xy - float2(res.x * 0.5, res.y * centerY)) / minDim;
    float bass = uniforms.audio.x;
    float treble = uniforms.audio.y;
    float loudness = uniforms.audio.z;
    float energy = uniforms.audio.w;
    float voice = uniforms.vocal.x;
    float sensitivity = uniforms.presentation.z > 0.5 ? 0.12 : 1.0;
    // A decaying liquid ripple reshapes the existing wave after a remix.
    float shake = uniforms.mixShake;
    p += float2(sin(uniforms.time * 12.0 + p.y * 8.0),
                cos(uniforms.time * 10.0 + p.x * 7.0)) * shake * 0.012;

    float t = uniforms.time * 0.28;
    float amp = (uniforms.amplitude + energy * 0.24 * sensitivity) * uniforms.dynamics.y
        + uniforms.mixShake * 0.20;

    // Polar coordinates from center
    float angle = atan2(p.y, p.x);
    float dist = length(p);
    float2 dir = float2(cos(angle), sin(angle));

    // Domain warping vectors
    float2 warp1 = float2(
        snoise(dir * 1.4 + float2(t * 0.28, 0.6)),
        snoise(dir * 1.4 + float2(1.9, t * 0.22))
    );
    float2 warp2 = float2(
        snoise(p * 2.0 + warp1 * 0.55 + float2(t * 0.18, -t * 0.15)),
        snoise(p * 2.0 - warp1 * 0.55 + float2(-t * 0.14, t * 0.20))
    );

    // 1. Large low-frequency bulges and smooth inward dents (6-10s cycle)
    float bulgeLarge = snoise(dir * 1.15 + warp1 * 0.45 + float2(t * 0.20, t * 0.16));

    // 2. Medium asymmetric protrusions (independent frequency and drift)
    float bulgeMedium = snoise(dir * 2.4 - warp2 * 0.5 + float2(-t * 0.26, t * 0.22));

    // 3. Spatial fluid convection through 2D space
    float bulgeSpatial = snoise(p * 1.7 + warp2 * 0.35 + float2(t * 0.12, -t * 0.15));

    // Base radius: fills the area generously with organic curvature
    float baseRadius = mix(0.55, 0.38, expansion) + bass * 0.065 * sensitivity;
    float fineRays = sin(angle * 34.0 + bulgeMedium * 2.0 + t * 0.7) * treble
        * expansion * uniforms.dynamics.z * 0.016 * sensitivity;
    // Broad, soft lobes follow vocal phrasing independently of bass expansion.
    float vocalContour = sin(angle * 3.0 + bulgeSpatial * 1.6 + t * 0.45)
        * voice * 0.025 * sensitivity * uniforms.dynamics.y;
    float targetRadius = baseRadius + fineRays + vocalContour
        + (bulgeLarge * 0.18 + bulgeMedium * 0.10 + bulgeSpatial * 0.06) * amp;

    // Signed distance to the morphing contour
    float d = dist - targetRadius;

    // Layer 1: Huge soft ambient glow extending edge-to-edge
    float ambientGlow = smoothstep(0.60, -0.22, d);

    // Layer 2: Colored blurred mass
    float blurredMass = smoothstep(0.34, -0.14, d);

    // Layer 3: Main brighter organic body
    float mainBody = smoothstep(0.10, -0.16, d);

    // Layer 4: Deep dense central core
    float deepCore = smoothstep(0.00, -0.30, d);

    // Independent drifting coordinates for the internal liquid color regions:
    float2 colorCoords1 = p * 1.4 + float2(t * 0.15, -t * 0.11);
    float2 colorCoords2 = p * 1.7 + float2(-t * 0.13, t * 0.16);
    float2 colorCoords3 = p * 2.0 + float2(sin(t * 0.16) * 0.35, cos(t * 0.14) * 0.35);

    float internalFluid1 = snoise(colorCoords1 + warp1 * 0.45);
    float internalFluid2 = snoise(colorCoords2 + internalFluid1 * 0.55);
    float internalFluid3 = snoise(colorCoords3 - internalFluid2 * 0.45);

    // Swirling directional angle for region separation (purple vs magenta):
    float fluidAngle = angle + internalFluid1 * 1.6 + t * 0.10;
    float dirX = cos(fluidAngle);

    // Drifting warm yellow core spot (slowly shifts inside the body):
    float2 yellowCenterOffset = float2(
        snoise(float2(t * 0.10, 2.7)) * 0.16,
        snoise(float2(4.8, t * 0.12)) * 0.14 + 0.03
    );
    float distToYellow = length(p - yellowCenterOffset);

    // Base saturated Yandex Music "My Wave" palette:
    float3 cDeepIndigo   = float3(0.22, 0.04, 0.44); // ambient deep purple-indigo
    float3 cRoyalPurple  = float3(0.58, 0.06, 0.76); // rich royal purple
    float3 cHotMagenta   = float3(0.98, 0.12, 0.58); // hot pink / electric magenta
    float3 cMoltenOrange = float3(1.00, 0.42, 0.10); // glowing sunset orange
    float3 cGoldenYellow = float3(1.00, 0.88, 0.22); // radiant yellow / warm amber
    float3 cHighlight    = float3(1.00, 0.98, 0.86); // luminous center highlight
    float3 cElectricCyan = float3(0.12, 0.78, 0.94); // soft electric cyan accent

    // Vibe is one color influence; the artwork blend below stays independent.
    float3 vibe = uniforms.vibeTint;
    cDeepIndigo = mix(cDeepIndigo, vibe * 0.32, 0.45);
    cRoyalPurple = mix(cRoyalPurple, vibe, 0.55);
    cHotMagenta = mix(cHotMagenta, saturate(vibe * 1.12 + float3(0.18, 0.03, 0.08)), 0.45);
    cMoltenOrange = mix(cMoltenOrange, saturate(vibe * 0.65 + float3(0.40, 0.24, 0.10)), 0.32);
    cGoldenYellow = mix(cGoldenYellow, saturate(vibe * 0.30 + float3(0.65, 0.58, 0.24)), 0.25);

    // Subtly adapt colors to album artwork if themeColor is present ("цвета мб чуток под обложку")
    if (uniforms.hasThemeColor > 0.5) {
        float3 cover = uniforms.themeColor;
        float maxC = max(cover.r, max(cover.g, cover.b));
        float minC = min(cover.r, min(cover.g, cover.b));
        float l = (maxC + minC) * 0.5;
        float3 vibrantCover = saturate((cover - l) * 1.4 + l + 0.05);

        cRoyalPurple  = mix(cRoyalPurple, vibrantCover * float3(0.75, 0.45, 0.9) + float3(0.15, 0.03, 0.22), 0.40);
        cHotMagenta   = mix(cHotMagenta, vibrantCover * 1.1 + float3(0.18, 0.02, 0.12), 0.42);
        cMoltenOrange = mix(cMoltenOrange, saturate(vibrantCover * 1.15 + float3(0.22, 0.14, 0.0)), 0.35);
        cGoldenYellow = mix(cGoldenYellow, saturate(vibrantCover * float3(1.1, 1.0, 0.5) + float3(0.2, 0.2, 0.0)), 0.26);
    }

    // Blend purple and magenta across asymmetric lobes:
    float magentaMix = smoothstep(-0.40, 0.50, dirX + internalFluid2 * 0.40);
    float3 liquidColor = mix(cRoyalPurple, cHotMagenta, magentaMix);

    // Blend molten orange toward the center:
    float orangeSpread = smoothstep(0.46, 0.12, dist + internalFluid2 * 0.10);
    liquidColor = mix(liquidColor, cMoltenOrange, orangeSpread * 0.86);

    // Drifting golden yellow center:
    float yellowMix = smoothstep(0.30, 0.03, distToYellow + internalFluid1 * 0.08);
    liquidColor = mix(liquidColor, cGoldenYellow, yellowMix);

    // Inner highlight:
    float highlightMix = smoothstep(0.12, 0.00, distToYellow + internalFluid3 * 0.05);
    liquidColor = mix(liquidColor, cHighlight, highlightMix * 0.72);

    // Electric cyan drift along fluid rift:
    float cyanDrift = smoothstep(0.74, 0.96, internalFluid3) * smoothstep(0.30, 0.08, abs(dist - 0.26));
    liquidColor = mix(liquidColor, cElectricCyan, cyanDrift * 0.40);

    // Deep purple outer halo falloff:
    liquidColor = mix(cDeepIndigo, liquidColor, smoothstep(0.42, 0.04, d));

    // Volumetric luminance boosting:
    float bloom = 1.0 + (deepCore * 0.24 + highlightMix * 0.30)
        * uniforms.dynamics.w + loudness * 0.20 * sensitivity;
    float rayGlow = pow(0.5 + 0.5 * sin(angle * 34.0 + internalFluid2), 8.0)
        * expansion * treble * 0.08 * sensitivity;
    bloom += rayGlow + voice * deepCore * 0.07 * sensitivity;
    float3 finalRGB = liquidColor * bloom;

    // Alpha falloff blending all layers:
    float alpha = mainBody * 0.94 + blurredMass * 0.46 + ambientGlow * 0.26;
    alpha = clamp(alpha, 0.0, 1.0);

    // Premultiplied alpha for seamless transparency
    return float4(finalRGB * alpha, alpha);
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
