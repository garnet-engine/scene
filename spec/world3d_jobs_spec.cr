require "spec"
require "../src/garnet-scene"

private alias WS = Garnet::Scene::Components
private alias WV = Garnet::Math::Vec3

# One fixed box footprint, as a collision engine would report a rock.
private class RockObstacles < Garnet::Scene::Obstacles3D
  ROCK = Garnet::Scene::Footprint3D.new(3_f32, 0_f32, 1.5_f32, 1.5_f32)

  def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
               above : Float32? = nil, ignore : Garnet::Entity? = nil) : Bool
    ROCK.overlaps?(x, z, radius)
  end

  def resolve_xz(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
                 above : Float32? = nil, ignore : Garnet::Entity? = nil,
                 iterations : Int32 = 3) : Tuple(Float32, Float32)
    px, pz = ROCK.pushout(x, z, radius)
    {x + px, z + pz}
  end

  def footprints(world : Garnet::World) : Array(Garnet::Scene::Footprint3D)
    [ROCK]
  end

  def signature(world : Garnet::World) : UInt64
    1_u64
  end
end

# A hilly terrain, a box collider and a meadow over both.
private def meadow_world : Garnet::World
  world = Garnet::World.new
  world.add_resource(RockObstacles.new.as(Garnet::Scene::Obstacles3D))
  world.add_resource(Garnet::Scene::CollisionWorld3D.new)
  world.add_plugin(Garnet::Scene::Terrain3DPlugin.new)
  world.add_plugin(Garnet::Scene::Foliage3DPlugin.new)
  heights = (0...(9 * 9)).map { |index| ((index % 9) * 0.25 + (index // 9) * 0.1).to_f32 }
  terrain = Garnet::Entity.new
  terrain << WS::Transform3D.new(position: WV.new(1_f32, 0.5_f32, -2_f32))
  terrain << WS::Terrain3D.new(width: 20_f32, depth: 20_f32, columns: 9, rows: 9, heights: heights)
  world.adopt(terrain)
  world
end

# Runs frames until *done* holds; jobs may finish on worker threads.
private def frames_until(world : Garnet::World, &done : -> Bool) : Nil
  deadline = Time.instant + 10.seconds
  until done.call
    raise "Timed out waiting for background work" if Time.instant > deadline
    world.frame(0.016_f32)
    sleep 1.millisecond
  end
end

describe "3D world snapshots and background preparation" do
  it "samples terrain and colliders from snapshots like the World-based resources" do
    world = meadow_world
    frames_until(world) { !world.resource(Garnet::Scene::TerrainSampler).settling? }
    sampler = world.resource(Garnet::Scene::TerrainSampler)
    collision = world.resource(Garnet::Scene::CollisionWorld3D)
    terrain = sampler.snapshot(world)
    colliders = collision.snapshot(world)
    terrain.patches.size.should eq(1)
    [{0_f32, 0_f32}, {4.5_f32, -6_f32}, {-8_f32, 7_f32}, {40_f32, 0_f32}].each do |(x, z)|
      terrain.sample_height(x, z).should eq(sampler.sample_height(world, x, z))
      terrain.sample_normal(x, z).should eq(sampler.sample_normal(world, x, z))
      colliders.blocked?(x, z, 0.4_f32).should eq(collision.blocked?(world, x, z, 0.4_f32))
    end
    colliders.blocked?(3_f32, 0_f32, 0.1_f32).should be_true
  end

  it "scatters foliage off the World, avoiding colliders, deterministically" do
    world = meadow_world
    frames_until(world) { !world.resource(Garnet::Scene::TerrainSampler).settling? }
    terrain = world.resource(Garnet::Scene::TerrainSampler).snapshot(world)
    colliders = world.resource(Garnet::Scene::CollisionWorld3D).snapshot(world)
    field = WS::FoliageField3D.new(width: 16_f32, depth: 16_f32, count: 400, max_slope: 1_f32)
    first = Garnet::Scene::Foliage3DPlugin.scatter(field, WV.new(1_f32, 0_f32, -2_f32), terrain, colliders)
    again = Garnet::Scene::Foliage3DPlugin.scatter(field, WV.new(1_f32, 0_f32, -2_f32), terrain, colliders)
    first.positions.should eq(again.positions)
    first.indices.size.should eq(first.positions.size // 3 // 4 * 6)
    open = Garnet::Scene::Foliage3DPlugin.scatter(field, WV.new(1_f32, 0_f32, -2_f32), terrain, Garnet::Scene::CollisionSnapshot.new)
    open.positions.size.should be > first.positions.size
  end

  it "keeps a completed empty field on bare rock until its settings change" do
    world = meadow_world
    field = WS::FoliageField3D.new(width: 10_f32, depth: 10_f32, min_y: 80_f32)
    rock = world.spawn(WS::Transform3D.new, field)
    frames_until(world) { !world.resource(Garnet::Scene::TerrainSampler).settling? && world.jobs.idle? }
    world.frame(0.016_f32)
    rock[WS::Drawables3D]?.try(&.size).should eq(0)
    rock << field.copy_with(min_y: 0_f32)
    frames_until(world) { rock[WS::Drawables3D].size > 0 }
  ensure
    world.try &.close
  end

  it "attaches terrain and foliage meshes once their jobs finish" do
    world = meadow_world
    meadow = Garnet::Entity.new
    meadow << WS::Transform3D.new(position: WV.new(1_f32, 0_f32, -2_f32))
    meadow << WS::FoliageField3D.new(width: 16_f32, depth: 16_f32, count: 200, max_slope: 1_f32)
    world.adopt(meadow)
    frames_until(world) { meadow.has_component?(WS::Drawables3D) }
    world.resource(Garnet::Scene::TerrainSampler).settling?.should be_false
    count = 0
    world.query(WS::Terrain3D, WS::Drawables3D) { |_, _, _| count += 1 }
    count.should eq(1)
  end
end
