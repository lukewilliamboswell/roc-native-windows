#include "studio.hlsli"

float distanceToSurface(float3 p) {
    float a = time*speed;
    float2 tilt = float2(cos(a),sin(a));
    p.yz = float2(dot(p.yz,tilt),dot(p.yz,float2(-tilt.y,tilt.x)));
    float torus = length(float2(length(p.xy)-0.26,p.z))-0.1;
    return lerp(torus, length(p)-0.32, 0.5+0.5*sin(a*0.8));
}

float4 main(float2 uv : TEXCOORD0) : SV_Target {
    float3 ray = normalize(float3(metric(uv),1.25));
    float3 p = float3(0,0,-1.35);
    [loop] for (int i = 0; i < 80; i++) {
        float d = distanceToSurface(p);
        if (d < 0.0006) {
            float2 e = float2(0.001,0);
            float3 n = normalize(float3(distanceToSurface(p+e.xyy), distanceToSurface(p+e.yxy), distanceToSurface(p+e.yyx))-d);
            float3 l = normalize(float3(-0.5,-0.7,-0.5));
            float spec = pow(saturate(dot(reflect(ray,n),l)), 5+110*gloss);
            float3 lit = palette(n.y*0.14)*(0.2+0.8*saturate(dot(n,l)))+spec;
            return float4(lit+pow(1-saturate(dot(-ray,n)), 3)*0.32,1);
        }
        p += d*ray;
        if (p.z>1) break;
    }
    return float4(0.025+palette(0.4)*0.16*(1-uv.y),1);
}
