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

  def self.scale_figure_entity?(entity)
    name = ''
    def_name = ''
    if entity.respond_to?(:name)
      name = entity.name.to_s
    end
    if entity.is_a?(Sketchup::ComponentInstance) && entity.definition
      def_name = entity.definition.name.to_s
    end
    !!(name =~ SCALE_FIGURE_RE || def_name =~ SCALE_FIGURE_RE)
  end

  def self.bounds_volume(bounds)
    return 0.0 unless bounds && bounds.valid?

    bounds.width.to_f * bounds.depth.to_f * bounds.height.to_f
  end

  # Prolance .skp files are full models (cabinet + SketchUp scale figure).
  # Return a definition that contains only cabinet geometry.
  def self.extract_cabinet_definition(model, root_definition)
    instances = root_definition.entities.grep(Sketchup::ComponentInstance)
    cabinet_instances = instances.reject { |inst| scale_figure_entity?(inst) }

    # Prefer the largest non-figure component in the SKP
    if cabinet_instances.any?
      best = cabinet_instances.max_by { |inst| bounds_volume(inst.bounds) }
      return best.definition if best && best.definition
    end

    # No component instances — clone root and strip scale figures
    temp = model.active_entities.add_instance(root_definition, IDENTITY)
    temp.make_unique
    clean = temp.definition
    temp.erase!
    clean.entities.to_a.each do |entity|
      entity.erase! if scale_figure_entity?(entity)
    end
    clean
  end

  # Make the component origin = bottom-front-left of the geometry so the
  # place-component cursor sits on the cabinet.
  def self.prepare_definition_for_placement!(definition, data)
    ents = definition.entities
    return if ents.nil? || ents.length < 1

    # Remove any nested scale figures that survived extraction
    ents.to_a.each do |entity|
      next unless scale_figure_entity?(entity)

      entity.erase! if entity.respond_to?(:erase!)
    end

    bounds = definition.bounds
    return unless bounds && bounds.valid?

    min = bounds.min
    if min.x != 0.0 || min.y != 0.0 || min.z != 0.0
      shift = Geom::Transformation.translation(Geom::Vector3d.new(-min.x, -min.y, -min.z))
      ents.transform_entities(shift, ents.to_a)
    end

    bounds = definition.bounds
    return unless bounds && bounds.valid?

    # Guard against absurd leftover bounds (empty scene leftovers)
    max_dim_m = [bounds.width, bounds.depth, bounds.height].map { |d| d.to_f * 0.0254 }.max
    if max_dim_m && max_dim_m > 5.0
      Sketchup.set_status_text('Home & Merry: cleaned oversized SKP bounds')
    end

    tw = data[:width_mm].to_f
    td = data[:depth_mm].to_f
    th = data[:height_mm].to_f
    return if tw <= 0 || td <= 0 || th <= 0

    cw = bounds.width.to_f
    cd = bounds.depth.to_f
    ch = bounds.height.to_f
    return if cw < 0.001 || cd < 0.001 || ch < 0.001

    # Don't scale if source bounds are absurdly large (bad extract)
    return if [cw, cd, ch].max * 25.4 > 5000.0

    sx = (tw / 25.4) / cw
    sy = (td / 25.4) / cd
    sz = (th / 25.4) / ch
    return if (sx - 1.0).abs < 0.01 && (sy - 1.0).abs < 0.01 && (sz - 1.0).abs < 0.01

    ents.transform_entities(Geom::Transformation.scaling(ORIGIN, sx, sy, sz), ents.to_a)
  end

  def self.placement_definition(model, source_definition, data)
    cabinet_source = extract_cabinet_definition(model, source_definition)

    # Clone into a unique definition so we can safely move origin / scale
    # without mutating a cached library component.
    temp = model.active_entities.add_instance(cabinet_source, IDENTITY)
    temp.make_unique
    definition = temp.definition
    temp.erase!

    prepare_definition_for_placement!(definition, data)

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

    Sketchup.set_status_text("Click in the model to place: #{definition.name}")
    # Defer place_component one tick — more reliable after definition edits / URL load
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
