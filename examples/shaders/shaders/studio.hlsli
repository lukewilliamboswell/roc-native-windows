cbuffer Scene : register(b0) {
    float aspect, dark, time, dt;
    float frame, mouse_x, mouse_y, mouse_down;
    float speed, gloss, hue;
};

float3 palette(float phase) {
    return 0.55 + 0.44*cos(6.2831853*(hue+phase+float3(0,0.32,0.63)));
}

float2 metric(float2 uv) {
    return (uv - 0.5) * float2(aspect, 1);
}
