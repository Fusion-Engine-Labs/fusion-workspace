# 09 — Render zGUI with generated GLSL

## Goal

zGUI authors its UI shader in Slang and ships the two generated GLSL files in its package. Consumers can build and run without a shader SDK. The context change is a prerequisite for the first editor draw in 08 and can land independently.

## Implementation checklist

- [ ] **Before the phase 08 draw**, update `zGUI/src/ui/platform/glfw_platform.zig:Options` and `initWithOptions` to request 4.1 core by default with the GLFW forward-compatibility hint. Run the existing demo as a standalone checkpoint. Coordinate with `fusion-runtime/src/graphics/opengl/context.zig` for runtime-owned windows.
- [ ] Add `zGUI/src/ui/render/shaders/ui.slang` using the source below. Preserve the existing `draw_data.Vertex` attribute locations and normalized color input. The UI owns its own projection block and sampler.
- [ ] In `zGUI/build.zig`, add an explicit `shaders` step. Compile once using phase 03's SPIR-V flags and a build-managed output path. Run SPIRV-Cross once per entry using the phase 03 flags. Use `addUpdateSourceFiles` to copy both outputs to `src/ui/render/shaders/generated/ui.vert.glsl` and `ui.frag.glsl`. Commit the generated files and a short regeneration note. Keep regeneration independent of normal build/test steps. The package's `.paths` includes `src`.
- [ ] In `src/ui/render/opengl_renderer.zig:createProgram`, replace the inline strings with `@embedFile` for the generated outputs. In `init`, after linking, bind `UiData_std140` to UBO point 0 and `ui_texture` to texture unit 0. Report a missing expected resource in this fixed UI program. Allocate a 64-byte projection buffer, include it in initialization failure cleanup and release it in `deinit`.
- [ ] In `OpenGlRenderer.render`, upload the existing column-major `ortho` matrix, bind its buffer at point 0 before UI drawing, and retain the current texture/sampler setup. The engine must rebind its own frame UBO before its next draw. Verify both draw orders on the shared context across multiple frames and a resize.

## Acceptance

From zGUI run `zig build shaders` twice and check byte-identical generated files. Confirm the vertex output declares the UI block and the fragment output declares its sampler. Run `zig build check`, `zig build test` and `zig build run` with the SDK off PATH after generation. Compare text, panels and textured quads. In phase 10 repeat the viewport/UI check through the real editor with the migrated runtime.

## UI shader source

```slang
// zGUI's only shader: vertex-colored, textured 2D triangles. The generated
// GLSL in generated/ is checked in; regenerate it with `zig build shaders`.

struct UiData
{
    /// Orthographic projection from logical pixels to clip space.
    float4x4 projection;
};

[vk::binding(0, 0)] ConstantBuffer<UiData> ui;
[vk::binding(1, 0)] Sampler2D ui_texture;

struct VertexInput
{
    [vk::location(0)] float2 position : POSITION;
    [vk::location(1)] float2 uv : TEXCOORD0;
    /// unorm8 x4, normalized by the vertex attribute setup.
    [vk::location(2)] float4 color : COLOR;
};

struct Varyings
{
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    float4 color : COLOR;
};

[shader("vertex")]
Varyings vertexMain(VertexInput input)
{
    Varyings output;
    output.uv = input.uv;
    output.color = input.color;
    output.position = mul(ui.projection, float4(input.position, 0.0, 1.0));
    return output;
}

[shader("fragment")]
float4 fragmentMain(Varyings input) : SV_Target0
{
    return input.color * ui_texture.Sample(input.uv);
}
```
