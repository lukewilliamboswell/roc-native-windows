#include "studio.hlsli"

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float t = time*speed*0.32;
    float2 p = metric(uv);
    float2 a = p - float2(cos(t)*0.35*aspect,sin(t)*0.28);
    float2 b = p - float2(sin(t*0.7)*0.38*aspect,cos(t)*0.32);
    float3 ground = lerp(float3(0.95,0.96,1),float3(0.06,0.07,0.11),dark);
    float3 color = lerp(ground, palette(0),0.55*exp(-dot(a,a)*3));
    return float4(lerp(color,palette(0.19), (0.4+0.25*gloss)*exp(-dot(b,b)*3)),1);
}
