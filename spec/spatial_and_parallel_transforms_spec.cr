require "spec"
require "../src/garnet-scene"

describe "Level-sorted parallel transform propagation" do
  it "propagates multi-level 2D and 3D hierarchies accurately in parallel" do
    world = Garnet::World.new
    world.jobs = Garnet::Jobs.new(4)

    roots = Array(Garnet::Entity).new(32) do |i|
      world.spawn(Garnet::Scene::Components::Transform.new(x: i.to_f32 * 10_f32, y: 0_f32))
    end
    children = roots.map do |root|
      world.spawn(Garnet::Scene::Components::Transform.new(x: 2_f32, y: 3_f32), parent: root)
    end
    grandchildren = children.map do |child|
      world.spawn(Garnet::Scene::Components::Transform.new(x: 1_f32, y: 1_f32), parent: child)
    end

    roots_3d = Array(Garnet::Entity).new(16) do |i|
      world.spawn(Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(i.to_f32 * 10_f32, 0_f32, 0_f32)))
    end
    children_3d = roots_3d.map do |root|
      world.spawn(Garnet::Scene::Components::Transform3D.new(position: Garnet::Math::Vec3.new(2_f32, 3_f32, 4_f32)), parent: root)
    end

    # First pass allocates GlobalTransform / GlobalTransform3D slots
    Garnet::Scene::Transforms.propagate(world, parallel_threshold: 8)
    levels = Garnet::Scene::Transforms.levels(world)
    levels.size.should eq(3)
    levels[0].size.should eq(48)
    levels[1].size.should eq(48)
    levels[2].size.should eq(32)

    # Move every root without structural changes -> triggers level-sorted parallel path
    roots.each_with_index do |root, i|
      root.mut(Garnet::Scene::Components::Transform).x = i.to_f32 * 10_f32 + 5_f32
    end
    roots_3d.each_with_index do |root, i|
      root.mut(Garnet::Scene::Components::Transform3D).position = Garnet::Math::Vec3.new(i.to_f32 * 10_f32 + 5_f32, 0_f32, 0_f32)
    end

    Garnet::Scene::Transforms.propagate(world, parallel_threshold: 8)

    grandchildren.each_with_index do |grandchild, i|
      expected_x = i.to_f32 * 10_f32 + 8_f32
      g2 = grandchild[Garnet::Scene::Components::GlobalTransform]
      g2.x.should be_close(expected_x, 0.001_f32)
      g2.y.should be_close(4_f32, 0.001_f32)
    end

    children_3d.each_with_index do |child, i|
      expected_x = i.to_f32 * 10_f32 + 7_f32
      g3 = child[Garnet::Scene::Components::GlobalTransform3D]
      g3.position.x.should be_close(expected_x, 0.001_f32)
      g3.position.y.should be_close(3_f32, 0.001_f32)
      g3.position.z.should be_close(4_f32, 0.001_f32)
    end
  end
end

describe Garnet::Scene::SpatialHash2D do
  it "supports insert, update, remove, AABB, radius, nearest, and concurrent reads" do
    grid = Garnet::Scene::SpatialHash2D(Int32).new(cell_size: 16_f32)
    grid.insert(1, 0_f32, 0_f32, 10_f32, 10_f32)
    grid.insert(2, 20_f32, 20_f32, 30_f32, 30_f32)
    grid.insert_point(3, 100_f32, 100_f32, 2_f32)
    grid.size.should eq(3)

    grid.query_aabb(-1_f32, -1_f32, 22_f32, 22_f32).sort.should eq([1, 2])
    grid.query_radius(5_f32, 5_f32, 10_f32).should eq([1])

    nearest = grid.nearest(18_f32, 18_f32, 20_f32)
    nearest.should_not be_nil
    nearest.try(&.[0]).should eq(2)

    # Update item 3 to overlap origin
    grid.insert_point(3, 1_f32, 1_f32, 1_f32)
    grid.query_aabb(0_f32, 0_f32, 5_f32, 5_f32).sort.should eq([1, 3])

    grid.remove(1).should be_true
    grid.remove(1).should be_false
    grid.size.should eq(2)

    # Concurrent read-only queries across fibers
    hits = Atomic(Int32).new(0)
    Garnet::FiberGroup.run do |group|
      4.times do
        group.spawn do
          20.times do
            found = grid.query_aabb(0_f32, 0_f32, 35_f32, 35_f32)
            hits.add(found.size, :relaxed)
          end
        end
      end
    end
    hits.get.should eq(4 * 20 * 2)
  end
end

describe Garnet::Scene::Bvh3D do
  it "answers AABB, sphere, raycast, and concurrent lock-free queries accurately" do
    entries = Array(Garnet::Scene::Bvh3D::Entry(Int32)).new(64) do |i|
      x = i.to_f32 * 4_f32
      Garnet::Scene::Bvh3D::Entry(Int32).new(
        i,
        Garnet::Math::Vec3.new(x - 1_f32, -1_f32, -1_f32),
        Garnet::Math::Vec3.new(x + 1_f32, 1_f32, 1_f32)
      )
    end

    bvh = Garnet::Scene::Bvh3D(Int32).build(entries)
    bvh.size.should eq(64)

    bounds_hits = bvh.query_bounds(
      Garnet::Math::Vec3.new(7_f32, -0.5_f32, -0.5_f32),
      Garnet::Math::Vec3.new(17_f32, 0.5_f32, 0.5_f32)
    ).sort
    bounds_hits.should eq([2, 3, 4])

    sphere_hits = bvh.query_sphere(Garnet::Math::Vec3.new(12_f32, 0_f32, 0_f32), 3.5_f32).sort
    sphere_hits.should eq([2, 3, 4])

    hit = bvh.raycast(Garnet::Math::Vec3.new(-5_f32, 0_f32, 0_f32), Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))
    hit.should_not be_nil
    if hit
      hit.item.should eq(0)
      hit.distance.should be_close(4_f32, 0.001_f32)
    end

    all_hits = bvh.raycast_all(
      Garnet::Math::Vec3.new(-5_f32, 0_f32, 0_f32),
      Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32),
      max_distance: 15_f32
    )
    all_hits.map(&.item).should eq([0, 1, 2])

    bvh.raycast(Garnet::Math::Vec3.new(0_f32, 10_f32, 0_f32), Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32)).should be_nil

    # Publish via SnapshotCell and raycast concurrently from multiple fibers
    cell = Garnet::SnapshotCell(Garnet::Scene::Bvh3D(Int32)).new(bvh)
    matched = Atomic(Int32).new(0)
    Garnet::FiberGroup.run do |group|
      4.times do
        group.spawn do
          25.times do
            snap = cell.load
            res = snap.raycast(Garnet::Math::Vec3.new(-5_f32, 0_f32, 0_f32), Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))
            matched.add(1, :relaxed) if res && res.item == 0
          end
        end
      end
    end
    matched.get.should eq(100)
  end
end
