require "spec"
require "../src/garnet-scene"

it "composes generated placement before authored transforms and hides entire subtrees" do
  entity = Garnet::Entity.new
  entity << Garnet::Scene::Components::Placement.new(10_f32, 20_f32)
  entity << Garnet::Scene::Components::Transform.new(x: 3_f32, scale_x: 2_f32)
  entity << Garnet::Graphics::Components::Picture.new(Garnet::Graphics::Drawing.new([] of Garnet::Graphics::DrawingOp))
  drawing = Garnet::Scene.new.extract(entity)
  drawing[0].as(Garnet::Graphics::PictureOp).transform.transform(1_f32, 0_f32).should eq({15_f32, 20_f32})
  entity << Garnet::Scene::Components::Visibility.new(false)
  Garnet::Scene.new.extract(entity).empty?.should be_true
end
