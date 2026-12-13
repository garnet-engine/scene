require "spec"
require "../src/garnet-scene"

private alias CS = Garnet::Scene::Components
private alias CV = Garnet::Math::Vec3

# Obstacles made of fixed footprints, recording the heights it was asked about.
private class FootprintObstacles < Garnet::Scene::Obstacles3D
  getter aboves = [] of Float32?
  getter ignored = [] of Garnet::Entity?

  def initialize(@shapes : Array(Garnet::Scene::Footprint3D))
  end

  def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
               above : Float32? = nil, ignore : Garnet::Entity? = nil) : Bool
    @aboves << above
    @ignored << ignore
    @shapes.any?(&.overlaps?(x, z, radius))
  end

  def resolve_xz(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
                 above : Float32? = nil, ignore : Garnet::Entity? = nil,
                 iterations : Int32 = 3) : Tuple(Float32, Float32)
    @aboves << above
    @shapes.each do |shape|
      px, pz = shape.pushout(x, z, radius)
      x += px
      z += pz
    end
    {x, z}
  end

  def footprints(world : Garnet::World) : Array(Garnet::Scene::Footprint3D)
    @shapes.dup
  end

  def signature(world : Garnet::World) : UInt64
    @shapes.hash
  end
end

# Obstacles with a crate whose top is at *top*, as a collision engine with a
# character sweep would report it: walking into the crate's square climbs it
# when the step allows, otherwise stops at its edge.
private class CrateObstacles < Garnet::Scene::Obstacles3D
  getter steps = [] of Float32

  def initialize(@top : Float32)
  end

  def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
               above : Float32? = nil, ignore : Garnet::Entity? = nil) : Bool
    false
  end

  def resolve_xz(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
                 above : Float32? = nil, ignore : Garnet::Entity? = nil,
                 iterations : Int32 = 3) : Tuple(Float32, Float32)
    {x, z}
  end

  def move(world : Garnet::World, feet : Garnet::Math::Vec3, delta : Garnet::Math::Vec3, radius : Float32,
           height : Float32, *, step : Float32, ignore : Garnet::Entity? = nil) : Tuple(Garnet::Math::Vec3, Bool)
    @steps << step
    x = feet.x + delta.x
    return {CV.new(x, feet.y, feet.z), false} if x < 1_f32
    return {CV.new(1_f32 - radius, feet.y, feet.z), false} if @top - feet.y > step
    {CV.new(x, @top, feet.z), true}
  end

  def footprints(world : Garnet::World) : Array(Garnet::Scene::Footprint3D)
    [] of Garnet::Scene::Footprint3D
  end

  def signature(world : Garnet::World) : UInt64
    0_u64
  end
end

describe Garnet::Scene::Footprint3D do
  it "pushes circles out of circles and turned boxes" do
    post = Garnet::Scene::Footprint3D.circle(0_f32, 0_f32, 1_f32)
    px, pz = post.pushout(1.2_f32, 0_f32, 0.5_f32)
    px.should be_close(0.3_f32, 1e-5_f32)
    pz.should eq(0_f32)
    post.overlaps?(2_f32, 0_f32, 0.5_f32).should be_false

    wall = Garnet::Scene::Footprint3D.new(0_f32, 0_f32, 2_f32, 0.5_f32, (::Math::PI / 2).to_f32)
    # Turned a quarter, the wall runs along Z.
    wall.overlaps?(0_f32, 1.8_f32, 0.1_f32).should be_true
    wall.overlaps?(1.8_f32, 0_f32, 0.1_f32).should be_false
  end
end

describe Garnet::Scene::CollisionWorld3D do
  it "asks the World's obstacles, ignoring height unless given a step clearance" do
    world = Garnet::World.new
    obstacles = FootprintObstacles.new([Garnet::Scene::Footprint3D.circle(0_f32, 0_f32, 1_f32)])
    world.add_resource(obstacles.as(Garnet::Scene::Obstacles3D))
    collision = Garnet::Scene::CollisionWorld3D.new
    hero = world.spawn

    collision.blocked?(world, 0.5_f32, 0_f32, 0.4_f32, ignore: hero).should be_true
    obstacles.aboves.last.should be_nil
    obstacles.ignored.last.should be(hero)

    resolved = collision.resolve_xz(world, CV.new(1.2_f32, 2_f32, 0_f32), 0.5_f32)
    resolved.x.should be_close(1.5_f32, 1e-5_f32)
    resolved.y.should eq(2_f32)
    obstacles.aboves.last.should be_nil

    collision.step_clearance = 0.25_f32
    collision.resolve_xz(world, CV.new(1.2_f32, 2_f32, 0_f32), 0.5_f32)
    obstacles.aboves.last.should eq(2.25_f32)

    collision.snapshot(world).blocked?(0.5_f32, 0_f32, 0.1_f32).should be_true
    collision.signature(world).should eq(obstacles.signature(world))
  end

  it "blocks nothing without an obstacles resource" do
    world = Garnet::World.new
    collision = Garnet::Scene::CollisionWorld3D.new
    collision.blocked?(world, 0_f32, 0_f32, 1_f32).should be_false
    collision.resolve_xz(world, CV.new(1_f32, 2_f32, 3_f32), 0.5_f32).should eq(CV.new(1_f32, 2_f32, 3_f32))
    collision.snapshot(world).footprints.should be_empty
    collision.signature(world).should eq(0_u64)
  end
end

describe "Garnet::Scene::CollisionWorld3D#move" do
  it "slides a column and stands on sampled ground without a step clearance" do
    world = Garnet::World.new
    world.add_resource(FootprintObstacles.new([Garnet::Scene::Footprint3D.circle(0_f32, 0_f32, 1_f32)]).as(Garnet::Scene::Obstacles3D))
    world.spawn(CS::WalkSurface3D.new(10_f32, 10_f32, 0.5_f32), CS::Transform3D.new)
    collision = Garnet::Scene::CollisionWorld3D.new
    moved = collision.move(world, CV.new(1.6_f32, 0_f32, 0_f32), CV.new(-0.4_f32, 0_f32, 0_f32), 0.5_f32)
    moved.x.should be_close(1.5_f32, 1e-5_f32)
    moved.y.should eq(0.5_f32)
  end

  it "goes through Obstacles3D#move with the clearance as the step" do
    world = Garnet::World.new
    crate = CrateObstacles.new(0.3_f32)
    world.add_resource(crate.as(Garnet::Scene::Obstacles3D))
    collision = Garnet::Scene::CollisionWorld3D.new
    collision.step_clearance = 0.35_f32
    on_top = collision.move(world, CV.new(0.8_f32, 0_f32, 0_f32), CV.new(0.5_f32, 0_f32, 0_f32), 0.4_f32)
    crate.steps.should eq([0.35_f32])
    on_top.x.should eq(1.3_f32)
    on_top.y.should eq(0.3_f32)

    collision.step_clearance = 0.2_f32
    stopped = collision.move(world, CV.new(0.5_f32, 0_f32, 0_f32), CV.new(0.5_f32, 0_f32, 0_f32), 0.4_f32)
    stopped.x.should be_close(0.6_f32, 1e-5_f32)
    stopped.y.should eq(0_f32)
  end

  it "stands on the higher of the collider below and the sampled ground" do
    world = Garnet::World.new
    world.add_resource(CrateObstacles.new(0.3_f32).as(Garnet::Scene::Obstacles3D))
    deck = world.spawn(CS::WalkSurface3D.new(10_f32, 10_f32, 0.5_f32, step_height: 1_f32), CS::Transform3D.new)
    collision = Garnet::Scene::CollisionWorld3D.new
    collision.step_clearance = 0.35_f32
    collision.move(world, CV.new(0.8_f32, 0.5_f32, 0_f32), CV.new(0.5_f32, 0_f32, 0_f32), 0.4_f32).y.should eq(0.5_f32)
    world.destroy(deck)
    # Off the crate the ground is the fallback height the character had.
    collision.move(world, CV.new(0_f32, 0.3_f32, 0_f32), CV.new(0.1_f32, 0_f32, 0_f32), 0.4_f32).y.should eq(0.3_f32)
  end

  it "lets the default Obstacles3D#move pass colliders below the step" do
    world = Garnet::World.new
    obstacles = FootprintObstacles.new([Garnet::Scene::Footprint3D.circle(0_f32, 0_f32, 1_f32)])
    world.add_resource(obstacles.as(Garnet::Scene::Obstacles3D))
    feet, grounded = obstacles.move(world, CV.new(1.6_f32, 2_f32, 0_f32), CV.new(-0.4_f32, 0_f32, 0_f32), 0.5_f32, 1.8_f32, step: 0.25_f32)
    obstacles.aboves.last.should eq(2.25_f32)
    feet.x.should be_close(1.5_f32, 1e-5_f32)
    grounded.should be_false
  end

  it "includes WalkSurface3D footprints in snapshot and updates signature so foliage avoids decks and floors" do
    world = Garnet::World.new
    collision = Garnet::Scene::CollisionWorld3D.new
    sig_before = collision.signature(world)
    collision.snapshot(world).blocked?(5_f32, 2_f32, 0.2_f32).should be_false

    world.spawn(
      CS::Transform3D.new(5_f32, 0_f32, 2_f32),
      CS::WalkSurface3D.new(width: 6_f32, depth: 4_f32, surface_y: 0.2_f32),
    )

    collision.signature(world).should_not eq(sig_before)
    snap = collision.snapshot(world)
    snap.blocked?(5_f32, 2_f32, 0.2_f32).should be_true
    snap.blocked?(15_f32, 2_f32, 0.2_f32).should be_false
  end
end

describe Garnet::Scene::Components::CharacterController3D do
  it "keeps its height through motion updates" do
    controller = CS::CharacterController3D.new(height: 1.2_f32)
    controller.with_motion(CV.new(1_f32, 0_f32, 0_f32), CV.new(1_f32, 0_f32, 0_f32)).height.should eq(1.2_f32)
    CS::CharacterController3D.new.height.should eq(1.8_f32)
  end
end
