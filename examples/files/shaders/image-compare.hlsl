// fxc /T ps_5_0 /E main /Fo assets/image-compare.cso shaders/image-compare.hlsl
Texture2D first_image : register(t0);
Texture2D second_image : register(t1);
SamplerState image_sampler : register(s0);

cbuffer Parameters : register(b0) {
    float divider;
    float line_red;
    float line_green;
    float line_blue;
    float edge_red;
    float edge_green;
    float edge_blue;
};

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float4 first = first_image.Sample(image_sampler, uv);
    float4 second = second_image.Sample(image_sampler, uv);
    float4 blended = lerp(first, second, step(divider, uv.x));
    // The app supplies the guide colors from its theme. A thin edge keeps
    // the guide visible over image areas close to the line color.
    float distance = abs(uv.x - divider);
    float guide = 1.0 - step(0.004, distance);
    float edge = 1.0 - step(0.008, distance);
    float4 edged = lerp(blended, float4(edge_red, edge_green, edge_blue, 1.0), edge);
    return lerp(edged, float4(line_red, line_green, line_blue, 1.0), guide);
}
