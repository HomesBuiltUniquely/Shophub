# frozen_string_literal: true

require 'json'
require 'sketchup.rb'
require File.join(File.dirname(__FILE__), 'cabinet_builder.rb')

module HomeMerryShop
  # Production store URL (HTTPS). For local testing, temporarily use:
  # SHOP_URL = 'http://localhost:3000'
  SHOP_URL = 'https://shophub-8eas.vercel.app'
  CATALOG_PATH = '/sketchup'

  class LoadHandler
    attr_accessor :error

    def onPercentChange(percent)
      Sketchup.set_status_text("Home & Merry — loading model #{percent.round}%")
    end

    def cancelled?
      false
    end

    def onSuccess
      Sketchup.set_status_text('')
    end

    def onFailure(error_message)
      self.error = error_message.to_s
      Sketchup.set_status_text('')
    end
  end

  def self.catalog_url
    "#{SHOP_URL.chomp('/')}#{CATALOG_PATH}?sketchup=1"
  end

  def self.open_shop
    if @dialog && @dialog.visible?
      @dialog.bring_to_front
      return
    end

    @dialog = UI::HtmlDialog.new(
      dialog_title: 'Home & Merry — Add component',
      preferences_key: 'com.homesbuiltuniquely.homemerry.shop',
      scrollable: true,
      resizable: true,
      width: 520,
      height: 820,
      min_width: 420,
      min_height: 560,
      style: UI::HtmlDialog::STYLE_DIALOG
    )

    bind_callbacks(@dialog)
    @dialog.set_url(catalog_url)
    @dialog.set_on_closed { @dialog = nil }
    @dialog.show
  end

  def self.bind_callbacks(dialog)
    dialog.add_action_callback('ready') do |_ctx|
      dialog.execute_script("window.__HM_SKETCHUP__ = true; window.dispatchEvent(new Event('hm-sketchup-ready'));")
    end

    dialog.add_action_callback('open_external') do |_ctx, path|
      open_in_browser(path.to_s)
    end

    dialog.add_action_callback('place_cabinet') do |_ctx, payload|
      # Defer out of HtmlDialog callback (macOS deadlock with load_from_url / place_component)
      UI.start_timer(0.05, false) { place_cabinet(payload) }
    end

    dialog.add_action_callback('ping') do |_ctx|
      Sketchup.set_status_text('Home & Merry plugin connected')
    end
  end

  def self.parse_payload(raw)
    case raw
    when Hash
      raw
    when String
      JSON.parse(raw)
    else
      {}
    end
  rescue JSON::ParserError
    {}
  end

  def self.symbolize_keys(hash)
    hash.each_with_object({}) do |(key, value), out|
      out[key.to_s.downcase.to_sym] = value
    end
  end

  def self.place_cabinet(raw)
    data = symbolize_keys(parse_payload(raw))
    model = Sketchup.active_model
    return UI.messagebox('No active SketchUp model.') unless model

    skp_url = data[:skp_url].to_s.strip
    if !skp_url.empty? && skp_url =~ /\.skp(\?|$)/i
      place_skp(model, skp_url, data)
    else
      place_parametric(model, data)
    end
  rescue StandardError => e
    UI.messagebox("Home & Merry could not place cabinet:\n#{e.message}")
  end

  SCALE_FIGURE_RE = /susan|sang|foxtrot|stormtrooper|scale\s*figure|2d\s*person|\bteddy\b|\bhuman\b|\bwoman\b|\bman\b|\bperson\b/i
  # Prolance helper layers/parts/materials inflate place bounds (door swing arcs, etc.)
  HELPER_RE = /swing|guide|helper|symbol|ruler|dimension|laying|dash|2d_|ghost|preview_path|open\s*path|shutter_swing|prolance_shutter_swing|layer_06/i

  def self.scale_figure_entity?(entity)
    name = entity.respond_to?(:name) ? entity.name.to_s : ''
    def_name = ''
    if entity.is_a?(Sketchup::ComponentInstance) && entity.definition
      def_name = entity.definition.name.to_s
    end
    !!(name =~ SCALE_FIGURE_RE || def_name =~ SCALE_FIGURE_RE)
  end

  def self.helper_label?(text)
    t = text.to_s
    !!(t =~ HELPER_RE || t =~ SCALE_FIGURE_RE)
  end

  def self.material_helper?(material)
    return false unless material
    helper_label?(material.name)
  end

  def self.helper_entity?(entity)
    return true if scale_figure_entity?(entity)
    return true unless entity.valid?

    name = entity.respond_to?(:name) ? entity.name.to_s : ''
    return true if helper_label?(name)

    if entity.respond_to?(:layer) && entity.layer
      return true if helper_label?(entity.layer.name)
    end

    if entity.respond_to?(:material) && material_helper?(entity.material)
      return true
    end

    if entity.is_a?(Sketchup::Face) && material_helper?(entity.back_material)
      return true
    end

    if entity.is_a?(Sketchup::ComponentInstance) && entity.definition
      dname = entity.definition.name.to_s
      return true if helper_label?(dname)
    end

    # Annotation / swing guides — keep ConstructionPoints (placement snap dots)
    return true if entity.is_a?(Sketchup::ConstructionLine) ||
                   entity.is_a?(Sketchup::SectionPlane) ||
                   entity.is_a?(Sketchup::Text) ||
                   entity.is_a?(Sketchup::DimensionLinear) ||
                   entity.is_a?(Sketchup::DimensionRadial) ||
                   entity.is_a?(Sketchup::Image) ||
                   entity.is_a?(Sketchup::Axes)

    false
  end

  def self.bounds_volume(bounds)
    return 0.0 unless bounds && bounds.valid?

    bounds.width.to_f * bounds.depth.to_f * bounds.height.to_f
  end

  def self.face_bounds(entities)
    bb = Geom::BoundingBox.new
    return bb if entities.nil?

    entities.grep(Sketchup::Face).each do |face|
      next unless face.valid?
      next if helper_entity?(face)

      bb.add(face.bounds)
    end
    bb
  end

  def self.purge_helpers!(entities, depth = 0)
    return if entities.nil? || depth > 8

    entities.to_a.each do |entity|
      next unless entity.valid?

      if helper_entity?(entity)
        entity.erase! if entity.respond_to?(:erase!)
        next
      end

      if entity.is_a?(Sketchup::ComponentInstance)
        entity.make_unique
        purge_helpers!(entity.definition.entities, depth + 1) if entity.valid? && entity.definition
      elsif entity.is_a?(Sketchup::Group)
        purge_helpers!(entity.entities, depth + 1) if entity.valid?
      end
    end
  end

  # After flatten: drop loose edges/curves that are not part of a face (swing arcs).
  # Keep ConstructionPoints near the solid — those are placement/rotation snap dots.
  def self.keep_solid_geometry!(entities)
    return if entities.nil?

    face_edges = {}
    solid_bb = Geom::BoundingBox.new
    entities.grep(Sketchup::Face).each do |face|
      next unless face.valid?
      next if helper_entity?(face)

      solid_bb.add(face.bounds)
      face.edges.each { |edge| face_edges[edge.entityID] = true if edge.valid? }
    end

    # Slightly expand so corner guide points survive
    margin = 1.0 # inch
    point_ok = lambda do |point|
      return false unless solid_bb.valid?

      point.x >= solid_bb.min.x - margin && point.x <= solid_bb.max.x + margin &&
        point.y >= solid_bb.min.y - margin && point.y <= solid_bb.max.y + margin &&
        point.z >= solid_bb.min.z - margin && point.z <= solid_bb.max.z + margin
    end

    entities.to_a.each do |entity|
      next unless entity.valid?

      if entity.is_a?(Sketchup::Face)
        entity.erase! if helper_entity?(entity)
        next
      end

      if entity.is_a?(Sketchup::Edge)
        keep = face_edges[entity.entityID] && !helper_entity?(entity)
        entity.erase! unless keep
        next
      end

      if entity.is_a?(Sketchup::ConstructionPoint)
        # Drop swing-path dots far outside the cabinet; keep corner snap points
        entity.erase! if helper_entity?(entity) || !point_ok.call(entity.position)
        next
      end

      # Nested leftovers / annotations
      entity.erase! if entity.respond_to?(:erase!)
    end
  end

  # Ensure bottom-corner snap points exist for place/rotate inference.
  def self.ensure_placement_points!(definition)
    return unless definition && definition.entities

    ents = definition.entities
    bb = face_bounds(ents)
    bb = definition.bounds unless bb.valid? && bb.width.to_f > 0
    return unless bb && bb.valid?

    existing = ents.grep(Sketchup::ConstructionPoint).map { |cp| cp.position.to_a.map { |v| v.round(4) } }
    z = bb.min.z
    corners = [
      Geom::Point3d.new(bb.min.x, bb.min.y, z),
      Geom::Point3d.new(bb.max.x, bb.min.y, z),
      Geom::Point3d.new(bb.min.x, bb.max.y, z),
      Geom::Point3d.new(bb.max.x, bb.max.y, z)
    ]

    corners.each do |pt|
      key = pt.to_a.map { |v| v.round(4) }
      next if existing.include?(key)

      ents.add_cpoint(pt)
    end
  end

  # Shared Prolance tags (05_su_prolance_shutters, etc.) are model-global — hiding
  # one hides every cabinet. Remap each placed cabinet onto its own tags:
  #   HM 1 Shutters / HM 1 Internals / HM 1 Carcase
  def self.part_group_name(layer_name)
    n = layer_name.to_s
    return 'Shutters' if n =~ /05_su_prolance_shutters|shutters/i
    return 'Internals' if n =~ /04_su_prolance_internal|internal/i
    return 'Carcase' if n =~ /01_su_prolance_carcase|base\s*carcase|carcase/i

    'Cabinet'
  end

  def self.assign_layer!(entity, layer)
    return unless entity && entity.valid? && entity.respond_to?(:layer=) && layer

    entity.layer = layer
  rescue StandardError
    # ignore locked/invalid layer assignment
  end

  def self.ensure_tag(model, name)
    model.layers.each do |layer|
      return layer if layer.name == name
    end
    model.layers.add(name)
  end

  def self.next_cabinet_tag_prefix(model)
    max = 0
    model.layers.each do |layer|
      next unless layer.name =~ /^HM\s+(\d+)\b/

      n = Regexp.last_match(1).to_i
      max = n if n > max
    end
    "HM #{max + 1}"
  end

  def self.unique_tag_for_prolance_layer(model, prefix, old_name)
    name = old_name.to_s
    return nil if name.empty? || name =~ /^(Layer0|Untagged)$/i
    return nil if helper_label?(name)

    ensure_tag(model, "#{prefix} #{part_group_name(name)}")
  end

  # Give this definition its own Shutters/Internals/Carcase tags (per place).
  def self.remap_to_unique_tags!(definition, model)
    return unless definition && definition.entities && model

    prefix = next_cabinet_tag_prefix(model)
    cache = {}

    walk = lambda do |entities, depth|
      return if entities.nil? || depth > 8

      entities.to_a.each do |entity|
        next unless entity.valid?

        if entity.respond_to?(:layer) && entity.layer
          old = entity.layer.name.to_s
          unless cache.key?(old)
            cache[old] = unique_tag_for_prolance_layer(model, prefix, old)
          end
          assign_layer!(entity, cache[old]) if cache[old]
        end

        if entity.is_a?(Sketchup::ComponentInstance) && entity.definition
          walk.call(entity.definition.entities, depth + 1)
        elsif entity.is_a?(Sketchup::Group)
          walk.call(entity.entities, depth + 1)
        end
      end
    end

    walk.call(definition.entities, 0)
    prefix
  end

  # Explode nested components/groups so bounds match visible solid geometry.
  def self.flatten_definition!(definition)
    return unless definition && definition.entities

    12.times do
      nested = definition.entities.grep(Sketchup::ComponentInstance) +
               definition.entities.grep(Sketchup::Group)
      break if nested.empty?

      nested.each do |entity|
        next unless entity.valid?

        entity.explode
      rescue StandardError
        # ignore explode failures on locked/invalid entities
      end
    end

    # Remove leftover helpers after explode, then strip orphan swing edges
    purge_helpers!(definition.entities)
    keep_solid_geometry!(definition.entities)
  end

  # Prefer the largest solid (face) volume — swing arcs inflate definition.bounds.
  def self.instance_solid_volume(inst)
    return 0.0 unless inst && inst.definition

    bb = face_bounds(inst.definition.entities)
    return 0.0 unless bb.valid? && bb.width.to_f > 0 && bb.depth.to_f > 0 && bb.height.to_f > 0

    bounds_volume(bb)
  end

  # Prolance .skp files are full models (cabinet + SketchUp scale figure).
  # Return a definition that contains only cabinet geometry.
  def self.extract_cabinet_definition(model, root_definition)
    instances = root_definition.entities.grep(Sketchup::ComponentInstance)
    cabinet_instances = instances.reject { |inst| helper_entity?(inst) }

    # Prefer the largest non-helper component by solid face volume
    if cabinet_instances.any?
      best = cabinet_instances.max_by { |inst| instance_solid_volume(inst) }
      vol = instance_solid_volume(best)
      # Fall back to raw bounds if faces weren't readable yet
      best = cabinet_instances.max_by { |inst| bounds_volume(inst.bounds) } if vol <= 0.0
      return best.definition if best && best.definition
    end

    # No component instances — clone root and strip helpers
    temp = model.active_entities.add_instance(root_definition, IDENTITY)
    temp.make_unique
    clean = temp.definition
    temp.erase!
    purge_helpers!(clean.entities)
    clean
  end

  # Make the component origin = bottom-front-left of the solid cabinet geometry.
  def self.prepare_definition_for_placement!(definition, data, model = nil)
    ents = definition.entities
    return if ents.nil? || ents.length < 1

    purge_helpers!(ents)
    flatten_definition!(definition)

    ents = definition.entities
    return if ents.nil? || ents.length < 1

    bounds = face_bounds(ents)
    bounds = definition.bounds unless bounds.valid? && bounds.width.to_f > 0
    return unless bounds && bounds.valid?

    min = bounds.min
    if min.x != 0.0 || min.y != 0.0 || min.z != 0.0
      shift = Geom::Transformation.translation(Geom::Vector3d.new(-min.x, -min.y, -min.z))
      ents.transform_entities(shift, ents.to_a)
    end

    bounds = face_bounds(definition.entities)
    bounds = definition.bounds unless bounds.valid? && bounds.width.to_f > 0
    return unless bounds && bounds.valid?

    tw = data[:width_mm].to_f
    td = data[:depth_mm].to_f
    th = data[:height_mm].to_f
    if tw > 0 && td > 0 && th > 0
      cw = bounds.width.to_f
      cd = bounds.depth.to_f
      ch = bounds.height.to_f
      if cw >= 0.001 && cd >= 0.001 && ch >= 0.001 && [cw, cd, ch].max * 25.4 <= 5000.0
        sx = (tw / 25.4) / cw
        sy = (td / 25.4) / cd
        sz = (th / 25.4) / ch
        unless (sx - 1.0).abs < 0.01 && (sy - 1.0).abs < 0.01 && (sz - 1.0).abs < 0.01
          ents.transform_entities(Geom::Transformation.scaling(ORIGIN, sx, sy, sz), ents.to_a)
        end
      end
    end

    # Per-cabinet tags so Tags panel hide only affects that unit
    remap_to_unique_tags!(definition, model) if model
    ensure_placement_points!(definition)
  end

  # Two-click place: 1) position  2) rotation — snap dots + live preview.
  class PlaceCabinetTool
    def initialize(definition)
      @definition = definition
      @ip = Sketchup::InputPoint.new
      @ip_ref = Sketchup::InputPoint.new
      @state = :position # :position → :rotate
      @instance = nil
      @origin = nil
      @angle = 0.0
      @dragged = false
    end

    def activate
      @state = :position
      @angle = 0.0
      model = Sketchup.active_model
      model.start_operation('Place Home & Merry Cabinet', true)
      @instance = model.active_entities.add_instance(@definition, IDENTITY)
      Sketchup.set_status_text('Home & Merry: click to set position — then click to set rotation. Esc cancels.')
    rescue StandardError
      model.abort_operation if model
      raise
    end

    def deactivate(view)
      view.invalidate if view
    end

    def resume(view)
      view.invalidate if view
    end

    def onCancel(_reason, view)
      cleanup_preview!
      view.invalidate if view
    end

    def getExtents
      bb = Geom::BoundingBox.new
      bb.add(@ip.position) if @ip && @ip.valid?
      bb.add(@origin) if @origin
      bb.add(@instance.bounds) if @instance && @instance.valid?
      bb
    end

    def onMouseMove(_flags, x, y, view)
      if @state == :position
        @ip.pick(view, x, y)
        if @ip.valid? && @instance && @instance.valid?
          @instance.transformation = Geom::Transformation.translation(@ip.position)
        end
      else
        @ip.pick(view, x, y, @ip_ref)
        update_rotation!(@ip.position) if @origin && @instance && @instance.valid?
      end
      view.tooltip = (@ip.tooltip if @ip)
      view.invalidate
    end

    def onLButtonDown(_flags, x, y, view)
      @ip.pick(view, x, y)
      return unless @ip.valid?
      return unless @instance && @instance.valid?

      if @state == :position
        @origin = @ip.position
        @ip_ref.copy!(@ip)
        @instance.transformation = Geom::Transformation.translation(@origin)
        @state = :rotate
        Sketchup.set_status_text('Home & Merry: move to rotate, click to confirm (arrows = 90°). Esc cancels.')
      else
        update_rotation!(@ip.position)
        Sketchup.active_model.commit_operation
        @instance = nil
        Sketchup.active_model.select_tool(nil)
      end
      view.invalidate
    end

    def onKeyDown(key, _repeat, _flags, view)
      if @state == :rotate && @instance && @instance.valid? && @origin
        step = 90.0.degrees
        case key
        when VK_LEFT, VK_UP
          @angle += step
          apply_transform!
          view.invalidate
          return true
        when VK_RIGHT, VK_DOWN
          @angle -= step
          apply_transform!
          view.invalidate
          return true
        end
      end
      false
    end

    def draw(view)
      return unless @ip && @ip.valid?

      @ip.draw(view)
      pts = []
      pts << @ip.position
      pts << @origin if @origin
      view.draw_points(pts, 10, 2, 'red')

      if @state == :rotate && @origin
        view.drawing_color = 'red'
        view.line_width = 2
        view.draw(GL_LINES, [@origin, @ip.position])
      end

      # Draw definition snap dots in world space so they stay visible while placing
      draw_definition_points(view)
    end

    private

    def draw_definition_points(view)
      return unless @instance && @instance.valid? && @definition

      tr = @instance.transformation
      world_pts = @definition.entities.grep(Sketchup::ConstructionPoint).map do |cp|
        next unless cp.valid?

        tr * cp.position
      end.compact
      return if world_pts.empty?

      view.draw_points(world_pts, 8, 1, 'blue')
    end

    def cleanup_preview!
      model = Sketchup.active_model
      model.abort_operation
    rescue StandardError
      @instance.erase! if @instance && @instance.valid?
    ensure
      @instance = nil
      Sketchup.active_model.select_tool(nil)
    end

    def update_rotation!(point)
      return unless @origin && point

      vec = Geom::Vector3d.new(point.x - @origin.x, point.y - @origin.y, 0.0)
      return if vec.length < 0.001

      @angle = Math.atan2(vec.y, vec.x)
      apply_transform!
    end

    def apply_transform!
      return unless @instance && @instance.valid? && @origin

      tr = Geom::Transformation.translation(@origin) *
           Geom::Transformation.rotation(ORIGIN, Z_AXIS, @angle)
      @instance.transformation = tr
    end
  end

  def self.placement_definition(model, source_definition, data)
    cabinet_source = extract_cabinet_definition(model, source_definition)

    # Clone into a unique definition so we can safely move origin / scale
    # without mutating a cached library component.
    temp = model.active_entities.add_instance(cabinet_source, IDENTITY)
    temp.make_unique
    definition = temp.definition
    temp.erase!

    prepare_definition_for_placement!(definition, data, model)

    label = data[:name].to_s.strip
    label = definition.name if label.empty?
    definition.name = "HM #{label}"[0, 80]
    definition.set_attribute('HomeMerry', 'sku', data[:sku].to_s)
    definition.set_attribute('HomeMerry', 'name', data[:name].to_s)
    definition.set_attribute('HomeMerry', 'source', data[:skp_url].to_s.empty? ? 'parametric' : 'skp')
    definition
  end

  def self.begin_place(model, definition)
    return unless definition

    Sketchup.set_status_text("Place #{definition.name}: click position, then click to rotate")
    # Defer tool push — more reliable after definition edits / URL load / HtmlDialog
    UI.start_timer(0.05, false) do
      model.select_tool(PlaceCabinetTool.new(definition))
    end
  end

  def self.place_parametric(model, data)
    definition = nil
    model.start_operation('Place Home & Merry Cabinet', true)
    begin
      built = CabinetBuilder.build(model.definitions, data)
      definition = placement_definition(model, built, data)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    begin_place(model, definition)
  end

  def self.place_skp(model, url, data)
    handler = LoadHandler.new
    loaded = model.definitions.load_from_url(url, handler)
    if loaded.nil?
      msg = handler.error.to_s
      msg = 'Could not download .skp — placing a parametric cabinet instead.' if msg.empty?
      Sketchup.set_status_text(msg)
      place_parametric(model, data)
      return
    end

    definition = nil
    model.start_operation('Prepare Home & Merry Cabinet', true)
    begin
      definition = placement_definition(model, loaded, data)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    begin_place(model, definition)
  end

  def self.open_in_browser(path = '/')
    url = path.start_with?('http') ? path : "#{SHOP_URL.chomp('/')}#{path}"
    UI.openURL(url)
  end

  unless file_loaded?(__FILE__)
    UI.menu('Extensions').add_item('Home & Merry Cabinets') { open_shop }

    cmd = UI::Command.new('Home & Merry Cabinets') { open_shop }
    cmd.tooltip = 'Browse catalog and place cabinets in the model'
    cmd.status_bar_text = 'Open Home & Merry cabinet library (Prolance-style placement)'

    icon_dir = File.dirname(__FILE__)
    small = File.join(icon_dir, 'icon_small.png')
    large = File.join(icon_dir, 'icon_large.png')
    cmd.small_icon = small if File.exist?(small)
    cmd.large_icon = large if File.exist?(large)

    toolbar = UI::Toolbar.new('Home & Merry')
    toolbar.add_item(cmd)
    toolbar.show

    file_loaded(__FILE__)
  end
end
