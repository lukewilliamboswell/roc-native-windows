#include "studio.hlsli"

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float2 p = metric(uv);
    float t = time * speed;
    float2 cursor = p - metric(float2(mouse_x, mouse_y));
    float field = (0.018 + mouse_down * 0.044) / (0.001 + dot(cursor, cursor));
    [unroll] for (int i = 0; i < 7; i++) {
        float2 q = p - float2(0.36*aspect*cos(t*0.62+i*2.4), 0.32*sin(t*(0.7+0.05*i)+i));
        field += 0.012 / (0.001 + dot(q,q));
    }
    float rim = exp(-abs(field-1)*(12+30*gloss));
    float3 light = palette(0.2*uv.x+0.06*field) * (0.14*field + 0.35*smoothstep(0.97,1.02,field));
    return float4(saturate(0.025 + light + rim*0.7), 1);
}
