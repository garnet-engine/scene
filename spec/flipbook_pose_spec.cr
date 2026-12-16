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
