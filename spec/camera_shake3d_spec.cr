require "spec"
require "../src/garnet-scene"

private alias CS = Garnet::Scene::Components
private alias CM = Garnet::Math

private def shake_world
  world = Garnet::World.new
  world.add_plugin(Garnet::Scene::Plugin.new)
  world.resource(Garnet::Scene::Screen).resize(200, 100)
  world
end

private def shaken_camera(world, shake : CS::CameraShake3D)
  camera = Garnet::Scene.camera_3d(CS::Camera3D.perspective(1.0), eye: CM::Vec3.new(0_f32, 0_f32, 0_f32),
    target: CM::Vec3.new(0_f32, 0_f32, -1_f32), shake: shake)
  world.adopt(camera)
  camera
end

private def offsets(shake : CS::CameraShake3D, frames : Int32, seconds = 1_f32 / 60_f32) : Array(CM::Vec3)
  Array.new(frames) do
    shake.advance(seconds)
    shake.offset
  end
end

describe CS::CameraShake3D do
  it "decays trauma over its recovery and returns to rest" do
    world = shake_world
    camera = shaken_camera(world, CS::CameraShake3D.new(recovery: 1.second, seed: 3))
    world.frame(0.016_f32)
    camera[CS::CameraShake3D].active?.should be_false
    camera.mut(CS::CameraShake3D).add_trauma(1)
    world.frame(0.25_f32)
    shake = camera[CS::CameraShake3D]
    shake.trauma.should be_close(0.75_f32, 1e-4)
    (shake.offset.x.abs + shake.offset.y.abs).should be > 0
    shake.offset.z.should eq(0_f32) # Default amplitudes don't push along the view axis.
    camera[CS::Transform3D].position.should eq(CM::Vec3.new(0_f32, 0_f32, 0_f32))
    world.frame(1_f32)
    shake = camera[CS::CameraShake3D]
    shake.trauma.should eq(0)
    shake.offset.should eq(CM::Vec3.new(0_f32, 0_f32, 0_f32))
    shake.angles.should eq(CM::Vec3.new(0_f32, 0_f32, 0_f32))
    shake.active?.should be_false
  end

  it "is deterministic for a seed, and differs between seeds" do
    a = CS::CameraShake3D.new(trauma: 1, seed: 11)
    b = CS::CameraShake3D.new(trauma: 1, seed: 11)
    c = CS::CameraShake3D.new(trauma: 1, seed: 12)
    a.add_shake(0.5, frequency: 30)
    b.add_shake(0.5, frequency: 30)
    c.add_shake(0.5, frequency: 30)
    first = offsets(a, 20)
    first.should eq(offsets(b, 20))
    first.should_not eq(offsets(c, 20))
  end

  it "moves smoothly and stays within its per-axis amplitudes" do
    shake = CS::CameraShake3D.new(trauma: 1, recovery: 100.seconds, translation: CM::Vec3.new(1_f32, 0.5_f32, 0_f32),
      rotation: CM::Vec3.new(0_f32, 0_f32, 0.1_f32), frequency: 10, seed: 5)
    previous = nil
    300.times do
      shake.advance(1_f32 / 120_f32)
      shake.offset.x.abs.should be <= 1_f32
      shake.offset.y.abs.should be <= 0.5_f32
      shake.offset.z.should eq(0_f32)
      shake.angles.x.should eq(0_f32)
      shake.angles.y.should eq(0_f32)
      shake.angles.z.abs.should be <= 0.1_f32
      if last = previous
        # At 10 Hz and 120 fps the noise moves a small step per frame.
        (shake.offset.x - last).abs.should be < 0.35_f32
      end
      previous = shake.offset.x
    end
  end

  it "stacks shakes additively and drops each when its trauma runs out" do
    base_only = CS::CameraShake3D.new(trauma: 1, recovery: 10.seconds, seed: 2)
    stacked = CS::CameraShake3D.new(trauma: 1, recovery: 10.seconds, seed: 2)
    stacked.add_shake(1, recovery: 200.milliseconds, translation: CM::Vec3.new(2_f32, 2_f32, 2_f32),
      axes: CM::Vec3.new(1_f32, 1_f32, 0.5_f32))
    layer = stacked.layers.first
    layer.translation.should eq(CM::Vec3.new(2_f32, 2_f32, 1_f32))
    layer.rotation.should eq(CM::Vec3.new(0.02_f32, 0.02_f32, 0.02_f32))
    stacked.trauma.should eq(2_f32)
    base_only.advance(0.05_f32)
    stacked.advance(0.05_f32)
    stacked.offset.should_not eq(base_only.offset)
    # Once the extra shake has decayed, only the base layer remains and the
    # offsets match again.
    base_only.advance(0.2_f32)
    stacked.advance(0.2_f32)
    stacked.layers.should be_empty
    stacked.offset.should eq(base_only.offset)
    stacked.angles.should eq(base_only.angles)
  end

  it "validates its parameters" do
    expect_raises(ArgumentError, /recovery/) { CS::CameraShake3D.new(recovery: 0.seconds) }
    expect_raises(ArgumentError, /frequency/) { CS::CameraShake3D.new(frequency: -1) }
    expect_raises(ArgumentError, /exponent/) { CS::CameraShake3D.new(exponent: 0) }
    expect_raises(ArgumentError, /finite/) { CS::CameraShake3D.new(translation: CM::Vec3.new(Float32::NAN, 0_f32, 0_f32)) }
    expect_raises(ArgumentError, /recovery/) { CS::CameraShake3D.new.add_shake(1, recovery: -1.seconds) }
  end

  it "offsets the rendered and picked view in camera space" do
    world = shake_world
    camera = shaken_camera(world, CS::CameraShake3D.new(trauma: 1, recovery: 10.seconds,
      translation: CM::Vec3.new(1_f32, 1_f32, 0_f32), rotation: CM::Vec3.new(0_f32, 0_f32, 0_f32), seed: 9))
    scene = Garnet::Scene.new
    world.frame(0.1_f32)
    shake = camera[CS::CameraShake3D]
    shake.offset.should_not eq(CM::Vec3.new(0_f32, 0_f32, 0_f32))
    scene.camera_world_3d(camera).translation.should eq(shake.offset)
    scene.world_transform_3d(camera).translation.should eq(CM::Vec3.new(0_f32, 0_f32, 0_f32))
    target = Garnet::Graphics::RenderTarget.new(100, 100)
    view = scene.camera_world_3d(camera).inverse_affine_3d? || raise "shaken camera transform is singular"
    expected = CS::Camera3D.perspective(1.0).projection(1_f32) * view
    scene.view_projection_3d(camera, target).should eq(expected)
  end

  it "keeps shaking through a hit-stop while scaled time is frozen" do
    world = shake_world
    camera = shaken_camera(world, CS::CameraShake3D.new(trauma: 1, recovery: 1.second, seed: 4))
    world.time_scale.hit_stop(1.second)
    animated = 0_f32
    world.schedule.add(:update) { |_, seconds| animated += seconds }
    15.times { world.frame(1_f32 / 60_f32) }
    animated.should eq(0_f32)
    camera[CS::CameraShake3D].trauma.should be_close(0.75_f32, 1e-4)
  end

  it "advances 3D particles on scaled time although they update in PrepareRender" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Particles3DPlugin.new)
    emitter = world.spawn(CS::ParticleEmitter3D.new(kind: CS::ParticleEmitter3D::Kind::Smoke, count: 4))
    placements = -> do
      transforms = [] of CM::Mat4
      emitter[CS::Drawables3D].each { |draw| transforms << draw.transform }
      transforms
    end
    world.frame(0.1_f32)
    world.time_scale.scale = 0
    before = placements.call
    3.times { world.frame(0.1_f32) }
    placements.call.should eq(before)
    world.time_scale.scale = 1
    world.frame(0.1_f32)
    placements.call.should_not eq(before)
  end
end
