# frozen_string_literal: true

module HomeMerryShop
  # Builds a simple carcase cabinet component (Prolance-style placement target).
  # Dimensions are millimetres. SketchUp model units are inches.
  module CabinetBuilder
    PANEL_MM = 18.0
    BACK_MM = 6.0
    TOE_KICK_MM = 100.0

    module_function

    def mm(value)
      value.to_f / 25.4
    end

    def build(definitions, payload)
      name = payload[:name].to_s.strip
      name = 'Cabinet' if name.empty?
      sku = payload[:sku].to_s.strip
      def_name = sku.empty? ? "HM #{name}" : "HM #{sku} — #{name}"

      width_mm = positive(payload[:width_mm], 600)
      depth_mm = positive(payload[:depth_mm], 580)
      height_mm = positive(payload[:height_mm], 720)
      shelves = [[payload[:shelves].to_i, 0].max, 6].min
      cabinet_type = payload[:cabinet_type].to_s.downcase
      toe_kick = cabinet_type != 'wall' && cabinet_type != 'wall_unit'

      definition = definitions.add(unique_name(definitions, def_name))
      entities = definition.entities
      group = entities.add_group
      gents = group.entities

      w = mm(width_mm)
      d = mm(depth_mm)
      h = mm(height_mm)
      t = mm(PANEL_MM)
      back_t = mm(BACK_MM)
      kick = toe_kick ? mm(TOE_KICK_MM) : 0.0
      inner_h_start = kick

      # Floor / bottom
      add_box(gents, ORIGIN, w, d - back_t, t) if kick <= 0
      add_box(gents, Geom::Point3d.new(0, 0, kick), w, d - back_t, t) if kick > 0

      # Left / right sides
      add_box(gents, Geom::Point3d.new(0, 0, kick), t, d - back_t, h - kick)
      add_box(gents, Geom::Point3d.new(w - t, 0, kick), t, d - back_t, h - kick)

      # Top
      add_box(gents, Geom::Point3d.new(0, 0, h - t), w, d - back_t, t)

      # Back
      add_box(gents, Geom::Point3d.new(0, d - back_t, kick), w, back_t, h - kick)

      # Toe kick face (recessed)
      if kick > 0
        recess = mm(40)
        add_box(gents, Geom::Point3d.new(0, recess, 0), w, t, kick)
      end

      # Adjustable shelves
      usable = h - kick - (2 * t)
      if shelves > 0 && usable > mm(40)
        step = usable / (shelves + 1)
        shelves.times do |i|
          z = kick + t + (step * (i + 1)) - (t / 2.0)
          add_box(gents, Geom::Point3d.new(t, 0, z), w - (2 * t), d - back_t - t, t)
        end
      end

      # Front shutter plane (thin visual face, slightly proud)
      shutter_t = mm(18)
      gap = mm(2)
      add_box(
        gents,
        Geom::Point3d.new(gap, -shutter_t, kick + gap),
        w - (2 * gap),
        shutter_t,
        h - kick - (2 * gap)
      )

      group.name = 'Carcase'
      definition.name = def_name
      definition.description = [
        "Home & Merry cabinet",
        ("SKU: #{sku}" unless sku.empty?),
        format('%.0f × %.0f × %.0f mm (W×D×H)', width_mm, depth_mm, height_mm)
      ].compact.join(' | ')

      # Persist catalog metadata for later BOQ / quote hooks
      definition.set_attribute('HomeMerry', 'sku', sku)
      definition.set_attribute('HomeMerry', 'name', name)
      definition.set_attribute('HomeMerry', 'width_mm', width_mm)
      definition.set_attribute('HomeMerry', 'depth_mm', depth_mm)
      definition.set_attribute('HomeMerry', 'height_mm', height_mm)
      definition.set_attribute('HomeMerry', 'source', 'parametric')

      definition
    end

    def positive(value, fallback)
      n = value.to_f
      n > 0 ? n : fallback.to_f
    end

    def unique_name(definitions, base)
      return base unless definitions[base]

      i = 2
      loop do
        candidate = "#{base} (#{i})"
        return candidate unless definitions[candidate]

        i += 1
      end
    end

    def add_box(entities, origin, width, depth, height)
      return if width <= 0 || depth <= 0 || height <= 0

      pts = [
        origin,
        origin.offset(X_AXIS, width),
        origin.offset(X_AXIS, width).offset(Y_AXIS, depth),
        origin.offset(Y_AXIS, depth)
      ]
      face = entities.add_face(pts)
      face.pushpull(height) if face
    end
  end
end
