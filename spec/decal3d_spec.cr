require "spec"
require "../src/garnet-scene"

describe Garnet::Scene::Components::Decal3D do
  it "extracts a projected PBR decal draw from a 3D scene" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = Garnet::Entity.new
    world.adopt(root)

    camera = Garnet::Entity.new
    camera << Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(0_f32, 2_f32, 5_f32))
    camera << Garnet::Scene::Components::Camera3D.perspective(1.0_f32, 0.1_f32, 100_f32)
    world.adopt(camera, root)

    albedo = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(2, 2, Bytes.new(16, 255_u8)))
    normal = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(2, 2, Bytes.new(16, 128_u8), color_space: Garnet::Graphics::ColorSpace::Linear))
    orm = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(2, 2, Bytes.new(16, 200_u8), color_space: Garnet::Graphics::ColorSpace::Linear))

    decal_entity = Garnet::Entity.new
    decal_entity << Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32))
    decal_entity << Garnet::Scene::Components::Decal3D.new(
      albedo,
      normal_map: normal,
      orm_map: orm,
      size: Garnet::Math::Vec3.new(2_f32, 2_f32, 1_f32),
      opacity: 0.9_f32,
      roughness: 0.6_f32
    )
    world.adopt(decal_entity, root)

    target = Garnet::Graphics::RenderTarget.new(64, 64)
    frame = scene.extract_3d(root, camera, target)
    frame.draws.size.should eq(1)
    draw = frame.draws.first
    draw.mesh.should eq(Garnet::Graphics::Mesh3D::UNIT_BOX)
    draw.material.reads_scene_depth?.should be_true
    draw.material.depth_write?.should be_false
    draw.material.program.should eq(Garnet::Graphics::Materials3D::PROJECTED_DECAL_PROGRAM)
  end

  it "skips invisible zero-opacity decals during extraction" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = Garnet::Entity.new
    world.adopt(root)

    camera = Garnet::Entity.new
    camera << Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(0_f32, 0_f32, 5_f32))
    camera << Garnet::Scene::Components::Camera3D.perspective(1.0_f32, 0.1_f32, 100_f32)
    world.adopt(camera, root)

    decal_entity = Garnet::Entity.new
    decal_entity << Garnet::Scene::Components::Transform3D.new
    decal_entity << Garnet::Scene::Components::Decal3D.new(opacity: 0_f32)
    world.adopt(decal_entity, root)

    target = Garnet::Graphics::RenderTarget.new(64, 64)
    frame = scene.extract_3d(root, camera, target)
    frame.draws.should be_empty
  end
end

private alias DecalG = Garnet::Graphics
private alias DecalC = Garnet::Scene::Components

private struct DecalTestParameters
  SIZE   = 128
  FIELDS = [
    DecalG::ShaderField.new("amount", "float", 0),
    DecalG::ShaderField.new("mgDecalProjector", "float4", 16, 7),
  ]
end

private def with_projected_material(&)
  world = Garnet::World.new
  library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
  scene = Garnet::Scene.new
  root = world.create
  camera = world.create(root)
  camera << DecalC::Transform3D.new(position: Garnet::Math::Vec3.new(0_f32, 0_f32, 5_f32))
  camera << DecalC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
  mark = world.create(root)
  mark << DecalC::Transform3D.new
  texture = DecalG::Texture.new(DecalG::Image.new(1, 1, Bytes[255, 0, 0, 255]))
  mark << DecalC::Decal3D.new(texture, opacity: 0.75, angle_cutoff: 0.4, edge_fade: 0.22,
    tint: Garnet::Color.new(0.5_f32, 1_f32, 1_f32, 0.5_f32))
  mark << DecalC::MaterialRef3D.new("other", slots: ["ink"])
  target = DecalG::RenderTarget.new(40, 40)
  yield library, mark, -> { scene.extract_3d(root, camera, target).draws.first.material }
end

describe "shared projected decal materials" do
  it "updates from slot zero, keeping projection state and falling back when the asset goes away" do
    with_projected_material do |library, _, extract|
      original = extract.call
      library["ink"] = DecalG::Material3D.new(tint: Garnet::Color.new(0.5_f32, 1_f32, 0.25_f32, 0.8_f32),
        physical: DecalG::PhysicalMaterial3D.new(0.6, 0.3), unlit: true)
      projected = extract.call
      projected.tint.should eq(Garnet::Color.new(0.25_f32, 1_f32, 0.25_f32, 0.4_f32))
      projected.texture.should eq(original.texture)
      projected.physical.try(&.roughness).should eq(0.3_f32)
      projected.unlit?.should be_true
      projected.parameters.should eq(original.parameters)
      projected.program.should eq(original.program)
      projected.alpha.blend?.should be_true
      projected.reads_scene_depth?.should be_true
      projected.depth_write?.should be_false
      projected.casts_shadow?.should be_false
      projected.double_sided?.should be_false
      replacement = DecalG::Texture.new(DecalG::Image.new(1, 1, Bytes[0, 255, 0, 255]))
      library["ink"] = DecalG::Material3D.new(texture: replacement)
      extract.call.texture.should eq(replacement)
      library.delete("ink")
      extract.call.should eq(original)
    end
  end

  it "keeps per-projector parameters separate from each other and the shared material" do
    with_projected_material do |library, mark, extract|
      # Test the reflected binding layout at extraction without rendering.
      expected = extract.call.parameters.should_not be_nil
      program = DecalG::Fragment3D.new(DecalG::Shaders::ProjectedDecal::PROJECTED_DECAL_FRAGMENT, DecalTestParameters)
      amount = program.parameter_fields.first
      original = DecalG::ShaderParameters.zeroed(128).with(amount, [0.42_f32])
      library["ink"] = DecalG::Material3D.new(program: program, parameters: original)
      first = extract.call
      first.program.should be(program)
      first.reads_scene_depth?.should be_true
      first.depth_write?.should be_false
      captured = first.parameters.should_not be_nil
      captured.values(amount).should eq([0.42_f32])
      captured.bytes[16..].should eq(expected.bytes)
      mark << DecalC::Transform3D.new(position: Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))
      moved = extract.call.parameters.should_not be_nil
      moved.bytes[16..].should_not eq(captured.bytes[16..])
      captured.bytes[16..].should eq(expected.bytes)
      original.bytes[16..].should eq(Bytes.new(112))
    end
  end

  it "rejects mesh shaders and malformed projector declarations instead of shading the volume" do
    with_projected_material do |library, _, extract|
      original = extract.call
      library["ink"] = DecalG::Material3D.new(program: DecalG::Materials3D::STYLIZED_LIT_PROGRAM)
      extract.call.should eq(original)
      [
        [DecalG::ShaderField.new("mgDecalProjector", "float4", 16, 6)],
        [DecalG::ShaderField.new("mgDecalProjector", "float4", 0, 7)],
        [DecalG::ShaderField.new("huge", "float", 0, Int32::MAX), DecalG::ShaderField.new("mgDecalProjector", "float4", 16, 7)],
        [DecalG::ShaderField.new("mask", "float", 16), DecalG::ShaderField.new("mgDecalProjector", "float4", 16, 7)],
      ].each do |fields|
        shader = DecalG::Fragment3D.new(DecalG::Shaders::ProjectedDecal::PROJECTED_DECAL_FRAGMENT, DecalTestParameters)
        shader.parameter_fields.replace(fields)
        library["ink"] = DecalG::Material3D.new(program: shader)
        extract.call.should eq(original)
      end
    end
  end
end
