require "spec"
require "../src/garnet-scene"

describe "Garnet::Scene Phase 3 LOD, occlusion, floating origin, and 2D lighting" do
  it "selects LODGroup3D tiers by projected screen fraction with hysteresis" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn
    camera = world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(1.0_f32, near: 0.1_f32, far: 200_f32),
      Garnet::Scene::Components::Transform3D.look_at(
        Garnet::Math::Vec3.new(0_f32, 0_f32, 5_f32),
        Garnet::Math::Vec3.zero
      )
    )
    target = Garnet::Graphics::RenderTarget.new(320, 240)

    lod0 = Garnet::Graphics::Mesh3D::UNIT_BOX
    lod1 = Garnet::Graphics::Mesh3D::PLANE
    group = Garnet::Scene::Components::LODGroup3D.new(
      [
        Garnet::Scene::Components::LODLevel3D.new(lod0, min_screen_fraction: 0.18_f32),
        Garnet::Scene::Components::LODLevel3D.new(lod1, min_screen_fraction: 0.0_f32),
      ],
      hysteresis: 0.04_f32,
      cull_fraction: 0.02_f32
    )

    # Pure hysteresis behavior check
    group.select_level(0.25_f32, nil).should eq(0)
    group.select_level(0.16_f32, 0).should eq(0) # within hysteresis band below 0.18
    group.select_level(0.12_f32, 0).should eq(1) # crossed below 0.14
    group.select_level(0.20_f32, 1).should eq(1) # within hysteresis band above 0.18
    group.select_level(0.24_f32, 1).should eq(0) # crossed above 0.22
    group.select_level(0.01_f32, nil).should be_nil

    prop = world.spawn(group, Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 0_f32))
    root << prop

    near_frame = scene.extract_3d(root, camera, target)
    near_frame.draws.size.should eq(1)
    near_frame.draws[0].mesh.should eq(lod0)

    prop << Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, -25_f32)
    far_frame = scene.extract_3d(root, camera, target)
    far_frame.draws.size.should eq(1)
    far_frame.draws[0].mesh.should eq(lod1)

    prop << Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, -160_f32)
    culled_frame = scene.extract_3d(root, camera, target)
    culled_frame.draws.should be_empty
  end

  it "enforces VisibilityRange3D distance culling and fade factor" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn
    camera = world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(1.0_f32, near: 0.1_f32, far: 100_f32),
      Garnet::Scene::Components::Transform3D.look_at(
        Garnet::Math::Vec3.new(0_f32, 0_f32, 10_f32),
        Garnet::Math::Vec3.zero
      )
    )
    target = Garnet::Graphics::RenderTarget.new(320, 240)

    range = Garnet::Scene::Components::VisibilityRange3D.new(2_f32, 12_f32, fade_margin: 2_f32)
    range.fade_factor(1_f32).should eq(0_f32)
    range.fade_factor(3_f32).should be_close(0.5_f32, 1e-4_f32)
    range.fade_factor(7_f32).should be_close(1.0_f32, 1e-4_f32)
    range.fade_factor(11_f32).should be_close(0.5_f32, 1e-4_f32)
    range.fade_factor(15_f32).should eq(0_f32)

    visible_entity = world.spawn(
      Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX),
      Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 2_f32), # dist = 8
      range
    )
    too_far_entity = world.spawn(
      Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX),
      Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, -10_f32), # dist = 20
      range
    )
    root << visible_entity
    root << too_far_entity

    frame = scene.extract_3d(root, camera, target)
    frame.draws.size.should eq(1)
  end

  it "culls occluded meshes via OcclusionCulling3D and forwards SSR/TAA/Upscaler" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn(
      Garnet::Scene::Components::OcclusionCulling3D.new(128, 64),
      Garnet::Scene::Components::SSR3D.new(Garnet::Graphics::SSR3D.new(max_steps: 24)),
      Garnet::Scene::Components::TAA3D.new(Garnet::Graphics::TAA3D.new(blend_factor: 0.12_f32)),
      Garnet::Scene::Components::Upscaler3D.new(Garnet::Graphics::Upscaler3D.new(scale: 0.75_f32))
    )
    camera = world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(1.0_f32, near: 0.5_f32, far: 100_f32),
      Garnet::Scene::Components::Transform3D.look_at(
        Garnet::Math::Vec3.new(0_f32, 0_f32, 6_f32),
        Garnet::Math::Vec3.zero
      )
    )
    target = Garnet::Graphics::RenderTarget.new(320, 240)

    wall = world.spawn(
      Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX),
      Garnet::Scene::Components::Occluder3D.new,
      Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(0_f32, 0_f32, 2_f32),
        scale: Garnet::Math::Vec3.new(8_f32, 8_f32, 0.5_f32))
    )
    hidden = world.spawn(
      Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX),
      Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, -4_f32)
    )
    in_front = world.spawn(
      Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX),
      Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 4_f32)
    )
    root << wall
    root << hidden
    root << in_front

    frame = scene.extract_3d(root, camera, target)
    # Wall + in_front remain; hidden behind wall is culled
    frame.draws.size.should eq(2)
    frame.ssr.try(&.max_steps).should eq(24)
    frame.taa.try(&.blend_factor).should eq(0.12_f32)
    frame.upscaler.try(&.scale).should eq(0.75_f32)
  end

  it "rebases WorldPos3D entities cleanly with FloatingOriginPlugin" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::FloatingOriginPlugin.new(threshold: 1000.0))

    anchor = world.spawn(
      Garnet::Scene::Components::WorldPos3D.new(50_000.0, 10.0, -25_000.0),
      Garnet::Scene::Components::OriginAnchor3D.new
    )
    landmark = world.spawn(
      Garnet::Scene::Components::WorldPos3D.new(50_002.5, 10.0, -24_996.0)
    )

    world.schedule.run(:post_update, 0.016)
    origin = world.resource(Garnet::Math::FloatingOrigin)
    origin.origin.x.should be_close(50_000.0, 1e-6)

    anchor_local = anchor[Garnet::Scene::Components::Transform3D].position
    anchor_local.x.should be_close(0_f32, 1e-4_f32)
    anchor_local.y.should be_close(0_f32, 1e-4_f32)
    anchor_local.z.should be_close(0_f32, 1e-4_f32)

    landmark_local = landmark[Garnet::Scene::Components::Transform3D].position
    landmark_local.x.should be_close(2.5_f32, 1e-4_f32)
    landmark_local.z.should be_close(4.0_f32, 1e-4_f32)
  end

  it "extracts hierarchical 2D lights and shadow occluders with extract_lighting_2d" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn(
      Garnet::Scene::Components::Lighting2D.new(ambient: Garnet::Color.new(0.1_f32, 0.1_f32, 0.1_f32, 1_f32))
    )
    lamp = world.spawn(
      Garnet::Scene::Components::Transform.new(x: 100_f32, y: 50_f32),
      Garnet::Scene::Components::Light2D.new(
        Garnet::Graphics::Light2D.point(Garnet::Math::Vec2.zero, 200_f32,
          color: Garnet::Color::WHITE, intensity: 1.5_f32, casts_shadows: true)
      )
    )
    wall = world.spawn(
      Garnet::Scene::Components::Transform.new(x: 150_f32, y: 50_f32),
      Garnet::Scene::Components::Occluder2D.new(
        Garnet::Graphics::Occluder2D.new(
          [Garnet::Math::Vec2.new(0_f32, -40_f32), Garnet::Math::Vec2.new(0_f32, 40_f32)],
          closed: false
        )
      )
    )
    root << lamp
    root << wall

    lighting = scene.extract_lighting_2d(root)
    lighting.lights.size.should eq(1)
    lighting.occluders.size.should eq(1)

    lit = lighting.evaluate(Garnet::Math::Vec2.new(125_f32, 50_f32))
    shadowed = lighting.evaluate(Garnet::Math::Vec2.new(180_f32, 50_f32))
    lit[0].should be > 0.5_f32
    shadowed[0].should be_close(0.1_f32, 1e-3_f32)
  end
end
