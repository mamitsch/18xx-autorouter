# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::GSteamOverHolland::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/SteamOverHolland/SteamOverHolland_game_end_fixed_round.json', [198, 228])
  end
end
