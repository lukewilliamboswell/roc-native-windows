// Three envelopes from the current playback window drive a bank of light trails.
cbuffer Scene : register(b0) {
    float aspect, time, bass, middle;
    float treble;
};

float hash(float2 p) {
    float3 v = frac(p.xyx * float3(0.1031, 0.1030, 0.0973));
    v += dot(v, v.yzx + 33.33);
    return frac((v.x + v.y) * v.z);
}

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float2 p = (uv - 0.5) * float2(aspect, 1);
    float t = time * 0.63;
    float x = p.x;
    float drive = bass * 0.48 + middle * 0.34 + treble * 0.18;
    float3 cyan = float3(0.015, 0.94, 1.0);
    float3 violet = float3(0.46, 0.14, 1.0);
    float3 pink = float3(1.0, 0.095, 0.44);
    float3 ink = lerp(cyan, violet, smoothstep(0.05, 0.6, uv.x));
    ink = lerp(ink, pink, smoothstep(0.54, 1.0, uv.x));
    float3 color = float3(0.012, 0.016, 0.056) + ink * (0.085 + 0.09 * drive) * exp(-8 * p.y * p.y);

    // A field of drifting sparks in two sizes.
    float2 star = (p + float2(t * 0.026, 0.0)) * 17;
    float seed = hash(floor(star));
    float2 delta = frac(star) - (0.15 + 0.7 * float2(seed, frac(seed * 47.0)));
    color += (0.5 + ink) * pow(seed, 7) * exp(-110 * dot(delta, delta)) *
             (0.48 + 0.4 * sin(seed * 54 + time * 2) + treble);

    // Segmented mirrored columns sample a decorative wave, not FFT bins.
    float col = floor(x * 22.0);
    float u = (col + 0.5) / 22.0;
    float amp = 0.11 + 0.065 * sin(7 * u - t * 3) + drive * 0.29;
    amp *= 0.38 + 0.62 * abs(cos(3.7 * u + 0.8 * sin(3 * t + u) + 0.32 * sin(13 * u)));
    float bars = smoothstep(0.0, 0.012, amp - abs(p.y)) *
                 step(0.32, frac(x * 22)) * step(0.25, frac(abs(p.y) * 43));
    color += ink * bars * (0.16 + 0.31 * drive);

    // Interleaved filaments share a pulse but travel in opposite directions.
    [unroll] for (int i = 0; i < 12; ++i) {
        float f = i / 11.0;
        float side = i < 6 ? -1.0 : 1.0;
        float phase = f * 1.45;
        float sweep = sin(3.8 * x + side * (1.8 * t + phase));
        float wave = sweep * (0.153 + 0.19 * bass) * cos(x * 0.93 - t + phase);
        wave += (0.056 + middle * 0.115) * sin(6.4 * x - t * 3 + 3.2 * f);
        wave += (0.009 + treble * 0.042) * cos(19 * x + 4 * t + phase);
        float distance = abs(p.y - wave);
        float3 tint = lerp(ink, float3(0.95, 0.96, 1.0), 0.08 + 0.15 * f);
        color += tint * (0.13 * exp(-38.0 * distance) +
                         (0.48 + drive * 0.42) * exp(-290.0 * distance));
    }
    color *= 1.0 - smoothstep(0.35, 0.64, abs(p.y)) * 0.77;
    return float4(1.0 - exp(-color * 1.6), 1.0);
}
