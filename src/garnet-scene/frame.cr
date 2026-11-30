class Garnet::Scene
  module Components
    # 2D frame written by a simulation bridge, such as a physics body binding.
    #
    # Each generated source has its own slot so two bridges never overwrite
    # each other. Local composition is
    # `Placement * Pose * Socket * Affine * Transform`, with authored
    # `Transform` applied last.
    struct Pose < Garnet::Component
      getter matrix : Garnet::Math::Mat4

      def initialize(@matrix)
        Pose.validate(@matrix)
      end

      # Creates a pose from a position and an angle in radians.
      def self.new(x : Number, y : Number, angle : Number = 0) : self
        new(Garnet::Math::Mat4.identity.translate(x.to_f32, y.to_f32).rotate_z(angle.to_f32))
      end

      # :nodoc:
      def self.validate(matrix : Garnet::Math::Mat4) : Nil
        unless (0..3).all? { |r| (0..3).all? { |c| matrix[r, c].finite? } } &&
               matrix[2, 0] == 0 && matrix[2, 1] == 0 && matrix[2, 2] == 1 && matrix[2, 3] == 0 &&
               matrix[3, 0] == 0 && matrix[3, 1] == 0 && matrix[3, 2] == 0 && matrix[3, 3] == 1 &&
               matrix[0, 2] == 0 && matrix[1, 2] == 0
          raise ArgumentError.new("Expected finite 2D affine frame")
        end
      end
    end

    # 2D frame written by an attachment bridge, such as a skeletal socket.
    #
    # See `Pose` for the composition order.
    struct Socket < Garnet::Component
      getter matrix : Garnet::Math::Mat4

      def initialize(@matrix)
        Pose.validate(@matrix)
      end
    end

    # 3D frame written by a simulation bridge, such as a 3D physics body.
    #
    # Local 3D composition is `Pose3D * Transform3D`, so the authored
    # `Transform3D` acts as a visual offset from the simulated body.
    struct Pose3D < Garnet::Component
      getter matrix : Garnet::Math::Mat4

      def initialize(@matrix)
        unless (0..3).all? { |r| (0..3).all? { |c| matrix[r, c].finite? } }
          raise ArgumentError.new("Expected a finite 3D frame")
        end
      end
    end
  end

  # Logical size and pixel density of the surface a world renders to.
  #
  # Host plugins update it before each frame. Logical units are what game and
  # UI code use; multiply by `#scale` for framebuffer pixels.
  class Screen
    getter width : Float32
    getter height : Float32
    getter scale : Float32

    def initialize(@width : Float32 = 0_f32, @height : Float32 = 0_f32, @scale : Float32 = 1_f32)
    end

    # Updates the surface size. Hosts call this on resize or display change.
    def resize(width : Number, height : Number, scale : Number = @scale) : Nil
      @width = width.to_f32
      @height = height.to_f32
      @scale = scale.to_f32
    end

    # Framebuffer width in pixels.
    def pixel_width : Int32
      (@width * @scale).round.to_i
    end

    # Framebuffer height in pixels.
    def pixel_height : Int32
      (@height * @scale).round.to_i
    end

    # Reports whether the surface currently has a drawable area.
    def visible? : Bool
      @width > 0 && @height > 0
    end
  end

  # Ordered 2D drawings submitted for the current frame.
  #
  # Plugins `#submit` a drawing in logical screen coordinates during
  # `PrepareRender`. Lower layers draw first. The renderer plugin composes
  # every layer in `Render`, scales logical units to pixels, presents, and
  # calls `#clear`.
  class RenderQueue
    # Conventional layer for world content extracted through cameras.
    WORLD = 0
    # Conventional layer for retained UI.
    UI = 1000
    # Conventional layer for debug overlays.
    DEBUG = 2000

    record Entry, layer : Int32, sequence : Int32, drawing : Graphics::Drawing

    @entries = [] of Entry
    @sequence = 0
    # Color the frame is cleared to before any layer draws.
    property clear_color : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 1_f32)

    # Adds *drawing* at *layer*. Equal layers draw in submission order.
    def submit(drawing : Graphics::Drawing, layer : Int32 = WORLD) : Nil
      @entries << Entry.new(layer, @sequence, drawing)
      @sequence += 1
    end

    # Returns this frame's entries sorted by layer and submission order.
    def entries : Array(Entry)
      @entries.sort_by { |entry| {entry.layer, entry.sequence} }
    end

    # Composes every submitted layer into one drawing.
    #
    # A single submission is returned as is (drawings are immutable), and
    # several are concatenated into one exactly sized list.
    def compose : Graphics::Drawing
      return @entries.unsafe_fetch(0).drawing if @entries.size == 1
      ordered = in_order? ? @entries : entries
      operations = Array(Graphics::DrawingOp).new(ordered.sum(&.drawing.size))
      ordered.each { |entry| entry.drawing.each { |operation| operations << operation } }
      Graphics::Drawing.adopt(operations)
    end

    # Reports whether submissions already arrived in layer order.
    private def in_order? : Bool
      (1...@entries.size).all? { |index| @entries.unsafe_fetch(index - 1).layer <= @entries.unsafe_fetch(index).layer }
    end

    # Reports whether nothing was submitted this frame.
    def empty? : Bool
      @entries.empty?
    end

    # Discards this frame's submissions.
    def clear : Nil
      @entries.clear
      @sequence = 0
    end
  end
end
