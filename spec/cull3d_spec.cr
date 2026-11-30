require "spec"
require "../src/garnet-scene"

private alias CullM = Garnet::Math
private alias CullG = Garnet::Graphics
private alias CullC = Garnet::Scene::Components

# A grid of mesh entities in front of and behind a perspective camera, with
# opaque and blended materials, model draw lists and nested children, so
# culling, ordering and the opaque/blended split are all exercised.
private def cull_world(count : Int32) : Tuple(Garnet::World, Garnet::Entity, Garnet::Entity)
  world = Garnet::World.new
  root = world.create
  opaque = CullG::Material3D.new
  blended = CullG::Material3D.new(alpha: :blend)
  mesh = CullG::Mesh3D::PLANE
  groups = Array.new(8) do |index|
    group = world.create(root)
    group << CullC::Transform3D.new(position: CullM::Vec3.new((index - 4).to_f32 * 3, 0_f32, 0_f32))
    group
  end
  count.times do |index|
    node = world.create(groups[index % groups.size])
    x = ((index * 7) % 61 - 30).to_f32
    y = ((index * 3) % 41 - 20).to_f32
    z = -((index * 13) % 97).to_f32 + 10_f32
    node << CullC::Transform3D.new(position: CullM::Vec3.new(x, y, z))
    if index % 5 == 0
      node << CullC::Drawables3D.new([CullG::Draw3D.new(mesh, material: blended),
                                      CullG::Draw3D.new(mesh, CullM::Mat4.identity.translate(0_f32, 2_f32, 0_f32), material: opaque)])
    else
      node << CullC::MeshDrawable3D.new(mesh, index % 3 == 0 ? blended : opaque)
    end
  end
  camera = world.create(root)
  camera << CullC::Camera3D.perspective(1.0, 0.1, 60)
  camera << CullC::Transform3D.new(position: CullM::Vec3.new(0_f32, 0_f32, 12_f32))
  {world, root, camera}
end

private def extract(scene, root, camera) : Tuple(Array(CullG::Draw3D), Array(UInt64))
  owners = [] of UInt64
  frame = scene.extract_3d(root, camera, CullG::RenderTarget.new(64, 48)) do |owner, _draw|
    owners << owner.object_id
  end
  {frame.to_a, owners}
end

describe "3D view culling" do
  it "produces the same draws in the same order sequentially and in parallel" do
    world, root, camera = cull_world(3000)
    world.jobs = Garnet::Jobs.new(3)
    scene = Garnet::Scene.new
    scene.parallel_cull_threshold = Int32::MAX
    sequential, sequential_owners = extract(scene, root, camera)

    scene.parallel_cull_threshold = 0
    scene.cull_chunk_size = 37
    3.times do
      parallel, parallel_owners = extract(scene, root, camera)
      parallel.should eq(sequential)
      parallel_owners.should eq(sequential_owners)
    end

    # Culling did reject something, and kept what the bounds test accepts.
    projected = 0
    world.each_entity do |entity|
      projected += 1 if entity[CullC::MeshDrawable3D]? || entity[CullC::Drawables3D]?
    end
    sequential.size.should be > 0
    sequential.size.should be < projected
    sequential_owners.size.should eq(sequential.size)
  ensure
    world.try(&.jobs.close)
  end

  it "culls without allocating per candidate" do
    world, root, camera = cull_world(4000)
    # Look away from every candidate.
    camera << CullC::Transform3D.new(position: CullM::Vec3.new(0_f32, 0_f32, 12_f32),
      rotation: CullM::Quaternion.axis_angle(CullM::Vec3.new(0_f32, 1_f32, 0_f32), ::Math::PI.to_f32))
    scene = Garnet::Scene.new
    target = CullG::RenderTarget.new(64, 48)
    2.times { scene.extract_3d(root, camera, target) }
    before = GC.stats.total_bytes
    frame = scene.extract_3d(root, camera, target)
    allocated = GC.stats.total_bytes - before
    frame.size.should eq(0)
    allocated.should be < 16 * 1024
  end
end
