require "spec"
require "../src/garnet-scene"

private alias TS = Garnet::Scene::Components
private alias TM = Garnet::Math

private def close_matrix(actual : TM::Mat4, expected : TM::Mat4)
  4.times { |row| 4.times { |column| actual[row, column].should be_close(expected[row, column], 1e-4_f32) } }
end

describe "Scene transform propagation" do
  it "maintains GlobalTransform for a hierarchy and recomputes only dirty subtrees" do
    world = Garnet::World.new
    root = world.spawn(TS::Transform.new(x: 10, y: 5))
    child = world.spawn(TS::Transform.new(x: 3, angle: 0.5), parent: root)
    leaf = world.spawn(TS::Placement.new(1, 2), parent: child)
    other = world.spawn(TS::Transform.new(x: 100))
    scene = Garnet::Scene.new
    Garnet::Scene::Transforms.propagate(world)

    close_matrix(leaf[TS::GlobalTransform].matrix, scene.world_transform(leaf))
    leaf[TS::GlobalTransform].x.should be_close(10 + 3 + Math.cos(0.5) - 2 * Math.sin(0.5), 1e-4)
    other_revision = world.revision?(other, TS::GlobalTransform)
    leaf_revision = world.revision?(leaf, TS::GlobalTransform)

    child.mut(TS::Transform).x = 13
    Garnet::Scene::Transforms.propagate(world)
    world.revision?(other, TS::GlobalTransform).should eq(other_revision)
    world.revision?(leaf, TS::GlobalTransform).should_not eq(leaf_revision)
    leaf[TS::GlobalTransform].x.should be_close(23 + Math.cos(0.5) - 2 * Math.sin(0.5), 1e-4)

    # A pass with no changes rewrites nothing.
    revision = world.revision
    Garnet::Scene::Transforms.propagate(world)
    world.revision.should eq(revision)
  end

  it "recomputes after reparenting and after a local component is removed" do
    world = Garnet::World.new
    a = world.spawn(TS::Transform.new(x: 10))
    b = world.spawn(TS::Transform.new(x: 50))
    child = world.spawn(TS::Transform.new(x: 1), parent: a)
    Garnet::Scene::Transforms.propagate(world)
    child[TS::GlobalTransform].x.should eq(11)

    world.reparent(child, b)
    Garnet::Scene::Transforms.propagate(world)
    child[TS::GlobalTransform].x.should eq(51)

    child.delete(TS::Transform)
    Garnet::Scene::Transforms.propagate(world)
    child[TS::GlobalTransform].x.should eq(50)

    world.reparent(child, nil)
    Garnet::Scene::Transforms.propagate(world)
    child[TS::GlobalTransform].x.should eq(0)
  end

  it "uses the cache in world_transform only while it is current" do
    world = Garnet::World.new
    parent = world.spawn(TS::Transform.new(x: 4))
    child = world.spawn(TS::Transform.new(y: 2), parent: parent)
    scene = Garnet::Scene.new
    Garnet::Scene::Transforms.propagate(world)
    Garnet::Scene::Transforms.cached?(child).should_not be_nil
    scene.world_position(child).should eq({4_f32, 2_f32})

    parent.mut(TS::Transform).x = 9
    Garnet::Scene::Transforms.cached?(child).should be_nil
    scene.world_position(child).should eq({9_f32, 2_f32})
    Garnet::Scene::Transforms.propagate(world)
    Garnet::Scene::Transforms.cached?(child).should_not be_nil
    scene.world_position(child).should eq({9_f32, 2_f32})
  end

  it "maintains GlobalTransform3D for 3D subtrees, including planar children" do
    world = Garnet::World.new
    root = world.spawn(TS::Transform3D.new(1, 2, 3))
    child = world.spawn(TS::Transform.new(x: 2, y: 1), parent: root)
    flat = world.spawn(TS::Transform.new(x: 7))
    scene = Garnet::Scene.new
    Garnet::Scene::Transforms.propagate(world)
    flat[TS::GlobalTransform3D]?.should be_nil
    child[TS::GlobalTransform3D].position.x.should eq(3)
    child[TS::GlobalTransform3D].position.y.should eq(1) # 2D Y-down flips into 3D Y-up
    scene.world_position_3d(child).should eq(child[TS::GlobalTransform3D].position)

    root.mut(TS::Transform3D).position = TM::Vec3.new(0, 0, 0)
    Garnet::Scene::Transforms.cached_3d?(child).should be_nil
    scene.world_position_3d(child).x.should eq(2)
    Garnet::Scene::Transforms.propagate(world)
    child[TS::GlobalTransform3D].position.x.should eq(2)
  end

  it "runs as a named PostUpdate system through TransformPlugin" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::TransformPlugin.new)
    entity = world.spawn(TS::Transform.new(x: 1))
    world.schedule.systems.map(&.name).should contain("scene.transforms")
    world.frame(0.016_f32)
    world.frame(0.016_f32)
    entity[TS::GlobalTransform].x.should eq(1)
    entity.mut(TS::Transform).x = 5
    world.frame(0.016_f32)
    entity[TS::GlobalTransform].x.should eq(5)
  end

  it "accepts any Number in hot 2D component constructors" do
    TS::Transform.new(x: 1, y: 2.5, angle: 0).x.should eq(1_f32)
    TS::Transform.new(x: 1, scale: 3).scale_y.should eq(3_f32)
    TS::Placement.new(1, 2).y.should eq(2_f32)
    TS::Z.new(4).z.should eq(4_f32)
  end
end

describe "Scene::Transforms incremental propagation" do
  it "matches a from-scratch composition after random value edits, events and structural changes" do
    world = Garnet::World.new
    random = Random.new(7)
    nodes = [] of Garnet::Entity
    root = world.spawn(Garnet::Scene::Components::Transform.new(x: 5))
    nodes << root
    60.times do
      parent = nodes.sample(random)
      nodes << world.spawn(Garnet::Scene::Components::Transform.new(x: random.rand(10), angle: random.rand(1.0)), parent: parent)
    end
    expected = ->(entity : Garnet::Entity) do
      matrix = Garnet::Math::Mat4.identity
      node = entity.as(Garnet::Entity?)
      while current = node
        if local = Garnet::Scene.local_frame_2d(current)
          matrix = local * matrix
        end
        node = current.parent
      end
      matrix
    end
    Garnet::Scene::Transforms.propagate(world)
    40.times do |round|
      3.times do
        target = nodes.sample(random)
        target.mut(Garnet::Scene::Components::Transform).x = random.rand(20)
      end
      world.emit(round)
      if round % 10 == 9
        child = nodes[1 + random.rand(nodes.size - 1)]
        world.reparent(child, nil) unless child.parent.nil?
      end
      Garnet::Scene::Transforms.propagate(world)
      nodes.each do |node|
        global = node[Garnet::Scene::Components::GlobalTransform].matrix
        want = expected.call(node)
        4.times { |r| 4.times { |c| global[r, c].should be_close(want[r, c], 1e-3) } }
      end
    end
  end
end

describe "Garnet::Scene::Components::Transform vectors" do
  it "builds from and exposes Vec2 values" do
    transform = Garnet::Scene::Components::Transform.new(Garnet::Math::Vec2.new(3, 4), scale: 2)
    transform.position.should eq(Garnet::Math::Vec2.new(3, 4))
    transform.scale.should eq(Garnet::Math::Vec2.new(2, 2))
    transform.translated(Garnet::Math::Vec2.new(1, 1)).position.should eq(Garnet::Math::Vec2.new(4, 5))
  end

  it "turns +X toward a target" do
    transform = Garnet::Scene::Components::Transform.new(0, 0).look_at(Garnet::Math::Vec2.new(0, 5))
    transform.angle.should be_close(Math::PI / 2, 1e-6)
    transform.matrix.transform_point(Garnet::Math::Vec2.new(1, 0)).y.should be_close(1_f32, 1e-5)
  end
end
