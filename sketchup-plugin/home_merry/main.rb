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

  def self.place_parametric(model, data)
    definition = nil
    model.start_operation('Place Home & Merry Cabinet', true)
    begin
      definition = CabinetBuilder.build(model.definitions, data)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    return unless definition

    Sketchup.set_status_text("Click in the model to place: #{definition.name}")
    model.place_component(definition, false)
  end

  def self.place_skp(model, url, data)
    handler = LoadHandler.new
    definition = model.definitions.load_from_url(url, handler)
    if definition.nil?
      msg = handler.error.to_s
      msg = 'Could not download .skp — placing a parametric cabinet instead.' if msg.empty?
      Sketchup.set_status_text(msg)
      place_parametric(model, data)
      return
    end

    unless data[:sku].to_s.empty?
      definition.set_attribute('HomeMerry', 'sku', data[:sku].to_s)
      definition.set_attribute('HomeMerry', 'name', data[:name].to_s)
      definition.set_attribute('HomeMerry', 'source', 'skp')
    end

    Sketchup.set_status_text("Click in the model to place: #{definition.name}")
    model.place_component(definition, false)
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
