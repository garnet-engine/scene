require "spec"
require "../src/garnet-scene"

describe "Scene Wave 1 wiring" do
  it "avoids dirtying Transform3D on FloatingOriginPlugin.sync when unchanged" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::FloatingOriginPlugin.new(threshold: 1000.0))

    anchor = world.spawn(
      Garnet::Scene::Components::WorldPos3D.new(10.0, 0.0, 20.0),
      Garnet::Scene::Components::OriginAnchor3D.new,
    )
    prop = world.spawn(Garnet::Scene::Components::WorldPos3D.new(50.0, 2.0, -30.0))

    Garnet::Scene::FloatingOriginPlugin.sync(world).should be_false
    anchor[Garnet::Scene::Components::Transform3D].position.should eq(Garnet::Math::Vec3.new(10_f32, 0_f32, 20_f32))
    prop[Garnet::Scene::Components::Transform3D].position.should eq(Garnet::Math::Vec3.new(50_f32, 2_f32, -30_f32))

    rev_after_first = world.revision
    # Second sync with no movement must not write Transform3D or advance world.revision.
    Garnet::Scene::FloatingOriginPlugin.sync(world).should be_false
    world.revision.should eq(rev_after_first)

    # Crossing the threshold shifts the origin and updates transforms.
    anchor << Garnet::Scene::Components::WorldPos3D.new(1500.0, 0.0, 0.0)
    Garnet::Scene::FloatingOriginPlugin.sync(world).should be_true
    anchor[Garnet::Scene::Components::Transform3D].position.x.should be_close(0_f32, 1e-4_f32)
    prop[Garnet::Scene::Components::Transform3D].position.x.should be_close(-1450_f32, 1e-3_f32)
  end

  it "auto-wires Lighting2DPass in Scene::Plugin#submit_2d when 2D lights are present" do
    world = Garnet::World.new
    plugin = Garnet::Scene::Plugin.new
    world.add_plugin(plugin)
    world.add_resource(Garnet::Scene::Screen.new(800_f32, 600_f32))
    queue = world.resource(Garnet::Scene::RenderQueue) { Garnet::Scene::RenderQueue.new }

    world.spawn(Garnet::Scene::Components::Camera2D.new)
    world.spawn(Garnet::Graphics::Components::Picture.new(Garnet::Graphics::Drawing.new([] of Garnet::Graphics::DrawingOp)))

    # Without lights, no Lighting2DPass is attached.
    plugin.submit(world)
    has_lighting_pass = queue.compose.any? do |op|
      op.is_a?(Garnet::Graphics::EffectsOp) && op.chain.effects.any?(Garnet::Graphics::Lighting2DPass)
    end
    has_lighting_pass.should be_false

    # Adding a 2D light automatically wraps the 2D drawing in a Lighting2DPass.
    world.spawn(
      Garnet::Scene::Components::Placement.new(100_f32, 120_f32),
      Garnet::Scene::Components::Light2D.new(Garnet::Graphics::Light2D.point(Garnet::Math::Vec2.new(0_f32, 0_f32), 250_f32)),
    )
    queue.clear
    plugin.submit(world)
    passes = [] of Garnet::Graphics::Lighting2DPass
    queue.compose.each do |op|
      if op.is_a?(Garnet::Graphics::EffectsOp)
        op.chain.effects.each { |effect| passes << effect if effect.is_a?(Garnet::Graphics::Lighting2DPass) }
      end
    end
    passes.size.should eq(1)
    passes.first.lighting.lights.size.should eq(1)
  end

  it "matches linear frustum culling with Bvh3D#query_frustum and Culler3D#cull_bvh" do
    world = Garnet::World.new
    mesh = Garnet::Graphics::Mesh3D.new(
      Garnet::Graphics::Stream(Float32).new([-0.5_f32, -0.5_f32, -0.5_f32, 0.5_f32, -0.5_f32, 0.5_f32, 0_f32, 0.5_f32, 0_f32]),
      Garnet::Graphics::Stream(UInt32).new([0_u32, 1_u32, 2_u32]),
    )
    mat = Garnet::Graphics::Material3D.new
    proj = Garnet::Math::Mat4.perspective(Math::PI.to_f32 / 3_f32, 16_f32 / 9_f32, 0.1_f32, 100_f32) *
           Garnet::Math::Mat4.look_at(
             Garnet::Math::Vec3.new(0_f32, 0_f32, 10_f32),
             Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32),
             Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32),
           )

    linear = Garnet::Scene::Culler3D.new
    bvh_culler = Garnet::Scene::Culler3D.new
    linear.reset(proj)
    bvh_culler.reset(proj)

    (-5..5).each do |grid_x|
      (-5..5).each do |grid_z|
        ent = world.spawn
        draw = Garnet::Graphics::Draw3D.new(mesh, Garnet::Math::Mat4.translation(Garnet::Math::Vec3.new(grid_x * 6_f32, 0_f32, grid_z * 6_f32)), material: mat)
        linear.add(draw, ent, false)
        bvh_culler.add(draw, ent, false)
      end
    end

    linear.cull(nil, 64)
    bvh = bvh_culler.build_bvh
    bvh_culler.cull_bvh(bvh)

    bvh_culler.visible.size.should eq(linear.visible.size)
    bvh_culler.visible.size.should be > 0
    bvh_culler.visible.size.should be < 121
    bvh_culler.visible.map(&.transform).should eq(linear.visible.map(&.transform))
  end

  it "keeps parallel transform propagation accurate for 3D-only worlds and after spawns" do
    world = Garnet::World.new
    parents = Array.new(64) do |idx|
      world.spawn(Garnet::Scene::Components::Transform3D.new(
        position: Garnet::Math::Vec3.new(idx.to_f32, 0_f32, 0_f32),
      ))
    end
    Garnet::Scene::Transforms.propagate(world, parallel_threshold: 16)

    # Spawn children after the initial propagation so structure_revision advances.
    children = parents.map do |parent|
      world.spawn(Garnet::Scene::Components::Transform3D.new(
        position: Garnet::Math::Vec3.new(0_f32, 5_f32, 0_f32),
      ), parent: parent)
    end

    Garnet::Scene::Transforms.propagate(world, parallel_threshold: 16)

    children.each_with_index do |child, idx|
      global = child[Garnet::Scene::Components::GlobalTransform3D].matrix
      global[0, 3].should be_close(idx.to_f32, 1e-4_f32)
      global[1, 3].should be_close(5_f32, 1e-4_f32)
    end
  end
end
