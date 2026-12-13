require "spec"
require "../src/garnet-scene"

private alias LensParts = Garnet::Scene::Components
private alias LensGraphics = Garnet::Graphics

private def stream_frame(lens)
  world = Garnet::World.new
  scene = Garnet::Scene.new
  root = world.spawn(LensParts::CascadedShadow3D.new(max_distance: 100, cascades: 3,
    towards_light: Garnet::Math::Vec3.new(0, 1, 0)))
  camera = world.spawn(lens, LensParts::Transform3D.new)
  {3, 88, 860}.each do |depth|
    root << world.spawn(LensParts::MeshDrawable3D.new(LensGraphics::Mesh3D::PLANE),
      LensParts::Transform3D.new(0, 0, -depth))
  end
  scene.extract_3d(root, camera, LensGraphics::RenderTarget.new(800, 600))
ensure
  world.try &.close
end

describe "Cascaded shadows on large maps" do
  it "leaves the camera horizon intact while fitting each slice to the shadow distance" do
    {LensParts::Camera3D.perspective(0.3, 1, 1250), LensParts::Camera3D.orthographic(8, 1, 1250)}.each do |lens|
      frame = stream_frame(lens)
      frame.draws.size.should eq(3)
      shadow = frame.shadow || fail "camera did not create cascades"
      shadow.cascade_splits.last.should be_close(100_f32, 0.01)
      casters = shadow.frames.map { |face| face.draws.map { |draw| -draw.transform[2, 3] } }
      casters.flatten.should_not contain(860_f32)
      # A telephoto view can have disjoint first and last light volumes.
      casters.first.should contain(3_f32)
      casters.last.should contain(88_f32)
      casters.first.should_not contain(88_f32)
    end
  end
end
