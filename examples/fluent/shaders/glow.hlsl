// fxc /T ps_5_0 /E main /Fo assets/glow.cso shaders/glow.hlsl
//
// A soft brand glow for the window backdrop: three wide accent-tinted
// light pools over the scheme's ground colour. The host fills `aspect`
// and `dark`; the app supplies `hue` (in turns) and `strength` (0-1).

cbuffer Parameters : register(b0) {
    float aspect;
    float dark;
    float hue;
    float strength;
};

float3 hue_rgb(float turns) {
    float3 k = abs(frac(turns + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return saturate(k - 1.0);
}

float pool(float2 at, float2 centre, float radius) {
    float d = length(at - centre) / radius;
    return exp(-d * d);
}

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float2 at = float2(uv.x * aspect, uv.y);
    float3 ground = lerp(float3(0.953, 0.957, 0.969), float3(0.110, 0.114, 0.129), dark);
    float3 tint = lerp(float3(1.0, 1.0, 1.0), float3(0.0, 0.0, 0.0), dark);
    float amount = strength * lerp(0.32, 0.42, dark);
    float3 colour = ground;
    colour = lerp(colour, lerp(hue_rgb(hue), tint, 0.25), amount * pool(at, float2(0.10 * aspect, 0.00), 0.85));
    colour = lerp(colour, lerp(hue_rgb(hue + 0.10), tint, 0.30), amount * 0.85 * pool(at, float2(0.92 * aspect, 0.20), 0.75));
    colour = lerp(colour, lerp(hue_rgb(hue - 0.12), tint, 0.30), amount * 0.70 * pool(at, float2(0.50 * aspect, 1.10), 0.70));
    return float4(saturate(colour), 1.0);
}
