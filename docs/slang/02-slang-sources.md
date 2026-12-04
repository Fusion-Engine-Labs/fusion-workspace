# 02 — Author the engine interface and first shader programs

## Goal

Introduce the shared shader interface while the current cooker and renderer still build. Start with the engine sources and the small example. The sandbox ports below are reference implementations for the second half of phase 08, after the first editor draw.

## Implementation checklist

- [ ] Add `common.slang` and `material.slang` in `zimp/src/builtin/shaders/`. Match the runtime's vertex attribute locations, block offsets and feature bits. Use `mul(M, v)` with column-major uploads. Check the actual reflected frame and draw sizes against 144 and 160 bytes.
- [ ] Add the builtin standard and error programs in the same directory. Preserve lighting, UV transforms, quantized vertex decoding, tangent handedness and cutout behavior. Author named vertex and fragment entries. For textures, declare one combined Sampler2D per binding in set 1 at 1–15. The material block occupies binding 0. Use reflected member and sampler names in materials.
- [ ] Add `basic.slang` and its helper `lighting.slang` in `zimp/examples/assets/shaders/`. Keep existing stage files while existing callers still use them. Phase 06 switches the example material, then removes its GLSL. Use this program and a transitive helper as the first cook fixture.
- [ ] Verify the programs against the pinned SDK before changing the asset format. From the workspace root run the block below. Import-only sources are compiled by their importers. Phase 03 tests their independent classification using compiler diagnostics and a module build.

```sh
set -eu
shader_tmp=$(mktemp -d)
trap 'rm -rf "$shader_tmp"' EXIT
mkdir -p "$shader_tmp/fusion"
for name in common material standard error; do
  cp "zimp/src/builtin/shaders/$name.slang" "$shader_tmp/fusion/"
done
for src in "$shader_tmp/fusion/standard.slang" "$shader_tmp/fusion/error.slang" zimp/examples/assets/shaders/basic.slang; do
  slangc "$src" -I "$shader_tmp" -I zimp/examples/assets -matrix-layout-column-major -target spirv -profile spirv_1_3 -fvk-use-entrypoint-name -o "$shader_tmp/program.spv"
  spirv-val --target-env vulkan1.1 "$shader_tmp/program.spv"
  spirv-cross "$shader_tmp/program.spv" --entry vertexMain --stage vert --version 410 --no-es --no-420pack-extension --remove-unused-variables --output "$shader_tmp/check.vert"
  spirv-cross "$shader_tmp/program.spv" --entry fragmentMain --stage frag --version 410 --no-es --no-420pack-extension --remove-unused-variables --output "$shader_tmp/check.frag"
  glslangValidator -l "$shader_tmp/check.vert" "$shader_tmp/check.frag"
done
(cd zimp && zig build test)
(cd zimp/examples && zig build cook)
```

## Reference sources

These sources were compiled with Slang 2025.7.1 and offline-linked as GLSL 4.10. Use the paths below for authoring. The final behavior check is the matching scene in the editor.

### Engine vertex and buffer interface — common.slang

```slang
// Engine-wide shader interface: the per-frame and per-draw constant buffers
// the renderer fills, the mesh vertex attributes, and their decoding.
//
// Descriptor layout (shared by the OpenGL and Vulkan backends):
//   set 0, binding 0   FrameData   (renderer, once per view)
//   set 1, binding 0   MaterialData (material, declared by each shader)
//   set 1, binding 1+  Sampler2D texture slots (material)
//   set 2, binding 0   DrawData    (renderer, once per draw)
module common;

public struct FrameData
{
    public float4x4 view;
    public float4x4 projection;
    public float3 cameraPos;
    public float _pad0;
};

public struct DrawData
{
    public float4x4 model;
    /// Inverse-transpose of the model matrix's upper 3x3.
    public float3x3 normalMatrix;
    /// Positions dequantize as `posMin + q * posScale`.
    public float3 posMin;
    public float _pad0;
    public float3 posScale;
    public float _pad1;
    /// UV0 dequantizes as `uv0Min + q * uv0Scale`.
    public float2 uv0Min;
    public float2 uv0Scale;
};

[vk::binding(0, 0)]
public ConstantBuffer<FrameData> frame;

[vk::binding(0, 2)]
public ConstantBuffer<DrawData> draw;

/// Every stream a cooked mesh can provide, at the runtime's fixed attribute
/// locations (`fusion-runtime/src/graphics/mesh.zig:AttributeLocation`).
/// Streams a mesh lacks read as (0, 0, 0, 1).
public struct MeshVertex
{
    /// unorm16 x4 over the part AABB.
    [vk::location(0)] public float4 position : POSITION;
    /// Octahedral snorm16 x2.
    [vk::location(1)] public float2 normalOct : NORMAL;
    /// unorm16 x2 over the part's UV0 range.
    [vk::location(2)] public float2 uv0 : TEXCOORD0;
    [vk::location(3)] public float2 uv1 : TEXCOORD1;
    /// Octahedral snorm8 xy plus a handedness sign in z.
    [vk::location(4)] public float4 tangent : TANGENT;
};

/// Meshopt-style octahedral decode.
public float3 decodeOctNormal(float2 e)
{
    float3 n = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
    float t = max(-n.z, 0.0);
    n.x += (n.x >= 0.0) ? -t : t;
    n.y += (n.y >= 0.0) ? -t : t;
    return normalize(n);
}

/// Object-space position of a quantized vertex position.
public float3 objectPosition(float4 quantized)
{
    return draw.posMin + quantized.xyz * draw.posScale;
}

public float4 worldPosition(float3 objectPos)
{
    return mul(draw.model, float4(objectPos, 1.0));
}

public float3 worldDirection(float3 objectDir)
{
    return normalize(mul(draw.normalMatrix, objectDir));
}

public float4 clipPosition(float4 world)
{
    return mul(frame.projection, mul(frame.view, world));
}

public float2 dequantizeUv0(float2 quantized)
{
    return draw.uv0Min + quantized * draw.uv0Scale;
}
```

### Material conventions — material.slang

```slang
// Material conventions shared by engine and project shaders. The material
// cooker fills `features` and the per-slot UV members by name; keep the bit
// values in sync with `zimp/src/assets/cooked/material.zig:Feature`.
module material;

public static const uint FEATURE_ALPHA_TEST = 1u << 0;
public static const uint FEATURE_ALPHA_BLEND = 1u << 1;
public static const uint FEATURE_DOUBLE_SIDED = 1u << 2;
public static const uint FEATURE_HAS_ALBEDO_MAP = 1u << 3;
public static const uint FEATURE_HAS_NORMAL_MAP = 1u << 4;
public static const uint FEATURE_HAS_AO = 1u << 5;
public static const uint FEATURE_HAS_EMISSIVE = 1u << 6;
public static const uint FEATURE_HAS_METALLIC_ROUGHNESS_MAP = 1u << 7;

public bool hasFeature(uint features, uint feature)
{
    return (features & feature) != 0u;
}

/// Applies a slot's KHR_texture_transform. `uvLinear` is the column-major 2x2
/// (rotation * scale) and `uvOffset` the translation, both written by the
/// material cooker as `<slot>_uv_linear` / `<slot>_uv_offset`.
public float2 slotUv(float4 uvLinear, float2 uvOffset, uint uvSet, float2 uv0, float2 uv1)
{
    float2 source = uvSet == 1u ? uv1 : uv0;
    return float2(
        uvLinear.x * source.x + uvLinear.z * source.y,
        uvLinear.y * source.x + uvLinear.w * source.y) + uvOffset;
}
```

### Builtin PBR program — standard.slang

```slang
// Default PBR material shader: metallic-roughness GGX under a fixed studio
// light rig, ACES tonemapping. Material features select texture use at
// runtime (see fusion/material.slang).
import fusion.common;
import fusion.material;

struct MaterialData
{
    float4 base_color;
    float3 emissive;
    float metallic;
    float roughness;
    float normal_scale;
    float occlusion_strength;
    float alpha_cutoff;
    uint features;

    float4 albedo_uv_linear;
    float2 albedo_uv_offset;
    uint albedo_uv_set;

    float4 normal_map_uv_linear;
    float2 normal_map_uv_offset;
    uint normal_map_uv_set;

    float4 roughness_metallic_map_uv_linear;
    float2 roughness_metallic_map_uv_offset;
    uint roughness_metallic_map_uv_set;

    float4 ao_map_uv_linear;
    float2 ao_map_uv_offset;
    uint ao_map_uv_set;

    float4 emissive_map_uv_linear;
    float2 emissive_map_uv_offset;
    uint emissive_map_uv_set;
};

[vk::binding(0, 1)] ConstantBuffer<MaterialData> material;
[vk::binding(1, 1)] Sampler2D albedo;
[vk::binding(2, 1)] Sampler2D normal_map;
[vk::binding(3, 1)] Sampler2D roughness_metallic_map;
[vk::binding(4, 1)] Sampler2D ao_map;
[vk::binding(5, 1)] Sampler2D emissive_map;

struct Varyings
{
    float4 position : SV_Position;
    float3 worldPos : WORLD_POSITION;
    float3 normal : NORMAL;
    float4 tangent : TANGENT;
    float2 uv0 : TEXCOORD0;
    float2 uv1 : TEXCOORD1;
};

[shader("vertex")]
Varyings vertexMain(MeshVertex input)
{
    Varyings output;
    float4 world = worldPosition(objectPosition(input.position));
    output.worldPos = world.xyz;
    output.normal = worldDirection(decodeOctNormal(input.normalOct));
    float handedness = input.tangent.z < 0.0 ? -1.0 : 1.0;
    output.tangent = float4(worldDirection(decodeOctNormal(input.tangent.xy)), handedness);
    output.uv0 = dequantizeUv0(input.uv0);
    output.uv1 = input.uv1;
    output.position = clipPosition(world);
    return output;
}

static const float PI = 3.14159265359;

// Default studio rig: key / fill / rim. Replaced by real light components
// later; until then a model must look correct the moment it is dropped into a
// scene. Directions point *from* the light and are normalized at use.
static const float3 LIGHT_DIR[3] = {
    float3(-0.32, -0.79, -0.52),
    float3(0.79, -0.28, 0.45),
    float3(0.10, 0.60, 0.79),
};
static const float3 LIGHT_COLOR[3] = {
    float3(3.20, 3.10, 2.94),
    float3(0.65, 0.72, 0.86),
    float3(0.57, 0.55, 0.53),
};
static const float3 AMBIENT = float3(0.16, 0.18, 0.22);

float distributionGGX(float3 N, float3 H, float roughness)
{
    float a = roughness * roughness;
    float a2 = a * a;
    float NdotH = max(dot(N, H), 0.0);
    float d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    return a2 / max(PI * d * d, 1e-7);
}

float geometrySchlickGGX(float NdotX, float roughness)
{
    float r = roughness + 1.0;
    float k = (r * r) / 8.0;
    return NdotX / (NdotX * (1.0 - k) + k);
}

float geometrySmith(float3 N, float3 V, float3 L, float roughness)
{
    return geometrySchlickGGX(max(dot(N, V), 0.0), roughness)
        * geometrySchlickGGX(max(dot(N, L), 0.0), roughness);
}

float3 fresnelSchlick(float cosTheta, float3 F0)
{
    return F0 + (1.0 - F0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

/// Screen-space tangent frame for meshes that ship no tangent stream.
void cotangentFrame(float3 N, float3 p, float2 uv, out float3 T, out float3 B)
{
    float3 dp1 = ddx(p);
    float3 dp2 = ddy(p);
    float2 du1 = ddx(uv);
    float2 du2 = ddy(uv);

    float3 dp2perp = cross(dp2, N);
    float3 dp1perp = cross(N, dp1);
    float3 t = dp2perp * du1.x + dp1perp * du2.x;
    float3 b = dp2perp * du1.y + dp1perp * du2.y;

    float frameSize = max(dot(t, t), dot(b, b));
    float invMax = rsqrt(max(frameSize, 1e-8));
    T = t * invMax;
    B = b * invMax;
}

float3 tonemapACES(float3 x)
{
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

[shader("fragment")]
float4 fragmentMain(Varyings input, bool frontFacing : SV_IsFrontFace) : SV_Target0
{
    uint features = material.features;

    float4 base = material.base_color;
    if (hasFeature(features, FEATURE_HAS_ALBEDO_MAP))
    {
        base *= albedo.Sample(slotUv(material.albedo_uv_linear, material.albedo_uv_offset, material.albedo_uv_set, input.uv0, input.uv1));
    }

    if (hasFeature(features, FEATURE_ALPHA_TEST) && base.a < material.alpha_cutoff)
    {
        discard;
    }

    float metallic = material.metallic;
    float roughness = material.roughness;
    float ao = 1.0;

    if (hasFeature(features, FEATURE_HAS_METALLIC_ROUGHNESS_MAP))
    {
        float3 mr = roughness_metallic_map.Sample(slotUv(
            material.roughness_metallic_map_uv_linear,
            material.roughness_metallic_map_uv_offset,
            material.roughness_metallic_map_uv_set,
            input.uv0,
            input.uv1)).rgb;
        roughness *= mr.g;
        metallic *= mr.b;
    }

    if (hasFeature(features, FEATURE_HAS_AO))
    {
        float sampledAo = ao_map.Sample(slotUv(material.ao_map_uv_linear, material.ao_map_uv_offset, material.ao_map_uv_set, input.uv0, input.uv1)).r;
        ao = lerp(1.0, sampledAo, material.occlusion_strength);
    }

    // Clamp away the mirror singularity that makes GGX produce fireflies.
    roughness = clamp(roughness, 0.045, 1.0);

    float3 N = normalize(input.normal);
    if (hasFeature(features, FEATURE_DOUBLE_SIDED) && !frontFacing)
    {
        N = -N;
    }

    if (hasFeature(features, FEATURE_HAS_NORMAL_MAP))
    {
        float2 normalUv = slotUv(material.normal_map_uv_linear, material.normal_map_uv_offset, material.normal_map_uv_set, input.uv0, input.uv1);
        float2 normalXy = normal_map.Sample(normalUv).rg * 2.0 - 1.0;
        normalXy *= material.normal_scale;
        float normalZ = sqrt(max(1.0 - dot(normalXy, normalXy), 0.0));
        float3 tangentNormal = normalize(float3(normalXy, normalZ));

        float3 T;
        float3 B;
        if (dot(input.tangent.xyz, input.tangent.xyz) > 1e-8)
        {
            T = normalize(input.tangent.xyz - N * dot(N, input.tangent.xyz));
            B = cross(N, T) * input.tangent.w;
        }
        else
        {
            cotangentFrame(N, input.worldPos, normalUv, T, B);
        }
        N = normalize(T * tangentNormal.x + B * tangentNormal.y + N * tangentNormal.z);
    }

    float3 V = normalize(frame.cameraPos - input.worldPos);
    float3 F0 = lerp(float3(0.04), base.rgb, metallic);
    float3 diffuseColor = base.rgb * (1.0 - metallic);

    float3 Lo = float3(0.0);
    for (int i = 0; i < 3; ++i)
    {
        float3 L = normalize(-LIGHT_DIR[i]);
        float NdotL = max(dot(N, L), 0.0);
        if (NdotL <= 0.0)
            continue;

        float3 H = normalize(V + L);
        float NDF = distributionGGX(N, H, roughness);
        float G = geometrySmith(N, V, L, roughness);
        float3 F = fresnelSchlick(max(dot(H, V), 0.0), F0);

        float3 specular = (NDF * G * F) / max(4.0 * max(dot(N, V), 0.0) * NdotL, 1e-4);
        float3 kD = float3(1.0) - F;

        Lo += (kD * diffuseColor / PI + specular) * LIGHT_COLOR[i] * NdotL;
    }

    float3 emissive = material.emissive;
    if (hasFeature(features, FEATURE_HAS_EMISSIVE))
    {
        emissive *= emissive_map.Sample(slotUv(material.emissive_map_uv_linear, material.emissive_map_uv_offset, material.emissive_map_uv_set, input.uv0, input.uv1)).rgb;
    }

    float3 color = Lo * ao + AMBIENT * diffuseColor * ao + emissive;
    color = tonemapACES(color);
    color = pow(color, float3(1.0 / 2.2));

    return float4(color, base.a);
}
```

### Builtin error program — error.slang

```slang
// Magenta checkerboard drawn for materials that failed to load.
import fusion.common;

struct Varyings
{
    float4 position : SV_Position;
    float3 objectPos : OBJECT_POSITION;
};

[shader("vertex")]
Varyings vertexMain(MeshVertex input)
{
    Varyings output;
    output.objectPos = objectPosition(input.position);
    output.position = clipPosition(worldPosition(output.objectPos));
    return output;
}

[shader("fragment")]
float4 fragmentMain(Varyings input) : SV_Target0
{
    float3 s = floor(input.objectPos * 6.0);
    float sum = s.x + s.y + s.z;
    // GLSL-style mod: always in [0, 2), also for negative cells.
    float checker = sum - 2.0 * floor(sum / 2.0);
    float3 color = lerp(float3(1.0, 0.0, 0.85), float3(0.10, 0.0, 0.09), checker);
    return float4(color, 1.0);
}
```

### Example helper — lighting.slang

```slang
// Lighting helpers shared by the example shaders.
module lighting;

public float3 computeAmbient(float3 color, float intensity)
{
    return color * intensity;
}
```

### Example program — basic.slang

```slang
// Example project shader: one directional light over an albedo texture.
import fusion.common;
import lighting;

struct MaterialData
{
    float3 light_dir;
    float roughness;
    float3 light_color;
};

[vk::binding(0, 1)] ConstantBuffer<MaterialData> material;
[vk::binding(1, 1)] Sampler2D albedo;

struct Varyings
{
    float4 position : SV_Position;
    float3 worldPos : WORLD_POSITION;
    float3 normal : NORMAL;
    float2 uv : TEXCOORD0;
};

[shader("vertex")]
Varyings vertexMain(MeshVertex input)
{
    Varyings output;
    float4 world = worldPosition(objectPosition(input.position));
    output.worldPos = world.xyz;
    output.normal = worldDirection(decodeOctNormal(input.normalOct));
    output.uv = dequantizeUv0(input.uv0);
    output.position = clipPosition(world);
    return output;
}

[shader("fragment")]
float4 fragmentMain(Varyings input) : SV_Target0
{
    float3 color = albedo.Sample(input.uv).rgb;
    float3 normal = normalize(input.normal);
    float ndotl = max(dot(normal, normalize(material.light_dir)), 0.0);
    float3 ambient = computeAmbient(color, 0.1);
    float3 diffuse = color * material.light_color * ndotl;
    return float4(ambient + diffuse, 1.0);
}
```

### Sandbox normal visualization — normal.slang

Install under `sandbox-game/assets/shaders/` after the phase 08 first draw.

```slang
// Debug shader: world-space normals as color.
import fusion.common;

struct Varyings
{
    float4 position : SV_Position;
    float3 normal : NORMAL;
};

[shader("vertex")]
Varyings vertexMain(MeshVertex input)
{
    Varyings output;
    output.position = clipPosition(worldPosition(objectPosition(input.position)));
    output.normal = worldDirection(decodeOctNormal(input.normalOct));
    return output;
}

[shader("fragment")]
float4 fragmentMain(Varyings input) : SV_Target0
{
    return float4(normalize(input.normal) * 0.5 + 0.5, 1.0);
}
```

### Sandbox rainbow material — rainbow.slang

Install under `sandbox-game/assets/shaders/` after the phase 08 first draw.

```slang
// Stylized spectral shader driven by world position.
import fusion.common;

struct MaterialData
{
    float4 base_color;
    float3 emissive;
    float metallic;
    float roughness;
};

[vk::binding(0, 1)] ConstantBuffer<MaterialData> material;

struct Varyings
{
    float4 position : SV_Position;
    float3 normal : NORMAL;
    float3 worldPos : WORLD_POSITION;
};

static const float TAU = 6.28318530718;

float3 spectral(float hue)
{
    return 0.5 + 0.5 * cos(TAU * (hue + float3(0.0, 0.333333, 0.666667)));
}

[shader("vertex")]
Varyings vertexMain(MeshVertex input)
{
    Varyings output;
    float4 world = worldPosition(objectPosition(input.position));
    output.position = clipPosition(world);
    output.normal = worldDirection(decodeOctNormal(input.normalOct));
    output.worldPos = world.xyz;
    return output;
}

[shader("fragment")]
float4 fragmentMain(Varyings input) : SV_Target0
{
    float3 normal = normalize(input.normal);
    float around = atan2(input.worldPos.z, input.worldPos.x) / TAU;
    float hue = frac(0.62 + around * 0.22 + input.worldPos.y * 0.11);
    float3 keyLight = normalize(float3(-0.35, 0.7, 0.6));
    float diffuse = 0.38 + 0.62 * max(dot(normal, keyLight), 0.0);
    float3 view = float3(0.0, 0.0, 1.0);
    float3 halfVector = normalize(keyLight + view);
    float shininess = lerp(8.0, 96.0, 1.0 - clamp(material.roughness, 0.0, 1.0));
    float specular = pow(max(dot(normal, halfVector), 0.0), shininess) * (0.08 + 0.32 * material.metallic);
    float3 color = spectral(hue) * material.base_color.rgb * diffuse + float3(specular) + material.emissive;
    return float4(color, material.base_color.a);
}
```
