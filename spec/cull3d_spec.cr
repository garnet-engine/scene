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

describe "scene vertex displacement" do
  it "keeps custom vertex draws out of static BVH rejection" do
    world = Garnet::World.new
    owner = world.create
    culler = Garnet::Scene::Culler3D.new
    culler.reset(CullM::Mat4.identity)
    offscreen = CullM::Mat4.identity.translate(100_f32, 0_f32, 0_f32)
    mesh = CullG::Mesh3D::UNIT_BOX
    vertex = CullG::Vertex3D.new(CullG::Shaders::Mesh3D::MESH3D_VERTEX)
    moving = CullG::Draw3D.new(mesh, offscreen, material: CullG::Material3D.new(vertex: vertex))
    culler.add(CullG::Draw3D.new(mesh, offscreen), owner, false)
    culler.add(moving, owner, false)
    culler.cull_bvh(culler.build_bvh)
    culler.visible.should eq([moving])
  end

  it "captures a displaced plane even when its original bounds are offscreen" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    root = world.create
    camera = world.create(root)
    camera << CullC::Camera3D.orthographic(10_f32)
    camera << CullC::Transform3D.new(0_f32, 0_f32, 6_f32)
    vertex = CullG::Vertex3D.new(CullG::Shaders::Mesh3D::MESH3D_VERTEX)
    [CullG::Material3D.new, CullG::Material3D.new(vertex: vertex)].each do |material|
      plane = world.create(root)
      plane << CullC::Transform3D.new(100_f32, 0_f32, 0_f32)
      plane << CullC::Plane2D.new(CullG::RenderTarget.new(8, 8), 1_f32, 1_f32, material)
    end
    frame = scene.extract_3d(root, camera, CullG::RenderTarget.new(32, 32))
    frame.draws.map(&.material.vertex).should eq([vertex])
    frame.draws.first.surface.should_not be_nil
  end

  it "only uses static bounds and static occluders for software depth rejection" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    root = world.create
    root << CullC::OcclusionCulling3D.new(128, 64)
    camera = world.create(root)
    camera << CullC::Camera3D.perspective(1_f32, near: 0.5_f32, far: 100_f32)
    camera << CullC::Transform3D.new(0_f32, 0_f32, 6_f32)
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    mesh = CullG::Mesh3D::UNIT_BOX
    wall = world.create(root)
    wall << CullC::MeshDrawable3D.new(mesh)
    wall << CullC::MaterialRef3D.new("wall")
    wall << CullC::Occluder3D.new
    wall << CullC::Transform3D.new(position: CullM::Vec3.new(0_f32, 0_f32, 2_f32),
      scale: CullM::Vec3.new(8_f32, 8_f32, 0.5_f32))
    vertex = CullG::Vertex3D.new(CullG::Shaders::Mesh3D::MESH3D_VERTEX)
    moving = CullG::Material3D.new(vertex: vertex)
    hidden, opaque, blended = [CullG::Material3D.new, moving, CullG::Material3D.new(vertex: vertex, alpha: :blend)].map do |material|
      node = world.create(root)
      node << CullC::Transform3D.new(0_f32, 0_f32, -4_f32)
      node << CullC::MeshDrawable3D.new(mesh, material)
      node
    end
    extract(scene, root, camera)[1].should eq([wall, opaque, blended].map(&.object_id))
    library["wall"] = moving
    extract(scene, root, camera)[1].should eq([wall, hidden, opaque, blended].map(&.object_id))
    wall << CullC::Occluder3D.new(mesh)
    extract(scene, root, camera)[1].should eq([wall, opaque, blended].map(&.object_id))
  end
end
