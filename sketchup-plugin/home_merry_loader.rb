# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

extension = SketchupExtension.new('Home & Merry Cabinets', 'home_merry/main')
extension.version     = '1.2.2'
extension.creator     = 'Home & Merry'
extension.description = 'Browse the Home & Merry catalog and place cabinets in the SketchUp model'

Sketchup.register_extension(extension, true)
