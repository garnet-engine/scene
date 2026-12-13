require "spec"
require "../src/garnet-scene"

private alias SM = Garnet::Scene::Components
private alias SG = Garnet::Graphics

private def wait_for_draws(world, entity)
  deadline = Time.instant + 4.seconds
  until entity.has_component?(SM::Drawables3D)
    world.frame(1_f32 / 60)
    raise "Model never arrived" if Time.instant > deadline
    sleep 1.millisecond
  end
end

describe Garnet::Scene::Model3DLoaderPlugin do
  it "shares a streamed model until the last live user leaves and fetches it again on return" do
    world = Garnet::World.new
    loads = Atomic(Int32).new(0)
    loader = ->(_id : String) : Array(SG::Draw3D)? {
      loads.add(1)
      [SG::Draw3D.new(SG::Mesh3D::UNIT_BOX)]
    }
    world.add_plugin(Garnet::Scene::Model3DLoaderPlugin.new(loader, auto_lod: false))
    a = world.spawn(SM::Model3D.new("palm.glb"))
    b = world.spawn(SM::Model3D.new("palm.glb", scale: 2_f32))
    wait_for_draws(world, a)
    wait_for_draws(world, b)
    world.destroy(a)
    world.frame(1_f32 / 60)
    c = world.spawn(SM::Model3D.new("palm.glb"))
    wait_for_draws(world, c)
    loads.get.should eq(1)
    world.destroy(b)
    world.destroy(c)
    world.frame(1_f32 / 60)
    d = world.spawn(SM::Model3D.new("palm.glb"))
    wait_for_draws(world, d)
    loads.get.should eq(2)
  ensure
    world.try &.close
  end
end
