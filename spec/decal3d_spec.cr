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
