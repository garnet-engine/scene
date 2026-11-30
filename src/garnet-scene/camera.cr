class Garnet::Scene
  struct Camera
    getter width : Float32, height : Float32
    getter x : Float32, y : Float32, zoom : Float32, angle : Float32
    getter viewport_x : Float32, viewport_y : Float32
    getter? pixel_aligned : Bool

    def initialize(@width, @height, @x = 0_f32, @y = 0_f32, @zoom = 1_f32, @angle = 0_f32,
                   @viewport_x = 0_f32, @viewport_y = 0_f32, *, @pixel_aligned = false)
      unless {@width, @height, @x, @y, @zoom, @angle, @viewport_x, @viewport_y}.all?(&.finite?) &&
             @width > 0 && @height > 0 && @zoom > 0
        raise ArgumentError.new("Camera requires a finite pose, positive viewport and positive zoom")
      end
      if pixel_aligned? && (angle != 0_f32 || zoom != zoom.round)
        raise ArgumentError.new("Pixel-aligned cameras require integer zoom and zero rotation")
      end
    end

    def view : Garnet::Math::Mat4
      center_x = viewport_x + width * 0.5_f32
      center_y = viewport_y + height * 0.5_f32
      if pixel_aligned?
        return Garnet::Math::Mat4.identity.translate((center_x - x * zoom).round, (center_y - y * zoom).round).scale(zoom, zoom)
      end
      Garnet::Math::Mat4.identity.translate(center_x, center_y)
        .scale(zoom, zoom).rotate_z(-angle).translate(-x, -y)
    end
  end
end
