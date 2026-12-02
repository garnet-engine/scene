require "spec"
require "../src/garnet-scene"

alias DisabledM = Garnet::Math
alias DisabledG = Garnet::Graphics
alias DisabledC = Garnet::Scene::Components

describe "disabled entities in a scene" do
  it "draws nothing under a disabled entity, until it is enabled again" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    root = world.create
    group = world.create(root)
    actor = world.create(group)
    camera = world.create(root)
    mesh = DisabledG::Mesh3D.new(DisabledG::Stream(Float32).new([-1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 1_f32, 0_f32]),
      DisabledG::Stream(UInt32).new([0_u32, 1_u32, 2_u32]))
    actor << DisabledC::MeshDrawable3D.new(mesh)
    camera << DisabledC::Transform3D.new(position: DisabledM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << DisabledC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    target = DisabledG::RenderTarget.new(80, 80)

    scene.extract_3d(root, camera, target).draws.size.should eq(1)
    group.disable
    scene.extract_3d(root, camera, target).draws.should be_empty
    group.enable
    scene.extract_3d(root, camera, target).draws.size.should eq(1)
  end

  it "leaves disabled 2D drawables out of the drawing" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    root = world.create
    sprite = world.create(root)
    sprite << DisabledC::Transform.new(x: 1_f32)
    sprite << DisabledG::Components::MeshDrawable.new(DisabledG::Drawing::QUAD, DisabledG::Material.new(DisabledG::TextureRegion.new(DisabledG::Drawing.white)))
    scene.extract(root).size.should be > 0
    sprite.disable
    scene.extract(root).size.should eq(0)
  end
end
