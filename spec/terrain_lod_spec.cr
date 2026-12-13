require "spec"
require "../src/garnet-scene"

private alias Tile = Garnet::Scene::Components::Terrain3D

private def border(mesh : Garnet::Graphics::Mesh3D)
  vertices = mesh.positions.to_a.each_slice(3).to_a
  vertices.select { |v| v[0].abs == 16_f32 || v[2].abs == 12_f32 }.sort!
end

describe Tile do
  it "retains every outer edge vertex across different mesh steps without changing collision heights" do
    terrain = Tile.new(width: 32_f32, depth: 24_f32, columns: 33, rows: 25,
      heights: Array.new(33 * 25) { |i| (i * 13 % 23).to_f32 * 0.25_f32 })
    full = terrain.build_mesh
    full.vertex_count.should eq(825)
    {2, 4, 7, 16, 64}.each do |step|
      coarse = terrain.copy_with(mesh_step: step)
      coarse.sample_local_height(8.3_f32, 3.2_f32).should eq(terrain.sample_local_height(8.3_f32, 3.2_f32))
      mesh = coarse.build_mesh
      border(mesh).should eq(border(full))
      mesh.vertex_count.should be < full.vertex_count // 2
      mesh.indices.size.should be < full.indices.size // 2
      # Every triangle faces up, and the projected area covers the tile once.
      vertices = mesh.positions.to_a.each_slice(3).to_a
      area = 0_f32
      mesh.indices.to_a.each_slice(3) do |indices|
        a, b, c = indices.map { |i| vertices[i] }
        twice = (b[2] - a[2]) * (c[0] - a[0]) - (b[0] - a[0]) * (c[2] - a[2])
        twice.should be > 0_f32
        area += twice * 0.5_f32
      end
      area.should be_close(768_f32, 0.001_f32)
    end
  end

  it "rejects a nonpositive mesh step" do
    expect_raises(ArgumentError, /mesh_step/) { Tile.new(mesh_step: 0) }
  end
end
