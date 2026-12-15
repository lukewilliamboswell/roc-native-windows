#include "studio.hlsli"

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float d = length(metric(uv) - metric(float2(mouse_x,mouse_y)));
    float t = time*speed;
    float phase = d*(58+mouse_down*28) - t*6;
    float wave = 0.5 + 0.5*cos(phase + sin(8*uv.x+t));
    float crest = pow(wave, 5+gloss*35);
    float3 water = palette(0.15*d+wave*0.08) * (0.12+wave*0.48);
    return float4(water + (0.45+0.45*mouse_down)*crest*exp(-d), 1);
}
