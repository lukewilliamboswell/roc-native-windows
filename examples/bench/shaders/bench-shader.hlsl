// A copy of the workers example's stock-variance meter.
// fxc /T ps_5_0 /E main /Fo assets/bench-shader.cso shaders/bench-shader.hlsl
cbuffer Parameters : register(b0) {
    float mismatch;
    float fill_red;
    float fill_green;
    float fill_blue;
    float track_opacity;
};

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    // The app supplies its theme accent. The track is the same color at
    // partial opacity, premultiplied, so the panel shows through it.
    float3 fill = float3(fill_red, fill_green, fill_blue);
    float coverage = lerp(saturate(track_opacity), 1.0, 1.0 - step(saturate(mismatch), uv.x));
    return float4(fill * coverage, coverage);
}
