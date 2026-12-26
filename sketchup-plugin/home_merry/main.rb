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
      attach_selection_observer(Sketchup.active_model)
      notify_selection(Sketchup.active_model&.selection)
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
    attach_selection_observer(Sketchup.active_model)
    @dialog.set_on_closed do
      model = Sketchup.active_model
      model.selection.remove_observer(@selection_observer) if model && @selection_observer
      @dialog = nil
      @editing_instance = nil
    end
    @dialog.show
  end

  def self.bind_callbacks(dialog)
    dialog.add_action_callback('ready') do |_ctx|
      dialog.execute_script("window.__HM_SKETCHUP__ = true; window.dispatchEvent(new Event('hm-sketchup-ready'));")
      UI.start_timer(0.1, false) { notify_selection(Sketchup.active_model&.selection) }
    end

    dialog.add_action_callback('open_external') do |_ctx, path|
      open_in_browser(path.to_s)
    end

    dialog.add_action_callback('place_cabinet') do |_ctx, payload|
      # Defer out of HtmlDialog callback (macOS deadlock with load_from_url / place_component)
      UI.start_timer(0.05, false) { place_cabinet(payload) }
    end

    dialog.add_action_callback('resize_cabinet') do |_ctx, payload|
      UI.start_timer(0.05, false) { resize_cabinet(payload) }
    end

    dialog.add_action_callback('get_selection') do |_ctx|
      notify_selection(Sketchup.active_model&.selection)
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
    store_cabinet_attributes!(definition, data)
    definition
  end

  def self.store_cabinet_attributes!(definition, data)
    return unless definition

    definition.set_attribute('HomeMerry', 'id', data[:id].to_s)
    definition.set_attribute('HomeMerry', 'sku', data[:sku].to_s)
    definition.set_attribute('HomeMerry', 'name', data[:name].to_s)
    definition.set_attribute('HomeMerry', 'image', data[:image].to_s)
    definition.set_attribute('HomeMerry', 'skp_url', data[:skp_url].to_s)
    definition.set_attribute('HomeMerry', 'cabinet_type', data[:cabinet_type].to_s)
    definition.set_attribute('HomeMerry', 'width_mm', data[:width_mm].to_f)
    definition.set_attribute('HomeMerry', 'depth_mm', data[:depth_mm].to_f)
    definition.set_attribute('HomeMerry', 'height_mm', data[:height_mm].to_f)
    definition.set_attribute('HomeMerry', 'source', data[:skp_url].to_s.empty? ? 'parametric' : 'skp')
  end

  def self.hm_definition?(definition)
    return false unless definition

    dict = definition.attribute_dictionary('HomeMerry')
    return true if dict
    definition.name.to_s.start_with?('HM ')
  end

  # Already-placed cabinets often keep the original SKP definition name
  # (no "HM " prefix). Treat any selected component as a cabinet unless it is
  # a scale figure / helper.
  def self.cabinet_instance?(instance)
    return false unless instance.is_a?(Sketchup::ComponentInstance) && instance.valid?
    return false if helper_entity?(instance) || scale_figure_entity?(instance)

    definition = instance.definition
    return false unless definition
    return true if hm_definition?(definition)

    bounds = definition.bounds
    return false unless bounds && bounds.valid?

    bounds.width.to_f > 1.0 && bounds.depth.to_f > 1.0 && bounds.height.to_f > 1.0
  end

  def self.enclosing_hm_instance(entity)
    model = Sketchup.active_model
    if model && model.active_path
      model.active_path.reverse_each do |inst|
        return inst if cabinet_instance?(inst)
      end
    end

    return entity if cabinet_instance?(entity)

    nil
  end

  def self.selected_hm_instance(selection)
    return nil unless selection

    selection.each do |entity|
      inst = enclosing_hm_instance(entity)
      return inst if inst && inst.valid?
    end
    nil
  end

  def self.dimension_mm(definition, key, bounds_inches)
    stored = definition.get_attribute('HomeMerry', key).to_f
    return stored.round if stored > 0

    (bounds_inches.to_f * 25.4).round
  end

  def self.instance_attr(instance, key)
    return '' unless instance

    value = instance.get_attribute('HomeMerry', key)
    return value unless value.nil? || value.to_s.strip.empty?

    instance.definition ? instance.definition.get_attribute('HomeMerry', key) : nil
  end

  def self.instance_size_mm(instance)
    definition = instance.definition
    bounds = definition.bounds
    tr = instance.transformation
    [
      (bounds.width.to_f * tr.xscale.to_f * 25.4).round,
      (bounds.depth.to_f * tr.yscale.to_f * 25.4).round,
      (bounds.height.to_f * tr.zscale.to_f * 25.4).round
    ]
  end

  def self.stamp_instance!(instance)
    return unless instance && instance.valid? && instance.definition

    definition = instance.definition
    %w[id sku name image skp_url cabinet_type source].each do |key|
      next unless instance.get_attribute('HomeMerry', key).to_s.strip.empty?

      value = definition.get_attribute('HomeMerry', key)
      instance.set_attribute('HomeMerry', key, value) unless value.nil?
    end

    width_mm, depth_mm, height_mm = instance_size_mm(instance)
    instance.set_attribute('HomeMerry', 'width_mm', width_mm) if instance.get_attribute('HomeMerry', 'width_mm').to_f <= 0
    instance.set_attribute('HomeMerry', 'depth_mm', depth_mm) if instance.get_attribute('HomeMerry', 'depth_mm').to_f <= 0
    instance.set_attribute('HomeMerry', 'height_mm', height_mm) if instance.get_attribute('HomeMerry', 'height_mm').to_f <= 0
    if instance.get_attribute('HomeMerry', 'name').to_s.strip.empty?
      instance.set_attribute('HomeMerry', 'name', definition.name.to_s.sub(/\AHM\s+/, '').sub(/#\d+\z/, ''))
    end
  end

  def self.cabinet_payload(instance)
    return nil unless instance && instance.valid? && instance.definition

    stamp_instance!(instance)
    definition = instance.definition
    measured_w, measured_d, measured_h = instance_size_mm(instance)
    stored_w = instance_attr(instance, 'width_mm').to_f
    stored_d = instance_attr(instance, 'depth_mm').to_f
    stored_h = instance_attr(instance, 'height_mm').to_f
    name = instance_attr(instance, 'name').to_s.strip
    name = definition.name.to_s.sub(/\AHM\s+/, '').sub(/#\d+\z/, '') if name.empty?

    {
      'pid' => instance.persistent_id,
      'id' => instance_attr(instance, 'id').to_s,
      'sku' => instance_attr(instance, 'sku').to_s,
      'name' => name,
      'image' => instance_attr(instance, 'image').to_s,
      'skp_url' => instance_attr(instance, 'skp_url').to_s,
      'cabinet_type' => instance_attr(instance, 'cabinet_type').to_s,
      'width_mm' => stored_w > 0 ? stored_w.round : measured_w,
      'depth_mm' => stored_d > 0 ? stored_d.round : measured_d,
      'height_mm' => stored_h > 0 ? stored_h.round : measured_h,
      'placed' => true
    }
  end

  def self.notify_selection(selection)
    return unless @dialog && @dialog.visible?

    instance = selected_hm_instance(selection)
    @editing_instance = instance
    payload = instance ? cabinet_payload(instance) : nil
    json = payload ? payload.to_json : 'null'
    @dialog.execute_script("window.__hmCabinetSelected && window.__hmCabinetSelected(#{json});")
  rescue StandardError
    # Dialog may be closing
  end

  def self.attach_selection_observer(model)
    return unless model

    @selection_observer ||= Class.new(Sketchup::SelectionObserver) do
      def onSelectionBulkChange(selection)
        HomeMerryShop.notify_selection(selection)
      end

      def onSelectionCleared(selection)
        HomeMerryShop.notify_selection(selection)
      end

      def onSelectionAdded(selection, _entity)
        HomeMerryShop.notify_selection(selection)
      end

      def onSelectionRemoved(selection, _entity)
        HomeMerryShop.notify_selection(selection)
      end
    end.new

    model.selection.remove_observer(@selection_observer) rescue nil
    model.selection.add_observer(@selection_observer)
  end

  def self.resize_cabinet(raw)
    data = symbolize_keys(parse_payload(raw))
    model = Sketchup.active_model
    return UI.messagebox('No active SketchUp model.') unless model

    instance = @editing_instance
    instance = selected_hm_instance(model.selection) unless instance && instance.valid?
    return UI.messagebox('Select a Home & Merry cabinet to change its dimensions.') unless instance && instance.valid?

    tw = data[:width_mm].to_f
    td = data[:depth_mm].to_f
    th = data[:height_mm].to_f
    return UI.messagebox('Enter valid width, depth, and height.') if tw <= 0 || td <= 0 || th <= 0

    model.start_operation('Resize Home & Merry Cabinet', true)
    begin
      instance.make_unique
      definition = instance.definition
      bounds = definition.bounds
      cw = dimension_mm(definition, 'width_mm', bounds.width).to_f
      cd = dimension_mm(definition, 'depth_mm', bounds.depth).to_f
      ch = dimension_mm(definition, 'height_mm', bounds.height).to_f
      raise 'Cabinet size is invalid.' if cw <= 0 || cd <= 0 || ch <= 0

      sx = tw / cw
      sy = td / cd
      sz = th / ch
      unless (sx - 1.0).abs < 0.001 && (sy - 1.0).abs < 0.001 && (sz - 1.0).abs < 0.001
        definition.entities.transform_entities(
          Geom::Transformation.scaling(ORIGIN, sx, sy, sz),
          definition.entities.to_a
        )
      end

      store_cabinet_attributes!(definition, {
        id: instance_attr(instance, 'id'),
        sku: instance_attr(instance, 'sku'),
        name: instance_attr(instance, 'name'),
        image: instance_attr(instance, 'image'),
        skp_url: instance_attr(instance, 'skp_url'),
        cabinet_type: instance_attr(instance, 'cabinet_type'),
        width_mm: tw,
        depth_mm: td,
        height_mm: th
      })
      instance.set_attribute('HomeMerry', 'width_mm', tw)
      instance.set_attribute('HomeMerry', 'depth_mm', td)
      instance.set_attribute('HomeMerry', 'height_mm', th)
      stamp_instance!(instance)
      @editing_instance = instance
      model.commit_operation
      notify_selection(model.selection)
      Sketchup.set_status_text("Updated #{definition.name} to #{tw.round} × #{td.round} × #{th.round} mm")
    rescue StandardError => e
      model.abort_operation
      UI.messagebox("Could not resize cabinet:\n#{e.message}")
    end
  end

  def self.begin_place(model, definition)
    return unless definition

    Sketchup.set_status_text(
      "Place #{definition.name}: move to snap — click to drop — arrows rotate (do not press Space)"
    )
    # Native SketchUp place tool — inference pointers + arrow-key rotation
    UI.start_timer(0.05, false) do
      model.place_component(definition, false)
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
