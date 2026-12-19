require "spec"
require "../src/garnet-scene"

private alias SpriteParts = Garnet::Scene::Components

private def sprite_mesh(entity)
  entity[SpriteParts::Drawables3D].each { |draw| return draw.mesh }
  fail "Missing sprite"
end

describe Garnet::Scene::Flipbook3DPlugin do
  it "renders externally scrubbed paused frames and reuses unchanged geometry" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Flipbook3DPlugin.new)
    sprite = SpriteParts::Flipbook3D.new(playing: false, width: 2_f32, height: 4_f32, pivot_x: 0.25_f32, pivot_y: 0.5_f32)
    entity = world.spawn(sprite)
    world.frame(0.1_f32)
    sprite_mesh(entity).positions[0].should eq(-0.5_f32)
    sprite_mesh(entity).positions[1].should eq(-2_f32)
    entity << sprite.with_playback(frame: 1, flip_x: true)
    world.frame(0.1_f32)
    mesh = sprite_mesh(entity)
    (mesh.uvs || fail "Missing UVs")[0].should eq(0.5_f32)
    mesh.positions[0].should eq(-0.5_f32)
    world.frame(0.1_f32)
    sprite_mesh(entity).positions.should be(mesh.positions)
  end
end

describe SpriteParts::Flipbook3D do
  it "preserves packed regions through playback and mirrors inside the region" do
    sprite = SpriteParts::Flipbook3D.new(crop_x: 0.125_f32, crop_y: 0.25_f32, crop_width: 0.5_f32, crop_height: 0.25_f32)
    sprite.uv_bounds.should eq({0.125, 0.25, 0.625, 0.5})
    sprite.with_playback(flip_x: true).uv_bounds.should eq({0.625, 0.25, 0.125, 0.5})
    sprite.visual_key.should_not eq(SpriteParts::Flipbook3D.new.visual_key)
  end
end

describe Garnet::Scene do
  it "projects sprite sockets in the rendered camera plane while preserving scale" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    actor = world.spawn(SpriteParts::Transform3D.new(1, 2, 3, scale: 2), SpriteParts::Billboard3D.new(false))
    camera = world.spawn(SpriteParts::Transform3D.look_at(Garnet::Math::Vec3.new(3, 2, 4), Garnet::Math::Vec3.new), SpriteParts::Camera3D.perspective(1))
    matrix = scene.drawable_transform_3d(actor, camera)
    matrix.translation.should eq(Garnet::Math::Vec3.new(1, 2, 3))
    view = scene.camera_world_3d(camera).inverse_affine_3d? || fail "camera"
    right = Garnet::Math::Vec3.new(1, 0, 0)
    ((view * matrix).transform_direction(right) - right * 2_f32).length.should be < 0.0001_f32
    scene.drawable_transform_3d(actor, nil).should eq(scene.world_transform_3d(actor))
  ensure
    world.try &.close
  end
end
