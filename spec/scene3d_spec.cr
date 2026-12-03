require "spec"
require "../src/garnet-scene"

alias Scene3DM = Garnet::Math
alias Scene3DG = Garnet::Graphics
alias Scene3DC = Garnet::Scene::Components

describe "3D scene extraction" do
  it "keeps world placement when reparenting a mixed 2D and 3D entity" do
    world = Garnet::World.new
    first = world.create
    second = world.create
    node = world.create(first)
    first << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 4_f32))
    second << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, -4_f32))
    node << Scene3DC::Transform.new(x: 2_f32, y: 3_f32)
    scene = Garnet::Scene.new
    before = scene.world_transform_3d(node)
    scene.reparent_keep_world_3d(node, second)
    node.parent.should eq(second)
    scene.world_transform_3d(node).should eq(before)
    node[Scene3DC::Transform].y.should eq(3)
  end

  it "batches adjacent opaque instances while keeping blended draw order" do
    mesh = Scene3DG::Mesh3D::PLANE
    material = Scene3DG::Material3D.new
    blend = Scene3DG::Material3D.new(alpha: :blend)
    opaque = Scene3DG::Draw3D.new(mesh, material: material)
    transparent = Scene3DG::Draw3D.new(mesh, material: blend)
    groups = Scene3DG::DrawBatch3D.collect([opaque, opaque, transparent, transparent, opaque])
    groups.map(&.transforms.size).should eq([2, 1, 1, 1])
  end

  it "extracts a 2D subtree to a plane while keeping its 3D descendant in the same view" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.create
    stage = world.create(root)
    marker = world.create(stage)
    model = world.create(marker)
    stage << Scene3DC::Plane2D.new(Scene3DG::RenderTarget.new(16, 8), 4_f32, 2_f32)
    stage << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(-1_f32, 1_f32, 0_f32))
    marker << Scene3DC::Transform.new(x: 2_f32, y: 3_f32)
    marker << Scene3DG::Components::Sprite.new(Scene3DG::TextureRegion.new(Scene3DG::Drawing.white), width: 4_f32, height: 4_f32)
    model << Scene3DC::MeshDrawable3D.new(Scene3DG::Mesh3D::PLANE)
    camera = world.create(root)
    camera << Scene3DC::Camera3D.orthographic(10_f32)
    camera << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))

    frame = scene.extract_3d(root, camera, Scene3DG::RenderTarget.new(40, 40))
    frame.size.should eq(2)
    frame[0].surface.should be_nil
    frame[0].transform.transform(0_f32, 0_f32, 0_f32).should eq({1_f32, -2_f32, 0_f32, 1_f32})
    captured = frame[1].surface.not_nil!
    captured.target.height.should eq(8)
    captured.drawing.size.should eq(1)
    frame[1].transform.transform(1_f32, -1_f32, 0_f32).should eq({3_f32, -1_f32, 0_f32, 1_f32})
  end

  it "embeds a 3D view in a 2D drawing and rejects a dependency that samples itself" do
    world = Garnet::World.new
    root = world.create
    panel = world.create(root)
    camera = world.create(root)
    camera << Scene3DC::Camera3D.orthographic(10_f32)
    camera << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
    target = Scene3DG::RenderTarget.new(40, 40)
    panel << Scene3DC::View3D.new(root, camera, target)
    scene = Garnet::Scene.new
    output = scene.extract(root)
    output[0].as(Scene3DG::View3DOp).frame.target.should eq(target)
    panel << Scene3DC::Plane2D.new(target, 2_f32, 2_f32)
    expect_raises(ArgumentError, /cycle/) { scene.extract(root) }
  end

  it "projects an orthographic camera, preserves nested transforms, and culls offscreen meshes" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    root = world.create
    group = world.create(root)
    actor = world.create(group)
    camera = world.create(root)
    hidden = world.create(root)
    outside = world.create(root)
    mesh = Scene3DG::Mesh3D.new(Scene3DG::Stream(Float32).new([-1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 1_f32, 0_f32]),
      Scene3DG::Stream(UInt32).new([0_u32, 1_u32, 2_u32]))
    group << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(1_f32, 0_f32, 0_f32))
    actor << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(2_f32, 0_f32, 0_f32))
    actor << Scene3DC::MeshDrawable3D.new(mesh)
    camera << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << Scene3DC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    hidden << Scene3DC::Visibility.new(false)
    hidden << Scene3DC::MeshDrawable3D.new(mesh)
    outside << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(100_f32, 0_f32, 0_f32))
    outside << Scene3DC::MeshDrawable3D.new(mesh)

    frame = scene.extract_3d(root, camera, Scene3DG::RenderTarget.new(80, 80))
    frame.draws.size.should eq(1)
    frame.draws.first.transform.transform(0_f32, 0_f32, 0_f32).should eq({3_f32, 0_f32, 0_f32, 1_f32})
    frame.view_projection.transform(0_f32, 0_f32, 5_f32)[2].should be_close(0_f32, 1e-6)
    frame.view_projection.transform(0_f32, 0_f32, -6_f32)[2].should be_close(1_f32, 1e-6)
  end
end

it "culls an offscreen skinned mesh while retaining one moved in from beyond its bind bounds" do
  world = Garnet::World.new
  root = world.create
  camera = world.create(root)
  camera << Scene3DC::Camera3D.orthographic(10_f32)
  camera << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
  mesh = Scene3DG::Mesh3D::PLANE
  joints = Scene3DG::SkinBinding3D.new(Array(UInt32).new(16, 0_u32), [1_f32, 0_f32, 0_f32, 0_f32] * 4)
  model = world.create(root)
  identity = Scene3DM::Mat4.identity
  visible = Scene3DG::Draw3D.new(mesh, identity.translate(30_f32, 0_f32, 0_f32),
    material: Scene3DG::Material3D.new, skin: Scene3DG::SkinPose3D.new(joints, [identity.translate(-30_f32, 0_f32, 0_f32)]))
  outside = Scene3DG::Draw3D.new(mesh, identity,
    material: Scene3DG::Material3D.new, skin: Scene3DG::SkinPose3D.new(joints, [identity.translate(30_f32, 0_f32, 0_f32)]))
  model << Scene3DC::Drawables3D.new([visible, outside])
  draws = Garnet::Scene.new.extract_3d(root, camera, Scene3DG::RenderTarget.new(40, 40))
  draws.size.should eq(1)
  draws.first.transform.should eq(visible.transform)
end

it "extracts several shadow cameras into explicit per-light bindings" do
  world = Garnet::World.new
  root = world.create
  camera = world.create(root)
  camera << Scene3DC::Camera3D.orthographic(10_f32)
  camera << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
  light = Scene3DG::Light3D.directional(Scene3DM::Vec3.new(0_f32, 0_f32, 1_f32))
  root << Scene3DC::Environment3D.new(Scene3DG::Environment3D.new(lights: [light, light]))
  view = Scene3DC::ShadowView3D.new(camera, Scene3DG::RenderTarget.new(32, 32))
  root << Scene3DC::Shadows3D.new([
    Scene3DC::ShadowCaster3D.new(0, view), Scene3DC::ShadowCaster3D.new(1, view),
  ])
  frame = Garnet::Scene.new.extract_3d(root, camera, Scene3DG::RenderTarget.new(40, 40))
  frame.shadows.map(&.light_index).should eq([0, 1])
end

it "applies PostProcess3D per-camera so editor and render-to-texture cameras stay unshaded" do
  world = Garnet::World.new
  scene = Garnet::Scene.new
  root = world.create
  mesh_node = world.create(root)
  mesh_node << Scene3DC::MeshDrawable3D.new(Scene3DG::Mesh3D::PLANE)

  main_cam = world.create(root)
  main_cam << Scene3DC::Camera3D.perspective(1_f32)
  main_cam << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
  main_cam << Scene3DC::PostProcess3D.new(
    bloom: Scene3DG::Bloom.new(intensity: 0.5_f32),
    depth_of_field: Scene3DC::DepthOfFieldConfig.new(focus_distance: 10_f32),
  )

  rtt_cam = world.create(root)
  rtt_cam << Scene3DC::Camera3D.perspective(1_f32)
  rtt_cam << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 4_f32, 6_f32))

  target = Scene3DG::RenderTarget.new(64, 64)
  rect = Scene3DM::Rect.new(0_f32, 0_f32, 64_f32, 64_f32)

  main_frame : Scene3DG::Frame3D? = nil
  main_drawing = Scene3DG::Drawing.record { |c| main_frame = scene.draw_3d(c, root, main_cam, target, rect) }
  main_frame.not_nil!.target.format.hdr?.should be_true
  main_drawing.any?(&.is_a?(Scene3DG::EffectsOp)).should be_true

  rtt_frame : Scene3DG::Frame3D? = nil
  rtt_drawing = Scene3DG::Drawing.record { |c| rtt_frame = scene.draw_3d(c, root, rtt_cam, target, rect) }
  rtt_frame.not_nil!.target.format.hdr?.should be_false
  rtt_drawing.any?(&.is_a?(Scene3DG::EffectsOp)).should be_false
end

it "renders a debug view raw into the target, skipping the PostProcess3D stack" do
  world = Garnet::World.new
  scene = Garnet::Scene.new
  root = world.create
  mesh_node = world.create(root)
  mesh_node << Scene3DC::MeshDrawable3D.new(Scene3DG::Mesh3D::PLANE)
  cam = world.create(root)
  cam << Scene3DC::Camera3D.perspective(1_f32)
  cam << Scene3DC::Transform3D.new(position: Scene3DM::Vec3.new(0_f32, 0_f32, 6_f32))
  sky = Scene3DG::Texture.new(Scene3DG::Image.new(1, 1, Bytes.new(4, 255_u8)))
  cam << Scene3DC::PostProcess3D.new(
    bloom: Scene3DG::Bloom.new(intensity: 0.5_f32),
    tone_map: Scene3DG::ToneMap.new,
    skybox: sky,
  )
  target = Scene3DG::RenderTarget.new(64, 64)
  rect = Scene3DM::Rect.new(0_f32, 0_f32, 64_f32, 64_f32)

  frames = [] of Scene3DG::Frame3D
  drawing = Scene3DG::Drawing.record do |c|
    frames << scene.draw_3d(c, root, cam, target, rect, debug_view: Scene3DG::DebugView3D::Normals)
  end
  frame = frames.first
  frame.debug_view.should eq(Scene3DG::DebugView3D::Normals)
  frame.target.should eq(target)
  frame.target.format.hdr?.should be_false
  drawing.any?(&.is_a?(Scene3DG::EffectsOp)).should be_false
  drawing.size.should eq(1)

  lit = [] of Scene3DG::Frame3D
  lit_drawing = Scene3DG::Drawing.record { |c| lit << scene.draw_3d(c, root, cam, target, rect) }
  lit.first.debug_view.lit?.should be_true
  lit.first.target.format.hdr?.should be_true
  lit_drawing.any?(&.is_a?(Scene3DG::EffectsOp)).should be_true
  Scene3DG::Drawing.record { |c| lit << scene.draw_3d(c, root, cam, target, rect, debug_view: :wireframe) }
  lit.last.debug_view.wireframe?.should be_true
end
