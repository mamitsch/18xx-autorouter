# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G1868WY::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/1868Wyoming/1868WY_5.json', [777, 857])
  end
end
