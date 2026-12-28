#include <metal_stdlib>
using namespace metal;

constant uint kFractalIterations [[function_constant(0)]];
constant uint kRaySteps [[function_constant(1)]];

struct ShaderUniforms {
    float4 viewport;
    float4 origin;
    float4 right;
    float4 up;
    float4 forward;
    float4 params;
};

struct VertexOut {
    float4 position [[position]];
    float3 dir;
    float3 localdir;
};

vertex VertexOut fullscreenVertex(
    uint vertexID [[vertex_id]],
    constant ShaderUniforms& uniforms [[buffer(0)]])
{
    // One oversized triangle covers the complete render target without a CPU vertex buffer.
    const float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };

    float2 position = positions[vertexID];
    float2 scale = uniforms.viewport.zw;
    float3 forward = uniforms.forward.xyz;
    float3 right = uniforms.right.xyz;
    float3 up = uniforms.up.xyz;

    VertexOut out;
    out.position = float4(position, 0.0, 1.0);
    out.dir = forward + right * position.x * scale.x + up * position.y * scale.y;
    out.localdir = float3(position.x * scale.x, position.y * scale.y, -1.0);
    return out;
}

// This is a direct Metal port of the original WebGL `kernal(vec3 ver)`.
inline float kernelField(float3 ver)
{
    float3 a = ver;
    float b;
    float c;
    float d;

    for (uint i = 0; i < kFractalIterations; ++i) {
        b = length(a);
        c = atan2(a.y, a.x) * 8.0;
        d = acos(a.z / b) * 8.0;
        b = pow(b, 8.0);
        a = float3(
            b * sin(d) * cos(c),
            b * sin(d) * sin(c),
            b * cos(d)
        ) + ver;

        if (b > 6.0) {
            break;
        }
    }

    return 4.0 - a.x * a.x - a.y * a.y - a.z * a.z;
}

inline float3 shadeHit(
    float3 hitPosition,
    float3 rayDirection,
    float3 localDirection,
    float3 right,
    float3 up,
    float3 forward,
    float hitDistance)
{
    float normalOffset = hitDistance * 0.00025;
    float3 normal = float3(
        kernelField(hitPosition - right * normalOffset) - kernelField(hitPosition + right * normalOffset),
        kernelField(hitPosition - up * normalOffset) - kernelField(hitPosition + up * normalOffset),
        kernelField(hitPosition + forward * normalOffset) - kernelField(hitPosition - forward * normalOffset)
    );
    normal = normalize(normal);

    float3 localRay = normalize(localDirection);
    float3 reflected = normal * (-2.0 * dot(localRay, normal)) + localRay;
    float reflectionLight = dot(reflected, float3(0.276, 0.920, 0.276));
    float normalLight = dot(normal, float3(0.276, 0.920, 0.276));
    reflectionLight = max(0.0, reflectionLight);
    reflectionLight = reflectionLight * reflectionLight * reflectionLight * reflectionLight;
    float brightness = reflectionLight * 0.45 + normalLight * 0.25 + 0.3;

    float radiusSquared = dot(hitPosition, hitPosition);
    float3 color = float3(
        sin(radiusSquared * 10.0)       * 0.5 + 0.5,
        sin(radiusSquared * 10.0 + 2.05) * 0.5 + 0.5,
        sin(radiusSquared * 10.0 - 2.05) * 0.5 + 0.5
    );
    return color * brightness;
}

fragment float4 mushroomFragment(
    VertexOut in [[stage_in]],
    constant ShaderUniforms& uniforms [[buffer(0)]])
{
    const float stepSize = 0.002;
    float3 origin = uniforms.origin.xyz;
    float3 direction = in.dir;
    float3 right = uniforms.right.xyz;
    float3 up = uniforms.up.xyz;
    float3 forward = uniforms.forward.xyz;
    float len = uniforms.params.x;

    float3 color = float3(0.0);
    bool hit = false;
    float v1 = kernelField(origin + direction * (stepSize * len));
    float v2 = kernelField(origin);
    float r3 = 0.0;

    // The preset value is the exact main-loop workload. The +2 preserves the
    // original candidate tests while making rayStepCount explicit in metadata.
    for (uint iteration = 0; iteration < kRaySteps; ++iteration) {
        uint k = iteration + 2;
        float3 position = origin + direction * (stepSize * len * float(k));
        float v = kernelField(position);

        if (v > 0.0 && v1 < 0.0) {
            float r1 = stepSize * len * float(k - 1);
            float r2 = stepSize * len * float(k);
            float m1 = kernelField(origin + direction * r1);
            float m2 = kernelField(origin + direction * r2);
            float m3 = 0.0;

            for (uint l = 0; l < 8; ++l) {
                r3 = r1 * 0.5 + r2 * 0.5;
                m3 = kernelField(origin + direction * r3);
                if (m3 > 0.0) {
                    r2 = r3;
                    m2 = m3;
                } else {
                    r1 = r3;
                    m1 = m3;
                }
            }

            if (r3 < 2.0 * len) {
                hit = true;
                break;
            }
        }

        if (v < v1 && v1 > v2 && v1 < 0.0 && (v1 * 2.0 > v || v1 * 2.0 > v2)) {
            float r1 = stepSize * len * float(k - 2);
            float r2 = stepSize * len * (float(k) - 2.0 + 2.0 * 0.3819660113);
            r3 = stepSize * len * (float(k) - 2.0 + 2.0 * 0.6180339887);
            float r4 = stepSize * len * float(k);
            float m2 = kernelField(origin + direction * r2);
            float m3 = kernelField(origin + direction * r3);

            for (uint l = 0; l < 8; ++l) {
                if (m2 > m3) {
                    r4 = r3;
                    r3 = r2;
                    r2 = r4 * 0.3819660113 + r1 * 0.6180339887;
                    m3 = m2;
                    m2 = kernelField(origin + direction * r2);
                } else {
                    r1 = r2;
                    r2 = r3;
                    r3 = r4 * 0.6180339887 + r1 * 0.3819660113;
                    m2 = m3;
                    m3 = kernelField(origin + direction * r3);
                }
            }

            if (m2 > 0.0) {
                r1 = stepSize * len * float(k - 2);
                float m1 = kernelField(origin + direction * r1);
                m2 = kernelField(origin + direction * r2);
                float m3 = 0.0;
                for (uint l = 0; l < 8; ++l) {
                    r3 = r1 * 0.5 + r2 * 0.5;
                    m3 = kernelField(origin + direction * r3);
                    if (m3 > 0.0) {
                        r2 = r3;
                        m2 = m3;
                    } else {
                        r1 = r3;
                        m1 = m3;
                    }
                }
                if (r3 < 2.0 * len && r3 > stepSize * len) {
                    hit = true;
                    break;
                }
            } else if (m3 > 0.0) {
                r1 = stepSize * len * float(k - 2);
                r2 = r3;
                float m1 = kernelField(origin + direction * r1);
                m2 = kernelField(origin + direction * r2);
                m3 = 0.0;
                for (uint l = 0; l < 8; ++l) {
                    r3 = r1 * 0.5 + r2 * 0.5;
                    m3 = kernelField(origin + direction * r3);
                    if (m3 > 0.0) {
                        r2 = r3;
                        m2 = m3;
                    } else {
                        r1 = r3;
                        m1 = m3;
                    }
                }
                if (r3 < 2.0 * len && r3 > stepSize * len) {
                    hit = true;
                    break;
                }
            }
        }

        v2 = v1;
        v1 = v;
    }

    if (hit) {
        float3 hitPosition = origin + direction * r3;
        color = shadeHit(hitPosition, direction, in.localdir, right, up, forward, r3);
    }

    return float4(color, 1.0);
}
