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

  it "falls back to Collider3D footprints without an obstacles resource" do
    world = Garnet::World.new
    rock = world.spawn(CS::Transform3D.new(position: CV.new(3_f32, 0_f32, 0_f32)),
      CS::Collider3D.box(1_f32, 1_f32, 1_f32))
    collision = Garnet::Scene::CollisionWorld3D.new
    collision.blocked?(world, 3.5_f32, 0_f32, 0.2_f32).should be_true
    collision.blocked?(world, 3.5_f32, 0_f32, 0.2_f32, ignore: rock).should be_false
    collision.resolve_xz(world, CV.new(3.9_f32, 0_f32, 0_f32), 0.2_f32).x.should be_close(4.2_f32, 1e-5_f32)
    before = collision.signature(world)
    rock << CS::Transform3D.new(position: CV.new(6_f32, 0_f32, 0_f32))
    collision.signature(world).should_not eq(before)
  end
end
